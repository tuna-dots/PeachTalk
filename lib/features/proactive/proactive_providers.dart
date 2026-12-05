import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/local_notification_service.dart';
import '../../core/platform/windows_autostart_service.dart';
import '../../data/llm/secure_credential_store.dart';
import '../../data/local/local_providers.dart';
import '../../data/sync/sync_providers.dart';
import '../chat/chat_providers.dart';
import '../settings/settings_providers.dart';
import 'proactive_models.dart';
import 'proactive_scheduler.dart';

const _proactiveSettingsKey = 'peachtalk_proactive_settings_v1';
const proactiveLastSentUtcKey = 'peachtalk_last_proactive_sent_utc_v1';

final localNotificationServiceProvider = Provider<LocalNotificationService>(
  (ref) => LocalNotificationService(),
);

final windowsAutostartServiceProvider = Provider<WindowsAutostartService>(
  (ref) => WindowsAutostartService(),
);

class ProactiveSettingsController extends AsyncNotifier<ProactiveSettings> {
  SecureKeyValueStore get _store => ref.read(secureKeyValueStoreProvider);

  @override
  Future<ProactiveSettings> build() async {
    final encoded = await ref
        .watch(secureKeyValueStoreProvider)
        .read(_proactiveSettingsKey);
    if (encoded == null || encoded.isEmpty) return const ProactiveSettings();
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is Map<String, dynamic>) {
        return ProactiveSettings.fromJson(decoded);
      }
    } on FormatException {
      // Fall back to safe defaults when persisted settings are malformed.
    }
    return const ProactiveSettings();
  }

  Future<void> setEnabled(bool enabled) async {
    await _update((current) => _copy(current, enabled: enabled));
    unawaited(
      ref
          .read(localNotificationServiceProvider)
          .syncBackgroundSchedule(enabled: enabled),
    );
  }

  Future<void> setUnansweredReactionEnabled(bool enabled) =>
      _update((current) => _copy(current, unansweredReactionEnabled: enabled));

  Future<void> setOsNotificationsEnabled(bool enabled) async {
    await _update((current) => _copy(current, osNotificationsEnabled: enabled));
    if (enabled) {
      unawaited(ref.read(localNotificationServiceProvider).requestPermission());
    }
  }

  Future<void> setFrequency(ProactiveFrequency frequency) =>
      _update((current) => _copy(current, frequency: frequency));

  Future<void> setTargetScope(ProactiveTargetScope scope) =>
      _update((current) => _copy(current, targetScope: scope));

  Future<void> setQuietHours({
    bool? enabled,
    int? startHour,
    int? endHour,
  }) async {
    if (startHour != null && (startHour < 0 || startHour > 23)) {
      throw RangeError.range(startHour, 0, 23, 'startHour');
    }
    if (endHour != null && (endHour < 0 || endHour > 23)) {
      throw RangeError.range(endHour, 0, 23, 'endHour');
    }
    await _update(
      (current) => _copy(
        current,
        quietHoursEnabled: enabled,
        quietStartHour: startHour,
        quietEndHour: endHour,
      ),
    );
  }

  Future<void> setStudentLevel(String studentId, StudentProactiveLevel level) =>
      _update((current) {
        final levels = Map<String, StudentProactiveLevel>.of(
          current.studentLevels,
        )..[studentId] = level;
        return _copy(current, studentLevels: Map.unmodifiable(levels));
      });

  Future<void> _update(
    ProactiveSettings Function(ProactiveSettings current) transform,
  ) async {
    final updated = transform(await future);
    await _save(updated);
  }

  Future<void> _save(ProactiveSettings updated) async {
    await _store.write(_proactiveSettingsKey, jsonEncode(updated.toJson()));
    state = AsyncData(updated);
    unawaited(persistSyncedPreferences(ref, proactiveJson: updated.toJson()));
  }

  Future<void> applySyncedSettings(ProactiveSettings synced) async {
    await _store.write(_proactiveSettingsKey, jsonEncode(synced.toJson()));
    state = AsyncData(synced);
    unawaited(
      ref
          .read(localNotificationServiceProvider)
          .syncBackgroundSchedule(enabled: synced.enabled),
    );
  }

  ProactiveSettings _copy(
    ProactiveSettings current, {
    bool? enabled,
    bool? unansweredReactionEnabled,
    bool? osNotificationsEnabled,
    ProactiveFrequency? frequency,
    ProactiveTargetScope? targetScope,
    bool? quietHoursEnabled,
    int? quietStartHour,
    int? quietEndHour,
    Map<String, StudentProactiveLevel>? studentLevels,
  }) {
    return ProactiveSettings(
      enabled: enabled ?? current.enabled,
      unansweredReactionEnabled:
          unansweredReactionEnabled ?? current.unansweredReactionEnabled,
      osNotificationsEnabled:
          osNotificationsEnabled ?? current.osNotificationsEnabled,
      frequency: frequency ?? current.frequency,
      targetScope: targetScope ?? current.targetScope,
      quietHoursEnabled: quietHoursEnabled ?? current.quietHoursEnabled,
      quietStartHour: quietStartHour ?? current.quietStartHour,
      quietEndHour: quietEndHour ?? current.quietEndHour,
      studentLevels: studentLevels ?? current.studentLevels,
    );
  }
}

