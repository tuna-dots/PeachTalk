import 'dart:convert';
import 'dart:math';

import '../../core/constants/memory_constants.dart';
import '../../core/utils/utc_clock.dart';
import '../../data/llm/llm_provider.dart';
import '../../data/llm/prompt_assembler.dart';
import '../../data/local/app_database.dart';
import '../../data/local/drift_repository.dart';
import '../../data/local/models/local_models.dart';
import '../chat/sticker_catalog.dart';
import 'proactive_models.dart';

final class ProactiveDecision {
  const ProactiveDecision({
    required this.student,
    required this.kind,
    required this.promptHint,
  });

  final Student student;
  final ProactiveTriggerKind kind;
  final String promptHint;
}

class ProactiveScheduler {
  ProactiveScheduler({
    required this._repository,
    required this._llmProviderReader,
    required this._activeRoomStudentIdReader,
    required this._isStudentTypingReader,
    bool Function()? includeFanonMemesReader,
    UtcClock? utcClock,
    this.maxConsecutiveUnansweredStudentMessages = 3,
    this.minGlobalCooldown = const Duration(minutes: 25),
    this.enableJitter = true,
    Random? random,
    this.onNotification,
  }) : _includeFanonMemesReader = includeFanonMemesReader ?? (() => false),
       _utcClock = utcClock ?? const SystemUtcClock(),
       _random = random ?? Random(),
       _currentGlobalCooldown = minGlobalCooldown;

  final DriftRepository _repository;
  final LlmProvider Function() _llmProviderReader;
  final String? Function() _activeRoomStudentIdReader;
  final bool Function(String studentId) _isStudentTypingReader;
  final bool Function() _includeFanonMemesReader;
  final UtcClock _utcClock;
  final int maxConsecutiveUnansweredStudentMessages;
  final Duration minGlobalCooldown;
  final bool enableJitter;
  final Random _random;
  final void Function(ProactiveNotificationEvent event)? onNotification;
  DateTime? _lastProactiveSentAtUtc;
  Duration _currentGlobalCooldown;

