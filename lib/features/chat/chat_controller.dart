import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/memory_constants.dart';
import '../../data/llm/llm_provider.dart';
import '../../data/llm/in_character_refusal.dart';
import '../../data/llm/prompt_assembler.dart';
import '../../data/llm/providers/byok_llm_provider.dart';
import '../../data/local/app_database.dart';
import '../../data/local/drift_repository.dart';
import '../../data/local/local_providers.dart';
import '../../data/local/models/local_models.dart';
import '../../data/sync/sync_providers.dart';
import '../proactive/proactive_providers.dart';
import '../settings/settings_providers.dart';
import 'chat_providers.dart';

typedef BubbleDelayCalculator = Duration Function(String bubble, int index);

Duration defaultBubbleDelayCalculator(String bubble, int index) {
  final lengthFactor = (bubble.trim().length / 80).clamp(0.0, 1.0);
  final delay =
      minBubbleDelayMs +
      ((maxBubbleDelayMs - minBubbleDelayMs) * lengthFactor).round();
  return Duration(milliseconds: delay);
}

List<String> decodeChoicesJson(String? choicesJson) {
  if (choicesJson == null) return const [];
  try {
    final decoded = jsonDecode(choicesJson);
    if (decoded is! List) return const [];
    final choices = decoded
        .whereType<String>()
        .map((choice) => choice.trim())
        .where((choice) => choice.isNotEmpty)
        .take(2)
        .toList(growable: false);
    return choices.isEmpty ? const [] : choices;
  } catch (_) {
    return const [];
  }
}

