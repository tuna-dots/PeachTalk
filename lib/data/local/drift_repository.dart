import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/constants/memory_constants.dart';
import '../../core/utils/id_generator.dart';
import '../../core/utils/utc_clock.dart';
import 'app_database.dart';
import 'daos/peachtalk_dao.dart';
import 'models/local_models.dart';

final class DriftRepository {
  DriftRepository(this.db, {IdGenerator? idGenerator, UtcClock? utcClock})
    : _idGenerator = idGenerator ?? UuidV4Generator(),
      _clock = utcClock ?? const SystemUtcClock(),
      _dao = PeachTalkDao(db);

  final AppDatabase db;
  final IdGenerator _idGenerator;
  final UtcClock _clock;
  final PeachTalkDao _dao;
  DateTime? _lastGeneratedUtc;

  Stream<List<StudentSummary>> watchStudentSummaries() {
    const sql = '''
      SELECT
        s.id,
        s.name,
        s.school,
        s.club,
        s.status_message,
        s.avatar_path,
        s.system_prompt,
        s.typing_style,
        s.fanon_meme_prompt,
        s.mood_state,
        s.mood_note,
        s.is_pinned,
        s.updated_at,
        s.is_deleted,
        (
          SELECT m.content
          FROM messages AS m
          WHERE m.student_id = s.id AND m.is_deleted = 0
          ORDER BY m.created_at DESC, m.id DESC
          LIMIT 1
        ) AS last_message_preview,
        (
          SELECT m.created_at
          FROM messages AS m
          WHERE m.student_id = s.id AND m.is_deleted = 0
          ORDER BY m.created_at DESC, m.id DESC
          LIMIT 1
        ) AS last_message_at,
        (
          SELECT COUNT(*)
          FROM messages AS m
          WHERE m.student_id = s.id
            AND m.sender = 'student'
            AND m.is_read = 0
            AND m.is_deleted = 0
        ) AS unread_count
      FROM students AS s
      WHERE s.is_deleted = 0
      ORDER BY s.is_pinned DESC,
        CASE WHEN last_message_at IS NOT NULL THEN 0 ELSE 1 END ASC,
        last_message_at DESC,
        s.name ASC
    ''';

    return db
        .customSelect(sql, readsFrom: {db.students, db.messages})
        .watch()
        .map(
          (rows) => rows
              .map((row) {
                final student = Student(
                  id: row.read<String>('id'),
                  name: row.read<String>('name'),
                  school: row.read<String>('school'),
                  club: row.read<String>('club'),
                  statusMessage: row.read<String>('status_message'),
                  avatarPath: row.read<String>('avatar_path'),
                  systemPrompt: row.read<String>('system_prompt'),
                  typingStyle: row.read<String>('typing_style'),
                  fanonMemePrompt: row.read<String>('fanon_meme_prompt'),
                  moodState: row.read<String>('mood_state'),
                  moodNote: row.read<String>('mood_note'),
                  isPinned: row.read<bool>('is_pinned'),
                  updatedAt: row.read<DateTime>('updated_at').toUtc(),
                  isDeleted: row.read<bool>('is_deleted'),
                );
                return StudentSummary(
                  student: student,
                  lastMessagePreview: row.readNullable<String>(
                    'last_message_preview',
                  ),
                  lastMessageAt: row
                      .readNullable<DateTime>('last_message_at')
                      ?.toUtc(),
                  unreadCount: row.read<int>('unread_count'),
                );
              })
              .toList(growable: false),
        );
  }

  Stream<Student?> watchStudent(String studentId) {
    return _dao.watchActiveStudent(studentId);
  }

  Future<Set<String>> findExistingMessageIds(Iterable<String> ids) async {
    final uniqueIds = ids.toSet();
    if (uniqueIds.isEmpty) return const {};
    final rows = await (db.select(
      db.messages,
    )..where((message) => message.id.isIn(uniqueIds))).get();
    return rows.map((message) => message.id).toSet();
  }

  Stream<List<Message>> watchMessages(String studentId) {
    return _dao.watchActiveMessages(studentId);
  }

  Future<List<Message>> getRecentMessages(
    String studentId, {
    int limit = defaultRecentMessageLimit,
  }) async {
    if (limit <= 0) {
      return const [];
    }
    final latestFirst = await _dao.getRecentActiveMessages(studentId, limit);
    return latestFirst.reversed.toList(growable: false);
  }

