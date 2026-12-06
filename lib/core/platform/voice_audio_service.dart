import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

sealed class VoiceAudioEvent {
  const VoiceAudioEvent();
}

final class VoiceAudioDevice {
  const VoiceAudioDevice({
    required this.id,
    required this.name,
    required this.isDefault,
  });

  final String id;
  final String name;
  final bool isDefault;
}

final class VoiceAudioDeviceList {
  const VoiceAudioDeviceList({required this.inputs, required this.outputs});

  final List<VoiceAudioDevice> inputs;
  final List<VoiceAudioDevice> outputs;
}

final class VoicePackImportResult {
  const VoicePackImportResult({
    required this.importedCount,
    required this.targetDir,
  });

  final int importedCount;
  final String targetDir;
}

final class VoiceSessionInfoEvent extends VoiceAudioEvent {
  const VoiceSessionInfoEvent({
    required this.inputName,
    required this.outputName,
  });

  final String inputName;
  final String outputName;
}

final class VoiceLevelEvent extends VoiceAudioEvent {
  const VoiceLevelEvent({
    required this.micLevel,
    required this.playbackLevel,
    required this.isUserSpeaking,
    required this.isPlaying,
  });

  final double micLevel;
  final double playbackLevel;
  final bool isUserSpeaking;
  final bool isPlaying;
}

final class VoiceBargeInEvent extends VoiceAudioEvent {
  const VoiceBargeInEvent();
}

final class VoiceSpeechStartEvent extends VoiceAudioEvent {
  const VoiceSpeechStartEvent();
}

final class VoiceUtteranceEvent extends VoiceAudioEvent {
  const VoiceUtteranceEvent(this.wavBytes);

  final Uint8List wavBytes;
}

final class VoicePlaybackFinishedEvent extends VoiceAudioEvent {
  const VoicePlaybackFinishedEvent();
}

final class VoiceAudioErrorEvent extends VoiceAudioEvent {
  const VoiceAudioErrorEvent(this.message);

  final String message;
}

abstract interface class VoiceAudioService {
  bool get isSupported;

  Stream<VoiceAudioEvent> get events;

  Future<void> startSession({
    required bool captureMic,
    required bool bargeInEnabled,
    required double bargeInSensitivity,
    required int silenceEndMs,
    String inputDeviceId = '',
    String outputDeviceId = '',
  });

  Future<VoiceAudioDeviceList> listAudioDevices();
  Future<String?> unprotectDpapi(String base64Ciphertext);
  Future<String?> findRunningProcessPath(String executableName);
  Future<String?> setSpeakerphone(bool enabled);
  Future<List<String>> getAndroidVoiceDirs();
  Future<VoicePackImportResult?> importVoicePackModule();
  Future<int> clearVoicePackModule();
  Future<String> recognizeNativeSpeech();

  Future<void> setMicMuted(bool muted);

  Future<void> updateConfig({
    required bool bargeInEnabled,
    required double bargeInSensitivity,
    required int silenceEndMs,
  });

  Future<void> pushPcm(Uint8List pcmBytes);
  Future<void> finishPlayback();
  Future<void> stopPlayback();
  Future<void> stopSession();
}

