import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/data/llm/llm_provider.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/models/local_models.dart';
import 'package:peachtalk/core/utils/utc_clock.dart';
import 'package:peachtalk/features/proactive/proactive_models.dart';
import 'package:peachtalk/features/proactive/proactive_scheduler.dart';

void main() {
  late AppDatabase database;
  late DriftRepository repository;
  late _FakeLlmProvider llm;
  late List<ProactiveNotificationEvent> notifications;
  late ProactiveScheduler scheduler;

  setUp(() {
    database = AppDatabase.inMemory();
    addTearDown(database.close);
    repository = DriftRepository(database);
    llm = _FakeLlmProvider();
    notifications = [];
    scheduler = ProactiveScheduler(
      repository: repository,
      llmProviderReader: () => llm,
      activeRoomStudentIdReader: () => null,
      isStudentTypingReader: (_) => false,
      enableJitter: false,
      onNotification: notifications.add,
    );
  });

  test('disabled master switch never triggers', () {
    final decision = scheduler.evaluateStudent(
      student: _student(),
      messages: [_message(sender: MessageSender.teacher)],
      settings: const ProactiveSettings(enabled: false),
      nowUtc: _now.add(const Duration(days: 1)),
    );
    expect(decision, isNull);
  });

  test('quiet hours block at 02:00 local and allow at 14:00 local', () {
    final student = _student(updatedAt: _now.subtract(const Duration(days: 1)));
    const settings = ProactiveSettings(
      targetScope: ProactiveTargetScope.all,
      quietStartHour: 23,
      quietEndHour: 8,
    );
    final atTwo = DateTime(2026, 1, 2, 2).toUtc();
    final atFourteen = DateTime(2026, 1, 2, 14).toUtc();

    expect(
      scheduler.evaluateStudent(
        student: student,
        messages: const [],
        settings: settings,
        nowUtc: atTwo,
      ),
      isNull,
    );
    expect(
      scheduler
          .evaluateStudent(
            student: student,
            messages: const [],
            settings: settings,
            nowUtc: atFourteen,
          )
          ?.kind,
      ProactiveTriggerKind.opener,
    );
  });

  test('parses Korean sleep windows from teacher notes', () {
    final dawn = parseSleepWindowFromNotes('수면 시간: 새벽 2시~오전 10시');
    expect(dawn?.startHour, 2);
    expect(dawn?.endHour, 10);

    final night = parseSleepWindowFromNotes('밤 11시~아침 7시 취침');
    expect(night?.startHour, 23);
    expect(night?.endHour, 7);
  });

  test('active elapsed time excludes overnight quiet hours', () {
    final from = DateTime(2026, 1, 1, 22, 30).toUtc();
    final to = DateTime(2026, 1, 2, 9, 30).toUtc();

    expect(
      activeElapsedExcludingQuietHours(
        fromUtc: from,
        toUtc: to,
        quietStartHour: 23,
        quietEndHour: 8,
        quietEnabled: true,
      ),
      const Duration(hours: 2),
    );
  });

  test(
    'teacher sleep notes prevent follow-up during or solely after sleep',
    () {
      const notes = '보통 밤 11시~아침 8시 취침';
      final lastMessageAt = DateTime(2026, 1, 1, 22, 30).toUtc();
      final message = _message(
        sender: MessageSender.student,
        at: lastMessageAt,
      );

      expect(
        scheduler.evaluateStudent(
          student: _student(),
          messages: [message],
          settings: _settingsWithQuietHours,
          teacherSharedNotes: notes,
          nowUtc: DateTime(2026, 1, 2, 2).toUtc(),
        ),
        isNull,
      );
      expect(
        scheduler.evaluateStudent(
          student: _student(),
          messages: [message],
          settings: _settingsWithQuietHours,
          teacherSharedNotes: notes,
          nowUtc: DateTime(2026, 1, 2, 8, 45).toUtc(),
        ),
        isNull,
      );
    },
  );

  test('student with off level never triggers', () {
    expect(
      scheduler.evaluateStudent(
        student: _student(name: '히나타'),
        messages: [_message(sender: MessageSender.teacher)],
        settings: _settings,
        nowUtc: _now.add(const Duration(days: 1)),
      ),
      isNull,
    );
  });

  test('detects opener after teacher message exceeds interval', () {
    final result = scheduler.evaluateStudent(
      student: _student(),
      messages: [_message(sender: MessageSender.teacher)],
      settings: _settings,
      nowUtc: _now.add(const Duration(hours: 6)),
    );
    expect(result?.kind, ProactiveTriggerKind.opener);
  });

  test('jitter multiplier is bounded, stable, and varied', () {
    final jitteredScheduler = ProactiveScheduler(
      repository: repository,
      llmProviderReader: () => llm,
      activeRoomStudentIdReader: () => null,
      isStudentTypingReader: (_) => false,
      enableJitter: true,
    );
    final anchor = DateTime.utc(2026, 1, 1);
    final stable = jitteredScheduler.jitterMultiplierFor('student-1', anchor);
    final multipliers = <double>{
      for (var index = 0; index < 20; index++)
        jitteredScheduler.jitterMultiplierFor(
          'student-$index',
          anchor.add(Duration(days: index)),
        ),
    };

    expect(stable, inInclusiveRange(0.55, 1.65));
    expect(jitteredScheduler.jitterMultiplierFor('student-1', anchor), stable);
    expect(
      multipliers.every((value) => value >= 0.55 && value <= 1.65),
      isTrue,
    );
    expect(multipliers.length, greaterThan(1));
  });

  test('detects unread follow-up after follow-up interval', () {
    final result = scheduler.evaluateStudent(
      student: _student(),
      messages: [_message(sender: MessageSender.student, isRead: false)],
      settings: _settings,
      nowUtc: _now.add(const Duration(hours: 4)),
    );
    expect(result?.kind, ProactiveTriggerKind.unreadFollowUp);
  });

  test('detects read-no-reply follow-up after follow-up interval', () {
    final result = scheduler.evaluateStudent(
      student: _student(),
      messages: [_message(sender: MessageSender.student, isRead: true)],
      settings: _settings,
      nowUtc: _now.add(const Duration(hours: 4)),
    );
    expect(result?.kind, ProactiveTriggerKind.readNoReplyFollowUp);
  });

  test('disabled unanswered reactions block follow-ups but allow opener', () {
    const settings = ProactiveSettings(
      quietHoursEnabled: false,
      unansweredReactionEnabled: false,
      targetScope: ProactiveTargetScope.all,
    );
    for (final isRead in [false, true]) {
      expect(
        scheduler.evaluateStudent(
          student: _student(),
          messages: [_message(sender: MessageSender.student, isRead: isRead)],
          settings: settings,
          nowUtc: _now.add(const Duration(hours: 2)),
        ),
        isNull,
      );
      expect(
        scheduler
            .evaluateStudent(
              student: _student(),
              messages: [
                _message(sender: MessageSender.student, isRead: isRead),
              ],
              settings: settings,
              nowUtc: _now.add(const Duration(hours: 3)),
            )
            ?.kind,
        ProactiveTriggerKind.opener,
      );
    }
  });

  test('two bursts wait on the same day and open fresh on the next day', () {
    final twoBursts = [
      _message(sender: MessageSender.student, at: _now),
      _message(
        sender: MessageSender.student,
        at: _now.add(const Duration(minutes: 3)),
      ),
    ];
    expect(
      scheduler.evaluateStudent(
        student: _student(),
        messages: twoBursts,
        settings: _settings,
        nowUtc: _now.add(const Duration(hours: 4)),
      ),
      isNull,
    );

    expect(
      scheduler
          .evaluateStudent(
            student: _student(),
            messages: twoBursts,
            settings: _settings,
            nowUtc: _now.add(const Duration(days: 1, hours: 4)),
          )
          ?.kind,
      ProactiveTriggerKind.opener,
    );

    final threeBursts = [
      ...twoBursts,
      _message(
        sender: MessageSender.student,
        at: _now.add(const Duration(days: 1, hours: 4)),
      ),
    ];
    expect(
      scheduler.evaluateStudent(
        student: _student(),
        messages: threeBursts,
        settings: _settings,
        nowUtc: _now.add(const Duration(days: 4)),
      ),
      isNull,
    );

    final afterReply = [
      ...twoBursts,
      _message(
        sender: MessageSender.teacher,
        at: _now.add(const Duration(minutes: 4)),
      ),
      _message(
        sender: MessageSender.student,
        at: _now.add(const Duration(minutes: 5)),
      ),
    ];
    expect(
      scheduler
          .evaluateStudent(
            student: _student(),
            messages: afterReply,
            settings: _settings,
            nowUtc: _now.add(const Duration(hours: 4)),
          )
          ?.kind,
      ProactiveTriggerKind.unreadFollowUp,
    );
  });

  test('manual proactive persists unread message and notifies', () async {
    await repository.upsertStudent(
      const StudentDraft(
        id: 'student-1',
        name: '테스트 학생',
        systemPrompt: '테스트 프롬프트',
      ),
    );
    await repository.upsertStudentMemory(
      studentId: 'student-1',
      memoryText: '',
    );

    final event = await scheduler.sendManualProactive(
      studentId: 'student-1',
      kind: ProactiveTriggerKind.opener,
    );
    final messages = await repository.getRecentMessages('student-1');
    final summary = (await repository.watchStudentSummaries().first).single;

    expect(messages.single.content, '먼저 연락했어요');
    expect(messages.single.isRead, isFalse);
    expect(summary.unreadCount, 1);
    expect(notifications, [event]);
    expect(llm.generateCalls, 1);
  });

  test(
    'proactive payload appends a teacher trigger without persisting it',
    () async {
      for (final historyEndsWithStudent in [false, true]) {
        await repository.upsertStudent(
          StudentDraft(
            id: historyEndsWithStudent ? 'with-history' : 'empty-history',
            name: '테스트 학생',
            systemPrompt: '테스트 프롬프트',
          ),
        );
        final studentId = historyEndsWithStudent
            ? 'with-history'
            : 'empty-history';
        if (historyEndsWithStudent) {
          await repository.appendMessage(
            MessageDraft(
              studentId: studentId,
              sender: MessageSender.student,
              content: '기존 학생 메시지',
            ),
          );
        }

        await scheduler.sendManualProactive(
          studentId: studentId,
          kind: ProactiveTriggerKind.opener,
        );

        final payload = llm.payloads.last;
        expect(payload.recentMessages.last.sender, MessageSender.teacher.name);
        expect(payload.recentMessages.last.content, startsWith('[자동 발신 지시]'));
        if (historyEndsWithStudent) {
          expect(
            payload.recentMessages.first.sender,
            MessageSender.student.name,
          );
          expect(payload.recentMessages.first.content, '기존 학생 메시지');
        } else {
          expect(payload.recentMessages, hasLength(1));
        }

        final persisted = await repository.getRecentMessages(studentId);
        expect(
          persisted.map((message) => message.content),
          historyEndsWithStudent ? ['기존 학생 메시지', '먼저 연락했어요'] : ['먼저 연락했어요'],
        );
        expect(
          persisted.any((message) => message.content.startsWith('[자동 발신 지시]')),
          isFalse,
        );
      }
    },
  );

  test('unanswered follow-up shifts a calm student mood to hurt', () async {
    await repository.upsertStudent(
      const StudentDraft(
        id: 'student-1',
        name: '테스트 학생',
        systemPrompt: '테스트 프롬프트',
        moodState: '평온',
        moodNote: '',
      ),
    );

    await scheduler.sendManualProactive(
      studentId: 'student-1',
      kind: ProactiveTriggerKind.unreadFollowUp,
    );

    final student = await repository.watchStudent('student-1').first;
    expect(student!.moodState, '서운함');
    expect(student.moodNote, isNotEmpty);
  });

  test('pinnedOnly triggers only pinned students', () {
    const settings = ProactiveSettings(
      quietHoursEnabled: false,
      targetScope: ProactiveTargetScope.pinnedOnly,
    );

    expect(
      scheduler.evaluateStudent(
        student: _student(isPinned: true),
        messages: const [],
        settings: settings,
        nowUtc: _now.add(const Duration(days: 1)),
      ),
      isNotNull,
    );
    expect(
      scheduler.evaluateStudent(
        student: _student(),
        messages: [_message(sender: MessageSender.teacher)],
        settings: settings,
        nowUtc: _now.add(const Duration(days: 1)),
      ),
      isNull,
    );
  });

  test('pinnedOrChatted triggers pinned or teacher-chatted students only', () {
    const settings = ProactiveSettings(
      quietHoursEnabled: false,
      targetScope: ProactiveTargetScope.pinnedOrChatted,
    );
    final now = _now.add(const Duration(days: 1));

    expect(
      scheduler.evaluateStudent(
        student: _student(isPinned: true),
        messages: const [],
        settings: settings,
        nowUtc: now,
      ),
      isNotNull,
    );
    expect(
      scheduler.evaluateStudent(
        student: _student(),
        messages: [_message(sender: MessageSender.teacher)],
        settings: settings,
        nowUtc: now,
      ),
      isNotNull,
    );
    expect(
      scheduler.evaluateStudent(
        student: _student(),
        messages: const [],
        settings: settings,
        nowUtc: now,
      ),
      isNull,
    );
    expect(
      scheduler.evaluateStudent(
        student: _student(),
        messages: [_message(sender: MessageSender.student)],
        settings: settings,
        nowUtc: now,
      ),
      isNull,
    );
  });

  test('runCycle immediately sends to an overdue pinned student', () async {
    final clock = _MutableUtcClock(DateTime.utc(2030));
    scheduler = ProactiveScheduler(
      repository: repository,
      llmProviderReader: () => llm,
      activeRoomStudentIdReader: () => null,
      isStudentTypingReader: (_) => false,
      utcClock: clock,
      enableJitter: false,
      onNotification: notifications.add,
    );
    await repository.upsertStudent(
      StudentDraft(
        id: 'asuna',
        name: '아스나',
        systemPrompt: '테스트 프롬프트',
        isPinned: true,
      ),
    );

    final event = await scheduler.runCycle(
      const ProactiveSettings(
        quietHoursEnabled: false,
        targetScope: ProactiveTargetScope.pinnedOrChatted,
      ),
    );

    expect(event?.studentName, '아스나');
    expect(event?.kind, ProactiveTriggerKind.opener);
    expect(llm.generateCalls, 1);
  });

  test(
    'minGlobalCooldown prevents back-to-back sends across students',
    () async {
      final clock = _MutableUtcClock(DateTime.utc(2030));
      scheduler = ProactiveScheduler(
        repository: repository,
        llmProviderReader: () => llm,
        activeRoomStudentIdReader: () => null,
        isStudentTypingReader: (_) => false,
        utcClock: clock,
        minGlobalCooldown: const Duration(hours: 1),
        enableJitter: false,
        onNotification: notifications.add,
      );
      await repository.upsertStudentsBatch([
        const StudentDraft(id: 'student-1', name: '가', systemPrompt: '프롬프트'),
        const StudentDraft(id: 'student-2', name: '나', systemPrompt: '프롬프트'),
      ]);
      const settings = ProactiveSettings(
        quietHoursEnabled: false,
        targetScope: ProactiveTargetScope.all,
      );

      final first = await scheduler.runCycle(settings);
      final second = await scheduler.runCycle(settings);

      expect(first, isNotNull);
      expect(second, isNull);
      expect(llm.generateCalls, 1);
      expect(notifications, hasLength(1));
    },
  );
}