  Stream<StudentMemory?> watchStudentMemory(String studentId) {
    return _dao.watchMemory(studentId);
  }

  Stream<TeacherProfile?> watchTeacherProfile() {
    return _dao.watchFirstTeacherProfile();
  }

  Future<bool> hasAnyStudents() => _dao.hasAnyStudents();

  Future<List<Student>> getAllActiveStudents() {
    return (db.select(
      db.students,
    )..where((student) => student.isDeleted.equals(false))).get();
  }

  Future<TeacherProfile?> getTeacherProfile() => _dao.findFirstTeacherProfile();

  Future<Student> upsertStudent(StudentDraft draft) {
    return db.transaction(() async {
      final now = _utcNow();
      final student = Student(
        id: draft.id ?? _idGenerator.generate(),
        name: draft.name,
        school: draft.school,
        club: draft.club,
        statusMessage: draft.statusMessage,
        avatarPath: draft.avatarPath,
        systemPrompt: draft.systemPrompt,
        typingStyle: draft.typingStyle,
        fanonMemePrompt: draft.fanonMemePrompt,
        moodState: draft.moodState,
        moodNote: draft.moodNote,
        isPinned: draft.isPinned,
        updatedAt: now,
        isDeleted: false,
      );
      await db.into(db.students).insertOnConflictUpdate(student);
      await _enqueue(
        entity: OutboxEntity.students,
        entityId: student.id,
        op: OutboxOp.upsert,
        payload: _studentPayload(student),
        createdAt: now,
      );
      return student;
    });
  }

  Future<List<Student>> upsertStudentsBatch(
    List<StudentDraft> drafts, {
    bool enqueueOutbox = true,
  }) {
    if (drafts.isEmpty) return Future.value(const []);

    return db.transaction(() async {
      final students = drafts
          .map((draft) {
            final now = _utcNow();
            return Student(
              id: draft.id ?? _idGenerator.generate(),
              name: draft.name,
              school: draft.school,
              club: draft.club,
              statusMessage: draft.statusMessage,
              avatarPath: draft.avatarPath,
              systemPrompt: draft.systemPrompt,
              typingStyle: draft.typingStyle,
              fanonMemePrompt: draft.fanonMemePrompt,
              moodState: draft.moodState,
              moodNote: draft.moodNote,
              isPinned: draft.isPinned,
              updatedAt: now,
              isDeleted: false,
            );
          })
          .toList(growable: false);

      await db.batch((batch) {
        batch.insertAllOnConflictUpdate(db.students, students);
        if (enqueueOutbox) {
          batch.insertAll(
            db.syncOutbox,
            students
                .map(
                  (student) => SyncOutboxCompanion.insert(
                    entity: OutboxEntity.students.wireName,
                    entityId: student.id,
                    op: OutboxOp.upsert.wireName,
                    payloadJson: jsonEncode(_studentPayload(student)),
                    createdAt: student.updatedAt,
                  ),
                )
                .toList(growable: false),
          );
        }
      });
      return students;
    });
  }

  Future<void> setStudentPinned(String studentId, bool pinned) {
    return db.transaction(() async {
      final existing = await _dao.findStudent(studentId);
      if (existing == null ||
          existing.isDeleted ||
          existing.isPinned == pinned) {
        return;
      }

      final now = _utcNow();
      final updated = existing.copyWith(isPinned: pinned, updatedAt: now);
      await db.into(db.students).insertOnConflictUpdate(updated);
      await _enqueue(
        entity: OutboxEntity.students,
        entityId: studentId,
        op: OutboxOp.upsert,
        payload: _studentPayload(updated),
        createdAt: now,
      );
    });
  }

  Future<void> updateStudentMood(
    String studentId, {
    required String moodState,
    required String moodNote,
  }) {
    return db.transaction(() async {
      final existing = await _dao.findStudent(studentId);
      if (existing == null || existing.isDeleted) {
        return;
      }

      final normalizedState = moodState.trim().isEmpty
          ? '평온'
          : moodState.trim();
      final trimmedNote = moodNote.trim();
      final normalizedNote = trimmedNote.length > 100
          ? trimmedNote.substring(0, 100)
          : trimmedNote;
      if (existing.moodState == normalizedState &&
          existing.moodNote == normalizedNote) {
        return;
      }

      final now = _utcNow();
      final updated = existing.copyWith(
        moodState: normalizedState,
        moodNote: normalizedNote,
        updatedAt: now,
      );
      await db.into(db.students).insertOnConflictUpdate(updated);
      await _enqueue(
        entity: OutboxEntity.students,
        entityId: studentId,
        op: OutboxOp.upsert,
        payload: _studentPayload(updated),
        createdAt: now,
      );
    });
  }

