import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/peachtalk_theme.dart';
import '../../core/platform/desktop_window_service.dart';
import '../../data/local/app_database.dart';
import '../../data/local/local_providers.dart';
import '../../data/local/group_chat_store.dart';
import '../../data/local/models/local_models.dart';
import '../../data/sync/sync_providers.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_providers.dart';
import '../chat/chat_room_screen.dart';
import '../chat/sticker_catalog.dart';
import '../groups/create_group_dialog.dart';
import '../groups/group_chat_providers.dart';
import '../groups/group_chat_room_screen.dart';
import '../proactive/proactive_providers.dart';
import '../settings/ai_settings_screen.dart';
import '../settings/settings_providers.dart';
import 'student_profile_sheet.dart';
import 'teacher_profile_sheet.dart';
import 'widgets/student_avatar.dart';

enum _StudentListTab { all, activeChats, groups, unread, temporary }

const _schoolFilterOptions = [
  '전체',
  '아비도스',
  '게헨나',
  '밀레니엄',
  '트리니티',
  '백귀야행',
  '산해경',
  '붉은겨울',
  '발키리',
  'SRT',
  '아리우스',
  '하이랜더',
  '와일드헌트',
  '오디세이아',
  '기타',
];

const _mainSchools = <String>{
  '아비도스',
  '게헨나',
  '밀레니엄',
  '트리니티',
  '백귀야행',
  '산해경',
  '붉은겨울',
  '발키리',
  'SRT',
  '아리우스',
  '하이랜더',
  '와일드헌트',
  '오디세이아',
};

bool _matchesSchoolFilter(String school, String selected) {
  if (selected == '전체') return true;
  final normalizedSchool = school.trim();
  if (selected == '기타') return !_mainSchools.contains(normalizedSchool);
  return normalizedSchool == selected;
}

T? _firstWhereOrNull<T>(Iterable<T> values, bool Function(T) test) {
  for (final value in values) {
    if (test(value)) return value;
  }
  return null;
}

class StudentListScreen extends ConsumerStatefulWidget {
  const StudentListScreen({super.key});

  @override
  ConsumerState<StudentListScreen> createState() => _StudentListScreenState();
}

