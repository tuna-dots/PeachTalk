import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../data/local/app_database.dart';

const _honorificsAssetPath = 'assets/data/student_honorifics.json';
Map<String, _StudentHonorifics>? _studentHonorificsCache;

final class _StudentHonorifics {
  const _StudentHonorifics({
    required this.name,
    required this.year,
    required this.age,
    required this.ageNote,
    required this.selfReferences,
    required this.calls,
  });

  factory _StudentHonorifics.fromJson(Map<String, Object?> json) {
    return _StudentHonorifics(
      name: json['name']! as String,
      year: json['year'] as String? ?? '',
      age: json['age'] as String? ?? '',
      ageNote: json['ageNote'] as String? ?? '',
      selfReferences: (json['self'] as List<Object?>? ?? const [])
          .cast<String>()
          .toList(growable: false),
      calls: (json['calls'] as Map<Object?, Object?>? ?? const {})
          .cast<String, String>(),
    );
  }

  final String name;
  final String year;
  final String age;
  final String ageNote;
  final List<String> selfReferences;
  final Map<String, String> calls;
}

Future<void> loadStudentHonorifics() async {
  if (_studentHonorificsCache != null) return;

  late final String source;
  try {
    source = await rootBundle.loadString(_honorificsAssetPath);
  } on Object {
    source = await File(_honorificsAssetPath).readAsString();
  }
  final decoded = jsonDecode(source) as Map<String, Object?>;
  final students = (decoded['students']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  _studentHonorificsCache = Map.unmodifiable({
    for (final entry in students.entries)
      entry.key: _StudentHonorifics.fromJson(
        (entry.value! as Map<Object?, Object?>).cast<String, Object?>(),
      ),
  });
}

String buildDefaultRelationshipNotesForStudents(Iterable<Student> students) {
  final keys = <String>[];
  for (final student in students) {
    keys.add(student.id);
    final avatar = student.avatarPath.trim();
    if (avatar.isNotEmpty) {
      final fileName = avatar.split(RegExp(r'[/\\]')).last;
      final dotIndex = fileName.lastIndexOf('.');
      final slug = dotIndex > 0 ? fileName.substring(0, dotIndex) : fileName;
      if (slug.isNotEmpty) keys.add(slug);
    }
  }
  return buildDefaultRelationshipNotes(keys);
}

String studentGradeAgeLabel(Student student) {
  final keys = <String>[];
  final avatar = student.avatarPath.trim();
  if (avatar.isNotEmpty) {
    final fileName = avatar.split(RegExp(r'[/\\]')).last;
    final dotIndex = fileName.lastIndexOf('.');
    final slug = dotIndex > 0 ? fileName.substring(0, dotIndex) : fileName;
    if (slug.isNotEmpty) keys.add(slug);
  }
  keys.add(student.id);

  final honorifics = _studentHonorificsCache;
  _StudentHonorifics? entry;
  if (honorifics != null) {
    for (final key in keys) {
      entry = honorifics[key];
      if (entry != null) break;
    }
  }
  if (entry == null) {
    return [student.school, student.club]
        .where((value) => value.isNotEmpty)
        .join(' · ');
  }
  if (entry.ageNote.contains('유급한 3학년')) {
    final year = entry.year == '정학' ? '정학(유급 3학년)' : '유급 3학년';
    return '$year · ${entry.age}';
  }
  if (entry.ageNote.contains('초등부')) {
    return '초등부 1학년 · ${entry.age}';
  }
  if (entry.ageNote.contains('월반')) {
    return '1학년(월반) · ${entry.age}';
  }
  if (entry.year.isNotEmpty && entry.age.isNotEmpty) {
    return '${entry.year} · ${entry.age}';
  }
  return entry.age.isNotEmpty
      ? entry.age
      : [student.school, student.club]
            .where((value) => value.isNotEmpty)
            .join(' · ');
}

String buildDefaultRelationshipNotes(Iterable<String> memberIds) {
  final ids = memberIds.map((id) => id.trim().toLowerCase()).toSet();
  final lines = <String>[];
  final explicitlyCovered = <String>{};

  bool has(String id) => ids.contains(id);
  void pair(String a, String b, String rule) {
    if (has(a) && has(b)) {
      lines.add(rule);
      explicitlyCovered.add('$a->$b');
      explicitlyCovered.add('$b->$a');
    }
  }

  // 흥신소 68
  pair('haruka', 'aru', '하루카 → 아루: "아루 님", 존댓말. 아루 → 하루카: 평소 "하루카 사원", 급하거나 당황할 때 "하루카", 반말.');
  pair('haruka', 'mutsuki', '하루카 → 무츠키: "무츠키 실장님", 존댓말. 무츠키 → 하루카: "하루카 쨩", 반말.');
  pair('haruka', 'kayoko', '하루카 → 카요코: "카요코 과장님", 존댓말. 카요코 → 하루카: "하루카", 반말.');
  pair('aru', 'mutsuki', '아루 → 무츠키: 평소 "무츠키 실장", 급하거나 당황할 때 "무츠키", 반말. 무츠키 → 아루: "아루 쨩", 반말.');
  pair('aru', 'kayoko', '아루 → 카요코: 평소 "카요코 과장", 급하거나 당황할 때 "카요코", 반말. 카요코 → 아루: "사장", 반말.');
  pair('mutsuki', 'kayoko', '무츠키 → 카요코: "카요코 쨩", 반말. 카요코 → 무츠키: "무츠키", 반말. 카요코는 유급한 3학년(18세) 최연장자.');

  // 아비도스 대책위원회
  for (final junior in const ['shiroko', 'serika']) {
    pair(junior, 'hoshino', '${junior == 'shiroko' ? '시로코' : '세리카'} → 호시노: "호시노 선배". 호시노 → 후배: 이름 호칭, 반말.');
  }
  for (final junior in const ['nonomi', 'ayane']) {
    pair(junior, 'hoshino', '${junior == 'nonomi' ? '노노미' : '아야네'} → 호시노: "호시노 선배", 존댓말/부드러운 어투. 호시노 → 후배: 이름 호칭, 반말.');
  }
  pair('ayane', 'shiroko', '아야네 → 시로코: "시로코 선배", 존댓말.');
  pair('ayane', 'nonomi', '아야네 → 노노미: "노노미 선배", 존댓말.');
  pair('serika', 'shiroko', '세리카 → 시로코: "시로코 선배".');
  pair('serika', 'nonomi', '세리카 → 노노미: "노노미 선배".');

  // 베리타스
  pair('hare', 'chihiro', '하레 → 치히로: "치히로 선배", 반말 섞인 친근한 어투. 치히로 → 하레: 이름 호칭, 반말.');
  pair('kotama', 'chihiro', '코타마 → 치히로: "부부장" 또는 "치히로 선배", 존댓말. 치히로 → 코타마: 이름 호칭, 반말.');
  pair('maki', 'chihiro', '마키 → 치히로: "치히로 선배" (호칭만 선배, 말투는 완전 반말). 치히로 → 마키: 이름 호칭, 반말.');
  pair('maki', 'hare', '마키 → 하레: "하레 선배" (호칭만 선배, 말투는 완전 반말).');
  pair('maki', 'kotama', '마키 → 코타마: "코타마 선배" (호칭만 선배, 말투는 완전 반말).');

  // C&C
  pair('asuna', 'neru', '아스나 → 네루: "리더" 또는 "부장", 친근한 반말. 네루 → 아스나: 이름 호칭, 반말.');
  for (final junior in const ['karin', 'toki']) {
    final name = junior == 'karin' ? '카린' : '토키';
    pair(junior, 'neru', '$name → 네루: "네루 선배"${junior == 'toki' ? ', 존댓말/담담한 어투' : ''}. 네루 → $name: 이름 호칭, 반말.');
  }
  pair('akane', 'neru', '아카네(2학년, 16세) → 네루: "부장", "리더" 또는 "네루 선배", 존댓말.');
  pair('akane', 'asuna', '아카네(2학년, 16세) → 아스나: "아스나 선배", 존댓말.');
  pair('akane', 'karin', '아카네(2학년, 16세) → 카린: "카린", 존댓말.');
  pair('akane', 'toki', '아카네(2학년, 16세) → 토키: "토키 씨" 또는 "토키 쨩", 존댓말.');
  for (final senior in const ['asuna', 'karin', 'akane']) {
    final name = {'asuna': '아스나', 'karin': '카린', 'akane': '아카네'}[senior]!;
    pair('toki', senior, '토키 → $name: 선배로 대하며 존댓말/담담한 어투.');
  }

  // 게임개발부
  for (final member in const ['momoi', 'midori', 'aris']) {
    final name = {'momoi': '모모이', 'midori': '미도리', 'aris': '아리스'}[member]!;
    pair(member, 'yuzu', '$name → 유즈: "유즈" 또는 "유즈 부장님"${member == 'aris' ? ', 존댓말' : ', 친근한 반말'}.');
  }
  pair('momoi', 'midori', '미도리 → 모모이: "언니", 반말. 모모이 → 미도리: 이름 호칭, 반말.');
  if (has('yuzu')) lines.add('유즈는 1학년, 16세.');

  // 세미나
  pair('koyuki', 'yuuka', '코유키 → 유우카: "유우카 선배", 존댓말.');
  pair('koyuki', 'noa', '코유키 → 노아: "노아 선배", 존댓말.');
  pair('koyuki', 'rio', '코유키 → 리오: "리오 회장님", 존댓말.');
  pair('yuuka', 'noa', '유우카·노아: 동갑 단짝으로 이름 호칭, 반말.');
  pair('yuuka', 'rio', '유우카 → 리오: "회장님" 또는 "리오 선배", 존댓말.');
  pair('noa', 'rio', '노아 → 리오: "회장님" 또는 "리오 선배", 존댓말.');

  void allPeers(List<String> group, String rule) {
    if (group.where(has).length >= 2) lines.add(rule);
  }

  allPeers(const ['kazusa', 'natsu', 'yoshimi', 'airi'], '방과후 디저트부의 이 방 멤버들은 1학년 동갑으로 서로 이름 호칭, 반말.');
  allPeers(const ['nagisa', 'mika', 'seia'], '티파티의 이 방 멤버들은 3학년 동갑으로 친밀하게 이름 호칭. 나기사·세이아는 정중하고 차분한 어투, 미카는 밝은 반말.');
  allPeers(const ['miyako', 'saki', 'moe', 'miyu'], '래빗 소대의 이 방 멤버들은 1학년 동갑 분대원으로 서로 이름 호칭, 반말. 미유는 소심한 존댓말 어투.');

  // 보충수업부
  allPeers(const ['hifumi', 'hanako', 'azusa', 'koharu'], '보충수업부: 히후미·하나코·아즈사는 2학년, 코하루는 1학년. 히후미·하나코는 존댓말 기반, 아즈사·코하루는 반말. 코하루는 선배들에게도 틱틱대지만 선배 의식은 지킨다.');

  // 선도부
  for (final junior in const ['ako', 'iori', 'chinatsu']) {
    final name = {'ako': '아코', 'iori': '이오리', 'chinatsu': '치나츠'}[junior]!;
    pair(junior, 'hina', '$name → 히나: "히나 부장님"${junior == 'ako' ? ', 존댓말' : ''}.');
  }
  pair('iori', 'ako', '이오리 → 아코: "아코 선배" 또는 "선임행정관".');
  pair('chinatsu', 'ako', '치나츠 → 아코: "아코 선배" 또는 "선임행정관".');

  // 아리우스 스쿼드
  for (final member in const ['atsuko', 'misaki']) {
    final name = member == 'atsuko' ? '아츠코' : '미사키';
    pair(member, 'saori', '$name → 사오리: 리더로 따르며 이름 호칭.');
  }
  pair('hiyori', 'saori', '히요리 → 사오리: "사오리 언니" 또는 "리더", 존댓말.');
  allPeers(const ['atsuko', 'misaki', 'hiyori'], '아리우스 스쿼드의 이 방 멤버들은 서로 이름으로 호칭. 히요리는 존댓말.');

  // 미식연구회
  pair('junko', 'haruna', '준코 → 하루나: "하루나", 반말. 하루나 → 준코: "준코 씨", 우아한 존댓말.');
  pair('junko', 'akari', '준코 → 아카리: "아카리", 반말.');
  pair('junko', 'izumi', '준코·이즈미: 동갑으로 서로 이름 호칭, 반말.');
  for (final member in const ['izumi', 'akari']) {
    final name = member == 'izumi' ? '이즈미' : '아카리';
    pair('haruna', member, '하루나 → $name: "$name 씨", 우아한 존댓말.');
  }
  if (has('haruna')) {
    lines.add('하루나는 기본적으로 모든 상대를 "<이름> 씨"로 부르며 우아한 존댓말을 쓴다.');
  }
  if (has('junko')) {
    lines.add('준코는 기본적으로 모든 상대에게 반말을 쓴다.');
  }

  final honorifics = _studentHonorificsCache;
  if (honorifics != null) {
    final references = <String>[];
    for (final id in ids) {
      final entry = honorifics[id];
      if (entry == null ||
          (entry.ageNote.isEmpty && entry.selfReferences.isEmpty)) {
        continue;
      }
      final details = <String>[];
      if (entry.ageNote.isNotEmpty) {
        details.add(entry.ageNote);
      } else if (entry.year.isNotEmpty || entry.age.isNotEmpty) {
        details.add([entry.year, entry.age].where((value) => value.isNotEmpty).join(' · '));
      }
      if (entry.selfReferences.isNotEmpty) {
        details.add('1인칭: ${entry.selfReferences.join(' / ')}');
      }
      references.add('${entry.name}(${details.join(', ')})');
    }
    if (references.isNotEmpty) {
      lines.add('학년·나이·1인칭 참고: ${references.join(', ')}.');
    }

    for (final speakerId in ids) {
      final speaker = honorifics[speakerId];
      if (speaker == null) continue;
      final calls = <String>[];
      for (final targetId in ids) {
        if (speakerId == targetId ||
            explicitlyCovered.contains('$speakerId->$targetId')) {
          continue;
        }
        final call = speaker.calls[targetId];
        final target = honorifics[targetId];
        if (call != null && target != null) {
          calls.add('${target.name}: "$call"');
        }
      }
      if (calls.isNotEmpty) {
        lines.add('${speaker.name} → ${calls.join(', ')}.');
      }
    }
  }

  return lines.join('\n');
}

bool isOutdatedBuiltInRelationshipNotes(String notes) {
  const oldFragments = <String>[
    '하루카 → 무츠키: "무츠키 선배"',
    '하루카 → 카요코: "카요코 선배"',
    '아루·카요코: 동갑 동료',
    '카요코는 아루보다 1년 선배(3학년)',
    '카요코는 무츠키보다 1년 선배(3학년)',
    '마키 → 코타마: "코타마" (반말)',
    '아카네 → 네루: "네루 님"',
    '아카네 → 아스나: "아스나 님"',
    '아카네 → 카린: "카린 님"',
    '아카네 → 토키: "토키 님"',
    '준코 → 하루나: "하루나 선배"',
    '준코 → 아카리: "아카리 선배"',
  ];
  return oldFragments.any(notes.contains);
}
