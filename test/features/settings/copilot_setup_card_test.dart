import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:peachtalk/data/llm/copilot_setup.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';
import 'package:peachtalk/features/settings/copilot_setup_card.dart';

const _installLabel = 'Copilot CLI 설치';
const _loginLabel = 'GitHub 로그인';
const _testLabel = '연결 테스트 후 사용';
const _executable = r'C:\Apps\Copilot CLI\copilot.exe';

void main() {
  testWidgets('installs, logs in, and activates on explicit actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final install = Completer<String>();
    final login = Completer<void>();
    final connectionTest = Completer<void>();
    final setup = _FakeCopilotSetup()
      ..onInstall = (progress) {
        progress(0.5);
        return install.future;
      }
      ..onLogin = ((_) => login.future)
      ..onTest = ((_) => connectionTest.future);
    final activated = <LocalCliConfig>[];

    await _openCard(tester, setup, activated);
    expect(tester.takeException(), isNull);
    expect(find.text(_installLabel), findsOneWidget);
    expect(setup.actions, isEmpty);
    expect(activated, isEmpty);

    await _tap(tester, _installLabel);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Copilot CLI 설치 중 · 50%'), findsOneWidget);
    expect(setup.actions, ['install']);
    expect(activated, isEmpty);

    install.complete(_executable);
    await tester.pumpAndSettle();
    expect(setup.actions, ['install']);
    expect(activated, isEmpty);

    await _tap(tester, _loginLabel);
    await tester.pump();
    expect(setup.actions, ['install', 'login']);
    expect(setup.loginExecutables, [_executable]);
    expect(activated, isEmpty);

    login.complete();
    await tester.pumpAndSettle();
    expect(setup.actions, ['install', 'login']);
    expect(activated, isEmpty);

    await _tap(tester, _testLabel);
    await tester.pump();
    expect(setup.actions, ['install', 'login', 'test']);
    expect(activated, isEmpty);

    connectionTest.complete();
    await tester.pumpAndSettle();
    expect(activated, hasLength(1));
    expect(activated.single.preset, LocalCliPreset.copilot);
    expect(activated.single.executable, _executable);
    expect(tester.takeException(), isNull);
  });

  testWidgets('uses a preinstalled CLI without installing or logging in', (
    tester,
  ) async {
    final setup = _FakeCopilotSetup()..executable = _executable;
    final activated = <LocalCliConfig>[];
    const saved = LocalCliConfig(
      preset: LocalCliPreset.copilot,
      executable: _executable,
      arguments: '',
      model: 'gpt-5-mini',
    );

    await _openCard(tester, setup, activated, saved: saved);
    expect(setup.preferredPaths, contains(_executable));
    expect(find.text(_installLabel), findsNothing);
    expect(find.text(_testLabel), findsOneWidget);
    expect(setup.actions, isEmpty);
    expect(activated, isEmpty);

    await _tap(tester, _testLabel);
    await tester.pumpAndSettle();
    expect(setup.actions, ['test']);
    expect(setup.tested.single.executable, _executable);
    expect(setup.tested.single.model, 'gpt-5-mini');
    expect(activated.single.executable, _executable);
    expect(activated.single.model, 'gpt-5-mini');
  });

  testWidgets('allows retry after installation and connection failures', (
    tester,
  ) async {
    final setup = _FakeCopilotSetup()
      ..onInstall = (_) async => throw const CopilotSetupException('설치 실패');
    final activated = <LocalCliConfig>[];

    await _openCard(tester, setup, activated);
    await _tap(tester, _installLabel);
    await tester.pumpAndSettle();
    expect(setup.actions, ['install']);
    expect(activated, isEmpty);
    expect(find.text('설치 실패'), findsOneWidget);
    expect(find.text(_installLabel), findsOneWidget);

    setup.onInstall = (_) async => _executable;
    setup.onTest = (_) async => throw const CopilotSetupException('연결 실패');
    await _tap(tester, _installLabel);
    await tester.pumpAndSettle();
    await _tap(tester, _testLabel);
    await tester.pumpAndSettle();
    expect(setup.actions, ['install', 'install', 'test']);
    expect(activated, isEmpty);
    expect(find.text('연결 실패'), findsOneWidget);
    expect(find.text(_testLabel), findsOneWidget);

    setup.onTest = null;
    await _tap(tester, _testLabel);
    await tester.pumpAndSettle();
    expect(setup.actions, ['install', 'install', 'test', 'test']);
    expect(activated.single.executable, _executable);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancels browser login without connecting or activating', (
    tester,
  ) async {
    final login = Completer<void>();
    final setup = _FakeCopilotSetup()..executable = _executable;
    setup.onLogin = (_) => login.future;
    setup.onCancelLogin = () =>
        login.completeError(const CopilotSetupException('로그인을 취소했습니다.'));
    final activated = <LocalCliConfig>[];

    await _openCard(tester, setup, activated);
    await _tap(tester, _loginLabel);
    await tester.pump();
    await _tap(tester, '로그인 취소');
    await tester.pumpAndSettle();

    expect(setup.actions, ['login', 'cancelLogin']);
    expect(find.text('로그인을 취소했습니다.'), findsOneWidget);
    expect(find.text(_loginLabel), findsOneWidget);
    expect(activated, isEmpty);
  });
}

Future<void> _openCard(
  WidgetTester tester,
  _FakeCopilotSetup setup,
  List<LocalCliConfig> activated, {
  LocalCliConfig saved = const LocalCliConfig(),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: CopilotSetupCard(
            saved: saved,
            active: false,
            setup: setup,
            onActivate: (config) async => activated.add(config),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final buttonText = find.text(label);
  await tester.ensureVisible(buttonText);
  await tester.tap(buttonText);
}

class _FakeCopilotSetup implements CopilotSetup {
  String? executable;
  Future<String> Function(void Function(double))? onInstall;
  Future<void> Function(String)? onLogin;
  Future<void> Function(LocalCliConfig)? onTest;
  void Function()? onCancelLogin;

  final preferredPaths = <String>[];
  final actions = <String>[];
  final loginExecutables = <String>[];
  final tested = <LocalCliConfig>[];

  @override
  Future<String?> findExecutable(String preferred) async {
    preferredPaths.add(preferred);
    return executable;
  }

  @override
  Future<String> install({required void Function(double) onProgress}) async {
    actions.add('install');
    executable = await onInstall!(onProgress);
    return executable!;
  }

  @override
  Future<void> login(String executable) async {
    actions.add('login');
    loginExecutables.add(executable);
    await onLogin?.call(executable);
  }

  @override
  void cancelLogin() {
    actions.add('cancelLogin');
    onCancelLogin?.call();
  }

  @override
  Future<void> test(LocalCliConfig config) async {
    actions.add('test');
    tested.add(config);
    await onTest?.call(config);
  }
}
