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
       _httpClient = httpClient ?? http.Client();

  final SecureCredentialStore credentialStore;
  final PromptAssembler _promptAssembler;
  final http.Client _httpClient;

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

  Future<String> _complete({
    required String systemInstruction,
    List<LlmPromptMessage> messages = const [],
    String? userPrompt,
  }) async {
    final config = (await credentialStore.loadSettings()).byok;
    if (!config.isConfigured) {
      throw const LlmException('BYOK 엔드포인트, 모델, API 키 설정을 확인해 주세요.');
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
      final response = await _httpClient.post(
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
    }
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
