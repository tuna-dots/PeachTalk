import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config/sync_config.dart';
import '../../core/platform/windows_autostart_service.dart';
import '../../core/theme/peachtalk_theme.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/local_providers.dart';
import '../../data/sync/sync_providers.dart';
import '../proactive/proactive_models.dart';
import '../proactive/proactive_providers.dart';
import '../voice/voice_feature_flag.dart';
import '../voice/voice_settings_section.dart';
import 'copilot_setup_card.dart';
import 'settings_providers.dart';

bool get _showsCopilotSetup => Platform.isWindows || Platform.isMacOS;

class AiSettingsScreen extends ConsumerStatefulWidget {
  const AiSettingsScreen({super.key});

  @override
  ConsumerState<AiSettingsScreen> createState() => _AiSettingsScreenState();
}

class _AiSettingsScreenState extends ConsumerState<AiSettingsScreen> {
  final _baseUrlController = TextEditingController();
  final _byokModelController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _localCliExecutableController = TextEditingController();
  final _localCliArgumentsController = TextEditingController();
  final _localCliModelController = TextEditingController();
  final _syncEmailController = TextEditingController();
  final _syncPasswordController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  static const _defaultChatGptModels = [
    'gpt-6.2-sol',
    'gpt-6.2-astra',
    'gpt-6.1-terra',
    'gpt-6-luna',
    'gpt-5.4',
    'gpt-5.4-mini',
    'gpt-5.2',
  ];
  static const _customModelValue = '__custom__';

