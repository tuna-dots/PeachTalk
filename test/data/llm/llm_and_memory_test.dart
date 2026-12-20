import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:peachtalk/core/utils/utc_clock.dart';
import 'package:peachtalk/data/llm/in_character_refusal.dart';
import 'package:peachtalk/data/llm/llm_provider.dart';
import 'package:peachtalk/data/llm/memory_summarizer.dart';
import 'package:peachtalk/data/llm/prompt_assembler.dart';
import 'package:peachtalk/data/llm/providers/byok_llm_provider.dart';
import 'package:peachtalk/data/llm/providers/chatgpt_oauth_provider.dart';
import 'package:peachtalk/data/llm/providers/local_cli_llm_provider.dart';
import 'package:peachtalk/data/llm/reply_parser.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/models/local_models.dart';

void main() {
  const promptPayload = LlmPromptPayload(
    systemPrompt: '항상 차분하게 대화한다.',
    typingStyle: '짧은 문장과 줄임말을 쓴다.',
    teacherDisplayName: '선생님A',
    sharedNotes: '복숭아를 좋아한다.',
    memoryText: '- 내일 도서관에서 만나기로 함',
    moodState: '서운함',
    moodNote: '선생님의 답장을 기다리는 중',
    recentMessages: [
      LlmPromptMessage(sender: 'teacher', content: '안녕?'),
      LlmPromptMessage(sender: 'student', content: '응, 안녕.'),
    ],
  );

  group('PromptAssembler', () {
    test('welcomes wholesome romance without real-world minor framing', () {
      final instruction = PromptAssembler()
          .assembleChatPrompt(promptPayload)
          .systemInstruction;

      expect(instruction, contains('건전한 연애 감정'));
      expect(instruction, contains('설렘, 고백, 데이트 약속'));
      expect(instruction, contains('절대 선을 넘은 요청으로 오해하거나 거절하지 말고'));
      expect(instruction, isNot(contains('십대 학생')));
    });

    test('embeds Korean current time context', () {
      final hint = buildCurrentTimeContextHint(
        DateTime(2026, 10, 17, 19, 30),
        lastMessageLocal: DateTime(2026, 10, 17, 15, 20),
      );
      final payload = LlmPromptPayload(
        systemPrompt: promptPayload.systemPrompt,
        typingStyle: promptPayload.typingStyle,
        teacherDisplayName: promptPayload.teacherDisplayName,
        sharedNotes: promptPayload.sharedNotes,
        memoryText: promptPayload.memoryText,
        recentMessages: promptPayload.recentMessages,
        currentContextHint: hint,
      );

      expect(hint, contains('토요일(주말)'));
      expect(hint, contains('오후 7시 30분'));
      expect(hint, contains('저녁'));
      expect(hint, contains('가을'));
      expect(hint, contains('약 4시간 전'));
      expect(
        PromptAssembler().assembleChatPrompt(payload).systemInstruction,
        contains('현재 시각 및 상황 맥락:\n$hint'),
      );
    });

    test('embeds all public context and explicitly forbids hidden stats', () {
      final assembled = PromptAssembler().assembleChatPrompt(promptPayload);

      expect(assembled.systemInstruction, contains(promptPayload.systemPrompt));
      expect(assembled.systemInstruction, contains(promptPayload.typingStyle));
      expect(
        assembled.systemInstruction,
        contains(promptPayload.teacherDisplayName),
      );
      expect(assembled.systemInstruction, contains(promptPayload.sharedNotes));
      expect(assembled.systemInstruction, contains(promptPayload.memoryText));
      expect(assembled.systemInstruction, contains(promptPayload.moodState));
      expect(assembled.systemInstruction, contains(promptPayload.moodNote));
      expect(assembled.systemInstruction, contains('숫자형 호감도'));
      expect(assembled.systemInstruction, contains('숨겨진 상태값'));
      expect(assembled.systemInstruction, contains('절대 출력하지 마'));
      expect(assembled.systemInstruction, contains('감정 기복'));
      expect(assembled.messages, hasLength(2));
      expect(assembled.messages[0].sender, 'teacher');
      expect(assembled.messages[0].content, '안녕?');
      expect(assembled.messages[1].sender, 'student');
      expect(assembled.messages[1].content, '응, 안녕.');
    });

    test('forbids rough banmal endings unless the persona requires them', () {
      final instruction = PromptAssembler()
          .assembleChatPrompt(promptPayload)
          .systemInstruction;

      expect(instruction, contains('~냐?'));
      expect(instruction, contains('~냐고'));
      expect(instruction, contains('~하냐'));
      expect(instruction, contains('거친 불량배·남자아이식 어미를 쓰지 말고'));
      expect(instruction, contains('~할까?'));
    });

    test('includes fanon meme guidance only when explicitly enabled', () {
      const fanonMemePrompt = '팬덤에서는 복숭아 애호가로 유명하다.';
      const disabledPayload = LlmPromptPayload(
        systemPrompt: '학생 페르소나',
        typingStyle: '간결한 말투',
        teacherDisplayName: '선생님',
        sharedNotes: '',
        memoryText: '',
        recentMessages: [],
        fanonMemePrompt: fanonMemePrompt,
      );
      const enabledPayload = LlmPromptPayload(
        systemPrompt: '학생 페르소나',
        typingStyle: '간결한 말투',
        teacherDisplayName: '선생님',
        sharedNotes: '',
        memoryText: '',
        recentMessages: [],
        fanonMemePrompt: fanonMemePrompt,
        includeFanonMemes: true,
      );

      final assembler = PromptAssembler();
      expect(
        assembler.assembleChatPrompt(disabledPayload).systemInstruction,
        isNot(contains(fanonMemePrompt)),
      );
      expect(
        assembler.assembleChatPrompt(enabledPayload).systemInstruction,
        contains(fanonMemePrompt),
      );
    });
  });

  group('parseStructuredLlmReply', () {
    test('parses clean JSON', () {
      final result = parseStructuredLlmReply(
        '{"messages":["첫 번째","두 번째"],"choices":["가","나"]}',
      );

      expect(result.messages, ['첫 번째', '두 번째']);
      expect(result.choices, ['가', '나']);
    });

    test('parses a valid mood update', () {
      final result = parseStructuredLlmReply(
        '{"messages":["흥"],"mood":{"state":"삐짐","note":"조금 삐진 상태"}}',
      );

      expect(result.moodUpdate?.state, '삐짐');
      expect(result.moodUpdate?.note, '조금 삐진 상태');
    });

    test('ignores an invalid mood state safely', () {
      final result = parseStructuredLlmReply(
        '{"messages":["괜찮아"],"mood":{"state":"폭주","note":"무시할 값"}}',
      );

      expect(result.messages, ['괜찮아']);
      expect(result.moodUpdate, isNull);
    });

    test('parses markdown JSON fences and truncates choices to two', () {
      final result = parseStructuredLlmReply('''
```json
{"messages":["좋아"],"choices":["하나","둘","셋"]}
```
''');

      expect(result.messages, ['좋아']);
      expect(result.choices, ['하나', '둘']);
    });

    test('falls back to plain-text bubbles without throwing', () {
      late LlmReplyResult result;
      expect(
        () => result = parseStructuredLlmReply('첫 문장.\n둘째 문장.'),
        returnsNormally,
      );
      expect(result.messages, ['첫 문장.', '둘째 문장.']);
      expect(result.choices, isEmpty);
    });
  });

  group('isSafetyBlockError', () {
    test('matches specific policy blocks but not generic firewall errors', () {
      expect(isSafetyBlockError(Exception('Connection blocked by firewall')), isFalse);
      expect(isSafetyBlockError(Exception('prohibited_content')), isTrue);
      expect(isSafetyBlockError(Exception('content_policy')), isTrue);
    });
  });

  group('SecureCredentialStore', () {
    test('Grok preset exposes xAI defaults', () {
      expect(ByokPreset.grok.defaultBaseUrl, 'https://api.x.ai/v1');
      expect(ByokPreset.grok.defaultModel, 'grok-4.7');
    });

    test('round-trips the include-fanon-memes setting', () async {
      final store = SecureCredentialStore(InMemorySecureKeyValueStore());

      expect((await store.loadSettings()).includeFanonMemes, isFalse);
      await store.saveIncludeFanonMemes(true);
      expect((await store.loadSettings()).includeFanonMemes, isTrue);
      await store.saveIncludeFanonMemes(false);
      expect((await store.loadSettings()).includeFanonMemes, isFalse);
    });

    test(
      'keeps host id on sign-out and round-trips BYOK configuration',
      () async {
        final store = SecureCredentialStore(InMemorySecureKeyValueStore());
        final credentials = ChatGptOAuthCredentials(
          extAgentHostId: 'stable-host',
          clientId: 'client',
          accessToken: 'access',
          refreshToken: 'refresh',
          expiresAtUtc: DateTime.utc(2030),
          model: 'gpt-test',
        );
        const byok = ByokConfig(
          preset: ByokPreset.openrouter,
          baseUrl: 'https://openrouter.example/v1',
          model: 'vendor/model',
          apiKey: 'byok-secret',
        );

        await store.saveChatGptCredentials(credentials);
        await store.saveByokConfig(byok);
        await store.clearChatGptSession();
        final loaded = await store.loadSettings();

        expect(loaded.oauth.extAgentHostId, 'urn:uuid:stable-host');
        expect(loaded.oauth.accessToken, isEmpty);
        expect(loaded.oauth.refreshToken, isEmpty);
        expect(loaded.byok.preset, ByokPreset.openrouter);
        expect(loaded.byok.baseUrl, byok.baseUrl);
        expect(loaded.byok.model, byok.model);
        expect(loaded.byok.apiKey, byok.apiKey);
      },
    );
  });

  group('ByokLlmProvider', () {
    test('Grok uses the OpenAI-compatible chat completions API', () async {
      final credentials = SecureCredentialStore(InMemorySecureKeyValueStore());
      await credentials.saveByokConfig(
        const ByokConfig(
          preset: ByokPreset.grok,
          baseUrl: 'https://api.x.ai/v1',
          model: 'grok-4.7',
          apiKey: 'xai-test-key',
        ),
      );
      final client = MockClient((request) async {
        expect(request.url.toString(), 'https://api.x.ai/v1/chat/completions');
        expect(request.headers['authorization'], 'Bearer xai-test-key');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'grok-4.7');
        expect(body['messages'], isA<List<dynamic>>());
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '{"messages":["Grok 응답"]}'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final result = await ByokLlmProvider(
        credentialStore: credentials,
        httpClient: client,
      ).generateReply(promptPayload);

      expect(result.messages, ['Grok 응답']);
    });

    test('Claude uses Messages API and normalizes message roles', () async {
      final credentials = SecureCredentialStore(InMemorySecureKeyValueStore());
      await credentials.saveByokConfig(
        const ByokConfig(
          preset: ByokPreset.claude,
          baseUrl: 'https://api.anthropic.com/v1/',
          model: 'claude-sonnet-test',
          apiKey: 'sk-ant-test',
        ),
      );
      final client = MockClient((request) async {
        expect(request.url.toString(), 'https://api.anthropic.com/v1/messages');
        expect(request.headers['x-api-key'], 'sk-ant-test');
        expect(request.headers['anthropic-version'], '2023-06-01');
        expect(request.headers.containsKey('authorization'), isFalse);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'claude-sonnet-test');
        expect(body['max_tokens'], 1024);
        expect(body['system'], isA<String>());
        final messages = body['messages'] as List<dynamic>;
        expect(messages, [
          {'role': 'user', 'content': '(이전 대화를 이어서 진행해 주세요.)'},
          {'role': 'assistant', 'content': '첫 답변\n\n둘째 답변'},
          {'role': 'user', 'content': '이어서 말해 줘'},
        ]);
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': '{"messages":["Claude 응답"]}'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      const payload = LlmPromptPayload(
        systemPrompt: '학생 페르소나',
        typingStyle: '간결하게',
        teacherDisplayName: '선생님',
        sharedNotes: '',
        memoryText: '',
        recentMessages: [
          LlmPromptMessage(sender: 'student', content: '첫 답변'),
          LlmPromptMessage(sender: 'student', content: '둘째 답변'),
          LlmPromptMessage(sender: 'teacher', content: '이어서 말해 줘'),
        ],
      );

      final result = await ByokLlmProvider(
        credentialStore: credentials,
        httpClient: client,
      ).generateReply(payload);

      expect(result.messages, ['Claude 응답']);
    });

    test('Claude fetches models with Anthropic headers', () async {
      final credentials = SecureCredentialStore(InMemorySecureKeyValueStore());
      const config = ByokConfig(
        preset: ByokPreset.claude,
        baseUrl: 'https://api.anthropic.com/v1/messages/',
        model: 'claude-sonnet-test',
        apiKey: 'sk-ant-models',
      );
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.toString(), 'https://api.anthropic.com/v1/models');
        expect(request.headers['x-api-key'], 'sk-ant-models');
        expect(request.headers['anthropic-version'], '2023-06-01');
        expect(request.headers.containsKey('authorization'), isFalse);
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'claude-sonnet-test'},
              {'id': 'claude-haiku-test'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final models = await ByokLlmProvider(
        credentialStore: credentials,
        httpClient: client,
      ).fetchAvailableModels(config);

      expect(models, ['claude-sonnet-test', 'claude-haiku-test']);
    });

    test(
      'OpenAI preset sends bearer auth and parses multiple bubbles',
      () async {
        final credentials = SecureCredentialStore(
          InMemorySecureKeyValueStore(),
        );
        await credentials.saveByokConfig(
          const ByokConfig(
            preset: ByokPreset.openai,
            baseUrl: 'https://api.example/v1/',
            model: 'gpt-test',
            apiKey: 'openai-key',
          ),
        );
        final client = MockClient((request) async {
          expect(
            request.url.toString(),
            'https://api.example/v1/chat/completions',
          );
          expect(request.headers['authorization'], 'Bearer openai-key');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['model'], 'gpt-test');
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content':
                        '{"messages":["첫 말풍선","둘째 말풍선"],"choices":["답장"]}',
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final result = await ByokLlmProvider(
          credentialStore: credentials,
          httpClient: client,
        ).generateReply(promptPayload);

        expect(result.messages, ['첫 말풍선', '둘째 말풍선']);
        expect(result.choices, ['답장']);
      },
    );

    test(
      'Ollama preset omits authorization and succeeds without an API key',
      () async {
        final credentials = SecureCredentialStore(
          InMemorySecureKeyValueStore(),
        );
        await credentials.saveByokConfig(
          const ByokConfig(
            preset: ByokPreset.ollama,
            baseUrl: 'http://localhost:11434/v1',
            model: 'llama3.2',
            apiKey: '',
          ),
        );
        final client = MockClient((request) async {
          expect(request.url.path, '/v1/chat/completions');
          expect(request.headers.containsKey('authorization'), isFalse);
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '{"messages":["올라마 응답"]}'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final provider = ByokLlmProvider(
          credentialStore: credentials,
          httpClient: client,
        );
        expect(await provider.isConfigured(), isTrue);
        expect((await provider.generateReply(promptPayload)).messages, [
          '올라마 응답',
        ]);
      },
    );
  });

  group('LocalCliLlmProvider', () {
    Future<SecureCredentialStore> configured(LocalCliConfig config) async {
      final store = SecureCredentialStore(InMemorySecureKeyValueStore());
      await store.saveLocalCliConfig(config);
      return store;
    }

    test(
      'applies claude, codex, and gemini preset arguments and models',
      () async {
        final cases = <(LocalCliConfig, List<String>)>[
          (
            const LocalCliConfig(
              preset: LocalCliPreset.claude,
              executable: 'claude',
              arguments: '-p --output-format text',
              model: 'claude-test',
            ),
            ['-p', '--output-format', 'text', '--model', 'claude-test'],
          ),
          (
            const LocalCliConfig(
              preset: LocalCliPreset.codex,
              executable: 'codex',
              arguments: 'exec -',
              model: 'codex-test',
            ),
            ['exec', '-', '-m', 'codex-test'],
          ),
          (
            const LocalCliConfig(
              preset: LocalCliPreset.gemini,
              executable: 'gemini',
              arguments: '-p "JSON only"',
              model: 'gemini-test',
            ),
            ['-p', 'JSON only', '-m', 'gemini-test'],
          ),
        ];

        for (final testCase in cases) {
          late String executable;
          late List<String> arguments;
          late String stdinText;
          final provider = LocalCliLlmProvider(
            credentialStore: await configured(testCase.$1),
            processRunner: (command, args, input, timeout) async {
              executable = command;
              arguments = args;
              stdinText = input;
              expect(timeout, const Duration(seconds: 90));
              return const CliProcessResult(
                exitCode: 0,
                stdout: '{"messages":["CLI 응답"],"choices":["답장"]}',
                stderr: '',
              );
            },
          );

          final result = await provider.generateReply(promptPayload);
          expect(executable, testCase.$1.executable);
          expect(arguments, testCase.$2);
          expect(stdinText, contains('[시스템 지침]'));
          expect(stdinText, contains('선생님: 안녕?'));
          expect(result.messages, ['CLI 응답']);
          expect(result.choices, ['답장']);
        }
      },
    );

    test('restores the saved Copilot CLI preset and model', () async {
      final preset = LocalCliPreset.copilot;
      final keyValueStore = InMemorySecureKeyValueStore();
      final store = SecureCredentialStore(keyValueStore);
      await store.saveLocalCliConfig(
        LocalCliConfig(
          preset: preset,
          executable: preset.defaultExecutable,
          arguments: preset.defaultArgs,
          model: 'gpt-5-mini',
        ),
      );
      await store.saveMode(LlmProviderMode.localCli);

      final snapshot = await SecureCredentialStore(keyValueStore)
          .loadSettings();
      expect(snapshot.mode, LlmProviderMode.localCli);
      expect(snapshot.localCli.preset, LocalCliPreset.copilot);
      expect(snapshot.localCli.executable, 'copilot');
      expect(snapshot.localCli.model, 'gpt-5-mini');
    });

    test('does not send temporary chats to Copilot', () async {
      var invoked = false;
      final provider = LocalCliLlmProvider(
        credentialStore: await configured(
          const LocalCliConfig(preset: LocalCliPreset.copilot, executable: 'copilot'),
        ),
        copilotProcessRunner: (_, _, _, _) async {
          invoked = true;
          throw StateError('Unexpected Copilot invocation');
        },
      );
      await expectLater(
        provider.generateReply(
          const LlmPromptPayload(
            systemPrompt: '',
            typingStyle: '',
            teacherDisplayName: '',
            sharedNotes: '',
            memoryText: '',
            recentMessages: [],
            isTemporary: true,
          ),
        ),
        throwsA(isA<TemporaryChatUnsupported>()),
      );
      expect(invoked, isFalse);
    });

    test('sends Copilot chat and memory prompts via stdin', () async {
      const chatMessage = '다음 줄을 그대로 읽어 줘.\n"따옴표" & | %PATH%';
      const payload = LlmPromptPayload(
        systemPrompt: '항상 차분하게 대화한다.',
        typingStyle: '짧은 문장으로 말한다.',
        teacherDisplayName: '선생님',
        sharedNotes: '',
        memoryText: '',
        recentMessages: [
          LlmPromptMessage(sender: 'teacher', content: chatMessage),
          LlmPromptMessage(sender: 'teacher', content: '@private.txt'),
        ],
      );
      const summary = '- 내일 도서관에서 만나기로 함';
      final inputs = <String>[];
      final provider = LocalCliLlmProvider(
        credentialStore: await configured(
          const LocalCliConfig(
            preset: LocalCliPreset.copilot,
            executable: 'copilot',
            arguments: '--allow-all-tools "{prompt}"',
            model: 'gpt-5-mini',
          ),
        ),
        copilotProcessRunner: (executable, args, input, _) async {
          expect(executable, 'copilot');
          expect(
            args,
            containsAll([
              '--silent',
              '--no-ask-user',
              '--available-tools=ask_user',
              '--excluded-tools=ask_user',
              '--disable-builtin-mcps',
              '--model=gpt-5-mini',
            ]),
          );
          expect(args, isNot(contains('--allow-all-tools')));
          expect(args.any((arg) => arg.contains(chatMessage)), isFalse);
          inputs.add(input);
          return CliProcessResult(
            exitCode: 0,
            stdout: inputs.length == 1
                ? '{"messages":["코파일럿 응답"],"choices":["답장"]}'
                : '\n  $summary  \n',
            stderr: '',
          );
        },
      );

      final reply = await provider.generateReply(payload);
      expect(reply.messages, ['코파일럿 응답']);
      expect(reply.choices, ['답장']);
      expect(inputs.single, contains(chatMessage));
      expect(inputs.single, isNot(contains('@private.txt')));
      expect(inputs.single, contains('private.txt'));
      expect(inputs.single, contains('[최종 지시]'));
      expect(
        await provider.summarizeMemory(
          const MemorySummaryRequest(
            currentMemoryText: '- 도서관을 자주 이용함',
            unsummarizedMessages: [
              LlmPromptMessage(sender: 'teacher', content: '내일 도서관에서 만나자.'),
            ],
          ),
        ),
        summary,
      );
      expect(inputs.last, contains('도서관을 자주 이용함'));
      expect(inputs.last, contains('내일 도서관에서 만나자.'));
    });

    test(
      'uses the Copilot CLI model default when the model is blank',
      () async {
        final provider = LocalCliLlmProvider(
          credentialStore: await configured(
            const LocalCliConfig(
              preset: LocalCliPreset.copilot,
              executable: 'copilot',
              arguments: '',
            ),
          ),
          copilotProcessRunner: (_, args, input, _) async {
            expect(
              args.any((arg) => arg == '--model' || arg.startsWith('--model=')),
              isFalse,
            );
            expect(input, contains('OK'));
            return const CliProcessResult(
              exitCode: 0,
              stdout: 'OK',
              stderr: '',
            );
          },
        );

        expect(await provider.testConnection(), contains('연결 성공'));
      },
    );

    test(
      'replaces a custom prompt placeholder instead of using stdin',
      () async {
        late List<String> arguments;
        late String stdinText;
        final provider = LocalCliLlmProvider(
          credentialStore: await configured(
            const LocalCliConfig(
              preset: LocalCliPreset.custom,
              executable: 'my-cli',
              arguments: 'run --prompt "{prompt}"',
            ),
          ),
          processRunner: (_, args, input, _) async {
            arguments = args;
            stdinText = input;
            return const CliProcessResult(
              exitCode: 0,
              stdout: '{"messages":["custom"]}',
              stderr: '',
            );
          },
        );

        await provider.generateReply(promptPayload);
        expect(arguments, hasLength(3));
        expect(arguments[0], 'run');
        expect(arguments[1], '--prompt');
        expect(arguments[2], contains('[최종 지시]'));
        expect(stdinText, isEmpty);
      },
    );

    test('reports a non-zero process exit with stderr detail', () async {
      final provider = LocalCliLlmProvider(
        credentialStore: await configured(
          const LocalCliConfig(
            preset: LocalCliPreset.codex,
            executable: 'codex',
            arguments: 'exec -',
          ),
        ),
        processRunner: (_, _, _, _) async => const CliProcessResult(
          exitCode: 7,
          stdout: '',
          stderr: 'authentication required',
        ),
      );

      await expectLater(
        provider.generateReply(promptPayload),
        throwsA(
          isA<LlmException>()
              .having(
                (error) => error.toString(),
                'message',
                contains('종료 코드 7'),
              )
              .having(
                (error) => error.toString(),
                'stderr',
                contains('authentication required'),
              ),
        ),
      );
    });
  });

  group('ChatGptOAuthProvider', () {
    final responsesEndpoint = Uri.parse('https://chat.example/responses');
    final tokenEndpoint = Uri.parse('https://auth.example/token');

    test(
      'sends non-stored streaming request and concatenates SSE deltas',
      () async {
        final credentials = SecureCredentialStore(
          InMemorySecureKeyValueStore(),
        );
        await credentials.saveChatGptCredentials(
          ChatGptOAuthCredentials(
            extAgentHostId: 'host',
            clientId: 'client',
            accessToken: 'valid-token',
            refreshToken: 'refresh',
            expiresAtUtc: DateTime.utc(2031),
            model: 'gpt-stream',
          ),
        );
        final client = MockClient((request) async {
          expect(request.url, responsesEndpoint);
          expect(request.headers['authorization'], 'Bearer valid-token');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['store'], isFalse);
          expect(body['stream'], isTrue);
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"messages\\":[\\"SSE"}'
            '\n\n'
            'data: {"type":"response.output_text.delta","delta":" 응답\\"]}"}'
            '\n\n'
            'data: [DONE]\n\n',
            200,
            headers: {'content-type': 'text/event-stream; charset=utf-8'},
          );
        });
        final provider = ChatGptOAuthProvider(
          credentialStore: credentials,
          httpClient: client,
          utcClock: _FixedClock(DateTime.utc(2030)),
          config: ChatGptOAuthConfig(
            responsesEndpoint: responsesEndpoint,
            tokenEndpoint: tokenEndpoint,
          ),
        );

        final result = await provider.generateReply(promptPayload);

        expect(result.messages, ['SSE 응답']);
      },
    );

    test('decodes UTF-8 Korean SSE without a charset header', () async {
      final credentials = SecureCredentialStore(
        InMemorySecureKeyValueStore(),
      );
      await credentials.saveChatGptCredentials(
        ChatGptOAuthCredentials(
          extAgentHostId: 'host',
          clientId: 'client',
          accessToken: 'valid-token',
          refreshToken: 'refresh',
          expiresAtUtc: DateTime.utc(2031),
          model: 'gpt-stream',
        ),
      );
      final sse =
          'data: {"type":"response.output_text.delta","delta":"{\\"messages\\":[\\"한글 응답\\"]}"}\n\n'
          'data: [DONE]\n\n';
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(sse),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final provider = ChatGptOAuthProvider(
        credentialStore: credentials,
        httpClient: client,
        utcClock: _FixedClock(DateTime.utc(2030)),
        config: ChatGptOAuthConfig(
          responsesEndpoint: responsesEndpoint,
          tokenEndpoint: tokenEndpoint,
        ),
      );

      final result = await provider.generateReply(promptPayload);

      expect(result.messages, ['한글 응답']);
      expect(result.messages.single, isNot(contains('�')));
      expect(result.messages.single, isNot(contains('í')));
    });

    test(
      'refreshes an expired token and persists the new access token',
      () async {
        final credentials = SecureCredentialStore(
          InMemorySecureKeyValueStore(),
        );
        await credentials.saveChatGptCredentials(
          ChatGptOAuthCredentials(
            extAgentHostId: 'host',
            clientId: 'client-id',
            accessToken: 'expired-token',
            refreshToken: 'refresh-token',
            expiresAtUtc: DateTime.utc(2029),
            model: 'gpt-refresh',
          ),
        );
        var tokenCalls = 0;
        final client = MockClient((request) async {
          if (request.url == tokenEndpoint) {
            tokenCalls++;
            expect(request.bodyFields['grant_type'], 'refresh_token');
            expect(request.bodyFields['refresh_token'], 'refresh-token');
            return http.Response(
              jsonEncode({
                'access_token': 'new-access-token',
                'refresh_token': 'new-refresh-token',
                'expires_in': 3600,
              }),
              200,
            );
          }
          expect(request.url, responsesEndpoint);
          expect(request.headers['authorization'], 'Bearer new-access-token');
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"messages\\":[\\"갱신 완료\\"]}"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream; charset=utf-8'},
          );
        });
        final provider = ChatGptOAuthProvider(
          credentialStore: credentials,
          httpClient: client,
          utcClock: _FixedClock(DateTime.utc(2030)),
          config: ChatGptOAuthConfig(
            responsesEndpoint: responsesEndpoint,
            tokenEndpoint: tokenEndpoint,
          ),
        );

        expect((await provider.generateReply(promptPayload)).messages, [
          '갱신 완료',
        ]);
        expect(tokenCalls, 1);
        final saved = (await credentials.loadSettings()).oauth;
        expect(saved.accessToken, 'new-access-token');
        expect(saved.refreshToken, 'new-refresh-token');
      },
    );
  });

  group('MemorySummarizer', () {
    test('does not call the LLM below the teacher-turn threshold', () async {
      final fixture = await _MemoryFixture.create();
      addTearDown(fixture.dispose);
      await fixture.addTeacherMessages(5);

      expect(
        await fixture.summarizer.summarizeIfDue(fixture.studentId),
        isFalse,
      );
      expect(fixture.provider.summaryCalls, 0);
      expect(
        await fixture.repository.watchStudentMemory(fixture.studentId).first,
        isNull,
      );
    });

    test(
      'summarizes 16 turns once, caps memory, and persists the cursor',
      () async {
        final fixture = await _MemoryFixture.create();
        addTearDown(fixture.dispose);
        final messages = await fixture.addTeacherMessages(16);
        fixture.provider.summary = List.generate(
          20,
          (index) => '- 기억 ${index + 1}',
        ).join('\n');

        expect(
          await fixture.summarizer.summarizeIfDue(fixture.studentId),
          isTrue,
        );
        expect(fixture.provider.summaryCalls, 1);
        final memory = await fixture.repository
            .watchStudentMemory(fixture.studentId)
            .first;
        expect(memory, isNotNull);
        expect(
          memory!.memoryText
              .split('\n')
              .where((line) => line.trim().isNotEmpty),
          hasLength(15),
        );
        expect(memory.lastSummarizedMessageId, messages.last.id);

        expect(
          await fixture.summarizer.summarizeIfDue(fixture.studentId),
          isFalse,
        );
        expect(fixture.provider.summaryCalls, 1);
      },
    );

    test(
      'idle trigger summarizes once four unsummarized messages exist',
      () async {
        final fixture = await _MemoryFixture.create();
        addTearDown(fixture.dispose);
        await fixture.addMessages(4);

        expect(
          await fixture.summarizer.summarizeIfDue(
            fixture.studentId,
            isIdleTrigger: true,
          ),
          isTrue,
        );
        expect(fixture.provider.summaryCalls, 1);
        expect(
          await fixture.summarizer.summarizeIfDue(
            fixture.studentId,
            isIdleTrigger: true,
          ),
          isFalse,
        );
        expect(fixture.provider.summaryCalls, 1);
      },
    );
  });
}

