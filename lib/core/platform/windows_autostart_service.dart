import 'dart:io';

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

class WindowsAutostartService {
  WindowsAutostartService({
    ProcessRunner? processRunner,
    bool? isWindowsOverride,
    bool? isMacOSOverride,
    String? executablePathOverride,
    String? homeDirectoryOverride,
  }) : _processRunner = processRunner ?? Process.run,
       _isWindows = isWindowsOverride ?? Platform.isWindows,
       _isMacOS =
           isMacOSOverride ??
           (isWindowsOverride == null && Platform.isMacOS),
       _executablePath = executablePathOverride ?? Platform.resolvedExecutable,
       _homeDirectory = homeDirectoryOverride ?? Platform.environment['HOME'];

  static const String _registryKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _valueName = 'PeachTalk';
  static const String _launchAgentLabel = 'com.peachtalk.peachtalk';

  final ProcessRunner _processRunner;
  final bool _isWindows;
  final bool _isMacOS;
  final String _executablePath;
  final String? _homeDirectory;

  bool get isSupported => _isWindows || _isMacOS;

  Future<bool> isEnabled() async {
    if (!isSupported) {
      return false;
    }

    if (_isMacOS) {
      return _macOSLaunchAgentFile.exists();
    }

    final result = await _processRunner('reg.exe', <String>[
      'query',
      _registryKey,
      '/v',
      _valueName,
    ]);
    return result.exitCode == 0 &&
        result.stdout.toString().contains(_valueName);
  }

  Future<void> setEnabled(bool enabled) async {
    if (!isSupported) {
      return;
    }

    if (_isMacOS) {
      final launchAgentFile = _macOSLaunchAgentFile;
      if (!enabled) {
        if (await launchAgentFile.exists()) {
          await launchAgentFile.delete();
        }
        return;
      }

      await launchAgentFile.parent.create(recursive: true);
      final appBundlePath = _macOSAppBundlePath(_executablePath);
      final plist = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$_launchAgentLabel</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-a</string>
    <string>${_escapePlistXml(appBundlePath)}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
''';
      await launchAgentFile.writeAsString(plist, flush: true);
      return;
    }

    if (enabled) {
      final result = await _processRunner('reg.exe', <String>[
        'add',
        _registryKey,
        '/v',
        _valueName,
        '/t',
        'REG_SZ',
        '/d',
        '"$_executablePath"',
        '/f',
      ]);
      if (result.exitCode != 0) {
        throw StateError('Failed to enable Windows autostart.');
      }
      return;
    }

    await _processRunner('reg.exe', <String>[
      'delete',
      _registryKey,
      '/v',
      _valueName,
      '/f',
    ]);
  }

  File get _macOSLaunchAgentFile {
    final homeDirectory = _homeDirectory;
    if (homeDirectory == null || homeDirectory.isEmpty) {
      throw StateError('Unable to resolve the macOS home directory.');
    }
    return File(
      '$homeDirectory/Library/LaunchAgents/$_launchAgentLabel.plist',
    );
  }

  static String _macOSAppBundlePath(String executablePath) {
    const marker = '.app/Contents/MacOS/';
    final markerIndex = executablePath.indexOf(marker);
    if (markerIndex < 0) return executablePath;
    return executablePath.substring(0, markerIndex + '.app'.length);
  }

  static String _escapePlistXml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
