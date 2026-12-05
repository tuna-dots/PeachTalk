import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/config/sync_config.dart';
import '../../core/platform/local_notification_service.dart';
import '../../data/llm/llm_provider.dart';
import '../../data/llm/providers/byok_llm_provider.dart';
import '../../data/llm/providers/chatgpt_oauth_provider.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/app_database.dart';
import '../../data/local/drift_repository.dart';
import '../../data/local/seed/initial_seed.dart';
import '../../data/sync/adapters/supabase_sync_adapter.dart';
import '../../data/sync/sync_engine.dart';
import 'proactive_models.dart';
import 'proactive_providers.dart';
import 'proactive_scheduler.dart';

const proactiveSettingsStorageKey = 'peachtalk_proactive_settings_v1';

final class BackgroundSyncOutcome {
  const BackgroundSyncOutcome({
    required this.authenticated,
    this.result,
    this.syncedSettings,
  });

  final bool authenticated;
  final SyncRunResult? result;
  final ProactiveSettings? syncedSettings;
}

Future<void> runBackgroundProactiveTask({
  required SecureKeyValueStore secretStore,
  required ProactiveSettings initialSettings,
  required Future<BackgroundSyncOutcome> Function() syncFirst,
  required Future<String?> Function(String studentId) studentNameFor,
  required Future<void> Function({
    required String title,
    required String body,
    required String studentId,
  })
  notify,
  required Future<ProactiveNotificationEvent?> Function(
    ProactiveSettings settings,
  )
  runProactive,
  required Future<void> Function() resync,
  DateTime Function()? nowUtc,
}) async {
  final now = (nowUtc ?? () => DateTime.now().toUtc())().toUtc();
  var settings = initialSettings;
  final sync = await syncFirst();
  if (sync.syncedSettings != null) settings = sync.syncedSettings!;
  final alerts = sync.result?.newUnreadStudentMessages ?? const [];
  for (final alert in alerts) {
    if (!settings.osNotificationsEnabled) break;
    final name = await studentNameFor(alert.studentId);
    if (name == null) continue;
    await notify(
      title: name,
      body: alert.effectiveNotificationBody,
      studentId: alert.studentId,
    );
  }
  if (alerts.isNotEmpty) {
    await secretStore.write(proactiveLastSentUtcKey, now.toIso8601String());
    return;
  }
  if (!settings.enabled) return;
  final lastText = await secretStore.read(proactiveLastSentUtcKey);
  final last = lastText == null ? null : DateTime.tryParse(lastText)?.toUtc();
  if (last != null && now.difference(last) < const Duration(minutes: 25)) {
    return;
  }
  final event = await runProactive(settings);
  if (event == null) return;
  if (settings.osNotificationsEnabled) {
    await notify(
      title: event.studentName,
      body: event.effectiveNotificationBody,
      studentId: event.studentId,
    );
  }
  await secretStore.write(proactiveLastSentUtcKey, now.toIso8601String());
  if (sync.authenticated) await resync();
}

Future<void> runAndroidBackgroundProactiveCheck() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  const backgroundChannel = MethodChannel('com.peachtalk/background');
  final db = AppDatabase();
  SupabaseSyncAdapter? adapter;
  try {
    final repository = DriftRepository(db);
    final secretStore = FlutterSecureKeyValueStore();
    final credentialStore = SecureCredentialStore(secretStore);
    final settings = await _loadProactiveSettings(secretStore);
    await loadStudentCatalog();
    final aiSettings = await credentialStore.loadSettings();
    SyncEngine? syncEngine;

    Future<BackgroundSyncOutcome> syncFirst() async {
      if (configuredSyncBackend != SyncBackend.supabase) {
        return const BackgroundSyncOutcome(authenticated: false);
      }
      adapter = SupabaseSyncAdapter(secretStore: secretStore);
      if (!await adapter!.isAuthenticated()) {
        return const BackgroundSyncOutcome(authenticated: false);
      }
      syncEngine = SyncEngine(
        repository: repository,
        adapter: adapter!,
        cursorStore: secretStore,
      );
      final result = await syncEngine!.syncNow();
      for (final studentId in result.readStudentIds) {
        if (await repository.unreadStudentMessageCount(studentId) == 0) {
          await LocalNotificationService().cancelNotification(studentId);
        }
      }
      final synced = await _readSyncedProactiveSettings(repository);
      if (synced != null) {
        await secretStore.write(
          proactiveSettingsStorageKey,
          jsonEncode(synced.toJson()),
        );
      }
      return BackgroundSyncOutcome(
        authenticated: true,
        result: result,
        syncedSettings: synced,
      );
    }

    LlmProvider? llmProvider;
    await runBackgroundProactiveTask(
      secretStore: secretStore,
      initialSettings: settings,
      syncFirst: syncFirst,
      studentNameFor: (id) async =>
          (await repository.watchStudent(id).first)?.name,
      notify: ({required title, required body, required studentId}) =>
          LocalNotificationService().showProactiveNotification(
            title: title,
            body: body,
            studentId: studentId,
          ),
      runProactive: (latestSettings) async {
        llmProvider = switch (aiSettings.mode) {
          LlmProviderMode.chatgptOAuth => ChatGptOAuthProvider(
            credentialStore: credentialStore,
          ),
          LlmProviderMode.byok => ByokLlmProvider(
            credentialStore: credentialStore,
          ),
          LlmProviderMode.localCli => null,
          LlmProviderMode.mock => null,
        };
        final provider = llmProvider;
        if (provider == null || !await provider.isConfigured()) return null;
        return ProactiveScheduler(
          repository: repository,
          llmProviderReader: () => provider,
          activeRoomStudentIdReader: () => null,
          isStudentTypingReader: (_) => false,
          includeFanonMemesReader: () => aiSettings.includeFanonMemes,
          onNotification: (_) {},
        ).runCycle(latestSettings);
      },
      resync: () async {
        await syncEngine?.syncNow();
      },
    );
  } catch (error, stackTrace) {
    debugPrint('PeachTalk background proactive error: $error\n$stackTrace');
  } finally {
    adapter?.dispose();
    await db.close();
    try {
      await backgroundChannel.invokeMethod<void>('complete');
    } catch (error) {
      debugPrint('PeachTalk background completion error: $error');
    }
  }
}

Future<ProactiveSettings> _loadProactiveSettings(
  SecureKeyValueStore store,
) async {
  final encoded = await store.read(proactiveSettingsStorageKey);
  if (encoded == null || encoded.isEmpty) return const ProactiveSettings();
  try {
    final decoded = jsonDecode(encoded);
    if (decoded is Map) {
      return ProactiveSettings.fromJson(
        decoded.map((key, value) => MapEntry(key.toString(), value)),
      );
    }
  } catch (_) {}
  return const ProactiveSettings();
}

Future<ProactiveSettings?> _readSyncedProactiveSettings(
  DriftRepository repository,
) async {
  final encoded = (await repository.getTeacherProfile())?.preferencesJson
      .trim();
  if (encoded == null || encoded.isEmpty) return null;
  try {
    final decoded = jsonDecode(encoded);
    if (decoded is! Map || decoded['proactive'] is! Map) return null;
    return ProactiveSettings.fromJson(
      (decoded['proactive'] as Map).map(
        (key, value) => MapEntry(key.toString(), value),
      ),
    );
  } catch (_) {
    return null;
  }
}
