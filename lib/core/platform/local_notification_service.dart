import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

String escapeToastXml(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

String encodePowerShellUtf16LeBase64(String script) {
  final codeUnits = script.codeUnits;
  final bytes = Uint8List(codeUnits.length * 2);
  final byteData = ByteData.sublistView(bytes);
  for (var index = 0; index < codeUnits.length; index++) {
    byteData.setUint16(index * 2, codeUnits[index], Endian.little);
  }
  return base64Encode(bytes);
}

class LocalNotificationService {
  static const MethodChannel _channel = MethodChannel(
    'com.peachtalk/notifications',
  );

  bool get _isFlutterTest => Platform.environment.containsKey('FLUTTER_TEST');

  Future<bool> requestPermission() async {
    if (_isFlutterTest) {
      return true;
    }

    if (Platform.isAndroid) {
      try {
        return await _channel.invokeMethod<bool>('requestPermission') ?? false;
      } on PlatformException {
        return false;
      } on MissingPluginException {
        return false;
      }
    }

    if (Platform.isWindows || Platform.isMacOS) {
      return true;
    }

    return false;
  }

  Future<void> showProactiveNotification({
    required String title,
    required String body,
    required String studentId,
  }) async {
    if (_isFlutterTest) {
      return;
    }

    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('showNotification', <String, String>{
          'title': title,
          'body': body,
          'studentId': studentId,
        });
      } on PlatformException {
        return;
      } on MissingPluginException {
        return;
      }
      return;
    }

    if (Platform.isWindows) {
      final escapedTitle = escapeToastXml(title);
      final escapedBody = escapeToastXml(body);
      final script =
          '''
\$appIdPath = 'HKCU:\\SOFTWARE\\Classes\\AppUserModelId\\PeachTalk'
if (-not (Test-Path \$appIdPath)) {
  New-Item -Path \$appIdPath -Force | Out-Null
}
New-ItemProperty -Path \$appIdPath -Name 'DisplayName' -Value 'PeachTalk' -PropertyType String -Force | Out-Null
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
\$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
\$xml.LoadXml('<toast><visual><binding template="ToastGeneric"><text>$escapedTitle</text><text>$escapedBody</text></binding></visual></toast>')
\$toast = [Windows.UI.Notifications.ToastNotification]::new(\$xml)
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('PeachTalk').Show(\$toast)
''';

      try {
        await Process.start('powershell.exe', <String>[
          '-NoProfile',
          '-WindowStyle',
          'Hidden',
          '-EncodedCommand',
          encodePowerShellUtf16LeBase64(script),
        ], mode: ProcessStartMode.detached);
      } catch (_) {
        return;
      }
      return;
    }

    if (Platform.isMacOS) {
      const script =
          'on run argv\n'
          'display notification (item 2 of argv) with title (item 1 of argv)\n'
          'end run';
      try {
        await Process.start(
          '/usr/bin/osascript',
          ['-e', script, '--', title, body],
          mode: ProcessStartMode.detached,
        );
      } on ProcessException {
        return;
      } on FileSystemException {
        return;
      }
    }
  }

  Future<void> showMessageNotification({
    required String title,
    required String body,
    required String studentId,
  }) => showProactiveNotification(
    title: title,
    body: body,
    studentId: studentId,
  );

  Future<void> cancelNotification(String studentId) async {
    if (_isFlutterTest || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('cancelNotification', <String, String>{
        'studentId': studentId,
      });
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  Future<void> setActiveStudentId(String? studentId) async {
    if (_isFlutterTest || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setActiveStudentId', <String, String?>{
        'studentId': studentId,
      });
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  Future<String?> getFcmToken() async {
    if (_isFlutterTest || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('getFcmToken');
    } catch (_) {
      return null;
    }
  }

  Future<void> syncBackgroundSchedule({required bool enabled}) async {
    if (_isFlutterTest || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>(
        enabled ? 'scheduleBackgroundWork' : 'cancelBackgroundWork',
      );
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }
}