  Future<void> softDeleteStudent(String studentId) {
    return db.transaction(() async {
      final existing = await _dao.findStudent(studentId);
      if (existing == null) {
        return;
      }
      final now = _utcNow();
      await (db.update(
        db.students,
      )..where((student) => student.id.equals(studentId))).write(
        StudentsCompanion(updatedAt: Value(now), isDeleted: const Value(true)),
      );
      final deleted = Student(
        id: existing.id,
        name: existing.name,
        school: existing.school,
        club: existing.club,
        statusMessage: existing.statusMessage,
        avatarPath: existing.avatarPath,
        systemPrompt: existing.systemPrompt,
        typingStyle: existing.typingStyle,
        fanonMemePrompt: existing.fanonMemePrompt,
        moodState: existing.moodState,
        moodNote: existing.moodNote,
        isPinned: existing.isPinned,
        updatedAt: now,
        isDeleted: true,
      );
      await _enqueue(
        entity: OutboxEntity.students,
        entityId: studentId,
        op: OutboxOp.delete,
        payload: _studentPayload(deleted),
        createdAt: now,
      );
    });
  }

  Future<Message> appendMessage(MessageDraft draft) {
    return db.transaction(() async {
      final now = _utcNow();
      final message = Message(
        id: draft.id ?? _idGenerator.generate(),
        studentId: draft.studentId,
        sender: draft.sender.name,
        content: draft.content,
        choicesJson: draft.choicesJson,
        isRead: draft.isRead,
        createdAt: (draft.createdAt ?? now).toUtc(),
        updatedAt: now,
        isDeleted: false,
      );
      await db.into(db.messages).insert(message);
      await _enqueue(
        entity: OutboxEntity.messages,
        entityId: message.id,
        op: OutboxOp.upsert,
        payload: _messagePayload(message),
        createdAt: now,
      );
      return message;
    });
  }

  Future<int> rewindMessagesAfter({
    required String studentId,
    required String targetMessageId,
  }) {
    return db.transaction(() async {
      final activeMessages =
          await (db.select(db.messages)
                ..where(
                  (message) =>
                      message.studentId.equals(studentId) &
                      message.isDeleted.equals(false),
                )
                ..orderBy([
                  (message) => OrderingTerm.asc(message.createdAt),
                  (message) => OrderingTerm.asc(message.id),
                ]))
              .get();
      final targetIndex = activeMessages.indexWhere(
        (message) => message.id == targetMessageId,
      );
      if (targetIndex < 0) return 0;

      final messagesToDelete = activeMessages.skip(targetIndex + 1);
      final now = _utcNow();
      var deletedCount = 0;
      for (final existing in messagesToDelete) {
        await (db.update(
          db.messages,
        )..where((message) => message.id.equals(existing.id))).write(
          MessagesCompanion(
            updatedAt: Value(now),
            isDeleted: const Value(true),
          ),
        );
        final deleted = existing.copyWith(updatedAt: now, isDeleted: true);
        await _enqueue(
          entity: OutboxEntity.messages,
          entityId: deleted.id,
          op: OutboxOp.delete,
          payload: _messagePayload(deleted),
          createdAt: now,
        );
        deletedCount++;
      }
      return deletedCount;
    });
  }

  Future<Message?> updateMessageContent({
    required String messageId,
    required String content,
  }) {
    return db.transaction(() async {
      final existing = await _dao.findMessage(messageId);
      if (existing == null || existing.isDeleted) return null;

      final now = _utcNow();
      final trimmed = content.trim();
      await (db.update(
        db.messages,
      )..where((message) => message.id.equals(messageId))).write(
        MessagesCompanion(content: Value(trimmed), updatedAt: Value(now)),
      );
      final updated = existing.copyWith(content: trimmed, updatedAt: now);
      await _enqueue(
        entity: OutboxEntity.messages,
        entityId: updated.id,
        op: OutboxOp.upsert,
        payload: _messagePayload(updated),
        createdAt: now,
      );
      return updated;
    });
  }

