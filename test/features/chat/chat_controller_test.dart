import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/data/llm/llm_provider.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/local_providers.dart';
import 'package:peachtalk/data/local/models/local_models.dart';
import 'package:peachtalk/features/chat/chat_controller.dart';
import 'package:peachtalk/features/chat/chat_providers.dart';

void main() {
  const studentId = 'student-1';

  Future<
    ({
      AppDatabase database,
      DriftRepository repository,
      ProviderContainer container,
    })
  >
  createHarness(
    LlmProvider llm, {
    required BubbleDelayCalculator delayCalculator,
  }) async {
    final database = AppDatabase.inMemory();
    final repository = DriftRepository(database);
    await repository.upsertStudent(
      const StudentDraft(
        id: studentId,
        name: '테스트 학생',
        systemPrompt: '테스트 시스템 프롬프트',
        typingStyle: '짧게 답한다',
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        bubbleDelayCalculatorProvider.overrideWithValue(delayCalculator),
        llmProviderProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await database.close();
    });
    return (database: database, repository: repository, container: container);
  }

  test(
    'emits bubbles sequentially and attaches choices only to the final one',
    () async {
      final llm = FakeLlmProvider(
        const LlmReplyResult(
          messages: ['첫 번째', '두 번째', '세 번째'],
          choices: ['선택 1', '선택 2'],
        ),
      );
      final harness = await createHarness(
        llm,
        delayCalculator: (_, _) => Duration.zero,
      );
      final controller = harness.container.read(
        chatControllerProvider.notifier,
      );

      await controller.openRoom(studentId);
      await controller.sendTeacherMessage(studentId, '안녕');

      final messages = await harness.repository.watchMessages(studentId).first;
      expect(messages.map((message) => message.content), [
        '안녕',
        '첫 번째',
        '두 번째',
        '세 번째',
      ]);
      final studentMessages = messages.skip(1).toList();
      expect(studentMessages[0].choicesJson, isNull);
      expect(studentMessages[1].choicesJson, isNull);
      expect(jsonDecode(studentMessages[2].choicesJson!), ['선택 1', '선택 2']);
      expect(
        harness.container.read(chatControllerProvider).isTyping(studentId),
        isFalse,
      );
    },
  );

  test(
    'leaving during playback persists remaining bubbles as unread',
    () async {
      final llm = FakeLlmProvider(
        const LlmReplyResult(messages: ['첫 번째', '두 번째', '세 번째']),
      );
      final harness = await createHarness(
        llm,
        delayCalculator: (_, _) => const Duration(milliseconds: 20),
      );
      final controller = harness.container.read(
        chatControllerProvider.notifier,
      );
      await controller.openRoom(studentId);

      final sendFuture = controller.sendTeacherMessage(studentId, '안녕');
      await harness.repository
          .watchMessages(studentId)
          .firstWhere(
            (messages) => messages.any(
              (message) =>
                  message.sender == MessageSender.student.name &&
                  message.content == '첫 번째',
            ),
          );
      controller.closeRoom(studentId);
      await sendFuture;

      final messages = await harness.repository.watchMessages(studentId).first;
      final studentMessages = messages
          .where((message) => message.sender == MessageSender.student.name)
          .toList();
      expect(studentMessages.map((message) => message.content), [
        '첫 번째',
        '두 번째',
        '세 번째',
      ]);
      expect(studentMessages.first.isRead, isTrue);
      expect(
        studentMessages.skip(1).every((message) => !message.isRead),
        isTrue,
      );

      final summaries = await harness.repository.watchStudentSummaries().first;
      final summary = summaries.singleWhere(
        (item) => item.student.id == studentId,
      );
      expect(summary.unreadCount, greaterThan(0));
    },
  );

  test('closing the room mid-reply persists the reply as unread', () async {
    final completer = Completer<LlmReplyResult>();
    final llm = DeferredLlmProvider(completer.future);
    final harness = await createHarness(
      llm,
      delayCalculator: (_, _) => Duration.zero,
    );
    final controller = harness.container.read(
      chatControllerProvider.notifier,
    );
    await controller.openRoom(studentId);

    final sendFuture = controller.sendTeacherMessage(studentId, '안녕');
    await llm.requestStarted.future;
    controller.closeRoom(studentId);
    completer.complete(const LlmReplyResult(messages: ['늦게 도착한 답장']));

    await expectLater(sendFuture, completes);
    final messages = await harness.repository.watchMessages(studentId).first;
    final reply = messages.singleWhere(
      (message) => message.sender == MessageSender.student.name,
    );
    expect(reply.content, '늦게 도착한 답장');
    expect(reply.isRead, isFalse);
  });

  test(
    'forwards teacher introduction and student memory to the prompt',
    () async {
      final llm = FakeLlmProvider(const LlmReplyResult(messages: ['응답']));
      final harness = await createHarness(
        llm,
        delayCalculator: (_, _) => Duration.zero,
      );
      await harness.repository.upsertTeacherProfile(
        const TeacherProfileDraft(
          displayName: '마키 선생님',
          sharedNotes: '커피를 좋아하고 밤샘 코딩을 자주 한다',
        ),
      );
      await harness.repository.upsertStudentMemory(
        studentId: studentId,
        memoryText: '- 단 것을 좋아한다',
      );

      await harness.container
          .read(chatControllerProvider.notifier)
          .sendTeacherMessage(studentId, '안녕');

      expect(llm.capturedPayload, isNotNull);
      expect(llm.capturedPayload!.teacherDisplayName, '마키 선생님');
      expect(llm.capturedPayload!.sharedNotes, '커피를 좋아하고 밤샘 코딩을 자주 한다');
      expect(llm.capturedPayload!.memoryText, '- 단 것을 좋아한다');
    },
  );

  test(
    'temporary chat mode exchanges bubbles in memory without persisting to DB',
    () async {
      final llm = FakeLlmProvider(
        const LlmReplyResult(
          messages: ['임시 답장'],
          moodUpdate: LlmMoodUpdate(state: '삐짐', note: '임시 대화 감정'),
        ),
      );
      final harness = await createHarness(
        llm,
        delayCalculator: (_, _) => Duration.zero,
      );
      await harness.repository.upsertStudentMemory(
        studentId: studentId,
        memoryText: '보존할 기억',
      );
      final studentBefore = await harness.repository
          .watchStudent(studentId)
          .first;
      final memoryBefore = await harness.repository
          .watchStudentMemory(studentId)
          .first;
      final controller = harness.container.read(
        chatControllerProvider.notifier,
      );

      final sessionId = controller.createTemporarySession(studentId);
      await controller.sendTemporaryMessage(sessionId, '테스트');

      final state = harness.container.read(chatControllerProvider);
      final session = state.temporarySessionById(sessionId);
      expect(session, isNotNull);
      expect(session!.messages.map((message) => message.sender), [
        MessageSender.teacher.name,
        MessageSender.student.name,
      ]);
      expect(await harness.repository.watchMessages(studentId).first, isEmpty);
      final memoryAfter = await harness.repository
          .watchStudentMemory(studentId)
          .first;
      expect(memoryAfter?.memoryText, '보존할 기억');
      expect(memoryAfter?.updatedAt, memoryBefore?.updatedAt);
      final unchangedStudent = await harness.repository
          .watchStudent(studentId)
          .first;
      expect(unchangedStudent!.moodState, '평온');
      expect(unchangedStudent.moodNote, isEmpty);
      expect(unchangedStudent.updatedAt, studentBefore?.updatedAt);

      controller.clearTemporarySessionMessages(sessionId);
      expect(
        harness.container
            .read(chatControllerProvider)
            .temporarySessionById(sessionId)!
            .messages,
        isEmpty,
      );

      controller.closeTemporarySession(sessionId);
      expect(
        harness.container
            .read(chatControllerProvider)
            .temporarySessionById(sessionId),
        isNull,
      );
    },
  );

  test('normal chat persists the LLM mood update on the student', () async {
    final llm = FakeLlmProvider(
      const LlmReplyResult(
        messages: ['조금 서운했어'],
        moodUpdate: LlmMoodUpdate(state: '서운함', note: '답장이 늦어서 조금 서운한 상태'),
      ),
    );
    final harness = await createHarness(
      llm,
      delayCalculator: (_, _) => Duration.zero,
    );

    await harness.container
        .read(chatControllerProvider.notifier)
        .sendTeacherMessage(studentId, '늦어서 미안해');

    final student = await harness.repository.watchStudent(studentId).first;
    expect(student!.moodState, '서운함');
    expect(student.moodNote, '답장이 늦어서 조금 서운한 상태');
  });

  test('decodeChoicesJson handles valid, null, and malformed JSON safely', () {
    expect(decodeChoicesJson('["첫째", "둘째", "셋째"]'), ['첫째', '둘째']);
    expect(decodeChoicesJson(null), isEmpty);
    expect(decodeChoicesJson('{malformed'), isEmpty);
  });
}

final class FakeLlmProvider implements LlmProvider {
  FakeLlmProvider(this.result);

  final LlmReplyResult result;
  LlmPromptPayload? capturedPayload;

  @override
  String get id => 'fake';

  @override
  String get displayName => 'Fake';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    capturedPayload = payload;
    return result;
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async =>
      request.currentMemoryText;
}

final class DeferredLlmProvider implements LlmProvider {
  DeferredLlmProvider(this.reply);

  final Future<LlmReplyResult> reply;
  final Completer<void> requestStarted = Completer<void>();

  @override
  String get id => 'deferred-fake';

  @override
  String get displayName => 'Deferred Fake';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) {
    if (!requestStarted.isCompleted) requestStarted.complete();
    return reply;
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async =>
      request.currentMemoryText;
}
