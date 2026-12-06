import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_database.dart';
import 'connection/database_connection.dart';
import 'drift_repository.dart';
import 'models/local_models.dart';
import 'seed/initial_seed.dart';

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase();
  ref.onDispose(database.close);
  return database;
});

final crossWindowDbRefreshProvider = Provider<Timer?>((ref) {
  final supportsSeparateProcesses = Platform.isWindows || Platform.isMacOS;
  if (!supportsSeparateProcesses ||
      Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }

  final database = ref.watch(appDatabaseProvider);
  File? cachedDatabaseFile;
  String? previousSignature;
  var checking = false;

  Future<void> checkForChanges() async {
    if (checking) return;
    checking = true;
    try {
      final databaseFile =
          cachedDatabaseFile ??= await resolvePeachTalkDatabaseFile();
      final walFile = File('${databaseFile.path}-wal');
      final databaseStat = await databaseFile.stat();
      final walStat = await walFile.stat();
      final signature =
          '${databaseStat.modified.microsecondsSinceEpoch}:${databaseStat.size}:'
          '${walStat.modified.microsecondsSinceEpoch}:${walStat.size}';
      if (previousSignature != null && signature != previousSignature) {
        database.markTablesUpdated({
          database.messages,
          database.students,
          database.studentMemories,
          database.teacherProfiles,
        });
      }
      previousSignature = signature;
    } on Object {
      // The database or WAL can briefly be absent while SQLite initializes.
    } finally {
      checking = false;
    }
  }

  unawaited(checkForChanges());
  final timer = Timer.periodic(
    const Duration(milliseconds: 1500),
    (_) => unawaited(checkForChanges()),
  );
  ref.onDispose(timer.cancel);
  return timer;
});

final driftRepositoryProvider = Provider<DriftRepository>((ref) {
  return DriftRepository(ref.watch(appDatabaseProvider));
});

final initialSeedProvider = FutureProvider<void>((ref) async {
  await seedInitialDataIfEmpty(ref.watch(driftRepositoryProvider));
});

final studentSummariesProvider = StreamProvider<List<StudentSummary>>((ref) {
  return ref.watch(driftRepositoryProvider).watchStudentSummaries();
});

final teacherProfileProvider = StreamProvider<TeacherProfile?>((ref) {
  return ref.watch(driftRepositoryProvider).watchTeacherProfile();
});
