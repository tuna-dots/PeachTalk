import '../../../core/constants/memory_constants.dart';
import '../app_database.dart';

enum MessageSender { student, teacher }

enum OutboxEntity {
  students('students'),
  messages('messages'),
  studentMemories('student_memories'),
  teacherProfile('teacher_profile');

  const OutboxEntity(this.wireName);

  final String wireName;

  static OutboxEntity fromWireName(String value) => values.firstWhere(
    (entity) => entity.wireName == value,
    orElse: () => throw FormatException('Unknown outbox entity: $value'),
  );
}

enum OutboxOp {
  upsert('upsert'),
  delete('delete');

  const OutboxOp(this.wireName);

  final String wireName;

  static OutboxOp fromWireName(String value) => values.firstWhere(
    (operation) => operation.wireName == value,
    orElse: () => throw FormatException('Unknown outbox operation: $value'),
  );
}

final class StudentSummary {
  const StudentSummary({
    required this.student,
    required this.unreadCount,
    this.lastMessagePreview,
    this.lastMessageAt,
  });

  final Student student;
  final String? lastMessagePreview;
  final DateTime? lastMessageAt;
  final int unreadCount;
}

final class StudentDraft {
  const StudentDraft({
    this.id,
    required this.name,
    this.school = '',
    this.club = '',
    this.statusMessage = '',
    this.avatarPath = '',
    required this.systemPrompt,
    this.typingStyle = '',
    this.fanonMemePrompt = '',
    this.moodState = '평온',
    this.moodNote = '',
    this.isPinned = false,
  });

  final String? id;
  final String name;
  final String school;
  final String club;
  final String statusMessage;
  final String avatarPath;
  final String systemPrompt;
  final String typingStyle;
  final String fanonMemePrompt;
  final String moodState;
  final String moodNote;
  final bool isPinned;
}

final class MessageDraft {
  const MessageDraft({
    this.id,
    required this.studentId,
    required this.sender,
    required this.content,
    this.choicesJson,
    this.isRead = false,
    this.createdAt,
  });

  final String? id;
  final String studentId;
  final MessageSender sender;
  final String content;
  final String? choicesJson;
  final bool isRead;
  final DateTime? createdAt;
}

final class TeacherProfileDraft {
  const TeacherProfileDraft({
    this.id,
    required this.displayName,
    this.sharedNotes = '',
    this.preferencesJson,
  });

  final String? id;
  final String displayName;
  final String sharedNotes;
  final String? preferencesJson;
}

final class SyncOutboxEntry {
  const SyncOutboxEntry({
    required this.seq,
    required this.entity,
    required this.entityId,
    required this.op,
    required this.payloadJson,
    required this.createdAt,
  });

  final int seq;
  final OutboxEntity entity;
  final String entityId;
  final OutboxOp op;
  final String payloadJson;
  final DateTime createdAt;
}

final class SyncDeltaBatch {
  const SyncDeltaBatch({
    this.students = const [],
    this.messages = const [],
    this.studentMemories = const [],
    this.teacherProfiles = const [],
    this.cursor,
  });

  final List<Map<String, Object?>> students;
  final List<Map<String, Object?>> messages;
  final List<Map<String, Object?>> studentMemories;
  final List<Map<String, Object?>> teacherProfiles;
  final String? cursor;
}

String normalizeMemoryText(String raw) {
  return raw
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .take(maxMemoryLines)
      .join('\n');
}
