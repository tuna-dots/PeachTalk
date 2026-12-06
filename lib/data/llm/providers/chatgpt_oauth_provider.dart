import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/utils/utc_clock.dart';
import '../../local/models/local_models.dart';
import '../llm_provider.dart';
import '../prompt_assembler.dart';
import '../reply_parser.dart';
import '../secure_credential_store.dart';
import 'byok_llm_provider.dart' show LlmException, isTransientLlmNetworkError;

final class ChatGptOAuthConfig {
  ChatGptOAuthConfig({
    Uri? authorizeEndpoint,
    Uri? tokenEndpoint,
    Uri? responsesEndpoint,
    Uri? modelsEndpoint,
    this.resource = 'https://api.openai.com/v1',
    this.scope = 'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct',
    this.dynamicClientId = 'dynamic_agent_client',
    this.agentNameHint = 'PeachTalk',
  }) : authorizeEndpoint =
           authorizeEndpoint ??
           Uri.parse('https://auth.openai.com/api/accounts/authorize'),
       tokenEndpoint =
           tokenEndpoint ??
           Uri.parse('https://auth.openai.com/api/accounts/oauth/token'),
       responsesEndpoint =
           responsesEndpoint ??
           Uri.parse('https://api.openai.com/v1/responses'),
       modelsEndpoint =
           modelsEndpoint ?? Uri.parse('https://api.openai.com/v1/models');

  final Uri authorizeEndpoint;
  final Uri tokenEndpoint;
  final Uri responsesEndpoint;
  final Uri modelsEndpoint;
  final String resource;
  final String scope;
  final String dynamicClientId;
  final String agentNameHint;
}

typedef ExternalBrowserLauncher = Future<bool> Function(Uri uri);

final class PkcePair {
  const PkcePair({required this.codeVerifier, required this.codeChallenge});

  final String codeVerifier;
  final String codeChallenge;

  static PkcePair generate() {
    final random = Random.secure();
    final bytes = List<int>.generate(64, (_) => random.nextInt(256));
    final verifier = _base64UrlNoPadding(bytes);
    return PkcePair(
      codeVerifier: verifier,
      codeChallenge: _base64UrlNoPadding(
        sha256.convert(ascii.encode(verifier)).bytes,
      ),
    );
  }
}

String _base64UrlNoPadding(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Future<void> _waitUntilAndroidForeground({
  Duration timeout = const Duration(seconds: 60),
}) async {
  if (!Platform.isAndroid) return;

  final binding = WidgetsBinding.instance;
  if (binding.lifecycleState == AppLifecycleState.resumed) return;

  final completer = Completer<void>();
  final observer = _ForegroundResumeObserver(completer);
  binding.addObserver(observer);
  try {
    if (binding.lifecycleState == AppLifecycleState.resumed) return;
    await completer.future.timeout(timeout, onTimeout: () {});
  } finally {
    binding.removeObserver(observer);
  }
}

final class _ForegroundResumeObserver extends WidgetsBindingObserver {
  _ForegroundResumeObserver(this.completer);

  final Completer<void> completer;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !completer.isCompleted) {
      completer.complete();
    }
  }
}

final class _OAuthCallback {
  const _OAuthCallback({required this.code, this.clientId});

  final String code;
  final String? clientId;
}

class ChatGptOAuthProvider implements LlmProvider {
  ChatGptOAuthProvider({
    required this.credentialStore,
    PromptAssembler? promptAssembler,
    http.Client? httpClient,
    UtcClock? utcClock,
    ChatGptOAuthConfig? config,
    ExternalBrowserLauncher? browserLauncher,
  }) : _promptAssembler = promptAssembler ?? PromptAssembler(),
       _httpClient = httpClient ?? http.Client(),
       _usesDefaultHttpClient = httpClient == null,
       _utcClock = utcClock ?? const SystemUtcClock(),
       _config = config ?? ChatGptOAuthConfig(),
       _browserLauncher = browserLauncher ?? _launchBrowser;

  final SecureCredentialStore credentialStore;
  final PromptAssembler _promptAssembler;
  final http.Client _httpClient;
  final bool _usesDefaultHttpClient;
  final UtcClock _utcClock;
  final ChatGptOAuthConfig _config;
  final ExternalBrowserLauncher _browserLauncher;

