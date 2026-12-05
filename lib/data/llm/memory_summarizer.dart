import 'dart:async';

import '../../core/constants/memory_constants.dart';
import '../local/drift_repository.dart';
import '../local/models/local_models.dart';
import 'llm_provider.dart';

class MemorySummarizer {
  MemorySummarizer({
    required this.repository,
    required this.llmProviderReader,
    this.turnThreshold = memorySummaryTurnThreshold,
    this.idleDuration = const Duration(
      minutes: memorySummaryIdleMinutes,
    ),
    this.minIdleMessages = 4,
  });

  final DriftRepository repository;
  final LlmProvider Function() llmProviderReader;
  final int turnThreshold;
  final Duration idleDuration;
  final int minIdleMessages;

  final Set<String> _inFlight = {};
  final Map<String, Timer> _idleTimers = {};

  Future<bool> summarizeVoiceTurns(
    String studentId,
    List<LlmPromptMessage> turns,
  ) async {
    if (turns.isEmpty || _inFlight.contains(studentId)) return false;
    _inFlight.add(studentId);
    try {
      final provider = llmProviderReader();
      if (!await provider.isConfigured()) return false;
      final memory = await repository.watchStudentMemory(studentId).first;
      final result = await provider.summarizeMemory(
        MemorySummaryRequest(
          currentMemoryText: memory?.memoryText ?? '',
          unsummarizedMessages: turns,
        ),
      );
      await repository.updateStudentMemory(
        studentId: studentId,
        memoryText: normalizeMemoryText(result),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      _inFlight.remove(studentId);
    }
  }

  Future<bool> summarizeIfDue(
    String studentId, {
    bool isIdleTrigger = false,
  }) async {
    if (_inFlight.contains(studentId)) return false;
    _inFlight.add(studentId);

    try {
      final memory = await repository.watchStudentMemory(studentId).first;
      final messages = await repository.watchMessages(studentId).first;
      final lastSummarizedId = memory?.lastSummarizedMessageId;
      final lastSummarizedIndex = lastSummarizedId == null
          ? -1
          : messages.indexWhere((message) => message.id == lastSummarizedId);
      final unsummarized = lastSummarizedIndex < 0
          ? messages
          : messages.sublist(lastSummarizedIndex + 1);

      if (unsummarized.isEmpty) return false;
      if (isIdleTrigger) {
        if (unsummarized.length < minIdleMessages) return false;
      } else {
        final teacherTurns = unsummarized
            .where((message) => message.sender == 'teacher')
            .length;
        if (teacherTurns < turnThreshold) return false;
      }

      final provider = llmProviderReader();
      if (!await provider.isConfigured()) return false;

      final result = await provider.summarizeMemory(
        MemorySummaryRequest(
          currentMemoryText: memory?.memoryText ?? '',
          unsummarizedMessages: unsummarized
              .map(
                (message) => LlmPromptMessage(
                  sender: message.sender,
                  content: message.content,
                ),
              )
              .toList(growable: false),
        ),
      );
      final normalized = normalizeMemoryText(result);
      await repository.upsertStudentMemory(
        studentId: studentId,
        memoryText: normalized,
        lastSummarizedMessageId: unsummarized.last.id,
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      _inFlight.remove(studentId);
    }
  }

  void scheduleIdleCheck(String studentId) {
    _idleTimers.remove(studentId)?.cancel();
    _idleTimers[studentId] = Timer(idleDuration, () {
      _idleTimers.remove(studentId);
      unawaited(summarizeIfDue(studentId, isIdleTrigger: true));
    });
  }

  void dispose() {
    for (final timer in _idleTimers.values) {
      timer.cancel();
    }
    _idleTimers.clear();
  }
}
