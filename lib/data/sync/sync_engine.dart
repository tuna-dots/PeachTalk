import '../llm/secure_credential_store.dart';
import '../local/drift_repository.dart';
import 'sync_adapter.dart';

final class SyncRunResult {
  const SyncRunResult({
    required this.ran,
    required this.pushedCount,
    required this.pulledCount,
    this.cursor,
    this.message,
  });

  final bool ran;
  final int pushedCount;
  final int pulledCount;
  final String? cursor;
  final String? message;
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
      await _repository.applyRemoteChanges(delta);
      nextCursor = delta.cursor;
      if (nextCursor != null && nextCursor!.isNotEmpty) {
        await _cursorStore.write(cursorKey, nextCursor!);
      }
      pulledCount = delta.students.length +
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
    );
  }
}
