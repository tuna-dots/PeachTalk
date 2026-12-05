import 'package:drift/drift.dart';

class TeacherProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get displayName => text()();
  TextColumn get sharedNotes => text().withDefault(const Constant(''))();
  TextColumn get preferencesJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
