enum ProactiveFrequency {
  low('조용히', 2.0),
  normal('보통', 1.0),
  high('자주', 0.5);

  const ProactiveFrequency(this.label, this.multiplier);

  final String label;
  final double multiplier;
}

enum ProactiveTargetScope {
  pinnedOnly('고정한 학생만'),
  pinnedOrChatted('고정 + 대화한 학생'),
  all('전체 학생 (152명)');

  const ProactiveTargetScope(this.label);

  final String label;
}

enum StudentProactiveLevel {
  off('안 함', Duration.zero),
  low('가끔', Duration(hours: 8)),
  normal('보통', Duration(hours: 3)),
  high('자주', Duration(minutes: 90));

  const StudentProactiveLevel(this.label, this.baseInterval);

  final String label;
  final Duration baseInterval;
}

Map<String, StudentProactiveLevel> _catalogDefaultProactiveLevels = {};

void registerCatalogProactiveDefaults(
  Map<String, StudentProactiveLevel> defaults,
) {
  _catalogDefaultProactiveLevels = Map.unmodifiable(defaults);
}

StudentProactiveLevel? parseStudentProactiveLevel(String? raw) {
  if (raw == null) return null;
  return _enumByName(StudentProactiveLevel.values, raw.trim());
}

StudentProactiveLevel defaultProactiveLevelForStudent(String name) {
  final normalizedName = name.trim();
  final catalogDefault = _catalogDefaultProactiveLevels[normalizedName];
  if (catalogDefault != null) return catalogDefault;
  return switch (normalizedName) {
    '아스나' || '히마리' => StudentProactiveLevel.high,
    '네루' || '나기사' => StudentProactiveLevel.normal,
    '카즈사' || '미모리' => StudentProactiveLevel.low,
    '히나타' => StudentProactiveLevel.off,
    _ => StudentProactiveLevel.normal,
  };
}

enum ProactiveTriggerKind {
  opener('선톡'),
  unreadFollowUp('안읽씹 반응'),
  readNoReplyFollowUp('읽씹 투정');

  const ProactiveTriggerKind(this.label);

  final String label;
}

final class SleepWindow {
  const SleepWindow({required this.startHour, required this.endHour});

  final int startHour;
  final int endHour;
}

SleepWindow? parseSleepWindowFromNotes(String sharedNotes) {
  final clauses = sharedNotes.split(RegExp(r'[\n\r;.!?。！？]+'));
  final sleepKeyword = RegExp(r'수면|취침|자는|잠들|잠|기상');
  final rangePattern = RegExp(
    r'(새벽|오전|아침|오후|저녁|밤|낮)?\s*(\d{1,2})(?::(\d{2}))?\s*시?\s*(?:~|〜|～|-|부터)\s*(새벽|오전|아침|오후|저녁|밤|낮)?\s*(\d{1,2})(?::(\d{2}))?\s*시?(?:\s*까지)?',
  );

  for (final clause in clauses) {
    if (!sleepKeyword.hasMatch(clause)) continue;
    final match = rangePattern.firstMatch(clause);
    if (match == null) continue;
    final startHour = _parseKoreanHour(match.group(1), match.group(2));
    final endHour = _parseKoreanHour(match.group(4), match.group(5));
    final startMinute = int.tryParse(match.group(3) ?? '0');
    final endMinute = int.tryParse(match.group(6) ?? '0');
    if (startHour == null ||
        endHour == null ||
        startMinute == null ||
        endMinute == null ||
        startMinute > 59 ||
        endMinute > 59 ||
        startHour == endHour) {
      continue;
    }
    return SleepWindow(startHour: startHour, endHour: endHour);
  }
  return null;
}

int? _parseKoreanHour(String? prefix, String? rawHour) {
  final hour = int.tryParse(rawHour ?? '');
  if (hour == null) return null;
  if (prefix == null) return hour >= 0 && hour <= 23 ? hour : null;
  if (hour < 1 || hour > 12) return null;
  if (const {'오후', '저녁', '밤', '낮'}.contains(prefix)) {
    return hour == 12 ? 12 : hour + 12;
  }
  return hour == 12 ? 0 : hour;
}

Duration activeElapsedExcludingQuietHours({
  required DateTime fromUtc,
  required DateTime toUtc,
  required int quietStartHour,
  required int quietEndHour,
  required bool quietEnabled,
}) {
  if (!toUtc.isAfter(fromUtc)) return Duration.zero;
  if (!quietEnabled || quietStartHour == quietEndHour) {
    return toUtc.difference(fromUtc);
  }

  final start = fromUtc.toLocal();
  final requestedEnd = toUtc.toLocal();
  final safetyEnd = start.add(const Duration(days: 14));
  final end = requestedEnd.isBefore(safetyEnd) ? requestedEnd : safetyEnd;
  var cursor = start;
  var active = Duration.zero;
  while (cursor.isBefore(end)) {
    final nextHour = DateTime(
      cursor.year,
      cursor.month,
      cursor.day,
      cursor.hour + 1,
    );
    final segmentEnd = nextHour.isBefore(end) ? nextHour : end;
    if (!_hourIsQuiet(cursor.hour, quietStartHour, quietEndHour)) {
      active += segmentEnd.difference(cursor);
    }
    cursor = segmentEnd;
  }
  return active;
}

