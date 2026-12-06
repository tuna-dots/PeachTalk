import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/platform/voice_audio_service.dart';
import '../../data/llm/memory_summarizer.dart';
import '../../data/llm/llm_provider.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/app_database.dart';
import '../../data/local/drift_repository.dart';
import '../../data/local/models/local_models.dart';
import '../../data/voice/dots_voice_bridge.dart';
import '../../data/voice/fish_audio_live_tts.dart';
import '../../data/voice/voice_llm_streamer.dart';
import '../../data/voice/voice_call_log_store.dart';
import '../../data/voice/voice_settings.dart';
import '../../data/voice/voice_stt_service.dart';
import 'voice_providers.dart' show resolveStudentCatalogPath;

export '../../data/voice/voice_call_log_store.dart' show VoiceTurnEntry;

enum VoiceCallPhase { idle, connecting, listening, thinking, speaking, error }

@immutable
@immutable
final class VoiceCallState {
  const VoiceCallState({
    this.phase = VoiceCallPhase.idle,
    this.language = VoiceLanguage.jp,
    this.micMuted = false,
    this.bargeInEnabled = true,
    this.speakerphoneEnabled = false,
    this.micLevel = 0,
    this.playbackLevel = 0,
    this.entries = const <VoiceTurnEntry>[],
    this.streamingSpoken = '',
    this.streamingSubtitle = '',
    this.statusMessage = '',
    this.errorMessage,
    this.resolvedPackName,
    this.fishModelInUse,
    this.hasMic = true,
    this.activeInputName = '',
    this.activeOutputName = '',
  });

  final VoiceCallPhase phase;
  final VoiceLanguage language;
  final bool micMuted;
  final bool bargeInEnabled;
  final bool speakerphoneEnabled;
  final double micLevel;
  final double playbackLevel;
  final List<VoiceTurnEntry> entries;
  final String streamingSpoken;
  final String streamingSubtitle;
  final String statusMessage;
  final String? errorMessage;
  final String? resolvedPackName;
  final String? fishModelInUse;
  final bool hasMic;
  final String activeInputName;
  final String activeOutputName;

  VoiceCallState copyWith({
    VoiceCallPhase? phase,
    VoiceLanguage? language,
    bool? micMuted,
    bool? bargeInEnabled,
    bool? speakerphoneEnabled,
    double? micLevel,
    double? playbackLevel,
    List<VoiceTurnEntry>? entries,
    String? streamingSpoken,
    String? streamingSubtitle,
    String? statusMessage,
    Object? errorMessage = _unchanged,
    Object? resolvedPackName = _unchanged,
    Object? fishModelInUse = _unchanged,
    bool? hasMic,
    String? activeInputName,
    String? activeOutputName,
  }) => VoiceCallState(
    phase: phase ?? this.phase,
    language: language ?? this.language,
    micMuted: micMuted ?? this.micMuted,
    bargeInEnabled: bargeInEnabled ?? this.bargeInEnabled,
    speakerphoneEnabled: speakerphoneEnabled ?? this.speakerphoneEnabled,
    micLevel: micLevel ?? this.micLevel,
    playbackLevel: playbackLevel ?? this.playbackLevel,
    entries: List<VoiceTurnEntry>.unmodifiable(entries ?? this.entries),
    streamingSpoken: streamingSpoken ?? this.streamingSpoken,
    streamingSubtitle: streamingSubtitle ?? this.streamingSubtitle,
    statusMessage: statusMessage ?? this.statusMessage,
    errorMessage: identical(errorMessage, _unchanged)
        ? this.errorMessage
        : errorMessage as String?,
    resolvedPackName: identical(resolvedPackName, _unchanged)
        ? this.resolvedPackName
        : resolvedPackName as String?,
    fishModelInUse: identical(fishModelInUse, _unchanged)
        ? this.fishModelInUse
        : fishModelInUse as String?,
    hasMic: hasMic ?? this.hasMic,
    activeInputName: activeInputName ?? this.activeInputName,
    activeOutputName: activeOutputName ?? this.activeOutputName,
  );

  static const Object _unchanged = Object();
}

final class VoiceCallController extends ChangeNotifier {
  VoiceCallController({
    required this.student,
    required this.chatRepository,
    required this.credentialStore,
    required this.bridge,
    required this.audioService,
    required this.tts,
    required this.sttService,
    required this.llmStreamer,
    VoiceCallLogStore? callLogStore,
    this.memorySummarizer,
    this.onMemoryRefresh,
    this.stopSttWorker,
  }) : callLogStore = callLogStore ?? VoiceCallLogStore();

