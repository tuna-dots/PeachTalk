import 'dart:io';

const bool kVoiceCallEnabled = bool.fromEnvironment(
  'ENABLE_VOICE_CALL',
  defaultValue: false,
);

bool get isVoiceCallAvailable =>
    kVoiceCallEnabled && (Platform.isWindows || Platform.isAndroid);
