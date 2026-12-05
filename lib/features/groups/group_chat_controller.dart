import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/memory_constants.dart';
import '../../data/llm/in_character_refusal.dart';
import '../../data/llm/llm_provider.dart';
import '../../data/llm/prompt_assembler.dart';
import '../../data/llm/providers/byok_llm_provider.dart';
import '../../data/local/app_database.dart';
import '../../data/local/drift_repository.dart';
import '../../data/local/group_chat_store.dart';
import '../../data/local/local_providers.dart';
import '../../data/local/models/local_models.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_providers.dart';
import '../chat/sticker_catalog.dart';
import '../proactive/proactive_providers.dart';
import '../settings/settings_providers.dart';
import 'group_chat_providers.dart';

final class GroupSpeakerBubble {
  const GroupSpeakerBubble({required this.student, required this.content});

  final Student student;
  final String content;
}

GroupSpeakerBubble parseGroupSpeakerBubble(
  String raw,
  List<Student> members,
) {
  if (members.isEmpty) throw ArgumentError.value(members, 'members');
  final text = raw.trim();
  final idMatch = RegExp(r'^\[id:([^\]]+)\]\s*(.*)$', dotAll: true).firstMatch(text);
  if (idMatch != null) {
    final id = idMatch.group(1)!.trim();
    for (final member in members) {
      if (member.id == id) {
        return GroupSpeakerBubble(
          student: member,
          content: idMatch.group(2)!.trim(),
        );
      }
    }
  }
  for (final member in members) {
    final escapedName = RegExp.escape(member.name);
    final match = RegExp(
      '^(?:\\[$escapedName\\]|$escapedName\\s*:)\\s*(.*)\$',
      dotAll: true,
    ).firstMatch(text);
    if (match != null) {
      return GroupSpeakerBubble(
        student: member,
        content: match.group(1)!.trim(),
      );
    }
  }
  return GroupSpeakerBubble(student: members.first, content: text);
}

String effectiveNotificationBody(String content) =>
    formatMessagePreview(content).trim();

final class GroupChatUiState {
  const GroupChatUiState({
    this.typingLabelByGroupId = const {},
    this.errorByGroupId = const {},
    this.syncingMemoryGroupIds = const {},
  });

  final Map<String, String> typingLabelByGroupId;
  final Map<String, String> errorByGroupId;
  final Set<String> syncingMemoryGroupIds;

  GroupChatUiState copyWith({
    Map<String, String>? typingLabelByGroupId,
    Map<String, String>? errorByGroupId,
    Set<String>? syncingMemoryGroupIds,
  }) => GroupChatUiState(
    typingLabelByGroupId:
        typingLabelByGroupId ?? this.typingLabelByGroupId,
    errorByGroupId: errorByGroupId ?? this.errorByGroupId,
    syncingMemoryGroupIds:
        syncingMemoryGroupIds ?? this.syncingMemoryGroupIds,
  );
}

final class GroupChatController extends Notifier<GroupChatUiState> {
  late final GroupChatStore _store;
  late final DriftRepository _repository;
  late final BubbleDelayCalculator _delayCalculator;
  final Set<String> _syncingGroupIds = {};

  @override
  GroupChatUiState build() {
    _store = ref.read(groupChatStoreProvider);
    _repository = ref.read(driftRepositoryProvider);
    _delayCalculator = ref.read(bubbleDelayCalculatorProvider);
    return const GroupChatUiState();
  }

  Future<void> openRoom(String groupId) async {
    ref.read(activeGroupChatIdProvider.notifier).setGroupId(groupId);
    await _store.markRoomRead(groupId);
    if (!ref.mounted) return;
    unawaited(
      ref
          .read(localNotificationServiceProvider)
          .cancelNotification('group:$groupId'),
    );
  }

  void closeRoom(String groupId) {
    if (ref.read(activeGroupChatIdProvider) == groupId) {
      ref.read(activeGroupChatIdProvider.notifier).setGroupId(null);
    }
    unawaited(_syncOnCloseIfNeeded(groupId));
  }

