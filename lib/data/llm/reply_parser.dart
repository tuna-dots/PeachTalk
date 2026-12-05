import 'dart:convert';

import 'llm_provider.dart';

const allowedMoodStates = {
  '평온',
  '기쁨',
  '부끄러움',
  '서운함',
  '삐짐',
  '화남',
};

LlmReplyResult parseStructuredLlmReply(String rawText) {
  final cleaned = _stripCodeFence(rawText.trim());
  final candidates = <String>[
    cleaned,
    ?_firstBalancedJsonObject(cleaned),
  ];

  for (final candidate in candidates) {
    try {
      final decoded = jsonDecode(candidate);
      if (decoded is! Map<String, dynamic>) continue;

      final messages = _stringList(decoded['messages'], 6);
      if (messages.isEmpty) continue;

      LlmMoodUpdate? moodUpdate;
      final mood = decoded['mood'];
      if (mood is Map) {
        final rawState = mood['state'];
        final state = rawState is String ? rawState.trim() : '';
        if (allowedMoodStates.contains(state)) {
          final rawNote = mood['note'];
          var note = rawNote is String ? rawNote.trim() : '';
          if (note.length > 100) note = note.substring(0, 100);
          moodUpdate = LlmMoodUpdate(state: state, note: note);
        }
      }

      return LlmReplyResult(
        messages: messages,
        choices: _stringList(decoded['choices'], 2),
        moodUpdate: moodUpdate,
      );
    } on FormatException {
      // Try the next candidate, then fall back to plain-text bubbles.
    }
  }

  return LlmReplyResult(messages: _fallbackBubbles(cleaned));
}

String _stripCodeFence(String text) {
  final match = RegExp(
    r'^```(?:json)?\s*([\s\S]*?)\s*```$',
    caseSensitive: false,
  ).firstMatch(text);
  return match?.group(1)?.trim() ?? text;
}

String? _firstBalancedJsonObject(String text) {
  var start = -1;
  var depth = 0;
  var inString = false;
  var escaped = false;

  for (var index = 0; index < text.length; index++) {
    final character = text[index];
    if (start < 0) {
      if (character == '{') {
        start = index;
        depth = 1;
      }
      continue;
    }

    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (character == r'\') {
        escaped = true;
      } else if (character == '"') {
        inString = false;
      }
      continue;
    }

    if (character == '"') {
      inString = true;
    } else if (character == '{') {
      depth++;
    } else if (character == '}') {
      depth--;
      if (depth == 0) return text.substring(start, index + 1);
    }
  }
  return null;
}

List<String> _stringList(Object? value, int maximum) {
  if (value is! List) return const [];
  return value
      .whereType<String>()
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .take(maximum)
      .toList(growable: false);
}

List<String> _fallbackBubbles(String text) {
  final normalized = text.trim();
  if (normalized.isEmpty) return const [];

  var parts = normalized.split(RegExp(r'\n\s*\n|\r?\n'));
  if (parts.length == 1) {
    parts = normalized.split(RegExp(r'(?<=[.!?。！？])\s+'));
  }

  final bubbles = parts
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .take(3)
      .toList(growable: false);
  return bubbles.isEmpty ? <String>[normalized] : bubbles;
}
