import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

final class VoiceTurnEntry {
  const VoiceTurnEntry({
    required this.id,
    required this.sender,
    required this.spokenText,
    required this.subtitleText,
    required this.createdAt,
  });

  final String id;
  final String sender;
  final String spokenText;
  final String subtitleText;
  final DateTime createdAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'sender': sender,
    'spokenText': spokenText,
    'subtitleText': subtitleText,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  factory VoiceTurnEntry.fromJson(Map<String, Object?> json) => VoiceTurnEntry(
    id: json['id'] as String,
    sender: json['sender'] as String,
    spokenText: json['spokenText'] as String? ?? '',
    subtitleText: json['subtitleText'] as String? ?? '',
    createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
  );
}

final class VoiceCallLogStore {
  VoiceCallLogStore({this.baseDir});

  static const int maxEntries = 60;
  final Directory? baseDir;

  Future<List<VoiceTurnEntry>> loadEntries(String studentId) async {
    final file = await _fileFor(studentId);
    if (!await file.exists()) return const <VoiceTurnEntry>[];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List<Object?>) return const <VoiceTurnEntry>[];
      return decoded
          .whereType<Map<String, Object?>>()
          .map(VoiceTurnEntry.fromJson)
          .toList(growable: false);
    } on Object {
      return const <VoiceTurnEntry>[];
    }
  }

  Future<void> saveEntries(
    String studentId,
    List<VoiceTurnEntry> entries,
  ) async {
    final file = await _fileFor(studentId);
    await file.parent.create(recursive: true);
    final retained = entries.length <= maxEntries
        ? entries
        : entries.sublist(entries.length - maxEntries);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode(retained.map((entry) => entry.toJson()).toList()),
      flush: true,
    );
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }

  Future<void> clearEntries(String studentId) async {
    final file = await _fileFor(studentId);
    if (await file.exists()) await file.delete();
  }

  Future<File> _fileFor(String studentId) async {
    final root = baseDir ?? await getApplicationSupportDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return File(path.join(root.path, 'voice_call_logs', '$safeId.json'));
  }
}