  Future<int> markStudentMessagesRead(String studentId) {
    return db.transaction(() async {
      final unread = await _dao.getUnreadActiveStudentMessages(studentId);
      if (unread.isEmpty) {
        return 0;
      }

      final now = _utcNow();
      for (final existing in unread) {
        await (db.update(
          db.messages,
        )..where((message) => message.id.equals(existing.id))).write(
          MessagesCompanion(isRead: const Value(true), updatedAt: Value(now)),
        );
        final updated = Message(
          id: existing.id,
          studentId: existing.studentId,
          sender: existing.sender,
          content: existing.content,
          choicesJson: existing.choicesJson,
          isRead: true,
          createdAt: existing.createdAt,
          updatedAt: now,
          isDeleted: existing.isDeleted,
        );
        await _enqueue(
          entity: OutboxEntity.messages,
          entityId: updated.id,
          op: OutboxOp.upsert,
          payload: _messagePayload(updated),
          createdAt: now,
        );
      }
      return unread.length;
    });
  }

  Future<int> unreadStudentMessageCount(String studentId) async {
    return (await _dao.getUnreadActiveStudentMessages(studentId)).length;
  }

  Future<void> softDeleteMessage(String messageId) {
    return db.transaction(() async {
      final existing = await _dao.findMessage(messageId);
      if (existing == null) {
        return;
      }
      final now = _utcNow();
      await (db.update(
        db.messages,
      )..where((message) => message.id.equals(messageId))).write(
        MessagesCompanion(updatedAt: Value(now), isDeleted: const Value(true)),
      );
      final deleted = Message(
        id: existing.id,
        studentId: existing.studentId,
        sender: existing.sender,
        content: existing.content,
        choicesJson: existing.choicesJson,
        isRead: existing.isRead,
        createdAt: existing.createdAt,
        updatedAt: now,
        isDeleted: true,
      );
      await _enqueue(
        entity: OutboxEntity.messages,
        entityId: messageId,
        op: OutboxOp.delete,
        payload: _messagePayload(deleted),
        createdAt: now,
      );
    });
  }

  Future<void> clearStudentMessages(
    String studentId, {
    bool resetMemory = false,
  }) {
    return db.transaction(() async {
      final activeMessages =
          await (db.select(db.messages)..where(
                (message) =>
                    message.studentId.equals(studentId) &
                    message.isDeleted.equals(false),
              ))
              .get();
      final now = _utcNow();

      for (final existing in activeMessages) {
        await (db.update(
          db.messages,
        )..where((message) => message.id.equals(existing.id))).write(
          MessagesCompanion(
            updatedAt: Value(now),
            isDeleted: const Value(true),
          ),
        );
        final deleted = Message(
          id: existing.id,
          studentId: existing.studentId,
          sender: existing.sender,
          content: existing.content,
          choicesJson: existing.choicesJson,
          isRead: existing.isRead,
          createdAt: existing.createdAt,
          updatedAt: now,
          isDeleted: true,
        );
        await _enqueue(
          entity: OutboxEntity.messages,
          entityId: existing.id,
          op: OutboxOp.delete,
          payload: _messagePayload(deleted),
          createdAt: now,
        );
      }

      if (resetMemory) {
        final memory = StudentMemory(
          studentId: studentId,
          memoryText: '',
          lastSummarizedMessageId: null,
          updatedAt: now,
        );
        await db
            .into(db.studentMemories)
            .insertOnConflictUpdate(
              StudentMemoriesCompanion(
                studentId: Value(studentId),
                memoryText: const Value(''),
                lastSummarizedMessageId: const Value(null),
                updatedAt: Value(now),
              ),
            );
        await _enqueue(
          entity: OutboxEntity.studentMemories,
          entityId: studentId,
          op: OutboxOp.upsert,
          payload: _memoryPayload(memory),
          createdAt: now,
        );

        final student = await _dao.findStudent(studentId);
        if (student != null &&
            !student.isDeleted &&
            (student.moodState != '평온' || student.moodNote.isNotEmpty)) {
          final resetStudent = student.copyWith(
            moodState: '평온',
            moodNote: '',
            updatedAt: now,
          );
          await db.into(db.students).insertOnConflictUpdate(resetStudent);
          await _enqueue(
            entity: OutboxEntity.students,
            entityId: studentId,
            op: OutboxOp.upsert,
            payload: _studentPayload(resetStudent),
            createdAt: now,
          );
        }
      }
    });
  }

