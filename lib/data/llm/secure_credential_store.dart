import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/utils/id_generator.dart';
import '../voice/voice_settings.dart';

abstract interface class SecureKeyValueStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

final class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  FlutterSecureKeyValueStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: true),
            mOptions: MacOsOptions(usesDataProtectionKeychain: false),
          );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

final class InMemorySecureKeyValueStore implements SecureKeyValueStore {
  InMemorySecureKeyValueStore([Map<String, String>? initialValues])
    : _values = Map<String, String>.of(initialValues ?? const {});

  final Map<String, String> _values;

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

enum LlmProviderMode { mock, chatgptOAuth, byok, localCli }

enum ByokPreset {
  openai,
  claude,
  gemini,
  grok,
  openrouter,
  ollama,
  custom;

  String get defaultBaseUrl => switch (this) {
    openai => 'https://api.openai.com/v1',
    claude => 'https://api.anthropic.com/v1',
    gemini => 'https://generativelanguage.googleapis.com/v1beta/openai',
    grok => 'https://api.x.ai/v1',
    openrouter => 'https://openrouter.ai/api/v1',
    ollama => 'http://localhost:11434/v1',
    custom => '',
  };

  String get defaultModel => switch (this) {
    openai => 'gpt-4.1-mini',
    claude => 'claude-sonnet-5-5',
    gemini => 'gemini-2.5-flash',
    grok => 'grok-4.7',
    openrouter => 'openai/gpt-4.1-mini',
    ollama => 'llama3.2',
    custom => '',
  };

  String get displayName => switch (this) {
    openai => 'OpenAI',
    claude => 'Claude',
    gemini => 'Gemini',
    grok => 'Grok (xAI)',
    openrouter => 'OpenRouter',
    ollama => 'Ollama',
    custom => 'Custom',
  };

  bool get requiresApiKey => this != ollama;
}

enum LocalCliPreset {
  claude,
  codex,
  gemini,
  copilot,
  custom;

  String get displayName => switch (this) {
    claude => 'Claude Code CLI',
    codex => 'Codex CLI',
    gemini => 'Gemini CLI',
    copilot => 'GitHub Copilot CLI',
    custom => 'Custom CLI',
  };

  String get defaultExecutable => switch (this) {
    claude => 'claude',
    codex => 'codex',
    gemini => 'gemini',
    copilot => 'copilot',
    custom => '',
  };

  String get defaultArgs => switch (this) {
    claude => '-p --output-format text',
    codex => 'exec --skip-git-repo-check --sandbox read-only -',
    gemini => '-p "위 지침과 대화에 맞춰 반드시 JSON 객체만 출력해."',
    copilot || custom => '',
  };
}

final class LocalCliConfig {
  const LocalCliConfig({
    this.preset = LocalCliPreset.claude,
    this.executable = 'claude',
    this.arguments = '-p --output-format text',
    this.model = '',
  });

  final LocalCliPreset preset;
  final String executable;
  final String arguments;
  final String model;

  bool get isConfigured => executable.trim().isNotEmpty;

  Map<String, String> toJson() => {
    'preset': preset.name,
    'executable': executable,
    'arguments': arguments,
    'model': model,
  };
}

final class ChatGptOAuthCredentials {
  const ChatGptOAuthCredentials({
    required this.extAgentHostId,
    required this.clientId,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAtUtc,
    required this.model,
  });

  final String extAgentHostId;
  final String clientId;
  final String accessToken;
  final String refreshToken;
  final DateTime? expiresAtUtc;
  final String model;

  bool get isSignedIn => accessToken.isNotEmpty;

  bool isExpired(DateTime utcNow) =>
      expiresAtUtc != null && !expiresAtUtc!.isAfter(utcNow.toUtc());
}

final class ByokConfig {
  const ByokConfig({
    required this.preset,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
  });

  final ByokPreset preset;
  final String baseUrl;
  final String model;
  final String apiKey;

