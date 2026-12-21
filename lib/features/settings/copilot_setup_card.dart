import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/theme/peachtalk_theme.dart';
import '../../data/llm/copilot_setup.dart';
import '../../data/llm/secure_credential_store.dart';

class CopilotSetupCard extends StatefulWidget {
  const CopilotSetupCard({
    super.key,
    required this.saved,
    required this.active,
    required this.onActivate,
    this.setup,
  });

  final LocalCliConfig saved;
  final bool active;
  final Future<void> Function(LocalCliConfig) onActivate;
  final CopilotSetup? setup;

  @override
  State<CopilotSetupCard> createState() => _CopilotSetupCardState();
}

enum _Step { checking, installing, signingIn, testing }

class _CopilotSetupCardState extends State<CopilotSetupCard>
    with AutomaticKeepAliveClientMixin<CopilotSetupCard> {
  late final CopilotSetup _setup;
  late final TextEditingController _path;
  late final TextEditingController _model;
  String? _executable;
  String? _message;
  bool _hasError = false;
  bool _loginCancelled = false;
  double? _progress;
  _Step? _step;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _setup = widget.setup ?? CopilotSetup();
    final saved = widget.saved;
    final hasSavedCopilot = saved.preset == LocalCliPreset.copilot;
    _path = TextEditingController(
      text: hasSavedCopilot ? saved.executable : '',
    );
    _model = TextEditingController(text: hasSavedCopilot ? saved.model : '');
    _step = _Step.checking;
    unawaited(
      Future<void>.microtask(() {
        if (mounted) return _refresh();
      }),
    );
  }

  @override
  void dispose() {
    if (_step == _Step.signingIn && !_loginCancelled) _setup.cancelLogin();
    _path.dispose();
    _model.dispose();
    super.dispose();
  }

  Future<void> _run(
    _Step step,
    Future<void> Function() action,
    String fallbackError,
  ) async {
    setState(() {
      _step = step;
      _message = null;
      _hasError = false;
      _progress = null;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _hasError = !(step == _Step.signingIn && _loginCancelled);
        _message = !_hasError
            ? '로그인을 취소했습니다.'
            : error is CopilotSetupException
            ? error.message
            : fallbackError;
      });
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _refresh() => _run(_Step.checking, () async {
    final preferred = _path.text.trim();
    final executable = await _setup.findExecutable(
      preferred.isEmpty ? LocalCliPreset.copilot.defaultExecutable : preferred,
    );
    if (!mounted) return;
    setState(() {
      _executable = executable;
      if (preferred.isNotEmpty && preferred != 'copilot') {
        if (executable == null) {
          _hasError = true;
          _message = '지정한 실행 파일을 찾을 수 없습니다. 수동 설정에서 경로를 확인한 뒤 새로고침을 누르세요.';
        } else {
          _path.text = executable;
        }
      }
    });
  }, 'Copilot CLI 설치 상태를 확인하지 못했습니다. 새로고침을 눌러 다시 시도하세요.');

  Future<void> _install() => _run(_Step.installing, () async {
    final executable = await _setup.install(
      onProgress: (value) {
        if (mounted) {
          setState(() => _progress = value.clamp(0.0, 1.0).toDouble());
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _executable = executable;
      _path.clear();
      _message = '설치했습니다. GitHub에 로그인하거나 기존 로그인으로 연결을 테스트하세요.';
    });
  }, 'Copilot CLI를 설치하지 못했습니다. 다시 시도하세요.');

  Future<void> _signIn() => _run(_Step.signingIn, () async {
    _loginCancelled = false;
    await _setup.login(_executable!);
    if (mounted) {
      setState(() {
        _message = _loginCancelled
            ? '로그인을 취소했습니다.'
            : 'GitHub에 로그인했습니다. 연결을 테스트하면 현재 AI로 설정됩니다.';
      });
    }
  }, 'GitHub에 로그인하지 못했습니다. 다시 시도하세요.');

  void _cancelLogin() {
    setState(() => _loginCancelled = true);
    _setup.cancelLogin();
  }

  Future<void> _testAndUse() => _run(_Step.testing, () async {
    final config = LocalCliConfig(
      preset: LocalCliPreset.copilot,
      executable: _executable!,
      arguments: LocalCliPreset.copilot.defaultArgs,
      model: _model.text.trim(),
    );
    await _setup.test(config);
    if (!mounted) return;
    await widget.onActivate(config);
    if (mounted) setState(() => _message = 'Copilot 연결 테스트에 성공했습니다.');
  }, 'Copilot을 현재 AI로 설정하지 못했습니다. GitHub 로그인과 모델 이름을 확인하고 다시 시도하세요.');

  String get _status => switch (_step) {
    _Step.checking => 'Copilot CLI를 찾고 있습니다.',
    _Step.installing =>
      _progress == null
          ? 'Copilot CLI 다운로드를 준비하고 있습니다.'
          : 'Copilot CLI 설치 중 · ${(_progress! * 100).round()}%',
    _Step.signingIn =>
      _loginCancelled ? '로그인을 취소하는 중입니다.' : '열린 브라우저에서 GitHub 로그인을 완료하세요.',
    _Step.testing => 'Copilot이 테스트 메시지에 답하는지 확인하고 있습니다.',
    null =>
      _message ??
          (_executable == null
              ? '아래 버튼으로 Copilot CLI를 설치하세요. 설치 후 GitHub에 로그인할 수 있습니다.'
              : widget.active
              ? '현재 대화에 Copilot을 사용합니다.'
              : '이미 로그인했다면 바로 연결을 테스트할 수 있습니다.'),
  };

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final busy = _step != null;
    final installed = _executable != null;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: PeachTalkColors.pinkPrimary),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Icon(
                  Icons.smart_toy_outlined,
                  color: PeachTalkColors.pinkDeep,
                ),
                const Text(
                  'GitHub Copilot',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                if (widget.active)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: PeachTalkColors.pinkSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      child: Text('현재 사용 중', style: TextStyle(fontSize: 12)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(
                _status,
                style: TextStyle(
                  color: _hasError
                      ? Theme.of(context).colorScheme.error
                      : PeachTalkColors.textSecondary,
                ),
              ),
            ),
            if (busy) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: _progress),
            ],
            if (!installed && _step != _Step.checking) ...[
              const SizedBox(height: 7),
              const Text(
                '설치 버튼을 누르면 약 160~182MB를 다운로드합니다.',
                style: TextStyle(
                  fontSize: 12,
                  color: PeachTalkColors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (!installed && _step != _Step.checking)
                  FilledButton(
                    onPressed: busy ? null : _install,
                    child: const Text('Copilot CLI 설치'),
                  ),
                if (installed) ...[
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: PeachTalkColors.textPrimary,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: busy ? null : _signIn,
                    child: const Text('GitHub 로그인'),
                  ),
                  FilledButton(
                    onPressed: busy ? null : _testAndUse,
                    child: const Text('연결 테스트 후 사용'),
                  ),
                ],
                if (_step == _Step.signingIn)
                  TextButton(
                    onPressed: _loginCancelled ? null : _cancelLogin,
                    child: const Text('로그인 취소'),
                  )
                else
                  TextButton(
                    onPressed: busy ? null : _refresh,
                    child: const Text('새로고침'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '답변에 필요한 대화가 GitHub Copilot으로 전송되고 이 컴퓨터에 CLI 기록이 남습니다. 임시 채팅에서는 사용할 수 없습니다.',
              style: TextStyle(
                fontSize: 12,
                color: PeachTalkColors.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text('수동 설정', style: TextStyle(fontSize: 13)),
              children: [
                TextField(
                  controller: _path,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'Copilot 실행 파일 경로',
                    hintText: '비우면 자동으로 찾습니다',
                  ),
                  onChanged: (_) => setState(() {
                    _executable = null;
                    _message = '경로가 바뀌었습니다. 새로고침을 눌러 확인하세요.';
                    _hasError = false;
                  }),
                  onSubmitted: (_) => _refresh(),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _model,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: '모델 이름 (선택 · 비우면 CLI 기본값)',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