  Future<StudentMemory> upsertStudentMemory({
    required String studentId,
    required String memoryText,
    String? lastSummarizedMessageId,
  }) {
    return db.transaction(() async {
      final now = _utcNow();
      final memory = StudentMemory(
        studentId: studentId,
        memoryText: normalizeMemoryText(memoryText),
        lastSummarizedMessageId: lastSummarizedMessageId,
        updatedAt: now,
      );
      await db.into(db.studentMemories).insertOnConflictUpdate(memory);
      await _enqueue(
        entity: OutboxEntity.studentMemories,
        entityId: studentId,
        op: OutboxOp.upsert,
        payload: _memoryPayload(memory),
        createdAt: now,
      );
      return memory;
    });
  }

  Future<StudentMemory> updateStudentMemory({
    required String studentId,
    required String memoryText,
  }) async {
    final existing = await watchStudentMemory(studentId).first;
    return upsertStudentMemory(
      studentId: studentId,
      memoryText: memoryText,
      lastSummarizedMessageId: existing?.lastSummarizedMessageId,
    );
  }

  Future<void> clearAllChats({bool resetMemories = false}) {
    return db.transaction(() async {
      final activeMessages = await (db.select(
        db.messages,
      )..where((message) => message.isDeleted.equals(false))).get();
      final now = _utcNow();

      for (final existing in activeMessages) {
        final deleted = existing.copyWith(updatedAt: now, isDeleted: true);
        await db.into(db.messages).insertOnConflictUpdate(deleted);
        await _enqueue(
          entity: OutboxEntity.messages,
          entityId: deleted.id,
          op: OutboxOp.delete,
          payload: _messagePayload(deleted),
          createdAt: now,
        );
      }

      if (resetMemories) {
        final memories = await db.select(db.studentMemories).get();
        for (final existing in memories) {
          final reset = StudentMemory(
            studentId: existing.studentId,
            memoryText: '',
            lastSummarizedMessageId: null,
            updatedAt: now,
          );
          await (db.update(
                db.studentMemories,
              )..where((memory) => memory.studentId.equals(existing.studentId)))
              .write(
                StudentMemoriesCompanion(
                  memoryText: const Value(''),
                  lastSummarizedMessageId: const Value(null),
                  updatedAt: Value(now),
                ),
              );
          await _enqueue(
            entity: OutboxEntity.studentMemories,
            entityId: reset.studentId,
            op: OutboxOp.upsert,
            payload: _memoryPayload(reset),
            createdAt: now,
          );
        }

        final students =
            await (db.select(db.students)..where(
                  (student) =>
                      student.isDeleted.equals(false) &
                      (student.moodState.equals('평온').not() |
                          student.moodNote.equals('').not()),
                ))
                .get();
        for (final student in students) {
          final resetStudent = student.copyWith(
            moodState: '평온',
            moodNote: '',
            updatedAt: now,
          );
          await db.into(db.students).insertOnConflictUpdate(resetStudent);
          await _enqueue(
            entity: OutboxEntity.students,
            entityId: resetStudent.id,
            op: OutboxOp.upsert,
            payload: _studentPayload(resetStudent),
            createdAt: now,
          );
        }
      }
    });
  }

  Future<TeacherProfile> upsertTeacherProfile(TeacherProfileDraft draft) {
    return db.transaction(() async {
      final now = _utcNow();
      final existing = draft.id == null
          ? await _dao.findFirstTeacherProfile()
          : await _dao.findTeacherProfile(draft.id!);
      final profile = TeacherProfile(
        id: draft.id ?? _idGenerator.generate(),
        displayName: draft.displayName,
        sharedNotes: draft.sharedNotes,
        preferencesJson:
            draft.preferencesJson ?? existing?.preferencesJson ?? '{}',
        updatedAt: now,
      );
      await db.into(db.teacherProfiles).insertOnConflictUpdate(profile);
      await _enqueue(
        entity: OutboxEntity.teacherProfile,
        entityId: profile.id,
        op: OutboxOp.upsert,
        payload: _teacherProfilePayload(profile),
        createdAt: now,
      );
      return profile;
    });
  }

