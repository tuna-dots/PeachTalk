import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/sync_config.dart';
import '../../features/chat/chat_providers.dart';
import '../../features/proactive/proactive_models.dart';
import '../../features/proactive/proactive_providers.dart';
import '../../features/settings/settings_providers.dart';
import '../local/local_providers.dart';
import 'adapters/gdrive_sync_adapter_stub.dart';
import 'adapters/noop_sync_adapter.dart';
import 'adapters/supabase_sync_adapter.dart';
import 'sync_adapter.dart';
import 'sync_engine.dart';

final syncAdapterProvider = Provider<SyncAdapter>((ref) {
  return switch (configuredSyncBackend) {
    SyncBackend.none => NoopSyncAdapter(),
    SyncBackend.gdrive => GoogleDriveSyncAdapterStub(),
    SyncBackend.supabase => _createSupabaseAdapter(ref),
  };
});

SyncAdapter _createSupabaseAdapter(Ref ref) {
  final adapter = SupabaseSyncAdapter(
    secretStore: ref.watch(secureKeyValueStoreProvider),
  );
  ref.onDispose(adapter.dispose);
  return adapter;
}

final syncEngineProvider = Provider<SyncEngine>((ref) {
  return SyncEngine(
    repository: ref.watch(driftRepositoryProvider),
    adapter: ref.watch(syncAdapterProvider),
    cursorStore: ref.watch(secureKeyValueStoreProvider),
  );
});

final class SyncUiState {
  const SyncUiState({
    this.isSyncing = false,
    this.isAuthenticated = false,
    this.pendingOutboxCount = 0,
    this.userEmail,
    this.lastResult,
    this.errorMessage,
  });

  final bool isSyncing;
  final bool isAuthenticated;
  final int pendingOutboxCount;
  final String? userEmail;
  final SyncRunResult? lastResult;
  final String? errorMessage;

  SyncUiState copyWith({
    bool? isSyncing,
    bool? isAuthenticated,
    int? pendingOutboxCount,
    String? userEmail,
    bool clearUserEmail = false,
    SyncRunResult? lastResult,
    String? errorMessage,
    bool clearError = false,
  }) {
    return SyncUiState(
      isSyncing: isSyncing ?? this.isSyncing,
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      pendingOutboxCount: pendingOutboxCount ?? this.pendingOutboxCount,
      userEmail: clearUserEmail ? null : userEmail ?? this.userEmail,
      lastResult: lastResult ?? this.lastResult,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
    );
  }
}

final syncControllerProvider = NotifierProvider<SyncController, SyncUiState>(
  SyncController.new,
);

final syncTickerProvider = Provider<Timer?>((ref) {
  final isAuthenticated = ref.watch(
    syncControllerProvider.select((state) => state.isAuthenticated),
  );
  if (configuredSyncBackend == SyncBackend.none ||
      !isAuthenticated ||
      Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }
  final timer = Timer.periodic(const Duration(seconds: 10), (_) {
    unawaited(
      ref
          .read(syncControllerProvider.notifier)
          .syncInBackgroundIfAuthenticated(),
    );
  });
  ref.onDispose(timer.cancel);
  return timer;
});

final class SyncController extends Notifier<SyncUiState> {
  static const _pushDeviceIdKey = 'peachtalk_push_device_id_v1';

  bool _resyncQueued = false;

  @override
  SyncUiState build() {
    Future<void>.microtask(_initializeSyncState);
    return const SyncUiState();
  }

  Future<void> _initializeSyncState() async {
    await _refreshStatus();
    if (!ref.mounted) return;
    if (configuredSyncBackend != SyncBackend.none && state.isAuthenticated) {
      await registerPushTokenIfAndroid();
      await syncInBackgroundIfAuthenticated();
    }
    if (ref.mounted) await _applyPulledPreferences();
  }

