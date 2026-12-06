import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/voice_audio_service.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/app_database.dart';
import '../../data/local/seed/initial_seed.dart';
import '../../data/voice/dots_voice_bridge.dart';
import '../../data/voice/fish_audio_live_tts.dart';
import '../../data/voice/voice_llm_streamer.dart';
import '../../data/voice/voice_settings.dart';
import '../../data/voice/voice_stt_service.dart';
import '../settings/settings_providers.dart';
import 'voice_feature_flag.dart';

final voiceAudioServiceProvider = Provider<VoiceAudioService>(
  (ref) => PlatformVoiceAudioService(),
);

final dotsVoiceBridgeProvider = Provider<DotsVoiceBridge>((ref) {
  final audioService = ref.watch(voiceAudioServiceProvider);
  return DotsVoiceBridge(
    androidVoiceDirsLocator: audioService.getAndroidVoiceDirs,
    dpapiUnprotector: audioService.unprotectDpapi,
    runningProcessLocator: () =>
        audioService.findRunningProcessPath('DotsVoice.exe'),
  );
});

final voiceAudioDevicesProvider = FutureProvider<VoiceAudioDeviceList>(
  (ref) => ref.read(voiceAudioServiceProvider).listAudioDevices(),
);

final fishAudioLiveTtsProvider = Provider<FishAudioLiveTts>(
  (ref) => FishAudioLiveTts(),
);

final voiceSttServiceProvider = Provider<VoiceSttService>((ref) {
  final service = MultiBackendVoiceSttService();
  ref.onDispose(service.close);
  return service;
});

final voiceLlmStreamerProvider = Provider<VoiceLlmStreamer>(
  (ref) => VoiceLlmStreamer(
    credentialStore: ref.watch(secureCredentialStoreProvider),
    oauthProvider: ref.watch(chatGptOAuthProvider),
  ),
);

final voiceCallSettingsProvider = FutureProvider<VoiceCallSettings>(
  (ref) => ref.watch(secureCredentialStoreProvider).loadVoiceSettings(),
);

final dotsVoiceDiscoveryProvider = FutureProvider<DotsVoiceDiscoveryResult>(
  (ref) async {
    final settings = await ref.watch(voiceCallSettingsProvider.future);
    return ref
        .watch(dotsVoiceBridgeProvider)
        .discover(customDir: settings.customDotsVoiceDir);
  },
);

class ChatAutoVoiceStudentIdsNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const <String>{};

  void setEnabled(String studentId, bool enabled) {
    state = enabled
        ? Set<String>.unmodifiable({...state, studentId})
        : Set<String>.unmodifiable(state.where((id) => id != studentId));
  }

  void toggle(String studentId) => setEnabled(studentId, !state.contains(studentId));
}

final chatAutoVoiceStudentIdsProvider =
    NotifierProvider<ChatAutoVoiceStudentIdsNotifier, Set<String>>(
      ChatAutoVoiceStudentIdsNotifier.new,
    );

final chatAutoVoicePlayerProvider = Provider<ChatAutoVoicePlayer>((ref) {
  final player = ChatAutoVoicePlayer(
    credentialStore: ref.watch(secureCredentialStoreProvider),
    bridge: ref.watch(dotsVoiceBridgeProvider),
    tts: ref.watch(fishAudioLiveTtsProvider),
    audioService: ref.watch(voiceAudioServiceProvider),
  );
  ref.onDispose(player.dispose);
  return player;
});

final class ChatAutoVoicePlayer {
  ChatAutoVoicePlayer({
    required this._credentialStore,
    required this._bridge,
    required this._tts,
    required this._audioService,
  });

  final SecureCredentialStore _credentialStore;
  final DotsVoiceBridge _bridge;
  final FishAudioLiveTts _tts;
  final VoiceAudioService _audioService;
  int _playSeq = 0;
  bool _sessionStarted = false;

  Future<void> play(Student student, String text) =>
      _play(student, text, suppressErrors: true);

  Future<void> _play(
    Student student,
    String text, {
    required bool suppressErrors,
  }) async {
    final trimmed = text.trim();
    if (!isVoiceCallAvailable || trimmed.isEmpty) return;
    final seq = ++_playSeq;
    await _stopAudio();
    try {
      final settings = await _credentialStore.loadVoiceSettings();
      final discovery = await _bridge.discover(
        customDir: settings.customDotsVoiceDir,
      );
      final apiKey = settings.fishApiKey.trim().isNotEmpty
          ? settings.fishApiKey.trim()
          : discovery.autoFishApiKey.trim();
      final studentPath = await resolveStudentCatalogPath(student);
      final pack = discovery.resolveVoicePack(
        studentPath,
        settings.preferredLanguage,
      );
      if (seq != _playSeq || apiKey.isEmpty || pack == null) return;
      await _audioService.startSession(
        captureMic: false,
        bargeInEnabled: false,
        bargeInSensitivity: settings.bargeInSensitivity,
        silenceEndMs: settings.silenceEndMs,
        outputDeviceId: settings.outputDeviceId,
      );
      _sessionStarted = true;
      final model = settings.fishModel.trim().isNotEmpty
          ? settings.fishModel.trim()
          : discovery.autoFishModel.trim().isNotEmpty
          ? discovery.autoFishModel.trim()
          : 's2.1-pro-free';
      await for (final pcm in _tts.synthesizeText(
        trimmed,
        FishAudioVoiceRequest(
          apiKey: apiKey,
          model: model,
          packFilePath: pack.path,
          voiceDirection: discovery.directionFor(pack.packKey, pack.language) ?? '',
          pronunciations: discovery.pronunciations,
        ),
      )) {
        if (seq != _playSeq) return;
        await _audioService.pushPcm(pcm);
      }
      if (seq == _playSeq) await _audioService.finishPlayback();
    } on Object catch (_) {
      // Auto voice is an optional chat enhancement; chat must remain unaffected.
      if (!suppressErrors) rethrow;
    }
  }

  Future<void> speakReply(Student student, String text) => play(student, text);

  Future<void> playTest(Student student, String text) =>
      _play(student, text, suppressErrors: false);

  Future<void> stop() async {
    _playSeq++;
    await _stopAudio();
  }

  Future<void> _stopAudio() async {
    if (!_sessionStarted) return;
    try {
      await _audioService.stopPlayback();
    } on Object {
      // The native session may already have ended.
    }
  }

  void dispose() {
    _playSeq++;
    if (_sessionStarted) unawaited(_audioService.stopSession());
  }
}

Future<String> resolveStudentCatalogPath(Student student) async {
  try {
    final catalog = await loadStudentCatalog();
    for (final entry in catalog) {
      if (entry.name.trim() == student.name.trim()) return entry.path;
    }
  } on Object {
    // Imported/custom students may not exist in the bundled catalog.
  }
  return student.name;
}
