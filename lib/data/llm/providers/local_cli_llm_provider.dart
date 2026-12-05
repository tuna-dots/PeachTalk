import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../local/models/local_models.dart';
import '../llm_provider.dart';
import '../prompt_assembler.dart';
import '../reply_parser.dart';
import '../secure_credential_store.dart';
import 'byok_llm_provider.dart';

typedef CliProcessRunner = Future<CliProcessResult> Function(
  String executable,
  List<String> arguments,
  String stdinText,
  Duration timeout,
);

final class CliProcessResult {
  const CliProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

class LocalCliLlmProvider implements LlmProvider {
  LocalCliLlmProvider({
    required this.credentialStore,
    PromptAssembler? promptAssembler,
    CliProcessRunner? processRunner,
  }) : _promptAssembler = promptAssembler ?? PromptAssembler(),
       _processRunner = processRunner ?? _runProcess;

  final SecureCredentialStore credentialStore;
  final PromptAssembler _promptAssembler;
  final CliProcessRunner _processRunner;

  @override
  String get id => 'local-cli';

  @override
  String get displayName => '로컬 CLI';

  @override
  Future<bool> isConfigured() async =>
      (await credentialStore.loadSettings()).localCli.isConfigured;

  @override
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload) async {
    final assembled = _promptAssembler.assembleChatPrompt(payload);
    final history = assembled.messages.map((message) {
      final speaker = message.sender == 'teacher' ? '선생님' : '학생';
      return '$speaker: ${message.content.trim()}';
    }).join('\n');
    final prompt = '[시스템 지침]\n${assembled.systemInstruction.trim()}\n\n'
        '[대화 기록]\n${history.isEmpty ? "(없음)" : history}\n\n'
        '[최종 지시]\n반드시 JSON 객체만 출력해.';
    return parseStructuredLlmReply(await _complete(prompt));
  }

  @override
  Future<String> summarizeMemory(MemorySummaryRequest request) async {
    final prompt = '[시스템 지침]\n'
        '${_promptAssembler.buildMemorySummarySystemInstruction()}\n\n'
        '[요약할 내용]\n${_promptAssembler.buildMemorySummaryUserPrompt(request)}';
    return normalizeMemoryText(await _complete(prompt));
  }

  Future<String> testConnection() async {
    final output = await _complete('OK만 출력해.');
    if (output.trim().isEmpty) {
      throw const LlmException('CLI가 빈 응답을 반환했습니다. 설정을 확인해 주세요.');
    }
    return 'CLI 연결 성공: 로컬 명령이 정상적으로 응답했습니다.';
  }

  Future<String> _complete(String prompt) async {
    final config = (await credentialStore.loadSettings()).localCli;
    if (!config.isConfigured) {
      throw const LlmException('로컬 CLI 실행 명령을 입력해 주세요.');
    }
    final args = splitCliArguments(config.arguments);
    _appendModelArgument(args, config);
    final usesPromptPlaceholder = args.any((arg) => arg.contains('{prompt}'));
    final resolvedArgs = args
        .map((arg) => arg.replaceAll('{prompt}', prompt))
        .toList(growable: false);
    try {
      final result = await _processRunner(
        config.executable.trim(),
        resolvedArgs,
        usesPromptPlaceholder ? '' : prompt,
        const Duration(seconds: 90),
      );
      if (result.exitCode != 0) {
        final detail = result.stderr.trim();
        throw LlmException(
          'CLI 실행이 종료 코드 ${result.exitCode}로 실패했습니다.'
          '${detail.isEmpty ? '' : ' ${_shorten(detail)}'}',
        );
      }
      return result.stdout;
    } on LlmException {
      rethrow;
    } on TimeoutException catch (error) {
      throw LlmException('CLI 응답 시간이 90초를 초과했습니다.', error);
    } on ProcessException catch (error) {
      throw LlmException(
        'CLI를 찾거나 실행하지 못했습니다: ${config.executable.trim()}',
        error,
      );
    } on IOException catch (error) {
      throw LlmException('CLI 입출력 중 오류가 발생했습니다.', error);
    }
  }

  void _appendModelArgument(List<String> args, LocalCliConfig config) {
    final model = config.model.trim();
    if (model.isEmpty || args.contains('--model') || args.contains('-m')) return;
    switch (config.preset) {
      case LocalCliPreset.claude:
        args.addAll(['--model', model]);
      case LocalCliPreset.codex:
      case LocalCliPreset.gemini:
        args.addAll(['-m', model]);
      case LocalCliPreset.custom:
        break;
    }
  }

  static String _shorten(String text) =>
      text.length <= 300 ? text : '${text.substring(0, 300)}…';
}

List<String> splitCliArguments(String source) {
  final result = <String>[];
  final current = StringBuffer();
  String? quote;
  var escaped = false;
  void flush() {
    if (current.isNotEmpty) {
      result.add(current.toString());
      current.clear();
    }
  }
  for (final rune in source.runes) {
    final char = String.fromCharCode(rune);
    if (escaped) {
      current.write(char);
      escaped = false;
    } else if (char == r'\' && quote != "'") {
      escaped = true;
    } else if (quote != null) {
      if (char == quote) {
        quote = null;
      } else {
        current.write(char);
      }
    } else if (char == '"' || char == "'") {
      quote = char;
    } else if (char.trim().isEmpty) {
      flush();
    } else {
      current.write(char);
    }
  }
  if (escaped) current.write(r'\');
  flush();
  return result;
}

Future<CliProcessResult> _runProcess(
  String executable,
  List<String> arguments,
  String stdinText,
  Duration timeout,
) async {
  final processEnvironment = Map<String, String>.of(Platform.environment);
  var resolvedExecutable = executable;
  if (Platform.isMacOS || Platform.isLinux) {
    final executableDirectories = _unixCliExecutableDirectories(
      processEnvironment,
    );
    processEnvironment['PATH'] = executableDirectories.join(':');
    if (!executable.contains('/')) {
      for (final directory in executableDirectories) {
        final candidate = '$directory/$executable';
        if (File(candidate).existsSync()) {
          resolvedExecutable = candidate;
          break;
        }
      }
    }
  }

  final process = await Process.start(
    resolvedExecutable,
    arguments,
    runInShell: Platform.isWindows,
    environment: processEnvironment,
  );
  final stdoutFuture = utf8.decoder.bind(process.stdout).join();
  final stderrFuture = utf8.decoder.bind(process.stderr).join();
  if (stdinText.isNotEmpty) process.stdin.write(stdinText);
  await process.stdin.close();
  try {
    final exitCode = await process.exitCode.timeout(timeout);
    return CliProcessResult(
      exitCode: exitCode,
      stdout: await stdoutFuture,
      stderr: await stderrFuture,
    );
  } on TimeoutException {
    process.kill();
    rethrow;
  }
}

List<String> _unixCliExecutableDirectories(Map<String, String> environment) {
  final home = environment['HOME'];
  final directories = <String>[
    '/opt/homebrew/bin',
    '/usr/local/bin',
    if (home != null && home.isNotEmpty) ...[
      '$home/.local/bin',
      '$home/.npm-global/bin',
      '$home/.volta/bin',
      '$home/.asdf/shims',
    ],
    '/opt/local/bin',
    ...?environment['PATH']?.split(':'),
  ];
  return directories.where((directory) => directory.isNotEmpty).toSet().toList();
}
