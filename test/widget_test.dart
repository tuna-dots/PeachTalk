import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:peachtalk/app.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/local_providers.dart';
import 'package:peachtalk/data/local/seed/initial_seed.dart';
import 'package:peachtalk/features/students/student_list_screen.dart';
import 'package:peachtalk/features/students/teacher_profile_sheet.dart';

void main() {
  testWidgets('PeachTalkApp shows seeded students and saves teacher notes', (
    tester,
  ) async {
    final database = AppDatabase.inMemory();
    final repository = DriftRepository(database);
    await tester.runAsync(() => seedInitialDataIfEmpty(repository));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(database)],
        child: const PeachTalkApp(),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();

    expect(find.byType(StudentListScreen), findsOneWidget);
    expect(find.text('PeachTalk'), findsOneWidget);
    expect(find.text('학생 152명'), findsOneWidget);
    expect(find.text('히마리'), findsOneWidget);
    expect(find.text('히나타'), findsOneWidget);

    await tester.tap(find.text('밀레니엄'));
    await tester.pumpAndSettle();
    expect(find.text('히마리'), findsOneWidget);
    expect(find.text('히나타'), findsNothing);

    await tester.tap(find.text('전체'));
    await tester.pumpAndSettle();
    expect(find.text('히나타'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('아스나'),
      200,
      scrollable: find.descendant(
        of: find.byType(ListView).last,
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('아스나'), findsOneWidget);

    await tester.tap(find.byTooltip('선생님 소개 설정'));
    await tester.pumpAndSettle();

    expect(find.byType(TeacherProfileSheet), findsOneWidget);

    const sharedNotes = '커피와 전자기기를 좋아하는 선생님';
    await tester.enterText(
      find.widgetWithText(TextField, '선생님 소개 (신상 / 페르소나)'),
      sharedNotes,
    );
    await tester.tap(find.text('저장'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pumpAndSettle();

    final savedProfile = await tester.runAsync(repository.getTeacherProfile);
    expect(savedProfile?.sharedNotes, sharedNotes);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(database.close);
  });
}
