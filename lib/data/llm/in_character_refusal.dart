import '../../data/local/app_database.dart';
import '../voice/voice_settings.dart';
import 'llm_provider.dart';

enum StudentMood {
  angry('화남'),
  hurt('서운함');

  const StudentMood(this.label);
  final String label;
}

bool isRoboticAiRefusalText(String text) {
  final normalized = text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.isEmpty) return false;
  const markers = <String>[
    'ai 언어 모델로서',
    '인공지능으로서',
    '정책상',
    '안전 가이드라인',
    '부적절한 요청이라 도와드릴 수',
    "i'm sorry, i can't assist",
    'i’m sorry, i can’t assist',
    'i cannot fulfill this request',
    'as an ai',
    'content policy',
    'safety policy',
    'policy guidelines',
  ];
  return markers.any(normalized.contains);
}

bool isSafetyBlockError(Object error) {
  final message = error.toString().toLowerCase();
  const markers = <String>[
    'prohibited_content',
    'content_filter',
    'content policy',
    'content_policy',
    'policy violation',
    'safety_ratings',
    'finish_reason: safety',
    'finishreason: safety',
    'blocked_reason',
    'safety block',
  ];
  return markers.any(message.contains);
}

LlmReplyResult buildInCharacterChatRefusal(Student student) {
  final style = '${student.systemPrompt} ${student.typingStyle}'.toLowerCase();
  final polite = style.contains('존댓말') ||
      style.contains('합니다') ||
      style.contains('해요체');
  final shy = style.contains('수줍') ||
      style.contains('부끄') ||
      style.contains('소심');
  final mood = shy ? StudentMood.hurt : StudentMood.angry;
  final messages = shy
      ? <String>[
          polite ? '그런 부탁은 곤란해요, 선생님…' : '그런 부탁은 곤란해, 선생님…',
          polite ? '더는 말씀하지 말아 주세요.' : '더는 말하지 말아 줘.',
        ]
      : <String>[
          polite ? '그건 선을 넘으셨어요, 선생님.' : '그건 선 넘었어, 선생님.',
          polite ? '싫어요. 그런 부탁은 들어드리지 않을 거예요.' : '싫어. 그런 부탁은 안 들어줄 거야.',
        ];
  return LlmReplyResult(
    messages: messages,
    moodUpdate: LlmMoodUpdate(
      state: mood.label,
      note: mood == StudentMood.hurt ? '불편한 부탁에 마음이 상함' : '선을 넘은 부탁에 화가 남',
    ),
  );
}

({String spoken, String koreanSubtitle}) buildInCharacterVoiceRefusal(
  Student student,
  VoiceLanguage language,
) {
  final style = '${student.systemPrompt} ${student.typingStyle}'.toLowerCase();
  final polite = style.contains('존댓말') || style.contains('합니다');
  if (language == VoiceLanguage.jp) {
    return (
      spoken: polite
          ? '先生、それは困ります。そういうお願いは聞けません。'
          : '先生、それは無理。そんなお願いは聞かないよ。',
      koreanSubtitle: polite
          ? '선생님, 그건 곤란해요. 그런 부탁은 들어드릴 수 없어요.'
          : '선생님, 그건 무리야. 그런 부탁은 안 들어줄 거야.',
    );
  }
  final spoken = polite
      ? '선생님, 그건 곤란해요. 그런 부탁은 들어드리지 않을 거예요.'
      : '선생님, 그건 싫어. 그런 부탁은 안 들어줄 거야.';
  return (spoken: spoken, koreanSubtitle: spoken);
}
