import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_database.dart';
import 'drift_repository.dart';
import 'models/local_models.dart';
import 'seed/initial_seed.dart';

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase();
  ref.onDispose(database.close);
  return database;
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
