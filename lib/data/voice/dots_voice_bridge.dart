import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'voice_settings.dart';

typedef RunningProcessLocator = Future<String?> Function();
typedef DpapiUnprotector = Future<String?> Function(String base64Ciphertext);
typedef AndroidVoiceDirsLocator = Future<List<String>> Function();

final class ResolvedVoicePack {
  const ResolvedVoicePack({
    required this.path,
    required this.language,
    required this.packKey,
    required this.displayName,
  });

  final String path;
  final VoiceLanguage language;
  final String packKey;
  final String displayName;
}

final class DotsVoiceDiscoveryResult {
  const DotsVoiceDiscoveryResult({
    required this.relayDirPath,
    required this.dotsVoiceDir,
    required this.voicePackDirs,
    required this.dotsSettingsPath,
    required this.autoFishApiKey,
    required this.autoFishModel,
    required this.autoGeminiApiKey,
    required this.voiceDirections,
    required this.pronunciations,
    required this.jpPacks,
    required this.krPacks,
  });

  final String relayDirPath;
  final String dotsVoiceDir;
  final List<String> voicePackDirs;
  final String dotsSettingsPath;
  final String autoFishApiKey;
  final String autoFishModel;
  final String autoGeminiApiKey;
  final Map<String, String> voiceDirections;
  final Map<String, String> pronunciations;
  final Map<String, String> jpPacks;
  final Map<String, String> krPacks;

  bool get hasVoicePacks => jpPacks.isNotEmpty || krPacks.isNotEmpty;

  ResolvedVoicePack? resolveVoicePack(
    String studentPath,
    VoiceLanguage preferredLanguage,
  ) {
    final wanted = _normalizePackKey(studentPath);
    for (final language in <VoiceLanguage>[
      preferredLanguage,
      if (preferredLanguage == VoiceLanguage.jp) VoiceLanguage.kr else VoiceLanguage.jp,
    ]) {
      final packs = language == VoiceLanguage.jp ? jpPacks : krPacks;
      final path = packs[wanted];
      if (path == null) continue;
      final stem = p.basenameWithoutExtension(path);
      final packKey = stem.replaceFirst(RegExp(r'-(?:JP|KR)$', caseSensitive: false), '');
      return ResolvedVoicePack(
        path: path,
        language: language,
        packKey: packKey,
        displayName: packKey,
      );
    }
    return null;
  }

  String? directionFor(String packKey, VoiceLanguage language) {
    final wanted = 'steam:$packKey:${language == VoiceLanguage.jp ? 'JP' : 'KR'}'.toLowerCase();
    for (final entry in voiceDirections.entries) {
      if (entry.key.toLowerCase() == wanted) return entry.value;
    }
    return null;
  }

  String applyPronunciations(String text) {
    if (text.isEmpty || pronunciations.isEmpty) return text;
    final keys = pronunciations.keys.where((key) => key.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    if (keys.isEmpty) return text;
    final pattern = RegExp(keys.map(RegExp.escape).join('|'));
    return text.replaceAllMapped(pattern, (match) => pronunciations[match.group(0)]!);
  }
}

final class DotsVoiceBridge {
  DotsVoiceBridge({
    String? relayDirPath,
    String? localAppDataDir,
    RunningProcessLocator? runningProcessLocator,
    DpapiUnprotector? dpapiUnprotector,
    AndroidVoiceDirsLocator? androidVoiceDirsLocator,
    List<String> extraSearchRoots = const [],
  }) : relayDirPath = relayDirPath ?? _defaultRelayDir(),
       localAppDataDir = localAppDataDir ?? _defaultLocalAppDataDir(),
       runningProcessLocator = runningProcessLocator ?? _noRunningProcess,
       dpapiUnprotector = dpapiUnprotector ?? _noDpapiUnprotector,
       androidVoiceDirsLocator =
           androidVoiceDirsLocator ?? _noAndroidVoiceDirs,
       extraSearchRoots = List.unmodifiable(extraSearchRoots);

  final String relayDirPath;
  final String localAppDataDir;
  final RunningProcessLocator runningProcessLocator;
  final DpapiUnprotector dpapiUnprotector;
  final AndroidVoiceDirsLocator androidVoiceDirsLocator;
  final List<String> extraSearchRoots;

