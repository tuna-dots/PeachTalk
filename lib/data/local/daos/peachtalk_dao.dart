import 'package:drift/drift.dart';

import '../app_database.dart';
import '../tables/messages_table.dart';
import '../tables/student_memories_table.dart';
import '../tables/students_table.dart';
import '../tables/sync_outbox_table.dart';
import '../tables/teacher_profile_table.dart';

part 'peachtalk_dao.g.dart';

@DriftAccessor(
  tables: [
    Students,
    Messages,
    StudentMemories,
    TeacherProfiles,
    SyncOutbox,
  ],
)
class PeachTalkDao extends DatabaseAccessor<AppDatabase>
    with _$PeachTalkDaoMixin {
  PeachTalkDao(super.attachedDatabase);

  Stream<List<Student>> watchActiveStudents() {
    final query = select(students)
      ..where((student) => student.isDeleted.equals(false))
      ..orderBy([(student) => OrderingTerm.asc(student.name)]);
    return query.watch();
  }

  Stream<Student?> watchActiveStudent(String studentId) {
    final query = select(students)
      ..where((student) =>
          student.id.equals(studentId) & student.isDeleted.equals(false));
    return query.watchSingleOrNull();
  }

  Future<Student?> findStudent(String studentId) {
    return (select(students)..where((student) => student.id.equals(studentId)))
        .getSingleOrNull();
  }

  Future<bool> hasAnyStudents() async {
    final count = students.id.count();
    final query = selectOnly(students)
      ..addColumns([count])
      ..limit(1);
    return (await query.map((row) => row.read(count) ?? 0).getSingle()) > 0;
  }

  Stream<List<Message>> watchActiveMessages(String studentId) {
    final query = select(messages)
      ..where((message) =>
          message.studentId.equals(studentId) &
          message.isDeleted.equals(false))
      ..orderBy([
        (message) => OrderingTerm.asc(message.createdAt),
        (message) => OrderingTerm.asc(message.id),
      ]);
    return query.watch();
  }

  Future<Message?> findMessage(String messageId) {
    return (select(messages)..where((message) => message.id.equals(messageId)))
        .getSingleOrNull();
  }

  Future<List<Message>> getRecentActiveMessages(String studentId, int limit) {
    final query = select(messages)
      ..where((message) =>
          message.studentId.equals(studentId) &
          message.isDeleted.equals(false))
      ..orderBy([
        (message) => OrderingTerm.desc(message.createdAt),
        (message) => OrderingTerm.desc(message.id),
      ])
      ..limit(limit);
    return query.get();
  }

  Future<List<Message>> getUnreadActiveStudentMessages(String studentId) {
    final query = select(messages)
      ..where((message) =>
          message.studentId.equals(studentId) &
          message.sender.equals('student') &
          message.isRead.equals(false) &
          message.isDeleted.equals(false));
    return query.get();
  }

  Stream<int> watchUnreadStudentMessageCount(String studentId) {
    final count = messages.id.count();
    final query = selectOnly(messages)
      ..addColumns([count])
      ..where(
        messages.studentId.equals(studentId) &
            messages.sender.equals('student') &
            messages.isRead.equals(false) &
            messages.isDeleted.equals(false),
      );
    return query.map((row) => row.read(count) ?? 0).watchSingle();
  }

  Stream<StudentMemory?> watchMemory(String studentId) {
    return (select(studentMemories)
          ..where((memory) => memory.studentId.equals(studentId)))
        .watchSingleOrNull();
  }

  Future<StudentMemory?> findMemory(String studentId) {
    return (select(studentMemories)
          ..where((memory) => memory.studentId.equals(studentId)))
        .getSingleOrNull();
  }

  Stream<TeacherProfile?> watchFirstTeacherProfile() {
    final query = select(teacherProfiles)
      ..orderBy([(profile) => OrderingTerm.asc(profile.id)])
      ..limit(1);
    return query.watchSingleOrNull();
  }

  Future<TeacherProfile?> findFirstTeacherProfile() {
    final query = select(teacherProfiles)
      ..orderBy([(profile) => OrderingTerm.asc(profile.id)])
      ..limit(1);
    return query.getSingleOrNull();
  }

  Future<TeacherProfile?> findTeacherProfile(String profileId) {
    return (select(teacherProfiles)
          ..where((profile) => profile.id.equals(profileId)))
        .getSingleOrNull();
  }

  Future<List<SyncOutboxData>> getPendingOutbox(int limit) {
    final query = select(syncOutbox)
      ..orderBy([(entry) => OrderingTerm.asc(entry.seq)])
      ..limit(limit);
    return query.get();
  }

  Future<int> deleteOutboxEntriesThrough(int maxSeq) {
    return (delete(syncOutbox)
          ..where((entry) => entry.seq.isSmallerOrEqualValue(maxSeq)))
        .go();
  }
}