  final Student student;
  final DriftRepository chatRepository;
  final SecureCredentialStore credentialStore;
  final DotsVoiceBridge bridge;
  final VoiceAudioService audioService;
  final FishAudioLiveTts tts;
  final VoiceSttService sttService;
  final VoiceLlmStreamer llmStreamer;
  final VoiceCallLogStore callLogStore;
  final MemorySummarizer? memorySummarizer;
  final Future<void> Function()? onMemoryRefresh;
  final Future<void> Function()? stopSttWorker;

  VoiceCallState _state = const VoiceCallState();
  VoiceCallState get state => _state;

  VoiceCallSettings? _settings;
  DotsVoiceDiscoveryResult? _discovery;
  ResolvedVoicePack? _voicePack;
  String _fishApiKey = '';
  String _fishModel = '';
  StreamSubscription<VoiceAudioEvent>? _eventSubscription;
  VoiceCancelToken? _cancelToken;
  FishAudioLiveSession? _ttsSession;
  int _turnSeq = 0;
  bool _sessionStarted = false;
  bool _disposed = false;
  final List<VoiceTurnEntry> _callSessionTurns = <VoiceTurnEntry>[];

  Future<void> startCall({bool startMuted = false}) async {
    _callSessionTurns.clear();
    _setState(_state.copyWith(
      phase: VoiceCallPhase.connecting,
      micMuted: startMuted,
      statusMessage: '연결하고 있어요…',
      errorMessage: null,
    ));
    try {
      final entries = await callLogStore.loadEntries(student.id);
      _setState(_state.copyWith(entries: entries));
      final settings = await credentialStore.loadVoiceSettings();
      _setState(_state.copyWith(
        speakerphoneEnabled:
            Platform.isAndroid && settings.outputDeviceId == 'speaker',
      ));
      final discovery = await bridge.discover(
        customDir: settings.customDotsVoiceDir,
      );
      final studentPath = await resolveStudentCatalogPath(student);
      final pack = discovery.resolveVoicePack(studentPath, _state.language);
      final apiKey = settings.fishApiKey.trim().isNotEmpty
          ? settings.fishApiKey.trim()
          : discovery.autoFishApiKey.trim();
      final model = settings.fishModel.trim().isNotEmpty
          ? settings.fishModel.trim()
          : discovery.autoFishModel.trim().isNotEmpty
          ? discovery.autoFishModel.trim()
          : 's2.1-pro-free';
      _settings = settings;
      _discovery = discovery;
      _voicePack = pack;
      _fishApiKey = apiKey;
      _fishModel = model;
      if (apiKey.isEmpty) {
        _fail('Fish Audio API 키가 없습니다. 음성 통화 설정에 API 키를 입력해 주세요.');
        return;
      }
      if (pack == null) {
        _fail('이 학생의 음성 팩을 찾지 못했습니다. Dots 음성 폴더와 학생 음성 팩을 확인해 주세요.');
        return;
      }
      await _eventSubscription?.cancel();
      _eventSubscription = audioService.events.listen(_handleAudioEvent);
      await audioService.startSession(
        captureMic: !startMuted,
        bargeInEnabled: settings.bargeInEnabled,
        bargeInSensitivity: settings.bargeInSensitivity,
        silenceEndMs: settings.silenceEndMs,
        inputDeviceId: settings.inputDeviceId,
        outputDeviceId: settings.outputDeviceId,
      );
      _sessionStarted = true;
      _setState(_state.copyWith(
        phase: VoiceCallPhase.listening,
        language: pack.language,
        bargeInEnabled: settings.bargeInEnabled,
        statusMessage: startMuted ? '마이크가 꺼져 있어요' : '듣고 있어요',
        resolvedPackName: pack.displayName,
        fishModelInUse: model,
        hasMic: !startMuted || _state.hasMic,
      ));
    } on Object catch (error) {
      _fail('음성 통화를 시작하지 못했습니다: $error');
    }
  }

