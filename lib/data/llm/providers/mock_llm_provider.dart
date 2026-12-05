import '../../../core/constants/memory_constants.dart';
import '../llm_provider.dart';

final class MockLlmProvider implements LlmProvider {
  const MockLlmProvider();

  @override
  String get id => 'mock';

  @override
  String get displayName => 'Mock LLM (Offline)';

  @override
  Future<bool> isConfigured() => Future.value(true);

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    final teacher = payload.teacherDisplayName.trim().isEmpty
        ? '선생님'
        : payload.teacherDisplayName.trim();
    final latest = payload.recentMessages.reversed
        .where((message) => message.sender == 'teacher')
        .map((message) => message.content.trim())
        .firstWhere((text) => text.isNotEmpty, orElse: () => '이야기');
    final topic = latest.length > 28 ? '${latest.substring(0, 28)}…' : latest;
    final mentionsIntroduction = payload.sharedNotes.trim().isNotEmpty &&
        (latest.runes.fold<int>(0, (sum, rune) => sum + rune) % 3 == 0);
    final prompt = payload.systemPrompt;
    final isCasualStudent =
        prompt.contains('아스나') ||
        prompt.contains('네루') ||
        prompt.contains('카즈사');
    final contextLine = mentionsIntroduction
        ? (isCasualStudent
              ? '전에 들려줬던 얘기도 다 기억하고 있어!'
              : '전에 들려주신 이야기도 기억하고 있어요.')
        : null;

    LlmReplyResult reply(List<String> messages, List<String> choices) {
      return LlmReplyResult(
        messages: [
          ...messages,
          ?contextLine,
        ].take(3).toList(growable: false),
        choices: choices,
      );
    }

    if (prompt.contains('아스나')) {
      return reply(
        ['주인님! 「$topic」 얘기라니, 벌써 재밌을 것 같은데~!', '더 들려줘! 같이 신나게 생각해 보자!'],
        ['좋아, 더 이야기해 줄게', '아스나 생각은 어때?'],
      );
    }
    if (prompt.contains('네루')) {
      return reply(
        ['「$topic」 말이지.', '알았어, $teacher. 혼자 끙끙대지 말고 더 말해 봐.'],
        ['그럼 솔직히 말할게', '네루라면 어떻게 할래?'],
      );
    }
    if (prompt.contains('카즈사')) {
      return reply(
        ['「$topic」라… 그냥 넘길 얘기는 아닌 것 같네.', '$teacher, 급하게 결론 내리진 말자. 천천히 들어 줄게.'],
        ['조금 더 얘기할게', '잠깐 같이 쉬자'],
      );
    }
    if (prompt.contains('나기사')) {
      return reply(
        ['$teacher, 「$topic」에 관해 말씀하시는군요.', '차분히 정리해 보면 답을 찾을 수 있을 거예요. 제가 함께 생각해 드리겠습니다.'],
        ['자세히 설명할게요', '나기사의 의견이 궁금해요'],
      );
    }
    if (prompt.contains('미모리')) {
      return reply(
        ['$teacher, 「$topic」라는 말씀이 마음에 걸리네요.', '괜찮으시다면 천천히 들려주세요. 서두르지 않아도 괜찮아요.'],
        ['천천히 말해 볼게요', '먼저 미모리 얘기를 들을래요'],
      );
    }
    if (prompt.contains('히나타')) {
      return reply(
        ['아, $teacher. 「$topic」에 관한 이야기군요.', '제가 잘 도울 수 있을지는 모르지만… 그래도 진심으로 함께 생각할게요!'],
        ['그 마음만으로도 고마워요', '같이 방법을 찾아봐요'],
      );
    }
    if (prompt.contains('히마리')) {
      return reply(
        ['후후, $teacher의 「$topic」라는 신호를 초천재인 제가 놓칠 리 없지요.', '좋습니다. 가장 우아하고 합리적인 해답을 함께 찾아보도록 하죠.'],
        ['초천재의 분석을 부탁해요', '먼저 상황을 설명할게요'],
      );
    }
    return reply(
      ['$teacher, 「$topic」라고 하셨군요.', '조금 더 들려주시면 함께 차분히 생각해 볼게요.'],
      ['조금 더 이야기할게', '너는 어떻게 생각해?'],
    );
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async {
    final lines = <String>[];

    void addBullet(String raw) {
      final normalized = raw
          .trim()
          .replaceFirst(RegExp(r'^[-*\u2022]\s*'), '')
          .replaceAll(RegExp(r'\s+'), ' ');
      if (normalized.isNotEmpty) {
        final bullet = '- $normalized';
        if (!lines.contains(bullet) && lines.length < maxMemoryLines) {
          lines.add(bullet);
        }
      }
    }

    for (final line in request.currentMemoryText.split(RegExp(r'\r?\n'))) {
      addBullet(line);
    }

    final recent = request.unsummarizedMessages
        .where((message) => message.content.trim().isNotEmpty)
        .toList(growable: false);
    if (recent.isNotEmpty && lines.length < maxMemoryLines) {
      final teacherTopics = recent
          .where((message) => message.sender == 'teacher')
          .map((message) => message.content.trim())
          .take(3)
          .join(' / ');
      final studentReplies = recent
          .where((message) => message.sender == 'student')
          .map((message) => message.content.trim())
          .take(2)
          .join(' / ');
      if (teacherTopics.isNotEmpty) addBullet('선생님이 나눈 최근 이야기: $teacherTopics');
      if (studentReplies.isNotEmpty) addBullet('최근 대화에서 함께 이야기한 내용: $studentReplies');
    }

    return lines.take(maxMemoryLines).join('\n');
  }
}
