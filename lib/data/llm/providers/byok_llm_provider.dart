import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../local/models/local_models.dart';
import '../llm_provider.dart';
import '../prompt_assembler.dart';
import '../reply_parser.dart';
import '../secure_credential_store.dart';

final class LlmException implements Exception {
  const LlmException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

class ByokLlmProvider implements LlmProvider {
  ByokLlmProvider({
    required this.credentialStore,
    PromptAssembler? promptAssembler,
    http.Client? httpClient,
  }) : _promptAssembler = promptAssembler ?? PromptAssembler(),
       _httpClient = httpClient ?? http.Client(),
       _usesDefaultHttpClient = httpClient == null;

  final SecureCredentialStore credentialStore;
  final PromptAssembler _promptAssembler;
  final http.Client _httpClient;
  final bool _usesDefaultHttpClient;

  static const _requestTimeout = Duration(seconds: 90);
  static const _retryDelay = Duration(milliseconds: 350);

  @override
  String get id => 'byok';

  @override
  String get displayName => 'BYOK / 커스텀 엔드포인트';

  @override
  Future<bool> isConfigured() async {
    final config = (await credentialStore.loadSettings()).byok;
    return config.isConfigured;
  }

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    final prompt = _promptAssembler.assembleChatPrompt(payload);
    final text = await _complete(
      systemInstruction: prompt.systemInstruction,
      messages: prompt.messages,
    );
    return parseStructuredLlmReply(text);
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async {
    final text = await _complete(
      systemInstruction: _promptAssembler.buildMemorySummarySystemInstruction(),
      userPrompt: _promptAssembler.buildMemorySummaryUserPrompt(request),
    );
    return normalizeMemoryText(text);
  }

  Future<String> testConnection() async {
    final response = await _complete(
      systemInstruction: '연결 확인 요청에는 짧게 응답해.',
      userPrompt: 'OK',
    );
    if (response.trim().isEmpty) {
      throw const LlmException('서버가 빈 응답을 반환했습니다. 모델 설정을 확인해 주세요.');
    }
    return '연결 성공: 모델이 정상적으로 응답했습니다.';
  }

  Future<List<String>> fetchAvailableModels(ByokConfig config) async {
    final anthropic = _isAnthropic(config);
    final headers = <String, String>{
      HttpHeaders.acceptHeader: 'application/json',
      if (anthropic) ...{
        'x-api-key': config.apiKey.trim(),
        'anthropic-version': '2023-06-01',
      } else if (config.apiKey.trim().isNotEmpty)
        HttpHeaders.authorizationHeader: 'Bearer ${config.apiKey.trim()}',
    };
    try {
      final response = await _httpClient.get(
        anthropic
            ? _anthropicModelsUri(config.baseUrl)
            : _modelsUri(config.baseUrl),
        headers: headers,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LlmException(_httpFailure(response.statusCode, response.body));
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map || decoded['data'] is! List) return const [];
      return (decoded['data'] as List)
          .whereType<Map>()
          .map((model) => model['id'])
          .whereType<String>()
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
    } on LlmException {
      rethrow;
    } on FormatException catch (error) {
      throw LlmException('서버가 올바르지 않은 JSON 응답을 반환했습니다.', error);
    } on http.ClientException catch (error) {
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    } on SocketException catch (error) {
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    } on Object catch (error) {
      if (!isTransientLlmNetworkError(error)) rethrow;
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    }
  }

