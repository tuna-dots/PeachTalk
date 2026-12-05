import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/core/platform/local_notification_service.dart';
import 'package:peachtalk/core/platform/windows_autostart_service.dart';
import 'package:peachtalk/features/proactive/proactive_models.dart';

void main() {
  group('WindowsAutostartService', () {
    test(
      'is unsupported outside Windows and does not invoke the runner',
      () async {
        var invocationCount = 0;
        final service = WindowsAutostartService(
          isWindowsOverride: false,
          processRunner: (executable, arguments) async {
            invocationCount++;
            return ProcessResult(1, 0, '', '');
          },
        );

        expect(service.isSupported, isFalse);
        expect(await service.isEnabled(), isFalse);
        await service.setEnabled(true);
        expect(invocationCount, 0);
      },
    );

    test('isEnabled reflects the registry query result', () async {
      final enabledService = WindowsAutostartService(
        isWindowsOverride: true,
        processRunner: (executable, arguments) async =>
            ProcessResult(1, 0, 'PeachTalk    REG_SZ', ''),
      );
      final disabledService = WindowsAutostartService(
        isWindowsOverride: true,
        processRunner: (executable, arguments) async =>
            ProcessResult(1, 1, '', 'not found'),
      );

      expect(await enabledService.isEnabled(), isTrue);
      expect(await disabledService.isEnabled(), isFalse);
    });

    test('setEnabled adds and deletes the registry value', () async {
      final calls = <({String executable, List<String> arguments})>[];
      final service = WindowsAutostartService(
        isWindowsOverride: true,
        executablePathOverride: r'C:\Program Files\PeachTalk\PeachTalk.exe',
        processRunner: (executable, arguments) async {
          calls.add((executable: executable, arguments: List.of(arguments)));
          return ProcessResult(1, 0, '', '');
        },
      );

      await service.setEnabled(true);
      await service.setEnabled(false);

      expect(calls, hasLength(2));
      expect(calls[0].executable, 'reg.exe');
      expect(calls[0].arguments, <String>[
        'add',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
        '/v',
        'PeachTalk',
        '/t',
        'REG_SZ',
        '/d',
        r'"C:\Program Files\PeachTalk\PeachTalk.exe"',
        '/f',
      ]);
      expect(calls[1].executable, 'reg.exe');
      expect(calls[1].arguments, <String>[
        'delete',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
        '/v',
        'PeachTalk',
        '/f',
      ]);
    });
  });

  test('notification helpers escape XML and encode exact UTF-16LE bytes', () {
    expect(escapeToastXml('&<>"\''), '&amp;&lt;&gt;&quot;&apos;');

    const script = 'PeachTalk 🍑 한글';
    final decoded = base64Decode(encodePowerShellUtf16LeBase64(script));
    final expected = <int>[];
    for (final codeUnit in script.codeUnits) {
      expected
        ..add(codeUnit & 0xff)
        ..add(codeUnit >> 8);
    }
    expect(decoded, expected);
  });

  group('ProactiveSettings OS notifications', () {
    test('round-trips a disabled value', () {
      const settings = ProactiveSettings(osNotificationsEnabled: false);

      final restored = ProactiveSettings.fromJson(settings.toJson());

      expect(restored.osNotificationsEnabled, isFalse);
      expect(settings.toJson()['osNotificationsEnabled'], isFalse);
    });

    test('defaults to enabled when absent', () {
      final settings = ProactiveSettings.fromJson(const {});

      expect(settings.osNotificationsEnabled, isTrue);
    });
  });
}