  double jitterMultiplierFor(String studentId, DateTime anchorUtc) {
    if (!enableJitter) return 1.0;

    final input = '$studentId:${anchorUtc.toUtc().millisecondsSinceEpoch}';
    var hash = 0x811c9dc5;
    for (final codeUnit in input.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 0.55 + (hash / 0xffffffff) * 1.10;
  }

  ProactiveDecision? evaluateStudent({
    required Student student,
    required List<Message> messages,
    required ProactiveSettings settings,
    String? teacherSharedNotes,
    DateTime? nowUtc,
  }) {
    final currentUtc = (nowUtc ?? _utcClock.now()).toUtc();
    final quietWindow = settings.effectiveQuietWindow(teacherSharedNotes);
    if (!settings.enabled ||
        settings.isQuietHour(
          currentUtc.toLocal(),
          teacherSharedNotes: teacherSharedNotes,
        ) ||
        _activeRoomStudentIdReader() == student.id ||
        _isStudentTypingReader(student.id)) {
      return null;
    }

    switch (settings.targetScope) {
      case ProactiveTargetScope.pinnedOnly:
        if (!student.isPinned) return null;
        break;
      case ProactiveTargetScope.pinnedOrChatted:
        final hasChattedWithTeacher = messages.any(
          (message) => message.sender == MessageSender.teacher.name,
        );
        if (!student.isPinned && !hasChattedWithTeacher) return null;
        break;
      case ProactiveTargetScope.all:
        break;
    }

    final level = settings.levelFor(student.id, student.name);
    if (level == StudentProactiveLevel.off) return null;

    Duration effectiveIntervalFor(DateTime anchor) => Duration(
      minutes:
          (level.baseInterval.inMinutes *
                  settings.frequency.multiplier *
                  jitterMultiplierFor(student.id, anchor))
              .round(),
    );
    Duration followUpIntervalFor(DateTime anchor) {
      final baseMinutes =
          (level.baseInterval.inMinutes * settings.frequency.multiplier * 0.45)
              .round()
              .clamp(20, 480);
      final jitteredMinutes =
          (baseMinutes * jitterMultiplierFor(student.id, anchor)).round();
      return Duration(minutes: jitteredMinutes.clamp(15, 480));
    }

    Duration activeElapsed(DateTime from) => activeElapsedExcludingQuietHours(
      fromUtc: from.toUtc(),
      toUtc: currentUtc,
      quietStartHour: quietWindow.startHour,
      quietEndHour: quietWindow.endHour,
      quietEnabled: quietWindow.enabled,
    );

    if (messages.isEmpty) {
      if (activeElapsed(student.updatedAt) >=
          effectiveIntervalFor(student.updatedAt)) {
        return _decision(student, ProactiveTriggerKind.opener);
      }
      return null;
    }

    final last = messages.last;
    if (last.sender == MessageSender.teacher.name) {
      if (activeElapsed(last.createdAt) >=
          effectiveIntervalFor(last.createdAt)) {
        return _decision(student, ProactiveTriggerKind.opener);
      }
      return null;
    }
    if (last.sender != MessageSender.student.name) {
      return null;
    }

    final bursts = _trailingStudentBurstCount(messages);
    if (bursts >= maxConsecutiveUnansweredStudentMessages) return null;

    if (settings.unansweredReactionEnabled && bursts == 1) {
      if (!last.isRead &&
          activeElapsed(last.createdAt) >=
              followUpIntervalFor(last.createdAt)) {
        return _decision(student, ProactiveTriggerKind.unreadFollowUp);
      }
      if (last.isRead &&
          activeElapsed(last.updatedAt) >=
              followUpIntervalFor(last.updatedAt)) {
        return _decision(student, ProactiveTriggerKind.readNoReplyFollowUp);
      }
      return null;
    }

    final elapsed = activeElapsed(last.createdAt);
    final effectiveInterval = effectiveIntervalFor(last.createdAt);
    if (bursts == 1 &&
        !settings.unansweredReactionEnabled &&
        elapsed >= effectiveInterval) {
      return _decision(student, ProactiveTriggerKind.opener);
    }
    if (bursts == 2 && elapsed >= effectiveInterval) {
      final lastLocal = last.createdAt.toLocal();
      final currentLocal = currentUtc.toLocal();
      final isDifferentLocalDay =
          lastLocal.year != currentLocal.year ||
          lastLocal.month != currentLocal.month ||
          lastLocal.day != currentLocal.day;
      if (isDifferentLocalDay || elapsed >= effectiveInterval * 2) {
        return _decision(student, ProactiveTriggerKind.opener);
      }
    }
    return null;
  }

  Future<ProactiveNotificationEvent?> runCycle(
    ProactiveSettings settings,
  ) async {
    if (!settings.enabled) return null;
    final lastSentAt = _lastProactiveSentAtUtc;
    if (lastSentAt != null &&
        _utcClock.now().toUtc().difference(lastSentAt) <
            _currentGlobalCooldown) {
      return null;
    }
    final teacher = await _repository.getTeacherProfile();
    final summaries = await _repository.watchStudentSummaries().first;
    final candidates = List<StudentSummary>.of(summaries);
    if (enableJitter) candidates.shuffle(_random);
    for (final summary in candidates) {
      final messages = await _repository.getRecentMessages(
        summary.student.id,
        limit: defaultRecentMessageLimit,
      );
      final decision = evaluateStudent(
        student: summary.student,
        messages: messages,
        settings: settings,
        teacherSharedNotes: teacher?.sharedNotes,
      );
      if (decision != null) {
        final event = await _generateAndPersist(decision, messages);
        _lastProactiveSentAtUtc = _utcClock.now().toUtc();
        _currentGlobalCooldown = enableJitter
            ? Duration(
                microseconds:
                    (minGlobalCooldown.inMicroseconds *
                            (0.55 + _random.nextDouble() * 1.10))
                        .round(),
              )
            : minGlobalCooldown;
        return event;
      }
    }
    return null;
  }

  Future<ProactiveNotificationEvent> sendManualProactive({
    required String studentId,
    required ProactiveTriggerKind kind,
  }) async {
    final student = await _repository.watchStudent(studentId).first;
    if (student == null) throw StateError('Student not found: $studentId');
    final messages = await _repository.getRecentMessages(
      studentId,
      limit: defaultRecentMessageLimit,
    );
    return _generateAndPersist(_decision(student, kind), messages);
  }

  int _trailingStudentBurstCount(List<Message> messages) {
    var bursts = 0;
    DateTime? newerCreatedAt;
    for (var index = messages.length - 1; index >= 0; index--) {
      final message = messages[index];
      if (message.sender != MessageSender.student.name) break;
      final createdAt = message.createdAt.toUtc();
      if (newerCreatedAt == null ||
          newerCreatedAt.difference(createdAt) >= const Duration(minutes: 2)) {
        bursts++;
        if (bursts >= maxConsecutiveUnansweredStudentMessages) return bursts;
      }
      newerCreatedAt = createdAt;
    }
    return bursts;
  }

  ProactiveDecision _decision(Student student, ProactiveTriggerKind kind) {
    final situation = switch (kind) {
      ProactiveTriggerKind.opener =>
        '선생님이 한동안 먼저 말을 걸지 않은 상황이야. 자연스럽고 부담 없는 선톡을 보내.',
      ProactiveTriggerKind.unreadFollowUp => '네가 보낸 마지막 톡을 선생님이 아직 읽지 않은 채 시간이 지난 상황이야. 가볍게 다시 말을 걸되 재촉하거나 공격적으로 굴지 마.',
      ProactiveTriggerKind.readNoReplyFollowUp => '선생님이 네 마지막 톡을 읽었지만 답하지 않은 채 시간이 지난 상황이야. 서운함이나 장난스러운 투정을 자연스럽게 표현하되 공격적으로 굴지 마.',
    };
    return ProactiveDecision(
      student: student,
      kind: kind,
      promptHint:
          '$situation 현재 시간대, 평일·주말, 계절, 학생의 최근 기억, 선생님 메모, 최근 대화 맥락을 자연스럽게 활용해. 반드시 ${student.name}의 성격과 말투를 100% 유지하고, 메타 발언이나 캐릭터 붕괴 없이 짧은 메신저 말풍선으로 답해.',
    );
  }

  Future<ProactiveNotificationEvent> _generateAndPersist(
    ProactiveDecision decision,
    List<Message> recentMessages,
  ) async {
    final teacher = await _repository.getTeacherProfile();
    final memory = await _repository
        .watchStudentMemory(decision.student.id)
        .first;
    final result = await _llmProviderReader().generateReply(
      LlmPromptPayload(
        systemPrompt:
            '${decision.student.systemPrompt}\n\n[이번 메시지 지침]\n${decision.promptHint}',
        typingStyle: decision.student.typingStyle,
        fanonMemePrompt: decision.student.fanonMemePrompt,
        includeFanonMemes: _includeFanonMemesReader(),
        teacherDisplayName: teacher?.displayName ?? '선생님',
        sharedNotes: teacher?.sharedNotes ?? '',
        memoryText: memory?.memoryText ?? '',
        moodState: decision.student.moodState,
        moodNote: decision.student.moodNote,
        currentContextHint: buildCurrentTimeContextHint(
          _utcClock.now().toLocal(),
          lastMessageLocal: recentMessages.isEmpty
              ? null
              : recentMessages.last.createdAt.toLocal(),
        ),
        recentMessages: [
          ...recentMessages.map(
            (message) => LlmPromptMessage(
              sender: message.sender,
              content: message.content,
            ),
          ),
          LlmPromptMessage(
            sender: MessageSender.teacher.name,
            content:
                '[자동 발신 지시] ${decision.promptHint} 위 지침에 맞춰 지금 학생이 먼저 보내는 메신저 말풍선만 JSON 형식으로 출력해.',
          ),
        ],
      ),
    );

    final bubbles = result.messages
        .map((bubble) => bubble.trim())
        .where((bubble) => bubble.isNotEmpty)
        .take(6)
        .toList(growable: false);
    if (bubbles.isEmpty) {
      throw StateError('The LLM returned no proactive message.');
    }
    final moodUpdate = result.moodUpdate;
    if (moodUpdate != null) {
      await _repository.updateStudentMood(
        decision.student.id,
        moodState: moodUpdate.state,
        moodNote: moodUpdate.note,
      );
    } else if (decision.kind == ProactiveTriggerKind.unreadFollowUp ||
        decision.kind == ProactiveTriggerKind.readNoReplyFollowUp) {
      if (decision.student.moodState == '평온' ||
          decision.student.moodState == '기쁨') {
        await _repository.updateStudentMood(
          decision.student.id,
          moodState: '서운함',
          moodNote: '선생님 답장이 오랫동안 없어서 조금 서운한 상태',
        );
      } else if (decision.student.moodState == '서운함') {
        await _repository.updateStudentMood(
          decision.student.id,
          moodState: '삐짐',
          moodNote: '선생님이 계속 답장을 안 해 줘서 삐진 상태',
        );
      }
    }
    final choices = result.choices
        .map((choice) => choice.trim())
        .where((choice) => choice.isNotEmpty)
        .take(2)
        .toList(growable: false);

    for (var index = 0; index < bubbles.length; index++) {
      final isFinal = index == bubbles.length - 1;
      await _repository.appendMessage(
        MessageDraft(
          studentId: decision.student.id,
          sender: MessageSender.student,
          content: bubbles[index],
          choicesJson: isFinal && choices.isNotEmpty
              ? jsonEncode(choices)
              : null,
          isRead: false,
        ),
      );
    }

    final event = ProactiveNotificationEvent(
      studentId: decision.student.id,
      studentName: decision.student.name,
      preview: formatMessagePreview(bubbles.first),
      notificationBody: bubbles.map(formatMessagePreview).join('\n'),
      kind: decision.kind,
      createdAtUtc: _utcClock.now().toUtc(),
    );
    onNotification?.call(event);
    return event;
  }
}