  Future<String> _complete({
    required String systemInstruction,
    List<LlmPromptMessage> messages = const [],
    String? userPrompt,
  }) async {
    final config = (await credentialStore.loadSettings()).byok;
    if (!config.isConfigured) {
      throw const LlmException('BYOK 엔드포인트, 모델, API 키 설정을 확인해 주세요.');
    }

    if (_isAnthropic(config)) {
      return _completeAnthropic(
        config: config,
        systemInstruction: systemInstruction,
        messages: messages,
        userPrompt: userPrompt,
      );
    }

    final requestMessages = <Map<String, String>>[
      {'role': 'system', 'content': systemInstruction},
      ...messages.map(
        (message) => {
          'role': _roleFor(message.sender),
          'content': message.content,
        },
      ),
      if (userPrompt != null) {'role': 'user', 'content': userPrompt},
      if (messages.isEmpty && userPrompt == null)
        {'role': 'user', 'content': '지금 상황에 맞는 자연스러운 첫 메시지를 JSON 형식으로 보내 주세요.'},
    ];
    final headers = <String, String>{
      HttpHeaders.contentTypeHeader: 'application/json',
      HttpHeaders.acceptHeader: 'application/json',
    };
    if (config.apiKey.trim().isNotEmpty) {
      headers[HttpHeaders.authorizationHeader] =
          'Bearer ${config.apiKey.trim()}';
    }

    try {
      final response = await _postWithTransientRetry(
        _chatCompletionsUri(config.baseUrl),
        headers: headers,
        body: jsonEncode({
          'model': config.model.trim(),
          'messages': requestMessages,
        }),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LlmException(_httpFailure(response.statusCode, response.body));
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final content = _choiceContent(decoded);
      if (content == null || content.trim().isEmpty) {
        throw const LlmException('서버 응답에서 생성된 텍스트를 찾지 못했습니다.');
      }
      return content;
    } on LlmException {
      rethrow;
    } on FormatException catch (error) {
      throw LlmException('서버가 올바르지 않은 JSON 응답을 반환했습니다.', error);
    } on http.ClientException catch (error) {
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    } on SocketException catch (error) {
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    } on Object catch (error) {
      if (!isTransientLlmNetworkError(error)) rethrow;
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    }
  }

  Future<String> _completeAnthropic({
    required ByokConfig config,
    required String systemInstruction,
    required List<LlmPromptMessage> messages,
    String? userPrompt,
  }) async {
    final normalized = _anthropicMessages(messages, userPrompt);
    try {
      final response = await _postWithTransientRetry(
        _anthropicMessagesUri(config.baseUrl),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
          HttpHeaders.acceptHeader: 'application/json',
          'x-api-key': config.apiKey.trim(),
          'anthropic-version': '2023-06-01',
        },
        body: jsonEncode({
          'model': config.model.trim(),
          'max_tokens': 1024,
          'system': systemInstruction,
          'messages': normalized,
        }),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LlmException(_httpFailure(response.statusCode, response.body));
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final content = _anthropicContent(decoded);
      if (content == null || content.trim().isEmpty) {
        throw const LlmException('서버 응답에서 생성된 텍스트를 찾지 못했습니다.');
      }
      return content;
    } on LlmException {
      rethrow;
    } on FormatException catch (error) {
      throw LlmException('서버가 올바르지 않은 JSON 응답을 반환했습니다.', error);
    } on http.ClientException catch (error) {
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    } on SocketException catch (error) {
      throw LlmException('엔드포인트에 연결하지 못했습니다. 주소와 네트워크를 확인해 주세요.', error);
    }
  }

  Future<http.Response> _postWithTransientRetry(
    Uri uri, {
    required Map<String, String> headers,
    required String body,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final temporaryClient = attempt == 1 && _usesDefaultHttpClient
          ? http.Client()
          : null;
      final client = temporaryClient ?? _httpClient;
      try {
        final response = await client
            .post(uri, headers: headers, body: body)
            .timeout(_requestTimeout);
        if (attempt == 0 && _isRetryableStatus(response.statusCode)) {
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

  List<Map<String, String>> _anthropicMessages(
    List<LlmPromptMessage> messages,
    String? userPrompt,
  ) {
    final source = <Map<String, String>>[
      ...messages.map(
        (message) => {
          'role': _roleFor(message.sender),
          'content': message.content,
        },
      ),
      if (userPrompt != null) {'role': 'user', 'content': userPrompt},
    ];
    if (source.isEmpty) {
      source.add({
        'role': 'user',
        'content': '지금 상황에 맞는 자연스러운 첫 메시지를 JSON 형식으로 보내 주세요.',
      });
    }
    final merged = <Map<String, String>>[];
    for (final message in source) {
      if (merged.isNotEmpty && merged.last['role'] == message['role']) {
        merged.last['content'] =
            '${merged.last['content']}\n\n${message['content']}';
      } else {
        merged.add(Map<String, String>.of(message));
      }
    }
    if (merged.first['role'] == 'assistant') {
      merged.insert(0, {'role': 'user', 'content': '(이전 대화를 이어서 진행해 주세요.)'});
    }
    return merged;
  }

  bool _isAnthropic(ByokConfig config) {
    final baseUrl = config.baseUrl.trim();
    return config.preset == ByokPreset.claude ||
        (Uri.tryParse(baseUrl)?.host.toLowerCase().contains('anthropic.com') ??
            false) ||
        baseUrl.replaceFirst(RegExp(r'/+$'), '').endsWith('/messages');
  }

  Uri _anthropicMessagesUri(String baseUrl) =>
      _endpointUri(baseUrl, '/messages');

  Uri _anthropicModelsUri(String baseUrl) {
    var trimmed = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    if (trimmed.endsWith('/messages')) {
      trimmed = trimmed.substring(0, trimmed.length - '/messages'.length);
    }
    return _endpointUri(trimmed, '/models');
  }

  Uri _modelsUri(String baseUrl) => _endpointUri(baseUrl, '/models');

  Uri _endpointUri(String baseUrl, String suffix) {
    final trimmed = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final normalized = trimmed.endsWith(suffix) ? trimmed : '$trimmed$suffix';
    final uri = Uri.tryParse(normalized);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const LlmException('BYOK 엔드포인트 주소 형식이 올바르지 않습니다.');
    }
    return uri;
  }

  Uri _chatCompletionsUri(String baseUrl) {
    final trimmed = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final normalized = trimmed.endsWith('/chat/completions')
        ? trimmed
        : '$trimmed/chat/completions';
    final uri = Uri.tryParse(normalized);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const LlmException('BYOK 엔드포인트 주소 형식이 올바르지 않습니다.');
    }
    return uri;
  }

  String _roleFor(String sender) => switch (sender.trim().toLowerCase()) {
    'teacher' => 'user',
    'student' => 'assistant',
    _ => 'user',
  };

  String? _choiceContent(Object? decoded) {
    if (decoded is! Map) return null;
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty || choices.first is! Map) {
      return null;
    }
    final message = (choices.first as Map)['message'];
    if (message is! Map) return null;
    final content = message['content'];
    if (content is String) return content;
    if (content is List) {
      return content
          .whereType<Map>()
          .map((part) => part['text'])
          .whereType<String>()
          .join();
    }
    return null;
  }

  String? _anthropicContent(Object? decoded) {
    if (decoded is! Map || decoded['content'] is! List) return null;
    return (decoded['content'] as List)
        .whereType<Map>()
        .where((part) => part['type'] == 'text' || part['text'] is String)
        .map((part) => part['text'])
        .whereType<String>()
        .join();
  }

  String _httpFailure(int statusCode, String body) {
    final detail = body.trim();
    final suffix = detail.isEmpty ? '' : ' (${_shorten(detail)})';
    return switch (statusCode) {
      401 || 403 => 'API 키가 거부되었습니다. 인증 설정을 확인해 주세요.$suffix',
      404 => '엔드포인트나 모델을 찾지 못했습니다.$suffix',
      429 => '요청 한도에 도달했습니다. 잠시 후 다시 시도해 주세요.$suffix',
      >= 500 => 'LLM 서버에 일시적인 문제가 발생했습니다.$suffix',
      _ => 'LLM 요청에 실패했습니다. (HTTP $statusCode)$suffix',
    };
  }

  String _shorten(String value) =>
      value.length <= 200 ? value : '${value.substring(0, 200)}…';
}

bool _isRetryableStatus(int statusCode) =>
    statusCode == 502 || statusCode == 503 || statusCode == 504;

bool isTransientLlmNetworkError(Object error) {
  if (error is http.ClientException ||
      error is SocketException ||
      error is HandshakeException ||
      error is HttpException ||
      error is TimeoutException) {
    return true;
  }
  return error is LlmException &&
      error.cause != null &&
      isTransientLlmNetworkError(error.cause!);
}
