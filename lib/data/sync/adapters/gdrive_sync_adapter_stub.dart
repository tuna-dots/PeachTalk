import '../sync_adapter.dart';

/// Extension point for a future community adapter backed by Drive's
/// appDataFolder. It deliberately performs no authentication or I/O today.
final class GoogleDriveSyncAdapterStub implements SyncAdapter {
  @override
  String get backendId => 'gdrive';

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
