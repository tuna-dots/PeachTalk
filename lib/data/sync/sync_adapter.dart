export '../local/models/local_models.dart'
    show SyncDeltaBatch, SyncOutboxEntry;

import '../local/models/local_models.dart';

abstract interface class SyncAdapter {
  String get backendId;

  Future<bool> isAuthenticated();

  Future<SyncPushResult> pushOutbox(List<SyncOutboxEntry> entries);

  Future<SyncDeltaBatch> pullDelta({String? cursor});
}

final class SyncPushResult {
  const SyncPushResult({
    required this.maxAcknowledgedSeq,
    this.cursor,
  });

  final int maxAcknowledgedSeq;
  final String? cursor;
}
