import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../llm/in_character_refusal.dart';
import '../llm/providers/byok_llm_provider.dart';
import '../llm/providers/chatgpt_oauth_provider.dart';
import '../llm/providers/local_cli_llm_provider.dart';
import '../llm/secure_credential_store.dart';
import '../local/app_database.dart';
import 'voice_settings.dart';

typedef ChatMessage = Message;

class VoiceCancelToken {
  bool _isCancelled = false;
  final List<VoidCallback> _callbacks = <VoidCallback>[];

  bool get isCancelled => _isCancelled;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final callbacks = List<VoidCallback>.of(_callbacks);
    _callbacks.clear();
    for (final callback in callbacks) {
      callback();
    }
  }

  void onCancel(VoidCallback callback) {
    if (_isCancelled) {
      callback();
    } else {
      _callbacks.add(callback);
    }
  }
}

class VoiceLlmChunk {
  const VoiceLlmChunk({this.spokenDelta = '', this.subtitleDelta = ''});

  final String spokenDelta;
  final String subtitleDelta;
}

class VoiceLlmStreamer {
  VoiceLlmStreamer({
    required this.credentialStore,
    ChatGptOAuthProvider? oauthProvider,
  }) : oauthProvider =
           oauthProvider ?? ChatGptOAuthProvider(credentialStore: credentialStore);

  final SecureCredentialStore credentialStore;
  final ChatGptOAuthProvider oauthProvider;

  Stream<VoiceLlmChunk> streamReply({
    required Student student,
    required List<ChatMessage> recentMessages,
    required String teacherNotes,
    required VoiceLanguage language,
    String? voiceDirection,
    required VoiceCancelToken cancelToken,
  }) async* {
    if (cancelToken.isCancelled) return;
    final settings = await credentialStore.loadSettings();
    if (cancelToken.isCancelled) return;
    final prompt = _buildPrompt(
      student: student,
      recentMessages: recentMessages,
      teacherNotes: teacherNotes,
      memoryText: _studentMemoryText(student),
      includeFanonMemes: settings.includeFanonMemes,
      language: language,
      voiceDirection: voiceDirection,
    );

    var emittedSpoken = false;
    final completeReply = StringBuffer();
    final parser = _VoiceDeltaParser(language);
    try {
      final raw = switch (settings.mode) {
        LlmProviderMode.chatgptOAuth => _streamChatGpt(
            prompt,
            settings.oauth,
            cancelToken,
          ),
        LlmProviderMode.byok => _streamByok(
            prompt,
            settings.byok,
            cancelToken,
          ),
        LlmProviderMode.localCli => _streamLocalCli(
            prompt,
            settings.localCli,
            cancelToken,
          ),
        LlmProviderMode.mock => _streamMock(language),
      };

      await for (final delta in raw) {
        if (cancelToken.isCancelled) return;
        completeReply.write(delta);
        for (final chunk in parser.add(delta)) {
          if (chunk.spokenDelta.isNotEmpty) emittedSpoken = true;
          yield chunk;
        }
      }
      if (cancelToken.isCancelled) return;
      for (final chunk in parser.close()) {
        if (chunk.spokenDelta.isNotEmpty) emittedSpoken = true;
        yield chunk;
      }

      if (!emittedSpoken && isRoboticAiRefusalText(completeReply.toString())) {
        yield _refusalChunk(student, language);
      }
    } catch (error) {
      if (cancelToken.isCancelled) return;
      if (!emittedSpoken && isSafetyBlockError(error)) {
        yield _refusalChunk(student, language);
        return;
      }
      rethrow;
    }
  }