bool _hourIsQuiet(int hour, int startHour, int endHour) {
  if (startHour < endHour) return hour >= startHour && hour < endHour;
  return hour >= startHour || hour < endHour;
}

final class ProactiveSettings {
  const ProactiveSettings({
    this.enabled = true,
    this.unansweredReactionEnabled = true,
    this.osNotificationsEnabled = true,
    this.frequency = ProactiveFrequency.normal,
    this.targetScope = ProactiveTargetScope.pinnedOrChatted,
    this.quietHoursEnabled = true,
    this.quietStartHour = 23,
    this.quietEndHour = 8,
    this.studentLevels = const {},
  });

  final bool enabled;
  final bool unansweredReactionEnabled;
  final bool osNotificationsEnabled;
  final ProactiveFrequency frequency;
  final ProactiveTargetScope targetScope;
  final bool quietHoursEnabled;
  final int quietStartHour;
  final int quietEndHour;
  final Map<String, StudentProactiveLevel> studentLevels;

  StudentProactiveLevel levelFor(String studentId, String studentName) {
    return studentLevels[studentId] ??
        defaultProactiveLevelForStudent(studentName);
  }

  ({int startHour, int endHour, bool enabled, bool fromTeacherNotes})
  effectiveQuietWindow(String? teacherSharedNotes) {
    final sleepWindow = quietHoursEnabled
        ? parseSleepWindowFromNotes(teacherSharedNotes ?? '')
        : null;
    return (
      startHour: sleepWindow?.startHour ?? quietStartHour,
      endHour: sleepWindow?.endHour ?? quietEndHour,
      enabled: quietHoursEnabled,
      fromTeacherNotes: sleepWindow != null,
    );
  }

  bool isQuietHour(DateTime localNow, {String? teacherSharedNotes}) {
    final window = effectiveQuietWindow(teacherSharedNotes);
    if (!window.enabled || window.startHour == window.endHour) return false;
    final hour = localNow.hour;
    return _hourIsQuiet(hour, window.startHour, window.endHour);
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'unansweredReactionEnabled': unansweredReactionEnabled,
    'osNotificationsEnabled': osNotificationsEnabled,
    'frequency': frequency.name,
    'targetScope': targetScope.name,
    'quietHoursEnabled': quietHoursEnabled,
    'quietStartHour': quietStartHour,
    'quietEndHour': quietEndHour,
    'studentLevels': studentLevels.map(
      (studentId, level) => MapEntry(studentId, level.name),
    ),
  };

  factory ProactiveSettings.fromJson(Map<String, Object?> json) {
    final rawLevels = json['studentLevels'];
    final levels = <String, StudentProactiveLevel>{};
    if (rawLevels is Map) {
      for (final entry in rawLevels.entries) {
        if (entry.key is! String || entry.value is! String) continue;
        final level = _enumByName(
          StudentProactiveLevel.values,
          entry.value as String,
        );
        if (level != null) levels[entry.key as String] = level;
      }
    }

    return ProactiveSettings(
      enabled: json['enabled'] is bool ? json['enabled']! as bool : true,
      unansweredReactionEnabled: json['unansweredReactionEnabled'] is bool
          ? json['unansweredReactionEnabled']! as bool
          : true,
      osNotificationsEnabled: json['osNotificationsEnabled'] is bool
          ? json['osNotificationsEnabled']! as bool
          : true,
      frequency:
          _enumByName(ProactiveFrequency.values, json['frequency']) ??
          ProactiveFrequency.normal,
      targetScope:
          _enumByName(ProactiveTargetScope.values, json['targetScope']) ??
          ProactiveTargetScope.pinnedOrChatted,
      quietHoursEnabled: json['quietHoursEnabled'] is bool
          ? json['quietHoursEnabled']! as bool
          : true,
      quietStartHour: _validHour(json['quietStartHour'], 23),
      quietEndHour: _validHour(json['quietEndHour'], 8),
      studentLevels: Map.unmodifiable(levels),
    );
  }
}

T? _enumByName<T extends Enum>(List<T> values, Object? name) {
  if (name is! String) return null;
  for (final value in values) {
    if (value.name == name) return value;
  }
  return null;
}

int _validHour(Object? value, int fallback) {
  return value is int && value >= 0 && value <= 23 ? value : fallback;
}

final class ProactiveNotificationEvent {
  const ProactiveNotificationEvent({
    required this.studentId,
    required this.studentName,
    required this.preview,
    this.notificationBody,
    required this.kind,
    required this.createdAtUtc,
  });

  final String studentId;
  final String studentName;
  final String preview;
  final String? notificationBody;
  final ProactiveTriggerKind kind;
  final DateTime createdAtUtc;

  String get effectiveNotificationBody =>
      notificationBody == null || notificationBody!.trim().isEmpty
      ? preview
      : notificationBody!;
}
