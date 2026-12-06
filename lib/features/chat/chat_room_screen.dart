import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/peachtalk_theme.dart';
import '../../core/platform/desktop_window_service.dart';
import '../../data/local/app_database.dart';
import '../../data/local/local_providers.dart';
import '../../data/sync/sync_providers.dart';
import '../students/student_profile_sheet.dart';
import '../students/widgets/student_avatar.dart';
import '../settings/settings_providers.dart';
import 'chat_controller.dart';
import 'chat_providers.dart';
import 'sticker_catalog.dart';
import '../voice/voice_call_screen.dart';
import '../voice/voice_feature_flag.dart';
import '../voice/voice_providers.dart';

class ChatRoomScreen extends ConsumerStatefulWidget {
  const ChatRoomScreen({
    super.key,
    required this.studentId,
    this.embedded = false,
    this.standaloneWindow = false,
    this.temporarySessionId,
    this.onCloseTemporarySession,
  });

  final String studentId;
  final bool embedded;
  final bool standaloneWindow;
  final String? temporarySessionId;
  final VoidCallback? onCloseTemporarySession;

  bool get isTemporary => temporarySessionId != null;

  @override
  ConsumerState<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends ConsumerState<ChatRoomScreen> {
  final TextEditingController _textController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  late final ChatController _chatController;
  int _lastMessageCount = 0;
  bool _wasTyping = false;
  int _lastChoiceCount = 0;
  String? _lastSpokenMessageId;
  bool _wasAutoVoiceEnabled = false;

  @override
  void initState() {
    super.initState();
    _chatController = ref.read(chatControllerProvider.notifier);
    if (!widget.isTemporary) {
      _scheduleOpenRoom(widget.studentId);
    }
  }

  @override
  void didUpdateWidget(covariant ChatRoomScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.studentId != widget.studentId ||
        oldWidget.temporarySessionId != widget.temporarySessionId) {
      if (!widget.isTemporary && !oldWidget.isTemporary) {
        _chatController.closeRoom(oldWidget.studentId);
      }
      _lastMessageCount = 0;
      _wasTyping = false;
      _lastChoiceCount = 0;
      if (!widget.isTemporary) {
        _scheduleOpenRoom(widget.studentId);
      }
    }
  }

