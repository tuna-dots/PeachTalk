import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/core/utils/id_generator.dart';
import 'package:peachtalk/core/utils/utc_clock.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/models/local_models.dart';
import 'package:peachtalk/data/local/seed/initial_seed.dart';

void main() {
  late AppDatabase database;
  late DriftRepository repository;

  setUp(() {
    database = AppDatabase.inMemory();
    repository = DriftRepository(
      database,
      idGenerator: _SequentialIdGenerator(),
      utcClock: _SteppingUtcClock(DateTime.utc(2026, 12, 4, 8)),
    );
  });

  tearDown(() async {
    await database.close();
  });

  test(
    'student writes are atomic, timestamped, and hidden after deletion',
    () async {
      final created = await repository.upsertStudent(_studentDraft(name: '학생'));
      final updated = await repository.upsertStudent(
        _studentDraft(id: created.id, name: '수정된 학생'),
      );
      await repository.softDeleteStudent(created.id);

      expect(updated.name, '수정된 학생');
      expect(await repository.watchStudent(created.id).first, isNull);
      expect(await repository.watchStudentSummaries().first, isEmpty);

      final outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(3));
      expect(outbox.map((entry) => entry.op), [
        OutboxOp.upsert,
        OutboxOp.upsert,
        OutboxOp.delete,
      ]);
      for (final entry in outbox) {
        final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
        final updatedAt = payload['updated_at'] as String;
        expect(updatedAt, endsWith('Z'));
        expect(DateTime.parse(updatedAt).isUtc, isTrue);
      }
      expect(
        (jsonDecode(outbox.last.payloadJson)
            as Map<String, dynamic>)['is_deleted'],
        isTrue,
      );
    },
  );

  test(
    'message ordering, recent limit, unread count, read, and delete work',
    () async {
      final student = await repository.upsertStudent(_studentDraft(name: '학생'));
      await repository.deleteOutboxEntriesThrough(1000);

      final second = await repository.appendMessage(
        MessageDraft(
          id: 'message-2',
          studentId: student.id,
          sender: MessageSender.student,
          content: '두 번째',
          createdAt: DateTime.utc(2026, 12, 4, 9, 2),
        ),
      );
      final first = await repository.appendMessage(
        MessageDraft(
          id: 'message-1',
          studentId: student.id,
          sender: MessageSender.teacher,
          content: '첫 번째',
          isRead: true,
          createdAt: DateTime.utc(2026, 12, 4, 9, 1),
        ),
      );
      final third = await repository.appendMessage(
        MessageDraft(
          id: 'message-3',
          studentId: student.id,
          sender: MessageSender.student,
          content: '세 번째',
          createdAt: DateTime.utc(2026, 12, 4, 9, 3),
        ),
      );

      expect(
        (await repository.watchMessages(student.id).first).map((row) => row.id),
        [first.id, second.id, third.id],
      );
      expect(
        (await repository.getRecentMessages(
          student.id,
          limit: 2,
        )).map((row) => row.id),
        [second.id, third.id],
      );
      final unreadSummary =
          (await repository.watchStudentSummaries().first).single;
      expect(unreadSummary.unreadCount, 2);
      expect(unreadSummary.lastMessagePreview, '세 번째');

      await repository.deleteOutboxEntriesThrough(1000);
      await repository.markStudentMessagesRead(student.id);
      expect(
        (await repository.watchStudentSummaries().first).single.unreadCount,
        0,
      );
      final readOutbox = await repository.fetchPendingOutbox();
      expect(readOutbox, hasLength(2));
      expect(readOutbox.every((entry) => entry.op == OutboxOp.upsert), isTrue);
      expect(
        readOutbox.every(
          (entry) =>
              (jsonDecode(entry.payloadJson)
                  as Map<String, dynamic>)['is_read'] ==
              true,
        ),
        isTrue,
      );

      await repository.softDeleteMessage(second.id);
      expect(
        (await repository.watchMessages(student.id).first).map((row) => row.id),
        [first.id, third.id],
      );
      expect((await repository.fetchPendingOutbox()).last.op, OutboxOp.delete);
    },
  );

  test(
    'setStudentPinned sorts pinned students first and enqueues outbox',
    () async {
      final first = await repository.upsertStudent(
        _studentDraft(id: 'student-first', name: '첫 학생'),
      );
      final second = await repository.upsertStudent(
        _studentDraft(id: 'student-second', name: '둘 학생'),
      );
      await repository.appendMessage(
        MessageDraft(
          studentId: second.id,
          sender: MessageSender.teacher,
          content: '최근 메시지',
        ),
      );
      await repository.deleteOutboxEntriesThrough(1000);

      await repository.setStudentPinned(first.id, true);

      final summaries = await repository.watchStudentSummaries().first;
      expect(summaries.first.student.id, first.id);
      final outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(1));
      expect(outbox.single.entity, OutboxEntity.students);
      expect(outbox.single.op, OutboxOp.upsert);
      expect(
        (jsonDecode(outbox.single.payloadJson)
            as Map<String, dynamic>)['is_pinned'],
        isTrue,
      );
    },
  );

  test(
    'message edit and rewind update rows and enqueue matching operations',
    () async {
      final student = await repository.upsertStudent(_studentDraft(name: '학생'));
      final first = await repository.appendMessage(
        MessageDraft(
          id: 'message-1',
          studentId: student.id,
          sender: MessageSender.teacher,
          content: '첫 번째',
          createdAt: DateTime.utc(2026, 12, 4, 9, 1),
        ),
      );
      final target = await repository.appendMessage(
        MessageDraft(
          id: 'message-2',
          studentId: student.id,
          sender: MessageSender.teacher,
          content: '수정 전',
          createdAt: DateTime.utc(2026, 12, 4, 9, 2),
        ),
      );
      await repository.appendMessage(
        MessageDraft(
          id: 'message-3',
          studentId: student.id,
          sender: MessageSender.student,
          content: '세 번째',
          createdAt: DateTime.utc(2026, 12, 4, 9, 3),
        ),
      );
      await repository.appendMessage(
        MessageDraft(
          id: 'message-4',
          studentId: student.id,
          sender: MessageSender.student,
          content: '네 번째',
          createdAt: DateTime.utc(2026, 12, 4, 9, 4),
        ),
      );
      await repository.deleteOutboxEntriesThrough(1000);

      final updated = await repository.updateMessageContent(
        messageId: target.id,
        content: '  수정 후  ',
      );

      expect(updated?.content, '수정 후');
      expect(updated?.updatedAt.isAfter(target.updatedAt), isTrue);
      var outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(1));
      expect(outbox.single.entity, OutboxEntity.messages);
      expect(outbox.single.op, OutboxOp.upsert);

      await repository.deleteOutboxEntriesThrough(1000);
      expect(
        await repository.rewindMessagesAfter(
          studentId: student.id,
          targetMessageId: target.id,
        ),
        2,
      );

      final rows = await database.select(database.messages).get();
      final rowsById = {for (final row in rows) row.id: row};
      expect(rowsById[first.id]?.isDeleted, isFalse);
      expect(rowsById[target.id]?.isDeleted, isFalse);
      expect(rowsById['message-3']?.isDeleted, isTrue);
      expect(rowsById['message-4']?.isDeleted, isTrue);
      outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(2));
      expect(
        outbox.every((entry) => entry.entity == OutboxEntity.messages),
        isTrue,
      );
      expect(outbox.every((entry) => entry.op == OutboxOp.delete), isTrue);
    },
  );

  test(
    'student memory normalization caps non-empty lines and enqueues',
    () async {
      final student = await repository.upsertStudent(_studentDraft(name: '학생'));
      await repository.deleteOutboxEntriesThrough(1000);
      final raw = List.generate(20, (index) => '  - 기억 $index  ').join('\n\n');

      final memory = await repository.upsertStudentMemory(
        studentId: student.id,
        memoryText: raw,
      );

      expect(memory.memoryText.split('\n'), hasLength(15));
      expect(memory.memoryText.contains('\n\n'), isFalse);
      final outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(1));
      expect(outbox.single.entity, OutboxEntity.studentMemories);
      expect(outbox.single.op, OutboxOp.upsert);
    },
  );

  test(
    'clearing messages optionally resets memory and enqueues changes',
    () async {
      final student = await repository.upsertStudent(_studentDraft(name: '학생'));
      await repository.appendMessage(
        MessageDraft(
          id: 'message-1',
          studentId: student.id,
          sender: MessageSender.student,
          content: '첫 번째',
        ),
      );
      await repository.appendMessage(
        MessageDraft(
          id: 'message-2',
          studentId: student.id,
          sender: MessageSender.teacher,
          content: '둘 번째',
        ),
      );
      await repository.upsertStudentMemory(
        studentId: student.id,
        memoryText: '유지할 기억',
        lastSummarizedMessageId: 'message-1',
      );
      await repository.deleteOutboxEntriesThrough(1000);

      await repository.clearStudentMessages(student.id, resetMemory: false);

      expect(await repository.watchMessages(student.id).first, isEmpty);
      final deletedMessages = await database.select(database.messages).get();
      expect(deletedMessages, hasLength(2));
      expect(deletedMessages.every((message) => message.isDeleted), isTrue);
      var memory = await repository.watchStudentMemory(student.id).first;
      expect(memory?.memoryText, '유지할 기억');
      expect(memory?.lastSummarizedMessageId, 'message-1');
      var outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(2));
      expect(
        outbox.every((entry) => entry.entity == OutboxEntity.messages),
        isTrue,
      );
      expect(outbox.every((entry) => entry.op == OutboxOp.delete), isTrue);

      await repository.appendMessage(
        MessageDraft(
          id: 'message-3',
          studentId: student.id,
          sender: MessageSender.student,
          content: '세 번째',
        ),
      );
      await repository.deleteOutboxEntriesThrough(1000);
      await repository.clearStudentMessages(student.id, resetMemory: true);

      memory = await repository.watchStudentMemory(student.id).first;
      expect(memory?.memoryText, '');
      expect(memory?.lastSummarizedMessageId, isNull);
      outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(2));
      expect(
        outbox.any(
          (entry) =>
              entry.entity == OutboxEntity.messages &&
              entry.op == OutboxOp.delete,
        ),
        isTrue,
      );
      expect(
        outbox.any(
          (entry) =>
              entry.entity == OutboxEntity.studentMemories &&
              entry.op == OutboxOp.upsert,
        ),
        isTrue,
      );
    },
  );

  test(
    'clearAllChats deletes all active messages and optionally resets memories',
    () async {
      final first = await repository.upsertStudent(
        _studentDraft(id: 'student-1', name: '첫 학생'),
      );
      final second = await repository.upsertStudent(
        _studentDraft(id: 'student-2', name: '둘 학생'),
      );
      for (final student in [first, second]) {
        await repository.appendMessage(
          MessageDraft(
            id: 'message-${student.id}',
            studentId: student.id,
            sender: MessageSender.teacher,
            content: '대화',
          ),
        );
        await repository.upsertStudentMemory(
          studentId: student.id,
          memoryText: '${student.name}의 기억',
          lastSummarizedMessageId: 'message-${student.id}',
        );
      }

      await repository.clearAllChats(resetMemories: false);

      expect(await repository.watchMessages(first.id).first, isEmpty);
      expect(await repository.watchMessages(second.id).first, isEmpty);
      final deleted = await database.select(database.messages).get();
      expect(deleted, hasLength(2));
      expect(deleted.every((message) => message.isDeleted), isTrue);
      expect(
        (await repository.watchStudentMemory(first.id).first)?.memoryText,
        isNotEmpty,
      );
      expect(
        (await repository.watchStudentMemory(second.id).first)?.memoryText,
        isNotEmpty,
      );

      await repository.appendMessage(
        MessageDraft(
          id: 'new-message-1',
          studentId: first.id,
          sender: MessageSender.teacher,
          content: '새 대화 1',
        ),
      );
      await repository.clearAllChats(resetMemories: true);

      for (final student in [first, second]) {
        expect(await repository.watchMessages(student.id).first, isEmpty);
        final memory = await repository.watchStudentMemory(student.id).first;
        expect(memory?.memoryText, '');
        expect(memory?.lastSummarizedMessageId, isNull);
      }
    },
  );

  test('teacher profile upsert writes its row and outbox entry', () async {
    final profile = await repository.upsertTeacherProfile(
      const TeacherProfileDraft(
        id: 'teacher-1',
        displayName: '선생님',
        sharedNotes: '공유 메모',
      ),
    );

    expect((await repository.watchTeacherProfile().first)?.id, profile.id);
    final outbox = await repository.fetchPendingOutbox();
    expect(outbox, hasLength(1));
    expect(outbox.single.entity, OutboxEntity.teacherProfile);
    expect(outbox.single.op, OutboxOp.upsert);
  });

  test(
    'synced preferences persist, enqueue, and survive profile upserts',
    () async {
      const preferences =
          '{"showQuickReplyChoices":false,"includeFanonMemes":true}';

      final profile = await repository.updateSyncedPreferencesJson(preferences);

      expect(
        (await repository.getTeacherProfile())?.preferencesJson,
        preferences,
      );
      var outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(1));
      expect(outbox.single.entity, OutboxEntity.teacherProfile);
      expect(
        (jsonDecode(outbox.single.payloadJson)
            as Map<String, dynamic>)['preferences_json'],
        preferences,
      );

      await repository.deleteOutboxEntriesThrough(outbox.single.seq);
      await repository.upsertTeacherProfile(
        TeacherProfileDraft(id: profile.id, displayName: '수정된 선생님'),
      );

      expect(
        (await repository.getTeacherProfile())?.preferencesJson,
        preferences,
      );
      outbox = await repository.fetchPendingOutbox();
      expect(outbox, hasLength(1));
      expect(
        (jsonDecode(outbox.single.payloadJson)
            as Map<String, dynamic>)['preferences_json'],
        preferences,
      );
    },
  );

  test('initial seed creates the exact workspace and is idempotent', () async {
    await seedInitialDataIfEmpty(repository);
    final firstOutboxCount = (await repository.fetchPendingOutbox()).length;

    final students = await database.select(database.students).get();
    final memories = await database.select(database.studentMemories).get();
    final messages = await database.select(database.messages).get();
    final profiles = await database.select(database.teacherProfiles).get();

    expect(students, hasLength(152));
    expect(
      students.map((student) => student.name).toSet(),
      containsAll({'아스나', '네루', '카즈사', '나기사', '미모리', '히나타', '히마리'}),
    );
    expect(
      students.every(
        (student) =>
            student.school.trim().isNotEmpty &&
            student.avatarPath.trim().isNotEmpty &&
            student.systemPrompt.trim().isNotEmpty &&
            student.fanonMemePrompt.trim().isNotEmpty,
      ),
      isTrue,
    );
    expect(memories, hasLength(7));
    expect(messages, hasLength(11));
    expect(
      messages.every(
        (message) => message.sender == 'student' && !message.isRead,
      ),
      isTrue,
    );
    expect(profiles, hasLength(1));
    expect(profiles.single.displayName, '선생님');

    await seedInitialDataIfEmpty(repository);
    expect(await database.select(database.students).get(), hasLength(152));
    expect(await database.select(database.studentMemories).get(), hasLength(7));
    expect(await database.select(database.messages).get(), hasLength(11));
    expect(await database.select(database.teacherProfiles).get(), hasLength(1));
    expect((await repository.fetchPendingOutbox()).length, firstOutboxCount);
  });

  test('Mutsuki catalog anchors playful banmal and forbids rough endings', () async {
    final mutsuki = (await loadStudentCatalog()).singleWhere(
      (entry) => entry.name == '무츠키',
    );

    expect(mutsuki.systemPrompt, contains('가볍고 밝고 장난스러우면서 귀여운 반말'));
    expect(mutsuki.systemPrompt, contains("'~할까?'"));
    expect(mutsuki.systemPrompt, contains("'쿠후후~'"));
    expect(mutsuki.systemPrompt, contains("'~냐?'"));
    expect(mutsuki.systemPrompt, contains('절대 사용하지 않는다'));
    expect(mutsuki.typingStyle, contains('소악마 반말'));
    expect(mutsuki.typingStyle, contains("'~냐고'"));
  });

  test('initial seed refreshes untouched legacy Mutsuki fields only', () async {
    await seedInitialDataIfEmpty(repository);
    final seeded = (await repository.getAllActiveStudents()).singleWhere(
      (student) => student.name == '무츠키',
    );
    final legacyPrompt = seeded.systemPrompt.replaceFirst(
      "선생님을 주로 '선생님'(으)로 부르며, 가볍고 밝고 장난스러우면서 귀여운 반말을 일관되게 사용한다. '~야~', '~지~', '~할까?', '~어~', '~네~', '~잖아~', '쿠후후~', '어라라~?'처럼 부드럽게 놀리고 떠보는 소악마 말투를 쓴다. 거칠거나 공격적이거나 보이시한 불량배 말투와 '~냐?', '~냐고', '~하냐', '~다', '야!' 같은 어미는 절대 사용하지 않는다. 존댓말로 어색하게 바뀌지 않는다.",
      "선생님을 주로 '선생님'(으)로 부르며, 공식 설정대로 자연스러운 반말을 일관되게 사용한다. 존댓말로 어색하게 바뀌지 않는다.",
    );
    const legacyStyle =
        "반말 전용(호칭: '선생님'). 장난기 넘치고 능글맞은 소악마 반말! '쿠후후~', '어라라~?'처럼 선생님을 살살 놀리고 떠보며 신나게 티키타카한다.";
    await repository.upsertStudent(
      _draftFromStudent(
        seeded,
        systemPrompt: legacyPrompt,
        typingStyle: legacyStyle,
      ),
    );

    await seedInitialDataIfEmpty(repository);
    final refreshed = await repository.watchStudent(seeded.id).first;
    expect(refreshed?.systemPrompt, contains('가볍고 밝고 장난스러우면서 귀여운 반말'));
    expect(refreshed?.typingStyle, contains('소악마 반말'));

    await repository.upsertStudent(
      _draftFromStudent(
        refreshed!,
        systemPrompt: '사용자가 직접 수정한 무츠키 프롬프트',
        typingStyle: legacyStyle,
      ),
    );
    await seedInitialDataIfEmpty(repository);
    final preserved = await repository.watchStudent(seeded.id).first;
    expect(preserved?.systemPrompt, '사용자가 직접 수정한 무츠키 프롬프트');
    expect(preserved?.typingStyle, contains('소악마 반말'));
  });

  test('initial seed refreshes only untouched grade and age prompt headers', () async {
    await seedInitialDataIfEmpty(repository);
    final catalogEntry = (await loadStudentCatalog()).singleWhere(
      (entry) => entry.name == '마코토',
    );
    final seeded = (await repository.getAllActiveStudents()).singleWhere(
      (student) => student.name == '마코토',
    );
    final oldPrompt = catalogEntry.systemPrompt.replaceFirst(
      '(3학년 · 18세, 유급한 3학년)다.',
      '(3학년)다.',
    );
    await repository.upsertStudent(
      _draftFromStudent(
        seeded,
        systemPrompt: oldPrompt,
        typingStyle: seeded.typingStyle,
      ),
    );

    await seedInitialDataIfEmpty(repository);
    final refreshed = await repository.watchStudent(seeded.id).first;
    expect(
      refreshed?.systemPrompt,
      startsWith(
        "너는 게헨나 판데모니움 소사이어티 소속 학생 '하누마 마코토'(마코토) (3학년 · 18세, 유급한 3학년)다.",
      ),
    );

    await repository.upsertStudent(
      _draftFromStudent(
        refreshed!,
        systemPrompt: oldPrompt.replaceFirst('판데모니움 소사이어티의 의장.', '사용자가 수정한 설명.'),
        typingStyle: refreshed.typingStyle,
      ),
    );
    await seedInitialDataIfEmpty(repository);
    final preserved = await repository.watchStudent(seeded.id).first;
    expect(preserved?.systemPrompt, contains('사용자가 수정한 설명.'));
    expect(preserved?.systemPrompt, startsWith("너는 게헨나 판데모니움 소사이어티 소속 학생 '하누마 마코토'(마코토) (3학년)다."));
  });

  test(
    'failed foreign-key write leaves no domain row or outbox entry',
    () async {
      await expectLater(
        repository.appendMessage(
          const MessageDraft(
            id: 'orphan-message',
            studentId: 'missing-student',
            sender: MessageSender.student,
            content: '저장되면 안 됨',
          ),
        ),
        throwsA(anything),
      );

      expect(await database.select(database.messages).get(), isEmpty);
      expect(await repository.fetchPendingOutbox(), isEmpty);
    },
  );

  test(
    'remote LWW merge accepts newer, ignores older, and never echoes',
    () async {
      final local = await repository.upsertStudent(
        _studentDraft(id: 'student-1', name: '로컬 이름'),
      );
      expect(local.school, '로컬 학원');
      expect(local.club, '로컬 동아리');
      expect(local.fanonMemePrompt, '로컬 팬덤 밈');
      await repository.upsertTeacherProfile(
        const TeacherProfileDraft(id: 'teacher-1', displayName: '로컬 선생님'),
      );
      await repository.deleteOutboxEntriesThrough(1000);

      final newer = DateTime.utc(2030, 1, 1);
      await repository.applyRemoteChanges(
        SyncDeltaBatch(
          students: [
            _remoteStudent(local.id, name: '원격 새 이름', updatedAt: newer),
          ],
          messages: [
            {
              'id': 'remote-message',
              'student_id': local.id,
              'sender': 'student',
              'content': '원격 메시지',
              'choices_json': null,
              'is_read': false,
              'created_at': newer.toIso8601String(),
              'updated_at': newer.toIso8601String(),
              'is_deleted': false,
            },
          ],
          studentMemories: [
            {
              'student_id': local.id,
              'memory_text': '- 원격 기억',
              'last_summarized_message_id': 'remote-message',
              'updated_at': newer.toIso8601String(),
            },
          ],
          teacherProfiles: [
            {
              'id': 'teacher-1',
              'display_name': '원격 선생님',
              'shared_notes': '원격 공유 메모',
              'updated_at': newer.toIso8601String(),
            },
          ],
        ),
      );

      final remotelyUpdated = await repository.watchStudent(local.id).first;
      expect(remotelyUpdated?.name, '원격 새 이름');
      expect(remotelyUpdated?.school, '원격 학원');
      expect(remotelyUpdated?.club, '원격 동아리');
      expect(remotelyUpdated?.fanonMemePrompt, '원격 팬덤 밈');
      expect(
        (await repository.watchMessages(local.id).first).single.content,
        '원격 메시지',
      );
      expect(
        (await repository.watchStudentMemory(local.id).first)?.memoryText,
        '- 원격 기억',
      );
      expect(
        (await repository.watchTeacherProfile().first)?.displayName,
        '원격 선생님',
      );

      await repository.applyRemoteChanges(
        SyncDeltaBatch(
          students: [
            _remoteStudent(
              local.id,
              name: '무시할 오래된 이름',
              updatedAt: DateTime.utc(2029, 1, 1),
            ),
          ],
        ),
      );
      expect((await repository.watchStudent(local.id).first)?.name, '원격 새 이름');
      expect(await repository.fetchPendingOutbox(), isEmpty);
    },
  );
}

