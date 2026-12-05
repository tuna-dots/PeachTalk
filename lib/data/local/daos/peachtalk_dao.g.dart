// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'peachtalk_dao.dart';

// ignore_for_file: type=lint
mixin _$PeachTalkDaoMixin on DatabaseAccessor<AppDatabase> {
  $StudentsTable get students => attachedDatabase.students;
  $MessagesTable get messages => attachedDatabase.messages;
  $StudentMemoriesTable get studentMemories => attachedDatabase.studentMemories;
  $TeacherProfilesTable get teacherProfiles => attachedDatabase.teacherProfiles;
  $SyncOutboxTable get syncOutbox => attachedDatabase.syncOutbox;
  PeachTalkDaoManager get managers => PeachTalkDaoManager(this);
}

class PeachTalkDaoManager {
  final _$PeachTalkDaoMixin _db;
  PeachTalkDaoManager(this._db);
  $$StudentsTableTableManager get students =>
      $$StudentsTableTableManager(_db.attachedDatabase, _db.students);
  $$MessagesTableTableManager get messages =>
      $$MessagesTableTableManager(_db.attachedDatabase, _db.messages);
  $$StudentMemoriesTableTableManager get studentMemories =>
      $$StudentMemoriesTableTableManager(
        _db.attachedDatabase,
        _db.studentMemories,
      );
  $$TeacherProfilesTableTableManager get teacherProfiles =>
      $$TeacherProfilesTableTableManager(
        _db.attachedDatabase,
        _db.teacherProfiles,
      );
  $$SyncOutboxTableTableManager get syncOutbox =>
      $$SyncOutboxTableTableManager(_db.attachedDatabase, _db.syncOutbox);
}
