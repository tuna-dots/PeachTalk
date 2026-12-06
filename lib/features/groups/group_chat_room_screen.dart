import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/local/app_database.dart';
import '../../data/local/group_chat_store.dart';
import '../../data/local/local_providers.dart';
import '../../core/widgets/prompt_symbol_bar.dart';
import '../chat/sticker_catalog.dart';
import '../students/student_profile_sheet.dart';
import '../students/widgets/student_avatar.dart';
import 'create_group_dialog.dart';
import 'group_chat_controller.dart';
import 'group_chat_providers.dart';
import 'group_relationship_presets.dart';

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
  bool _sawRoom = false;
  bool _closing = false;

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
    final roomsAsync = ref.watch(groupChatRoomsProvider);
    final rooms = roomsAsync.value ?? const [];
    GroupChatRoom? room;
    for (final candidate in rooms) {
      if (candidate.id == widget.groupId) room = candidate;
    }
    if (roomsAsync.hasValue) {
      if (room != null) {
        _sawRoom = true;
      } else if (_sawRoom && !_closing) {
        _closing = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (widget.standaloneWindow &&
              !Platform.environment.containsKey('FLUTTER_TEST')) {
            exit(0);
          } else if (mounted) {
            Navigator.of(context).maybePop();
          }
        });
      }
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
    if (room != null)
      IconButton(
        tooltip: room.autoChatterEnabled ? '자율 수다 켜짐' : '자율 수다 꺼짐',
        onPressed: () => unawaited(
          _controller.setAutoChatterEnabled(
            room.id,
            !room.autoChatterEnabled,
          ),
        ),
        icon: Icon(
          room.autoChatterEnabled
              ? Icons.forum_rounded
              : Icons.forum_outlined,
        ),
      ),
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
    PopupMenuButton<_RoomMenuAction>(
      tooltip: '더보기',
      icon: const Icon(Icons.more_vert),
      enabled: room != null,
      onSelected: (action) {
        if (room == null) return;
        switch (action) {
          case _RoomMenuAction.clearMessages:
            unawaited(_confirmClearMessages(room.id));
          case _RoomMenuAction.deleteRoom:
            unawaited(_confirmDeleteRoom(room.id));
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: _RoomMenuAction.clearMessages,
          child: Text('대화 내용 비우기'),
        ),
        PopupMenuItem(
          value: _RoomMenuAction.deleteRoom,
          child: Text('단톡방 삭제'),
        ),
      ],
    ),
  ];

  Future<void> _confirmClearMessages(String groupId) async {
    var resetMemory = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('대화 내용 비우기'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('단톡방의 모든 대화 내용을 비울까요? 이 작업은 되돌릴 수 없습니다.'),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('단톡방 기억 메모도 함께 초기화'),
                value: resetMemory,
                onChanged: (value) =>
                    setDialogState(() => resetMemory = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('취소'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('비우기'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final store = ref.read(groupChatStoreProvider);
    await store.clearMessages(groupId);
    if (resetMemory) await store.updateRoomMemory(groupId, '');
    if (mounted) _snack('단톡방 대화 내용을 비웠습니다.');
  }

  Future<void> _confirmDeleteRoom(String groupId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('단톡방 삭제'),
        content: const Text('이 단톡방과 모든 대화 내용을 삭제할까요? 이 작업은 되돌릴 수 없습니다.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('취소'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(groupChatStoreProvider).deleteRoom(groupId);
  }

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
    await loadStudentHonorifics();
    if (!mounted) return;
    final memory = TextEditingController(text: room.memoryText);
    final scrollController = ScrollController();
    final defaultRelationships = buildDefaultRelationshipNotesForStudents(
      members,
    );
    final useDefaultRelationships = room.relationshipNotes.trim().isEmpty ||
        isOutdatedBuiltInRelationshipNotes(room.relationshipNotes);
    final relationships = TextEditingController(
      text: useDefaultRelationships ? defaultRelationships : room.relationshipNotes,
    );
    var autoChatter = room.autoChatterEnabled;
    try {
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: false,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        builder: (sheetContext) => StatefulBuilder(
          builder: (context, setSheetState) {
            Widget pill(String label, Color background, Color foreground) =>
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: background,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: foreground,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                );

            Widget sectionCard(List<Widget> children) => Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(color: const Color(0xFFE8EAF0)),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0A0F172A),
                        blurRadius: 12,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
                );

            Widget editor(TextEditingController controller) => TextField(
                  controller: controller,
                  minLines: 3,
                  maxLines: 12,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    contentPadding: const EdgeInsets.all(12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                  ),
                );

            const titleStyle = TextStyle(
              color: Color(0xFF334155),
              fontSize: 15,
              fontWeight: FontWeight.w700,
            );

            return SafeArea(
              top: false,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                child: ColoredBox(
                  color: const Color(0xFFFAFBFE),
                  child: Column(
                    children: [
                      Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            colors: [Color(0xFFFFF5F8), Colors.white],
                          ),
                          border: Border(
                            bottom: BorderSide(color: Color(0xFFF1DCE6)),
                          ),
                        ),
                        padding: const EdgeInsets.fromLTRB(18, 14, 8, 13),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${room.title} 설정',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF9D174D),
                                      fontSize: 19,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  const Text(
                                    '152명 공식 호칭 DB · 학년/나이 자동 반영 · 언제든 편집 가능',
                                    style: TextStyle(
                                      color: Color(0xFF64748B),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: '닫기',
                              onPressed: () => Navigator.pop(sheetContext),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Scrollbar(
                          thumbVisibility: true,
                          controller: scrollController,
                          child: SingleChildScrollView(
                            controller: scrollController,
                            padding: EdgeInsets.fromLTRB(
                              14,
                              14,
                              14,
                              MediaQuery.viewInsetsOf(sheetContext).bottom + 16,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                sectionCard([
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text('참여 멤버 (${members.length}명)', style: titleStyle),
                                      pill(
                                        '학년 · 나이 반영',
                                        const Color(0xFFFFF1F5),
                                        const Color(0xFFBE185D),
                                      ),
                                      OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(horizontal: 10),
                                        ),
                                        onPressed: () {
                                          Navigator.pop(sheetContext);
                                          showEditGroupRoomDialog(this.context, ref, room);
                                        },
                                        icon: const Icon(Icons.edit_outlined, size: 16),
                                        label: const Text('편집'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  LayoutBuilder(
                                    builder: (context, constraints) {
                                      const spacing = 8.0;
                                      final tileWidth = (constraints.maxWidth - spacing) / 2;
                                      return Wrap(
                                        spacing: spacing,
                                        runSpacing: spacing,
                                        children: [
                                          for (final student in members)
                                            SizedBox(
                                              width: tileWidth,
                                              child: InkWell(
                                                borderRadius: BorderRadius.circular(10),
                                                onTap: () {
                                                  Navigator.pop(sheetContext);
                                                  showStudentProfileSheet(this.context, student.id);
                                                },
                                                child: Container(
                                                  padding: const EdgeInsets.all(9),
                                                  decoration: BoxDecoration(
                                                    color: const Color(0xFFF8FAFC),
                                                    border: Border.all(color: const Color(0xFFE2E8F0)),
                                                    borderRadius: BorderRadius.circular(10),
                                                  ),
                                                  child: Row(
                                                    children: [
                                                      StudentAvatar(
                                                        name: student.name,
                                                        avatarPath: student.avatarPath,
                                                        radius: 16,
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Expanded(
                                                        child: Column(
                                                          crossAxisAlignment: CrossAxisAlignment.start,
                                                          children: [
                                                            Text(
                                                              student.name,
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: const TextStyle(
                                                                fontSize: 13,
                                                                fontWeight: FontWeight.w700,
                                                              ),
                                                            ),
                                                            Text(
                                                              studentGradeAgeLabel(student),
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: const TextStyle(
                                                                color: Color(0xFF64748B),
                                                                fontSize: 10,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                ]),
                                const SizedBox(height: 10),
                                sectionCard([
                                  Row(
                                    children: [
                                      const Expanded(child: Text('자율 수다 (열린 방 · 닫힌 방)', style: titleStyle)),
                                      pill(
                                        autoChatter ? 'ON' : 'OFF',
                                        autoChatter ? const Color(0xFFECFDF5) : const Color(0xFFF1F5F9),
                                        autoChatter ? const Color(0xFF059669) : const Color(0xFF64748B),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 9),
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Expanded(
                                        child: Text(
                                          '이미 시작한 단톡방은 창을 닫아 두어도 가끔 멤버들끼리 수다를 떨며 알림을 보냅니다. (수면 시간 보호 적용)',
                                          style: TextStyle(color: Color(0xFF64748B), fontSize: 12, height: 1.4),
                                        ),
                                      ),
                                      Switch(
                                        value: autoChatter,
                                        onChanged: (value) {
                                          setSheetState(() => autoChatter = value);
                                          unawaited(_controller.setAutoChatterEnabled(room.id, value));
                                        },
                                      ),
                                    ],
                                  ),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: FilledButton.tonalIcon(
                                      style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                                      onPressed: () => unawaited(_controller.triggerAutonomousBanter(room.id)),
                                      icon: const Icon(Icons.forum_outlined, size: 17),
                                      label: const Text('지금 애들끼리 떠들기'),
                                    ),
                                  ),
                                ]),
                                const SizedBox(height: 10),
                                sectionCard([
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      const Text('서로 부르는 호칭 · 관계 지침', style: titleStyle),
                                      pill('자동 채움', const Color(0xFFEEF5FF), const Color(0xFF2563EB)),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  editor(relationships),
                                  PromptSymbolBar(controller: relationships),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      FilledButton.tonalIcon(
                                        onPressed: () async {
                                          await _controller.saveGroupRelationshipNotes(room.id, relationships.text);
                                          if (mounted) _snack('호칭 지침을 저장했습니다.');
                                        },
                                        icon: const Icon(Icons.save_outlined, size: 17),
                                        label: const Text('호칭 저장'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: () => relationships.text = defaultRelationships,
                                        icon: const Icon(Icons.refresh_outlined, size: 17),
                                        label: const Text('기본 호칭 불러오기'),
                                      ),
                                    ],
                                  ),
                                ]),
                                const SizedBox(height: 10),
                                sectionCard([
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      const Text('단톡방 자체 기억 메모', style: titleStyle),
                                      pill('직접 편집 가능', const Color(0xFFEEF5FF), const Color(0xFF2563EB)),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  editor(memory),
                                  PromptSymbolBar(controller: memory),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      FilledButton.tonalIcon(
                                        onPressed: () async {
                                          await _controller.saveGroupMemoryManually(room.id, memory.text);
                                          if (mounted) _snack('단톡방 기억을 저장했습니다.');
                                        },
                                        icon: const Icon(Icons.save_outlined, size: 17),
                                        label: const Text('기억 저장'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: () async {
                                          await _controller.syncGroupMemoryToMembers(room.id);
                                          if (!sheetContext.mounted) return;
                                          final updated = (await ref.read(groupChatRoomsProvider.future))
                                              .where((candidate) => candidate.id == room.id)
                                              .firstOrNull;
                                          if (updated != null) memory.text = updated.memoryText;
                                          if (mounted) _snack('대화 내용을 기억에 반영했습니다.');
                                        },
                                        icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                                        label: const Text('대화 내용 자동 정리'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFEEF5FF),
                                      border: Border.all(color: const Color(0xFFBFDBFE)),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '참여 학생 ${members.length}명의 1:1 기억 메모에도 자동 연동됩니다.',
                                      style: const TextStyle(color: Color(0xFF1D4ED8), fontSize: 12),
                                    ),
                                  ),
                                ]),
                                const SizedBox(height: 12),
                                Wrap(
                                  alignment: WrapAlignment.end,
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        Navigator.pop(sheetContext);
                                        unawaited(_confirmClearMessages(room.id));
                                      },
                                      icon: const Icon(Icons.delete_sweep_outlined, size: 17),
                                      label: const Text('대화 내용 비우기'),
                                    ),
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Theme.of(context).colorScheme.error,
                                        side: BorderSide(color: Theme.of(context).colorScheme.error),
                                      ),
                                      onPressed: () {
                                        Navigator.pop(sheetContext);
                                        unawaited(_confirmDeleteRoom(room.id));
                                      },
                                      icon: const Icon(Icons.delete_outline, size: 17),
                                      label: const Text('단톡방 삭제'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    } finally {
      scrollController.dispose();
      memory.dispose();
      relationships.dispose();
    }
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

enum _RoomMenuAction { clearMessages, deleteRoom }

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
