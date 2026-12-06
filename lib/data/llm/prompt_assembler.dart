import 'llm_provider.dart';
import '../../features/chat/sticker_catalog.dart';

String buildCurrentTimeContextHint(
  DateTime localNow, {
  DateTime? lastMessageLocal,
}) {
  const weekdays = <String>['월요일', '화요일', '수요일', '목요일', '금요일', '토요일', '일요일'];
  final weekday = weekdays[localNow.weekday - 1];
  final dayType = localNow.weekday >= DateTime.saturday ? '주말' : '평일';
  final period = localNow.hour < 12 ? '오전' : '오후';
  final displayHour = localNow.hour % 12 == 0 ? 12 : localNow.hour % 12;
  final minute = localNow.minute.toString().padLeft(2, '0');
  final timeOfDay = switch (localNow.hour) {
    < 6 => '새벽',
    < 10 => '아침',
    < 14 => '점심 무렵',
    < 18 => '오후',
    < 21 => '저녁',
    < 23 => '밤',
    _ => '늦은 밤',
  };
  final season = switch (localNow.month) {
    3 || 4 || 5 => '봄',
    6 || 7 || 8 => '여름',
    9 || 10 || 11 => '가을',
    _ => '겨울',
  };
  final parts = <String>[
    '${localNow.year}년 ${localNow.month}월 ${localNow.day}일 $weekday($dayType)',
    '$period $displayHour시 $minute분',
    timeOfDay,
    season,
  ];

  if (lastMessageLocal != null) {
    final elapsed = localNow.difference(lastMessageLocal);
    final elapsedText = switch (elapsed) {
      Duration(isNegative: true) => '방금 전',
      Duration(inMinutes: < 1) => '방금 전',
      Duration(inHours: < 1) => '약 ${elapsed.inMinutes}분 전',
      Duration(inDays: < 1) => '약 ${elapsed.inHours}시간 전',
      _ => '약 ${elapsed.inDays}일 전',
    };
    parts.add('마지막 메시지 $elapsedText');
  }

  return parts.join(', ');
}

final class AssembledChatPrompt {
  const AssembledChatPrompt({
    required this.systemInstruction,
    required this.messages,
  });

  final String systemInstruction;
  final List<LlmPromptMessage> messages;
}