  void _handleAudioEvent(VoiceAudioEvent event) {
    switch (event) {
      case VoiceSessionInfoEvent():
        _setState(_state.copyWith(
          activeInputName: event.inputName,
          activeOutputName: event.outputName,
        ));
      case VoiceLevelEvent():
        _setState(_state.copyWith(
          micLevel: event.micLevel,
          playbackLevel: event.playbackLevel,
        ));
      case VoiceBargeInEvent():
        unawaited(_cancelActiveTurn(stopAudio: false));
        _setState(_state.copyWith(
          phase: VoiceCallPhase.listening,
          statusMessage: '말을 끊고 듣고 있어요…',
          streamingSpoken: '',
          streamingSubtitle: '',
        ));
      case VoiceSpeechStartEvent():
        _setState(_state.copyWith(statusMessage: '듣고 있어요…'));
      case VoiceUtteranceEvent():
        unawaited(_transcribeAndReply(event));
      case VoicePlaybackFinishedEvent():
        if (_state.phase == VoiceCallPhase.speaking) {
          _setState(_state.copyWith(
            phase: VoiceCallPhase.listening,
            statusMessage: '듣고 있어요',
          ));
        }
      case VoiceAudioErrorEvent():
        if (_isMicError(event.message)) {
          _setState(_state.copyWith(
            hasMic: false,
            micMuted: true,
            statusMessage: '마이크 없이 채팅 입력으로 음성 대화를 이어갈 수 있습니다.',
          ));
        } else {
          _fail('오디오 오류가 발생했습니다: ${event.message}');
        }
    }
  }

  Future<void> _transcribeAndReply(VoiceUtteranceEvent event) async {
    var hasCloudSttKey = true;
    try {
      _setState(_state.copyWith(statusMessage: '음성을 인식하는 중…'));
      final ai = await credentialStore.loadSettings();
      final openAiKey = ai.mode == LlmProviderMode.byok &&
              ai.byok.preset == ByokPreset.openai
          ? ai.byok.apiKey
          : null;
      final geminiKey = ai.mode == LlmProviderMode.byok &&
              ai.byok.preset == ByokPreset.gemini
          ? ai.byok.apiKey
          : _discovery?.autoGeminiApiKey;
      hasCloudSttKey = (openAiKey?.trim().isNotEmpty ?? false) ||
          (geminiKey?.trim().isNotEmpty ?? false);
      final transcript = (await sttService.transcribeWav(
        event.wavBytes,
        preferredBackend: _settings?.sttBackend ?? VoiceSttBackend.auto,
        openAiApiKey: openAiKey,
        geminiApiKey: geminiKey,
      )).trim();
      if (transcript.isEmpty) {
        _setState(_state.copyWith(
          phase: VoiceCallPhase.listening,
          statusMessage: '목소리가 잘 들리지 않았어요. 다시 말씀해 주세요.',
        ));
        return;
      }
      await _addTeacherEntry(transcript);
      await _runReplyTurn(transcript);
    } on Object catch (error) {
      if (Platform.isAndroid && !hasCloudSttKey) {
        _setState(_state.copyWith(
          phase: VoiceCallPhase.listening,
          hasMic: true,
          statusMessage:
              'OpenAI/Gemini API 키가 없으면 하단의 음성 인식 버튼이나 채팅으로 말씀해 주세요.',
        ));
        return;
      }
      _fail('음성을 알아듣지 못했습니다: $error');
    }
  }

  Future<void> sendTextTurn(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await _cancelActiveTurn(stopAudio: true);
    await _addTeacherEntry(trimmed);
    await _runReplyTurn(trimmed);
  }

  Future<void> interruptNow() async {
    await _cancelActiveTurn(stopAudio: true);
    _setState(_state.copyWith(
      phase: VoiceCallPhase.listening,
      statusMessage: '듣고 있어요',
      streamingSpoken: '',
      streamingSubtitle: '',
    ));
  }

  Future<void> toggleMicMute() async {
    final muted = !_state.micMuted;
    if (!muted && !_state.hasMic) {
      final settings = _settings;
      if (settings == null) return;
      await audioService.stopSession();
      await audioService.startSession(
        captureMic: true,
        bargeInEnabled: _state.bargeInEnabled,
        bargeInSensitivity: settings.bargeInSensitivity,
        silenceEndMs: settings.silenceEndMs,
        inputDeviceId: settings.inputDeviceId,
        outputDeviceId: settings.outputDeviceId,
      );
      _sessionStarted = true;
      _setState(_state.copyWith(
        micMuted: false,
        hasMic: true,
        statusMessage: '듣고 있어요',
      ));
      return;
    }
    await audioService.setMicMuted(muted);
    _setState(_state.copyWith(micMuted: muted));
  }

