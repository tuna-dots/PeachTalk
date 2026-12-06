import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'voice_settings.dart';

abstract interface class VoiceSttService {
  Future<String> transcribeWav(
    Uint8List wavBytes, {
    required VoiceSttBackend preferredBackend,
    String? openAiApiKey,
    String? geminiApiKey,
  });
}

final class LocalWhisperSttWorker {
  LocalWhisperSttWorker({String? localAppDataDir})
    : _localAppDataDir = localAppDataDir ??
          Platform.environment['LOCALAPPDATA'] ??
          '${Platform.environment['USERPROFILE'] ?? Directory.current.path}'
              '${Platform.pathSeparator}AppData${Platform.pathSeparator}Local';

  final String _localAppDataDir;
  Process? _process;
  StreamIterator<String>? _stdoutLines;
  StreamSubscription<String>? _stderrSubscription;
  Future<void> _serial = Future<void>.value();

  String get _pythonPath => _join(<String>[
    _localAppDataDir,
    'PeachTalk',
    'stt-venv',
    'Scripts',
    'pythonw.exe',
  ]);

  bool get isAvailable => Platform.isWindows && File(_pythonPath).existsSync();

  Future<String> transcribeWav(Uint8List wavBytes) {
    final operation = _serial.then((_) => _transcribeWav(wavBytes));
    _serial = operation.then<void>((_) {}, onError: (_) {});
    return operation;
  }

  Future<String> _transcribeWav(Uint8List wavBytes) async {
    if (!isAvailable) {
      throw StateError('로컬 Whisper STT가 설치되어 있지 않습니다.');
    }
    final directory = await Directory.systemTemp.createTemp('peachtalk-whisper-');
    final wavFile = File(_join(<String>[directory.path, 'speech.wav']));
    try {
      await wavFile.writeAsBytes(wavBytes, flush: true);
      await _ensureStarted();
      _process!.stdin.writeln(jsonEncode({'wav': wavFile.path}));
      await _process!.stdin.flush();
      final line = await _readLine();
      final decoded = jsonDecode(line);
      if (decoded is Map && decoded['error'] is String) {
        throw StateError('Local Whisper error: ${decoded['error']}');
      }
      if (decoded is! Map || decoded['text'] is! String) {
        throw FormatException('Local Whisper response did not contain text: $line');
      }
      return (decoded['text'] as String).trim();
    } finally {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // Best-effort cleanup if the decoder briefly retains the WAV handle.
      }
    }
  }

  Future<void> _ensureStarted() async {
    if (_process != null) return;
    final model = _resolveModel();
    final process = await Process.start(
      _pythonPath,
      <String>['-u', '-c', _pythonWorker, model.path, model.local.toString()],
      environment: const <String, String>{
        'PYTHONUTF8': '1',
        'PYTHONIOENCODING': 'utf-8',
      },
      runInShell: false,
    );
    _process = process;
    _stdoutLines = StreamIterator<String>(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    _stderrSubscription = process.stderr
        .transform(utf8.decoder)
        .listen((_) {});
    try {
      final readyLine = await _readLine();
      final ready = jsonDecode(readyLine);
      if (ready is! Map || ready['ready'] != true) {
        throw StateError('로컬 Whisper STT 워커가 준비되지 않았습니다.');
      }
    } on Object {
      close();
      rethrow;
    }
  }

  Future<String> _readLine() async {
    final lines = _stdoutLines;
    if (lines == null || !await lines.moveNext()) {
      close();
      throw StateError('로컬 Whisper STT 워커가 예기치 않게 종료되었습니다.');
    }
    return lines.current;
  }

  ({String path, bool local}) _resolveModel() {
    final snapshots = Directory(_join(<String>[
      _localAppDataDir,
      'DotsVoiceRelay',
      'models',
      'models--Systran--faster-whisper-base',
      'snapshots',
    ]));
    if (snapshots.existsSync()) {
      try {
        for (final entity in snapshots.listSync(followLinks: false)) {
          if (entity is Directory) return (path: entity.path, local: true);
        }
      } on FileSystemException {
        // Let faster-whisper fall back to its normal model resolution.
      }
    }
    return (path: 'base', local: false);
  }

  void close() {
    _process?.kill();
    _process = null;
    _stdoutLines = null;
    unawaited(_stderrSubscription?.cancel());
    _stderrSubscription = null;
  }

  static String _join(List<String> parts) => parts.join(Platform.pathSeparator);

  static const String _pythonWorker = r'''
import json
import sys
import wave
import numpy as np
from faster_whisper import WhisperModel

model_path = sys.argv[1]
use_local = sys.argv[2].lower() == "true"
model = WhisperModel(model_path, device="cpu", compute_type="int8", local_files_only=use_local)
print(json.dumps({"ready": True}), flush=True)
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        request = json.loads(line)
        with wave.open(request["wav"], "rb") as wf:
            raw = wf.readframes(wf.getnframes())
        audio = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
        peak = float(np.max(np.abs(audio))) if audio.size else 0.0
        if peak > 1e-4:
            audio = np.clip(audio * min(0.85 / peak, 15.0), -1.0, 1.0)
        segments, _ = model.transcribe(
            audio,
            language="ko",
            beam_size=1,
            condition_on_previous_text=False,
            vad_filter=True,
            vad_parameters={"min_silence_duration_ms": 250},
            no_speech_threshold=0.75,
            without_timestamps=True,
        )
        text = "".join(segment.text for segment in segments).strip()
        if text.lower().strip(".!? ") in {"you", "thank you", "thanks", "thanks for watching"} or text in {"시청해 주셔서 감사합니다.", "시청해 주셔서 감사합니다", "구독과 좋아요 부탁드립니다.", "MBC 뉴스"}:
            text = ""
        print(json.dumps({"text": text}, ensure_ascii=True), flush=True)
    except Exception as error:
        print(json.dumps({"error": str(error)}, ensure_ascii=True), flush=True)
''';
}

