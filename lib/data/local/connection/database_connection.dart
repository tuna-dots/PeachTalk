import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

QueryExecutor openNativeConnection() {
  return LazyDatabase(() async {
    final databaseFile = await resolvePeachTalkDatabaseFile();
    return NativeDatabase.createInBackground(databaseFile);
  });
}

Future<File> resolvePeachTalkDatabaseFile() async {
  final supportDirectory = await getApplicationSupportDirectory();
  return File(path.join(supportDirectory.path, 'peachtalk.sqlite'));
}

QueryExecutor openInMemoryConnection() => NativeDatabase.memory();
