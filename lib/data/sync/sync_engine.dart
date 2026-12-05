import '../llm/secure_credential_store.dart';
import '../local/drift_repository.dart';
import '../../features/chat/sticker_catalog.dart';
import 'sync_adapter.dart';

final class SyncRunResult {
  const SyncRunResult({
    required this.ran,
    required this.pushedCount,
    required this.pulledCount,
    this.cursor,
    this.message,
    this.newUnreadStudentMessages = const [],
    this.readStudentIds = const {},
  });

  final bool ran;
  final int pushedCount;
  final int pulledCount;
  final String? cursor;
  final String? message;
  final List<SyncedStudentAlert> newUnreadStudentMessages;
  final Set<String> readStudentIds;
}

final class SyncedStudentAlert {
  const SyncedStudentAlert({
    required this.studentId,
    required this.preview,
    this.notificationBody,
  });

  final String studentId;
  final String preview;
  final String? notificationBody;

  String get effectiveNotificationBody =>
      notificationBody == null || notificationBody!.trim().isEmpty
      ? preview
      : notificationBody!;
}

final class SyncEngine {
  SyncEngine({
    required this._repository,
    required this._adapter,
    required this._cursorStore,
    int batchSize = 100,
  }) : batchSize = batchSize > 0 ? batchSize : 100;

  final DriftRepository _repository;
  final SyncAdapter _adapter;
  final SecureKeyValueStore _cursorStore;
  final int batchSize;
  Future<SyncRunResult>? _inFlight;

  Future<SyncRunResult> syncNow() {
    final running = _inFlight;
    if (running != null) return running;
    final future = _run();
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
  }

  Future<SyncRunResult> _run() async {
    if (!await _adapter.isAuthenticated()) {
      return const SyncRunResult(
        ran: false,
        pushedCount: 0,
        pulledCount: 0,
        message: '동기화가 비활성화되어 있거나 로그인되어 있지 않습니다.',
      );
    }

    final cursorKey = 'peachtalk_sync_cursor_${_adapter.backendId}';
    final lastCursor = await _cursorStore.read(cursorKey);
    final isInitialSync = lastCursor == null || lastCursor.isEmpty;

    var pushedCount = 0;
    var pulledCount = 0;
    String? nextCursor;
    final newUnreadStudentMessages = <SyncedStudentAlert>[];
    final readStudentIds = <String>{};

    Future<void> pushPending() async {
      while (true) {
        final batch = await _repository.fetchPendingOutbox(limit: batchSize);
        if (batch.isEmpty) break;
        final result = await _adapter.pushOutbox(batch);
        if (result.maxAcknowledgedSeq <= 0) break;
        await _repository.deleteOutboxEntriesThrough(result.maxAcknowledgedSeq);
        pushedCount += batch
            .where((entry) => entry.seq <= result.maxAcknowledgedSeq)
            .length;
      }
    }

    Future<void> pullUpdates() async {
      final delta = await _adapter.pullDelta(cursor: lastCursor);
      for (final message in delta.messages) {
        final studentId = message['student_id'];
        if (studentId is String &&
            message['sender'] == 'student' &&
            message['is_read'] == true &&
            message['is_deleted'] != true) {
          readStudentIds.add(studentId);
        }
      }
      if (!isInitialSync) {
        final now = DateTime.now().toUtc();
        final cutoff = now.subtract(const Duration(minutes: 30));
        final candidates =
            <
              ({
                String id,
                String studentId,
                String preview,
                DateTime createdAt,
              })
            >[];
        for (final message in delta.messages) {
          final id = message['id'];
          final studentId = message['student_id'];
          final preview = message['content'];
          final createdAtValue = message['created_at'];
          final createdAt = createdAtValue is DateTime
              ? createdAtValue.toUtc()
              : createdAtValue is String
              ? DateTime.tryParse(createdAtValue)?.toUtc()
              : null;
          if (id is! String ||
              studentId is! String ||
              preview is! String ||
              message['sender'] != 'student' ||
              message['is_deleted'] == true ||
              message['is_read'] == true ||
              createdAt == null ||
              createdAt.isBefore(cutoff) ||
              createdAt.isAfter(now)) {
            continue;
          }
          candidates.add((
            id: id,
            studentId: studentId,
            preview: preview,
            createdAt: createdAt,
          ));
        }
        final existingIds = await _repository.findExistingMessageIds(
          candidates.map((candidate) => candidate.id),
        );
        final messagesByStudent =
            <String, List<({String preview, DateTime createdAt})>>{};
        for (final candidate in candidates) {
          if (existingIds.contains(candidate.id)) continue;
          messagesByStudent.putIfAbsent(candidate.studentId, () => []).add((
            preview: candidate.preview,
            createdAt: candidate.createdAt,
          ));
        }
        newUnreadStudentMessages.addAll(
          messagesByStudent.entries.map((entry) {
            entry.value.sort((a, b) => a.createdAt.compareTo(b.createdAt));
            final previews = entry.value
                .map((message) => formatMessagePreview(message.preview))
                .toList(growable: false);
            return SyncedStudentAlert(
              studentId: entry.key,
              preview: previews.last,
              notificationBody: previews.join('\n'),
            );
          }),
        );
      }
      await _repository.applyRemoteChanges(delta);
      nextCursor = delta.cursor;
      if (nextCursor != null && nextCursor!.isNotEmpty) {
        await _cursorStore.write(cursorKey, nextCursor!);
      }
      pulledCount =
          delta.students.length +
          delta.messages.length +
          delta.studentMemories.length +
          delta.teacherProfiles.length;
    }

    if (isInitialSync) {
      await pullUpdates();
      await pushPending();
    } else {
      await pushPending();
      await pullUpdates();
    }

    return SyncRunResult(
      ran: true,
      pushedCount: pushedCount,
      pulledCount: pulledCount,
      cursor: nextCursor ?? lastCursor,
      newUnreadStudentMessages: newUnreadStudentMessages,
      readStudentIds: readStudentIds,
    );
  }
}