final _now = DateTime.utc(2026, 1, 1, 0);
const _settings = ProactiveSettings(
  quietHoursEnabled: false,
  targetScope: ProactiveTargetScope.all,
);
const _settingsWithQuietHours = ProactiveSettings(
  targetScope: ProactiveTargetScope.all,
  quietStartHour: 23,
  quietEndHour: 8,
);

Student _student({
  String name = '테스트 학생',
  DateTime? updatedAt,
  bool isPinned = false,
}) => Student(
  id: 'student-1',
  name: name,
  school: '',
  club: '',
  statusMessage: '',
  avatarPath: '',
  systemPrompt: '테스트 프롬프트',
  typingStyle: '',
  fanonMemePrompt: '',
  moodState: '평온',
  moodNote: '',
  isPinned: isPinned,
  updatedAt: updatedAt ?? _now,
  isDeleted: false,
);

Message _message({
  required MessageSender sender,
  bool isRead = false,
  DateTime? at,
}) {
  final timestamp = at ?? _now;
  return Message(
    id: '${sender.name}-${timestamp.microsecondsSinceEpoch}-$isRead',
    studentId: 'student-1',
    sender: sender.name,
    content: '메시지',
    choicesJson: null,
    isRead: isRead,
    createdAt: timestamp,
    updatedAt: timestamp,
    isDeleted: false,
  );
}

final class _FakeLlmProvider implements LlmProvider {
  int generateCalls = 0;
  final List<LlmPromptPayload> payloads = [];

  @override
  String get id => 'fake';

  @override
  String get displayName => 'Fake';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    generateCalls++;
    payloads.add(payload);
    return const LlmReplyResult(messages: ['먼저 연락했어요']);
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async => '';
}

final class _MutableUtcClock implements UtcClock {
  _MutableUtcClock(this.value);

  DateTime value;

  @override
  DateTime now() => value;
}