final class PlatformVoiceAudioService implements VoiceAudioService {
  PlatformVoiceAudioService({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel('peachtalk/voice_audio'),
        _eventChannel = eventChannel ??
            const EventChannel('peachtalk/voice_audio_events');

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  Stream<VoiceAudioEvent>? _events;

  @override
  bool get isSupported => Platform.isWindows || Platform.isAndroid;

  @override
  Stream<VoiceAudioEvent> get events =>
      _events ??= _eventChannel.receiveBroadcastStream().map(_decodeEvent);

  @override
  Future<void> startSession({
    required bool captureMic,
    required bool bargeInEnabled,
    required double bargeInSensitivity,
    required int silenceEndMs,
    String inputDeviceId = '',
    String outputDeviceId = '',
  }) async {
    await _methodChannel.invokeMethod<void>('startSession', {
      'captureMic': captureMic,
      'bargeInEnabled': bargeInEnabled,
      'sensitivity': bargeInSensitivity,
      'silenceEndMs': silenceEndMs,
      'inputDeviceId': inputDeviceId,
      'outputDeviceId': outputDeviceId,
    });
  }

  @override
  Future<VoiceAudioDeviceList> listAudioDevices() async {
    final raw = await _methodChannel
        .invokeMapMethod<String, dynamic>('listAudioDevices');
    VoiceAudioDevice decode(dynamic value) {
      final map = Map<dynamic, dynamic>.from(value as Map);
      return VoiceAudioDevice(
        id: map['id'] as String,
        name: map['name'] as String,
        isDefault: map['isDefault'] as bool,
      );
    }

    return VoiceAudioDeviceList(
      inputs: (raw?['inputs'] as List? ?? const []).map(decode).toList(),
      outputs: (raw?['outputs'] as List? ?? const []).map(decode).toList(),
    );
  }

  @override
  Future<String?> unprotectDpapi(String base64Ciphertext) async {
    final value = await _methodChannel.invokeMethod<String>(
      'unprotectDpapi',
      base64Ciphertext,
    );
    return value == null || value.isEmpty ? null : value;
  }

  @override
  Future<String?> findRunningProcessPath(String executableName) async {
    final value = await _methodChannel.invokeMethod<String>(
      'findRunningProcessPath',
      executableName,
    );
    return value == null || value.isEmpty ? null : value;
  }

  @override
  Future<String?> setSpeakerphone(bool enabled) async {
    if (!Platform.isAndroid) return null;
    return _methodChannel.invokeMethod<String>(
      'setSpeakerphone',
      {'enabled': enabled},
    );
  }

  @override
  Future<List<String>> getAndroidVoiceDirs() async {
    if (!Platform.isAndroid) return const [];
    final values = await _methodChannel.invokeListMethod<String>(
      'getAndroidVoiceDirs',
    );
    return values ?? const [];
  }

  @override
  Future<VoicePackImportResult?> importVoicePackModule() async {
    if (!Platform.isAndroid) return null;
    final value = await _methodChannel.invokeMapMethod<String, dynamic>(
      'importVoicePackModule',
    );
    if (value == null) return null;
    return VoicePackImportResult(
      importedCount: value['importedCount'] as int,
      targetDir: value['targetDir'] as String,
    );
  }

  @override
  Future<int> clearVoicePackModule() async {
    if (!Platform.isAndroid) return 0;
    return await _methodChannel.invokeMethod<int>('clearVoicePackModule') ?? 0;
  }

  @override
  Future<String> recognizeNativeSpeech() async {
    if (!Platform.isAndroid) return '';
    return await _methodChannel.invokeMethod<String>('recognizeNativeSpeech') ??
        '';
  }

  @override
  Future<void> setMicMuted(bool muted) async {
    await _methodChannel.invokeMethod<void>('setMicMuted', {'muted': muted});
  }

  @override
  Future<void> updateConfig({
    required bool bargeInEnabled,
    required double bargeInSensitivity,
    required int silenceEndMs,
  }) async {
    await _methodChannel.invokeMethod<void>('updateConfig', {
      'bargeInEnabled': bargeInEnabled,
      'sensitivity': bargeInSensitivity,
      'silenceEndMs': silenceEndMs,
    });
  }

  @override
  Future<void> pushPcm(Uint8List pcmBytes) async {
    await _methodChannel.invokeMethod<void>('pushPcm', {'bytes': pcmBytes});
  }

  @override
  Future<void> finishPlayback() =>
      _methodChannel.invokeMethod<void>('finishPlayback');

  @override
  Future<void> stopPlayback() =>
      _methodChannel.invokeMethod<void>('stopPlayback');

  @override
  Future<void> stopSession() =>
      _methodChannel.invokeMethod<void>('stopSession');

  VoiceAudioEvent _decodeEvent(dynamic rawEvent) {
    if (rawEvent is! Map) {
      return const VoiceAudioErrorEvent('Invalid voice audio event');
    }

    return switch (rawEvent['type']) {
      'level' => VoiceLevelEvent(
          micLevel: (rawEvent['micLevel'] as num).toDouble(),
          playbackLevel: (rawEvent['playbackLevel'] as num).toDouble(),
          isUserSpeaking: rawEvent['isUserSpeaking'] as bool,
          isPlaying: rawEvent['isPlaying'] as bool,
        ),
      'bargeIn' => const VoiceBargeInEvent(),
      'speechStart' => const VoiceSpeechStartEvent(),
      'utterance' => VoiceUtteranceEvent(rawEvent['wavBytes'] as Uint8List),
      'playbackFinished' => const VoicePlaybackFinishedEvent(),
      'sessionInfo' => VoiceSessionInfoEvent(
          inputName: rawEvent['inputName'] as String,
          outputName: rawEvent['outputName'] as String,
        ),
      'error' => VoiceAudioErrorEvent(rawEvent['message'] as String),
      final type => VoiceAudioErrorEvent('Unknown voice audio event: $type'),
    };
  }
}