  Future<DotsVoiceDiscoveryResult> discover({String customDir = ''}) async {
    final candidates = <String>[];
    void addCandidate(String value) {
      if (value.trim().isNotEmpty) candidates.add(p.normalize(value));
    }

    final androidDirs = Platform.isAndroid
        ? await androidVoiceDirsLocator()
        : const <String>[];
    final effectiveRelayDir = Platform.isAndroid && androidDirs.isNotEmpty
        ? p.dirname(androidDirs.first)
        : relayDirPath;

    if (customDir.trim().isNotEmpty) {
      addCandidate(customDir);
      addCandidate(p.join(customDir, 'steam-voices'));
    }
    if (!Platform.isAndroid || androidDirs.isNotEmpty) {
      addCandidate(p.join(effectiveRelayDir, 'steam-voices'));
    }

    if (Platform.isAndroid) {
      for (final dir in androidDirs) {
        addCandidate(dir);
      }
    }

    final cache = await _readJsonMap(
      File(p.join(effectiveRelayDir, 'bridge.json')),
    );
    final cachedDirs = cache['voicePackDirs'];
    if (cachedDirs is List) {
      for (final value in cachedDirs.whereType<String>()) {
        addCandidate(value);
      }
    }
    final cachedDotsDir = cache['dotsVoiceDir'];
    if (cachedDotsDir is String && cachedDotsDir.isNotEmpty) {
      addCandidate(cachedDotsDir);
      addCandidate(p.join(cachedDotsDir, 'steam-voices'));
    }

    if (!Platform.isAndroid) {
      addCandidate(p.join(localAppDataDir, 'DotsVoiceRelay', 'steam-voices'));
      final executable = await runningProcessLocator();
      if (executable != null && executable.trim().isNotEmpty) {
        addCandidate(p.join(p.dirname(executable), 'steam-voices'));
      }

      final executableDir = p.dirname(Platform.resolvedExecutable);
      final home = _homeDir();
      final roots = <String>{
        p.dirname(executableDir),
        executableDir,
        if (home.isNotEmpty) p.join(home, 'Downloads'),
        if (home.isNotEmpty) p.join(home, 'Desktop'),
        if (home.isNotEmpty) p.join(home, 'Documents'),
        ...extraSearchRoots,
      };
      for (final root in roots) {
        for (final found in _findPortablePackDirs(root)) {
          addCandidate(found);
        }
      }
    }

    final dirs = <String>[];
    final seen = <String>{};
    for (final candidate in candidates) {
      final key = Platform.isWindows ? candidate.toLowerCase() : candidate;
      if (seen.add(key) && await _isVoicePackDir(candidate)) dirs.add(candidate);
    }

    final jpPacks = <String, String>{};
    final krPacks = <String, String>{};
    final packVoiceDirections = <String, String>{};
    final packPronunciations = <String, String>{};
    for (final dir in dirs) {
      final metadata = await _readJsonMap(File(p.join(dir, 'voice_meta.json')));
      packVoiceDirections.addAll(_stringMap(metadata['voiceDirections']));
      packPronunciations.addAll(_stringMap(metadata['pronunciations']));
      await for (final entity in Directory(dir).list(followLinks: false)) {
        if (entity is! File || p.extension(entity.path).toLowerCase() != '.msgpack') continue;
        final stem = p.basenameWithoutExtension(entity.path);
        final match = RegExp(r'^(.*)-(JP|KR)$', caseSensitive: false).firstMatch(stem);
        if (match == null || match.group(1)!.isEmpty) continue;
        final key = _normalizePackKey(match.group(1)!);
        final target = match.group(2)!.toUpperCase() == 'JP' ? jpPacks : krPacks;
        target.putIfAbsent(key, () => entity.path);
      }
    }

    final settingsPath = Platform.isAndroid
        ? ''
        : p.join(localAppDataDir, 'DotsVoiceRelay', 'settings.json');
    final settingsFile = File(settingsPath);
    final settings = Platform.isAndroid
        ? const <String, Object?>{}
        : await _readJsonMap(settingsFile);
    final settingsExists = !Platform.isAndroid && await settingsFile.exists();
    final fishApiKey = await _readApiKey(settings['fish_key']);
    final geminiApiKey = await _readApiKey(settings['gemini_key']);
    final dotsDir = dirs
        .where((dir) => p.basename(dir).toLowerCase() == 'steam-voices')
        .map(p.dirname)
        .firstWhere((_) => true, orElse: () => '');

    if (dirs.isNotEmpty) {
      try {
        await Directory(effectiveRelayDir).create(recursive: true);
        await File(p.join(effectiveRelayDir, 'bridge.json')).writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'dotsVoiceDir': dotsDir,
            'voicePackDirs': dirs,
            'settingsPath': settingsExists ? settingsPath : '',
            'updatedAtUtc': DateTime.now().toUtc().toIso8601String(),
          }),
        );
      } on FileSystemException {
        // Optional discovery cache must never fail voice pack loading.
      }
    }

    return DotsVoiceDiscoveryResult(
      relayDirPath: effectiveRelayDir,
      dotsVoiceDir: dotsDir,
      voicePackDirs: List.unmodifiable(dirs),
      dotsSettingsPath: settingsExists ? settingsPath : '',
      autoFishApiKey: fishApiKey,
      autoFishModel: _string(settings['model']),
      autoGeminiApiKey: geminiApiKey,
      voiceDirections: Map.unmodifiable({
        ..._stringMap(settings['voice_directions']),
        ...packVoiceDirections,
      }),
      pronunciations: Map.unmodifiable({
        ..._stringMap(settings['pronunciations']),
        ...packPronunciations,
      }),
      jpPacks: Map.unmodifiable(jpPacks),
      krPacks: Map.unmodifiable(krPacks),
    );
  }

  Future<String> exportVoiceModuleZip(
    DotsVoiceDiscoveryResult discovery, {
    String? outputPath,
  }) async {
    final destination = File(
      outputPath ?? p.join(relayDirPath, 'peachtalk-voice-module.zip'),
    );
    await destination.parent.create(recursive: true);

    final paths = <String>{
      ...discovery.jpPacks.values.map(p.normalize),
      ...discovery.krPacks.values.map(p.normalize),
    };
    final entries = <_ZipEntry>[];
    for (final path in paths) {
      entries.add(_ZipEntry(p.basename(path), await File(path).readAsBytes()));
    }
    entries.add(
      _ZipEntry(
        'voice_meta.json',
        utf8.encode(
          const JsonEncoder.withIndent('  ').convert({
            'voiceDirections': discovery.voiceDirections,
            'pronunciations': discovery.pronunciations,
          }),
        ),
      ),
    );
    await destination.writeAsBytes(_createStoredZip(entries), flush: true);
    return destination.path;
  }

  Future<int> syncPacksToRelayFolder(DotsVoiceDiscoveryResult discovery) async {
    final destination = Directory(p.join(relayDirPath, 'steam-voices'));
    await destination.create(recursive: true);
    var copied = 0;
    for (final sourceDir in discovery.voicePackDirs) {
      if (p.equals(p.normalize(sourceDir), p.normalize(destination.path))) continue;
      try {
        await for (final entity in Directory(sourceDir).list(followLinks: false)) {
          if (entity is! File || p.extension(entity.path).toLowerCase() != '.msgpack') continue;
          final target = File(p.join(destination.path, p.basename(entity.path)));
          if (!await target.exists()) {
            await entity.copy(target.path);
            copied++;
          }
        }
      } on FileSystemException {
        // A portable source may disappear between discovery and synchronization.
      }
    }
    return copied;
  }

  static Iterable<String> _findPortablePackDirs(String root) sync* {
    final directory = Directory(root);
    if (!directory.existsSync()) return;
    final queue = <({Directory dir, int depth})>[(dir: directory, depth: 0)];
    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      try {
        final entries = current.dir.listSync(followLinks: false);
        final name = p.basename(current.dir.path).toLowerCase();
        if (name == 'steam-voices' && entries.whereType<File>().any(
          (file) => p.extension(file.path).toLowerCase() == '.msgpack',
        )) {
          yield current.dir.path;
          continue;
        }
        if (current.depth < 2) {
          for (final child in entries.whereType<Directory>()) {
            queue.add((dir: child, depth: current.depth + 1));
          }
        }
      } on FileSystemException {
        // Search roots can contain directories inaccessible to this process.
      }
    }
  }

  static Future<bool> _isVoicePackDir(String path) async {
    try {
      final dir = Directory(path);
      if (!await dir.exists()) return false;
      return await dir.list(followLinks: false).any(
        (entity) => entity is File && p.extension(entity.path).toLowerCase() == '.msgpack',
      );
    } on FileSystemException {
      return false;
    }
  }

  static Future<Map<String, Object?>> _readJsonMap(File file) async {
    try {
      if (!await file.exists()) return const {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on Object {
      // Invalid or concurrently replaced metadata must not break discovery.
    }
    return const {};
  }

  Future<String> _readApiKey(Object? value) async {
    if (value is! String) return '';
    if (!value.toLowerCase().startsWith('dpapi:')) return value;
    final ciphertext = value.substring('dpapi:'.length);
    if (ciphertext.isEmpty) return '';
    try {
      return (await dpapiUnprotector(ciphertext))?.trim() ?? '';
    } on Object {
      return '';
    }
  }

  static Future<String?> _noRunningProcess() async => null;
  static Future<String?> _noDpapiUnprotector(String _) async => null;
  static Future<List<String>> _noAndroidVoiceDirs() async => const [];

  static String _defaultRelayDir() => p.join(_homeDir(), 'Documents', 'PeachTalk-DotsVoice');
  static String _defaultLocalAppDataDir() =>
      Platform.environment['LOCALAPPDATA'] ?? p.join(_homeDir(), 'AppData', 'Local');
  static String _homeDir() =>
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.current.path;
  static String _string(Object? value) => value is String ? value : '';
  static Map<String, String> _stringMap(Object? value) => value is Map
      ? {for (final entry in value.entries) if (entry.key is String && entry.value is String) entry.key as String: entry.value as String}
      : const {};
}

final class _ZipEntry {
  const _ZipEntry(this.name, this.bytes);

  final String name;
  final List<int> bytes;
}

List<int> _createStoredZip(List<_ZipEntry> entries) {
  final output = BytesBuilder(copy: false);
  final centralDirectory = BytesBuilder(copy: false);
  var offset = 0;
  for (final entry in entries) {
    final name = utf8.encode(entry.name);
    final crc = _crc32(entry.bytes);
    final localHeader = BytesBuilder(copy: false)
      ..add(_littleEndian(0x04034b50, 4))
      ..add(_littleEndian(20, 2))
      ..add(_littleEndian(0x0800, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(crc, 4))
      ..add(_littleEndian(entry.bytes.length, 4))
      ..add(_littleEndian(entry.bytes.length, 4))
      ..add(_littleEndian(name.length, 2))
      ..add(_littleEndian(0, 2))
      ..add(name);
    final localBytes = localHeader.takeBytes();
    output
      ..add(localBytes)
      ..add(entry.bytes);

    centralDirectory
      ..add(_littleEndian(0x02014b50, 4))
      ..add(_littleEndian(20, 2))
      ..add(_littleEndian(20, 2))
      ..add(_littleEndian(0x0800, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(crc, 4))
      ..add(_littleEndian(entry.bytes.length, 4))
      ..add(_littleEndian(entry.bytes.length, 4))
      ..add(_littleEndian(name.length, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 2))
      ..add(_littleEndian(0, 4))
      ..add(_littleEndian(offset, 4))
      ..add(name);
    offset += localBytes.length + entry.bytes.length;
  }

  final centralBytes = centralDirectory.takeBytes();
  output
    ..add(centralBytes)
    ..add(_littleEndian(0x06054b50, 4))
    ..add(_littleEndian(0, 2))
    ..add(_littleEndian(0, 2))
    ..add(_littleEndian(entries.length, 2))
    ..add(_littleEndian(entries.length, 2))
    ..add(_littleEndian(centralBytes.length, 4))
    ..add(_littleEndian(offset, 4))
    ..add(_littleEndian(0, 2));
  return output.takeBytes();
}

List<int> _littleEndian(int value, int length) =>
    List<int>.generate(length, (index) => (value >> (index * 8)) & 0xff);

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

String _normalizePackKey(String value) => value.replaceAll('_', '').toLowerCase();
