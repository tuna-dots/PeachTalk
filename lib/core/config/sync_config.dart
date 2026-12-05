enum SyncBackend {
  none,
  supabase,
  gdrive;

  static SyncBackend parse(String value) {
    return switch (value.trim().toLowerCase()) {
      'supabase' => SyncBackend.supabase,
      'gdrive' => SyncBackend.gdrive,
      _ => SyncBackend.none,
    };
  }
}

abstract final class SyncConfig {
  static const backendName = String.fromEnvironment(
    'SYNC_BACKEND',
    defaultValue: 'none',
  );

  static final SyncBackend backend = SyncBackend.parse(backendName);
}

final SyncBackend configuredSyncBackend = SyncConfig.backend;

const configuredSupabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: '',
);

const configuredSupabaseAnonKey = String.fromEnvironment(
  'SUPABASE_ANON_KEY',
  defaultValue: '',
);
