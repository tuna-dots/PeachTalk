abstract interface class LlmProvider {
  String get id;

  String get displayName;

  Future<bool> isConfigured();

  Future<LlmReplyResult> generateReply(LlmPromptPayload payload);

  Future<String> summarizeMemory(MemorySummaryRequest request);
}

final class LlmMoodUpdate {
  const LlmMoodUpdate({required this.state, required this.note});

  final String state;
  final String note;
}

final class LlmPromptPayload {
  const LlmPromptPayload({
    required this.systemPrompt,
    required this.typingStyle,
    required this.teacherDisplayName,
    required this.sharedNotes,
    required this.memoryText,
    required this.recentMessages,
    this.moodState = '평온',
    this.moodNote = '',
    this.fanonMemePrompt = '',
    this.includeFanonMemes = false,
    this.currentContextHint = '',
    this.isTemporary = false,
  });

  final String systemPrompt;
  final String typingStyle;
  final String teacherDisplayName;
  final String sharedNotes;
  final String memoryText;
  final List<LlmPromptMessage> recentMessages;
  final String moodState;
  final String moodNote;
  final String fanonMemePrompt;
  final bool includeFanonMemes;
  final String currentContextHint;
  final bool isTemporary;
}

final class TemporaryChatUnsupported implements Exception {
  const TemporaryChatUnsupported(this.message);

  final String message;

  @override
  String toString() => message;
}

final class LlmPromptMessage {
  const LlmPromptMessage({required this.sender, required this.content});

  final String sender;
  final String content;
}

final class LlmReplyResult {
  const LlmReplyResult({
    required this.messages,
    this.choices = const [],
    this.moodUpdate,
  });

  final List<String> messages;
  final List<String> choices;
  final LlmMoodUpdate? moodUpdate;
}

final class MemorySummaryRequest {
  const MemorySummaryRequest({
    required this.currentMemoryText,
    required this.unsummarizedMessages,
  });

  final String currentMemoryText;
  final List<LlmPromptMessage> unsummarizedMessages;
}