class _StudentListScreenState extends ConsumerState<StudentListScreen>
    with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();
  Timer? _resumeProactiveTimer;
  _StudentListTab _activeTab = _StudentListTab.all;
  String _selectedSchool = '전체';
  String? _selectedStudentId;
  String? _selectedTempSessionId;
  String? _selectedGroupId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref
        .read(appInForegroundProvider.notifier)
        .setForeground(state == AppLifecycleState.resumed);
    if (state != AppLifecycleState.resumed) return;
    unawaited(
      ref
          .read(syncControllerProvider.notifier)
          .syncInBackgroundIfAuthenticated(),
    );
    _resumeProactiveTimer?.cancel();
    _resumeProactiveTimer = Timer(
      const Duration(seconds: 4),
      () => triggerProactiveCheckNow(ref),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resumeProactiveTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(initialSeedProvider);
    ref.watch(crossWindowDbRefreshProvider);
    ref.watch(aiSettingsControllerProvider);
    ref.watch(syncControllerProvider);
    ref.watch(syncTickerProvider);
    ref.watch(proactiveTickerProvider);
    ref.watch(groupBackgroundChatterRunnerProvider);
    final proactiveBanner = ref.watch(latestProactiveBannerProvider);
    final summariesAsync = ref.watch(studentSummariesProvider);
    ref.watch(groupChatStoreProvider);
    final groupRoomsAsync = ref.watch(groupChatRoomsProvider);
    final groupRooms = groupRoomsAsync.value ?? const <GroupChatRoom>[];
    final totalGroupUnread = groupRooms.fold<int>(
      0,
      (sum, room) => sum + room.unreadCount,
    );
    final chatState = ref.watch(chatControllerProvider);
    final tempSessions = chatState.temporarySessions;
    final teacherProfileAsync = ref.watch(teacherProfileProvider);
    final teacher = teacherProfileAsync.value;
    final teacherDisplayName = (teacher?.displayName.trim().isNotEmpty ?? false)
        ? teacher!.displayName.trim()
        : '선생님';
    final hasSharedNotes = teacher?.sharedNotes.trim().isNotEmpty ?? false;

    final allSummaries = summariesAsync.value ?? const <StudentSummary>[];
    final totalUnread = allSummaries.fold<int>(
      0,
      (sum, item) => sum + item.unreadCount,
    );

    final query = _searchController.text.trim().toLowerCase();
    final filteredSummaries = allSummaries
        .where((item) {
          if (_activeTab == _StudentListTab.activeChats &&
              item.lastMessageAt == null) {
            return false;
          }
          if (_activeTab == _StudentListTab.unread && item.unreadCount <= 0) {
            return false;
          }
          if (!_matchesSchoolFilter(item.student.school, _selectedSchool)) {
            return false;
          }
          if (query.isEmpty) return true;
          return item.student.name.toLowerCase().contains(query) ||
              item.student.school.toLowerCase().contains(query) ||
              item.student.club.toLowerCase().contains(query) ||
              item.student.statusMessage.toLowerCase().contains(query) ||
              (item.lastMessagePreview?.toLowerCase().contains(query) ?? false);
        })
        .toList(growable: false);
    final filteredTempSessions = tempSessions
        .where((session) {
          final summary = _firstWhereOrNull(
            allSummaries,
            (item) => item.student.id == session.studentId,
          );
          if (summary == null) return false;
          if (query.isEmpty) return true;
          final student = summary.student;
          final preview = session.messages.isEmpty
              ? ''
              : session.messages.last.content.toLowerCase();
          return student.name.toLowerCase().contains(query) ||
              student.school.toLowerCase().contains(query) ||
              student.club.toLowerCase().contains(query) ||
              preview.contains(query);
        })
        .toList(growable: false);

    return Scaffold(
      backgroundColor: PeachTalkColors.surfaceWhite,
      appBar: AppBar(
        backgroundColor: PeachTalkColors.pinkPrimary,
        foregroundColor: Colors.white,
        elevation: 0,
        titleSpacing: 14,
        title: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white.withValues(alpha: 0.7)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.asset(
                'assets/icons/peachtalk_icon.png',
                width: 28,
                height: 28,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) => const ColoredBox(
                  color: Colors.white,
                  child: Icon(
                    Icons.chat_bubble_rounded,
                    size: 18,
                    color: PeachTalkColors.pinkDeep,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              'PeachTalk',
              style: TextStyle(
                color: Colors.white,
                fontSize: 19,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '선생님 소개 설정',
            onPressed: () => showTeacherProfileSheet(context),
            icon: const Icon(Icons.person_outline, color: Colors.white),
          ),
          IconButton(
            tooltip: 'AI 연결 설정',
            onPressed: () => _openAiSettings(context),
            icon: const Icon(Icons.settings_outlined, color: Colors.white),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final separateDesktopWindows =
              DesktopWindowService.supportsSeparateChatWindows;
          final isWide = !separateDesktopWindows && constraints.maxWidth >= 760;
          final effectiveSelectedId =
              allSummaries.any((item) => item.student.id == _selectedStudentId)
              ? _selectedStudentId
              : null;
          final effectiveSelectedTempSession = _firstWhereOrNull(
            tempSessions,
            (session) => session.id == _selectedTempSessionId,
          );
          final effectiveSelectedGroup = _firstWhereOrNull(
            groupRooms,
            (room) => room.id == _selectedGroupId,
          );

          final studentListPane = Column(
            children: [
              if (_activeTab == _StudentListTab.temporary)
                _TemporaryChatHeader(
                  count: tempSessions.length,
                  onCreate: () => _showTemporaryStudentPicker(
                    context,
                    allSummaries,
                    isWide,
                  ),
                  onClearAll: tempSessions.isEmpty
                      ? null
                      : () {
                          ref
                              .read(chatControllerProvider.notifier)
                              .clearAllTemporarySessions();
                          setState(() => _selectedTempSessionId = null);
                        },
                )
              else
                _TopSubHeader(
                  totalStudents: allSummaries.length,
                  displayedStudents: filteredSummaries.length,
                  totalUnread: totalUnread,
                  teacherDisplayName: teacherDisplayName,
                  hasSharedNotes: hasSharedNotes,
                  onTapTeacher: () => showTeacherProfileSheet(context),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: SizedBox(
                  height: 38,
                  child: TextField(
                    controller: _searchController,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(fontSize: 13.5),
                    decoration: InputDecoration(
                      hintText: '학생 이름, 학원, 동아리, 상태 메시지 검색',
                      hintStyle: const TextStyle(
                        fontSize: 13,
                        color: PeachTalkColors.textSecondary,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: PeachTalkColors.textSecondary,
                      ),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              padding: EdgeInsets.zero,
                              iconSize: 16,
                              onPressed: () {
                                _searchController.clear();
                                setState(() {});
                              },
                              icon: const Icon(Icons.close_rounded),
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 0,
                      ),
                      fillColor: PeachTalkColors.chatCanvas,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: PeachTalkColors.pinkPrimary,
                          width: 1.2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (_activeTab != _StudentListTab.temporary)
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    itemCount: _schoolFilterOptions.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, index) {
                      final school = _schoolFilterOptions[index];
                      final selected = school == _selectedSchool;
                      return Material(
                        color: selected
                            ? PeachTalkColors.pinkPrimary
                            : PeachTalkColors.surfaceWhite,
                        shape: StadiumBorder(
                          side: BorderSide(
                            color: selected
                                ? PeachTalkColors.pinkPrimary
                                : PeachTalkColors.borderSubtle,
                          ),
                        ),
                        child: InkWell(
                          customBorder: const StadiumBorder(),
                          onTap: () => setState(() => _selectedSchool = school),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 11),
                            child: Center(
                              child: Text(
                                school,
                                style: TextStyle(
                                  color: selected
                                      ? Colors.white
                                      : PeachTalkColors.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              const Divider(height: 1),
              if (proactiveBanner != null &&
                  _activeTab != _StudentListTab.temporary)
                _ProactiveBanner(
                  text:
                      '${proactiveBanner.studentName}: ${proactiveBanner.preview}',
                  onDismiss: () =>
                      ref.read(latestProactiveBannerProvider.notifier).clear(),
                  onTap: () {
                    ref.read(latestProactiveBannerProvider.notifier).clear();
                    if (separateDesktopWindows) {
                      unawaited(
                        DesktopWindowService.openChatWindow(
                          studentId: proactiveBanner.studentId,
                          studentName: proactiveBanner.studentName,
                        ),
                      );
                    } else if (isWide) {
                      setState(() {
                        _selectedStudentId = proactiveBanner.studentId;
                      });
                    } else {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => ChatRoomScreen(
                            studentId: proactiveBanner.studentId,
                          ),
                        ),
                      );
                    }
                  },
                ),
              Expanded(
                child: summariesAsync.when(
                  loading: () => const Center(
                    child: CircularProgressIndicator(
                      color: PeachTalkColors.pinkPrimary,
                    ),
                  ),
                  error: (_, _) => const Center(
                    child: Text(
                      '학생 목록을 불러오지 못했습니다.',
                      style: TextStyle(color: PeachTalkColors.textSecondary),
                    ),
                  ),
                  data: (_) {
                    if (_activeTab == _StudentListTab.temporary) {
                      if (filteredTempSessions.isEmpty) {
                        return const Center(
                          child: Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(
                              '열린 임시 채팅이 없습니다.\n"+ 새 임시 채팅"으로 저장되지 않는 대화를 시작해 보세요.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: PeachTalkColors.textSecondary,
                                fontSize: 14,
                                height: 1.5,
                              ),
                            ),
                          ),
                        );
                      }
                      return ListView.separated(
                        itemCount: filteredTempSessions.length,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 76, endIndent: 12),
                        itemBuilder: (context, index) {
                          final session = filteredTempSessions[index];
                          final summary = allSummaries
                              .where(
                                (item) => item.student.id == session.studentId,
                              )
                              .first;
                          return _TemporaryChatRow(
                            session: session,
                            summary: summary,
                            selected:
                                isWide &&
                                effectiveSelectedTempSession?.id == session.id,
                            onTap: () {
                              if (isWide) {
                                setState(
                                  () => _selectedTempSessionId = session.id,
                                );
                              } else {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => ChatRoomScreen(
                                      studentId: session.studentId,
                                      temporarySessionId: session.id,
                                    ),
                                  ),
                                );
                              }
                            },
                            onClose: () {
                              ref
                                  .read(chatControllerProvider.notifier)
                                  .closeTemporarySession(session.id);
                              if (_selectedTempSessionId == session.id) {
                                setState(() => _selectedTempSessionId = null);
                              }
                            },
                          );
                        },
                      );
                    }
                    if (filteredSummaries.isEmpty) {
                      return Center(
                        child: Text(
                          switch (_activeTab) {
                            _StudentListTab.unread => '읽지 않은 메시지가 없습니다.',
                            _StudentListTab.activeChats => '진행 중인 대화가 없습니다.',
                            _StudentListTab.all => '조건에 맞는 학생이 없습니다.',
                            _StudentListTab.groups => '단톡방이 없습니다.',
                            _StudentListTab.temporary => '열린 임시 채팅이 없습니다.',
                          },
                          style: const TextStyle(
                            color: PeachTalkColors.textSecondary,
                            fontSize: 14,
                          ),
                        ),
                      );
                    }
                    return ListView.separated(
                      itemCount: filteredSummaries.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, indent: 76, endIndent: 12),
                      itemBuilder: (context, index) {
                        final summary = filteredSummaries[index];
                        final isSelected =
                            isWide && effectiveSelectedId == summary.student.id;
                        return _StudentRow(
                          summary: summary,
                          selected: isSelected,
                          onTapAvatar: () => showStudentProfileSheet(
                            context,
                            summary.student.id,
                          ),
                          onTogglePin: () async {
                            await ref
                                .read(driftRepositoryProvider)
                                .setStudentPinned(
                                  summary.student.id,
                                  !summary.student.isPinned,
                                );
                            unawaited(
                              ref
                                  .read(syncControllerProvider.notifier)
                                  .syncInBackgroundIfAuthenticated(),
                            );
                          },
                          onTapRow: () {
                            if (separateDesktopWindows) {
                              unawaited(
                                DesktopWindowService.openChatWindow(
                                  studentId: summary.student.id,
                                  studentName: summary.student.name,
                                ),
                              );
                            } else if (isWide) {
                              setState(() {
                                _selectedStudentId = summary.student.id;
                              });
                            } else {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => ChatRoomScreen(
                                    studentId: summary.student.id,
                                  ),
                                ),
                              );
                            }
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          );
          final listPane = _activeTab == _StudentListTab.groups
              ? _GroupChatListPane(
                  roomsAsync: groupRoomsAsync,
                  summaries: allSummaries,
                  onCreate: () => _createGroupChat(context, isWide),
                  onOpen: (room) => _openGroupChat(context, room, isWide),
                )
              : studentListPane;

          return Row(
            children: [
              _MomoTalkRail(
                activeTab: _activeTab,
                totalUnread: totalUnread,
                totalGroupUnread: totalGroupUnread,
                temporarySessionCount: tempSessions.length,
                onSelectTab: (tab) => setState(() => _activeTab = tab),
                onTapTeacherProfile: () => showTeacherProfileSheet(context),
                onTapAiSettings: () => _openAiSettings(context),
              ),
              if (isWide) ...[
                SizedBox(
                  width: 344,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      color: PeachTalkColors.surfaceWhite,
                      border: Border(
                        right: BorderSide(color: PeachTalkColors.borderSubtle),
                      ),
                    ),
                    child: listPane,
                  ),
                ),
                Expanded(
                  child:
                      _activeTab == _StudentListTab.groups &&
                          effectiveSelectedGroup != null
                      ? GroupChatRoomScreen(
                          key: ValueKey('group-${effectiveSelectedGroup.id}'),
                          groupId: effectiveSelectedGroup.id,
                          embedded: true,
                        )
                      : _activeTab == _StudentListTab.temporary &&
                          effectiveSelectedTempSession != null
                      ? ChatRoomScreen(
                          key: ValueKey(
                            'temp-${effectiveSelectedTempSession.id}',
                          ),
                          studentId: effectiveSelectedTempSession.studentId,
                          temporarySessionId: effectiveSelectedTempSession.id,
                          embedded: true,
                          onCloseTemporarySession: () =>
                              setState(() => _selectedTempSessionId = null),
                        )
                      : _activeTab != _StudentListTab.temporary &&
                            _activeTab != _StudentListTab.groups &&
                            effectiveSelectedId != null
                      ? ChatRoomScreen(
                          key: ValueKey(effectiveSelectedId),
                          studentId: effectiveSelectedId,
                          embedded: true,
                        )
                      : const _EmptyChatSelectionPane(),
                ),
              ] else
                Expanded(child: listPane),
            ],
          );
        },
      ),
    );
  }

  Future<void> _createGroupChat(BuildContext context, bool isWide) async {
    final room = await showCreateGroupChatDialog(context, ref);
    if (room == null || !mounted || !context.mounted) return;
    await _openGroupChat(context, room, isWide);
  }

  Future<void> _openGroupChat(
    BuildContext context,
    GroupChatRoom room,
    bool isWide,
  ) async {
    if (DesktopWindowService.supportsSeparateChatWindows) {
      try {
        final opened = await DesktopWindowService.openGroupWindow(
          room.id,
          title: room.title,
        );
        if (opened) return;
      } on Object {
        // Fall through to the in-app route when a desktop window cannot open.
      }
    }
    if (!mounted || !context.mounted) return;
    if (isWide) {
      setState(() => _selectedGroupId = room.id);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GroupChatRoomScreen(groupId: room.id),
      ),
    );
  }

  Future<void> _showTemporaryStudentPicker(
    BuildContext context,
    List<StudentSummary> summaries,
    bool isWide,
  ) async {
    final studentId = await showDialog<String>(
      context: context,
      builder: (_) => _TemporaryStudentPicker(summaries: summaries),
    );
    if (studentId == null || !mounted || !context.mounted) return;
    final summary = _firstWhereOrNull(
      summaries,
      (item) => item.student.id == studentId,
    );
    if (DesktopWindowService.supportsSeparateChatWindows && summary != null) {
      await DesktopWindowService.openTempChatWindow(
        studentId: studentId,
        studentName: summary.student.name,
      );
      return;
    }
    final id = ref
        .read(chatControllerProvider.notifier)
        .createTemporarySession(studentId);
    if (isWide) {
      setState(() => _selectedTempSessionId = id);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              ChatRoomScreen(studentId: studentId, temporarySessionId: id),
        ),
      );
    }
  }
}

class _GroupChatListPane extends ConsumerWidget {
  const _GroupChatListPane({
    required this.roomsAsync,
    required this.summaries,
    required this.onCreate,
    required this.onOpen,
  });

  final AsyncValue<List<GroupChatRoom>> roomsAsync;
  final List<StudentSummary> summaries;
  final VoidCallback onCreate;
  final ValueChanged<GroupChatRoom> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final students = {
      for (final summary in summaries) summary.student.id: summary.student,
    };
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          color: PeachTalkColors.pinkSoft,
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '단톡방',
                  style: TextStyle(
                    color: PeachTalkColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: onCreate,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('새 단톡방 만들기'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: roomsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, _) => const Center(child: Text('단톡방을 불러오지 못했습니다.')),
            data: (rooms) {
              if (rooms.isEmpty) {
                return Center(
                  child: Card(
                    margin: const EdgeInsets.all(20),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.groups_outlined,
                            size: 52,
                            color: PeachTalkColors.pinkPrimary,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            '동아리 또는 원하는 멤버로 단톡방을 만들 수 있습니다.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: PeachTalkColors.textSecondary),
                          ),
                          const SizedBox(height: 18),
                          FilledButton.icon(
                            onPressed: onCreate,
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('동아리 / 멤버로 단톡방 만들기'),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }
              return ListView.separated(
                itemCount: rooms.length,
                separatorBuilder: (_, _) =>
                    const Divider(height: 1, indent: 82, endIndent: 8),
                itemBuilder: (_, index) => _GroupChatRow(
                  room: rooms[index],
                  members: rooms[index]
                      .memberStudentIds
                      .map((id) => students[id])
                      .whereType<Student>()
                      .toList(growable: false),
                  onTap: () => onOpen(rooms[index]),
                  onAction: (action) async {
                    final store = ref.read(groupChatStoreProvider);
                    switch (action) {
                      case _GroupRoomAction.pin:
                        await store.togglePinned(rooms[index].id);
                      case _GroupRoomAction.edit:
                        if (context.mounted) {
                          await showEditGroupRoomDialog(context, ref, rooms[index]);
                        }
                      case _GroupRoomAction.delete:
                        await store.deleteRoom(rooms[index].id);
                    }
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

enum _GroupRoomAction { pin, edit, delete }

class _GroupChatRow extends StatelessWidget {
  const _GroupChatRow({
    required this.room,
    required this.members,
    required this.onTap,
    required this.onAction,
  });

  final GroupChatRoom room;
  final List<Student> members;
  final VoidCallback onTap;
  final ValueChanged<_GroupRoomAction> onAction;

  @override
  Widget build(BuildContext context) {
    final rawPreview = room.lastMessagePreview?.trim() ?? '';
    final preview = rawPreview.isEmpty
        ? '대화를 시작해 보세요.'
        : '${room.lastMessageSenderName ?? ''}: ${formatMessagePreview(rawPreview)}'
              .replaceFirst(RegExp(r'^:\s*'), '');
    return Material(
      color: PeachTalkColors.surfaceWhite,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 4, 11),
          child: Row(
            children: [
              _GroupAvatarCollage(members: members),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            room.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                        if (room.isPinned) ...[
                          const SizedBox(width: 5),
                          const Icon(Icons.push_pin_rounded, size: 14),
                        ],
                        const SizedBox(width: 7),
                        Text(
                          room.clubLabel.trim().isNotEmpty
                              ? room.clubLabel
                              : '${room.memberStudentIds.length}명',
                          style: const TextStyle(
                            fontSize: 11,
                            color: PeachTalkColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              color: PeachTalkColors.textSecondary,
                            ),
                          ),
                        ),
                        if (room.lastMessageAtUtc != null) ...[
                          const SizedBox(width: 7),
                          Text(
                            _formatGroupRelativeTime(room.lastMessageAtUtc!),
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: PeachTalkColors.textSecondary,
                            ),
                          ),
                        ],
                        if (room.unreadCount > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.redAccent,
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              room.unreadCount > 99 ? '99+' : '${room.unreadCount}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              PopupMenuButton<_GroupRoomAction>(
                tooltip: '단톡방 메뉴',
                onSelected: onAction,
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: _GroupRoomAction.pin,
                    child: Text(room.isPinned ? '상단 고정 해제' : '상단 고정'),
                  ),
                  const PopupMenuItem(
                    value: _GroupRoomAction.edit,
                    child: Text('방 이름·멤버 편집'),
                  ),
                  const PopupMenuItem(
                    value: _GroupRoomAction.delete,
                    child: Text('단톡방 삭제'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupAvatarCollage extends StatelessWidget {
  const _GroupAvatarCollage({required this.members});
  final List<Student> members;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 58,
    height: 50,
    child: Stack(
      children: [
        for (var i = 0; i < members.take(4).length; i++)
          Positioned(
            left: (i % 2) * 22,
            top: (i ~/ 2) * 21,
            child: StudentAvatar(
              name: members[i].name,
              avatarPath: members[i].avatarPath,
              radius: 14,
            ),
          ),
        if (members.isEmpty)
          const Positioned.fill(child: Icon(Icons.groups_rounded, size: 38)),
      ],
    ),
  );
}

String _formatGroupRelativeTime(DateTime utc) {
  final difference = DateTime.now().difference(utc.toLocal());
  if (difference.inMinutes < 1) return '방금';
  if (difference.inHours < 1) return '${difference.inMinutes}분 전';
  if (difference.inDays < 1) return '${difference.inHours}시간 전';
  if (difference.inDays < 7) return '${difference.inDays}일 전';
  return _formatKoreanTime(utc);
}

class _TemporaryChatHeader extends StatelessWidget {
  const _TemporaryChatHeader({
    required this.count,
    required this.onCreate,
    required this.onClearAll,
  });

  final int count;
  final VoidCallback onCreate;
  final VoidCallback? onClearAll;

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF7557A8);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
      color: const Color(0xFFF4F0FA),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '임시 채팅 $count개',
              style: const TextStyle(
                color: accent,
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          TextButton(
            onPressed: onCreate,
            style: TextButton.styleFrom(
              foregroundColor: accent,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text(
              '+ 새 임시 채팅',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
          if (onClearAll != null)
            TextButton(
              onPressed: onClearAll,
              style: TextButton.styleFrom(
                foregroundColor: PeachTalkColors.textSecondary,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('전체 비우기', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }
}

class _TemporaryStudentPicker extends StatefulWidget {
  const _TemporaryStudentPicker({required this.summaries});

  final List<StudentSummary> summaries;

  @override
  State<_TemporaryStudentPicker> createState() =>
      _TemporaryStudentPickerState();
}

class _TemporaryStudentPickerState extends State<_TemporaryStudentPicker> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim().toLowerCase();
    final matches = widget.summaries
        .where((summary) {
          final student = summary.student;
          return query.isEmpty ||
              student.name.toLowerCase().contains(query) ||
              student.school.toLowerCase().contains(query) ||
              student.club.toLowerCase().contains(query);
        })
        .toList(growable: false);
    return AlertDialog(
      title: const Text('새 임시 채팅'),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      content: SizedBox(
        width: 420,
        height: 520,
        child: Column(
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: '학생 이름, 학원, 동아리 검색',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: ListView.builder(
                itemCount: matches.length,
                itemBuilder: (context, index) {
                  final student = matches[index].student;
                  final affiliation = student.club.trim().isEmpty
                      ? student.school
                      : '${student.school} · ${student.club}';
                  return ListTile(
                    leading: StudentAvatar(
                      name: student.name,
                      avatarPath: student.avatarPath,
                      radius: 20,
                    ),
                    title: Text(student.name),
                    subtitle: Text(
                      affiliation,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.of(context).pop(student.id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('취소'),
        ),
      ],
    );
  }
}

class _TemporaryChatRow extends StatelessWidget {
  const _TemporaryChatRow({
    required this.session,
    required this.summary,
    required this.selected,
    required this.onTap,
    required this.onClose,
  });

  final TemporaryChatSession session;
  final StudentSummary summary;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF7557A8);
    final student = summary.student;
    final preview = session.messages.isEmpty
        ? '대화를 시작해 보세요.'
        : session.messages.last.content;
    return Material(
      color: selected ? const Color(0xFFF4F0FA) : PeachTalkColors.surfaceWhite,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              StudentAvatar(
                name: student.name,
                avatarPath: student.avatarPath,
                radius: 25,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            student.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: PeachTalkColors.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text(
                            '시크릿',
                            style: TextStyle(
                              color: accent,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _formatKoreanTime(session.updatedAtUtc),
                          style: const TextStyle(
                            fontSize: 11,
                            color: PeachTalkColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        color: PeachTalkColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onClose,
                tooltip: '임시 채팅 닫기',
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProactiveBanner extends StatelessWidget {
  const _ProactiveBanner({
    required this.text,
    required this.onTap,
    required this.onDismiss,
  });

  final String text;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: PeachTalkColors.pinkSoft,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 9, 6, 9),
          decoration: const BoxDecoration(
            border: Border(
              bottom: BorderSide(color: PeachTalkColors.borderSubtle),
            ),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.notifications_rounded,
                size: 18,
                color: PeachTalkColors.pinkDeep,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: PeachTalkColors.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: '알림 닫기',
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: onDismiss,
                icon: const Icon(
                  Icons.close_rounded,
                  color: PeachTalkColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MomoTalkRail extends StatelessWidget {
  const _MomoTalkRail({
    required this.activeTab,
    required this.totalUnread,
    required this.totalGroupUnread,
    required this.temporarySessionCount,
    required this.onSelectTab,
    required this.onTapTeacherProfile,
    required this.onTapAiSettings,
  });

  final _StudentListTab activeTab;
  final int totalUnread;
  final int totalGroupUnread;
  final int temporarySessionCount;
  final ValueChanged<_StudentListTab> onSelectTab;
  final VoidCallback onTapTeacherProfile;
  final VoidCallback onTapAiSettings;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 54,
      color: PeachTalkColors.railDark,
      child: Column(
        children: [
          const SizedBox(height: 8),
          _RailButton(
            icon: Icons.people_alt_rounded,
            tooltip: '전체 학생',
            selected: activeTab == _StudentListTab.all,
            onTap: () => onSelectTab(_StudentListTab.all),
          ),
          const SizedBox(height: 6),
          _RailButton(
            icon: Icons.groups_rounded,
            tooltip: '단톡방',
            selected: activeTab == _StudentListTab.groups,
            badgeCount: totalGroupUnread,
            onTap: () => onSelectTab(_StudentListTab.groups),
          ),
          const SizedBox(height: 6),
          _RailButton(
            icon: Icons.chat_bubble_rounded,
            tooltip: '진행 중인 대화',
            selected: activeTab == _StudentListTab.activeChats,
            onTap: () => onSelectTab(_StudentListTab.activeChats),
          ),
          const SizedBox(height: 6),
          _RailButton(
            icon: Icons.mark_chat_unread_rounded,
            tooltip: '안 읽은 대화',
            selected: activeTab == _StudentListTab.unread,
            badgeCount: totalUnread,
            onTap: () => onSelectTab(_StudentListTab.unread),
          ),
          const SizedBox(height: 6),
          _RailButton(
            icon: Icons.visibility_off_rounded,
            tooltip: '임시 채팅 (시크릿)',
            selected: activeTab == _StudentListTab.temporary,
            badgeCount: temporarySessionCount,
            accentBadge: true,
            onTap: () => onSelectTab(_StudentListTab.temporary),
          ),
          const Spacer(),
          _RailButton(
            icon: Icons.badge_outlined,
            tooltip: '선생님 소개',
            selected: false,
            onTap: onTapTeacherProfile,
          ),
          const SizedBox(height: 6),
          _RailButton(
            icon: Icons.settings_outlined,
            tooltip: 'AI 연결 설정',
            selected: false,
            onTap: onTapAiSettings,
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

void _openAiSettings(BuildContext context) {
  Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const AiSettingsScreen()));
}

class _RailButton extends StatelessWidget {
  const _RailButton({
    required this.icon,
    required this.tooltip,
    required this.selected,
    required this.onTap,
    this.badgeCount = 0,
    this.accentBadge = false,
  });

  final IconData icon;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;
  final int badgeCount;
  final bool accentBadge;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: 54,
          height: 48,
          decoration: BoxDecoration(
            color: selected ? PeachTalkColors.railActive : Colors.transparent,
            border: selected
                ? const Border(
                    left: BorderSide(
                      color: PeachTalkColors.pinkPrimary,
                      width: 3.5,
                    ),
                  )
                : null,
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(
                icon,
                size: 22,
                color: selected
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.65),
              ),
              if (badgeCount > 0)
                Positioned(
                  top: 7,
                  right: 7,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    constraints: const BoxConstraints(minWidth: 17),
                    decoration: BoxDecoration(
                      color: accentBadge
                          ? const Color(0xFF7557A8)
                          : PeachTalkColors.unreadRed,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badgeCount > 99 ? '99+' : '$badgeCount',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopSubHeader extends StatelessWidget {
  const _TopSubHeader({
    required this.totalStudents,
    required this.displayedStudents,
    required this.totalUnread,
    required this.teacherDisplayName,
    required this.hasSharedNotes,
    required this.onTapTeacher,
  });

  final int totalStudents;
  final int displayedStudents;
  final int totalUnread;
  final String teacherDisplayName;
  final bool hasSharedNotes;
  final VoidCallback onTapTeacher;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 8),
      color: PeachTalkColors.pinkSoft,
      child: Row(
        children: [
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    '학생 $totalStudents명',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: PeachTalkColors.textPrimary,
                    ),
                  ),
                ),
                if (displayedStudents != totalStudents) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: PeachTalkColors.surfaceWhite.withValues(
                        alpha: 0.8,
                      ),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: PeachTalkColors.borderSubtle),
                    ),
                    child: Text(
                      '표시 $displayedStudents',
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: PeachTalkColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (totalUnread > 0) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: PeachTalkColors.unreadRed.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '안 읽음 $totalUnread',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: PeachTalkColors.unreadRed,
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTapTeacher,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: PeachTalkColors.surfaceWhite,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: PeachTalkColors.pinkPrimary.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    hasSharedNotes
                        ? Icons.verified_user_outlined
                        : Icons.edit_outlined,
                    size: 13,
                    color: PeachTalkColors.pinkDeep,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    teacherDisplayName,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: PeachTalkColors.pinkDeep,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StudentRow extends StatelessWidget {
  const _StudentRow({
    required this.summary,
    required this.selected,
    required this.onTapAvatar,
    required this.onTogglePin,
    required this.onTapRow,
  });

  final StudentSummary summary;
  final bool selected;
  final VoidCallback onTapAvatar;
  final VoidCallback onTogglePin;
  final VoidCallback onTapRow;

  @override
  Widget build(BuildContext context) {
    final student = summary.student;
    final hasStatus = student.statusMessage.trim().isNotEmpty;
    final mood = student.moodState.trim();
    final showMood = mood.isNotEmpty && student.moodState != '평온';
    final school = student.school.trim();
    final club = student.club.trim();
    final affiliation = club.isEmpty ? school : '$school · $club';
    final timeLabel = summary.lastMessageAt != null
        ? _formatKoreanTime(summary.lastMessageAt!)
        : '';

    return Material(
      color: selected ? PeachTalkColors.pinkSoft : PeachTalkColors.surfaceWhite,
      child: InkWell(
        onTap: onTapRow,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: onTapAvatar,
                child: Tooltip(
                  message: '${student.name} 프로필 및 기억',
                  child: StudentAvatar(
                    name: student.name,
                    avatarPath: student.avatarPath,
                    radius: 25,
                    showRing: summary.unreadCount > 0,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  student.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: PeachTalkColors.textPrimary,
                                  ),
                                ),
                              ),
                              if (showMood) ...[
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: PeachTalkColors.pinkSoft,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: PeachTalkColors.pinkPrimary
                                            .withValues(alpha: 0.28),
                                      ),
                                    ),
                                    child: Text(
                                      mood,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        height: 1.1,
                                        fontWeight: FontWeight.w700,
                                        color: PeachTalkColors.pinkDeep,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (timeLabel.isNotEmpty)
                          Text(
                            timeLabel,
                            style: const TextStyle(
                              fontSize: 11,
                              color: PeachTalkColors.textSecondary,
                            ),
                          ),
                        IconButton(
                          onPressed: onTogglePin,
                          visualDensity: VisualDensity.compact,
                          iconSize: 16,
                          constraints: const BoxConstraints(
                            minWidth: 28,
                            minHeight: 28,
                          ),
                          tooltip: student.isPinned ? '상단 고정 해제' : '상단 고정',
                          color: student.isPinned
                              ? PeachTalkColors.pinkDeep
                              : PeachTalkColors.textSecondary.withValues(
                                  alpha: 0.45,
                                ),
                          icon: Icon(
                            student.isPinned
                                ? Icons.push_pin_rounded
                                : Icons.push_pin_outlined,
                          ),
                        ),
                      ],
                    ),
                    if (school.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        affiliation,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: PeachTalkColors.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 3),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            summary.lastMessagePreview == null
                                ? '대화를 시작해 보세요.'
                                : formatMessagePreview(
                                    summary.lastMessagePreview!,
                                  ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: summary.unreadCount > 0
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: summary.unreadCount > 0
                                  ? PeachTalkColors.textPrimary
                                  : PeachTalkColors.textSecondary,
                            ),
                          ),
                        ),
                        if (summary.unreadCount > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            constraints: const BoxConstraints(minWidth: 22),
                            decoration: BoxDecoration(
                              color: PeachTalkColors.unreadRed,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              summary.unreadCount > 99
                                  ? '99+'
                                  : '${summary.unreadCount}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (hasStatus) ...[
                      const SizedBox(height: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: PeachTalkColors.statusPillBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: PeachTalkColors.borderSubtle,
                          ),
                        ),
                        child: Text(
                          student.statusMessage,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: PeachTalkColors.textSecondary,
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
    );
  }
}

class _EmptyChatSelectionPane extends StatelessWidget {
  const _EmptyChatSelectionPane();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: PeachTalkColors.chatCanvas,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: PeachTalkColors.pinkSoft,
                shape: BoxShape.circle,
                border: Border.all(
                  color: PeachTalkColors.pinkPrimary.withValues(alpha: 0.4),
                ),
              ),
              child: const Icon(
                Icons.chat_bubble_outline_rounded,
                size: 30,
                color: PeachTalkColors.pinkDeep,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '대화할 학생을 선택해 주세요.',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: PeachTalkColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              '학생 얼굴을 누르면 프로필과 기억 메모를 직접 수정할 수 있습니다.',
              style: TextStyle(
                fontSize: 12.5,
                color: PeachTalkColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _formatKoreanTime(DateTime utcTime) {
  final local = utcTime.toLocal();
  final period = local.hour < 12 ? '오전' : '오후';
  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  return '$period $hour12:$minute';
}
