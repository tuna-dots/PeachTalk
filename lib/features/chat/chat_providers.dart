import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/llm/llm_provider.dart';
import '../../data/llm/providers/mock_llm_provider.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/app_database.dart';
import '../../data/local/local_providers.dart';
import '../settings/settings_providers.dart';
import 'chat_controller.dart';

final llmProviderProvider = Provider<LlmProvider>((ref) {
  final settingsAsync = ref.watch(aiSettingsControllerProvider);
  return settingsAsync.when(
    data: (settings) => _resolveProviderForMode(ref, settings.mode),
    loading: () => _AwaitingSettingsLlmProvider(ref),
    error: (_, _) => const MockLlmProvider(),
  );
});

LlmProvider _resolveProviderForMode(Ref ref, LlmProviderMode mode) {
  return switch (mode) {
    LlmProviderMode.chatgptOAuth => ref.read(chatGptOAuthProvider),
    LlmProviderMode.byok => ref.read(byokLlmProvider),
    LlmProviderMode.localCli => ref.read(localCliLlmProvider),
    LlmProviderMode.mock => const MockLlmProvider(),
  };
}

final class _AwaitingSettingsLlmProvider implements LlmProvider {
  const _AwaitingSettingsLlmProvider(this._ref);

  final Ref _ref;

  @override
  String get id => 'loading';

  @override
  String get displayName => 'AI 설정 불러오는 중';

  Future<LlmProvider> _resolve() async {
    try {
      final settings = await _ref.read(aiSettingsControllerProvider.future);
      return _resolveProviderForMode(_ref, settings.mode);
    } catch (_) {
      return const MockLlmProvider();
    }
  }

  @override
  Future<bool> isConfigured() async => (await _resolve()).isConfigured();

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async =>
      (await _resolve()).generateReply(payload);

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async =>
      (await _resolve()).summarizeMemory(request);
}

final bubbleDelayCalculatorProvider = Provider<BubbleDelayCalculator>(
  (ref) => defaultBubbleDelayCalculator,
);

class ActiveChatStudentNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void setStudentId(String? studentId) => state = studentId;
}

final activeChatStudentIdProvider =
    NotifierProvider<ActiveChatStudentNotifier, String?>(
      ActiveChatStudentNotifier.new,
    );

final chatControllerProvider = NotifierProvider<ChatController, ChatUiState>(
  ChatController.new,
);

final studentDetailProvider = StreamProvider.family<Student?, String>((
  ref,
  studentId,
) {
  return ref.watch(driftRepositoryProvider).watchStudent(studentId);
});

final studentMessagesProvider = StreamProvider.family<List<Message>, String>((
  ref,
  studentId,
) {
  return ref.watch(driftRepositoryProvider).watchMessages(studentId);
});

final studentMemoryProvider = StreamProvider.family<StudentMemory?, String>((
  ref,
  studentId,
) {
  return ref.watch(driftRepositoryProvider).watchStudentMemory(studentId);
});