  Future<TeacherProfile> updateSyncedPreferencesJson(String preferencesJson) {
    return db.transaction(() async {
      final now = _utcNow();
      final existing = await _dao.findFirstTeacherProfile();
      final profile = TeacherProfile(
        id: existing?.id ?? _idGenerator.generate(),
        displayName: existing?.displayName ?? '선생님',
        sharedNotes: existing?.sharedNotes ?? '',
        preferencesJson: preferencesJson,
        updatedAt: now,
      );
      await db.into(db.teacherProfiles).insertOnConflictUpdate(profile);
      await _enqueue(
        entity: OutboxEntity.teacherProfile,
        entityId: profile.id,
        op: OutboxOp.upsert,
        payload: _teacherProfilePayload(profile),
        createdAt: now,
      );
      return profile;
    });
  }

  Future<List<SyncOutboxEntry>> fetchPendingOutbox({int limit = 100}) async {
    if (limit <= 0) {
      return const [];
    }
    final rows = await _dao.getPendingOutbox(limit);
    return rows
        .map(
          (row) => SyncOutboxEntry(
            seq: row.seq,
            entity: OutboxEntity.fromWireName(row.entity),
            entityId: row.entityId,
            op: OutboxOp.fromWireName(row.op),
            payloadJson: row.payloadJson,
            createdAt: row.createdAt.toUtc(),
          ),
        )
        .toList(growable: false);
  }

  Future<void> deleteOutboxEntriesThrough(int maxSeq) async {
    if (maxSeq < 1) {
      return;
    }
    await _dao.deleteOutboxEntriesThrough(maxSeq);
  }

  Future<void> applyRemoteChanges(SyncDeltaBatch batch) {
    return db.transaction(() async {
      for (final payload in batch.students) {
        final remote = _studentFromRemote(payload);
        final local = await _dao.findStudent(remote.id);
        if (local == null) {
          if (!remote.isDeleted) {
            final duplicates =
                await (db.select(db.students)..where(
                      (student) =>
                          student.name.equals(remote.name) &
                          student.isDeleted.equals(false) &
                          student.id.equals(remote.id).not(),
                    ))
                    .get();
            await db.into(db.students).insertOnConflictUpdate(remote);
            for (final duplicate in duplicates) {
              await _mergeDuplicateLocalStudentIntoRemote(
                duplicateId: duplicate.id,
                remoteId: remote.id,
              );
            }
          } else {
            await db.into(db.students).insertOnConflictUpdate(remote);
          }
        } else if (remote.updatedAt.isAfter(local.updatedAt)) {
          await db.into(db.students).insertOnConflictUpdate(remote);
        }
      }

      for (final payload in batch.messages) {
        final remote = _messageFromRemote(payload);
        final local = await _dao.findMessage(remote.id);
        if (local == null || remote.updatedAt.isAfter(local.updatedAt)) {
          await db.into(db.messages).insertOnConflictUpdate(remote);
        }
      }

      for (final payload in batch.studentMemories) {
        final remote = _memoryFromRemote(payload);
        final local = await _dao.findMemory(remote.studentId);
        if (local == null || remote.updatedAt.isAfter(local.updatedAt)) {
          await db.into(db.studentMemories).insertOnConflictUpdate(remote);
        }
      }

      for (final payload in batch.teacherProfiles) {
        final remote = _teacherProfileFromRemote(payload);
        final local = await _dao.findTeacherProfile(remote.id);
        if (local == null) {
          final existingFirst = await _dao.findFirstTeacherProfile();
          if (existingFirst != null && existingFirst.id != remote.id) {
            if (existingFirst.sharedNotes.trim().isEmpty ||
                remote.updatedAt.isAfter(existingFirst.updatedAt)) {
              await (db.delete(
                db.teacherProfiles,
              )..where((row) => row.id.equals(existingFirst.id))).go();
              await (db.delete(db.syncOutbox)..where(
                    (row) =>
                        row.entity.equals(
                          OutboxEntity.teacherProfile.wireName,
                        ) &
                        row.entityId.equals(existingFirst.id),
                  ))
                  .go();
              await db.into(db.teacherProfiles).insertOnConflictUpdate(remote);
            }
          } else {
            await db.into(db.teacherProfiles).insertOnConflictUpdate(remote);
          }
        } else if (remote.updatedAt.isAfter(local.updatedAt)) {
          await db.into(db.teacherProfiles).insertOnConflictUpdate(remote);
        }
      }
    });
  }

