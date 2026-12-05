import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../../core/config/sync_config.dart';
import '../../../core/utils/utc_clock.dart';
import '../../llm/secure_credential_store.dart';
import '../sync_adapter.dart';

final class SyncException implements Exception {
  const SyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class SupabaseSyncAdapter implements SyncAdapter {
  SupabaseSyncAdapter({
    required this._secretStore,
    String? supabaseUrl,
    String? supabaseAnonKey,
    http.Client? httpClient,
    UtcClock? utcClock,
  }) : _supabaseUrl = (supabaseUrl ?? configuredSupabaseUrl).trim(),
       _anonKey = (supabaseAnonKey ?? configuredSupabaseAnonKey).trim(),
       _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null,
       _clock = utcClock ?? const SystemUtcClock();

  static const _accessTokenKey = 'peachtalk_sync_supabase_access_token';
  static const _refreshTokenKey = 'peachtalk_sync_supabase_refresh_token';
  static const _expiresAtKey = 'peachtalk_sync_supabase_expires_at';
  static const _userEmailKey = 'peachtalk_sync_supabase_user_email';
  static const _userIdKey = 'peachtalk_sync_supabase_user_id';

  final SecureKeyValueStore _secretStore;
  final String _supabaseUrl;
  final String _anonKey;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final UtcClock _clock;

  @override
  String get backendId => 'supabase';

  void dispose() {
    if (_ownsHttpClient) _httpClient.close();
  }

  @override
  Future<bool> isAuthenticated() async {
    if (!_isConfigured) return false;
    try {
      return await _validAccessToken() != null;
    } on SyncException {
      return false;
    }
  }

  Future<String?> currentUserEmail() async {
    if (!await isAuthenticated()) return null;
    return _secretStore.read(_userEmailKey);
  }

  Future<void> registerDevicePushToken({
    required String deviceId,
    required String token,
    String platform = 'android',
  }) async {
    if (deviceId.isEmpty || token.isEmpty || !_isConfigured) return;
    try {
      final accessToken = await _validAccessToken();
      if (accessToken == null || accessToken.isEmpty) return;
      final userId = await _ensureUserId(accessToken);
      if (userId == null || userId.isEmpty) return;
      final response = await _httpClient.post(
        _restUri('device_push_tokens', {'on_conflict': 'id'}),
        headers: _restHeaders(accessToken, prefer: true),
        body: jsonEncode({
          'id': deviceId,
          'user_id': userId,
          'token': token,
          'platform': platform,
          'updated_at': _clock.now().toUtc().toIso8601String(),
        }),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint(
          'PeachTalk push token registration failed (HTTP ${response.statusCode})',
        );
      }
    } catch (error) {
      debugPrint('PeachTalk push token registration failed: $error');
    }
  }

  Future<void> sendPushEvent({
    required String action,
    required String studentId,
    String? title,
    String? body,
  }) async {
    if (!_isConfigured) return;
    try {
      final accessToken = await _validAccessToken();
      if (accessToken == null || accessToken.isEmpty) return;
      final response = await _httpClient.post(
        Uri.parse('${_baseUrl()}/functions/v1/send-push'),
        headers: _restHeaders(accessToken),
        body: jsonEncode({
          'action': action,
          'studentId': studentId,
          'title': ?title,
          'body': ?body,
        }),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint('PeachTalk push event failed (HTTP ${response.statusCode})');
      }
    } catch (error) {
      debugPrint('PeachTalk push event failed: $error');
    }
  }

  Future<void> signInWithPassword({
    required String email,
    required String password,
  }) async {
    _requireConfiguration();
    final response = await _httpClient.post(
      _authUri('token', {'grant_type': 'password'}),
      headers: _authHeaders,
      body: jsonEncode({'email': email.trim(), 'password': password}),
    );
    final payload = _decodeObject(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncException(_authError(payload, '로그인에 실패했습니다.'));
    }
    await _storeSession(payload, fallbackEmail: email.trim());
  }

  /// Creates a new Supabase auth user. Returns true if signed in immediately,
  /// or false if email confirmation is required before signing in.
  Future<bool> signUpWithPassword({
    required String email,
    required String password,
  }) async {
    _requireConfiguration();
    final response = await _httpClient.post(
      _authUri('signup'),
      headers: _authHeaders,
      body: jsonEncode({'email': email.trim(), 'password': password}),
    );
    final payload = _decodeObject(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncException(_authError(payload, '회원가입에 실패했습니다.'));
    }
    final accessToken = payload['access_token'];
    final refreshToken = payload['refresh_token'];
    if (accessToken is String &&
        accessToken.isNotEmpty &&
        refreshToken is String &&
        refreshToken.isNotEmpty) {
      await _storeSession(payload, fallbackEmail: email.trim());
      return true;
    }
    return false;
  }

  Future<void> signOut() => _clearSession();

  @override
  Future<SyncPushResult> pushOutbox(List<SyncOutboxEntry> entries) async {
    if (entries.isEmpty) {
      return const SyncPushResult(maxAcknowledgedSeq: 0);
    }
    final token = await _requireAccessToken();
    final latest = <String, SyncOutboxEntry>{};
    for (final entry in entries) {
      latest['${entry.entity.wireName}\u0000${entry.entityId}'] = entry;
    }

    const tableOrder = [
      'students',
      'messages',
      'student_memories',
      'teacher_profile',
    ];
    for (final table in tableOrder) {
      final rows = latest.values
          .where((entry) => entry.entity.wireName == table)
          .map((entry) => _decodeOutboxPayload(entry.payloadJson))
          .toList(growable: false);
      if (rows.isEmpty) continue;
      final normalizedRows = _normalizeRowsForTable(table, rows);
      final response = await _httpClient.post(
        _restUri(table),
        headers: _restHeaders(token, prefer: true),
        body: jsonEncode(normalizedRows),
      );
      _requireSuccess(response, '$table 데이터를 업로드하지 못했습니다.');
    }
    return SyncPushResult(maxAcknowledgedSeq: entries.last.seq);
  }

  @override
  Future<SyncDeltaBatch> pullDelta({String? cursor}) async {
    final token = await _requireAccessToken();
    final students = await _fetchTable('students', token, cursor);
    final messages = await _fetchTable('messages', token, cursor);
    final memories = await _fetchTable('student_memories', token, cursor);
    final profiles = await _fetchTable('teacher_profile', token, cursor);
    var newest = cursor == null || cursor.isEmpty
        ? null
        : DateTime.tryParse(cursor)?.toUtc();
    for (final row in [...students, ...messages, ...memories, ...profiles]) {
      final value = row['updated_at'];
      final updatedAt = value is String
          ? DateTime.tryParse(value)?.toUtc()
          : null;
      if (updatedAt != null && (newest == null || updatedAt.isAfter(newest))) {
        newest = updatedAt;
      }
    }
    return SyncDeltaBatch(
      students: students,
      messages: messages,
      studentMemories: memories,
      teacherProfiles: profiles,
      cursor: newest?.toIso8601String() ?? cursor,
    );
  }

  bool get _isConfigured => _supabaseUrl.isNotEmpty && _anonKey.isNotEmpty;

  Map<String, String> get _authHeaders => {
    'apikey': _anonKey,
    'Content-Type': 'application/json',
  };

  Map<String, String> _restHeaders(String token, {bool prefer = false}) => {
    'apikey': _anonKey,
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
    if (prefer) 'Prefer': 'resolution=merge-duplicates,return=minimal',
  };

  Uri _authUri(String path, [Map<String, String>? query]) =>
      Uri.parse('${_baseUrl()}/auth/v1/$path').replace(queryParameters: query);

  Uri _restUri(String table, [Map<String, String>? query]) =>
      Uri.parse('${_baseUrl()}/rest/v1/$table').replace(queryParameters: query);

  String _baseUrl() => _supabaseUrl.replaceFirst(RegExp(r'/+$'), '');

  Future<String?> _validAccessToken() async {
    final accessToken = await _secretStore.read(_accessTokenKey);
    if (accessToken == null || accessToken.isEmpty) return null;
    final expiresText = await _secretStore.read(_expiresAtKey);
    final expiresAt = expiresText == null
        ? null
        : DateTime.tryParse(expiresText)?.toUtc();
    if (expiresAt == null || expiresAt.isAfter(_clock.now().toUtc())) {
      return accessToken;
    }
    return _refreshAccessToken();
  }

  Future<String?> _refreshAccessToken() async {
    final refreshToken = await _secretStore.read(_refreshTokenKey);
    if (refreshToken == null || refreshToken.isEmpty) {
      await _clearSession();
      return null;
    }
    final response = await _httpClient.post(
      _authUri('token', {'grant_type': 'refresh_token'}),
      headers: _authHeaders,
      body: jsonEncode({'refresh_token': refreshToken}),
    );
    final payload = _decodeObject(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await _clearSession();
      throw SyncException(_authError(payload, '로그인 갱신에 실패했습니다. 다시 로그인해 주세요.'));
    }
    await _storeSession(payload);
    return _secretStore.read(_accessTokenKey);
  }

  Future<String> _requireAccessToken() async {
    _requireConfiguration();
    final token = await _validAccessToken();
    if (token == null || token.isEmpty) {
      throw const SyncException('동기화를 사용하려면 먼저 로그인해 주세요.');
    }
    return token;
  }

  Future<void> _storeSession(
    Map<String, Object?> payload, {
    String? fallbackEmail,
  }) async {
    final accessToken = payload['access_token'];
    final refreshToken = payload['refresh_token'];
    if (accessToken is! String ||
        accessToken.isEmpty ||
        refreshToken is! String ||
        refreshToken.isEmpty) {
      throw const SyncException('인증 서버의 응답이 올바르지 않습니다. 잠시 후 다시 시도해 주세요.');
    }
    final expiresIn = switch (payload['expires_in']) {
      final int value => value,
      final num value => value.toInt(),
      final String value => int.tryParse(value) ?? 3600,
      _ => 3600,
    };
    final user = payload['user'];
    final responseEmail = user is Map ? user['email'] : null;
    final responseUserId = user is Map ? user['id'] : null;
    await _secretStore.write(_accessTokenKey, accessToken);
    await _secretStore.write(_refreshTokenKey, refreshToken);
    await _secretStore.write(
      _expiresAtKey,
      _clock.now().toUtc().add(Duration(seconds: expiresIn)).toIso8601String(),
    );
    final email = responseEmail is String ? responseEmail : fallbackEmail;
    if (email != null && email.isNotEmpty) {
      await _secretStore.write(_userEmailKey, email);
    }
    if (responseUserId is String && responseUserId.isNotEmpty) {
      await _secretStore.write(_userIdKey, responseUserId);
    }
  }

  Future<String?> _ensureUserId(String accessToken) async {
    final stored = await _secretStore.read(_userIdKey);
    if (stored != null && stored.isNotEmpty) return stored;
    final response = await _httpClient.get(
      _authUri('user'),
      headers: {'apikey': _anonKey, 'Authorization': 'Bearer $accessToken'},
    );
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    final payload = _decodeObject(response.body);
    final userId = payload['id'];
    if (userId is! String || userId.isEmpty) return null;
    await _secretStore.write(_userIdKey, userId);
    return userId;
  }

  Future<void> _clearSession() async {
    await _secretStore.delete(_accessTokenKey);
    await _secretStore.delete(_refreshTokenKey);
    await _secretStore.delete(_expiresAtKey);
    await _secretStore.delete(_userEmailKey);
    await _secretStore.delete(_userIdKey);
  }

  Future<List<Map<String, Object?>>> _fetchTable(
    String table,
    String token,
    String? cursor,
  ) async {
    final query = <String, String>{'select': '*', 'order': 'updated_at.asc'};
    if (cursor != null && cursor.isNotEmpty) query['updated_at'] = 'gt.$cursor';
    final response = await _httpClient.get(
      _restUri(table, query),
      headers: _restHeaders(token),
    );
    _requireSuccess(response, '$table 데이터를 내려받지 못했습니다.');
    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw const SyncException('동기화 서버의 응답 형식이 올바르지 않습니다.');
    }
    return decoded
        .map((row) {
          if (row is! Map) {
            throw const SyncException('동기화 서버의 데이터 형식이 올바르지 않습니다.');
          }
          return row.map((key, value) => MapEntry(key.toString(), value));
        })
        .toList(growable: false);
  }