  void _scheduleOpenRoom(String studentId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chatController.openRoom(studentId);
    });
  }

  @override
  void dispose() {
    if (!widget.isTemporary) {
      _chatController.closeRoom(widget.studentId);
    }
    _textController.dispose();
    _inputFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
      Future<void>.delayed(const Duration(milliseconds: 60), () {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
        );
      });
    });
  }

  void _submitText() {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _textController.clear();
    _sendContent(text);
  }

  void _sendContent(String content) {
    if (isVoiceCallAvailable) {
      unawaited(ref.read(chatAutoVoicePlayerProvider).stop());
    }
    if (widget.isTemporary) {
      ref
          .read(chatControllerProvider.notifier)
          .sendTemporaryMessage(widget.temporarySessionId!, content);
    } else {
      ref
          .read(chatControllerProvider.notifier)
          .sendTeacherMessage(widget.studentId, content);
    }
  }

  Future<void> _showMessageActions(Message message) async {
    final action = await showModalBottomSheet<_MessageAction>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (message.sender == 'teacher')
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('내 메시지 수정'),
                onTap: () => Navigator.pop(sheetContext, _MessageAction.edit),
              ),
            ListTile(
              leading: const Icon(Icons.history_rounded),
              title: const Text('이 시점으로 대화 되돌리기'),
              onTap: () => Navigator.pop(sheetContext, _MessageAction.rewind),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _MessageAction.edit:
        await _showEditMessageDialog(message);
        return;
      case _MessageAction.rewind:
        await _showRewindDialog(message);
        return;
      case null:
        return;
    }
  }

  Future<void> _showEditMessageDialog(Message message) async {
    final controller = TextEditingController(text: message.content);
    var regenerateReply = true;
    final shouldSave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('내 메시지 수정'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                minLines: 3,
                maxLines: 8,
                decoration: const InputDecoration(
                  labelText: '메시지 내용',
                  alignLabelWithHint: true,
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: regenerateReply,
                title: const Text('수정 후 이 시점부터 다시 답장 받기'),
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (value) =>
                    setDialogState(() => regenerateReply = value ?? true),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('취소'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('저장'),
            ),
          ],
        ),
      ),
    );
    final newText = controller.text;
    controller.dispose();
    if (shouldSave != true || newText.trim().isEmpty || !mounted) return;
    await ref
        .read(chatControllerProvider.notifier)
        .editTeacherMessage(
          studentId: widget.studentId,
          messageId: message.id,
          newContent: newText,
          regenerateReply: regenerateReply,
        );
  }

  Future<void> _showRewindDialog(Message message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('대화 되돌리기'),
        content: const Text(
          '선택한 메시지 이후의 대화를 모두 삭제하고 이 시점으로 돌아갈까요? 삭제된 대화는 되돌릴 수 없습니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('취소'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('되돌리기'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref
        .read(chatControllerProvider.notifier)
        .rewindToMessage(
          studentId: widget.studentId,
          targetMessageId: message.id,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('선택한 시점으로 대화를 되돌렸습니다.')));
  }

  Widget _buildMessageList(
    List<Message> items, {
    required bool isTyping,
    required String studentName,
    required String studentAvatarPath,
    required bool temporaryMode,
  }) {
    if (items.isEmpty && !isTyping) {
      return Center(
        child: Text(
          temporaryMode
              ? '임시 채팅 (시크릿)입니다.\n대화 내용과 기억, 감정 상태가 전혀 저장되지 않습니다.'
              : '$studentName에게 첫 인사를 건네 보세요.',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: PeachTalkColors.textSecondary,
            fontSize: 14,
            height: 1.5,
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
      itemCount: items.length + (isTyping ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == items.length) {
          return _TypingBubbleRow(
            studentName: studentName,
            avatarPath: studentAvatarPath,
            onTapAvatar: () =>
                showStudentProfileSheet(context, widget.studentId),
          );
        }

        final message = items[index];
        final prev = index > 0 ? items[index - 1] : null;
        final next = index + 1 < items.length ? items[index + 1] : null;
        final localCreated = message.createdAt.toLocal();
        final showDateDivider =
            prev == null ||
            !_isSameLocalDay(prev.createdAt.toLocal(), localCreated);
        final isFirstInSenderGroup =
            showDateDivider ||
            prev.sender != message.sender ||
            localCreated.difference(prev.createdAt.toLocal()).inMinutes >= 5;
        final isLastInTimeGroup =
            next == null ||
            next.sender != message.sender ||
            !_isSameLocalMinute(localCreated, next.createdAt.toLocal());

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showDateDivider) _DateSeparatorPill(date: localCreated),
            _AnimatedBubbleEntrance(
              key: ValueKey(message.id),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onLongPress: isTyping || temporaryMode
                    ? null
                    : () => _showMessageActions(message),
                onSecondaryTapUp: isTyping || temporaryMode
                    ? null
                    : (_) => _showMessageActions(message),
                child: _ChatMessageRow(
                  message: message,
                  studentName: studentName,
                  avatarPath: studentAvatarPath,
                  isFirstInGroup: isFirstInSenderGroup,
                  showTimestamp: isLastInTimeGroup,
                  onTapAvatar: () =>
                      showStudentProfileSheet(context, widget.studentId),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final studentAsync = ref.watch(studentDetailProvider(widget.studentId));
    final messagesAsync = ref.watch(studentMessagesProvider(widget.studentId));
    final chatState = ref.watch(chatControllerProvider);
    final showQuickReplyChoices =
        ref.watch(aiSettingsControllerProvider).value?.showQuickReplyChoices ??
        true;

    final student = studentAsync.value;
    final studentName = student?.name ?? '학생';
    final studentAvatarPath = student?.avatarPath ?? '';
    final studentStatus = student?.statusMessage ?? '';
    final temporarySession = widget.isTemporary
        ? chatState.temporarySessionById(widget.temporarySessionId!)
        : null;
    final isTyping = widget.isTemporary
        ? chatState.isTempSessionTyping(widget.temporarySessionId!)
        : chatState.typingStudentIds.contains(widget.studentId);
    final errorMessage = widget.isTemporary
        ? chatState.tempSessionError(widget.temporarySessionId!)
        : chatState.errorByStudentId[widget.studentId];

    final messages = widget.isTemporary
        ? temporarySession?.messages ?? const <Message>[]
        : messagesAsync.value ?? const <Message>[];
    final hasVoiceModule = isVoiceCallAvailable &&
        !widget.isTemporary &&
        (ref.watch(dotsVoiceDiscoveryProvider).value?.hasVoicePacks ?? false);
    final autoVoiceEnabled = isVoiceCallAvailable &&
        !widget.isTemporary &&
        ref.watch(chatAutoVoiceStudentIdsProvider).contains(widget.studentId);
    final latestStudentMessage = messages.reversed
        .where((message) => message.sender == 'student')
        .firstOrNull;
    if (autoVoiceEnabled && !_wasAutoVoiceEnabled) {
      _lastSpokenMessageId = latestStudentMessage?.id;
    } else if (autoVoiceEnabled &&
        student != null &&
        latestStudentMessage != null &&
        latestStudentMessage.id != _lastSpokenMessageId) {
      _lastSpokenMessageId = latestStudentMessage.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !ref.read(chatAutoVoiceStudentIdsProvider).contains(student.id)) {
          return;
        }
        unawaited(
          ref
              .read(chatAutoVoicePlayerProvider)
              .speakReply(student, latestStudentMessage.content),
        );
      });
    }
    _wasAutoVoiceEnabled = autoVoiceEnabled;
    final activeChoices =
        (showQuickReplyChoices &&
            !isTyping &&
            messages.isNotEmpty &&
            messages.last.sender == 'student')
        ? decodeChoicesJson(messages.last.choicesJson)
        : const <String>[];
    if (messages.length != _lastMessageCount ||
        isTyping != _wasTyping ||
        activeChoices.length != _lastChoiceCount) {
      _lastMessageCount = messages.length;
      _wasTyping = isTyping;
      _lastChoiceCount = activeChoices.length;
      _scrollToBottom();
    }

    final content = Column(
      children: [
        if (widget.embedded)
          _EmbeddedRoomHeader(
            name: studentName,
            statusMessage: studentStatus,
            avatarPath: studentAvatarPath,
            onTapProfile: () =>
                showStudentProfileSheet(context, widget.studentId),
          ),
        if (widget.isTemporary)
          Container(
            width: double.infinity,
            color: const Color(0xFFF3EEFF),
            padding: const EdgeInsets.only(left: 14, right: 6),
            child: Row(
              children: [
                const Icon(
                  Icons.visibility_off_rounded,
                  size: 16,
                  color: Color(0xFF6554C0),
                ),
                const SizedBox(width: 7),
                const Expanded(
                  child: Text(
                    '임시 채팅 (시크릿) · 대화·기억·감정에 남지 않습니다.',
                    style: TextStyle(
                      color: Color(0xFF4F4690),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      _chatController.clearTemporarySessionMessages(
                        widget.temporarySessionId!,
                      ),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('비우기'),
                ),
                TextButton(
                  onPressed: () {
                    _chatController.closeTemporarySession(
                      widget.temporarySessionId!,
                    );
                    widget.onCloseTemporarySession?.call();
                    if (!widget.embedded &&
                        widget.onCloseTemporarySession == null) {
                      Navigator.of(context).maybePop();
                    }
                  },
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('닫기'),
                ),
              ],
            ),
          ),
        if (errorMessage != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: PeachTalkColors.unreadRed.withValues(alpha: 0.1),
            child: Text(
              errorMessage,
              style: const TextStyle(
                fontSize: 12.5,
                color: PeachTalkColors.unreadRed,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        Expanded(
          child: widget.isTemporary
              ? _buildMessageList(
                  messages,
                  isTyping: isTyping,
                  studentName: studentName,
                  studentAvatarPath: studentAvatarPath,
                  temporaryMode: true,
                )
              : messagesAsync.when(
                  loading: () => const Center(
                    child: CircularProgressIndicator(
                      color: PeachTalkColors.pinkPrimary,
                    ),
                  ),
                  error: (_, _) => const Center(
                    child: Text(
                      '대화 내역을 불러오지 못했습니다.',
                      style: TextStyle(color: PeachTalkColors.textSecondary),
                    ),
                  ),
                  data: (items) => _buildMessageList(
                    items,
                    isTyping: isTyping,
                    studentName: studentName,
                    studentAvatarPath: studentAvatarPath,
                    temporaryMode: false,
                  ),
                ),
        ),
        _BottomInputDock(
          choices: activeChoices,
          isTyping: isTyping,
          controller: _textController,
          focusNode: _inputFocusNode,
          onSelectChoice: (choice) {
            if (isVoiceCallAvailable) {
              unawaited(ref.read(chatAutoVoicePlayerProvider).stop());
            }
            if (widget.isTemporary) {
              ref
                  .read(chatControllerProvider.notifier)
                  .sendTemporaryMessage(widget.temporarySessionId!, choice);
            } else {
              ref
                  .read(chatControllerProvider.notifier)
                  .sendTeacherMessage(widget.studentId, choice);
            }
          },
          onSubmitText: _submitText,
          onSendSticker: (sticker) => _sendContent(
            stickerWireText(sticker.id),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return ColoredBox(color: PeachTalkColors.chatCanvas, child: content);
    }

    return Scaffold(
      backgroundColor: PeachTalkColors.chatCanvas,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.standaloneWindow,
        backgroundColor: PeachTalkColors.pinkPrimary,
        foregroundColor: Colors.white,
        elevation: 0,
        titleSpacing: 0,
        title: InkWell(
          onTap: () => showStudentProfileSheet(context, widget.studentId),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            child: Row(
              children: [
                StudentAvatar(
                  name: studentName,
                  avatarPath: studentAvatarPath,
                  radius: 18,
                  showRing: true,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              studentName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          if (!widget.isTemporary &&
                              student != null &&
                              student.moodState.trim().isNotEmpty &&
                              student.moodState != '평온') ...[
                            const SizedBox(width: 6),
                            _MoodChip(mood: student.moodState.trim()),
                          ],
                        ],
                      ),
                      if (widget.isTemporary)
                        Container(
                          margin: const EdgeInsets.only(top: 2),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE9E1FF),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text(
                            '임시 채팅 (시크릿)',
                            style: TextStyle(
                              color: Color(0xFF56439A),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        )
                      else if (studentStatus.trim().isNotEmpty)
                        Text(
                          studentStatus,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (isVoiceCallAvailable && !widget.isTemporary && student != null) ...[
            IconButton(
              tooltip: hasVoiceModule
                  ? (autoVoiceEnabled ? '자동 음성 끄기' : '자동 음성 켜기')
                  : '음성 팩 모듈이 설치되지 않아 통화가 비활성화되었습니다. 설정 > 음성 통화에서 모듈을 불러와 주세요.',
              onPressed: !hasVoiceModule ? null : () {
                final enable = !autoVoiceEnabled;
                if (enable) {
                  _lastSpokenMessageId = latestStudentMessage?.id;
                } else {
                  unawaited(ref.read(chatAutoVoicePlayerProvider).stop());
                }
                ref
                    .read(chatAutoVoiceStudentIdsProvider.notifier)
                    .setEnabled(student.id, enable);
              },
              icon: Icon(
                autoVoiceEnabled
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                color: Colors.white,
              ),
            ),
            IconButton(
              tooltip: hasVoiceModule
                  ? '실시간 음성 통화'
                  : '음성 팩 모듈이 설치되지 않아 통화가 비활성화되었습니다. 설정 > 음성 통화에서 모듈을 불러와 주세요.',
              onPressed: !hasVoiceModule ? null : () async {
                await ref.read(chatAutoVoicePlayerProvider).stop();
                if (!context.mounted) return;
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => VoiceCallScreen(student: student),
                  ),
                );
              },
              icon: const Icon(Icons.call_rounded, color: Colors.white),
            ),
          ],
          if (!widget.isTemporary && student != null)
            IconButton(
              tooltip: student.isPinned ? '상단 고정 해제' : '상단 고정',
              onPressed: () async {
                await ref
                    .read(driftRepositoryProvider)
                    .setStudentPinned(student.id, !student.isPinned);
                unawaited(
                  ref
                      .read(syncControllerProvider.notifier)
                      .syncInBackgroundIfAuthenticated(),
                );
              },
              icon: Icon(
                student.isPinned
                    ? Icons.push_pin_rounded
                    : Icons.push_pin_outlined,
                color: Colors.white,
              ),
            ),
          if (!widget.isTemporary)
            IconButton(
              tooltip: '새 임시 채팅 열기',
              onPressed: () async {
                if (DesktopWindowService.supportsSeparateChatWindows) {
                  await DesktopWindowService.openTempChatWindow(
                    studentId: widget.studentId,
                    studentName: studentName,
                  );
                  return;
                }
                final sessionId = ref
                    .read(chatControllerProvider.notifier)
                    .createTemporarySession(widget.studentId);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ChatRoomScreen(
                      studentId: widget.studentId,
                      temporarySessionId: sessionId,
                    ),
                  ),
                );
              },
              icon: const Icon(
                Icons.visibility_off_outlined,
                color: Colors.white,
              ),
            ),
          if (!widget.isTemporary)
            IconButton(
              tooltip: '프로필 및 기억 편집',
              onPressed: () =>
                  showStudentProfileSheet(context, widget.studentId),
              icon: const Icon(Icons.edit_note_outlined, color: Colors.white),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: content,
    );
  }
}

class _MoodChip extends StatelessWidget {
  const _MoodChip({required this.mood});

  final String mood;

  @override
  Widget build(BuildContext context) {
    final color = switch (mood) {
      '기쁨' => const Color(0xFFFFF0B8),
      '부끄러움' => const Color(0xFFFFDCE8),
      '서운함' => const Color(0xFFDCEBFF),
      '삐짐' => const Color(0xFFE8DEFF),
      '화남' => const Color(0xFFFFD8D8),
      _ => const Color(0xFFF0E8FF),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        mood,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Color(0xFF594B67),
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _EmbeddedRoomHeader extends StatelessWidget {
  const _EmbeddedRoomHeader({
    required this.name,
    required this.statusMessage,
    required this.avatarPath,
    required this.onTapProfile,
  });

  final String name;
  final String statusMessage;
  final String avatarPath;
  final VoidCallback onTapProfile;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        color: PeachTalkColors.surfaceWhite,
        border: Border(bottom: BorderSide(color: PeachTalkColors.borderSubtle)),
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: onTapProfile,
            child: StudentAvatar(
              name: name,
              avatarPath: avatarPath,
              radius: 20,
              showRing: true,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: PeachTalkColors.textPrimary,
                  ),
                ),
                if (statusMessage.trim().isNotEmpty)
                  Text(
                    statusMessage,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: PeachTalkColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: onTapProfile,
            icon: const Icon(Icons.edit_note_outlined, size: 17),
            label: const Text('프로필 · 기억'),
            style: OutlinedButton.styleFrom(
              foregroundColor: PeachTalkColors.pinkDeep,
              side: BorderSide(
                color: PeachTalkColors.pinkPrimary.withValues(alpha: 0.5),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DateSeparatorPill extends StatelessWidget {
  const _DateSeparatorPill({required this.date});

  final DateTime date;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: PeachTalkColors.dateBadgeBg,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            _formatKoreanDate(date),
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: PeachTalkColors.railDark,
            ),
          ),
        ),
      ),
    );
  }
}

class _AnimatedBubbleEntrance extends StatelessWidget {
  const _AnimatedBubbleEntrance({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, (1 - value) * 6),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

enum _MessageAction { edit, rewind }

class _ChatMessageRow extends StatelessWidget {
  const _ChatMessageRow({
    required this.message,
    required this.studentName,
    required this.avatarPath,
    required this.isFirstInGroup,
    required this.showTimestamp,
    required this.onTapAvatar,
  });

  final Message message;
  final String studentName;
  final String avatarPath;
  final bool isFirstInGroup;
  final bool showTimestamp;
  final VoidCallback onTapAvatar;

  @override
  Widget build(BuildContext context) {
    final isStudent = message.sender == 'student';
    final timeLabel = _formatKoreanTime(message.createdAt);
    final sticker = parseStickerMessage(message.content);

    if (!isStudent) {
      return Padding(
        padding: EdgeInsets.only(top: isFirstInGroup ? 10 : 4, bottom: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (showTimestamp)
              Padding(
                padding: const EdgeInsets.only(right: 6, bottom: 2),
                child: Text(
                  timeLabel,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: PeachTalkColors.textSecondary,
                  ),
                ),
              ),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: sticker == null
                    ? _SpeechBubble(
                        text: message.content,
                        isStudent: false,
                        showTail: isFirstInGroup,
                      )
                    : _StickerMessage(sticker: sticker),
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(top: isFirstInGroup ? 10 : 4, bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isFirstInGroup)
            GestureDetector(
              onTap: onTapAvatar,
              child: StudentAvatar(
                name: studentName,
                avatarPath: avatarPath,
                radius: 19,
              ),
            )
          else
            const SizedBox(width: 38),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isFirstInGroup)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 4),
                    child: Text(
                      studentName,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: PeachTalkColors.textPrimary,
                      ),
                    ),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 290),
                        child: sticker == null
                            ? _SpeechBubble(
                                text: message.content,
                                isStudent: true,
                                showTail: isFirstInGroup,
                              )
                            : _StickerMessage(sticker: sticker),
                      ),
                    ),
                    if (showTimestamp)
                      Padding(
                        padding: const EdgeInsets.only(left: 6, bottom: 2),
                        child: Text(
                          timeLabel,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: PeachTalkColors.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StickerMessage extends StatelessWidget {
  const _StickerMessage({required this.sticker});

  final BlueArchiveSticker sticker;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: '이모티콘, ${sticker.caption}',
      child: Image.asset(
        sticker.assetPath,
        width: 132,
        height: 132,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const SizedBox(
          width: 132,
          height: 132,
          child: Center(
            child: Icon(
              Icons.broken_image_outlined,
              size: 36,
              color: PeachTalkColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeechBubble extends StatelessWidget {
  const _SpeechBubble({
    required this.text,
    required this.isStudent,
    required this.showTail,
  });

  final String text;
  final bool isStudent;
  final bool showTail;

  @override
  Widget build(BuildContext context) {
    final bubbleColor = isStudent
        ? PeachTalkColors.studentBubble
        : PeachTalkColors.teacherBubble;

    final bubbleBody = Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(isStudent && showTail ? 4 : 15),
          topRight: Radius.circular(!isStudent && showTail ? 4 : 15),
          bottomLeft: const Radius.circular(15),
          bottomRight: const Radius.circular(15),
        ),
        boxShadow: [
          BoxShadow(
            color: PeachTalkColors.railDark.withValues(alpha: 0.08),
            blurRadius: 4,
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.42),
      ),
    );

    if (!showTail) {
      return Padding(
        padding: EdgeInsets.only(
          left: isStudent ? 6 : 0,
          right: isStudent ? 0 : 6,
        ),
        child: bubbleBody,
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: isStudent ? 6 : 0,
            right: isStudent ? 0 : 6,
          ),
          child: bubbleBody,
        ),
        Positioned(
          top: 6,
          left: isStudent ? 0 : null,
          right: isStudent ? null : 0,
          child: CustomPaint(
            size: const Size(8, 10),
            painter: _BubbleTailPainter(
              color: bubbleColor,
              pointLeft: isStudent,
            ),
          ),
        ),
      ],
    );
  }
}

class _BubbleTailPainter extends CustomPainter {
  const _BubbleTailPainter({required this.color, required this.pointLeft});

  final Color color;
  final bool pointLeft;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final path = Path();
    if (pointLeft) {
      path
        ..moveTo(size.width, 0)
        ..lineTo(0, size.height * 0.4)
        ..lineTo(size.width, size.height)
        ..close();
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, size.height * 0.4)
        ..lineTo(0, size.height)
        ..close();
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _BubbleTailPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.pointLeft != pointLeft;
  }
}

class _TypingBubbleRow extends StatefulWidget {
  const _TypingBubbleRow({
    required this.studentName,
    required this.avatarPath,
    required this.onTapAvatar,
  });

  final String studentName;
  final String avatarPath;
  final VoidCallback onTapAvatar;

  @override
  State<_TypingBubbleRow> createState() => _TypingBubbleRowState();
}

class _TypingBubbleRowState extends State<_TypingBubbleRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: widget.onTapAvatar,
            child: StudentAvatar(
              name: widget.studentName,
              avatarPath: widget.avatarPath,
              radius: 19,
            ),
          ),
          const SizedBox(width: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: PeachTalkColors.studentBubble.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(15),
            ),
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(3, (index) {
                    final phase = (_controller.value + index * 0.25) % 1.0;
                    final bounce = (phase < 0.5 ? phase * 2 : (1 - phase) * 2);
                    return Padding(
                      padding: EdgeInsets.only(right: index == 2 ? 0 : 5),
                      child: Transform.translate(
                        offset: Offset(0, -3.5 * bounce),
                        child: Container(
                          width: 6.5,
                          height: 6.5,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(
                              alpha: 0.55 + 0.45 * bounce,
                            ),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    );
                  }),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomInputDock extends StatefulWidget {
  const _BottomInputDock({
    required this.choices,
    required this.isTyping,
    required this.controller,
    required this.focusNode,
    required this.onSelectChoice,
    required this.onSubmitText,
    required this.onSendSticker,
  });

  final List<String> choices;
  final bool isTyping;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onSelectChoice;
  final VoidCallback onSubmitText;
  final ValueChanged<BlueArchiveSticker> onSendSticker;

  @override
  State<_BottomInputDock> createState() => _BottomInputDockState();
}

class _BottomInputDockState extends State<_BottomInputDock> {
  bool _showPicker = false;
  bool _showStickers = true;
  String _emojiCategory = kEmojiCategories.keys.first;

  void _insertEmoji(String emoji) {
    final value = widget.controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final text = value.text.replaceRange(start, end, emoji);
    widget.controller.value = value.copyWith(
      text: text,
      selection: TextSelection.collapsed(offset: start + emoji.length),
      composing: TextRange.empty,
    );
    widget.focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop =
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux;
    widget.focusNode.onKeyEvent = (_, event) {
      if (!isDesktop) return KeyEventResult.ignored;
      if (event is KeyDownEvent &&
          (event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        if (HardwareKeyboard.instance.isShiftPressed ||
            HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isAltPressed) {
          return KeyEventResult.ignored;
        }
        if (!widget.isTyping) widget.onSubmitText();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    return Container(
      decoration: const BoxDecoration(
        color: PeachTalkColors.surfaceWhite,
        border: Border(top: BorderSide(color: PeachTalkColors.borderSubtle)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.choices.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                child: Container(
                  decoration: BoxDecoration(
                    color: PeachTalkColors.surfaceWhite,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: PeachTalkColors.choiceBorder),
                    boxShadow: [
                      BoxShadow(
                        color: PeachTalkColors.choiceBlue.withValues(
                          alpha: 0.08,
                        ),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: const BoxDecoration(
                          color: PeachTalkColors.choiceCardHeader,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(13),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 3.5,
                              height: 12,
                              decoration: BoxDecoration(
                                color: PeachTalkColors.choiceBlue,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Text(
                              '답장',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: PeachTalkColors.choiceBlue,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < widget.choices.length; i++) ...[
                              if (i > 0) const SizedBox(height: 6),
                              FilledButton(
                                onPressed: () => widget.onSelectChoice(widget.choices[i]),
                                style: FilledButton.styleFrom(
                                  backgroundColor: PeachTalkColors.choiceBlue,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                child: Text(
                                  widget.choices[i],
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    onPressed: widget.isTyping
                        ? null
                        : () {
                            setState(() => _showPicker = !_showPicker);
                            if (_showPicker) widget.focusNode.unfocus();
                          },
                    tooltip: _showPicker ? '이모티콘 선택기 닫기' : '이모티콘 선택기 열기',
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                    color: _showPicker
                        ? PeachTalkColors.pinkDeep
                        : PeachTalkColors.textSecondary,
                    icon: const Icon(
                      Icons.sentiment_satisfied_alt_rounded,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: TextField(
                      controller: widget.controller,
                      focusNode: widget.focusNode,
                      enabled: !widget.isTyping,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      minLines: 1,
                      maxLines: 5,
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: widget.isTyping
                            ? '학생이 답장을 입력하고 있습니다...'
                            : '메시지를 입력하세요...',
                        hintStyle: const TextStyle(
                          fontSize: 13.5,
                          color: PeachTalkColors.textSecondary,
                        ),
                        fillColor: PeachTalkColors.chatCanvas,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: const BorderSide(
                            color: PeachTalkColors.pinkPrimary,
                            width: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Material(
                    color: widget.isTyping
                        ? PeachTalkColors.borderSubtle
                        : PeachTalkColors.pinkPrimary,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: widget.isTyping ? null : widget.onSubmitText,
                      child: const SizedBox(
                        width: 42,
                        height: 42,
                        child: Icon(
                          Icons.send_rounded,
                          size: 20,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_showPicker) _buildPicker(),
          ],
        ),
      ),
    );
  }

  Widget _buildPicker() {
    return Container(
      height: 250,
      width: double.infinity,
      decoration: const BoxDecoration(
        color: PeachTalkColors.surfaceWhite,
        border: Border(top: BorderSide(color: PeachTalkColors.borderSubtle)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('블아 스티커')),
                ButtonSegment(value: false, label: Text('이모지')),
              ],
              selected: {_showStickers},
              showSelectedIcon: false,
              onSelectionChanged: (value) => setState(
                () => _showStickers = value.first,
              ),
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
          Expanded(
            child: _showStickers ? _buildStickerGrid() : _buildEmojiPicker(),
          ),
        ],
      ),
    );
  }

  Widget _buildStickerGrid() {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        mainAxisSpacing: 6,
        crossAxisSpacing: 8,
        childAspectRatio: 0.88,
      ),
      itemCount: kBlueArchiveStickers.length,
      itemBuilder: (context, index) {
        final sticker = kBlueArchiveStickers[index];
        return Semantics(
          button: true,
          label: '이모티콘, ${sticker.caption}',
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              widget.onSendSticker(sticker);
              setState(() => _showPicker = false);
            },
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                children: [
                  Expanded(
                    child: Image.asset(
                      sticker.assetPath,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Icon(
                        Icons.broken_image_outlined,
                        color: PeachTalkColors.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    sticker.caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: PeachTalkColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmojiPicker() {
    final emojis = kEmojiCategories[_emojiCategory]!;
    return Column(
      children: [
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              for (final category in kEmojiCategories.keys)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: ChoiceChip(
                    label: Text(category),
                    selected: category == _emojiCategory,
                    onSelected: (_) => setState(() => _emojiCategory = category),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 52,
              mainAxisSpacing: 2,
              crossAxisSpacing: 2,
            ),
            itemCount: emojis.length,
            itemBuilder: (context, index) {
              final emoji = emojis[index];
              return Semantics(
                button: true,
                label: '$emoji 이모지 입력',
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _insertEmoji(emoji),
                  child: Center(
                    child: Text(emoji, style: const TextStyle(fontSize: 25)),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

bool _isSameLocalDay(DateTime a, DateTime b) {
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

bool _isSameLocalMinute(DateTime a, DateTime b) {
  return _isSameLocalDay(a, b) && a.hour == b.hour && a.minute == b.minute;
}

String _formatKoreanDate(DateTime local) {
  const weekdays = ['월', '화', '수', '목', '금', '토', '일'];
  final weekday = weekdays[local.weekday - 1];
  return '${local.year}년 ${local.month}월 ${local.day}일 $weekday요일';
}

String _formatKoreanTime(DateTime utcTime) {
  final local = utcTime.toLocal();
  final period = local.hour < 12 ? '오전' : '오후';
  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  return '$period $hour12:$minute';
}