  Future<void> _syncOnCloseIfNeeded(String groupId) async {
    final room = await _findRoom(groupId);
    if (room == null) return;
    final messages = await _store.watchMessages(groupId).first;
    if (messages.length - room.lastMemorySyncMessageCount >= 2) {
      unawaited(syncGroupMemoryToMembers(groupId));
    }
  }

  Future<void> sendTeacherMessage(String groupId, String rawText) async {
    await _sendTeacherMessage(groupId, rawText, appendTeacher: true);
  }

  Future<void> retryLastReply(String groupId) async {
    final messages = await _store.watchMessages(groupId).first;
    final teacherMessages = messages.where((message) => message.sender == 'teacher');
    if (teacherMessages.isEmpty) return;
    await _sendTeacherMessage(
      groupId,
      teacherMessages.last.content,
      appendTeacher: false,
    );
  }

  Future<void> _sendTeacherMessage(
    String groupId,
    String rawText, {
    required bool appendTeacher,
  }) async {
    final text = rawText.trim();
    if (text.isEmpty) return;
    final room = await _findRoom(groupId);
    if (room == null) throw StateError('Group room not found: $groupId');
    final teacher = await _repository.getTeacherProfile();
    if (appendTeacher) {
      await _store.appendMessage(
        GroupChatMessage(
          id: const Uuid().v4(),
          groupId: groupId,
          sender: 'teacher',
          senderName: teacher?.displayName ?? '선생님',
          content: text,
          createdAtUtc: DateTime.now().toUtc(),
        ),
      );
    }
    _setError(groupId, null);
    try {
      final members = await _loadMembers(room.memberStudentIds);
      if (members.isEmpty) throw StateError('Group room has no active members.');
      final orderedMembers = _relevantMembersFirst(text, members);
      final recent = (await _store.watchMessages(groupId).first)
          .reversed
          .take(24)
          .toList(growable: false)
          .reversed
          .toList(growable: false);
      final includeFanon =
          ref.read(aiSettingsControllerProvider).value?.includeFanonMemes ??
          false;
      final memories = <String, String>{};
      for (final member in members) {
        memories[member.id] =
            (await _repository.watchStudentMemory(member.id).first)
                ?.memoryText ??
            '';
      }
      if (!ref.mounted) return;
      final payload = _buildPayload(
        room: room,
        members: members,
        memories: memories,
        teacherName: teacher?.displayName ?? '선생님',
        sharedNotes: teacher?.sharedNotes ?? '',
        includeFanon: includeFanon,
        recent: recent,
      );
      final result = await _generateWithRetry(
        ref.read(llmProviderProvider),
        payload,
        orderedMembers.first,
      );
      if (!ref.mounted) return;
      final bubbles = result.messages
          .map((raw) => parseGroupSpeakerBubble(raw, orderedMembers))
          .where((bubble) => bubble.content.isNotEmpty)
          .toList(growable: false);
      for (var index = 0; index < bubbles.length; index++) {
        final bubble = bubbles[index];
        _setTyping(groupId, '${bubble.student.name} 입력 중…');
        await Future<void>.delayed(
          _delayCalculator(bubble.content, index),
        );
        if (!ref.mounted) return;
        final isActive = ref.read(activeGroupChatIdProvider) == groupId;
        await _store.appendMessage(
          GroupChatMessage(
            id: const Uuid().v4(),
            groupId: groupId,
            sender: 'student',
            senderStudentId: bubble.student.id,
            senderName: bubble.student.name,
            content: bubble.content,
            createdAtUtc: DateTime.now().toUtc(),
          ),
          incrementUnread: !isActive,
        );
        if (!isActive && ref.mounted) {
          unawaited(
            ref.read(localNotificationServiceProvider).showMessageNotification(
              title: room.title,
              body:
                  '${bubble.student.name}: ${effectiveNotificationBody(bubble.content)}',
              studentId: 'group:$groupId',
            ),
          );
        }
      }
      final messages = await _store.watchMessages(groupId).first;
      final latestRoom = await _findRoom(groupId) ?? room;
      if (messages.length - latestRoom.lastMemorySyncMessageCount >= 6) {
        unawaited(syncGroupMemoryToMembers(groupId));
      }
    } on Object catch (_) {
      if (ref.mounted) {
        _setError(groupId, '답장을 불러오지 못했습니다. 다시 시도해 주세요.');
      }
    } finally {
      if (ref.mounted) _setTyping(groupId, null);
    }
  }