final class MultiBackendVoiceSttService implements VoiceSttService {
  MultiBackendVoiceSttService({
    http.Client? httpClient,
    LocalWhisperSttWorker? localWhisperWorker,
  })
    : _httpClient = httpClient ?? http.Client(),
      _ownsHttpClient = httpClient == null,
      _localWhisperWorker = localWhisperWorker ?? LocalWhisperSttWorker();

  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final LocalWhisperSttWorker _localWhisperWorker;

  void close() {
    if (_ownsHttpClient) _httpClient.close();
    _localWhisperWorker.close();
  }

  @override
  Future<String> transcribeWav(
    Uint8List wavBytes, {
    required VoiceSttBackend preferredBackend,
    String? openAiApiKey,
    String? geminiApiKey,
  }) {
    final backend = preferredBackend == VoiceSttBackend.auto
        ? _automaticBackend(openAiApiKey, geminiApiKey)
        : preferredBackend;
    return switch (backend) {
      VoiceSttBackend.openai => _transcribeOpenAi(wavBytes, openAiApiKey),
      VoiceSttBackend.gemini => _transcribeGemini(wavBytes, geminiApiKey),
      VoiceSttBackend.localWhisper => _localWhisperWorker.transcribeWav(wavBytes),
      VoiceSttBackend.windows => _transcribeWindows(wavBytes),
      VoiceSttBackend.auto => throw StateError('Unresolved automatic backend.'),
    };
  }

  VoiceSttBackend _automaticBackend(
    String? openAiApiKey,
    String? geminiApiKey,
  ) {
    if (openAiApiKey?.trim().isNotEmpty ?? false) {
      return VoiceSttBackend.openai;
    }
    if (geminiApiKey?.trim().isNotEmpty ?? false) {
      return VoiceSttBackend.gemini;
    }
    if (_localWhisperWorker.isAvailable) {
      return VoiceSttBackend.localWhisper;
    }
    throw StateError(
      '음성 인식을 위해 OpenAI 또는 Gemini API 키를 연결하거나 로컬 Whisper STT를 설치해 주세요.',
    );
  }

