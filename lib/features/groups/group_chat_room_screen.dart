import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/local/app_database.dart';
import '../../data/local/group_chat_store.dart';
import '../../data/local/local_providers.dart';
import '../chat/sticker_catalog.dart';
import '../students/student_profile_sheet.dart';
import '../students/widgets/student_avatar.dart';
import 'create_group_dialog.dart';
import 'group_chat_controller.dart';
import 'group_chat_providers.dart';

class GroupChatRoomScreen extends ConsumerStatefulWidget {
  const GroupChatRoomScreen({
    super.key,
    required this.groupId,
    this.standaloneWindow = false,
    this.embedded = false,
  });

  final String groupId;
  final bool standaloneWindow;
  final bool embedded;

  @override
  ConsumerState<GroupChatRoomScreen> createState() =>
      _GroupChatRoomScreenState();
}

class _GroupChatRoomScreenState extends ConsumerState<GroupChatRoomScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  late final GroupChatController _controller;
  bool _showStickers = false;
  int _messageCount = 0;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(groupChatControllerProvider.notifier);
    _open(widget.groupId);
  }

  @override
  void didUpdateWidget(covariant GroupChatRoomScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groupId == widget.groupId) return;
    _controller.closeRoom(oldWidget.groupId);
    _messageCount = 0;
    _open(widget.groupId);
  }

  void _open(String groupId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.groupId == groupId) _controller.openRoom(groupId);
    });
  }

  @override
  void dispose() {
    _controller.closeRoom(widget.groupId);
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send([String? content]) {
    final value = (content ?? _text.text).trim();
    if (value.isEmpty) return;
    if (content == null) _text.clear();
    unawaited(_controller.sendTeacherMessage(widget.groupId, value));
    _focus.requestFocus();
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final rooms = ref.watch(groupChatRoomsProvider).value ?? const [];
    GroupChatRoom? room;
    for (final candidate in rooms) {
      if (candidate.id == widget.groupId) room = candidate;
    }
    final summaries = ref.watch(studentSummariesProvider).value ?? const [];
    final studentsById = <String, Student>{
      for (final summary in summaries) summary.student.id: summary.student,
    };
    final members = room?.memberStudentIds
            .map((id) => studentsById[id])
            .whereType<Student>()
            .toList(growable: false) ??
        const <Student>[];
    final ui = ref.watch(groupChatControllerProvider);
    final body = Column(children: [
      if (widget.embedded) _header(room, members) else const SizedBox.shrink(),
      if (ui.errorByGroupId[widget.groupId] case final error?)
        _ErrorBanner(
          message: error,
          onRetry: () => unawaited(_controller.retryLastReply(widget.groupId)),
        ),
      Expanded(child: _messages(members, ui.typingLabelByGroupId[widget.groupId])),
      _composer(members),
    ]);
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.standaloneWindow,
        title: _title(room, members.length),
        actions: _actions(room, members),
      ),
      body: body,
    );
  }

  Widget _header(GroupChatRoom? room, List<Student> members) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(children: [
        Expanded(child: _title(room, members.length)),
        ..._actions(room, members),
      ]),
    ),
  );

  Widget _title(GroupChatRoom? room, int count) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(room?.title ?? '단체 채팅', maxLines: 1, overflow: TextOverflow.ellipsis),
      Text('$count명', style: Theme.of(context).textTheme.labelSmall),
    ],
  );

  List<Widget> _actions(GroupChatRoom? room, List<Student> members) => [
    IconButton(
      tooltip: '기억 반영',
      onPressed: room == null ? null : () => _syncMemory(room.id),
      icon: const Icon(Icons.psychology_alt_outlined),
    ),
    IconButton(
      tooltip: '멤버 관리',
      onPressed: room == null ? null : () => _showMembers(room, members),
      icon: const Icon(Icons.group_outlined),
    ),
  ];

  Future<void> _syncMemory(String groupId) async {
    try {
      await _controller.syncGroupMemoryToMembers(groupId);
      if (mounted) _snack('멤버들의 기억에 대화를 반영했어요.');
    } on Object {
      if (mounted) _snack('기억 반영에 실패했어요.');
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _showMembers(GroupChatRoom room, List<Student> members) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final student in members)
            ListTile(
              leading: StudentAvatar(
                name: student.name,
                avatarPath: student.avatarPath,
                radius: 20,
              ),
              title: Text(student.name),
              subtitle: Text(
                [student.school, student.club].where((e) => e.isNotEmpty).join(' · '),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => StudentProfileSheet(studentId: student.id),
                );
              },
            ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('방 이름·멤버 편집'),
            onTap: () {
              Navigator.pop(sheetContext);
              showEditGroupRoomDialog(context, ref, room);
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_sweep_outlined),
            title: const Text('대화 비우기'),
            onTap: () async {
              Navigator.pop(sheetContext);
              await ref.read(groupChatStoreProvider).clearMessages(room.id);
            },
          ),
        ]),
      ),
    );
  }

  Widget _messages(List<Student> members, String? typingLabel) {
    final byId = {for (final member in members) member.id: member};
    return ref.watch(groupChatMessagesProvider(widget.groupId)).when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => const Center(child: Text('대화를 불러오지 못했어요.')),
      data: (messages) {
        if (_messageCount != messages.length || typingLabel != null) {
          _messageCount = messages.length;
          _scrollDown();
        }
        return ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
          itemCount: messages.length + (typingLabel == null ? 0 : 1),
          itemBuilder: (_, index) {
            if (index == messages.length) return _TypingBubble(typingLabel!);
            return _MessageBubble(message: messages[index], student: byId[messages[index].senderStudentId]);
          },
        );
      },
    );
  }

  Widget _composer(List<Student> members) => SafeArea(
    top: false,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          height: 42,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            scrollDirection: Axis.horizontal,
            children: [
              for (final member in members)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ActionChip(
                    label: Text('@${member.name}'),
                    onPressed: () {
                      _text.text = '${_text.text}@${member.name} ';
                      _text.selection = TextSelection.collapsed(offset: _text.text.length);
                      _focus.requestFocus();
                    },
                  ),
                ),
            ],
          ),
        ),
        if (_showStickers) _stickerPicker(),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            IconButton(
              tooltip: 'SD 스티커',
              onPressed: () => setState(() => _showStickers = !_showStickers),
              icon: Icon(_showStickers ? Icons.close : Icons.emoji_emotions_outlined),
            ),
            Expanded(
              child: Focus(
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.enter &&
                      !HardwareKeyboard.instance.isShiftPressed) {
                    _send();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                  decoration: const InputDecoration(hintText: '메시지 입력'),
                ),
              ),
            ),
            IconButton.filled(
              tooltip: '보내기',
              onPressed: _send,
              icon: const Icon(Icons.send_rounded),
            ),
          ]),
        ),
      ]),
    ),
  );

  Widget _stickerPicker() => SizedBox(
    height: 210,
    child: GridView.builder(
      padding: const EdgeInsets.all(10),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 92,
        mainAxisExtent: 88,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: kBlueArchiveStickers.length,
      itemBuilder: (_, index) {
        final sticker = kBlueArchiveStickers[index];
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _send(stickerWireText(sticker.id)),
          child: Column(children: [
            Expanded(child: Image.asset(sticker.assetPath, fit: BoxFit.contain)),
            Text(sticker.caption, maxLines: 1, style: const TextStyle(fontSize: 11)),
          ]),
        );
      },
    ),
  );
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.student});
  final GroupChatMessage message;
  final Student? student;

  @override
  Widget build(BuildContext context) {
    final mine = message.sender == 'teacher';
    final sticker = parseStickerMessage(message.content);
    final bubble = sticker == null
        ? Container(
            constraints: const BoxConstraints(maxWidth: 520),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            decoration: BoxDecoration(
              color: mine ? const Color(0xFF4A8FE7) : const Color(0xFF4C5B70),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(message.content, style: const TextStyle(color: Colors.white)),
          )
        : Image.asset(sticker.assetPath, width: 132, height: 132, fit: BoxFit.contain);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mine) ...[
            StudentAvatar(
              name: student?.name ?? message.senderName,
              avatarPath: student?.avatarPath ?? '',
              radius: 19,
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (!mine) ...[
                  Text(message.senderName, style: Theme.of(context).textTheme.labelMedium),
                  const SizedBox(height: 3),
                ],
                bubble,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Chip(avatar: const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)), label: Text(label)),
    ),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => MaterialBanner(
    content: Text(message),
    leading: const Icon(Icons.error_outline),
    actions: [TextButton(onPressed: onRetry, child: const Text('다시 시도'))],
  );
}
