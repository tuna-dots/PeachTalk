import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/launch_config.dart';
import 'features/proactive/background_proactive_runner.dart';

@pragma('vm:entry-point')
Future<void> proactiveBackgroundMain() => runAndroidBackgroundProactiveCheck();

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    ProviderScope(
      child: PeachTalkApp(launchConfig: PeachTalkLaunchConfig.parse(args)),
    ),
  );
}
