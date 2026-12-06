import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/launch_config.dart';
import 'core/theme/peachtalk_theme.dart';
import 'core/widgets/desktop_text_shortcuts.dart';
import 'data/local/local_providers.dart';
import 'data/sync/sync_providers.dart';
import 'features/chat/chat_providers.dart';
import 'features/chat/chat_room_screen.dart';
import 'features/groups/group_chat_providers.dart';
import 'features/groups/group_chat_room_screen.dart';
import 'features/settings/settings_providers.dart';
import 'features/students/student_list_screen.dart';

class PeachTalkApp extends StatelessWidget {
  const PeachTalkApp({
    super.key,
    this.launchConfig = const PeachTalkLaunchConfig(),
  });

  final PeachTalkLaunchConfig launchConfig;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PeachTalk',
      debugShowCheckedModeBanner: false,
      theme: buildPeachTalkTheme(),
      builder: (context, child) => DesktopTextShortcuts(
        child: child ?? const SizedBox.shrink(),
      ),
      home: switch (launchConfig) {
        PeachTalkLaunchConfig(chatStudentId: final studentId?) =>
          _StandaloneChatWindowShell(studentId: studentId),
        PeachTalkLaunchConfig(tempStudentId: final studentId?) =>
          _StandaloneTempChatWindowShell(studentId: studentId),
        PeachTalkLaunchConfig(groupChatId: final groupId?) =>
          _StandaloneGroupChatWindowShell(groupId: groupId),
        _ => const StudentListScreen(),
      },
    );
  }
}

class _StandaloneChatWindowShell extends ConsumerWidget {
  const _StandaloneChatWindowShell({required this.studentId});

  final String studentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(aiSettingsControllerProvider);
    ref.watch(syncControllerProvider);
    ref.watch(crossWindowDbRefreshProvider);
    return ChatRoomScreen(studentId: studentId, standaloneWindow: true);
  }
}

class _StandaloneGroupChatWindowShell extends ConsumerWidget {
  const _StandaloneGroupChatWindowShell({required this.groupId});

  final String groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(aiSettingsControllerProvider);
    ref.watch(syncControllerProvider);
    ref.watch(crossWindowDbRefreshProvider);
    ref.watch(groupChatStoreProvider);
    return GroupChatRoomScreen(groupId: groupId, standaloneWindow: true);
  }
}

class _StandaloneTempChatWindowShell extends ConsumerStatefulWidget {
  const _StandaloneTempChatWindowShell({required this.studentId});

  final String studentId;

  @override
  ConsumerState<_StandaloneTempChatWindowShell> createState() =>
      _StandaloneTempChatWindowShellState();
}

class _StandaloneTempChatWindowShellState
    extends ConsumerState<_StandaloneTempChatWindowShell> {
  late final String _sessionId;

  @override
  void initState() {
    super.initState();
    _sessionId = ref
        .read(chatControllerProvider.notifier)
        .createTemporarySession(widget.studentId);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(aiSettingsControllerProvider);
    ref.watch(syncControllerProvider);
    ref.watch(crossWindowDbRefreshProvider);
    return ChatRoomScreen(
      studentId: widget.studentId,
      temporarySessionId: _sessionId,
      standaloneWindow: true,
    );
  }
}