  Map<String, Object?> _decodeOutboxPayload(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const SyncException('업로드할 로컬 데이터 형식이 올바르지 않습니다.');
    }
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  List<Map<String, Object?>> _normalizeRowsForTable(
    String table,
    List<Map<String, Object?>> rows,
  ) {
    const studentDefaults = <String, Object?>{
      'school': '',
      'club': '',
      'status_message': '',
      'avatar_path': '',
      'typing_style': '',
      'fanon_meme_prompt': '',
      'is_pinned': false,
      'mood_state': '평온',
      'mood_note': '',
      'is_deleted': false,
    };
    final normalized = rows
        .map((row) {
          final copy = Map<String, Object?>.of(row);
          if (table == 'students') {
            for (final entry in studentDefaults.entries) {
              copy.putIfAbsent(entry.key, () => entry.value);
            }
          }
          if (table == 'teacher_profile') {
            copy.putIfAbsent('shared_notes', () => '');
            copy.putIfAbsent('preferences_json', () => '{}');
          }
          return copy;
        })
        .toList(growable: false);
    final keys = normalized.expand((row) => row.keys).toSet();
    return normalized
        .map((row) {
          for (final key in keys) {
            row.putIfAbsent(key, () => null);
          }
          return row;
        })
        .toList(growable: false);
  }

  Map<String, Object?> _decodeObject(String source) {
    if (source.isEmpty) return const {};
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map) {
        return decoded.map((key, value) => MapEntry(key.toString(), value));
      }
    } on FormatException {
      // The fallback message below is safer than exposing a server body.
    }
    return const {};
  }

  String _authError(Map<String, Object?> payload, String fallback) {
    final detail =
        payload['msg'] ?? payload['message'] ?? payload['error_description'];
    return detail is String && detail.isNotEmpty
        ? '$fallback $detail'
        : fallback;
  }

  void _requireSuccess(http.Response response, String message) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const SyncException('동기화 인증이 만료되었거나 권한이 없습니다. 다시 로그인해 주세요.');
    }
    throw SyncException('$message (HTTP ${response.statusCode})');
  }

  void _requireConfiguration() {
    if (!_isConfigured) {
      throw const SyncException(
        'Supabase 동기화 설정이 비어 있습니다. URL과 익명 키를 확인해 주세요.',
      );
    }
  }
}
