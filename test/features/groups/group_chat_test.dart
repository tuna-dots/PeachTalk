import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/data/llm/llm_provider.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/group_chat_store.dart';
import 'package:peachtalk/data/local/local_providers.dart';
import 'package:peachtalk/data/local/models/local_models.dart';
import 'package:peachtalk/features/chat/chat_providers.dart';
import 'package:peachtalk/features/groups/group_chat_controller.dart';
import 'package:peachtalk/features/groups/group_chat_providers.dart';
import 'package:peachtalk/features/groups/group_relationship_presets.dart';
import 'package:peachtalk/features/proactive/proactive_providers.dart';
import 'package:peachtalk/features/settings/settings_providers.dart';

void main() {
  test('student grade and age labels use honorific data', () async {
    await loadStudentHonorifics();
    Student student(String id, String avatarPath) => Student(
      id: id,
      name: id,
      school: '',
      club: '',
      statusMessage: '',
      avatarPath: avatarPath,
      systemPrompt: '',
      typingStyle: '',
      fanonMemePrompt: '',
      moodState: '',
      moodNote: '',
      isPinned: false,
      updatedAt: DateTime.utc(2026),
      isDeleted: false,
    );

    expect(studentGradeAgeLabel(student('kayoko-id', 'kayoko.png')), '유급 3학년 · 18세');
    expect(studentGradeAgeLabel(student('mutsuki-id', 'mutsuki.png')), '2학년 · 16세');
  });

  test('honorific data adds canon Problem Solver 68 relationships', () async {
    await loadStudentHonorifics();
    final notes = buildDefaultRelationshipNotes(const [
      'aru',
      'mutsuki',
      'kayoko',
      'haruka',
    ]);

    for (final expected in const [
      '무츠키 실장님',
      '카요코 과장님',
      '아루 님',
      '하루카 쨩',
      '하루카 사원',
      '사장',
      '18세',
    ]) {
      expect(notes, contains(expected));
    }
  });

  test('honorific data adds cross-club calls and self-references', () async {
    await loadStudentHonorifics();

    expect(
      buildDefaultRelationshipNotes(const ['neru', 'yuzu']),
      contains('마빡'),
    );
    expect(
      buildDefaultRelationshipNotes(const ['kirara', 'hina']),
      contains('히나찌'),
    );
    expect(
      buildDefaultRelationshipNotes(const ['izuna', 'shizuko']),
      contains('시즈코 공'),
    );
    expect(
      buildDefaultRelationshipNotes(const ['yukari']),
      contains('소녀'),
    );
  });

  test('Gourmet Research Society uses canon Junko and Haruna calls', () async {
    await loadStudentHonorifics();
    final notes = buildDefaultRelationshipNotes(const ['junko', 'haruna']);

    expect(notes, contains('준코 → 하루나: "하루나"'));
    expect(notes, contains('하루나 → 준코: "준코 씨"'));
  });

  test('GroupChatStore persists the complete room lifecycle', () async {
    final dir = await Directory.systemTemp.createTemp('group-chat-store-');
    addTearDown(() => dir.delete(recursive: true));
    final store = GroupChatStore(baseDir: dir);

    final created = await store.createRoom(
      title: '베리타스',
      clubLabel: '해커 동아리',
      memberStudentIds: const ['maki', 'chihiro'],
    );
    await store.renameRoom(created.id, '베리타스 단톡');
    await store.updateMembers(created.id, const ['chihiro', 'maki', 'hare']);
    await store.togglePinned(created.id);
    await store.appendMessage(
      GroupChatMessage(
        id: 'message-1',
        groupId: created.id,
        sender: 'student',
        senderStudentId: 'maki',
        senderName: '마키',
        content: '안녕!',
        createdAtUtc: DateTime.utc(2026, 1, 2),
      ),
      incrementUnread: true,
    );

    var room = (await store.watchRooms().first).single;
    expect(room.title, '베리타스 단톡');
    expect(room.memberStudentIds, ['chihiro', 'maki', 'hare']);
    expect(room.isPinned, isTrue);
    expect(room.unreadCount, 1);
    await store.markRoomRead(created.id);
    final reloaded = GroupChatStore(baseDir: dir);
    room = (await reloaded.watchRooms().first).single;
    expect(room.unreadCount, 0);
    expect((await reloaded.watchMessages(created.id).first).single.content, '안녕!');

    await reloaded.deleteRoom(created.id);
    expect(await reloaded.watchRooms().first, isEmpty);
    expect(await reloaded.watchMessages(created.id).first, isEmpty);
  });

  test('parseGroupSpeakerBubble handles id, name, and fallback forms', () {
    final members = [
      _studentModel('maki', '마키'),
      _studentModel('chihiro', '치히로'),
    ];

    final byId = parseGroupSpeakerBubble('[id:maki] 안녕!', members);
    final byName = parseGroupSpeakerBubble('[치히로] 보고서 내', members);
    final fallback = parseGroupSpeakerBubble('접두사 없는 답장', members);

    expect((byId.student.id, byId.content), ('maki', '안녕!'));
    expect((byName.student.id, byName.content), ('chihiro', '보고서 내'));
    expect((fallback.student.id, fallback.content), ('maki', '접두사 없는 답장'));
  });

  test('sendTeacherMessage attributes and persists multiple student bubbles', () async {
    final harness = await _createHarness(
      const _FakeLlm(
        replies: ['[id:maki] 먼저 확인할게.', '[id:chihiro] 로그도 보내 줘.'],
      ),
    );
    final room = await harness.store.createRoom(
      title: '베리타스',
      memberStudentIds: const ['maki', 'chihiro'],
    );
    harness.container
        .read(activeGroupChatIdProvider.notifier)
        .setGroupId(room.id);

    await harness.container
        .read(groupChatControllerProvider.notifier)
        .sendTeacherMessage(room.id, '둘 다 봐 줘');

    final messages = await harness.store.watchMessages(room.id).first;
    expect(messages.map((message) => message.sender), ['teacher', 'student', 'student']);
    expect(
      messages.skip(1).map((message) => (message.senderStudentId, message.senderName, message.content)),
      [
        ('maki', '마키', '먼저 확인할게.'),
        ('chihiro', '치히로', '로그도 보내 줘.'),
      ],
    );
  });

  test('syncGroupMemoryToMembers writes shared group memory to every Drift row', () async {
    final harness = await _createHarness(
      const _FakeLlm(summary: '선생님과 배포 계획을 정했다.\n오류 로그를 함께 확인했다.'),
    );
    final room = await harness.store.createRoom(
      title: '베리타스',
      memberStudentIds: const ['maki', 'chihiro'],
    );
    await harness.store.appendMessage(
      GroupChatMessage(
        id: 'teacher-message',
        groupId: room.id,
        sender: 'teacher',
        senderName: '선생님',
        content: '배포 전에 로그를 확인하자.',
        createdAtUtc: DateTime.utc(2026, 1, 2),
      ),
    );

    await harness.container
        .read(groupChatControllerProvider.notifier)
        .syncGroupMemoryToMembers(room.id);

    final rows = await harness.database.select(harness.database.studentMemories).get();
    expect(rows.map((row) => row.studentId).toSet(), {'maki', 'chihiro'});
    for (final row in rows) {
      expect(row.memoryText, contains('[단톡: 베리타스] 선생님과 배포 계획을 정했다.'));
      expect(row.memoryText, contains('[단톡: 베리타스] 오류 로그를 함께 확인했다.'));
    }
    final updatedRoom = (await harness.store.watchRooms().first).single;
    expect(updatedRoom.memoryText, contains('선생님과 배포 계획을 정했다.'));
    expect(updatedRoom.memoryText, contains('오류 로그를 함께 확인했다.'));
    expect(updatedRoom.lastMemorySyncMessageCount, 1);
  });

  test('triggerAutonomousBanter persists student-to-student bubbles', () async {
    final harness = await _createHarness(
      const _FakeLlm(
        replies: [
          '[id:maki] 치히로, 아까 그 로그 봤어?',
          '[id:chihiro] 봤어. 네가 또 포트를 열어 뒀더라.',
          '[id:maki] 실험이었다니까.',
        ],
      ),
    );
    final room = await harness.store.createRoom(
      title: '베리타스',
      memberStudentIds: const ['maki', 'chihiro'],
    );

    await harness.container
        .read(groupChatControllerProvider.notifier)
        .triggerAutonomousBanter(room.id);

    final messages = await harness.store.watchMessages(room.id).first;
    expect(messages, hasLength(3));
    expect(messages.every((message) => message.sender == 'student'), isTrue);
    expect(messages.map((message) => message.senderStudentId), [
      'maki',
      'chihiro',
      'maki',
    ]);
    expect(messages[1].content, contains('네가 또 포트를'));
  });

  test('group prompts prevent topic loops and restart stale autonomous banter', () async {
    final payloads = <LlmPromptPayload>[];
    final harness = await _createHarness(
      _FakeLlm(
        replies: const ['[id:maki] 새 이야기를 시작할게.'],
        onPayload: payloads.add,
      ),
    );
    final room = await harness.store.createRoom(
      title: '베리타스',
      memberStudentIds: const ['maki', 'chihiro'],
    );

    await harness.container
        .read(groupChatControllerProvider.notifier)
        .sendTeacherMessage(room.id, '직전 이야기를 계속할까?');

    expect(
      payloads.single.systemPrompt,
      contains('한 주제나 같은 농담·결론에 계속 매몰되어 반복하지 마!'),
    );

    await harness.store.clearMessages(room.id);
    await harness.store.appendMessage(
      GroupChatMessage(
        id: 'stale-message',
        groupId: room.id,
        sender: 'student',
        senderStudentId: 'chihiro',
        senderName: '치히로',
        content: '이전 화제',
        createdAtUtc: DateTime.now().toUtc().subtract(
          const Duration(minutes: 26),
        ),
      ),
    );
    payloads.clear();

    await harness.container
        .read(groupChatControllerProvider.notifier)
        .triggerAutonomousBanter(room.id);

    expect(
      payloads.single.systemPrompt,
      contains('마지막 대화 후 꽤 시간이 흘렀으므로 직전 화제를 반복하지 말고'),
    );
    expect(
      payloads.single.systemPrompt,
      contains('완전히 새로운 일상 화제를 꺼내서'),
    );
  });

  test('background group chatter honors start, quiet hours, and unread cap', () async {
    var generated = 0;
    final harness = await _createHarness(
      _FakeLlm(
        replies: const [
          '[id:maki] 치히로, 아직 보고 있어?',
          '[id:chihiro] 응. 금방 끝나.',
        ],
        onGenerate: () => generated++,
      ),
    );
    final empty = await harness.store.createRoom(
      title: '빈 방',
      memberStudentIds: const ['maki', 'chihiro'],
    );
    final eligible = await harness.store.createRoom(
      title: '베리타스',
      memberStudentIds: const ['maki', 'chihiro'],
    );
    final capped = await harness.store.createRoom(
      title: '알림 누적 방',
      memberStudentIds: const ['maki', 'chihiro'],
    );
    final oldAt = DateTime(2026, 12, 5, 20).toUtc();
    await harness.store.appendMessage(
      GroupChatMessage(
        id: 'eligible-start',
        groupId: eligible.id,
        sender: 'teacher',
        senderName: '선생님',
        content: '계속 이야기해.',
        createdAtUtc: oldAt,
      ),
    );
    for (var index = 0; index < 6; index++) {
      await harness.store.appendMessage(
        GroupChatMessage(
          id: 'capped-$index',
          groupId: capped.id,
          sender: 'student',
          senderStudentId: 'maki',
          senderName: '마키',
          content: '누적 $index',
          createdAtUtc: oldAt.add(Duration(minutes: index)),
        ),
        incrementUnread: true,
      );
    }

    final controller = harness.container.read(groupChatControllerProvider.notifier);
    await controller.runBackgroundAutoChatterCycle(
      nowUtc: DateTime(2026, 12, 6, 2).toUtc(),
    );
    expect(generated, 0);

    await controller.runBackgroundAutoChatterCycle(
      nowUtc: DateTime(2026, 12, 6, 14).toUtc(),
    );
    expect(generated, 1);
    expect(await harness.store.watchMessages(empty.id).first, isEmpty);
    expect(await harness.store.watchMessages(eligible.id).first, hasLength(3));
    final rooms = await harness.store.watchRooms().first;
    expect(rooms.singleWhere((room) => room.id == eligible.id).unreadCount, 2);
    expect(rooms.singleWhere((room) => room.id == capped.id).unreadCount, 6);
    expect(await harness.store.watchMessages(capped.id).first, hasLength(6));
  });
}

