import 'package:drift/drift.dart';

import 'students_table.dart';

@TableIndex(name: 'idx_messages_student_created', columns: {#studentId, #createdAt})
@TableIndex(
  name: 'idx_messages_unread',
  columns: {#studentId, #sender, #isRead, #isDeleted},
)
class Messages extends Table {
  TextColumn get id => text()();
  TextColumn get studentId => text().references(Students, #id)();
  TextColumn get sender => text()();
  TextColumn get content => text()();
  TextColumn get choicesJson => text().nullable()();
  BoolColumn get isRead => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