  Future<void> _mergeDuplicateLocalStudentIntoRemote({
    required String duplicateId,
    required String remoteId,
  }) async {
    final localMessages = await (db.select(
      db.messages,
    )..where((row) => row.studentId.equals(duplicateId))).get();
    final hasTeacherMessages = localMessages.any(
      (row) => !row.isDeleted && row.sender == MessageSender.teacher.name,
    );

    if (hasTeacherMessages) {
      await (db.update(db.messages)
            ..where((row) => row.studentId.equals(duplicateId)))
          .write(MessagesCompanion(studentId: Value(remoteId)));
      for (final message in localMessages) {
        final updatedPayload = _messagePayload(
          message.copyWith(studentId: remoteId),
        );
        await (db.update(db.syncOutbox)..where(
              (row) =>
                  row.entity.equals(OutboxEntity.messages.wireName) &
                  row.entityId.equals(message.id),
            ))
            .write(
              SyncOutboxCompanion(
                payloadJson: Value(jsonEncode(updatedPayload)),
              ),
            );
      }
    } else if (localMessages.isNotEmpty) {
      final deletedIds = localMessages.map((row) => row.id).toList();
      await (db.delete(
        db.messages,
      )..where((row) => row.studentId.equals(duplicateId))).go();
      await (db.delete(db.syncOutbox)..where(
            (row) =>
                row.entity.equals(OutboxEntity.messages.wireName) &
                row.entityId.isIn(deletedIds),
          ))
          .go();
    }

    await (db.delete(
      db.studentMemories,
    )..where((row) => row.studentId.equals(duplicateId))).go();
    await (db.delete(
      db.students,
    )..where((row) => row.id.equals(duplicateId))).go();
    await (db.delete(db.syncOutbox)..where(
          (row) =>
              (row.entity.equals(OutboxEntity.students.wireName) |
                  row.entity.equals(OutboxEntity.studentMemories.wireName)) &
              row.entityId.equals(duplicateId),
        ))
        .go();
  }

  DateTime _utcNow() {
    final now = _clock.now().toUtc();
    final lastGeneratedUtc = _lastGeneratedUtc;
    final generated = lastGeneratedUtc != null && !now.isAfter(lastGeneratedUtc)
        ? lastGeneratedUtc.add(const Duration(milliseconds: 1))
        : now;
    _lastGeneratedUtc = generated;
    return generated;
  }

  Future<void> _enqueue({
    required OutboxEntity entity,
    required String entityId,
    required OutboxOp op,
    required Map<String, Object?> payload,
    required DateTime createdAt,
  }) async {
    await db
        .into(db.syncOutbox)
        .insert(
          SyncOutboxCompanion.insert(
            entity: entity.wireName,
            entityId: entityId,
            op: op.wireName,
            payloadJson: jsonEncode(payload),
            createdAt: createdAt.toUtc(),
          ),
        );
  }

  Map<String, Object?> _studentPayload(Student student) => {
    'id': student.id,
    'name': student.name,
    'school': student.school,
    'club': student.club,
    'status_message': student.statusMessage,
    'avatar_path': student.avatarPath,
    'system_prompt': student.systemPrompt,
    'typing_style': student.typingStyle,
    'fanon_meme_prompt': student.fanonMemePrompt,
    'mood_state': student.moodState,
    'mood_note': student.moodNote,
    'is_pinned': student.isPinned,
    'updated_at': _isoUtc(student.updatedAt),
    'is_deleted': student.isDeleted,
  };

  Map<String, Object?> _messagePayload(Message message) => {
    'id': message.id,
    'student_id': message.studentId,
    'sender': message.sender,
    'content': message.content,
    'choices_json': message.choicesJson,
    'is_read': message.isRead,
    'created_at': _isoUtc(message.createdAt),
    'updated_at': _isoUtc(message.updatedAt),
    'is_deleted': message.isDeleted,
  };

