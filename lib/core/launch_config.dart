final class PeachTalkLaunchConfig {
  const PeachTalkLaunchConfig({
    this.chatStudentId,
    this.tempStudentId,
    this.groupChatId,
    this.windowTitle,
  });

  final String? chatStudentId;
  final String? tempStudentId;
  final String? groupChatId;
  final String? windowTitle;

  factory PeachTalkLaunchConfig.parse(List<String> args) {
    String? valueAfter(String flag) {
      final index = args.indexOf(flag);
      if (index < 0 || index + 1 >= args.length) return null;
      final value = args[index + 1].trim();
      return value.isEmpty || value.startsWith('--') ? null : value;
    }

    return PeachTalkLaunchConfig(
      chatStudentId: valueAfter('--chat'),
      tempStudentId: valueAfter('--temp-student'),
      groupChatId: valueAfter('--group'),
      windowTitle: valueAfter('--title'),
    );
  }
}
