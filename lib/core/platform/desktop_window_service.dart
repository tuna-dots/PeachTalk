import 'dart:io';

abstract final class DesktopWindowService {
  static bool get supportsSeparateChatWindows =>
      Platform.isWindows && !Platform.environment.containsKey('FLUTTER_TEST');

  static Future<void> openChatWindow({
    required String studentId,
    required String studentName,
  }) async {
    await Process.start(Platform.resolvedExecutable, [
      '--chat',
      studentId,
      '--title',
      studentName,
    ], mode: ProcessStartMode.detached);
  }

  static Future<void> openTempChatWindow({
    required String studentId,
    required String studentName,
  }) async {
    await Process.start(Platform.resolvedExecutable, [
      '--temp-student',
      studentId,
      '--title',
      '$studentName (임시)',
    ], mode: ProcessStartMode.detached);
  }
}
