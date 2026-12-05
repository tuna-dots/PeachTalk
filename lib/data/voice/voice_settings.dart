enum VoiceLanguage { jp, kr }

enum VoiceSttBackend { auto, openai, gemini, localWhisper, windows }

final class VoiceCallSettings {
  const VoiceCallSettings({
    this.fishApiKey = '',
    this.fishModel = '',
    this.preferredLanguage = VoiceLanguage.jp,
    this.sttBackend = VoiceSttBackend.auto,
    this.bargeInEnabled = true,
    this.bargeInSensitivity = 0.55,
    this.silenceEndMs = 550,
    this.customDotsVoiceDir = '',
    this.inputDeviceId = '',
    this.outputDeviceId = '',
    this.saveCallToChatHistory = true,
  }) : assert(bargeInSensitivity >= 0.1 && bargeInSensitivity <= 1.0),
       assert(silenceEndMs >= 350 && silenceEndMs <= 1500);

  final String fishApiKey;
  final String fishModel;
  final VoiceLanguage preferredLanguage;
  final VoiceSttBackend sttBackend;
  final bool bargeInEnabled;
  final double bargeInSensitivity;
  final int silenceEndMs;
  final String customDotsVoiceDir;
  final String inputDeviceId;
  final String outputDeviceId;
  final bool saveCallToChatHistory;

  VoiceCallSettings copyWith({
    String? fishApiKey,
    String? fishModel,
    VoiceLanguage? preferredLanguage,
    VoiceSttBackend? sttBackend,
    bool? bargeInEnabled,
    double? bargeInSensitivity,
    int? silenceEndMs,
    String? customDotsVoiceDir,
    String? inputDeviceId,
    String? outputDeviceId,
    bool? saveCallToChatHistory,
  }) => VoiceCallSettings(
    fishApiKey: fishApiKey ?? this.fishApiKey,
    fishModel: fishModel ?? this.fishModel,
    preferredLanguage: preferredLanguage ?? this.preferredLanguage,
    sttBackend: sttBackend ?? this.sttBackend,
    bargeInEnabled: bargeInEnabled ?? this.bargeInEnabled,
    bargeInSensitivity: _clampSensitivity(
      bargeInSensitivity ?? this.bargeInSensitivity,
    ),
    silenceEndMs: _clampSilence(silenceEndMs ?? this.silenceEndMs),
    customDotsVoiceDir: customDotsVoiceDir ?? this.customDotsVoiceDir,
    inputDeviceId: inputDeviceId ?? this.inputDeviceId,
    outputDeviceId: outputDeviceId ?? this.outputDeviceId,
    saveCallToChatHistory:
        saveCallToChatHistory ?? this.saveCallToChatHistory,
  );

  Map<String, Object?> toJson() => {
    'fishApiKey': fishApiKey,
    'fishModel': fishModel,
    'preferredLanguage': preferredLanguage.name,
    'sttBackend': sttBackend.name,
    'bargeInEnabled': bargeInEnabled,
    'bargeInSensitivity': bargeInSensitivity,
    'silenceEndMs': silenceEndMs,
    'customDotsVoiceDir': customDotsVoiceDir,
    'inputDeviceId': inputDeviceId,
    'outputDeviceId': outputDeviceId,
    'saveCallToChatHistory': saveCallToChatHistory,
  };

  factory VoiceCallSettings.fromJson(Map<String, Object?> json) {
    final sensitivity = switch (json['bargeInSensitivity']) {
      num value => value.toDouble(),
      _ => 0.55,
    };
    final silence = switch (json['silenceEndMs']) {
      num value => value.toInt(),
      _ => 550,
    };
    return VoiceCallSettings(
      fishApiKey: json['fishApiKey'] is String
          ? json['fishApiKey']! as String
          : '',
      fishModel: json['fishModel'] is String ? json['fishModel']! as String : '',
      preferredLanguage: _enumByName(
        VoiceLanguage.values,
        json['preferredLanguage'],
        VoiceLanguage.jp,
      ),
      sttBackend: _enumByName(
        VoiceSttBackend.values,
        json['sttBackend'],
        VoiceSttBackend.auto,
      ),
      bargeInEnabled: json['bargeInEnabled'] is bool
          ? json['bargeInEnabled']! as bool
          : true,
      bargeInSensitivity: _clampSensitivity(sensitivity),
      silenceEndMs: _clampSilence(silence),
      customDotsVoiceDir: json['customDotsVoiceDir'] is String
          ? json['customDotsVoiceDir']! as String
          : '',
      inputDeviceId: json['inputDeviceId'] is String
          ? json['inputDeviceId']! as String
          : '',
      outputDeviceId: json['outputDeviceId'] is String
          ? json['outputDeviceId']! as String
          : '',
      saveCallToChatHistory: json['saveCallToChatHistory'] is bool
          ? json['saveCallToChatHistory']! as bool
          : true,
    );
  }

  static double _clampSensitivity(double value) => value.clamp(0.1, 1.0);
  static int _clampSilence(int value) => value.clamp(350, 1500);

  static T _enumByName<T extends Enum>(
    List<T> values,
    Object? name,
    T fallback,
  ) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return fallback;
  }
}