  Map<String, Object?> _memoryPayload(StudentMemory memory) => {
    'student_id': memory.studentId,
    'memory_text': memory.memoryText,
    'last_summarized_message_id': memory.lastSummarizedMessageId,
    'updated_at': _isoUtc(memory.updatedAt),
  };

  Map<String, Object?> _teacherProfilePayload(TeacherProfile profile) => {
    'id': profile.id,
    'display_name': profile.displayName,
    'shared_notes': profile.sharedNotes,
    'preferences_json': profile.preferencesJson,
    'updated_at': _isoUtc(profile.updatedAt),
  };

  Student _studentFromRemote(Map<String, Object?> payload) => Student(
    id: _requiredString(payload, 'id'),
    name: _requiredString(payload, 'name'),
    school: _optionalString(payload, 'school') ?? '',
    club: _optionalString(payload, 'club') ?? '',
    statusMessage: _optionalString(payload, 'status_message') ?? '',
    avatarPath: _optionalString(payload, 'avatar_path') ?? '',
    systemPrompt: _requiredString(payload, 'system_prompt'),
    typingStyle: _optionalString(payload, 'typing_style') ?? '',
    fanonMemePrompt: _optionalString(payload, 'fanon_meme_prompt') ?? '',
    moodState: _optionalString(payload, 'mood_state') ?? '평온',
    moodNote: _optionalString(payload, 'mood_note') ?? '',
    isPinned: _optionalBool(payload, 'is_pinned') ?? false,
    updatedAt: _requiredUtcDateTime(payload, 'updated_at'),
    isDeleted: _optionalBool(payload, 'is_deleted') ?? false,
  );

  Message _messageFromRemote(Map<String, Object?> payload) => Message(
    id: _requiredString(payload, 'id'),
    studentId: _requiredString(payload, 'student_id'),
    sender: _requiredString(payload, 'sender'),
    content: _requiredString(payload, 'content'),
    choicesJson: _optionalString(payload, 'choices_json'),
    isRead: _optionalBool(payload, 'is_read') ?? false,
    createdAt: _requiredUtcDateTime(payload, 'created_at'),
    updatedAt: _requiredUtcDateTime(payload, 'updated_at'),
    isDeleted: _optionalBool(payload, 'is_deleted') ?? false,
  );

  StudentMemory _memoryFromRemote(Map<String, Object?> payload) =>
      StudentMemory(
        studentId: _requiredString(payload, 'student_id'),
        memoryText: normalizeMemoryText(
          _optionalString(payload, 'memory_text') ?? '',
        ),
        lastSummarizedMessageId: _optionalString(
          payload,
          'last_summarized_message_id',
        ),
        updatedAt: _requiredUtcDateTime(payload, 'updated_at'),
      );

  TeacherProfile _teacherProfileFromRemote(Map<String, Object?> payload) =>
      TeacherProfile(
        id: _requiredString(payload, 'id'),
        displayName: _requiredString(payload, 'display_name'),
        sharedNotes: _optionalString(payload, 'shared_notes') ?? '',
        preferencesJson: _optionalString(payload, 'preferences_json') ?? '{}',
        updatedAt: _requiredUtcDateTime(payload, 'updated_at'),
      );
}

String _isoUtc(DateTime value) => value.toUtc().toIso8601String();

String _requiredString(Map<String, Object?> payload, String key) {
  final value = payload[key];
  if (value is String) {
    return value;
  }
  throw FormatException('Expected a string for $key.');
}

String? _optionalString(Map<String, Object?> payload, String key) {
  final value = payload[key];
  if (value == null) {
    return null;
  }
  if (value is String) {
    return value;
  }
  throw FormatException('Expected a nullable string for $key.');
}

bool? _optionalBool(Map<String, Object?> payload, String key) {
  final value = payload[key];
  if (value == null) {
    return null;
  }
  if (value is bool) {
    return value;
  }
  if (value is int && (value == 0 || value == 1)) {
    return value == 1;
  }
  throw FormatException('Expected a boolean for $key.');
}

DateTime _requiredUtcDateTime(Map<String, Object?> payload, String key) {
  final value = payload[key];
  if (value is DateTime) {
    return value.toUtc();
  }
  if (value is String) {
    return DateTime.parse(value).toUtc();
  }
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }
  throw FormatException('Expected an ISO-8601 UTC timestamp for $key.');
}
