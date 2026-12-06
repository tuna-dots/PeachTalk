import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

final class GroupChatRoom {
  const GroupChatRoom({
    required this.id,
    required this.title,
    required this.clubLabel,
    required this.memberStudentIds,
    required this.isPinned,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.lastMessagePreview,
    this.lastMessageSenderName,
    this.lastMessageAtUtc,
    required this.unreadCount,
    required this.lastMemorySyncMessageCount,
    this.memoryText = '',
    this.relationshipNotes = '',
    this.autoChatterEnabled = true,
  });

  final String id;
  final String title;
  final String clubLabel;
  final List<String> memberStudentIds;
  final bool isPinned;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final String? lastMessagePreview;
  final String? lastMessageSenderName;
  final DateTime? lastMessageAtUtc;
  final int unreadCount;
  final int lastMemorySyncMessageCount;
  final String memoryText;
  final String relationshipNotes;
  final bool autoChatterEnabled;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'clubLabel': clubLabel,
    'memberStudentIds': memberStudentIds,
    'isPinned': isPinned,
    'createdAtUtc': createdAtUtc.toUtc().toIso8601String(),
    'updatedAtUtc': updatedAtUtc.toUtc().toIso8601String(),
    'lastMessagePreview': lastMessagePreview,
    'lastMessageSenderName': lastMessageSenderName,
    'lastMessageAtUtc': lastMessageAtUtc?.toUtc().toIso8601String(),
    'unreadCount': unreadCount,
    'lastMemorySyncMessageCount': lastMemorySyncMessageCount,
    'memoryText': memoryText,
    'relationshipNotes': relationshipNotes,
    'autoChatterEnabled': autoChatterEnabled,
  };

  factory GroupChatRoom.fromJson(Map<String, Object?> json) => GroupChatRoom(
    id: json['id'] as String,
    title: json['title'] as String? ?? '',
    clubLabel: json['clubLabel'] as String? ?? '',
    memberStudentIds: (json['memberStudentIds'] as List<Object?>? ?? const [])
        .whereType<String>()
        .toList(growable: false),
    isPinned: json['isPinned'] as bool? ?? false,
    createdAtUtc: DateTime.parse(json['createdAtUtc'] as String).toUtc(),
    updatedAtUtc: DateTime.parse(json['updatedAtUtc'] as String).toUtc(),
    lastMessagePreview: json['lastMessagePreview'] as String?,
    lastMessageSenderName: json['lastMessageSenderName'] as String?,
    lastMessageAtUtc: json['lastMessageAtUtc'] == null
        ? null
        : DateTime.parse(json['lastMessageAtUtc'] as String).toUtc(),
    unreadCount: json['unreadCount'] as int? ?? 0,
    lastMemorySyncMessageCount:
        json['lastMemorySyncMessageCount'] as int? ?? 0,
    memoryText: json['memoryText'] as String? ?? '',
    relationshipNotes: json['relationshipNotes'] as String? ?? '',
    autoChatterEnabled: json['autoChatterEnabled'] as bool? ?? true,
  );

  GroupChatRoom copyWith({
    String? title,
    String? clubLabel,
    List<String>? memberStudentIds,
    bool? isPinned,
    DateTime? updatedAtUtc,
    String? lastMessagePreview,
    String? lastMessageSenderName,
    DateTime? lastMessageAtUtc,
    int? unreadCount,
    int? lastMemorySyncMessageCount,
    String? memoryText,
    String? relationshipNotes,
    bool? autoChatterEnabled,
    bool clearLastMessage = false,
  }) => GroupChatRoom(
    id: id,
    title: title ?? this.title,
    clubLabel: clubLabel ?? this.clubLabel,
    memberStudentIds: memberStudentIds ?? this.memberStudentIds,
    isPinned: isPinned ?? this.isPinned,
    createdAtUtc: createdAtUtc,
    updatedAtUtc: updatedAtUtc ?? this.updatedAtUtc,
    lastMessagePreview: clearLastMessage
        ? null
        : lastMessagePreview ?? this.lastMessagePreview,
    lastMessageSenderName: clearLastMessage
        ? null
        : lastMessageSenderName ?? this.lastMessageSenderName,
    lastMessageAtUtc: clearLastMessage
        ? null
        : lastMessageAtUtc ?? this.lastMessageAtUtc,
    unreadCount: unreadCount ?? this.unreadCount,
    lastMemorySyncMessageCount:
        lastMemorySyncMessageCount ?? this.lastMemorySyncMessageCount,
    memoryText: memoryText ?? this.memoryText,
    relationshipNotes: relationshipNotes ?? this.relationshipNotes,
    autoChatterEnabled: autoChatterEnabled ?? this.autoChatterEnabled,
  );
}