StudentDraft _student(String id, String name) => StudentDraft(
  id: id,
  name: name,
  systemPrompt: '$name답게 말한다.',
  typingStyle: '짧게 답한다.',
);

Student _studentModel(String id, String name) => Student(
  id: id,
  name: name,
  school: '밀레니엄',
  club: '베리타스',
  statusMessage: '',
  avatarPath: '',
  systemPrompt: '$name답게 말한다.',
  typingStyle: '짧게 답한다.',
  fanonMemePrompt: '',
  moodState: '평온',
  moodNote: '',
  isPinned: false,
  updatedAt: DateTime.utc(2026),
  isDeleted: false,
);

Future<({
  AppDatabase database,
  GroupChatStore store,
  ProviderContainer container,
})> _createHarness(_FakeLlm llm) async {
  final dir = await Directory.systemTemp.createTemp('group-chat-controller-');
  final database = AppDatabase.inMemory();
  final repository = DriftRepository(database);
  await repository.upsertStudentsBatch([
    _student('maki', '마키'),
    _student('chihiro', '치히로'),
  ]);
  final store = GroupChatStore(baseDir: dir);
  final container = ProviderContainer(
    overrides: [
      secureKeyValueStoreProvider.overrideWithValue(
        InMemorySecureKeyValueStore(),
      ),
      appDatabaseProvider.overrideWithValue(database),
      groupChatStoreProvider.overrideWithValue(store),
      llmProviderProvider.overrideWithValue(llm),
      bubbleDelayCalculatorProvider.overrideWithValue((_, _) => Duration.zero),
    ],
  );
  await container.read(proactiveSettingsControllerProvider.future);
  addTearDown(() async {
    container.dispose();
    await database.close();
    await dir.delete(recursive: true);
  });
  return (database: database, store: store, container: container);
}

final class _FakeLlm implements LlmProvider {
  const _FakeLlm({
    this.replies = const [],
    this.summary = '',
    this.onGenerate,
    this.onPayload,
  });

  final List<String> replies;
  final String summary;
  final void Function()? onGenerate;
  final void Function(LlmPromptPayload payload)? onPayload;

  @override
  String get id => 'group-test';

  @override
  String get displayName => 'Group test';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    onGenerate?.call();
    onPayload?.call(payload);
    return LlmReplyResult(messages: replies);
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async => summary;
}
