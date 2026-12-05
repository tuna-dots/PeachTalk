import '../sync_adapter.dart';

final class NoopSyncAdapter implements SyncAdapter {
  @override
  String get backendId => 'none';

  @override
  Future<bool> isAuthenticated() => Future<bool>.value(false);

  @override
  Future<SyncPushResult> pushOutbox(List<SyncOutboxEntry> entries) async {
    return const SyncPushResult(maxAcknowledgedSeq: 0);
  }

  @override
  Future<SyncDeltaBatch> pullDelta({String? cursor}) async {
    return const SyncDeltaBatch();
  }
}