final class GroupChatMessage {
  const GroupChatMessage({
    required this.id,
    required this.groupId,
    required this.sender,
    this.senderStudentId,
    required this.senderName,
    required this.content,
    required this.createdAtUtc,
  });

  final String id;
  final String groupId;
  final String sender;
  final String? senderStudentId;
  final String senderName;
  final String content;
  final DateTime createdAtUtc;

  Map<String, Object?> toJson() => {
    'id': id,
    'groupId': groupId,
    'sender': sender,
    'senderStudentId': senderStudentId,
    'senderName': senderName,
    'content': content,
    'createdAtUtc': createdAtUtc.toUtc().toIso8601String(),
  };

  factory GroupChatMessage.fromJson(Map<String, Object?> json) =>
      GroupChatMessage(
        id: json['id'] as String,
        groupId: json['groupId'] as String,
        sender: json['sender'] as String,
        senderStudentId: json['senderStudentId'] as String?,
        senderName: json['senderName'] as String? ?? '',
        content: json['content'] as String? ?? '',
        createdAtUtc: DateTime.parse(json['createdAtUtc'] as String).toUtc(),
      );

  GroupChatMessage copyWith({
    String? id,
    String? groupId,
    String? sender,
    String? senderStudentId,
    String? senderName,
    String? content,
    DateTime? createdAtUtc,
  }) => GroupChatMessage(
    id: id ?? this.id,
    groupId: groupId ?? this.groupId,
    sender: sender ?? this.sender,
    senderStudentId: senderStudentId ?? this.senderStudentId,
    senderName: senderName ?? this.senderName,
    content: content ?? this.content,
    createdAtUtc: createdAtUtc ?? this.createdAtUtc,
  );
}

final class GroupChatStore {
  GroupChatStore({this.baseDir});

  final Directory? baseDir;
  final _roomsChanged = StreamController<List<GroupChatRoom>>.broadcast();
  final Map<String, StreamController<List<GroupChatMessage>>> _messageChanges =
      {};
  Future<void> _writeTail = Future.value();
  String? _diskSignature;
  Directory? _cachedRoot;
  bool _refreshing = false;

  Stream<List<GroupChatRoom>> watchRooms() => Stream<List<GroupChatRoom>>.multi(
    (controller) async {
      controller.add(await _loadRooms());
      final subscription = _roomsChanged.stream.listen(
        controller.add,
        onError: controller.addError,
      );
      controller.onCancel = subscription.cancel;
    },
    isBroadcast: true,
  );

  Stream<List<GroupChatMessage>> watchMessages(String groupId) =>
      Stream<List<GroupChatMessage>>.multi(
        (controller) async {
          controller.add(await _loadMessages(groupId));
          final subscription = _messageController(groupId).stream.listen(
            controller.add,
            onError: controller.addError,
          );
          controller.onCancel = subscription.cancel;
        },
        isBroadcast: true,
      );

