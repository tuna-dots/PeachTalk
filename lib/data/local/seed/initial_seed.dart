import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../features/proactive/proactive_models.dart';
import '../app_database.dart';
import '../drift_repository.dart';
import '../models/local_models.dart';

const _catalogAssetPath = 'assets/data/students_catalog.json';
List<StudentCatalogEntry>? _studentCatalogCache;

final class StudentCatalogEntry {
  const StudentCatalogEntry({
    required this.path,
    required this.name,
    required this.school,
    required this.club,
    required this.statusMessage,
    required this.avatarPath,
    required this.systemPrompt,
    required this.typingStyle,
    required this.fanonMemePrompt,
    required this.defaultProactiveLevel,
    required this.memoryText,
    required this.welcomeMessages,
    required this.isStarter,
  });

  factory StudentCatalogEntry.fromJson(Map<String, Object?> json) {
    return StudentCatalogEntry(
      path: json['path']! as String,
      name: json['name']! as String,
      school: json['school']! as String,
      club: json['club']! as String,
      statusMessage: json['statusMessage']! as String,
      avatarPath: json['avatarPath']! as String,
      systemPrompt: json['systemPrompt']! as String,
      typingStyle: json['typingStyle']! as String,
      fanonMemePrompt: json['fanonMemePrompt']! as String,
      defaultProactiveLevel: json['defaultProactiveLevel']! as String,
      memoryText: json['memoryText']! as String,
      welcomeMessages: (json['welcomeMessages']! as List<Object?>)
          .cast<String>()
          .toList(growable: false),
      isStarter: json['isStarter']! as bool,
    );
  }

  final String path;
  final String name;
  final String school;
  final String club;
  final String statusMessage;
  final String avatarPath;
  final String systemPrompt;
  final String typingStyle;
  final String fanonMemePrompt;
  final String defaultProactiveLevel;
  final String memoryText;
  final List<String> welcomeMessages;
  final bool isStarter;

  StudentDraft toDraft({String? id}) => StudentDraft(
    id: id,
    name: name,
    school: school,
    club: club,
    statusMessage: statusMessage,
    avatarPath: avatarPath,
    systemPrompt: systemPrompt,
    typingStyle: typingStyle,
    fanonMemePrompt: fanonMemePrompt,
  );
}

Future<List<StudentCatalogEntry>> loadStudentCatalog() async {
  final cached = _studentCatalogCache;
  if (cached != null) return cached;

  late final String source;
  try {
    source = await rootBundle.loadString(_catalogAssetPath);
  } on Object {
    source = await File(_catalogAssetPath).readAsString();
  }

  final decoded = jsonDecode(source) as List<Object?>;
  final entries = List<StudentCatalogEntry>.unmodifiable(
    decoded.map(
      (item) => StudentCatalogEntry.fromJson(
        (item! as Map<Object?, Object?>).cast<String, Object?>(),
      ),
    ),
  );
  registerCatalogProactiveDefaults({
    for (final entry in entries)
      entry.name.trim(): ?parseStudentProactiveLevel(
        entry.defaultProactiveLevel,
      ),
  });
  _studentCatalogCache = entries;
  return entries;
}

Future<void> seedInitialDataIfEmpty(DriftRepository repository) async {
  if (await repository.getTeacherProfile() == null) {
    await repository.upsertTeacherProfile(
      const TeacherProfileDraft(displayName: '선생님'),
    );
  }

  final catalog = await loadStudentCatalog();
  final existingStudents = await repository.getAllActiveStudents();
  if (existingStudents.isEmpty) {
    final inserted = await repository.upsertStudentsBatch(
      catalog.map((entry) => entry.toDraft()).toList(growable: false),
    );
    await _seedStarterData(repository, catalog, {
      for (final student in inserted) student.name: student,
    });
    return;
  }

  final existingByName = {
    for (final student in existingStudents) student.name: student,
  };
  final missingEntries = catalog
      .where((entry) => !existingByName.containsKey(entry.name))
      .toList(growable: false);
  if (missingEntries.isNotEmpty) {
    final inserted = await repository.upsertStudentsBatch(
      missingEntries.map((entry) => entry.toDraft()).toList(growable: false),
    );
    await _seedStarterData(repository, missingEntries, {
      for (final student in inserted) student.name: student,
    });
  }

  final catalogByName = {for (final entry in catalog) entry.name: entry};
  for (final student in existingStudents) {
    final entry = catalogByName[student.name];
    if (entry == null) continue;

    final isLegacyStatus =
        student.statusMessage == _legacyPlaceholderStatusByName[student.name];
    final hasPreviousBuiltInStyle = _hasPreviousBuiltInStyle(student);
    final hasOlderBuiltInPrompt = _hasOlderBuiltInPrompt(student);
    final shouldRefreshBuiltInPrompt =
        hasPreviousBuiltInStyle || hasOlderBuiltInPrompt;
    final needsMetadataBackfill =
        (student.school.trim().isEmpty && entry.school.trim().isNotEmpty) ||
        (student.club.trim().isEmpty && entry.club.trim().isNotEmpty) ||
        (student.fanonMemePrompt.trim().isEmpty &&
            entry.fanonMemePrompt.trim().isNotEmpty);
    if (isLegacyStatus || shouldRefreshBuiltInPrompt || needsMetadataBackfill) {
      await repository.upsertStudent(
        StudentDraft(
          id: student.id,
          name: student.name,
          school: student.school.trim().isEmpty ? entry.school : student.school,
          club: student.club.trim().isEmpty ? entry.club : student.club,
          statusMessage: isLegacyStatus
              ? entry.statusMessage
              : student.statusMessage,
          avatarPath: student.avatarPath,
          systemPrompt: shouldRefreshBuiltInPrompt
              ? entry.systemPrompt
              : student.systemPrompt,
          typingStyle: shouldRefreshBuiltInPrompt
              ? entry.typingStyle
              : student.typingStyle,
          fanonMemePrompt: student.fanonMemePrompt.trim().isEmpty
              ? entry.fanonMemePrompt
              : student.fanonMemePrompt,
          moodState: student.moodState,
          moodNote: student.moodNote,
          isPinned: student.isPinned,
        ),
      );
    }
    await _replaceUntouchedLegacyWelcome(repository, student.id, entry);
  }
}