final proactiveSettingsControllerProvider =
    AsyncNotifierProvider<ProactiveSettingsController, ProactiveSettings>(
      ProactiveSettingsController.new,
    );

class LatestProactiveBannerNotifier
    extends Notifier<ProactiveNotificationEvent?> {
  @override
  ProactiveNotificationEvent? build() => null;

  void show(ProactiveNotificationEvent event) => state = event;

  void clear() => state = null;
}

final latestProactiveBannerProvider =
    NotifierProvider<
      LatestProactiveBannerNotifier,
      ProactiveNotificationEvent?
    >(LatestProactiveBannerNotifier.new);

class AppInForegroundNotifier extends Notifier<bool> {
  @override
  bool build() => true;

  void setForeground(bool isForeground) => state = isForeground;
}

final appInForegroundProvider = NotifierProvider<AppInForegroundNotifier, bool>(
  AppInForegroundNotifier.new,
);

final proactiveSchedulerProvider = Provider<ProactiveScheduler>((ref) {
  return ProactiveScheduler(
    repository: ref.watch(driftRepositoryProvider),
    llmProviderReader: () => ref.read(llmProviderProvider),
    activeRoomStudentIdReader: () => ref.read(appInForegroundProvider)
        ? ref.read(activeChatStudentIdProvider)
        : null,
    isStudentTypingReader: (studentId) =>
        ref.read(chatControllerProvider).isTyping(studentId),
    includeFanonMemesReader: () =>
        ref.read(aiSettingsControllerProvider).value?.includeFanonMemes ??
        false,
    onNotification: (event) {
      unawaited(
        ref
            .read(secureKeyValueStoreProvider)
            .write(
              proactiveLastSentUtcKey,
              event.createdAtUtc.toUtc().toIso8601String(),
            ),
      );
      ref.read(latestProactiveBannerProvider.notifier).show(event);
      unawaited(
        ref
            .read(syncControllerProvider.notifier)
            .syncInBackgroundIfAuthenticated(),
      );
      unawaited(
        ref
            .read(syncControllerProvider.notifier)
            .notifyDevicesOfMessage(
              studentId: event.studentId,
              title: event.studentName,
              body: event.effectiveNotificationBody,
            ),
      );
      final notificationsEnabled =
          ref
              .read(proactiveSettingsControllerProvider)
              .value
              ?.osNotificationsEnabled ??
          true;
      if (notificationsEnabled) {
        unawaited(
          ref
              .read(localNotificationServiceProvider)
              .showProactiveNotification(
                title: event.studentName,
                body: event.effectiveNotificationBody,
                studentId: event.studentId,
              ),
        );
      }
    },
  );
});

final proactiveTickerProvider = Provider<Timer?>((ref) {
  final enabled = ref.watch(
    proactiveSettingsControllerProvider.select(
      (async) => async.value?.enabled ?? false,
    ),
  );
  if (!enabled || Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }

  final settings = ref.read(proactiveSettingsControllerProvider).value;
  if (settings == null) return null;
  if (settings.osNotificationsEnabled) {
    unawaited(ref.read(localNotificationServiceProvider).requestPermission());
  }

  var cycleRunning = false;
  Future<void> triggerCycle() async {
    if (cycleRunning) return;
    final latest = ref.read(proactiveSettingsControllerProvider).value;
    if (latest == null || !latest.enabled) return;
    cycleRunning = true;
    try {
      await ref.read(proactiveSchedulerProvider).runCycle(latest);
    } catch (error) {
      debugPrint('PeachTalk proactive error: $error');
    } finally {
      cycleRunning = false;
    }
  }

  final startupTimer = Timer(const Duration(seconds: 6), triggerCycle);
  final periodicTimer = Timer.periodic(
    const Duration(minutes: 1),
    (_) => triggerCycle(),
  );
  ref.onDispose(() {
    startupTimer.cancel();
    periodicTimer.cancel();
  });
  return periodicTimer;
});

Future<void> triggerProactiveCheckNow(WidgetRef ref) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  try {
    final enabled =
        ref.read(proactiveSettingsControllerProvider).value?.enabled ?? false;
    if (!enabled) return;
    await ref
        .read(syncControllerProvider.notifier)
        .syncInBackgroundIfAuthenticated();
    await Future<void>.delayed(const Duration(seconds: 3));
    final latest = ref.read(proactiveSettingsControllerProvider).value;
    if (latest == null || !latest.enabled) return;
    await ref.read(proactiveSchedulerProvider).runCycle(latest);
  } catch (error) {
    debugPrint('PeachTalk proactive error: $error');
  }
}