  Future<void> refreshFromDisk() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final root = await _root();
      if (!await root.exists()) return;
      final entries = await root.list().where((entry) => entry is File).toList();
      final stats = await Future.wait(entries.map((entry) => entry.stat()));
      final signature = List.generate(
        entries.length,
        (i) => '${entries[i].path}:${stats[i].size}:${stats[i].modified.microsecondsSinceEpoch}',
      )..sort();
      final next = signature.join('|');
      if (_diskSignature == null) {
        _diskSignature = next;
        return;
      }
      if (next == _diskSignature) return;
      _diskSignature = next;
      _roomsChanged.add(await _loadRooms());
      for (final entry in _messageChanges.entries) {
        entry.value.add(await _loadMessages(entry.key));
      }
    } on Object catch (_) {
      // Ignore transient cross-process file system errors.
    } finally {
      _refreshing = false;
    }
  }

  Future<GroupChatRoom> createRoom({
    required String title,
    String clubLabel = '',
    required List<String> memberStudentIds,
    String relationshipNotes = '',
  }) async {
    late GroupChatRoom created;
    await _serial(() async {
      final rooms = await _loadRooms();
      final now = DateTime.now().toUtc();
      created = GroupChatRoom(
        id: const Uuid().v4(),
        title: title.trim(),
        clubLabel: clubLabel.trim(),
        memberStudentIds: _uniqueIds(memberStudentIds),
        isPinned: false,
        createdAtUtc: now,
        updatedAtUtc: now,
        unreadCount: 0,
        lastMemorySyncMessageCount: 0,
        relationshipNotes: relationshipNotes,
      );
      await _saveRooms([...rooms, created]);
    });
    return created;
  }

  Future<void> renameRoom(String groupId, String title) =>
      _updateRoom(groupId, (room) => room.copyWith(title: title.trim()));

  Future<void> updateMembers(String groupId, List<String> memberStudentIds) =>
      _updateRoom(
        groupId,
        (room) => room.copyWith(memberStudentIds: _uniqueIds(memberStudentIds)),
      );

  Future<void> togglePinned(String groupId) => _updateRoom(
    groupId,
    (room) => room.copyWith(isPinned: !room.isPinned),
  );

  Future<void> deleteRoom(String groupId) => _serial(() async {
    final rooms = await _loadRooms();
    await _saveRooms(rooms.where((room) => room.id != groupId).toList());
    final file = await _messagesFile(groupId);
    if (await file.exists()) await file.delete();
    _messageController(groupId).add(const []);
  });

  Future<void> appendMessage(
    GroupChatMessage message, {
    bool incrementUnread = false,
  }) => _serial(() async {
    if (!const {'teacher', 'student', 'system'}.contains(message.sender)) {
      throw ArgumentError.value(message.sender, 'sender');
    }
    final messages = await _loadMessages(message.groupId);
    final updatedMessages = [...messages, message]..sort(_compareMessages);
    await _saveMessages(message.groupId, updatedMessages);
    final rooms = await _loadRooms();
    final index = rooms.indexWhere((room) => room.id == message.groupId);
    if (index < 0) throw StateError('Group room not found: ${message.groupId}');
    rooms[index] = rooms[index].copyWith(
      updatedAtUtc: message.createdAtUtc,
      lastMessagePreview: message.content,
      lastMessageSenderName: message.senderName,
      lastMessageAtUtc: message.createdAtUtc,
      unreadCount: rooms[index].unreadCount + (incrementUnread ? 1 : 0),
    );
    await _saveRooms(rooms);
    _messageController(message.groupId).add(updatedMessages);
  });

  Future<void> markRoomRead(String groupId) =>
      _updateRoom(groupId, (room) => room.copyWith(unreadCount: 0));

  Future<void> clearMessages(String groupId) => _serial(() async {
    await _saveMessages(groupId, const []);
    final rooms = await _loadRooms();
    final index = rooms.indexWhere((room) => room.id == groupId);
    if (index >= 0) {
      rooms[index] = rooms[index].copyWith(
        updatedAtUtc: DateTime.now().toUtc(),
        unreadCount: 0,
        lastMemorySyncMessageCount: 0,
        clearLastMessage: true,
      );
      await _saveRooms(rooms);
    }
    _messageController(groupId).add(const []);
  });

  Future<void> updateMemorySyncCount(String groupId, int messageCount) =>
      _updateRoom(
        groupId,
        (room) => room.copyWith(lastMemorySyncMessageCount: messageCount),
      );

  Future<void> updateRoomMemory(String groupId, String memoryText) =>
      _updateRoom(groupId, (room) => room.copyWith(memoryText: memoryText));

  Future<void> updateRoomRelationshipNotes(
    String groupId,
    String relationshipNotes,
  ) => _updateRoom(
    groupId,
    (room) => room.copyWith(relationshipNotes: relationshipNotes),
  );

  Future<void> setAutoChatterEnabled(String groupId, bool enabled) =>
      _updateRoom(
        groupId,
        (room) => room.copyWith(autoChatterEnabled: enabled),
      );

  Future<void> _updateRoom(
    String groupId,
    GroupChatRoom Function(GroupChatRoom) update,
  ) => _serial(() async {
    final rooms = await _loadRooms();
    final index = rooms.indexWhere((room) => room.id == groupId);
    if (index < 0) throw StateError('Group room not found: $groupId');
    rooms[index] = update(rooms[index]).copyWith(
      updatedAtUtc: DateTime.now().toUtc(),
    );
    await _saveRooms(rooms);
  });

  Future<void> _serial(Future<void> Function() operation) {
    final result = _writeTail.then((_) => operation());
    _writeTail = result.catchError((_) {});
    return result;
  }

  Future<List<GroupChatRoom>> _loadRooms() async {
    final file = await _indexFile();
    if (!await file.exists()) return <GroupChatRoom>[];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return <GroupChatRoom>[];
      final rooms = decoded
          .whereType<Map>()
          .map((json) => GroupChatRoom.fromJson(Map<String, Object?>.from(json)))
          .toList();
      rooms.sort(_compareRooms);
      return rooms;
    } catch (_) {
      return <GroupChatRoom>[];
    }
  }

  Future<List<GroupChatMessage>> _loadMessages(String groupId) async {
    final file = await _messagesFile(groupId);
    if (!await file.exists()) return <GroupChatMessage>[];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return <GroupChatMessage>[];
      final messages = decoded
          .whereType<Map>()
          .map(
            (json) => GroupChatMessage.fromJson(Map<String, Object?>.from(json)),
          )
          .toList();
      messages.sort(_compareMessages);
      return messages;
    } catch (_) {
      return <GroupChatMessage>[];
    }
  }

  Future<void> _saveRooms(List<GroupChatRoom> rooms) async {
    rooms.sort(_compareRooms);
    await _atomicWrite(
      await _indexFile(),
      jsonEncode(rooms.map((room) => room.toJson()).toList()),
    );
    _roomsChanged.add(List.unmodifiable(rooms));
  }

  Future<void> _saveMessages(
    String groupId,
    List<GroupChatMessage> messages,
  ) async => _atomicWrite(
    await _messagesFile(groupId),
    jsonEncode(messages.map((message) => message.toJson()).toList()),
  );

  Future<void> _atomicWrite(File file, String contents) async {
    await file.parent.create(recursive: true);
    final temporary = File(
      '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temporary.writeAsString(contents, flush: true);
    FileSystemException? lastError;
    StackTrace? lastStackTrace;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (await file.exists()) await file.delete();
        await temporary.rename(file.path);
        return;
      } on FileSystemException catch (error, stackTrace) {
        lastError = error;
        lastStackTrace = stackTrace;
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }
    try {
      if (await temporary.exists()) await temporary.delete();
    } on FileSystemException {
      // Best-effort cleanup.
    }
    Error.throwWithStackTrace(lastError!, lastStackTrace!);
  }

  Future<Directory> _root() async {
    final cached = _cachedRoot;
    if (cached != null) return cached;
    Directory base;
    if (baseDir != null) {
      base = baseDir!;
    } else if (Platform.environment.containsKey('FLUTTER_TEST')) {
      base = Directory.systemTemp;
    } else {
      try {
        base = await getApplicationSupportDirectory();
      } on Object {
        base = Directory.systemTemp;
      }
    }
    return _cachedRoot = Directory(path.join(base.path, 'group_chats'));
  }

  Future<File> _indexFile() async => File(path.join((await _root()).path, 'index.json'));
  Future<File> _messagesFile(String groupId) async => File(
    path.join(
      (await _root()).path,
      '${groupId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}.json',
    ),
  );

  StreamController<List<GroupChatMessage>> _messageController(String id) =>
      _messageChanges.putIfAbsent(
        id,
        () => StreamController<List<GroupChatMessage>>.broadcast(),
      );

  static List<String> _uniqueIds(List<String> ids) => ids
      .map((id) => id.trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList(growable: false);
}

int _compareRooms(GroupChatRoom a, GroupChatRoom b) {
  if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
  return b.updatedAtUtc.compareTo(a.updatedAtUtc);
}

int _compareMessages(GroupChatMessage a, GroupChatMessage b) {
  final time = a.createdAtUtc.compareTo(b.createdAtUtc);
  return time != 0 ? time : a.id.compareTo(b.id);
}