bool _hasPreviousBuiltInStyle(Student student) {
  if (student.typingStyle.contains('특정 감탄사를 매 턴 기계적으로 반복하지 않는다')) {
    return true;
  }

  const previousStarterStylePrefixes = <String>[
    '완전히 밝고 애교 넘치는 반말 전용이며 존댓말은 절대 금지한다.',
    '짧고 거친 반말 전용이며 존댓말은 절대 금지한다.',
    '차분하고 담백한 반말 전용이다.',
    '기품 있고 정중한 존댓말 전용이다.',
    '따뜻하고 사근사근한 야마토 나데시코식 존댓말 전용이다.',
    '성실하고 상냥한 존댓말 전용이다.',
    '우아하고 여유로운 존댓말 전용이다.',
  ];
  return previousStarterStylePrefixes.any(student.typingStyle.startsWith);
}

Future<void> _seedStarterData(
  DriftRepository repository,
  List<StudentCatalogEntry> entries,
  Map<String, Student> studentsByName,
) async {
  for (final entry in entries.where((entry) => entry.isStarter)) {
    final student = studentsByName[entry.name];
    if (student == null) continue;
    if (entry.memoryText.trim().isNotEmpty) {
      await repository.upsertStudentMemory(
        studentId: student.id,
        memoryText: entry.memoryText,
      );
    }
    for (final welcome in entry.welcomeMessages) {
      await repository.appendMessage(
        MessageDraft(
          studentId: student.id,
          sender: MessageSender.student,
          content: welcome,
          isRead: false,
        ),
      );
    }
  }
}

bool _hasOlderBuiltInPrompt(Student student) {
  return ((student.systemPrompt.startsWith('너는 밀레니엄') ||
              student.systemPrompt.startsWith('너는 트리니티') ||
              student.systemPrompt.startsWith('너는 백귀야행')) &&
          !student.systemPrompt.contains('말투 예시:') &&
          !student.systemPrompt.contains('공식 대사 참고:')) ||
      (student.name == '카즈사' && student.systemPrompt.contains('반존대')) ||
      (student.name == '히마리' && student.systemPrompt.contains('후훗, 역시 밀레니엄'));
}

Future<void> _replaceUntouchedLegacyWelcome(
  DriftRepository repository,
  String studentId,
  StudentCatalogEntry entry,
) async {
  final legacyWelcomes = _legacyPlaceholderWelcomesByName[entry.name];
  if (legacyWelcomes == null) return;
  final activeMessages = await repository.getRecentMessages(
    studentId,
    limit: 10,
  );
  final isUntouchedLegacyWelcome =
      activeMessages.isNotEmpty &&
      activeMessages.every((message) => message.sender == 'student') &&
      activeMessages.every(
        (message) => legacyWelcomes.contains(message.content),
      );
  if (!isUntouchedLegacyWelcome) return;

  await repository.clearStudentMessages(studentId);
  for (final welcome in entry.welcomeMessages) {
    await repository.appendMessage(
      MessageDraft(
        studentId: studentId,
        sender: MessageSender.student,
        content: welcome,
        isRead: false,
      ),
    );
  }
}

const _legacyPlaceholderWelcomesByName = <String, Set<String>>{
  '아스나': {
    '선생님, 오늘도 만나서 반가워요!',
    '재미있는 이야기부터 시작할까요?',
    '주인님! 오늘도 재미있는 일 없나요~?',
    '아스나가 최고의 봉사를 해 드릴게요!',
  },
  '네루': {'왔냐, 선생님?', '할 말 있으면 들어 줄게.'},
  '카즈사': {'선생님도 잠깐 쉬러 온 거야?'},
  '나기사': {'어서 오세요, 선생님.', '차를 준비했으니 잠시 이야기 나누시겠어요?'},
  '미모리': {'선생님, 오늘 하루는 어떠셨나요?'},
  '히나타': {'아, 선생님! 와 주셨군요.', '필요하신 일이 있다면 말씀해 주세요.'},
  '히마리': {
    '선생님, 마침 제 조언이 필요하셨던 건가요?',
    '후훗, 선생님. 마침 밀레니엄 최고의 천재 미소녀의 조언이 필요하셨던 건가요?',
  },
};

const _legacyPlaceholderStatusByName = <String, String>{
  '아스나': '오늘도 즐거운 일이 가득할 거예요!',
  '네루': '용건이 있으면 짧게 말해.',
  '카즈사': '조용한 오후도 나쁘지 않네.',
  '나기사': '차 한 잔과 함께 차분한 대화를.',
  '미모리': '편안한 하루가 되길 바랄게요.',
  '히나타': '조금 서툴러도 성심껏 도울게요.',
  '히마리': '초천재 병약미소녀의 조언은 귀하답니다.',
};