  static const _requestTimeout = Duration(seconds: 90);
  static const _retryDelay = Duration(milliseconds: 350);

  static Future<bool> _launchBrowser(Uri uri) async {
    if (Platform.isAndroid) {
      if (await launchUrl(uri, mode: LaunchMode.inAppBrowserView)) {
        return true;
      }
    }
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  String get id => 'chatgpt_oauth';

  @override
  String get displayName => 'Sign in with ChatGPT';

  @override
  Future<bool> isConfigured() async =>
      (await credentialStore.loadSettings()).oauth.isSignedIn;

  Future<ChatGptOAuthCredentials> signIn({
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final extAgentHostId = await credentialStore.getOrCreateExtAgentHostId();
    final existing = (await credentialStore.loadSettings()).oauth;
    final requestClientId = existing.clientId.isNotEmpty
        ? existing.clientId
        : _config.dynamicClientId;
    final pkce = PkcePair.generate();
    final random = Random.secure();
    String randomValue() =>
        _base64UrlNoPadding(List<int>.generate(32, (_) => random.nextInt(256)));
    final state = randomValue();
    final nonce = randomValue();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = Uri.parse('http://127.0.0.1:${server.port}/callback');

    try {
      final authorizeUri = _config.authorizeEndpoint.replace(
        queryParameters: {
          'response_type': 'code',
          'client_id': requestClientId,
          'redirect_uri': redirectUri.toString(),
          'scope': _config.scope,
          'resource': _config.resource,
          'code_challenge': pkce.codeChallenge,
          'code_challenge_method': 'S256',
          'state': state,
          'nonce': nonce,
          'ext_agent_host_id': extAgentHostId,
          if (requestClientId == _config.dynamicClientId)
            'agent_name_hint': _config.agentNameHint,
        },
      );
      if (!await _browserLauncher(authorizeUri)) {
        throw const LlmException('로그인 브라우저를 열지 못했습니다.');
      }

      Future<ChatGptOAuthCredentials> exchangeToken(
        _OAuthCallback callback,
      ) async {
        final resolvedClientId = callback.clientId ?? requestClientId;
        final token = await _requestToken({
          'grant_type': 'authorization_code',
          'code': callback.code,
          'redirect_uri': redirectUri.toString(),
          'client_id': resolvedClientId,
          'code_verifier': pkce.codeVerifier,
          'resource': _config.resource,
        });
        final tokenClientId = token['client_id'];
        final issuedClientId =
            callback.clientId ??
            (tokenClientId is String && tokenClientId.isNotEmpty
                ? tokenClientId
                : resolvedClientId);
        final credentials = _credentialsFromToken(
          token,
          extAgentHostId: extAgentHostId,
          clientId: issuedClientId,
          previous: existing,
        );
        await credentialStore.saveChatGptCredentials(credentials);
        return credentials;
      }

      final Future<ChatGptOAuthCredentials> signInFuture;
      if (Platform.isAndroid) {
        signInFuture =
            _waitForCallback<_OAuthCallback>(
              server,
              state,
              respondBeforeCallback: true,
              onCallback: (callback) async => callback,
            ).then((callback) async {
              try {
                await closeInAppWebView();
              } catch (_) {}
              await _waitUntilAndroidForeground();
              await Future<void>.delayed(const Duration(milliseconds: 300));
              return exchangeToken(callback);
            });
      } else {
        signInFuture = _waitForCallback(
          server,
          state,
          onCallback: exchangeToken,
        );
      }
      final credentials = await signInFuture.timeout(
        timeout,
        onTimeout: () => throw const LlmException('ChatGPT 로그인 시간이 초과되었습니다.'),
      );
      return credentials;
    } finally {
      await server.close(force: true);
    }
  }

  Future<void> signOut() => credentialStore.clearChatGptSession();

  Future<List<String>> fetchAvailableModels() async {
    final credentials = await _ensureValidCredentials();
    try {
      final response = await _httpClient.get(
        _config.modelsEndpoint,
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer ${credentials.accessToken}',
          HttpHeaders.acceptHeader: 'application/json',
        },
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LlmException(
          _responseFailure(response.statusCode, response.body),
        );
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map || decoded['data'] is! List) return const [];
      final models = <String>{};
      for (final item in decoded['data'] as List) {
        if (item is Map && item['id'] is String) {
          final id = (item['id'] as String).trim();
          if (id.isNotEmpty) models.add(id);
        }
      }
      return models.toList()..sort();
    } on LlmException {
      rethrow;
    } on FormatException {
      return const [];
    } on http.ClientException {
      return const [];
    } on SocketException {
      return const [];
    }
  }

  Future<ChatGptOAuthCredentials> _ensureValidCredentials() async {
    final credentials = (await credentialStore.loadSettings()).oauth;
    if (!credentials.isSignedIn) {
      throw const LlmException('ChatGPT 로그인이 필요합니다.');
    }
    if (!credentials.isExpired(_utcClock.now())) return credentials;
    if (credentials.refreshToken.isEmpty) {
      throw const LlmException('로그인 세션이 만료되었습니다. 다시 로그인해 주세요.');
    }

    final token = await _requestToken({
      'grant_type': 'refresh_token',
      'client_id': credentials.clientId,
      'refresh_token': credentials.refreshToken,
      'resource': _config.resource,
    });
    final refreshed = _credentialsFromToken(
      token,
      extAgentHostId: credentials.extAgentHostId,
      clientId: credentials.clientId,
      previous: credentials,
    );
    await credentialStore.saveChatGptCredentials(refreshed);
    return refreshed;
  }

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    final prompt = _promptAssembler.assembleChatPrompt(payload);
    final text = await _responses(
      instructions: prompt.systemInstruction,
      messages: prompt.messages,
    );
    return parseStructuredLlmReply(text);
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async {
    final text = await _responses(
      instructions: _promptAssembler.buildMemorySummarySystemInstruction(),
      userPrompt: _promptAssembler.buildMemorySummaryUserPrompt(request),
    );
    return normalizeMemoryText(text);
  }

  Future<String> _responses({
    required String instructions,
    List<LlmPromptMessage> messages = const [],
    String? userPrompt,
  }) async {
    final credentials = await _ensureValidCredentials();
    final headers = <String, String>{
        HttpHeaders.authorizationHeader: 'Bearer ${credentials.accessToken}',
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.acceptHeader: 'text/event-stream',
      };
    final requestBody = jsonEncode({
        'model': credentials.model.isEmpty ? 'gpt-5-codex' : credentials.model,
        'instructions': instructions,
        'input': [
          ...messages.map(
            (message) => {
              'role': _roleFor(message.sender),
              'content': message.content,
            },
          ),
          if (userPrompt != null) {'role': 'user', 'content': userPrompt},
          if (messages.isEmpty && userPrompt == null)
            {
              'role': 'user',
              'content': '지금 상황에 맞는 자연스러운 첫 메시지를 JSON 형식으로 보내 주세요.',
            },
        ],
        'store': false,
        'stream': true,
      });

    try {
      final response = await _sendResponsesWithTransientRetry(
        headers: headers,
        body: requestBody,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errorBody = utf8.decode(response.bodyBytes, allowMalformed: true);
        throw LlmException(_responseFailure(response.statusCode, errorBody));
      }
      final body = utf8.decode(response.bodyBytes);
      final text = _extractResponseText(body);
      if (text.trim().isEmpty) {
        throw const LlmException('ChatGPT 응답에서 생성된 텍스트를 찾지 못했습니다.');
      }
      return text;
    } on LlmException {
      rethrow;
    } on http.ClientException catch (error) {
      throw LlmException('ChatGPT 서버에 연결하지 못했습니다. 네트워크를 확인해 주세요.', error);
    } on SocketException catch (error) {
      throw LlmException('ChatGPT 서버에 연결하지 못했습니다. 네트워크를 확인해 주세요.', error);
    } on Object catch (error) {
      if (!isTransientLlmNetworkError(error)) rethrow;
      throw LlmException('ChatGPT 서버에 연결하지 못했습니다. 네트워크를 확인해 주세요.', error);
    }
  }

  Future<http.Response> _sendResponsesWithTransientRetry({
    required Map<String, String> headers,
    required String body,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final temporaryClient = attempt == 1 && _usesDefaultHttpClient
          ? http.Client()
          : null;
      final client = temporaryClient ?? _httpClient;
      try {
        final request = http.Request('POST', _config.responsesEndpoint)
          ..headers.addAll(headers)
          ..body = body;
        final streamed = await client.send(request).timeout(_requestTimeout);
        final response = await http.Response.fromStream(streamed)
            .timeout(_requestTimeout);
        if (attempt == 0 && _isRetryableResponseStatus(response.statusCode)) {
          await Future<void>.delayed(_retryDelay);
          continue;
        }
        return response;
      } on Object catch (error) {
        if (attempt != 0 || !isTransientLlmNetworkError(error)) rethrow;
        await Future<void>.delayed(_retryDelay);
      } finally {
        temporaryClient?.close();
      }
    }
    throw StateError('Unreachable retry state.');
  }

  Future<T> _waitForCallback<T>(
    HttpServer server,
    String expectedState, {
    required Future<T> Function(_OAuthCallback callback) onCallback,
    bool respondBeforeCallback = false,
  }) async {
    await for (final request in server) {
      if (request.uri.path != '/callback') {
        request.response
          ..statusCode = HttpStatus.notFound
          ..write('Not found');
        await request.response.close();
        continue;
      }
      final parameters = request.uri.queryParameters;
      final validState = parameters['state'] == expectedState;
      final code = parameters['code'];
      final error = parameters['error_description'] ?? parameters['error'];
      request.response.headers.contentType = ContentType.html;
      try {
        if (!validState) {
          throw const LlmException('OAuth 상태 검증에 실패했습니다.');
        }
        if (error != null) {
          throw LlmException('ChatGPT 로그인이 거부되었습니다: $error');
        }
        if (code == null || code.isEmpty) {
          throw const LlmException('OAuth 콜백에 인증 코드가 없습니다.');
        }
        final clientId = parameters['client_id'];
        final callback = _OAuthCallback(
          code: code,
          clientId: clientId == null || clientId.isEmpty ? null : clientId,
        );
        if (respondBeforeCallback) {
          request.response.write(_androidCompletionHtml());
          await request.response.close();
          return await onCallback(callback);
        }
        final result = await onCallback(callback);
        request.response.write(
          _completionHtml('로그인이 완료되었습니다. PeachTalk으로 돌아가 주세요.'),
        );
        await request.response.close();
        return result;
      } catch (error) {
        final exception = error is LlmException
            ? error
            : LlmException('로그인 정보를 저장하지 못했습니다.', error);
        request.response.write(
          _completionHtml('로그인 처리 중 오류가 발생했습니다: ${exception.message}'),
        );
        await request.response.close();
        throw exception;
      }
    }
    throw const LlmException('OAuth 콜백 서버가 예기치 않게 종료되었습니다.');
  }

  String _completionHtml(String message) =>
      '<!doctype html><html lang="ko">'
      '<head><meta charset="utf-8"><title>PeachTalk</title></head>'
      '<body style="font-family:sans-serif;text-align:center;padding:48px">'
      '<h2>PeachTalk</h2><p>${const HtmlEscape().convert(message)}</p></body></html>';

  String _androidCompletionHtml() =>
      '<!doctype html><html lang="ko">'
      '<head><meta charset="utf-8">'
      '<meta http-equiv="refresh" content="0;url=peachtalk://oauth-done">'
      '<title>PeachTalk</title></head>'
      '<body style="font-family:sans-serif;text-align:center;padding:48px">'
      '<h2>PeachTalk</h2>'
      '<p>인증이 확인되었습니다. 자동으로 돌아가지 않으면 아래 버튼을 눌러 PeachTalk으로 돌아가 주세요.</p>'
      '<a href="peachtalk://oauth-done" style="display:inline-block;margin-top:16px;'
      'padding:12px 20px;border-radius:8px;background:#ff8fa3;color:#fff;'
      'text-decoration:none;font-weight:600">PeachTalk 앱으로 돌아가기</a>'
      '</body></html>';

  Future<Map<String, dynamic>> _requestToken(Map<String, String> fields) async {
    try {
      late http.Response response;
      for (var attempt = 0; ; attempt++) {
        try {
          response = await _httpClient.post(
            _config.tokenEndpoint,
            headers: {HttpHeaders.acceptHeader: 'application/json'},
            body: fields,
          );
          break;
        } on http.ClientException {
          if (attempt == 2) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 600));
        } on SocketException {
          if (attempt == 2) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 600));
        }
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LlmException(
          _responseFailure(response.statusCode, response.body),
        );
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const LlmException('토큰 서버 응답 형식이 올바르지 않습니다.');
      }
      return decoded;
    } on LlmException {
      rethrow;
    } on FormatException catch (error) {
      throw LlmException('토큰 서버가 올바르지 않은 JSON을 반환했습니다.', error);
    } on http.ClientException catch (error) {
      throw LlmException('OAuth 토큰 서버에 연결하지 못했습니다. (${error.message})', error);
    } on SocketException catch (error) {
      throw LlmException('OAuth 토큰 서버에 연결하지 못했습니다. (${error.message})', error);
    }
  }

  ChatGptOAuthCredentials _credentialsFromToken(
    Map<String, dynamic> token, {
    required String extAgentHostId,
    required String clientId,
    required ChatGptOAuthCredentials previous,
  }) {
    final accessToken = token['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw const LlmException('토큰 응답에 access_token이 없습니다.');
    }
    final refresh = token['refresh_token'];
    final expiresIn = token['expires_in'];
    final seconds = expiresIn is num
        ? expiresIn.toInt()
        : int.tryParse(expiresIn?.toString() ?? '');
    return ChatGptOAuthCredentials(
      extAgentHostId: extAgentHostId,
      clientId: clientId,
      accessToken: accessToken,
      refreshToken: refresh is String && refresh.isNotEmpty
          ? refresh
          : previous.refreshToken,
      expiresAtUtc: seconds == null
          ? null
          : _utcClock.now().add(Duration(seconds: seconds)),
      model: previous.model,
    );
  }

  String _extractResponseText(String body) {
    final deltas = StringBuffer();
    String? completed;
    var sawSse = false;
    for (final line in const LineSplitter().convert(body)) {
      if (!line.startsWith('data:')) continue;
      sawSse = true;
      final data = line.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;
      try {
        final event = jsonDecode(data);
        if (event is! Map) continue;
        final type = event['type'];
        if (type == 'response.output_text.delta' && event['delta'] is String) {
          deltas.write(event['delta']);
        } else if (type == 'response.completed') {
          completed = _finalOutputText(event['response'] ?? event);
        }
      } on FormatException {
        // Ignore malformed keep-alive/event lines and continue parsing.
      }
    }
    if (deltas.isNotEmpty) return deltas.toString();
    if (completed case final completed? when completed.isNotEmpty) {
      return completed;
    }
    if (!sawSse) {
      try {
        return _finalOutputText(jsonDecode(body)) ?? '';
      } on FormatException {
        return '';
      }
    }
    return '';
  }

  String? _finalOutputText(Object? value) {
    if (value is! Map) return null;
    final direct = value['output_text'];
    if (direct is String) return direct;
    final output = value['output'];
    if (output is! List) return null;
    final buffer = StringBuffer();
    for (final item in output.whereType<Map>()) {
      final content = item['content'];
      if (content is! List) continue;
      for (final part in content.whereType<Map>()) {
        if ((part['type'] == 'output_text' || part.containsKey('text')) &&
            part['text'] is String) {
          buffer.write(part['text']);
        }
      }
    }
    return buffer.isEmpty ? null : buffer.toString();
  }

  String _roleFor(String sender) => switch (sender.trim().toLowerCase()) {
    'teacher' => 'user',
    'student' => 'assistant',
    _ => 'user',
  };

  String _responseFailure(int statusCode, String body) {
    final detail = body.trim();
    final suffix = detail.isEmpty
        ? ''
        : ' (${detail.length <= 200 ? detail : '${detail.substring(0, 200)}…'})';
    return switch (statusCode) {
      401 || 403 => 'ChatGPT 인증이 만료되었거나 거부되었습니다. 다시 로그인해 주세요.$suffix',
      429 => 'ChatGPT 요청 한도에 도달했습니다. 잠시 후 다시 시도해 주세요.$suffix',
      >= 500 => 'ChatGPT 서버에 일시적인 문제가 발생했습니다.$suffix',
      _ => 'ChatGPT 요청에 실패했습니다. (HTTP $statusCode)$suffix',
    };
  }
}

bool _isRetryableResponseStatus(int statusCode) =>
    statusCode == 502 || statusCode == 503 || statusCode == 504;