  bool get isConfigured =>
      baseUrl.isNotEmpty &&
      model.isNotEmpty &&
      (!preset.requiresApiKey || apiKey.isNotEmpty);
}

final class AiSettingsSnapshot {
  const AiSettingsSnapshot({
    required this.mode,
    required this.oauth,
    required this.byok,
    this.localCli = const LocalCliConfig(),
    this.showQuickReplyChoices = true,
    this.includeFanonMemes = false,
  });

  final LlmProviderMode mode;
  final ChatGptOAuthCredentials oauth;
  final ByokConfig byok;
  final LocalCliConfig localCli;
  final bool showQuickReplyChoices;
  final bool includeFanonMemes;
}

final class SecureCredentialStore {
  SecureCredentialStore(this._store, {IdGenerator? idGenerator})
    : _idGenerator = idGenerator ?? UuidV4Generator();

  static const _extAgentHostIdKey = 'peachtalk_chatgpt_ext_agent_host_id';
  static const _modeKey = 'peachtalk_llm_provider_mode';
  static const _clientIdKey = 'peachtalk_chatgpt_client_id';
  static const _accessTokenKey = 'peachtalk_chatgpt_access_token';
  static const _refreshTokenKey = 'peachtalk_chatgpt_refresh_token';
  static const _expiresAtKey = 'peachtalk_chatgpt_expires_at';
  static const _chatGptModelKey = 'peachtalk_chatgpt_model';
  static const _byokPresetKey = 'peachtalk_byok_preset';
  static const _byokBaseUrlKey = 'peachtalk_byok_base_url';
  static const _byokModelKey = 'peachtalk_byok_model';
  static const _byokApiKey = 'peachtalk_byok_api_key';
  static const _localCliConfigKey = 'peachtalk_local_cli_config_v1';
  static const _showQuickReplyChoicesKey = 'peachtalk_show_quick_reply_choices';
  static const _includeFanonMemesKey = 'peachtalk_include_fanon_memes';
  static const _voiceSettingsKey = 'peachtalk_voice_call_settings_v1';

  final SecureKeyValueStore _store;
  final IdGenerator _idGenerator;

  Future<String> getOrCreateExtAgentHostId() async {
    final existing = await _store.read(_extAgentHostIdKey);
    if (existing != null && existing.isNotEmpty) {
      if (existing.startsWith('urn:') || existing.startsWith('did:')) {
        return existing;
      }
      final normalized = 'urn:uuid:$existing';
      await _store.write(_extAgentHostIdKey, normalized);
      return normalized;
    }

    final generated = 'urn:uuid:${_idGenerator.generate()}';
    await _store.write(_extAgentHostIdKey, generated);
    return generated;
  }

  Future<AiSettingsSnapshot> loadSettings() async {
    final mode = _enumByName(
      LlmProviderMode.values,
      await _store.read(_modeKey),
      LlmProviderMode.mock,
    );
    final preset = _enumByName(
      ByokPreset.values,
      await _store.read(_byokPresetKey),
      ByokPreset.openai,
    );
    final expiresAtText = await _store.read(_expiresAtKey);
    final showQuickReplyChoicesText = await _store.read(
      _showQuickReplyChoicesKey,
    );
    final includeFanonMemesText = await _store.read(_includeFanonMemesKey);
    final localCli = _decodeLocalCliConfig(
      await _store.read(_localCliConfigKey),
    );

    return AiSettingsSnapshot(
      mode: mode,
      oauth: ChatGptOAuthCredentials(
        extAgentHostId: await getOrCreateExtAgentHostId(),
        clientId: await _store.read(_clientIdKey) ?? '',
        accessToken: await _store.read(_accessTokenKey) ?? '',
        refreshToken: await _store.read(_refreshTokenKey) ?? '',
        expiresAtUtc: expiresAtText == null
            ? null
            : DateTime.tryParse(expiresAtText)?.toUtc(),
        model: await _store.read(_chatGptModelKey) ?? '',
      ),
      byok: ByokConfig(
        preset: preset,
        baseUrl: await _store.read(_byokBaseUrlKey) ?? preset.defaultBaseUrl,
        model: await _store.read(_byokModelKey) ?? preset.defaultModel,
        apiKey: await _store.read(_byokApiKey) ?? '',
      ),
      localCli: localCli,
      showQuickReplyChoices: showQuickReplyChoicesText != 'false',
      includeFanonMemes: includeFanonMemesText == 'true',
    );
  }