  String _buildPrompt({
    required Student student,
    required List<ChatMessage> recentMessages,
    required String teacherNotes,
    required String memoryText,
    required bool includeFanonMemes,
    required VoiceLanguage language,
    required String? voiceDirection,
  }) {
    final history = recentMessages
        .where((message) => message.content.trim().isNotEmpty)
        .map((message) {
          final speaker = message.sender.trim().toLowerCase() == 'student'
              ? student.name
              : '선생님';
          return '$speaker: ${message.content.trim()}';
        })
        .join('\n');
    final direction = voiceDirection?.trim() ?? '';
    final outputRule = language == VoiceLanguage.jp
        ? '자연스러운 일본어 대사만 먼저 쓰고, 다음 줄에 정확히 ---KO---를 쓴 뒤, 간결한 한국어 자막을 써. 그 밖의 텍스트는 절대 출력하지 마.'
        : '자연스러운 한국어 대사만 출력해.';
    return <String>[
      '너는 ${student.name}이며, 선생님과 실제 전화 통화 중이다.',
      '[캐릭터 설정]\n${student.systemPrompt.trim()}',
      if (student.typingStyle.trim().isNotEmpty)
        '[말투 참고]\n${student.typingStyle.trim()}',
      if (includeFanonMemes && student.fanonMemePrompt.trim().isNotEmpty)
        '[활성화된 팬덤 설정]\n${student.fanonMemePrompt.trim()}',
      if (memoryText.isNotEmpty) '[기억]\n$memoryText',
      '[현재 감정]\n${student.moodState.trim()}'
          '${student.moodNote.trim().isEmpty ? '' : ' — ${student.moodNote.trim()}'}',
      if (teacherNotes.trim().isNotEmpty) '[선생님 메모]\n${teacherNotes.trim()}',
      if (history.isNotEmpty) '[최근 대화]\n$history',
      if (direction.isNotEmpty) '[이번 통화 연기 방향]\n$direction',
      '[응답 규칙]\n'
          '- 생동감 있고 짧은, 실제 전화 말투의 자연스러운 1~2문장으로 답해.\n'
          '- 마크다운, 별표, 행동·무대 지문, JSON, 이모지는 쓰지 마.\n'
          '- 캐릭터를 절대 깨지 말고 AI·모델·정책 같은 로봇식 변명이나 면책 문구를 말하지 마.\n'
          '- 불편하거나 허용할 수 없는 부탁에도 침묵하지 마. 캐릭터다운 불편함, 부끄러움 또는 짜증을 자연스럽게 드러내고 단호히 거절해.\n'
          '- $outputRule',
    ].join('\n\n');
  }

  String _studentMemoryText(Student student) {
    try {
      final value = (student as dynamic).memoryText;
      return value is String ? value.trim() : '';
    } catch (_) {
      return '';
    }
  }

  Stream<String> _streamChatGpt(
    String prompt,
    ChatGptOAuthCredentials initialCredentials,
    VoiceCancelToken cancelToken,
  ) async* {
    var credentials = initialCredentials;
    if (credentials.isExpired(DateTime.now().toUtc())) {
      await oauthProvider.fetchAvailableModels();
      credentials = (await credentialStore.loadSettings()).oauth;
    }
    if (!credentials.isSignedIn) {
      throw const LlmException('ChatGPT 로그인이 필요합니다.');
    }
    final client = http.Client();
    cancelToken.onCancel(client.close);
    final request = http.Request(
      'POST',
      Uri.parse('https://api.openai.com/v1/responses'),
    )
      ..headers.addAll({
        HttpHeaders.authorizationHeader: 'Bearer ${credentials.accessToken}',
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.acceptHeader: 'text/event-stream',
      })
      ..body = jsonEncode({
        'model': credentials.model.isEmpty ? 'gpt-5-codex' : credentials.model,
        'instructions': prompt,
        'input': const [
          {'role': 'user', 'content': '지금 전화 대화를 이어서 답해.'},
        ],
        'store': false,
        'stream': true,
      });
    try {
      yield* _sendSse(
        client,
        request,
        cancelToken,
        (event) => event['type'] == 'response.output_text.delta'
            ? event['delta'] as String?
            : null,
      );
    } finally {
      client.close();
    }
  }