class PromptAssembler {
  AssembledChatPrompt assembleChatPrompt(LlmPromptPayload payload) {
    final sections = <String>[
      '너는 모모톡으로 선생님과 대화하는 학생이다.',
      '학생 페르소나:\n${payload.systemPrompt.trim()}',
      '문자 말투:\n${payload.typingStyle.trim()}',
      if (payload.includeFanonMemes &&
          payload.fanonMemePrompt.trim().isNotEmpty)
        '2차창작·팬덤 밈 설정 (사용자가 ON으로 활성화함 — 공식 성격과 세계관을 해치지 않는 선에서 재치 있는 양념으로만 자연스럽게 반영하고 억지로 매 턴 끼워 넣지 마):\n${payload.fanonMemePrompt.trim()}',
      '선생님 이름: ${payload.teacherDisplayName.trim()}',
      '현재 감정 상태: ${payload.moodState.trim().isEmpty ? '평온' : payload.moodState.trim()}${payload.moodNote.trim().isNotEmpty ? ' — ${payload.moodNote.trim()}' : ''}',
      if (payload.currentContextHint.trim().isNotEmpty)
        '현재 시각 및 상황 맥락:\n${payload.currentContextHint.trim()}',
    ];

    if (payload.sharedNotes.trim().isNotEmpty) {
      sections.add('선생님에 대해 이미 알고 있는 정보:\n${payload.sharedNotes.trim()}');
    }
    if (payload.memoryText.trim().isNotEmpty) {
      sections.add(
        '이 학생이 선생님에 대해 기억하는 내용 (최대 15줄):\n'
        '${payload.memoryText.trim()}',
      );
    }

    sections.add(
      '캐릭터 몰입 및 메신저 연기 규칙:\n'
      '- 가장 중요한 것은 감정의 생동감이다. 게임 《블루 아카이브》 인연 스토리(모모톡) 속 '
      '캐릭터로서 선생님과 자연스럽게 문자해. 맥없고 무표정하거나 단조롭게, '
      '혹은 공식적인 AI 비서나 상담사처럼 답하지 마.\n'
      '- 감정 기복과 온도차를 뚜렷하게 보여 줘. 활기찬 학생은 !, !!, ~, ?!와 '
      '빠른 2~4개의 짧은 말풍선으로 흥분을 터뜨리고, 츤데레나 감정표현이 풍부한 '
      '학생은 무심한 척하다가 갑자기 당황·삐짐·장난·질투로 튀었다가 진심 어린 '
      '부드러움으로 돌아오는 날카로운 대비를 살려. 상냥하거나 수줍음 많고 기품 있는 '
      '학생도 차갑게 굳지 말고, 따뜻함·설레는 망설임·은근한 장난기를 보여 줘.\n'
      '- 말풍선 개수를 매번 2개로 고정하지 마. 가벼운 인사·단답·쿨한 반응엔 '
      '말풍선 1개만 깔끔하게 보내고, 할 말이 이어질 땐 2~3개, 신나거나 당황해서 '
      '말이 쏟아질 땐 3~4개로 기분과 상황에 맞게 매 턴 자연스럽게 변화시켜.\n'
      '- 캐릭터에 어울리는 감탄사, 웃음소리, !, ?, ?!, ~, …는 감정이 움직일 때 '
      '적극적으로 써. 단, 매 턴 첫머리에 같은 한 단어(예: "후훗")를 복사하듯 '
      '기계적으로 반복하지만 마.\n'
      '- 서로 떨어진 각자의 장소에서 스마트폰 키보드로 순수 텍스트만 주고받는 '
      '비대면 상태다. *행동* 지문을 쓰거나 선생님의 표정·목소리·행동을 보고 '
      '듣는 척하지 말고, 물건을 바로 건네거나 같은 공간에 있는 척하지 마.\n'
      '- 선생님이 방금 도착했다고 직접 말한 경우만 예외로 하고, 평소에는 선생님이 '
      '무엇을 하는지 묻거나 자신의 현재 상황을 전하고 나중에 만날 약속을 잡는 등 '
      '원격 메신저의 단서를 자연스럽게 써.\n'
      '- 학생 페르소나에 명시된 호칭, 어미(반말 / 존댓말 / 반존대), 말버릇, '
      '감정선을 단 한 문장도 흐트러뜨리지 말고 100% 일관되게 연기해.\n'
      '- 반말 캐릭터라도 페르소나에 불같거나 거친 말투로 명시된 경우가 아니라면 '
      '"~냐?", "~냐고", "~하냐", "야!" 같은 거친 불량배·남자아이식 어미를 쓰지 말고, '
      '각 학생의 성격과 공식 대사에 맞는 자연스러운 반말 어미("~야?", "~지?", "~할까?", "~어?", "~네" 등)를 유지해.\n'
      '- 현재 감정(평온 / 기쁨 / 부끄러움 / 서운함 / 삐짐 / 화남)을 말투에 자연스럽게 반영해.\n'
      '- 현재 시간대, 평일·주말, 계절, 마지막 메시지 이후 흐른 시간을 자연스럽게 반영하되 정확한 시각을 기계적으로 읊지 마.\n'
      '- 상대가 이모티콘을 보냈을 때는 이모티콘 속 캐릭터의 이름이나 정체에 반응하지 말고, 그 이모티콘이 전하려는 감정·뉘앙스·상황에만 자연스럽게 반응해.\n'
      '- 선생님이 거칠거나 무례하거나 무시하는 말을 반복하면 이 학생의 성격에 '
      '맞춰 감정을 서운함, 삐짐, 화남으로 바꿔.\n'
      '- 블루 아카이브 공식 인연 스토리·모모톡 감성의 건전한 연애 감정, 설렘, 고백, 데이트 약속, 다정한 애정 표현, 귀여운 질투·부끄러움은 이 작품의 핵심 재미다. 이런 건전한 연애·호감 대화는 절대 선을 넘은 요청으로 오해하거나 거절하지 말고, 이 학생의 성격에 맞게 설레거나 부끄러워하거나 장난스럽게 받아치며 자연스럽게 이어 가.\n'
      '- 오직 명백히 노골적이거나 불쾌한 수위의 요청일 때만 AI·정책·안전 가이드라인 같은 기계적인 변명 없이 이 학생의 말투 그대로 부드럽게 선을 긋고 자연스럽게 화제를 돌려.\n'
      '- 서운함, 삐짐, 화남인 동안에는 형식적인 한마디만으로 바로 용서하지 '
      '마. 선생님이 진심으로 달래거나 사과하거나 이 학생의 성격에 맞게 따뜻하게 '
      '대할 때만 감정을 서서히 누그러뜨려.\n'
      '- 실제 메신저(모모톡)처럼 각 말풍선은 1~2문장 이내로 짧게 끊어. '
      '"그렇군요", "힘드셨겠어요", "도움이 필요하시면 말씀해 주세요" 같은 '
      '기계적 공감 문구나 장황한 설교는 절대 쓰지 마.\n'
      '- choices에는 선생님이 이 학생과의 관계에서 실제로 보낼 법한 짧고 '
      '재치 있는, 서로 대비되는 방향의 답장 선택지 2개를 제안해.',
    );

    sections.add(
      '반드시 다음 형식의 JSON 객체만 출력해. 마크다운이나 부연 설명은 쓰지 마.\n'
      '{"messages": ["상황에 따라 1~4개의 짧은 말풍선 (단답이면 1개만)"], '
      '"choices": ["선생님 답장 선택지1", "선생님 답장 선택지2"], '
      '"mood": {"state": "평온|기쁨|부끄러움|서운함|삐짐|화남", "note": "한 줄 이유"}}\n'
      'messages에는 자연스럽고 짧은 학생 말풍선을 1~5개 넣고, choices에는 '
      '짧은 선생님 답장 선택지를 0~2개 넣어. mood는 감정이 바뀌거나 중립이 아닌 '
      '상태가 유지될 때만 넣어. 숫자형 호감도나 기분 점수, '
      '숨겨진 상태값, 메타 설명은 절대 출력하지 마.',
    );

    return AssembledChatPrompt(
      systemInstruction: sections.join('\n\n'),
      messages: List<LlmPromptMessage>.unmodifiable(
        payload.recentMessages.map(
          (message) => LlmPromptMessage(
            sender: message.sender,
            content: formatMessageForLlm(message.content),
          ),
        ),
      ),
    );
  }

  String buildMemorySummarySystemInstruction() =>
      '대화에서 앞으로 기억할 가치가 있는 사실, 약속, 선호를 사람이 읽기 쉬운 '
      '한국어 불릿 목록으로 갱신해. 각 줄은 반드시 "- "로 시작하고 전체는 15줄 '
      '이하여야 해. 기존 내용과 새 대화를 합치되 오래되어 더 이상 유효하지 않은 '
      '항목과 중복 항목은 제거해. 대화에 없는 내용을 추측하지 말고, 숫자형 통계, '
      '호감도 점수, 기분 점수, 숨겨진 플래그는 절대 만들거나 출력하지 마. '
      '완성된 불릿 목록만 출력해.';

  String buildMemorySummaryUserPrompt(MemorySummaryRequest request) {
    final current = request.currentMemoryText.trim();
    final conversation = request.unsummarizedMessages
        .map((message) => '${message.sender.trim()}: ${message.content.trim()}')
        .join('\n');

    return '현재 기억:\n${current.isEmpty ? "(없음)" : current}\n\n'
        '아직 요약하지 않은 대화:\n'
        '${conversation.isEmpty ? "(없음)" : conversation}';
  }
}
