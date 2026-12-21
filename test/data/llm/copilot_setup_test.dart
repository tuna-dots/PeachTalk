import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/data/llm/copilot_setup.dart';
import 'package:peachtalk/data/llm/providers/local_cli_llm_provider.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';

void main() {
  test('OAuth runs in the CLI and only signals success on exit zero', () async {
    final process = _LoginProcess();
    final setup = CopilotSetup(
      startLogin: (path, args) async {
        expect(path, 'copilot');
        expect(args, ['login', '--web-flow']);
        return process;
      },
    );
    final login = setup.login('copilot');
    await expectLater(
      setup.login('copilot'),
      throwsA(isA<CopilotSetupException>()),
    );
    process.exit.complete(0);
    await login;
    expect(process.killed, isFalse);
  });

  test(
    'OAuth failure and model errors never display subprocess output',
    () async {
      final process = _LoginProcess()..exit.complete(1);
      final setup = CopilotSetup(
        startLogin: (_, _) async => process,
        testRunner: (_, _, _, _) async => const CliProcessResult(
          exitCode: 1,
          stdout: '',
          stderr: 'PRIVATE_OUTPUT',
        ),
      );
      final safe = isA<CopilotSetupException>().having(
        (e) => e.message,
        'sanitized message',
        isNot(contains('PRIVATE_OUTPUT')),
      );
      await expectLater(setup.login('copilot'), throwsA(safe));
      await expectLater(setup.test(_config), throwsA(safe));
    },
  );

  test(
    'cancel during process start kills only that login and allows retry',
    () async {
      final pending = Completer<Process>();
      final process = _LoginProcess();
      var calls = 0;
      final setup = CopilotSetup(
        startLogin: (_, _) async {
          if (++calls == 1) return pending.future;
          return _LoginProcess()..exit.complete(0);
        },
      );
      final login = setup.login('copilot');
      setup.cancelLogin();
      setup.cancelLogin();
      pending.complete(process);
      await expectLater(login, throwsA(isA<CopilotSetupException>()));
      expect(process.killed, isTrue);
      await setup.login('copilot');
    },
  );

  test('timeout cleans up a pending browser login', () async {
    final process = _LoginProcess();
    final setup = CopilotSetup(
      startLogin: (_, _) async => process,
      loginTimeout: Duration.zero,
    );
    await expectLater(
      setup.login('copilot'),
      throwsA(isA<CopilotSetupException>()),
    );
    expect(process.killed, isTrue);
  });

  test(
    'testing a candidate does not overwrite active CLI configuration',
    () async {
      final store = SecureCredentialStore(InMemorySecureKeyValueStore());
      await store.saveLocalCliConfig(_config);
      final provider = LocalCliLlmProvider(
        credentialStore: store,
        processRunner: (file, _, _, _) async {
          expect(file, 'claude');
          return const CliProcessResult(exitCode: 0, stdout: 'OK', stderr: '');
        },
      );
      await provider.testConnection(const LocalCliConfig());
      expect(
        (await store.loadSettings()).localCli.preset,
        LocalCliPreset.copilot,
      );
    },
  );
}

const _config = LocalCliConfig(
  preset: LocalCliPreset.copilot,
  executable: 'copilot',
);

class _LoginProcess implements Process {
  final exit = Completer<int>();
  bool killed = false;
  @override
  Future<int> get exitCode => exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!exit.isCompleted) exit.complete(1);
    return true;
  }

  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => Stream.value('PRIVATE_OUTPUT'.codeUnits);
  @override
  final IOSink stdin = IOSink(
    StreamController<List<int>>()..stream.listen((_) {}),
  );
  @override
  int get pid => 0;
}
