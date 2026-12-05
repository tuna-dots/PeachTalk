import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/data/llm/llm_provider.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/group_chat_store.dart';
import 'package:peachtalk/data/local/local_providers.dart';
import 'package:peachtalk/data/local/models/local_models.dart';
import 'package:peachtalk/features/chat/chat_providers.dart';
import 'package:peachtalk/features/groups/group_chat_controller.dart';
import 'package:peachtalk/features/groups/group_chat_providers.dart';

void main() {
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
    expect((await harness.store.watchRooms().first).single.lastMemorySyncMessageCount, 1);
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
      appDatabaseProvider.overrideWithValue(database),
      groupChatStoreProvider.overrideWithValue(store),
      llmProviderProvider.overrideWithValue(llm),
      bubbleDelayCalculatorProvider.overrideWithValue((_, _) => Duration.zero),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await database.close();
    await dir.delete(recursive: true);
  });
  return (database: database, store: store, container: container);
}

final class _FakeLlm implements LlmProvider {
  const _FakeLlm({this.replies = const [], this.summary = ''});

  final List<String> replies;
  final String summary;

  @override
  String get id => 'group-test';

  @override
  String get displayName => 'Group test';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async =>
      LlmReplyResult(messages: replies);

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async => summary;
}
