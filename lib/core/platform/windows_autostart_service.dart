import 'dart:io';

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

class WindowsAutostartService {
  WindowsAutostartService({
    ProcessRunner? processRunner,
    bool? isWindowsOverride,
    String? executablePathOverride,
  }) : _processRunner = processRunner ?? Process.run,
       _isWindows = isWindowsOverride ?? Platform.isWindows,
       _executablePath = executablePathOverride ?? Platform.resolvedExecutable;

  static const String _registryKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _valueName = 'PeachTalk';

  final ProcessRunner _processRunner;
  final bool _isWindows;
  final String _executablePath;

  bool get isSupported => _isWindows;

  Future<bool> isEnabled() async {
    if (!isSupported) {
      return false;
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
}