  bool _initialized = false;
  bool _showApiKey = false;
  bool _signingIn = false;
  String? _chatGptStatusMessage;
  bool _chatGptStatusIsError = false;
  bool _savingModel = false;
  bool _fetchingChatGptModels = false;
  bool _requestedChatGptModels = false;
  List<String> _fetchedChatGptModels = const [];
  bool _savingByok = false;
  bool _testingByok = false;
  bool _fetchingByokModels = false;
  ByokPreset _preset = ByokPreset.openai;
  LocalCliPreset _localCliPreset = LocalCliPreset.claude;
  bool _savingLocalCli = false;
  bool _testingLocalCli = false;
  String? _localCliStatus;
  bool _localCliConnectionSucceeded = false;
  String? _connectionStatus;
  bool _connectionSucceeded = false;
  String? _proactiveTestStudentId;
  ProactiveTriggerKind _proactiveTestKind = ProactiveTriggerKind.opener;
  bool _sendingProactiveTest = false;
  bool? _windowsAutostartEnabled;
  bool _togglingAutostart = false;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(
      () => ref
          .read(syncControllerProvider.notifier)
          .syncInBackgroundIfAuthenticated(),
    );
    final service = ref.read(windowsAutostartServiceProvider);
    if (service.isSupported) {
      unawaited(_loadWindowsAutostartState(service));
    }
  }

  Future<void> _loadWindowsAutostartState(
    WindowsAutostartService service,
  ) async {
    try {
      final enabled = await service.isEnabled();
      if (mounted) setState(() => _windowsAutostartEnabled = enabled);
    } catch (_) {
      if (mounted) setState(() => _windowsAutostartEnabled = false);
    }
  }

  Future<void> _setWindowsAutostart(bool enabled) async {
    if (_togglingAutostart) return;
    setState(() => _togglingAutostart = true);
    try {
      await ref.read(windowsAutostartServiceProvider).setEnabled(enabled);
      if (!mounted) return;
      setState(() => _windowsAutostartEnabled = enabled);
      _showMessage(enabled ? '컴퓨터 시작 시 자동 실행을 켰습니다.' : '컴퓨터 시작 시 자동 실행을 껐습니다.');
    } catch (error) {
      _showMessage(_errorMessage(error, '자동 실행 설정을 변경하지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _togglingAutostart = false);
    }
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _byokModelController.dispose();
    _apiKeyController.dispose();
    _localCliExecutableController.dispose();
    _localCliArgumentsController.dispose();
    _localCliModelController.dispose();
    _syncEmailController.dispose();
    _syncPasswordController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _initializeFrom(AiSettingsSnapshot snapshot) {
    if (_initialized) return;
    _initialized = true;
    _preset = snapshot.byok.preset;
    _baseUrlController.text = snapshot.byok.baseUrl;
    _byokModelController.text = snapshot.byok.model;
    _apiKeyController.text = snapshot.byok.apiKey;
    final localCli =
        _showsCopilotSetup && snapshot.localCli.preset == LocalCliPreset.copilot
        ? const LocalCliConfig()
        : snapshot.localCli;
    _localCliPreset = localCli.preset;
    _localCliExecutableController.text = localCli.executable;
    _localCliArgumentsController.text = localCli.arguments;
    _localCliModelController.text = localCli.model;
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _sendTestNotification() async {
    final service = ref.read(localNotificationServiceProvider);
    await service.requestPermission();
    await service.showProactiveNotification(
      title: 'PeachTalk · 알림 테스트',
      body: '선생님! 기기 알림이 정상적으로 연결되었습니다.',
      studentId: 'test-notification',
    );
    _showMessage('테스트 알림을 보냈습니다. 알림이 안 보이면 기기 설정에서 PeachTalk 알림 권한을 허용해 주세요.');
  }

  String _errorMessage(Object error, String fallback) {
    final message = error.toString().replaceFirst('Exception: ', '').trim();
    return message.isEmpty ? fallback : '$fallback\n$message';
  }

  Future<void> _showClearAllChatsDialog() async {
    var resetMemories = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('전체 대화 / 기억 삭제'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('모든 학생의 대화 기록을 삭제합니다. 삭제한 대화는 되돌릴 수 없습니다.'),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: resetMemories,
                title: const Text('학생 기억 메모도 함께 삭제'),
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (value) =>
                    setDialogState(() => resetMemories = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('취소'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red.shade700,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('전체 삭제'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    await ref
        .read(driftRepositoryProvider)
        .clearAllChats(resetMemories: resetMemories);
    if (!mounted) return;
    await ref.read(syncControllerProvider.notifier).refreshPendingOutboxCount();
    if (!mounted) return;
    unawaited(
      ref
          .read(syncControllerProvider.notifier)
          .syncInBackgroundIfAuthenticated(),
    );
    _showMessage(resetMemories ? '전체 대화와 학생 기억 메모를 삭제했습니다.' : '전체 대화를 삭제했습니다.');
  }

  Future<void> _setMode(LlmProviderMode mode) async {
    try {
      await ref.read(aiSettingsControllerProvider.notifier).setMode(mode);
    } catch (error) {
      _showMessage(_errorMessage(error, 'AI 모드를 변경하지 못했습니다.'));
    }
  }

  Future<void> _signIn() async {
    setState(() {
      _signingIn = true;
      _chatGptStatusMessage = null;
      _chatGptStatusIsError = false;
    });
    try {
      await ref.read(aiSettingsControllerProvider.notifier).signInWithChatGpt();
      if (!mounted) return;
      setState(() {
        _chatGptStatusMessage = 'ChatGPT 로그인이 완료되었습니다.';
        _chatGptStatusIsError = false;
      });
      await _fetchChatGptModels();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _chatGptStatusMessage = _errorMessage(error, 'ChatGPT 로그인에 실패했습니다.');
        _chatGptStatusIsError = true;
      });
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  Future<void> _signOut() async {
    try {
      await ref.read(aiSettingsControllerProvider.notifier).signOutChatGpt();
      _showMessage('ChatGPT에서 로그아웃했습니다.');
    } catch (error) {
      _showMessage(_errorMessage(error, '로그아웃하지 못했습니다.'));
    }
  }

  Future<void> _selectChatGptModel(String model) async {
    setState(() => _savingModel = true);
    try {
      await ref
          .read(aiSettingsControllerProvider.notifier)
          .updateChatGptModel(model);
      _showMessage('ChatGPT 모델을 $model(으)로 변경했습니다.');
    } catch (error) {
      _showMessage(_errorMessage(error, '모델을 저장하지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _savingModel = false);
    }
  }

  Future<void> _fetchChatGptModels() async {
    if (_fetchingChatGptModels) return;
    setState(() {
      _fetchingChatGptModels = true;
      _requestedChatGptModels = true;
    });
    try {
      final models = await ref
          .read(aiSettingsControllerProvider.notifier)
          .fetchChatGptModels();
      if (!mounted) return;
      setState(() {
        _fetchedChatGptModels = models
            .map((model) => model.trim())
            .where((model) => model.isNotEmpty)
            .toSet()
            .toList(growable: false);
      });
    } catch (error) {
      _showMessage(_errorMessage(error, '모델 목록을 불러오지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _fetchingChatGptModels = false);
    }
  }

  List<String> _chatGptModels(String currentModel) => {
    ..._fetchedChatGptModels,
    ..._defaultChatGptModels,
    if (currentModel.isNotEmpty) currentModel,
  }.toList(growable: false);

  List<String> _modelsForPreset(ByokPreset preset) => switch (preset) {
    ByokPreset.openai => const [
      'gpt-6.2-sol',
      'gpt-6.2-astra',
      'gpt-6.1-terra',
      'gpt-6-luna',
      'gpt-5.4',
      'gpt-4.1-mini',
    ],
    ByokPreset.claude => const ['claude-sonnet-5-5'],
    ByokPreset.gemini => const [
      'gemini-2.5-flash',
      'gemini-2.5-pro',
      'gemini-2.0-flash',
    ],
    ByokPreset.grok => const ['grok-4.7'],
    ByokPreset.openrouter => const [
      'openai/gpt-6.2-sol',
      'openai/gpt-5.4',
      'anthropic/claude-sonnet-4',
      'google/gemini-2.5-flash',
    ],
    ByokPreset.ollama => const ['llama3.2', 'qwen2.5:7b', 'gemma3:4b'],
    ByokPreset.custom => const [],
  };

  Future<void> _fetchByokModels() async {
    if (_fetchingByokModels) return;
    final config = _currentByokConfig();
    if (config.baseUrl.isEmpty ||
        (config.preset.requiresApiKey && config.apiKey.isEmpty)) {
      _showMessage('서버 주소와 API 키를 먼저 입력해 주세요.');
      return;
    }
    setState(() => _fetchingByokModels = true);
    try {
      final models = await ref
          .read(aiSettingsControllerProvider.notifier)
          .fetchByokModels(config);
      if (!mounted) return;
      final uniqueModels = models.toSet().toList(growable: false);
      if (uniqueModels.isEmpty) {
        _showMessage('사용 가능한 모델을 찾지 못했습니다.');
        return;
      }
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('모델 선택'),
          children: uniqueModels
              .map(
                (model) => SimpleDialogOption(
                  onPressed: () => Navigator.of(context).pop(model),
                  child: Text(model),
                ),
              )
              .toList(growable: false),
        ),
      );
      if (selected != null && mounted) {
        setState(() {
          _byokModelController.text = selected;
          _connectionStatus = null;
        });
      }
    } catch (error) {
      _showMessage(_errorMessage(error, '모델 목록을 불러오지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _fetchingByokModels = false);
    }
  }

  bool get _usesCustomByokModel =>
      _preset == ByokPreset.custom ||
      !_modelsForPreset(_preset).contains(_byokModelController.text.trim());

  ByokConfig _currentByokConfig() => ByokConfig(
    preset: _preset,
    baseUrl: _baseUrlController.text.trim(),
    model: _byokModelController.text.trim(),
    apiKey: _apiKeyController.text.trim(),
  );

  bool _validateByok(ByokConfig config) {
    if (config.baseUrl.isEmpty) {
      _showMessage('서버 주소를 입력해 주세요.');
      return false;
    }
    if (config.model.isEmpty) {
      _showMessage('모델 이름을 입력해 주세요.');
      return false;
    }
    if (config.preset.requiresApiKey && config.apiKey.isEmpty) {
      _showMessage('API 키를 입력해 주세요.');
      return false;
    }
    return true;
  }

  Future<void> _saveByok() async {
    final config = _currentByokConfig();
    if (!_validateByok(config)) return;
    setState(() => _savingByok = true);
    try {
      await ref
          .read(aiSettingsControllerProvider.notifier)
          .saveByokConfig(config, activate: true);
      _showMessage('연결 정보를 저장하고 현재 AI로 설정했습니다.');
    } catch (error) {
      _showMessage(_errorMessage(error, '연결 정보를 저장하지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _savingByok = false);
    }
  }

  Future<void> _testByok() async {
    final config = _currentByokConfig();
    if (!_validateByok(config)) return;
    setState(() {
      _testingByok = true;
      _connectionStatus = '연결을 확인하고 있습니다.';
      _connectionSucceeded = false;
    });
    try {
      final notifier = ref.read(aiSettingsControllerProvider.notifier);
      await notifier.saveByokConfig(config, activate: false);
      final result = await notifier.testByokConnection();
      if (!mounted) return;
      setState(() {
        _connectionStatus = result.trim().isEmpty ? '연결에 성공했습니다.' : result;
        _connectionSucceeded = true;
      });
      _showMessage(_connectionStatus!);
    } catch (error) {
      final message = _errorMessage(error, '연결을 확인하지 못했습니다.');
      if (mounted) {
        setState(() {
          _connectionStatus = message;
          _connectionSucceeded = false;
        });
      }
      _showMessage(message);
    } finally {
      if (mounted) setState(() => _testingByok = false);
    }
  }

  LocalCliConfig _currentLocalCliConfig() => LocalCliConfig(
    preset: _localCliPreset,
    executable: _localCliExecutableController.text.trim(),
    arguments: _localCliPreset == LocalCliPreset.copilot
        ? _localCliPreset.defaultArgs
        : _localCliArgumentsController.text.trim(),
    model: _localCliModelController.text.trim(),
  );

  bool _validateLocalCli(LocalCliConfig config) {
    if (config.executable.isNotEmpty) return true;
    _showMessage('실행 명령을 입력해 주세요.');
    return false;
  }

  void _selectLocalCliPreset(LocalCliPreset preset) {
    setState(() {
      _localCliPreset = preset;
      _localCliStatus = null;
      _localCliExecutableController.text = preset.defaultExecutable;
      _localCliArgumentsController.text = preset.defaultArgs;
      _localCliModelController.clear();
    });
  }

  Future<void> _saveLocalCli() async {
    final config = _currentLocalCliConfig();
    if (!_validateLocalCli(config)) return;
    setState(() => _savingLocalCli = true);
    try {
      await ref
          .read(aiSettingsControllerProvider.notifier)
          .saveLocalCliConfig(config, activate: true);
      _showMessage('로컬 CLI 설정을 저장하고 현재 AI로 설정했습니다.');
    } catch (error) {
      _showMessage(_errorMessage(error, '로컬 CLI 설정을 저장하지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _savingLocalCli = false);
    }
  }

  Future<void> _testLocalCli() async {
    final config = _currentLocalCliConfig();
    if (!_validateLocalCli(config)) return;
    setState(() {
      _testingLocalCli = true;
      _localCliStatus = 'CLI 연결을 확인하고 있습니다.';
      _localCliConnectionSucceeded = false;
    });
    try {
      final notifier = ref.read(aiSettingsControllerProvider.notifier);
      final result = await notifier.testLocalCliConnection(config);
      if (!mounted) return;
      setState(() {
        _localCliStatus = result;
        _localCliConnectionSucceeded = true;
      });
      _showMessage(result);
    } catch (error) {
      final message = _errorMessage(error, 'CLI 연결을 확인하지 못했습니다.');
      if (mounted) {
        setState(() {
          _localCliStatus = message;
          _localCliConnectionSucceeded = false;
        });
      }
      _showMessage(message);
    } finally {
      if (mounted) setState(() => _testingLocalCli = false);
    }
  }

  Future<void> _signInToSync() async {
    final email = _syncEmailController.text.trim();
    final password = _syncPasswordController.text;
    if (email.isEmpty || password.isEmpty) {
      _showMessage('이메일과 비밀번호를 모두 입력해 주세요.');
      return;
    }
    await ref
        .read(syncControllerProvider.notifier)
        .signInSupabase(email, password);
    if (!mounted) return;
    final state = ref.read(syncControllerProvider);
    if (state.errorMessage == null) {
      _syncPasswordController.clear();
      _showMessage('동기화 계정에 로그인했습니다.');
    }
  }

  Future<void> _signUpToSync() async {
    final email = _syncEmailController.text.trim();
    final password = _syncPasswordController.text;
    if (email.isEmpty || password.length < 6) {
      _showMessage('이메일과 6자 이상의 비밀번호를 입력해 주세요.');
      return;
    }
    final signedInImmediately = await ref
        .read(syncControllerProvider.notifier)
        .signUpSupabase(email, password);
    if (!mounted) return;
    final state = ref.read(syncControllerProvider);
    if (state.errorMessage == null) {
      _syncPasswordController.clear();
      _showMessage(
        signedInImmediately
            ? '회원가입과 동기화 로그인을 완료했습니다.'
            : '회원가입이 접수되었습니다. 이메일 인증 후 로그인해 주세요.',
      );
    }
  }

  Future<void> _signOutFromSync() async {
    await ref.read(syncControllerProvider.notifier).signOutSupabase();
    if (mounted) _showMessage('동기화 계정에서 로그아웃했습니다.');
  }

  void _selectPreset(ByokPreset preset) {
    setState(() {
      _preset = preset;
      _connectionStatus = null;
      if (preset != ByokPreset.custom) {
        _baseUrlController.text = preset.defaultBaseUrl;
        _byokModelController.text = preset.defaultModel;
      }
    });
  }

  Future<void> _sendProactiveTest(String studentId, String studentName) async {
    if (_sendingProactiveTest) return;
    setState(() => _sendingProactiveTest = true);
    try {
      await ref
          .read(proactiveSchedulerProvider)
          .sendManualProactive(studentId: studentId, kind: _proactiveTestKind);
      _showMessage('$studentName에게서 메시지가 도착했습니다!');
    } catch (error) {
      _showMessage(_errorMessage(error, '선톡 테스트 메시지를 보내지 못했습니다.'));
    } finally {
      if (mounted) setState(() => _sendingProactiveTest = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(aiSettingsControllerProvider);
    final snapshot = settings.value;

    return Scaffold(
      backgroundColor: PeachTalkColors.chatCanvas,
      appBar: AppBar(
        backgroundColor: PeachTalkColors.pinkPrimary,
        foregroundColor: Colors.white,
        title: const Text(
          'AI 연결 설정',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
      ),
      body: snapshot == null
          ? settings.when(
              loading: () => const Center(
                child: CircularProgressIndicator(
                  color: PeachTalkColors.pinkPrimary,
                ),
              ),
              error: (_, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('AI 연결 설정을 불러오지 못했습니다.'),
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: () =>
                            ref.invalidate(aiSettingsControllerProvider),
                        child: const Text('다시 불러오기'),
                      ),
                    ],
                  ),
                ),
              ),
              data: (_) => const SizedBox.shrink(),
            )
          : Builder(
              builder: (context) {
                _initializeFrom(snapshot);
                if (snapshot.oauth.isSignedIn && !_requestedChatGptModels) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && !_requestedChatGptModels) {
                      _fetchChatGptModels();
                    }
                  });
                }
                final currentChatGptModel = snapshot.oauth.model.isEmpty
                    ? 'gpt-5.1'
                    : snapshot.oauth.model;
                final chatGptModels = _chatGptModels(currentChatGptModel);
                final hasCopilot =
                    _showsCopilotSetup &&
                    snapshot.localCli.preset == LocalCliPreset.copilot;
                return ListView(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_showsCopilotSetup) ...[
                      CopilotSetupCard(
                        saved: snapshot.localCli,
                        active:
                            hasCopilot &&
                            snapshot.mode == LlmProviderMode.localCli,
                        onActivate: (config) => ref
                            .read(aiSettingsControllerProvider.notifier)
                            .saveLocalCliConfig(config, activate: true),
                      ),
                      const SizedBox(height: 16),
                    ],
                    _SecurityNotice(),
                    const SizedBox(height: 16),
                    _SettingsSection(
                      title: '현재 AI 모드 선택',
                      child: Column(
                        children: [
                          _ModeCard(
                            title: 'ChatGPT 계정 로그인 (권장)',
                            selected:
                                snapshot.mode == LlmProviderMode.chatgptOAuth,
                            onTap: () => _setMode(LlmProviderMode.chatgptOAuth),
                          ),
                          if (_showsCopilotSetup) ...[
                            const SizedBox(height: 8),
                            _ModeCard(
                              title: hasCopilot
                                  ? 'GitHub Copilot'
                                  : 'GitHub Copilot 연결 설정 열기',
                              selected:
                                  hasCopilot &&
                                  snapshot.mode == LlmProviderMode.localCli,
                              onTap: () {
                                if (hasCopilot) {
                                  _setMode(LlmProviderMode.localCli);
                                } else {
                                  _scrollController.animateTo(
                                    0,
                                    duration: const Duration(milliseconds: 250),
                                    curve: Curves.easeOut,
                                  );
                                }
                              },
                            ),
                          ],
                          const SizedBox(height: 8),
                          _ModeCard(
                            title: 'API 키 / 로컬 AI 직접 연결',
                            selected: snapshot.mode == LlmProviderMode.byok,
                            onTap: () => _setMode(LlmProviderMode.byok),
                          ),
                          if (!Platform.isAndroid &&
                              !Platform.isIOS &&
                              !hasCopilot) ...[
                            const SizedBox(height: 8),
                            _ModeCard(
                              title: '로컬 CLI',
                              selected:
                                  snapshot.mode == LlmProviderMode.localCli,
                              onTap: () => _setMode(LlmProviderMode.localCli),
                            ),
                          ],
                          const SizedBox(height: 8),
                          _ModeCard(
                            title: '오프라인 임시 답장 (테스트용)',
                            selected: snapshot.mode == LlmProviderMode.mock,
                            onTap: () => _setMode(LlmProviderMode.mock),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (!Platform.isAndroid && !Platform.isIOS) ...[
                      _SettingsSection(
                        title: '로컬 CLI 연결 (데스크톱 전용)',
                        trailing: _localCliStatus == null
                            ? null
                            : _StatusPill(
                                label: _localCliConnectionSucceeded
                                    ? '연결됨'
                                    : '확인 필요',
                                active: _localCliConnectionSucceeded,
                              ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _showsCopilotSetup
                                  ? '컴퓨터에 설치하고 로그인한 CLI를 사용합니다. GitHub Copilot은 위의 전용 설정에서 연결할 수 있습니다.'
                                  : '컴퓨터에 설치하고 로그인한 CLI를 사용합니다.',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.black54,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: LocalCliPreset.values
                                  .where(
                                    (preset) =>
                                        !_showsCopilotSetup ||
                                        preset != LocalCliPreset.copilot,
                                  )
                                  .map(
                                    (preset) => ChoiceChip(
                                      label: Text(preset.displayName),
                                      selected: _localCliPreset == preset,
                                      selectedColor: PeachTalkColors.pinkSoft,
                                      onSelected: (_) =>
                                          _selectLocalCliPreset(preset),
                                    ),
                                  )
                                  .toList(growable: false),
                            ),
                            const SizedBox(height: 16),
                            TextField(
                              controller: _localCliExecutableController,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: const InputDecoration(
                                labelText: '실행 명령',
                                hintText: 'claude, codex, gemini 등',
                              ),
                            ),
                            if (_localCliPreset != LocalCliPreset.copilot) ...[
                              const SizedBox(height: 12),
                              TextField(
                                controller: _localCliArgumentsController,
                                autocorrect: false,
                                enableSuggestions: false,
                                decoration: const InputDecoration(
                                  labelText: '실행 인자',
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            TextField(
                              controller: _localCliModelController,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: const InputDecoration(
                                labelText: '모델 이름 (선택 · 비우면 CLI 기본값)',
                              ),
                            ),
                            if (_localCliStatus != null) ...[
                              const SizedBox(height: 10),
                              Text(
                                _localCliStatus!,
                                style: TextStyle(
                                  color: _localCliConnectionSucceeded
                                      ? Colors.green.shade700
                                      : PeachTalkColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(
                                  child: ElevatedButton(
                                    style: _primaryButtonStyle(),
                                    onPressed:
                                        _savingLocalCli || _testingLocalCli
                                        ? null
                                        : _saveLocalCli,
                                    child: _savingLocalCli
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Text('저장하고 사용하기'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton(
                                    onPressed:
                                        _savingLocalCli || _testingLocalCli
                                        ? null
                                        : _testLocalCli,
                                    child: _testingLocalCli
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Text('CLI 연결 테스트'),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    _SettingsSection(
                      title: 'ChatGPT 계정 로그인',
                      trailing: _StatusPill(
                        label: snapshot.oauth.isSignedIn ? '로그인됨' : '로그인 필요',
                        active: snapshot.oauth.isSignedIn,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownButtonFormField<String>(
                            key: ValueKey(
                              '$currentChatGptModel:${chatGptModels.join(',')}',
                            ),
                            initialValue: currentChatGptModel,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: '모델 이름',
                              suffixIcon: IconButton(
                                tooltip: '모델 새로고침',
                                onPressed:
                                    snapshot.oauth.isSignedIn &&
                                        !_fetchingChatGptModels
                                    ? _fetchChatGptModels
                                    : null,
                                icon: _fetchingChatGptModels
                                    ? const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.refresh_rounded),
                              ),
                            ),
                            items: chatGptModels
                                .map(
                                  (model) => DropdownMenuItem(
                                    value: model,
                                    child: Text(
                                      model,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(growable: false),
                            onChanged: _savingModel
                                ? null
                                : (model) {
                                    if (model != null &&
                                        model != currentChatGptModel) {
                                      _selectChatGptModel(model);
                                    }
                                  },
                          ),
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            style: _primaryButtonStyle(),
                            onPressed: _signingIn ? null : _signIn,
                            icon: _signingIn
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.login_rounded),
                            label: Text(
                              _signingIn ? '로그인을 기다리고 있습니다.' : 'ChatGPT로 로그인',
                            ),
                          ),
                          if (_chatGptStatusMessage != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              _chatGptStatusMessage!,
                              style: TextStyle(
                                color: _chatGptStatusIsError
                                    ? Theme.of(context).colorScheme.error
                                    : Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (snapshot.oauth.isSignedIn) ...[
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: _signingIn ? null : _signOut,
                              child: const Text('로그아웃'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _SettingsSection(
                      title: 'API 키 / 로컬 AI 직접 연결',
                      trailing: _connectionStatus == null
                          ? null
                          : _StatusPill(
                              label: _connectionSucceeded ? '연결됨' : '확인 필요',
                              active: _connectionSucceeded,
                            ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: ByokPreset.values
                                .map(
                                  (preset) => ChoiceChip(
                                    label: Text(_presetLabel(preset)),
                                    selected: _preset == preset,
                                    selectedColor: PeachTalkColors.pinkSoft,
                                    onSelected: (_) => _selectPreset(preset),
                                  ),
                                )
                                .toList(growable: false),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _baseUrlController,
                            keyboardType: TextInputType.url,
                            decoration: const InputDecoration(
                              labelText: '서버 주소 (Base URL)',
                            ),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            key: ValueKey(
                              '$_preset:${_byokModelController.text}:$_usesCustomByokModel',
                            ),
                            initialValue: _usesCustomByokModel
                                ? _customModelValue
                                : _byokModelController.text.trim(),
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: '모델 이름',
                              suffixIcon: IconButton(
                                tooltip: '모델 불러오기',
                                onPressed: _fetchingByokModels
                                    ? null
                                    : _fetchByokModels,
                                icon: _fetchingByokModels
                                    ? const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.refresh_rounded),
                              ),
                            ),
                            items: [
                              ..._modelsForPreset(_preset).map(
                                (model) => DropdownMenuItem(
                                  value: model,
                                  child: Text(
                                    model,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const DropdownMenuItem(
                                value: _customModelValue,
                                child: Text('직접 입력...'),
                              ),
                            ],
                            onChanged: (model) {
                              if (model == null) return;
                              setState(() {
                                _connectionStatus = null;
                                if (model != _customModelValue) {
                                  _byokModelController.text = model;
                                } else if (!_usesCustomByokModel) {
                                  _byokModelController.clear();
                                }
                              });
                            },
                          ),
                          if (_preset == ByokPreset.claude) ...[
                            const SizedBox(height: 10),
                            const Text(
                              'Anthropic Claude 공식 API 키(sk-ant-...)를 사용합니다. '
                              '(Claude 구독 OAuth 로그인은 Anthropic 정책상 외부 앱에 허용되지 않아 공식 API 키만 지원합니다.)',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.black54,
                              ),
                            ),
                          ],
                          if (_usesCustomByokModel) ...[
                            const SizedBox(height: 12),
                            TextField(
                              controller: _byokModelController,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: const InputDecoration(
                                labelText: '직접 입력할 모델 ID',
                              ),
                              onChanged: (_) => setState(() {
                                _connectionStatus = null;
                              }),
                            ),
                          ],
                          const SizedBox(height: 12),
                          TextField(
                            controller: _apiKeyController,
                            obscureText: !_showApiKey,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: 'API 키',
                              helperText: 'Ollama 로컬 AI는 비워 두어도 됩니다.',
                              suffixIcon: IconButton(
                                tooltip: _showApiKey ? 'API 키 숨기기' : 'API 키 보기',
                                onPressed: () =>
                                    setState(() => _showApiKey = !_showApiKey),
                                icon: Icon(
                                  _showApiKey
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                ),
                              ),
                            ),
                          ),
                          if (_connectionStatus != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              _connectionStatus!,
                              style: TextStyle(
                                color: _connectionSucceeded
                                    ? Colors.green.shade700
                                    : PeachTalkColors.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: ElevatedButton(
                                  style: _primaryButtonStyle(),
                                  onPressed: _savingByok || _testingByok
                                      ? null
                                      : _saveByok,
                                  child: _savingByok
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Text('저장하고 사용하기'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _savingByok || _testingByok
                                      ? null
                                      : _testByok,
                                  child: _testingByok
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text('연결 테스트'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _SettingsSection(
                      title: '채팅 화면 설정',
                      child: Column(
                        children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('자동 답장 선택지 표시'),
                            subtitle: const Text(
                              '학생 답장 아래에 파란색 추천 답장 선택지 버튼(최대 2개)을 표시합니다.',
                            ),
                            value: snapshot.showQuickReplyChoices,
                            onChanged: (value) => ref
                                .read(aiSettingsControllerProvider.notifier)
                                .setShowQuickReplyChoices(value),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('2차창작 밈 반영'),
                            subtitle: const Text(
                              '켜면 각 학생의 대표적인 팬덤·2차창작 밈 설정도 대화에 자연스럽게 반영됩니다.',
                            ),
                            value: snapshot.includeFanonMemes,
                            onChanged: (value) => ref
                                .read(aiSettingsControllerProvider.notifier)
                                .setIncludeFanonMemes(value),
                          ),
                          if (ref
                              .read(windowsAutostartServiceProvider)
                              .isSupported)
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                Platform.isMacOS
                                    ? 'macOS 로그인 시 자동 실행'
                                    : 'Windows 로그인 시 자동 실행',
                              ),
                              subtitle: Text(
                                Platform.isMacOS
                                    ? 'macOS에 로그인할 때 PeachTalk을 자동으로 실행합니다.'
                                    : 'Windows에 로그인할 때 PeachTalk을 자동으로 실행합니다.',
                              ),
                              value: _windowsAutostartEnabled ?? false,
                              onChanged:
                                  _windowsAutostartEnabled == null ||
                                      _togglingAutostart
                                  ? null
                                  : _setWindowsAutostart,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _buildProactiveSettingsSection(),
                    if (isVoiceCallAvailable) ...[
                      const SizedBox(height: 16),
                      const VoiceSettingsSection(),
                    ],
                    if (configuredSyncBackend != SyncBackend.none) ...[
                      const SizedBox(height: 16),
                      _SyncSettingsSection(
                        emailController: _syncEmailController,
                        passwordController: _syncPasswordController,
                        onSignIn: _signInToSync,
                        onSignUp: _signUpToSync,
                        onSignOut: _signOutFromSync,
                      ),
                    ],
                    const SizedBox(height: 16),
                    _SettingsSection(
                      title: '데이터 관리',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            '테스트 중 쌓인 대화를 한 번에 비우고 처음부터 다시 시작할 수 있습니다.',
                            style: TextStyle(
                              color: PeachTalkColors.textSecondary,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red.shade700,
                              side: BorderSide(color: Colors.red.shade700),
                              minimumSize: const Size(0, 48),
                            ),
                            onPressed: _showClearAllChatsDialog,
                            icon: const Icon(Icons.delete_sweep_outlined),
                            label: const Text('전체 대화 / 기억 삭제'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],
                );
              },
            ),
    );
  }

  Widget _buildProactiveSettingsSection() {
    final settingsAsync = ref.watch(proactiveSettingsControllerProvider);
    final studentsAsync = ref.watch(studentSummariesProvider);
    final settings = settingsAsync.value;
    if (settings == null) {
      return const _SettingsSection(
        title: '선톡 · 안읽씹/읽씹 반응 설정',
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final teacher = ref.watch(teacherProfileProvider).value;
    final effectiveQuiet = settings.effectiveQuietWindow(teacher?.sharedNotes);
    final students = studentsAsync.value ?? const [];
    final selectedStudentId =
        students.any((summary) => summary.student.id == _proactiveTestStudentId)
        ? _proactiveTestStudentId
        : students.isEmpty
        ? null
        : students.first.student.id;
    final selectedStudent = selectedStudentId == null
        ? null
        : students.firstWhere(
            (summary) => summary.student.id == selectedStudentId,
          );
    final controller = ref.read(proactiveSettingsControllerProvider.notifier);
    final usesLocalDesktopNotifications =
        configuredSyncBackend == SyncBackend.none &&
        (Platform.isWindows || Platform.isMacOS);

    return _SettingsSection(
      title: '선톡 · 안읽씹/읽씹 반응 설정',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('전체 선톡 켜기/끄기'),
            value: settings.enabled,
            onChanged: controller.setEnabled,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('안읽씹 · 읽씹 투정 켜기/끄기'),
            subtitle: const Text('메시지를 안 읽거나 읽고 답장이 없을 때 학생 성격에 맞게 반응합니다.'),
            value: settings.unansweredReactionEnabled,
            onChanged: controller.setUnansweredReactionEnabled,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              usesLocalDesktopNotifications
                  ? '로컬 데스크톱 알림'
                  : '기기 알림 (모바일 / 데스크톱)',
            ),
            subtitle: Text(
              usesLocalDesktopNotifications
                  ? '선톡이나 읽씹 반응이 오면 시스템 알림으로 알려 줍니다.'
                  : '선톡이나 읽씹 반응이 오면 이 기기의 시스템 알림으로 알려 줍니다.',
            ),
            value: settings.osNotificationsEnabled,
            onChanged: controller.setOsNotificationsEnabled,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _sendTestNotification,
              icon: const Icon(Icons.notifications_active_outlined),
              label: Text(
                usesLocalDesktopNotifications
                    ? '시스템 알림 테스트'
                    : '기기 알림 권한 확인 · 테스트 알림',
              ),
            ),
          ),
          const SizedBox(height: 8),
          const Text('선톡 받을 대상', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            '152명 전체에서 선톡이 쏟아지지 않도록 받을 대상을 제한합니다.',
            style: TextStyle(
              color: PeachTalkColors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: ProactiveTargetScope.values
                .map(
                  (scope) => ChoiceChip(
                    label: Text(scope.label),
                    selected: settings.targetScope == scope,
                    selectedColor: PeachTalkColors.pinkSoft,
                    onSelected: (_) => controller.setTargetScope(scope),
                  ),
                )
                .toList(growable: false),
          ),
          const SizedBox(height: 16),
          const Text('전체 선톡 빈도', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: ProactiveFrequency.values
                .map(
                  (frequency) => ChoiceChip(
                    label: Text(frequency.label),
                    selected: settings.frequency == frequency,
                    selectedColor: PeachTalkColors.pinkSoft,
                    onSelected: (_) => controller.setFrequency(frequency),
                  ),
                )
                .toList(growable: false),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('수면 · 방해 금지 시간'),
            subtitle: const Text('이 시간 동안은 선톡, 읽씹 반응, 무시에 따른 감정 쌓임이 모두 중단됩니다.'),
            value: settings.quietHoursEnabled,
            onChanged: (enabled) => controller.setQuietHours(enabled: enabled),
          ),
          if (settings.quietHoursEnabled) ...[
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    key: ValueKey('quiet-start-${settings.quietStartHour}'),
                    initialValue: settings.quietStartHour,
                    decoration: const InputDecoration(
                      labelText: '시작 시각',
                      isDense: true,
                    ),
                    items: List.generate(
                      24,
                      (hour) =>
                          DropdownMenuItem(value: hour, child: Text('$hour시')),
                    ),
                    onChanged: (h) {
                      if (h != null) controller.setQuietHours(startHour: h);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<int>(
                    key: ValueKey('quiet-end-${settings.quietEndHour}'),
                    initialValue: settings.quietEndHour,
                    decoration: const InputDecoration(
                      labelText: '종료 시각',
                      isDense: true,
                    ),
                    items: List.generate(
                      24,
                      (hour) =>
                          DropdownMenuItem(value: hour, child: Text('$hour시')),
                    ),
                    onChanged: (h) {
                      if (h != null) controller.setQuietHours(endHour: h);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              effectiveQuiet.fromTeacherNotes
                  ? '선생님 소개 메모의 수면 시간(${effectiveQuiet.startHour}시 ~ ${effectiveQuiet.endHour}시)이 자동으로 우선 적용 중입니다.'
                  : '선생님 소개 메모에 수면 시간(예: 수면 시간 02:00~10:00)을 적어 두면 자동으로 반영됩니다.',
              style: const TextStyle(
                color: PeachTalkColors.textSecondary,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
          const Divider(height: 32),
          const Text(
            '선톡 즉시 테스트',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: selectedStudentId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: '학생 선택',
              isDense: true,
            ),
            items: students
                .map(
                  (summary) => DropdownMenuItem(
                    value: summary.student.id,
                    child: Text(summary.student.name),
                  ),
                )
                .toList(growable: false),
            onChanged: (studentId) {
              setState(() => _proactiveTestStudentId = studentId);
            },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: ProactiveTriggerKind.values
                .map(
                  (kind) => ChoiceChip(
                    label: Text(kind.label),
                    selected: _proactiveTestKind == kind,
                    selectedColor: PeachTalkColors.pinkSoft,
                    onSelected: (_) =>
                        setState(() => _proactiveTestKind = kind),
                  ),
                )
                .toList(growable: false),
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            style: _primaryButtonStyle(),
            onPressed: selectedStudent == null || _sendingProactiveTest
                ? null
                : () => _sendProactiveTest(
                    selectedStudent.student.id,
                    selectedStudent.student.name,
                  ),
            icon: _sendingProactiveTest
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.send_rounded),
            label: const Text('지금 선톡 받아보기'),
          ),
        ],
      ),
    );
  }
}

ButtonStyle _primaryButtonStyle() => ElevatedButton.styleFrom(
  backgroundColor: PeachTalkColors.pinkPrimary,
  foregroundColor: Colors.white,
  disabledBackgroundColor: PeachTalkColors.pinkPrimary.withValues(alpha: 0.45),
  minimumSize: const Size(0, 48),
);

String _presetLabel(ByokPreset preset) => switch (preset) {
  ByokPreset.openai => 'OpenAI',
  ByokPreset.claude => 'Claude',
  ByokPreset.gemini => 'Gemini',
  ByokPreset.grok => 'Grok (xAI)',
  ByokPreset.openrouter => 'OpenRouter',
  ByokPreset.ollama => 'Ollama (로컬)',
  ByokPreset.custom => '직접 입력',
};

class _SyncSettingsSection extends ConsumerWidget {
  const _SyncSettingsSection({
    required this.emailController,
    required this.passwordController,
    required this.onSignIn,
    required this.onSignUp,
    required this.onSignOut,
  });

  final TextEditingController emailController;
  final TextEditingController passwordController;
  final Future<void> Function() onSignIn;
  final Future<void> Function() onSignUp;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _SettingsSection(
      title: '기기 간 동기화 (선택)',
      trailing: switch (configuredSyncBackend) {
        SyncBackend.none => const _StatusPill(label: '오프라인 전용', active: false),
        SyncBackend.supabase => _StatusPill(
          label: ref.watch(syncControllerProvider).isAuthenticated
              ? '로그인됨'
              : '로그인 필요',
          active: ref.watch(syncControllerProvider).isAuthenticated,
        ),
        SyncBackend.gdrive => const _StatusPill(label: '준비 중', active: false),
      },
      child: switch (configuredSyncBackend) {
        SyncBackend.none => const Text(
          '동기화 기능이 꺼져 있습니다. 모든 대화와 기억은 이 기기에만 안전하게 저장됩니다.',
          style: TextStyle(color: PeachTalkColors.textSecondary, height: 1.45),
        ),
        SyncBackend.supabase => _SupabaseSyncSettings(
          state: ref.watch(syncControllerProvider),
          emailController: emailController,
          passwordController: passwordController,
          onSignIn: onSignIn,
          onSignUp: onSignUp,
          onSignOut: onSignOut,
          onSync: () => ref.read(syncControllerProvider.notifier).syncNow(),
        ),
        SyncBackend.gdrive => const Text(
          'Google Drive 동기화 (준비 중)',
          style: TextStyle(color: PeachTalkColors.textSecondary, height: 1.45),
        ),
      },
    );
  }
}

class _SupabaseSyncSettings extends StatelessWidget {
  const _SupabaseSyncSettings({
    required this.state,
    required this.emailController,
    required this.passwordController,
    required this.onSignIn,
    required this.onSignUp,
    required this.onSignOut,
    required this.onSync,
  });

  final SyncUiState state;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final Future<void> Function() onSignIn;
  final Future<void> Function() onSignUp;
  final Future<void> Function() onSignOut;
  final Future<void> Function() onSync;

  @override
  Widget build(BuildContext context) {
    final result = state.lastResult;
    final lastSync = result?.cursor == null
        ? null
        : DateTime.tryParse(result!.cursor!)?.toLocal();
    final statusMessage =
        state.errorMessage ??
        result?.message ??
        (result == null
            ? '아직 동기화하지 않았습니다.'
            : result.ran
            ? '동기화가 완료되었습니다. 보낸 변경 ${result.pushedCount}개, 받은 변경 ${result.pulledCount}개'
            : '동기화를 실행하지 못했습니다. 로그인 상태를 확인해 주세요.');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          state.isAuthenticated
              ? '${state.userEmail ?? '현재 계정'}으로 로그인되어 있습니다.'
              : 'Supabase 계정으로 로그인하면 대화와 기억을 기기 간에 동기화할 수 있습니다.',
          style: const TextStyle(
            color: PeachTalkColors.textSecondary,
            height: 1.45,
          ),
        ),
        if (!state.isAuthenticated) ...[
          const SizedBox(height: 14),
          TextField(
            controller: emailController,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            autocorrect: false,
            decoration: const InputDecoration(labelText: '동기화 계정 이메일'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: passwordController,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: state.isSyncing ? null : (_) => onSignIn(),
            decoration: const InputDecoration(labelText: '동기화 계정 비밀번호'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  style: _primaryButtonStyle(),
                  onPressed: state.isSyncing ? null : onSignIn,
                  icon: const Icon(Icons.login_rounded),
                  label: const Text('로그인'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                  ),
                  onPressed: state.isSyncing ? null : onSignUp,
                  icon: const Icon(Icons.person_add_alt_1_rounded),
                  label: const Text('회원가입'),
                ),
              ),
            ],
          ),
        ] else ...[
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: state.isSyncing ? null : onSignOut,
            child: const Text('로그아웃'),
          ),
        ],
        const SizedBox(height: 16),
        Text(
          '동기화 대기 변경: ${state.pendingOutboxCount}개',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          lastSync == null
              ? statusMessage
              : '마지막 동기화: ${_formatSyncTime(lastSync)}\n$statusMessage',
          style: TextStyle(
            color: state.errorMessage == null
                ? PeachTalkColors.textSecondary
                : Colors.red.shade700,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          style: _primaryButtonStyle(),
          onPressed: state.isSyncing || !state.isAuthenticated ? null : onSync,
          icon: state.isSyncing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.sync_rounded),
          label: Text(state.isSyncing ? '동기화 중입니다.' : '지금 동기화'),
        ),
      ],
    );
  }
}

String _formatSyncTime(DateTime value) {
  String twoDigits(int number) => number.toString().padLeft(2, '0');
  return '${value.year}.${twoDigits(value.month)}.${twoDigits(value.day)} '
      '${twoDigits(value.hour)}:${twoDigits(value.minute)}';
}

class _SecurityNotice extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PeachTalkColors.pinkSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: PeachTalkColors.pinkPrimary.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.shield_outlined, color: PeachTalkColors.pinkDeep),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '피치톡은 API 키와 로그인 정보를 기기별로 관리합니다.'
              '${Platform.isWindows || Platform.isMacOS ? ' GitHub 로그인 정보는 Copilot CLI가 관리합니다.' : ''}',
              style: const TextStyle(
                color: PeachTalkColors.textPrimary,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      color: PeachTalkColors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.title,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? PeachTalkColors.pinkSoft : PeachTalkColors.surfaceWhite,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected
              ? PeachTalkColors.pinkPrimary
              : PeachTalkColors.borderSubtle,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: selected
                    ? PeachTalkColors.pinkDeep
                    : PeachTalkColors.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: PeachTalkColors.textPrimary,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: active
            ? Colors.green.withValues(alpha: 0.12)
            : PeachTalkColors.statusPillBg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: active ? Colors.green.shade700 : PeachTalkColors.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
