import 'package:drift/drift.dart';

import 'students_table.dart';

class StudentMemories extends Table {
  TextColumn get studentId => text().references(Students, #id)();
  TextColumn get memoryText => text().withDefault(const Constant(''))();
  TextColumn get lastSummarizedMessageId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {studentId};
}