  Stream<String> _streamByok(
    String prompt,
    ByokConfig config,
    VoiceCancelToken cancelToken,
  ) async* {
    if (!config.isConfigured) {
      throw const LlmException('BYOK 엔드포인트, 모델, API 키 설정을 확인해 주세요.');
    }
    final anthropic = config.preset == ByokPreset.claude;
    final base = config.baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final suffix = anthropic ? '/messages' : '/chat/completions';
    final uri = Uri.parse(base.endsWith(suffix) ? base : '$base$suffix');
    final client = http.Client();
    cancelToken.onCancel(client.close);
    final request = http.Request('POST', uri)
      ..headers.addAll({
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.acceptHeader: 'text/event-stream',
        if (anthropic) ...{
          'x-api-key': config.apiKey.trim(),
          'anthropic-version': '2023-06-01',
        } else if (config.apiKey.trim().isNotEmpty)
          HttpHeaders.authorizationHeader: 'Bearer ${config.apiKey.trim()}',
      })
      ..body = jsonEncode(
        anthropic
            ? {
                'model': config.model.trim(),
                'max_tokens': 512,
                'system': prompt,
                'messages': const [
                  {'role': 'user', 'content': '지금 전화 대화를 이어서 답해.'},
                ],
                'stream': true,
              }
            : {
                'model': config.model.trim(),
                'messages': [
                  {'role': 'system', 'content': prompt},
                  {'role': 'user', 'content': '지금 전화 대화를 이어서 답해.'},
                ],
                'stream': true,
              },
      );
    try {
      yield* _sendSse(client, request, cancelToken, (event) {
        if (anthropic) {
          if (event['type'] != 'content_block_delta') return null;
          final delta = event['delta'];
          return delta is Map && delta['type'] == 'text_delta'
              ? delta['text'] as String?
              : null;
        }
        final choices = event['choices'];
        if (choices is! List || choices.isEmpty || choices.first is! Map) {
          return null;
        }
        final delta = (choices.first as Map)['delta'];
        return delta is Map ? delta['content'] as String? : null;
      });
    } finally {
      client.close();
    }
  }