  Future<void> toggleSpeakerphone() async {
    final next = !_state.speakerphoneEnabled;
    final outputName = await audioService.setSpeakerphone(next);
    _setState(_state.copyWith(
      speakerphoneEnabled: next,
      activeOutputName: outputName ?? _state.activeOutputName,
    ));
  }

  Future<void> recognizeWithAndroidNativeSpeech() async {
    final text = await audioService.recognizeNativeSpeech();
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) await sendTextTurn(trimmed);
  }

  Future<void> setLanguage(VoiceLanguage language) async {
    final discovery = _discovery;
    if (discovery == null) {
      _setState(_state.copyWith(language: language));
      return;
    }
    final studentPath = await resolveStudentCatalogPath(student);
    final pack = discovery.resolveVoicePack(studentPath, language);
    if (pack == null) {
      _fail('선택한 언어의 학생 음성 팩을 찾지 못했습니다.');
      return;
    }
    _voicePack = pack;
    _setState(_state.copyWith(
      language: pack.language,
      resolvedPackName: pack.displayName,
      errorMessage: null,
    ));
  }

  Future<void> setBargeInEnabled(bool enabled) async {
    final settings = _settings;
    if (settings == null) return;
    await audioService.updateConfig(
      bargeInEnabled: enabled,
      bargeInSensitivity: settings.bargeInSensitivity,
      silenceEndMs: settings.silenceEndMs,
    );
    _setState(_state.copyWith(bargeInEnabled: enabled));
  }

  Future<void> _runReplyTurn(String userText) async {
    final settings = _settings;
    final discovery = _discovery;
    final pack = _voicePack;
    if (settings == null || discovery == null || pack == null) return;
    final seq = ++_turnSeq;
    final token = VoiceCancelToken();
    _cancelToken = token;
    _setState(_state.copyWith(
      phase: VoiceCallPhase.thinking,
      statusMessage: '생각하고 있어요…',
      streamingSpoken: '',
      streamingSubtitle: '',
      errorMessage: null,
    ));
    try {
      final recent = await chatRepository.getRecentMessages(student.id);
      final teacherNotes = (await chatRepository.getTeacherProfile())?.sharedNotes ?? '';
      final voiceEntries = _state.entries.length <= 20
          ? _state.entries
          : _state.entries.sublist(_state.entries.length - 20);
      final promptMessages = <Message>[
        ...recent,
        ...voiceEntries.map((entry) => Message(
          id: entry.id,
          studentId: student.id,
          sender: entry.sender,
          content: '[음성 통화] ${entry.subtitleText.trim().isNotEmpty ? entry.subtitleText : entry.spokenText}',
          choicesJson: null,
          isRead: true,
          createdAt: entry.createdAt,
          updatedAt: entry.createdAt,
          isDeleted: false,
        )),
      ];
      if (token.isCancelled || seq != _turnSeq) return;
      final session = await tts.startSession(FishAudioVoiceRequest(
        apiKey: _fishApiKey,
        model: _fishModel,
        packFilePath: pack.path,
        voiceDirection: discovery.directionFor(pack.packKey, pack.language) ?? '',
        pronunciations: discovery.pronunciations,
      ));
      _ttsSession = session;
      var firstAudio = true;
      final audioDone = session.pcmStream.forEach((chunk) async {
        if (token.isCancelled || seq != _turnSeq) return;
        if (firstAudio) {
          firstAudio = false;
          _setState(_state.copyWith(
            phase: VoiceCallPhase.speaking,
            statusMessage: '말하고 있어요…',
          ));
        }
        await audioService.pushPcm(chunk);
      });
      final spoken = StringBuffer();
      final subtitle = StringBuffer();
      await for (final chunk in llmStreamer.streamReply(
        student: student,
        recentMessages: promptMessages,
        teacherNotes: teacherNotes,
        language: pack.language,
        voiceDirection: discovery.directionFor(pack.packKey, pack.language),
        cancelToken: token,
      )) {
        if (token.isCancelled || seq != _turnSeq) return;
        if (chunk.spokenDelta.isNotEmpty) {
          spoken.write(chunk.spokenDelta);
          session.addText(chunk.spokenDelta);
        }
        subtitle.write(chunk.subtitleDelta);
        _setState(_state.copyWith(
          streamingSpoken: spoken.toString(),
          streamingSubtitle: subtitle.toString(),
        ));
      }
      if (token.isCancelled || seq != _turnSeq) return;
      await session.finishText();
      await audioDone;
      if (token.isCancelled || seq != _turnSeq) return;
      await audioService.finishPlayback();
      final spokenText = spoken.toString().trim();
      final subtitleText = subtitle.toString().trim();
      final entry = VoiceTurnEntry(
        id: 'voice-student-$seq-${DateTime.now().microsecondsSinceEpoch}',
        sender: MessageSender.student.name,
        spokenText: spokenText,
        subtitleText: subtitleText,
        createdAt: DateTime.now().toUtc(),
      );
      await _appendEntry(entry);
      _setState(_state.copyWith(
        streamingSpoken: '',
        streamingSubtitle: '',
      ));
    } on Object catch (error) {
      if (!token.isCancelled && seq == _turnSeq) {
        _fail('답변을 재생하지 못했습니다: $error');
      }
    } finally {
      if (seq == _turnSeq) {
        _ttsSession = null;
      }
      if (identical(_cancelToken, token)) _cancelToken = null;
    }
  }

  Future<void> _addTeacherEntry(String text) async {
    final now = DateTime.now().toUtc();
    await _appendEntry(
      VoiceTurnEntry(
        id: 'voice-teacher-${now.microsecondsSinceEpoch}',
        sender: MessageSender.teacher.name,
        spokenText: text,
        subtitleText: text,
        createdAt: now,
      ),
    );
  }

  Future<void> _appendEntry(VoiceTurnEntry entry) async {
    final entries = <VoiceTurnEntry>[..._state.entries, entry];
    final retained = entries.length <= VoiceCallLogStore.maxEntries
        ? entries
        : entries.sublist(entries.length - VoiceCallLogStore.maxEntries);
    _callSessionTurns.add(entry);
    _setState(_state.copyWith(entries: retained));
    await callLogStore.saveEntries(student.id, retained);
  }

  Future<void> clearCallLog() async {
    _callSessionTurns.clear();
    _setState(_state.copyWith(entries: const <VoiceTurnEntry>[]));
    await callLogStore.clearEntries(student.id);
  }

  Future<void> _cancelActiveTurn({required bool stopAudio}) async {
    _turnSeq++;
    _cancelToken?.cancel();
    _cancelToken = null;
    final session = _ttsSession;
    _ttsSession = null;
    await session?.cancel();
    if (stopAudio && _sessionStarted) await audioService.stopPlayback();
  }

  Future<void> endCall() async {
    await _cancelActiveTurn(stopAudio: true);
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    if (_sessionStarted) await audioService.stopSession();
    _sessionStarted = false;
    await _stopLocalSttWorker();
    if ((_settings?.saveCallToChatHistory ?? true) &&
        _callSessionTurns.isNotEmpty &&
        memorySummarizer != null) {
      await _refreshStudentMemory(List<VoiceTurnEntry>.of(_callSessionTurns));
      _callSessionTurns.clear();
    }
    _setState(_state.copyWith(
      phase: VoiceCallPhase.idle,
      statusMessage: '',
      micLevel: 0,
      playbackLevel: 0,
    ));
  }

  Future<void> _refreshStudentMemory(List<VoiceTurnEntry> turns) async {
    try {
      await memorySummarizer!.summarizeVoiceTurns(
        student.id,
        turns.map((entry) => LlmPromptMessage(
          sender: entry.sender,
          content: entry.subtitleText.trim().isNotEmpty
              ? entry.subtitleText
              : entry.spokenText,
        )).toList(growable: false),
      );
      await onMemoryRefresh?.call();
    } on Object {
      // Memory refresh is best-effort and must never prevent call teardown.
    }
  }

  Future<void> _stopLocalSttWorker() async {
    try {
      await stopSttWorker?.call();
    } on Object {
      // A worker may already have exited; call teardown must remain reliable.
    }
  }

  bool _isMicError(String message) {
    final value = message.toLowerCase();
    return value.contains('mic') ||
        value.contains('microphone') ||
        value.contains('capture') ||
        value.contains('마이크');
  }

  void _fail(String message) {
    _setState(_state.copyWith(
      phase: VoiceCallPhase.error,
      errorMessage: message,
      statusMessage: '',
    ));
  }

  void _setState(VoiceCallState value) {
    if (_disposed) return;
    _state = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _turnSeq++;
    _cancelToken?.cancel();
    unawaited(_ttsSession?.cancel());
    unawaited(_eventSubscription?.cancel());
    if (_sessionStarted) unawaited(audioService.stopSession());
    unawaited(_stopLocalSttWorker());
    super.dispose();
  }
}