  Future<void> syncGroupMemoryToMembers(String groupId) async {
    if (!_syncingGroupIds.add(groupId)) return;
    state = state.copyWith(syncingMemoryGroupIds: {..._syncingGroupIds});
    try {
      final room = await _findRoom(groupId);
      if (room == null) return;
      final messages = await _store.watchMessages(groupId).first;
      final start = room.lastMemorySyncMessageCount.clamp(0, messages.length);
      final unsynced = messages.skip(start).toList(growable: false);
      if (unsynced.isEmpty) return;
      final summary = await ref.read(llmProviderProvider).summarizeMemory(
        MemorySummaryRequest(
          currentMemoryText: '',
          unsummarizedMessages: unsynced
              .map(
                (message) => LlmPromptMessage(
                  sender: message.sender,
                  content:
                      '[${message.senderName}] ${formatMessageForLlm(message.content)}',
                ),
              )
              .toList(growable: false),
        ),
      );
      final groupLines = summary
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim().replaceFirst(RegExp(r'^[-•]\s*'), ''))
          .where((line) => line.isNotEmpty)
          .take(2)
          .map((line) => '- [단톡: ${room.title}] $line')
          .toList(growable: false);
      if (groupLines.isEmpty) return;
      for (final studentId in room.memberStudentIds) {
        final existing =
            (await _repository.watchStudentMemory(studentId).first)
                ?.memoryText ??
            '';
        final combined = _deduplicateMemoryLines(
          [...existing.split(RegExp(r'\r?\n')), ...groupLines],
        );
        await _repository.updateStudentMemory(
          studentId: studentId,
          memoryText: normalizeMemoryText(combined.join('\n')),
        );
      }
      await _store.updateMemorySyncCount(groupId, messages.length);
    } finally {
      _syncingGroupIds.remove(groupId);
      if (ref.mounted) {
        state = state.copyWith(syncingMemoryGroupIds: {..._syncingGroupIds});
      }
    }
  }

  void clearError(String groupId) => _setError(groupId, null);

  LlmPromptPayload _buildPayload({
    required GroupChatRoom room,
    required List<Student> members,
    required Map<String, String> memories,
    required String teacherName,
    required String sharedNotes,
    required bool includeFanon,
    required List<GroupChatMessage> recent,
  }) {
    final profiles = members.map((student) {
      return '''
[학생]
id: ${student.id}
이름: ${student.name}
학교: ${student.school}
동아리: ${student.club}
시스템 설정: ${student.systemPrompt}
말투: ${student.typingStyle}
현재 기억: ${memories[student.id] ?? ''}
기분: ${student.moodState} (${student.moodNote})
${includeFanon && student.fanonMemePrompt.trim().isNotEmpty ? '밈 설정: ${student.fanonMemePrompt}' : ''}''';
    }).join('\n');
    return LlmPromptPayload(
      systemPrompt: '''
너는 "${room.title}" 단체 채팅의 여러 학생을 동시에 연기한다. 동아리 표시는 "${room.clubLabel}"이다.
$profiles

가장 관련 있는 화자 1~4명을 골라 자연스럽게 답한다. 선생님이 이름 또는 @이름으로 부른 학생은 반드시 말해야 한다.
동아리 친구끼리 서로의 말에 반응하고 장난도 치는 활기찬 티키타카를 권장한다.
캐릭터 밖의 AI·정책 설명은 하지 말고, 답할 수 없는 요청은 각 학생의 성격과 말투로 짧게 경계를 세워 거절한다.
반드시 JSON messages 배열의 모든 항목을 "[id:<studentId>] <대사>" 형식으로 시작한다. id는 위 학생 목록의 값만 쓴다.
''',
      typingStyle: '각 말풍선은 짧고 모바일 메신저답게 작성한다.',
      teacherDisplayName: teacherName,
      sharedNotes: sharedNotes,
      memoryText: members
          .map((student) => '[${student.name}] ${memories[student.id] ?? ''}')
          .join('\n'),
      recentMessages: recent
          .map(
            (message) => LlmPromptMessage(
              sender: message.sender,
              content:
                  '[${message.senderName}] ${formatMessageForLlm(message.content)}',
            ),
          )
          .toList(growable: false),
      moodState: members.map((student) => '${student.name}:${student.moodState}').join(', '),
      moodNote: members.map((student) => '${student.name}:${student.moodNote}').join(', '),
      currentContextHint: buildCurrentTimeContextHint(
        DateTime.now(),
        lastMessageLocal: recent.isEmpty
            ? null
            : recent.last.createdAtUtc.toLocal(),
      ),
    );
  }

  Future<LlmReplyResult> _generateWithRetry(
    LlmProvider provider,
    LlmPromptPayload payload,
    Student refusalSpeaker,
  ) async {
    try {
      late LlmReplyResult result;
      try {
        result = await provider.generateReply(payload);
      } on Object catch (error) {
        if (!isTransientLlmNetworkError(error)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 350));
        result = await provider.generateReply(payload);
      }
      if (result.messages.any(isRoboticAiRefusalText)) {
        return _tagRefusal(buildInCharacterChatRefusal(refusalSpeaker), refusalSpeaker);
      }
      return result;
    } on Object catch (error) {
      if (isSafetyBlockError(error)) {
        return _tagRefusal(buildInCharacterChatRefusal(refusalSpeaker), refusalSpeaker);
      }
      rethrow;
    }
  }

  LlmReplyResult _tagRefusal(LlmReplyResult result, Student student) =>
      LlmReplyResult(
        messages: result.messages
            .map((message) => '[id:${student.id}] $message')
            .toList(growable: false),
      );

  Future<GroupChatRoom?> _findRoom(String groupId) async {
    final rooms = await _store.watchRooms().first;
    for (final room in rooms) {
      if (room.id == groupId) return room;
    }
    return null;
  }

  Future<List<Student>> _loadMembers(List<String> ids) async {
    final members = <Student>[];
    for (final id in ids) {
      final student = await _repository.watchStudent(id).first;
      if (student != null) members.add(student);
    }
    return members;
  }

  List<Student> _relevantMembersFirst(String teacherText, List<Student> members) {
    final mentioned = <Student>[];
    final others = <Student>[];
    for (final member in members) {
      (teacherText.contains(member.name) || teacherText.contains('@${member.name}'))
          ? mentioned.add(member)
          : others.add(member);
    }
    return [...mentioned, ...others];
  }

  List<String> _deduplicateMemoryLines(Iterable<String> lines) {
    final seen = <String>{};
    final result = <String>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isNotEmpty && seen.add(line)) result.add(line);
    }
    return result.reversed.take(maxMemoryLines).toList().reversed.toList();
  }

  void _setTyping(String groupId, String? label) {
    if (!ref.mounted) return;
    final labels = {...state.typingLabelByGroupId};
    label == null ? labels.remove(groupId) : labels[groupId] = label;
    state = state.copyWith(typingLabelByGroupId: labels);
  }

  void _setError(String groupId, String? message) {
    if (!ref.mounted) return;
    final errors = {...state.errorByGroupId};
    message == null ? errors.remove(groupId) : errors[groupId] = message;
    state = state.copyWith(errorByGroupId: errors);
  }
}