final class _FixedClock implements UtcClock {
  const _FixedClock(this.value);

  final DateTime value;

  @override
  DateTime now() => value;
}

final class _RecordingLlmProvider implements LlmProvider {
  int summaryCalls = 0;
  String summary = '- 기억할 내용';

  @override
  String get id => 'recording';

  @override
  String get displayName => 'Recording provider';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async =>
      const LlmReplyResult(messages: ['unused']);

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async {
    summaryCalls++;
    return summary;
  }
}

final class _MemoryFixture {
  _MemoryFixture({
    required this.database,
    required this.repository,
    required this.provider,
    required this.summarizer,
    required this.studentId,
  });

  final AppDatabase database;
  final DriftRepository repository;
  final _RecordingLlmProvider provider;
  final MemorySummarizer summarizer;
  final String studentId;

  static Future<_MemoryFixture> create() async {
    final database = AppDatabase.inMemory();
    final repository = DriftRepository(database);
    const studentId = 'student-1';
    await repository.upsertStudent(
      const StudentDraft(id: studentId, name: '학생', systemPrompt: '학생 프롬프트'),
    );
    final provider = _RecordingLlmProvider();
    final summarizer = MemorySummarizer(
      repository: repository,
      llmProviderReader: () => provider,
      turnThreshold: 16,
      minIdleMessages: 4,
    );
    return _MemoryFixture(
      database: database,
      repository: repository,
      provider: provider,
      summarizer: summarizer,
      studentId: studentId,
    );
  }

  Future<List<Message>> addTeacherMessages(int count) async {
    final messages = <Message>[];
    for (var index = 0; index < count; index++) {
      messages.add(
        await repository.appendMessage(
          MessageDraft(
            id: 'teacher-$index',
            studentId: studentId,
            sender: MessageSender.teacher,
            content: '선생님 메시지 $index',
            createdAt: DateTime.utc(2030, 1, 1, 0, index),
          ),
        ),
      );
    }
    return messages;
  }

  Future<List<Message>> addMessages(int count) async {
    final messages = <Message>[];
    for (var index = 0; index < count; index++) {
      messages.add(
        await repository.appendMessage(
          MessageDraft(
            id: 'message-$index',
            studentId: studentId,
            sender: index.isEven
                ? MessageSender.teacher
                : MessageSender.student,
            content: '대화 $index',
            createdAt: DateTime.utc(2030, 1, 1, 0, index),
          ),
        ),
      );
    }
    return messages;
  }

  Future<void> dispose() async {
    summarizer.dispose();
    await database.close();
  }
}
