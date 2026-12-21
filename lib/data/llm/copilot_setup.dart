import 'dart:async';
import 'dart:io';

import 'copilot_installer.dart';
import 'providers/local_cli_llm_provider.dart';
import 'secure_credential_store.dart';

class CopilotSetupException implements Exception {
  const CopilotSetupException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Only runs commands after an explicit user action. Looking for an executable
/// when opening settings must neither request a model response nor open OAuth.
class CopilotSetup {
  CopilotSetup({
    CopilotInstaller? installer,
    this._startLogin = startCopilotCli,
    this._testRunner,
    this._loginTimeout = const Duration(minutes: 5),
  }) : _installer = installer ?? CopilotInstaller();

  final CopilotInstaller _installer;
  final Future<Process> Function(String, List<String>) _startLogin;
  final CliProcessRunner? _testRunner;
  final Duration _loginTimeout;
  Completer<void>? _cancellation;

  Future<String?> findExecutable(String preferred) async {
    String? resolve(String name) {
      try {
        return resolveCopilotExecutable(name, Platform.environment);
      } on ProcessException {
        return null;
      }
    }

    final name = preferred.trim();
    if (name.isNotEmpty && name != 'copilot') {
      return resolve(name);
    }
    try {
      return await _installer.findInstalled() ?? resolve('copilot');
    } catch (_) {
      return resolve('copilot');
    }
  }

  Future<String> install({required void Function(double) onProgress}) async {
    try {
      return await _installer.install(onProgress: onProgress);
    } on CopilotInstallException catch (e) {
      throw CopilotSetupException(e.message);
    } catch (_) {
      throw const CopilotSetupException('설치하지 못했습니다. 인터넷 연결과 저장 공간을 확인해 주세요.');
    }
  }

  Future<void> login(String executable) async {
    if (_cancellation != null) {
      throw const CopilotSetupException('이미 GitHub 로그인을 진행 중입니다.');
    }
    final cancelled = _cancellation = Completer<void>();
    Process? process;
    var exited = false;
    try {
      // Copilot opens the system browser, handles its own loopback callback
      // and stores credentials. Never copy the OAuth URL or output into UI/logs.
      process = await _startLogin(executable, const ['login', '--web-flow']);
      final result = Future.wait<void>([
        process.stdout.drain<void>(),
        process.stderr.drain<void>(),
        process.stdin.close(),
        process.exitCode.then((code) {
          exited = true;
          if (code != 0) {
            throw const CopilotSetupException(
              '로그인하지 못했습니다. 기본 브라우저와 Copilot CLI 버전을 확인한 뒤 다시 시도해 주세요.',
            );
          }
        }),
      ], eagerError: true);
      await Future.any<void>([
        result,
        cancelled.future.then(
          (_) => throw const CopilotSetupException('로그인을 취소했습니다.'),
        ),
      ]).timeout(_loginTimeout);
    } on CopilotSetupException {
      rethrow;
    } on TimeoutException {
      throw const CopilotSetupException('GitHub 로그인 시간이 만료되었습니다. 다시 시도해 주세요.');
    } catch (_) {
      throw const CopilotSetupException(
        '로그인을 시작하지 못했습니다. Copilot CLI 설치를 확인해 주세요.',
      );
    } finally {
      if (!exited) process?.kill();
      _cancellation = null;
    }
  }

  void cancelLogin() {
    final pending = _cancellation;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  Future<void> test(LocalCliConfig config) async {
    if (config.preset != LocalCliPreset.copilot || !config.isConfigured) {
      throw const CopilotSetupException('Copilot CLI 실행 파일을 확인해 주세요.');
    }
    // Test in isolation. A failed test must not replace the active CLI preset.
    final scratch = SecureCredentialStore(InMemorySecureKeyValueStore());
    try {
      await LocalCliLlmProvider(
        credentialStore: scratch,
        copilotProcessRunner: _testRunner,
      ).testConnection(config);
    } catch (_) {
      throw const CopilotSetupException(
        'Copilot 응답을 받지 못했습니다. GitHub 로그인, 이용 권한과 모델 설정을 확인해 주세요.',
      );
    }
  }
}
