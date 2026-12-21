import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/llm/memory_summarizer.dart';
import '../../data/llm/providers/byok_llm_provider.dart';
import '../../data/llm/providers/chatgpt_oauth_provider.dart';
import '../../data/llm/providers/local_cli_llm_provider.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/local_providers.dart';
import '../../data/sync/sync_providers.dart';
import '../chat/chat_providers.dart';

Future<void> persistSyncedPreferences(
  Ref ref, {
  bool? showQuickReplyChoices,
  bool? includeFanonMemes,
  Map<String, Object?>? proactiveJson,
}) async {
  final repository = ref.read(driftRepositoryProvider);
  final profile = await repository.getTeacherProfile();
  final merged = <String, Object?>{};
  final encoded = profile?.preferencesJson.trim();
  if (encoded != null && encoded.isNotEmpty) {
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is Map) {
        merged.addAll(
          decoded.map((key, value) => MapEntry(key.toString(), value)),
        );
      }
    } on FormatException {
      // Replace malformed preference data with the supplied safe preferences.
    }
  }
  if (showQuickReplyChoices != null) {
    merged['showQuickReplyChoices'] = showQuickReplyChoices;
  }
  if (includeFanonMemes != null) {
    merged['includeFanonMemes'] = includeFanonMemes;
  }
  if (proactiveJson != null) merged['proactive'] = proactiveJson;
  await repository.updateSyncedPreferencesJson(jsonEncode(merged));
  unawaited(
    ref.read(syncControllerProvider.notifier).syncInBackgroundIfAuthenticated(),
  );
}

final secureKeyValueStoreProvider = Provider<SecureKeyValueStore>(
  (ref) => FlutterSecureKeyValueStore(),
);

final secureCredentialStoreProvider = Provider<SecureCredentialStore>(
  (ref) => SecureCredentialStore(ref.watch(secureKeyValueStoreProvider)),
);

final chatGptOAuthProvider = Provider<ChatGptOAuthProvider>(
  (ref) => ChatGptOAuthProvider(
    credentialStore: ref.watch(secureCredentialStoreProvider),
  ),
);

final byokLlmProvider = Provider<ByokLlmProvider>(
  (ref) => ByokLlmProvider(
    credentialStore: ref.watch(secureCredentialStoreProvider),
  ),
);

final localCliLlmProvider = Provider<LocalCliLlmProvider>(
  (ref) => LocalCliLlmProvider(
    credentialStore: ref.watch(secureCredentialStoreProvider),
  ),
);

final aiSettingsControllerProvider =
    AsyncNotifierProvider<AiSettingsController, AiSettingsSnapshot>(
      AiSettingsController.new,
    );

class AiSettingsController extends AsyncNotifier<AiSettingsSnapshot> {
  SecureCredentialStore get _credentialStore =>
      ref.read(secureCredentialStoreProvider);

  @override
  Future<AiSettingsSnapshot> build() {
    return ref.watch(secureCredentialStoreProvider).loadSettings();
  }

  Future<void> _refresh() async {
    state = await AsyncValue.guard(_credentialStore.loadSettings);
  }

  Future<void> setMode(LlmProviderMode mode) async {
    await _credentialStore.saveMode(mode);
    await _refresh();
  }

  Future<void> setShowQuickReplyChoices(bool enabled) async {
    await ref
        .read(secureCredentialStoreProvider)
        .saveShowQuickReplyChoices(enabled);
    await _refresh();
    await persistSyncedPreferences(ref, showQuickReplyChoices: enabled);
  }

  Future<void> setIncludeFanonMemes(bool enabled) async {
    await _credentialStore.saveIncludeFanonMemes(enabled);
    await _refresh();
    await persistSyncedPreferences(ref, includeFanonMemes: enabled);
  }

  Future<void> applySyncedPreferences({
    bool? showQuickReplyChoices,
    bool? includeFanonMemes,
  }) async {
    final current = await _credentialStore.loadSettings();
    var changed = false;
    if (showQuickReplyChoices != null &&
        showQuickReplyChoices != current.showQuickReplyChoices) {
      await _credentialStore.saveShowQuickReplyChoices(showQuickReplyChoices);
      changed = true;
    }
    if (includeFanonMemes != null &&
        includeFanonMemes != current.includeFanonMemes) {
      await _credentialStore.saveIncludeFanonMemes(includeFanonMemes);
      changed = true;
    }
    if (changed) await _refresh();
  }

  Future<ChatGptOAuthCredentials> signInWithChatGpt() async {
    final credentials = await ref.read(chatGptOAuthProvider).signIn();
    await _credentialStore.saveMode(LlmProviderMode.chatgptOAuth);
    await _refresh();
    return credentials;
  }

  Future<void> signOutChatGpt() async {
    await ref.read(chatGptOAuthProvider).signOut();
    await _refresh();
  }

  Future<void> updateChatGptModel(String model) async {
    await _credentialStore.saveChatGptModel(model.trim());
    await _refresh();
  }

  Future<List<String>> fetchChatGptModels() {
    return ref.read(chatGptOAuthProvider).fetchAvailableModels();
  }

  Future<void> saveByokConfig(ByokConfig config, {bool activate = true}) async {
    await _credentialStore.saveByokConfig(config);
    if (activate) await _credentialStore.saveMode(LlmProviderMode.byok);
    await _refresh();
  }

  Future<String> testByokConnection() {
    return ref.read(byokLlmProvider).testConnection();
  }

  Future<List<String>> fetchByokModels(ByokConfig config) {
    return ref.read(byokLlmProvider).fetchAvailableModels(config);
  }

  Future<void> saveLocalCliConfig(
    LocalCliConfig config, {
    bool activate = true,
  }) async {
    await _credentialStore.saveLocalCliConfig(config);
    if (activate) await _credentialStore.saveMode(LlmProviderMode.localCli);
    await _refresh();
  }

  Future<String> testLocalCliConnection(LocalCliConfig candidate) {
    return ref.read(localCliLlmProvider).testConnection(candidate);
  }
}

final memorySummarizerProvider = Provider<MemorySummarizer>((ref) {
  final summarizer = MemorySummarizer(
    repository: ref.watch(driftRepositoryProvider),
    llmProviderReader: () => ref.read(llmProviderProvider),
  );
  ref.onDispose(summarizer.dispose);
  return summarizer;
});
