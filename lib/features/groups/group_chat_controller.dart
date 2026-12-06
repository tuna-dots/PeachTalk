import 'dart:async';
import 'dart:io';
import 'dart:math';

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
import 'group_relationship_presets.dart';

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
    final remainder = idMatch.group(2)!.trim();
    for (final member in members) {
      if (member.id == id || member.name == id) {
        return GroupSpeakerBubble(
          student: member,
          content: remainder,
        );
      }
    }
    return GroupSpeakerBubble(student: members.first, content: remainder);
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
  final Random _random = Random();
  Timer? _autoChatterTimer;
  String? _openGroupId;
  int _consecutiveAutoBursts = 0;
  bool _autoChatterRunning = false;
  bool _backgroundAutoChatterCycleRunning = false;
  DateTime? _lastBackgroundAutoChatterAtUtc;

  @override
  GroupChatUiState build() {
    _store = ref.read(groupChatStoreProvider);
    _repository = ref.read(driftRepositoryProvider);
    _delayCalculator = ref.read(bubbleDelayCalculatorProvider);
    ref.onDispose(() => _autoChatterTimer?.cancel());
    return const GroupChatUiState();
  }

  Future<void> openRoom(String groupId) async {
    await loadStudentHonorifics();
    _cancelAutoChatterTimer();
    _openGroupId = groupId;
    _consecutiveAutoBursts = 0;
    ref.read(activeGroupChatIdProvider.notifier).setGroupId(groupId);
    await _store.markRoomRead(groupId);
    if (!ref.mounted) return;
    unawaited(
      ref
          .read(localNotificationServiceProvider)
          .cancelNotification('group:$groupId'),
    );
    final room = await _findRoom(groupId);
    if (room?.autoChatterEnabled ?? false) _scheduleAutoChatter(groupId);
  }

  void closeRoom(String groupId) {
    if (_openGroupId == groupId) {
      _openGroupId = null;
      _cancelAutoChatterTimer();
    }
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
    _cancelAutoChatterTimer();
    _consecutiveAutoBursts = 0;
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
    await loadStudentHonorifics();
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
      if (_openGroupId == groupId && latestRoom.autoChatterEnabled) {
        _scheduleAutoChatter(groupId);
      }
    } on Object catch (_) {
      if (ref.mounted) {
        _setError(groupId, '답장을 불러오지 못했습니다. 다시 시도해 주세요.');
      }
    } finally {
      if (ref.mounted) _setTyping(groupId, null);
    }
  }

  Future<void> setAutoChatterEnabled(String groupId, bool enabled) async {
    if (!enabled) _cancelAutoChatterTimer();
    await _store.setAutoChatterEnabled(groupId, enabled);
    if (enabled && _openGroupId == groupId) {
      _consecutiveAutoBursts = 0;
      _scheduleAutoChatter(groupId);
    }
  }

  Future<void> triggerAutonomousBanter(String groupId) async {
    if (_autoChatterRunning) return;
    await loadStudentHonorifics();
    final room = await _findRoom(groupId);
    if (room == null) return;
    final members = await _loadMembers(room.memberStudentIds);
    if (members.isEmpty) return;
    _autoChatterRunning = true;
    _setError(groupId, null);
    try {
      final teacher = await _repository.getTeacherProfile();
      final recent = (await _store.watchMessages(groupId).first)
          .reversed
          .take(24)
          .toList(growable: false)
          .reversed
          .toList(growable: false);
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
        includeFanon:
            ref.read(aiSettingsControllerProvider).value?.includeFanonMemes ??
            false,
        recent: recent,
        autonomous: true,
      );
      final result = await _generateWithRetry(
        ref.read(llmProviderProvider),
        payload,
        members.first,
      );
      final bubbles = result.messages
          .map((raw) => parseGroupSpeakerBubble(raw, members))
          .where((bubble) => bubble.content.isNotEmpty)
          .take(4)
          .toList(growable: false);
      await _appendStudentBubbles(groupId, room, bubbles);
    } on Object {
      if (ref.mounted) _setError(groupId, '자율 수다를 불러오지 못했습니다.');
    } finally {
      _autoChatterRunning = false;
      if (ref.mounted) _setTyping(groupId, null);
    }
  }

  Future<void> runBackgroundAutoChatterCycle({DateTime? nowUtc}) async {
    if (_backgroundAutoChatterCycleRunning || _autoChatterRunning) return;
    _backgroundAutoChatterCycleRunning = true;
    try {
      final currentUtc = (nowUtc ?? DateTime.now()).toUtc();
      final settings = ref.read(proactiveSettingsControllerProvider).value;
      if (settings == null) return;
      final teacher = await _repository.getTeacherProfile();
      if (settings.isQuietHour(
        currentUtc.toLocal(),
        teacherSharedNotes: teacher?.sharedNotes,
      )) {
        return;
      }
      if (!await ref.read(llmProviderProvider).isConfigured()) return;

      final lastBackground = _lastBackgroundAutoChatterAtUtc;
      if (lastBackground != null &&
          currentUtc.difference(lastBackground) < const Duration(minutes: 35)) {
        return;
      }

      final activeGroupId = ref.read(activeGroupChatIdProvider);
      final eligible = (await _store.watchRooms().first).where((room) {
        final lastMessageAtUtc = room.lastMessageAtUtc;
        if (!room.autoChatterEnabled ||
            lastMessageAtUtc == null ||
            (room.lastMessagePreview ?? '').trim().isEmpty ||
            activeGroupId == room.id ||
            state.typingLabelByGroupId.containsKey(room.id) ||
            room.unreadCount >= 6) {
          return false;
        }
        return currentUtc.difference(lastMessageAtUtc.toUtc()) >=
            _backgroundIntervalFor(room.id, currentUtc);
      }).toList(growable: false)
        ..sort((a, b) => a.lastMessageAtUtc!.compareTo(b.lastMessageAtUtc!));
      if (eligible.isEmpty) return;

      _lastBackgroundAutoChatterAtUtc = currentUtc;
      await triggerAutonomousBanter(eligible.first.id);
    } finally {
      _backgroundAutoChatterCycleRunning = false;
    }
  }

  Duration _backgroundIntervalFor(String roomId, DateTime nowUtc) {
    final local = nowUtc.toLocal();
    final dayBucket = '${local.year}-${local.month}-${local.day}';
    var hash = 0x811c9dc5;
    for (final codeUnit in '$roomId:$dayBucket'.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    final jitter = 0.75 + (hash / 0xffffffff) * 0.70;
    return Duration(minutes: (90 * jitter).round());
  }

  void _scheduleAutoChatter(String groupId) {
    _cancelAutoChatterTimer();
    if (Platform.environment.containsKey('FLUTTER_TEST') ||
        _openGroupId != groupId ||
        _consecutiveAutoBursts >= 2) {
      return;
    }
    _autoChatterTimer = Timer(
      Duration(seconds: 22 + _random.nextInt(19)),
      () async {
        if (_openGroupId != groupId) return;
        final room = await _findRoom(groupId);
        if (room == null || !room.autoChatterEnabled) return;
        await triggerAutonomousBanter(groupId);
        if (_openGroupId != groupId) return;
        _consecutiveAutoBursts++;
        _scheduleAutoChatter(groupId);
      },
    );
  }

  void _cancelAutoChatterTimer() {
    _autoChatterTimer?.cancel();
    _autoChatterTimer = null;
  }

  Future<void> _appendStudentBubbles(
    String groupId,
    GroupChatRoom room,
    List<GroupSpeakerBubble> bubbles,
  ) async {
    for (var index = 0; index < bubbles.length; index++) {
      if (!ref.mounted) return;
      final bubble = bubbles[index];
      _setTyping(groupId, '${bubble.student.name} 입력 중…');
      await Future<void>.delayed(_delayCalculator(bubble.content, index));
      if (!ref.mounted || _openGroupId != null && _openGroupId != groupId) {
        return;
      }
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
      final notificationsEnabled =
          ref.read(proactiveSettingsControllerProvider).value?.osNotificationsEnabled ??
          true;
      if (!isActive && notificationsEnabled && ref.mounted) {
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
          currentMemoryText: room.memoryText,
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
      final updatedRoomMemory = normalizeMemoryText(
        _deduplicateMemoryLines([
          ...room.memoryText.split(RegExp(r'\r?\n')),
          ...summary.split(RegExp(r'\r?\n')),
        ]).join('\n'),
      );
      await _store.updateRoomMemory(groupId, updatedRoomMemory);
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

  Future<void> saveGroupMemoryManually(
    String groupId,
    String memoryText,
  ) => _store.updateRoomMemory(groupId, normalizeMemoryText(memoryText));

  Future<void> saveGroupRelationshipNotes(String groupId, String notes) =>
      _store.updateRoomRelationshipNotes(groupId, notes.trim());

  void clearError(String groupId) => _setError(groupId, null);

  LlmPromptPayload _buildPayload({
    required GroupChatRoom room,
    required List<Student> members,
    required Map<String, String> memories,
    required String teacherName,
    required String sharedNotes,
    required bool includeFanon,
    required List<GroupChatMessage> recent,
    bool autonomous = false,
  }) {
    final storedRelationshipNotes = room.relationshipNotes.trim();
    final relationshipNotes = storedRelationshipNotes.isEmpty ||
            isOutdatedBuiltInRelationshipNotes(storedRelationshipNotes)
        ? buildDefaultRelationshipNotesForStudents(members)
        : storedRelationshipNotes;
    final profiles = members.map((student) {
      return '''
[학생]
이름: ${student.name}
학교: ${student.school}
동아리: ${student.club}
시스템 설정: ${student.systemPrompt}
말투: ${student.typingStyle}
현재 기억: ${memories[student.id] ?? ''}
기분: ${student.moodState} (${student.moodNote})
${includeFanon && student.fanonMemePrompt.trim().isNotEmpty ? '밈 설정: ${student.fanonMemePrompt}' : ''}''';
    }).join('\n');
    final elapsedSinceLast = recent.isEmpty ? Duration.zero : DateTime.now().toUtc().difference(recent.last.createdAtUtc);
    final shouldStartFreshTopic = elapsedSinceLast >= const Duration(minutes: 25);
    final autonomousInstruction = shouldStartFreshTopic
        ? '마지막 대화 후 꽤 시간이 흘렀으므로 직전 화제를 반복하지 말고, 현재 시간대·동아리 일상·간식·임무·소소한 해프닝 등 완전히 새로운 일상 화제를 꺼내서 멤버들끼리 서로 이름 부르며 2~4마디 떠들어. 전원 출석부 금지!'
        : '선생님이 잠시 조용한 틈에 단톡방 멤버들끼리 자연스럽게 잡담해. 같은 화제나 농담을 질질 끌며 반복하지 말고, 직전 이야기가 일단락됐거나 여러 턴 이어졌다면 자연스럽게 새 일상 화제로 넘어가 멤버들끼리 2~4마디 떠들어. 전원 출석부 금지!';
    return LlmPromptPayload(
      systemPrompt: '''
너는 "${room.title}" 단체 채팅의 여러 학생을 동시에 연기한다. 동아리 표시는 "${room.clubLabel}"이다.
$profiles

[이 단톡방의 자체 기억 메모]
${room.memoryText}

[서로 부르는 호칭 · 관계 지침]
$relationshipNotes
학생들끼리 부르는 호칭, 반말/존댓말, 선후배 관계는 블루 아카이브 공식 설정과 위 호칭·관계 지침을 최우선으로 철저히 지켜!
각 멤버는 프로필에 지정된 고유한 어미와 말투를 유지하고, 장난스럽거나 차분한 반말을 모두 거친 "~냐?" 말투로 획일화하지 마.
한 주제나 같은 농담·결론에 계속 매몰되어 반복하지 마! 이전 화제가 충분히 오갔으면 동아리 일상, 간식, 현재 시간대, 엉뚱한 딴지나 소소한 해프닝으로 자연스럽게 화제를 전환해.

${autonomous ? autonomousInstruction : '선생님이 말하면 정말 관심 있거나 반응할 법한 1~3명만 답한다. 조용하거나 내성적인 학생은 직접 지목되거나 자극받지 않는 한 침묵한다. 선생님이 @이름 또는 이름으로 부르면 그 학생이 먼저 답하고, 관련 있을 때만 다른 0~2명이 자연스럽게 끼어든다.'}
절대 참여자 전원이 돌아가며 한 마디씩 출석부처럼 대답하지 마!
멤버는 바로 앞 말풍선의 다른 멤버에게 직접 장난치고, 티격태격하고, 동의하거나 오해할 수 있다. 흐름이 살아나면 활발한 캐릭터 한 명이 짧은 말풍선을 연달아 2개 보낼 수 있다. 티키타카는 총 2~5개 말풍선, 단순한 인사는 1~2개만 쓴다.
캐릭터 밖의 AI·정책 설명은 하지 말고, 답할 수 없는 요청은 각 학생의 성격과 말투로 짧게 경계를 세워 거절한다.
반드시 JSON messages 배열의 모든 항목을 "[<학생 이름>] <대사>" 형식으로 시작한다. 예: "[${members.first.name}] 안녕하세요!" (위 학생 목록의 이름만 쓰고, 절대로 [id:...]나 영문 UUID를 쓰지 마.)
''',
      typingStyle: '각 말풍선은 짧고 모바일 메신저답게 작성한다.',
      teacherDisplayName: teacherName,
      sharedNotes: sharedNotes,
      memoryText: members
          .map((student) => '[${student.name}의 1:1 기억] ${memories[student.id] ?? ''}')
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
  ) => (() async {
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
  })().timeout(const Duration(seconds: 110));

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
