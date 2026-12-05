import 'package:drift/drift.dart';

class Students extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get school => text().withDefault(const Constant(''))();
  TextColumn get club => text().withDefault(const Constant(''))();
  TextColumn get statusMessage => text().withDefault(const Constant(''))();
  TextColumn get avatarPath => text().withDefault(const Constant(''))();
  TextColumn get systemPrompt => text()();
  TextColumn get typingStyle => text().withDefault(const Constant(''))();
  TextColumn get fanonMemePrompt => text().withDefault(const Constant(''))();
  TextColumn get moodState => text().withDefault(const Constant('평온'))();
  TextColumn get moodNote => text().withDefault(const Constant(''))();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
