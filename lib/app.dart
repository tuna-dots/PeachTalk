import 'package:material_ui/material_ui.dart';
import 'core/theme/peachtalk_theme.dart';
import 'features/students/student_list_screen.dart';

class PeachTalkApp extends StatelessWidget {
  const PeachTalkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PeachTalk',
      debugShowCheckedModeBanner: false,
      theme: buildPeachTalkTheme(),
      home: const StudentListScreen(),
    );
  }
}