  Future<String> _transcribeOpenAi(
    Uint8List wavBytes,
    String? apiKey,
  ) async {
    if (apiKey?.trim().isEmpty ?? true) {
      throw ArgumentError('An OpenAI API key is required.');
    }
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('https://api.openai.com/v1/audio/transcriptions'),
    )
      ..headers['Authorization'] = 'Bearer ${apiKey!.trim()}'
      ..fields['model'] = 'gpt-4o-mini-transcribe'
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          wavBytes,
          filename: 'speech.wav',
        ),
      );
    final response = await _httpClient.send(request);
    final body = await response.stream.bytesToString();
    _requireSuccess(response.statusCode, body, 'OpenAI transcription');
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['text'] is! String) {
      throw const FormatException('OpenAI response did not contain text.');
    }
    return (decoded['text'] as String).trim();
  }

  Future<String> _transcribeGemini(
    Uint8List wavBytes,
    String? apiKey,
  ) async {
    if (apiKey?.trim().isEmpty ?? true) {
      throw ArgumentError('A Gemini API key is required.');
    }
    final uri = Uri.https(
      'generativelanguage.googleapis.com',
      '/v1beta/models/gemini-2.5-flash:generateContent',
      {'key': apiKey!.trim()},
    );
    final response = await _httpClient.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'contents': [
          {
            'parts': [
              {
                'text': 'Transcribe this Korean or Japanese speech exactly. '
                    'Return ONLY the spoken transcript, with no commentary.',
              },
              {
                'inline_data': {
                  'mime_type': 'audio/wav',
                  'data': base64Encode(wavBytes),
                },
              },
            ],
          },
        ],
      }),
    );
    final responseBody = utf8.decode(response.bodyBytes, allowMalformed: true);
    _requireSuccess(response.statusCode, responseBody, 'Gemini transcription');
    final decoded = jsonDecode(responseBody);
    if (decoded is! Map) {
      throw const FormatException('Invalid Gemini response.');
    }
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      throw const FormatException('Gemini response did not contain a candidate.');
    }
    final candidate = candidates.first;
    final content = candidate is Map ? candidate['content'] : null;
    final parts = content is Map ? content['parts'] : null;
    if (parts is! List) {
      throw const FormatException('Gemini response did not contain transcript text.');
    }
    final text = parts
        .whereType<Map>()
        .map((part) => part['text'])
        .whereType<String>()
        .join();
    if (text.isEmpty) {
      throw const FormatException('Gemini response contained empty transcript text.');
    }
    return text.trim();
  }

  Future<String> _transcribeWindows(Uint8List wavBytes) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Windows speech recognition requires Windows.');
    }
    final directory = await Directory.systemTemp.createTemp('peachtalk-stt-');
    final wavFile = File('${directory.path}${Platform.pathSeparator}speech.wav');
    try {
      await wavFile.writeAsBytes(wavBytes, flush: true);
      const script = r'''
Add-Type -AssemblyName System.Speech
$engine = [System.Speech.Recognition.SpeechRecognitionEngine]::new()
try {
  $engine.LoadGrammar([System.Speech.Recognition.DictationGrammar]::new())
  $engine.SetInputToWaveFile($args[0])
  $result = $engine.Recognize()
  if ($null -ne $result) { [Console]::Out.Write($result.Text) }
} finally {
  $engine.Dispose()
}
''';
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
        wavFile.path,
      ]);
      if (result.exitCode != 0) {
        throw ProcessException(
          'powershell',
          const [],
          result.stderr.toString().trim(),
          result.exitCode,
        );
      }
      return result.stdout.toString().trim();
    } finally {
      try {
        await wavFile.delete();
      } on FileSystemException {
        // Best-effort cleanup; the containing temporary directory is next.
      }
      try {
        await directory.delete();
      } on FileSystemException {
        // The WAV file may still be briefly held by System.Speech.
      }
    }
  }

  static void _requireSuccess(int statusCode, String body, String operation) {
    if (statusCode >= 200 && statusCode < 300) return;
    throw HttpException('$operation failed ($statusCode): $body');
  }
}
