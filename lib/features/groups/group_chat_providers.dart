import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/group_chat_store.dart';
import 'group_chat_controller.dart';

final groupChatStoreProvider = Provider<GroupChatStore>((ref) {
  final store = GroupChatStore();
  Timer? refreshTimer;
  if ((Platform.isWindows || Platform.isMacOS) &&
      !Platform.environment.containsKey('FLUTTER_TEST')) {
    refreshTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      unawaited(store.refreshFromDisk());
    });
  }
  ref.onDispose(() => refreshTimer?.cancel());
  return store;
});

final groupChatRoomsProvider = StreamProvider<List<GroupChatRoom>>((ref) {
  return ref.watch(groupChatStoreProvider).watchRooms();
});

final groupChatMessagesProvider =
    StreamProvider.family<List<GroupChatMessage>, String>((ref, groupId) {
      return ref.watch(groupChatStoreProvider).watchMessages(groupId);
    });

class ActiveGroupChatIdNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void setGroupId(String? groupId) => state = groupId;
}

final activeGroupChatIdProvider =
    NotifierProvider<ActiveGroupChatIdNotifier, String?>(
      ActiveGroupChatIdNotifier.new,
    );

final groupChatControllerProvider =
    NotifierProvider<GroupChatController, GroupChatUiState>(
      GroupChatController.new,
    );

final groupBackgroundChatterRunnerProvider = Provider<Timer?>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return null;

  var cycleRunning = false;
  Future<void> runCycle() async {
    if (cycleRunning) return;
    cycleRunning = true;
    try {
      await ref
          .read(groupChatControllerProvider.notifier)
          .runBackgroundAutoChatterCycle();
    } finally {
      cycleRunning = false;
    }
  }

  final timer = Timer.periodic(
    const Duration(minutes: 15),
    (_) => unawaited(runCycle()),
  );
  ref.onDispose(timer.cancel);
  return timer;
});