final class TemporaryChatSession {
  const TemporaryChatSession({
    required this.id,
    required this.studentId,
    this.messages = const [],
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  final String id;
  final String studentId;
  final List<Message> messages;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  TemporaryChatSession copyWith({
    String? id,
    String? studentId,
    List<Message>? messages,
    DateTime? createdAtUtc,
    DateTime? updatedAtUtc,
  }) {
    return TemporaryChatSession(
      id: id ?? this.id,
      studentId: studentId ?? this.studentId,
      messages: messages ?? this.messages,
      createdAtUtc: createdAtUtc ?? this.createdAtUtc,
      updatedAtUtc: updatedAtUtc ?? this.updatedAtUtc,
    );
  }
}

final class ChatUiState {
  const ChatUiState({
    this.typingStudentIds = const {},
    this.errorByStudentId = const {},
    this.temporarySessions = const [],
    this.typingTempSessionIds = const {},
    this.errorByTempSessionId = const {},
  });

  final Set<String> typingStudentIds;
  final Map<String, String> errorByStudentId;
  final List<TemporaryChatSession> temporarySessions;
  final Set<String> typingTempSessionIds;
  final Map<String, String> errorByTempSessionId;

  bool isTyping(String studentId) =>
      typingStudentIds.contains(studentId) ||
      temporarySessions.any(
        (session) =>
            session.studentId == studentId &&
            typingTempSessionIds.contains(session.id),
      );

  String? errorFor(String studentId) => errorByStudentId[studentId];

  TemporaryChatSession? temporarySessionById(String sessionId) {
    for (final session in temporarySessions) {
      if (session.id == sessionId) return session;
    }
    return null;
  }

  bool isTempSessionTyping(String sessionId) =>
      typingTempSessionIds.contains(sessionId);

  String? tempSessionError(String sessionId) => errorByTempSessionId[sessionId];

  ChatUiState copyWith({
    Set<String>? typingStudentIds,
    Map<String, String>? errorByStudentId,
    List<TemporaryChatSession>? temporarySessions,
    Set<String>? typingTempSessionIds,
    Map<String, String>? errorByTempSessionId,
  }) {
    return ChatUiState(
      typingStudentIds: typingStudentIds ?? this.typingStudentIds,
      errorByStudentId: errorByStudentId ?? this.errorByStudentId,
      temporarySessions: temporarySessions ?? this.temporarySessions,
      typingTempSessionIds: typingTempSessionIds ?? this.typingTempSessionIds,
      errorByTempSessionId: errorByTempSessionId ?? this.errorByTempSessionId,
    );
  }

  bool isTemporaryMode(String studentId) =>
      temporarySessions.any((session) => session.studentId == studentId);

  List<Message> temporaryMessagesFor(String studentId) {
    for (final session in temporarySessions) {
      if (session.studentId == studentId) return session.messages;
    }
    return const [];
  }
}

final class ChatController extends Notifier<ChatUiState> {
  late final DriftRepository _repository;
  late final BubbleDelayCalculator _delayCalculator;
  int _temporaryIdSequence = 0;

  @override
  ChatUiState build() {
    _repository = ref.read(driftRepositoryProvider);
    _delayCalculator = ref.read(bubbleDelayCalculatorProvider);
    return const ChatUiState();
  }

  Future<void> openRoom(String studentId) async {
    ref.read(activeChatStudentIdProvider.notifier).setStudentId(studentId);
    unawaited(
      ref.read(localNotificationServiceProvider).setActiveStudentId(studentId),
    );
    unawaited(
      ref.read(localNotificationServiceProvider).cancelNotification(studentId),
    );
    if (ref.read(latestProactiveBannerProvider)?.studentId == studentId) {
      ref.read(latestProactiveBannerProvider.notifier).clear();
    }
    final markedRead = await _repository.markStudentMessagesRead(studentId);
    if (markedRead > 0 && ref.mounted) {
      unawaited(
        ref
            .read(syncControllerProvider.notifier)
            .syncInBackgroundIfAuthenticated(),
      );
      unawaited(
        ref
            .read(syncControllerProvider.notifier)
            .notifyDevicesOfRead(studentId),
      );
    }
  }

  void closeRoom(String studentId) {
    if (ref.read(activeChatStudentIdProvider) == studentId) {
      ref.read(activeChatStudentIdProvider.notifier).setStudentId(null);
      unawaited(
        ref.read(localNotificationServiceProvider).setActiveStudentId(null),
      );
    }
  }

  Future<void> sendTeacherMessage(String studentId, String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty) return;
    await _repository.appendMessage(
      MessageDraft(
        studentId: studentId,
        sender: MessageSender.teacher,
        content: text,
        isRead: true,
      ),
    );
    await _requestStudentReply(studentId);
  }

  Future<void> editTeacherMessage({
    required String studentId,
    required String messageId,
    required String newContent,
    bool regenerateReply = false,
  }) async {
    final content = newContent.trim();
    if (content.isEmpty) return;
    await _repository.updateMessageContent(
      messageId: messageId,
      content: content,
    );
    if (regenerateReply) {
      await _repository.rewindMessagesAfter(
        studentId: studentId,
        targetMessageId: messageId,
      );
      await _requestStudentReply(studentId);
    }
  }

  Future<void> rewindToMessage({
    required String studentId,
    required String targetMessageId,
  }) async {
    await _repository.rewindMessagesAfter(
      studentId: studentId,
      targetMessageId: targetMessageId,
    );
  }

  Future<void> retryLastReply(String studentId) =>
      _requestStudentReply(studentId);

  Future<void> _requestStudentReply(String studentId) async {
    final llmProvider = ref.read(llmProviderProvider);
    final summarizer = ref.read(memorySummarizerProvider);
    final syncNotifier = ref.read(syncControllerProvider.notifier);
    final notificationService = ref.read(localNotificationServiceProvider);
    final aiSettings = ref.read(aiSettingsControllerProvider).value;
    final notificationsEnabled =
        ref
            .read(proactiveSettingsControllerProvider)
            .value
            ?.osNotificationsEnabled ??
        true;
    _setPersistentTyping(studentId, true);
    _setPersistentError(studentId, null);
    try {
      final student = await _repository.watchStudent(studentId).first;
      if (student == null) throw StateError('Student not found.');
      final teacher = await _repository.getTeacherProfile();
      final memory = await _repository.watchStudentMemory(studentId).first;
      final recentMessages = await _repository.getRecentMessages(
        studentId,
        limit: defaultRecentMessageLimit,
      );
      final includeFanonMemes = aiSettings?.includeFanonMemes ?? false;
      final showChoices = aiSettings?.showQuickReplyChoices ?? true;
      final result = await _withInCharacterRefusal(
        student,
        () => _generateWithTransientRetry(
          llmProvider,
            LlmPromptPayload(
              systemPrompt: student.systemPrompt,
              typingStyle: student.typingStyle,
              teacherDisplayName: teacher?.displayName ?? '선생님',
              sharedNotes: teacher?.sharedNotes ?? '',
              memoryText: memory?.memoryText ?? '',
              recentMessages: _toPromptMessages(recentMessages),
              moodState: student.moodState,
              moodNote: student.moodNote,
              fanonMemePrompt: student.fanonMemePrompt,
              includeFanonMemes: includeFanonMemes,
              currentContextHint: buildCurrentTimeContextHint(
                DateTime.now(),
                lastMessageLocal: recentMessages.isEmpty
                    ? null
                    : recentMessages.last.createdAt.toLocal(),
              ),
            ),
          ),
      );
      final bubbles = result.messages
          .map((message) => message.trim())
          .where((message) => message.isNotEmpty)
          .toList(growable: false);
      final choices = result.choices
          .map((choice) => choice.trim())
          .where((choice) => choice.isNotEmpty)
          .take(2)
          .toList(growable: false);
      for (var index = 0; index < bubbles.length; index++) {
        await Future<void>.delayed(_delayCalculator(bubbles[index], index));
        await _repository.appendMessage(
          MessageDraft(
            studentId: studentId,
            sender: MessageSender.student,
            content: bubbles[index],
            choicesJson:
                index == bubbles.length - 1 && showChoices && choices.isNotEmpty
                ? jsonEncode(choices)
                : null,
            isRead:
                ref.mounted &&
                ref.read(activeChatStudentIdProvider) == studentId,
          ),
        );
      }
      final moodUpdate = result.moodUpdate;
      if (moodUpdate != null) {
        await _repository.updateStudentMood(
          studentId,
          moodState: moodUpdate.state,
          moodNote: moodUpdate.note,
        );
      }
      unawaited(summarizer.summarizeIfDue(studentId));
      summarizer.scheduleIdleCheck(studentId);
      unawaited(syncNotifier.syncInBackgroundIfAuthenticated());

      final roomIsActive =
          ref.mounted &&
          ref.read(activeChatStudentIdProvider) == studentId;
      if (!roomIsActive && bubbles.isNotEmpty && notificationsEnabled) {
        unawaited(
          notificationService.showMessageNotification(
            title: student.name,
            body: bubbles.last,
            studentId: studentId,
          ),
        );
      }
    } on Object catch (error) {
      if (ref.mounted) {
        _setPersistentError(
          studentId,
          error is LlmException
              ? error.message
              : '답장을 불러오지 못했습니다. 다시 시도해 주세요.',
        );
      }
    } finally {
      if (ref.mounted) _setPersistentTyping(studentId, false);
    }
  }

  Future<LlmReplyResult> _generateWithTransientRetry(
    LlmProvider provider,
    LlmPromptPayload payload,
  ) => (() async {
    try {
      return await provider.generateReply(payload);
    } on Object catch (error) {
      if (!isTransientLlmNetworkError(error)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return provider.generateReply(payload);
    }
  })().timeout(const Duration(seconds: 110));

  String createTemporarySession(String studentId) {
    final now = DateTime.now().toUtc();
    final id =
        'temp-session-${now.microsecondsSinceEpoch}-${_temporaryIdSequence++}';
    final session = TemporaryChatSession(
      id: id,
      studentId: studentId,
      createdAtUtc: now,
      updatedAtUtc: now,
    );
    state = state.copyWith(
      temporarySessions: [session, ...state.temporarySessions],
    );
    return id;
  }

  Future<void> sendTemporaryMessage(
    String tempSessionId,
    String rawText,
  ) async {
    final text = rawText.trim();
    if (text.isEmpty || state.temporarySessionById(tempSessionId) == null) {
      return;
    }
    final now = DateTime.now().toUtc();
    _appendTemporaryMessage(
      tempSessionId,
      _temporaryMessage(
        id: 'temp-message-${now.microsecondsSinceEpoch}-teacher',
        studentId: state.temporarySessionById(tempSessionId)!.studentId,
        sender: MessageSender.teacher,
        content: text,
        createdAt: now,
      ),
    );
    await _requestTemporaryReply(tempSessionId);
  }

  Future<void> _requestTemporaryReply(String sessionId) async {
    final initialSession = state.temporarySessionById(sessionId);
    if (initialSession == null) return;
    final llmProvider = ref.read(llmProviderProvider);
    final showChoices =
        ref.read(aiSettingsControllerProvider).value?.showQuickReplyChoices ??
        true;
    _setTemporaryTyping(sessionId, true);
    _setTemporaryError(sessionId, null);
    try {
      final student = await _repository
          .watchStudent(initialSession.studentId)
          .first;
      if (!ref.mounted) return;
      if (student == null || state.temporarySessionById(sessionId) == null) {
        return;
      }
      final teacher = await _repository.getTeacherProfile();
      if (!ref.mounted) return;
      final currentSession = state.temporarySessionById(sessionId);
      if (currentSession == null) return;
      final result = await _withInCharacterRefusal(
        student,
        () => _generateWithTransientRetry(
          llmProvider,
            LlmPromptPayload(
              systemPrompt: student.systemPrompt,
              typingStyle: student.typingStyle,
              teacherDisplayName: teacher?.displayName ?? '선생님',
              sharedNotes: teacher?.sharedNotes ?? '',
              memoryText: '',
              recentMessages: _toPromptMessages(currentSession.messages),
              isTemporary: true,
              moodState: '평온',
              moodNote: '',
              fanonMemePrompt: student.fanonMemePrompt,
              includeFanonMemes: false,
              currentContextHint: buildCurrentTimeContextHint(
                DateTime.now(),
                lastMessageLocal: currentSession.messages.isEmpty
                    ? null
                    : currentSession.messages.last.createdAt.toLocal(),
              ),
            ),
          ),
      );
      if (!ref.mounted) return;
      final bubbles = result.messages
          .map((message) => message.trim())
          .where((message) => message.isNotEmpty)
          .toList(growable: false);
      final choices = result.choices
          .map((choice) => choice.trim())
          .where((choice) => choice.isNotEmpty)
          .take(2)
          .toList(growable: false);
      for (var index = 0; index < bubbles.length; index++) {
        await Future<void>.delayed(_delayCalculator(bubbles[index], index));
        if (!ref.mounted) return;
        final session = state.temporarySessionById(sessionId);
        if (session == null) return;
        final createdAt = DateTime.now().toUtc();
        _appendTemporaryMessage(
          sessionId,
          _temporaryMessage(
            id: 'temp-message-${createdAt.microsecondsSinceEpoch}-$index',
            studentId: session.studentId,
            sender: MessageSender.student,
            content: bubbles[index],
            choicesJson:
                index == bubbles.length - 1 && showChoices && choices.isNotEmpty
                ? jsonEncode(choices)
                : null,
            createdAt: createdAt,
          ),
        );
      }
    } catch (error) {
      if (ref.mounted && state.temporarySessionById(sessionId) != null) {
        _setTemporaryError(
          sessionId,
          error is TemporaryChatUnsupported
              ? error.message
              : '답장을 불러오지 못했습니다. 다시 시도해 주세요.',
        );
      }
    } finally {
      if (ref.mounted && state.temporarySessionById(sessionId) != null) {
        _setTemporaryTyping(sessionId, false);
      }
    }
  }

  Future<LlmReplyResult> _withInCharacterRefusal(
    Student student,
    Future<LlmReplyResult> Function() generate,
  ) async {
    late final LlmReplyResult result;
    try {
      result = await generate();
    } on Object catch (error) {
      if (isSafetyBlockError(error)) return buildInCharacterChatRefusal(student);
      rethrow;
    }
    if (result.messages.any(isRoboticAiRefusalText)) {
      return buildInCharacterChatRefusal(student);
    }
    return result;
  }

  void clearTemporarySessionMessages(String tempSessionId) {
    _updateTemporarySession(
      tempSessionId,
      (session) => session.copyWith(
        messages: const [],
        updatedAtUtc: DateTime.now().toUtc(),
      ),
    );
  }

  void closeTemporarySession(String tempSessionId) {
    if (!ref.mounted) return;
    state = state.copyWith(
      temporarySessions: state.temporarySessions
          .where((session) => session.id != tempSessionId)
          .toList(growable: false),
      typingTempSessionIds: {...state.typingTempSessionIds}
        ..remove(tempSessionId),
      errorByTempSessionId: {...state.errorByTempSessionId}
        ..remove(tempSessionId),
    );
  }

  void clearAllTemporarySessions() {
    state = state.copyWith(
      temporarySessions: const [],
      typingTempSessionIds: const {},
      errorByTempSessionId: const {},
    );
  }

  void toggleTemporaryMode(String studentId) {
    final existing = state.temporarySessions
        .where((session) => session.studentId == studentId)
        .toList(growable: false);
    if (existing.isEmpty) {
      createTemporarySession(studentId);
    } else {
      for (final session in existing) {
        closeTemporarySession(session.id);
      }
    }
  }

  void exitTemporaryMode(String studentId) {
    final ids = state.temporarySessions
        .where((session) => session.studentId == studentId)
        .map((session) => session.id)
        .toList(growable: false);
    for (final id in ids) {
      closeTemporarySession(id);
    }
  }

  void clearTemporaryMessages(String studentId) {
    for (final session in state.temporarySessions.where(
      (session) => session.studentId == studentId,
    )) {
      clearTemporarySessionMessages(session.id);
    }
  }

  List<LlmPromptMessage> _toPromptMessages(List<Message> messages) => messages
      .map(
        (message) =>
            LlmPromptMessage(sender: message.sender, content: message.content),
      )
      .toList(growable: false);

  Message _temporaryMessage({
    required String id,
    required String studentId,
    required MessageSender sender,
    required String content,
    required DateTime createdAt,
    String? choicesJson,
  }) {
    return Message(
      id: id,
      studentId: studentId,
      sender: sender.name,
      content: content,
      choicesJson: choicesJson,
      isRead: true,
      createdAt: createdAt,
      updatedAt: createdAt,
      isDeleted: false,
    );
  }

  void _appendTemporaryMessage(String sessionId, Message message) {
    _updateTemporarySession(
      sessionId,
      (session) => session.copyWith(
        messages: [...session.messages, message],
        updatedAtUtc: message.createdAt,
      ),
    );
  }

  void _updateTemporarySession(
    String sessionId,
    TemporaryChatSession Function(TemporaryChatSession session) update,
  ) {
    if (!ref.mounted) return;
    final index = state.temporarySessions.indexWhere(
      (session) => session.id == sessionId,
    );
    if (index < 0) return;
    final sessions = [...state.temporarySessions];
    sessions[index] = update(sessions[index]);
    state = state.copyWith(temporarySessions: sessions);
  }

  void _setPersistentTyping(String studentId, bool typing) {
    if (!ref.mounted) return;
    final ids = {...state.typingStudentIds};
    typing ? ids.add(studentId) : ids.remove(studentId);
    state = state.copyWith(typingStudentIds: ids);
  }

  void _setPersistentError(String studentId, String? error) {
    if (!ref.mounted) return;
    final errors = {...state.errorByStudentId};
    error == null ? errors.remove(studentId) : errors[studentId] = error;
    state = state.copyWith(errorByStudentId: errors);
  }

  void _setTemporaryTyping(String sessionId, bool typing) {
    if (!ref.mounted) return;
    final ids = {...state.typingTempSessionIds};
    typing ? ids.add(sessionId) : ids.remove(sessionId);
    state = state.copyWith(typingTempSessionIds: ids);
  }

  void _setTemporaryError(String sessionId, String? error) {
    if (!ref.mounted) return;
    final errors = {...state.errorByTempSessionId};
    error == null ? errors.remove(sessionId) : errors[sessionId] = error;
    state = state.copyWith(errorByTempSessionId: errors);
  }
}
