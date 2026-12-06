import 'package:drift/drift.dart';

import 'connection/database_connection.dart';
import 'daos/peachtalk_dao.dart';
import 'tables/messages_table.dart';
import 'tables/student_memories_table.dart';
import 'tables/students_table.dart';
import 'tables/sync_outbox_table.dart';
import 'tables/teacher_profile_table.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [Students, Messages, StudentMemories, TeacherProfiles, SyncOutbox],
  daos: [PeachTalkDao],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : isInMemory = false,
      super(executor ?? openNativeConnection());

  AppDatabase.inMemory() : isInMemory = true, super(openInMemoryConnection());

  final bool isInMemory;

  @override
  int get schemaVersion => 5;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(students, students.school);
        await m.addColumn(students, students.club);
        await m.addColumn(students, students.fanonMemePrompt);
      }
      if (from < 3) {
        await m.addColumn(students, students.isPinned);
      }
      if (from < 4) {
        await m.addColumn(students, students.moodState);
        await m.addColumn(students, students.moodNote);
      }
      if (from < 5) {
        await m.addColumn(teacherProfiles, teacherProfiles.preferencesJson);
      }
    },
    beforeOpen: (details) async {
      if (!isInMemory) {
        await customStatement('PRAGMA busy_timeout = 8000');
        final row = await customSelect(
          'PRAGMA journal_mode',
        ).getSingleOrNull();
        final currentMode = row?.data.values.firstOrNull
            ?.toString()
            .toLowerCase();
        if (currentMode != 'wal') {
          await customStatement('PRAGMA journal_mode = WAL');
        }
        await customStatement('PRAGMA synchronous = NORMAL');
      }
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );
}