  Future<void> syncNow() async {
    if (state.isSyncing) return;
    state = state.copyWith(isSyncing: true, clearError: true);
    try {
      final result = await ref.read(syncEngineProvider).syncNow();
      if (!ref.mounted) return;
      state = state.copyWith(lastResult: result);
      await _dismissReadNotifications(result);
      if (result.ran && result.pulledCount > 0) {
        await _applyPulledPreferences();
      }
      if (result.ran && result.newUnreadStudentMessages.isNotEmpty) {
        await _showSyncedMessageNotifications(result.newUnreadStudentMessages);
      }
      await _refreshStatus();
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(errorMessage: _messageFor(error));
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isSyncing: false);
        if (_resyncQueued) {
          _resyncQueued = false;
          unawaited(syncInBackgroundIfAuthenticated());
        }
      }
    }
  }

  Future<void> _dismissReadNotifications(SyncRunResult result) async {
    final repository = ref.read(driftRepositoryProvider);
    final notificationService = ref.read(localNotificationServiceProvider);
    final banner = ref.read(latestProactiveBannerProvider);
    final studentIds = <String>{...result.readStudentIds};
    if (banner != null) studentIds.add(banner.studentId);
    for (final studentId in studentIds) {
      if (await repository.unreadStudentMessageCount(studentId) != 0) continue;
      await notificationService.cancelNotification(studentId);
      if (!ref.mounted) return;
      final currentBanner = ref.read(latestProactiveBannerProvider);
      if (currentBanner?.studentId == studentId) {
        ref.read(latestProactiveBannerProvider.notifier).clear();
      }
    }
  }

  Future<void> registerPushTokenIfAndroid() async {
    if (!Platform.isAndroid) return;
    final adapter = ref.read(syncAdapterProvider);
    if (adapter is! SupabaseSyncAdapter || !await adapter.isAuthenticated()) {
      return;
    }
    final token = await ref
        .read(localNotificationServiceProvider)
        .getFcmToken();
    if (token == null || token.isEmpty) return;
    final store = ref.read(secureKeyValueStoreProvider);
    var deviceId = await store.read(_pushDeviceIdKey);
    if (deviceId == null || deviceId.isEmpty) {
      deviceId = _newUuidV4();
      await store.write(_pushDeviceIdKey, deviceId);
    }
    await adapter.registerDevicePushToken(deviceId: deviceId, token: token);
  }

  Future<void> notifyDevicesOfMessage({
    required String studentId,
    required String title,
    required String body,
  }) async {
    final adapter = ref.read(syncAdapterProvider);
    if (adapter is SupabaseSyncAdapter && await adapter.isAuthenticated()) {
      await adapter.sendPushEvent(
        action: 'message',
        studentId: studentId,
        title: title,
        body: body,
      );
    }
  }

  Future<void> notifyDevicesOfRead(String studentId) async {
    final adapter = ref.read(syncAdapterProvider);
    if (adapter is SupabaseSyncAdapter && await adapter.isAuthenticated()) {
      await adapter.sendPushEvent(action: 'read', studentId: studentId);
    }
  }

  Future<void> _showSyncedMessageNotifications(
    List<SyncedStudentAlert> alerts,
  ) async {
    final notificationsEnabled =
        ref
            .read(proactiveSettingsControllerProvider)
            .value
            ?.osNotificationsEnabled ??
        true;
    final activeStudentId = ref.read(appInForegroundProvider)
        ? ref.read(activeChatStudentIdProvider)
        : null;
    for (final alert in alerts) {
      if (!ref.mounted || alert.studentId == activeStudentId) continue;
      final student = await ref
          .read(driftRepositoryProvider)
          .watchStudent(alert.studentId)
          .first;
      if (student == null || !ref.mounted) continue;
      ref
          .read(latestProactiveBannerProvider.notifier)
          .show(
            ProactiveNotificationEvent(
              studentId: alert.studentId,
              studentName: student.name,
              preview: alert.preview,
              notificationBody: alert.notificationBody,
              kind: ProactiveTriggerKind.opener,
              createdAtUtc: DateTime.now().toUtc(),
            ),
          );
      if (notificationsEnabled) {
        await ref
            .read(localNotificationServiceProvider)
            .showProactiveNotification(
              title: student.name,
              body: alert.effectiveNotificationBody,
              studentId: alert.studentId,
            );
      }
    }
  }

  Future<void> syncInBackgroundIfAuthenticated() async {
    if (configuredSyncBackend == SyncBackend.none) return;
    if (state.isSyncing) {
      _resyncQueued = true;
      return;
    }
    try {
      final adapter = ref.read(syncAdapterProvider);
      if (!await adapter.isAuthenticated()) return;
      if (!ref.mounted) return;
      await syncNow();
    } catch (_) {
      // Background sync failures stay non-fatal so local-first chat is never interrupted.
    }
  }

  Future<void> _applyPulledPreferences() async {
    try {
      final profile = await ref
          .read(driftRepositoryProvider)
          .getTeacherProfile();
      final encoded = profile?.preferencesJson.trim();
      if (encoded == null || encoded.isEmpty) return;
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return;
      final preferences = decoded.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      final showQuickReplyChoices = preferences['showQuickReplyChoices'];
      final includeFanonMemes = preferences['includeFanonMemes'];
      if (showQuickReplyChoices is bool || includeFanonMemes is bool) {
        await ref
            .read(aiSettingsControllerProvider.notifier)
            .applySyncedPreferences(
              showQuickReplyChoices: showQuickReplyChoices is bool
                  ? showQuickReplyChoices
                  : null,
              includeFanonMemes: includeFanonMemes is bool
                  ? includeFanonMemes
                  : null,
            );
      }
      final proactive = preferences['proactive'];
      if (proactive is Map) {
        await ref
            .read(proactiveSettingsControllerProvider.notifier)
            .applySyncedSettings(
              ProactiveSettings.fromJson(
                proactive.map((key, value) => MapEntry(key.toString(), value)),
              ),
            );
      }
    } catch (_) {
      // Preference application must not make an otherwise valid sync fail.
    }
  }

  Future<void> signInSupabase(String email, String password) async {
    final adapter = ref.read(syncAdapterProvider);
    if (adapter is! SupabaseSyncAdapter) {
      state = state.copyWith(errorMessage: 'Supabase 동기화가 활성화되어 있지 않습니다.');
      return;
    }
    state = state.copyWith(isSyncing: true, clearError: true);
    var signedIn = false;
    try {
      await adapter.signInWithPassword(email: email, password: password);
      if (!ref.mounted) return;
      await _refreshStatus();
      signedIn = state.isAuthenticated;
    } catch (error) {
      if (ref.mounted) state = state.copyWith(errorMessage: _messageFor(error));
    } finally {
      if (ref.mounted) state = state.copyWith(isSyncing: false);
    }
    if (signedIn && ref.mounted) {
      await registerPushTokenIfAndroid();
      await syncNow();
    }
  }

  Future<bool> signUpSupabase(String email, String password) async {
    final adapter = ref.read(syncAdapterProvider);
    if (adapter is! SupabaseSyncAdapter) {
      state = state.copyWith(errorMessage: 'Supabase 동기화가 활성화되어 있지 않습니다.');
      return false;
    }
    state = state.copyWith(isSyncing: true, clearError: true);
    var signedInImmediately = false;
    try {
      signedInImmediately = await adapter.signUpWithPassword(
        email: email,
        password: password,
      );
      if (!ref.mounted) return false;
      await _refreshStatus();
    } catch (error) {
      if (ref.mounted) state = state.copyWith(errorMessage: _messageFor(error));
      return false;
    } finally {
      if (ref.mounted) state = state.copyWith(isSyncing: false);
    }
    if (signedInImmediately && ref.mounted) {
      await registerPushTokenIfAndroid();
      await syncNow();
    }
    return signedInImmediately;
  }

  Future<void> signOutSupabase() async {
    final adapter = ref.read(syncAdapterProvider);
    if (adapter is SupabaseSyncAdapter) await adapter.signOut();
    if (!ref.mounted) return;
    state = state.copyWith(
      isAuthenticated: false,
      clearUserEmail: true,
      clearError: true,
    );
    await refreshPendingOutboxCount();
  }

  Future<void> refreshPendingOutboxCount() async {
    final pending = await ref
        .read(driftRepositoryProvider)
        .fetchPendingOutbox(limit: 0x7fffffff);
    if (ref.mounted) {
      state = state.copyWith(pendingOutboxCount: pending.length);
    }
  }

  Future<void> _refreshStatus() async {
    final adapter = ref.read(syncAdapterProvider);
    final authenticated = await adapter.isAuthenticated();
    String? email;
    if (adapter is SupabaseSyncAdapter && authenticated) {
      email = await adapter.currentUserEmail();
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      isAuthenticated: authenticated,
      userEmail: email,
      clearUserEmail: email == null,
    );
    await refreshPendingOutboxCount();
  }

  String _messageFor(Object error) => error is SyncException
      ? error.message
      : '동기화 중 문제가 발생했습니다. 잠시 후 다시 시도해 주세요.';
}

String _newUuidV4() {
  final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
