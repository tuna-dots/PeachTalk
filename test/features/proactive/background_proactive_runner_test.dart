import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';
import 'package:peachtalk/data/sync/sync_engine.dart';
import 'package:peachtalk/features/proactive/background_proactive_runner.dart';
import 'package:peachtalk/features/proactive/proactive_models.dart';
import 'package:peachtalk/features/proactive/proactive_providers.dart';

void main() {
  final now = DateTime.utc(2026, 12, 5, 12);

  test('skips runProactive when last send was within 25 minutes', () async {
    final store = InMemorySecureKeyValueStore({
      proactiveLastSentUtcKey: now
          .subtract(const Duration(minutes: 24))
          .toIso8601String(),
    });
    var proactiveCalls = 0;

    await runBackgroundProactiveTask(
      secretStore: store,
      initialSettings: const ProactiveSettings(),
      syncFirst: () async => const BackgroundSyncOutcome(authenticated: false),
      studentNameFor: (_) async => null,
      notify: ({required title, required body, required studentId}) async {},
      runProactive: (_) async {
        proactiveCalls++;
        return null;
      },
      resync: () async {},
      nowUtc: () => now,
    );

    expect(proactiveCalls, 0);
  });

  test(
    'notifies a newly synced unread alert and skips proactive run',
    () async {
      final store = InMemorySecureKeyValueStore();
      var proactiveCalls = 0;
      ({String title, String body, String studentId})? notification;

      await runBackgroundProactiveTask(
        secretStore: store,
        initialSettings: const ProactiveSettings(),
        syncFirst: () async => const BackgroundSyncOutcome(
          authenticated: true,
          result: SyncRunResult(
            ran: true,
            pushedCount: 0,
            pulledCount: 1,
            newUnreadStudentMessages: [
              SyncedStudentAlert(studentId: 'student-1', preview: '새 메시지'),
            ],
          ),
        ),
        studentNameFor: (id) async => id == 'student-1' ? '치히로' : null,
        notify: ({required title, required body, required studentId}) async {
          notification = (title: title, body: body, studentId: studentId);
        },
        runProactive: (_) async {
          proactiveCalls++;
          return null;
        },
        resync: () async {},
        nowUtc: () => now,
      );

      expect(notification, (
        title: '치히로',
        body: '새 메시지',
        studentId: 'student-1',
      ));
      expect(proactiveCalls, 0);
      expect(await store.read(proactiveLastSentUtcKey), now.toIso8601String());
    },
  );

  test(
    'awaits proactive notification, persists send time, and resyncs',
    () async {
      final store = InMemorySecureKeyValueStore();
      final notificationReleased = Completer<void>();
      var resyncCalls = 0;
      String? notificationTitle;
      final task = runBackgroundProactiveTask(
        secretStore: store,
        initialSettings: const ProactiveSettings(),
        syncFirst: () async => const BackgroundSyncOutcome(authenticated: true),
        studentNameFor: (_) async => null,
        notify: ({required title, required body, required studentId}) async {
          notificationTitle = title;
          await notificationReleased.future;
        },
        runProactive: (_) async => ProactiveNotificationEvent(
          studentId: 'student-2',
          studentName: '아스나',
          preview: '선생님!',
          kind: ProactiveTriggerKind.opener,
          createdAtUtc: now,
        ),
        resync: () async {
          resyncCalls++;
        },
        nowUtc: () => now,
      );

      await Future<void>.delayed(Duration.zero);
      expect(notificationTitle, '아스나');
      expect(await store.read(proactiveLastSentUtcKey), isNull);
      expect(resyncCalls, 0);

      notificationReleased.complete();
      await task;

      expect(await store.read(proactiveLastSentUtcKey), now.toIso8601String());
      expect(resyncCalls, 1);
    },
  );
}
