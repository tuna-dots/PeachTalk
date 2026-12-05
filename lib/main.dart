import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'features/proactive/background_proactive_runner.dart';

@pragma('vm:entry-point')
Future<void> proactiveBackgroundMain() => runAndroidBackgroundProactiveCheck();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PeachTalkApp()));
}
