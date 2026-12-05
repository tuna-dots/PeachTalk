import 'dart:io';

abstract final class DesktopWindowService {
  static bool get supportsSeparateChatWindows =>
      (Platform.isWindows || Platform.isMacOS) &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  static Future<void> openChatWindow({
    required String studentId,
    required String studentName,
  }) async {
    await _openWindow([
      '--chat',
      studentId,
      '--title',
      studentName,
    ]);
  }

  static Future<void> openTempChatWindow({
    required String studentId,
    required String studentName,
  }) async {
    await _openWindow([
      '--temp-student',
      studentId,
      '--title',
      '$studentName (임시)',
    ]);
  }

  static Future<bool> openGroupWindow(
    String groupId, {
    required String title,
  }) async {
    return _openWindow(['--group', groupId, '--title', title]);
  }

  static Future<bool> _openWindow(List<String> arguments) async {
    if (Platform.isMacOS) {
      final appBundlePath = _macOSAppBundlePath(Platform.resolvedExecutable);
      if (appBundlePath != null) {
        await Process.start(
          '/usr/bin/open',
          ['-n', appBundlePath, '--args', ...arguments],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
    }

    await Process.start(
      Platform.resolvedExecutable,
      arguments,
      mode: ProcessStartMode.detached,
    );
    return true;
  }

  static String? _macOSAppBundlePath(String executablePath) {
    const marker = '.app/Contents/MacOS/';
    final markerIndex = executablePath.indexOf(marker);
    if (markerIndex < 0) return null;
    return executablePath.substring(0, markerIndex + '.app'.length);
  }
}