  Stream<String> _sendSse(
    http.Client client,
    http.Request request,
    VoiceCancelToken cancelToken,
    String? Function(Map<dynamic, dynamic> event) extract,
  ) async* {
    final response = await client.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throw LlmException('LLM 요청에 실패했습니다. (HTTP ${response.statusCode}) $body');
    }
    await for (final line in response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (cancelToken.isCancelled) return;
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;
      final decoded = jsonDecode(data);
      if (decoded is! Map) continue;
      final text = extract(decoded);
      if (text != null && text.isNotEmpty) yield text;
    }
  }

  Stream<String> _streamLocalCli(
    String prompt,
    LocalCliConfig config,
    VoiceCancelToken cancelToken,
  ) async* {
    if (!config.isConfigured) {
      throw const LlmException('로컬 CLI 실행 명령을 입력해 주세요.');
    }
    if (config.preset == LocalCliPreset.copilot) {
      yield* _streamCopilotCli(prompt, config, cancelToken);
      return;
    }
    final args = splitCliArguments(config.arguments);
    _appendCliModel(args, config);
    final usesPlaceholder = args.any((arg) => arg.contains('{prompt}'));
    final resolvedArgs = args
        .map((arg) => arg.replaceAll('{prompt}', prompt))
        .toList(growable: false);
    final process = await Process.start(
      config.executable.trim(),
      resolvedArgs,
      runInShell: Platform.isWindows,
    );
    cancelToken.onCancel(() => process.kill());
    if (cancelToken.isCancelled) {
      process.kill();
      return;
    }
    final stderrFuture = utf8.decoder.bind(process.stderr).join();
    if (!usesPlaceholder) process.stdin.write(prompt);
    await process.stdin.close();
    await for (final chunk in process.stdout.transform(utf8.decoder)) {
      if (cancelToken.isCancelled) return;
      if (chunk.isNotEmpty) yield chunk;
    }
    final exitCode = await process.exitCode;
    final stderrText = await stderrFuture;
    if (!cancelToken.isCancelled && exitCode != 0) {
      throw LlmException(
        'CLI 실행이 종료 코드 $exitCode로 실패했습니다.'
        '${stderrText.trim().isEmpty ? '' : ' ${stderrText.trim()}'}',
      );
    }
  }

  Stream<String> _streamCopilotCli(
    String prompt,
    LocalCliConfig config,
    VoiceCancelToken cancelToken,
  ) async* {
    if (cancelToken.isCancelled) return;
    final process = await startCopilotCli(
      config.executable.trim(),
      copilotCliArguments(config.model),
    );
    cancelToken.onCancel(() => process.kill());
    final stderr = process.stderr.transform(utf8.decoder).join();
    try {
      if (cancelToken.isCancelled) return;
      process.stdin.add(utf8.encode(copilotCliPrompt(prompt)));
      await process.stdin.close();
      await for (final chunk in process.stdout.transform(utf8.decoder)) {
        if (cancelToken.isCancelled) return;
        if (chunk.isNotEmpty) yield chunk;
      }
      final exitCode = await process.exitCode;
      final stderrText = (await stderr).trim();
      if (!cancelToken.isCancelled && exitCode != 0) {
        throw LlmException(
          'GitHub Copilot CLI 실행이 종료 코드 $exitCode로 실패했습니다.'
          '${stderrText.isEmpty ? '' : ' $stderrText'}',
        );
      }
    } finally {
      process.kill();
    }
  }

  void _appendCliModel(List<String> args, LocalCliConfig config) {
    final model = config.model.trim();
    if (model.isEmpty || args.contains('--model') || args.contains('-m')) {
      return;
    }
    switch (config.preset) {
      case LocalCliPreset.claude:
        args.addAll(['--model', model]);
      case LocalCliPreset.codex:
      case LocalCliPreset.gemini:
        args.addAll(['-m', model]);
      case LocalCliPreset.custom:
      case LocalCliPreset.copilot:
        break;
    }
  }

  Stream<String> _streamMock(VoiceLanguage language) async* {
    yield language == VoiceLanguage.jp
        ? 'うん、先生の声が聞けて嬉しい。今日はどうしたの？\n---KO---\n응, 선생님 목소리를 들어서 기뻐. 오늘은 무슨 일이야?'
        : '응, 선생님 목소리를 들어서 기뻐. 오늘은 무슨 일이야?';
  }

  VoiceLlmChunk _refusalChunk(Student student, VoiceLanguage language) {
    final refusal = buildInCharacterVoiceRefusal(student, language);
    return VoiceLlmChunk(
      spokenDelta: refusal.spoken,
      subtitleDelta: refusal.koreanSubtitle,
    );
  }
}

final class _VoiceDeltaParser {
  _VoiceDeltaParser(this.language);

  static const marker = '---KO---';
  final VoiceLanguage language;
  String _pending = '';
  bool _subtitle = false;

  Iterable<VoiceLlmChunk> add(String delta) sync* {
    if (delta.isEmpty) return;
    if (language == VoiceLanguage.kr) {
      yield VoiceLlmChunk(spokenDelta: delta, subtitleDelta: delta);
      return;
    }
    if (_subtitle) {
      yield VoiceLlmChunk(subtitleDelta: delta);
      return;
    }
    _pending += delta;
    final markerIndex = _pending.indexOf(marker);
    if (markerIndex >= 0) {
      final spoken = _pending.substring(0, markerIndex);
      final subtitle = _pending.substring(markerIndex + marker.length);
      _pending = '';
      _subtitle = true;
      if (spoken.isNotEmpty) yield VoiceLlmChunk(spokenDelta: spoken);
      if (subtitle.isNotEmpty) yield VoiceLlmChunk(subtitleDelta: subtitle);
      return;
    }
    final safeLength = _pending.length - (marker.length - 1);
    if (safeLength > 0) {
      final safe = _pending.substring(0, safeLength);
      _pending = _pending.substring(safeLength);
      yield VoiceLlmChunk(spokenDelta: safe);
    }
  }

  Iterable<VoiceLlmChunk> close() sync* {
    if (_pending.isEmpty) return;
    if (_subtitle) {
      yield VoiceLlmChunk(subtitleDelta: _pending);
    } else {
      yield VoiceLlmChunk(spokenDelta: _pending);
    }
    _pending = '';
  }
}