StudentDraft _studentDraft({String? id, required String name}) {
  return StudentDraft(
    id: id,
    name: name,
    school: '로컬 학원',
    club: '로컬 동아리',
    statusMessage: '상태',
    avatarPath: 'assets/avatars/placeholder.png',
    systemPrompt: '간결한 페르소나',
    typingStyle: '간결한 말투',
    fanonMemePrompt: '로컬 팬덤 밈',
  );
}

StudentDraft _draftFromStudent(
  Student student, {
  required String systemPrompt,
  required String typingStyle,
}) => StudentDraft(
  id: student.id,
  name: student.name,
  school: student.school,
  club: student.club,
  statusMessage: student.statusMessage,
  avatarPath: student.avatarPath,
  systemPrompt: systemPrompt,
  typingStyle: typingStyle,
  fanonMemePrompt: student.fanonMemePrompt,
  moodState: student.moodState,
  moodNote: student.moodNote,
  isPinned: student.isPinned,
);

Map<String, Object?> _remoteStudent(
  String id, {
  required String name,
  required DateTime updatedAt,
}) {
  return {
    'id': id,
    'name': name,
    'school': '원격 학원',
    'club': '원격 동아리',
    'status_message': '원격 상태',
    'avatar_path': 'assets/avatars/remote.png',
    'system_prompt': '원격 페르소나',
    'typing_style': '원격 말투',
    'fanon_meme_prompt': '원격 팬덤 밈',
    'updated_at': updatedAt.toIso8601String(),
    'is_deleted': false,
  };
}

final class _SequentialIdGenerator implements IdGenerator {
  int _next = 0;

  @override
  String generate() => 'generated-${_next++}';
}

final class _SteppingUtcClock implements UtcClock {
  _SteppingUtcClock(this._next);

  DateTime _next;

  @override
  DateTime now() {
    final current = _next;
    _next = _next.add(const Duration(seconds: 1));
    return current;
  }
}