  Future<void> saveMode(LlmProviderMode mode) =>
      _store.write(_modeKey, mode.name);

  Future<void> saveShowQuickReplyChoices(bool enabled) =>
      _store.write(_showQuickReplyChoicesKey, enabled ? 'true' : 'false');

  Future<void> saveIncludeFanonMemes(bool enabled) =>
      _store.write(_includeFanonMemesKey, enabled ? 'true' : 'false');

  Future<void> saveChatGptCredentials(
    ChatGptOAuthCredentials credentials,
  ) async {
    await _store.write(_extAgentHostIdKey, credentials.extAgentHostId);
    await _store.write(_clientIdKey, credentials.clientId);
    await _store.write(_accessTokenKey, credentials.accessToken);
    await _store.write(_refreshTokenKey, credentials.refreshToken);
    if (credentials.expiresAtUtc == null) {
      await _store.delete(_expiresAtKey);
    } else {
      await _store.write(
        _expiresAtKey,
        credentials.expiresAtUtc!.toUtc().toIso8601String(),
      );
    }
    await saveChatGptModel(credentials.model);
  }

  Future<void> saveChatGptModel(String model) =>
      _store.write(_chatGptModelKey, model);

  Future<void> clearChatGptSession() async {
    await _store.delete(_clientIdKey);
    await _store.delete(_accessTokenKey);
    await _store.delete(_refreshTokenKey);
    await _store.delete(_expiresAtKey);
  }

  Future<void> saveByokConfig(ByokConfig config) async {
    await _store.write(_byokPresetKey, config.preset.name);
    await _store.write(_byokBaseUrlKey, config.baseUrl);
    await _store.write(_byokModelKey, config.model);
    await _store.write(_byokApiKey, config.apiKey);
  }

  Future<void> saveLocalCliConfig(LocalCliConfig config) =>
      _store.write(_localCliConfigKey, jsonEncode(config.toJson()));

  Future<VoiceCallSettings> loadVoiceSettings() async {
    final encoded = await _store.read(_voiceSettingsKey);
    if (encoded == null || encoded.trim().isEmpty) {
      return const VoiceCallSettings();
    }
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return const VoiceCallSettings();
      return VoiceCallSettings.fromJson(
        decoded.map((key, value) => MapEntry(key.toString(), value)),
      );
    } catch (_) {
      return const VoiceCallSettings();
    }
  }

  Future<void> saveVoiceSettings(VoiceCallSettings settings) =>
      _store.write(_voiceSettingsKey, jsonEncode(settings.toJson()));

  LocalCliConfig _decodeLocalCliConfig(String? encoded) {
    if (encoded == null || encoded.trim().isEmpty) {
      return const LocalCliConfig();
    }
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return const LocalCliConfig();
      final preset = _enumByName(
        LocalCliPreset.values,
        decoded['preset']?.toString(),
        LocalCliPreset.claude,
      );
      return LocalCliConfig(
        preset: preset,
        executable:
            decoded['executable']?.toString() ?? preset.defaultExecutable,
        arguments: decoded['arguments']?.toString() ?? preset.defaultArgs,
        model: decoded['model']?.toString() ?? '',
      );
    } catch (_) {
      return const LocalCliConfig();
    }
  }

  T _enumByName<T extends Enum>(List<T> values, String? name, T fallback) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return fallback;
  }
}
