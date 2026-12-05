import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:peachtalk/data/voice/dots_voice_bridge.dart';
import 'package:peachtalk/data/voice/msgpack_codec.dart';
import 'package:peachtalk/data/voice/voice_settings.dart';

void main() {
  group('MsgpackCodec', () {
    const codec = MsgpackCodec();

    test('round-trips supported values', () {
      final value = <String, Object?>{
        'list': <Object?>[null, true, false, -33, -1, 0, 127, 128, 65536],
        'float': 12.5,
        'string': '안녕하세요',
        'binary': Uint8List.fromList([0, 1, 127, 255]),
        'map': <String, Object?>{'nested': 'value'},
      };

      final decoded = codec.decode(codec.encode(value))! as Map<String, Object?>;
      expect(decoded['list'], value['list']);
      expect(decoded['float'], 12.5);
      expect(decoded['string'], '안녕하세요');
      expect(decoded['binary'], Uint8List.fromList([0, 1, 127, 255]));
      expect(decoded['map'], <String, Object?>{'nested': 'value'});
    });

    test('embeds RawMsgpackBytes as an encoded value', () {
      final raw = codec.encode(<String, Object?>{'voice': 'pack'});
      final encoded = codec.encode(<String, Object?>{
        'embedded': RawMsgpackBytes(raw),
      });

      expect(codec.decode(encoded), <String, Object?>{
        'embedded': <String, Object?>{'voice': 'pack'},
      });
    });
  });

  group('DotsVoiceBridge', () {
    late Directory temp;
    late Directory relay;
    late Directory localAppData;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('peachtalk_dots_voice_');
      relay = Directory(p.join(temp.path, 'relay'));
      localAppData = Directory(p.join(temp.path, 'local'));
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    DotsVoiceBridge bridge({
      List<String> roots = const [],
      DpapiUnprotector? dpapiUnprotector,
    }) => DotsVoiceBridge(
      relayDirPath: relay.path,
      localAppDataDir: localAppData.path,
      runningProcessLocator: () async => null,
      dpapiUnprotector: dpapiUnprotector,
      extraSearchRoots: roots,
    );

    test('decrypts DPAPI keys and never exposes ciphertext on failure', () async {
      final settingsFile = File(
        p.join(localAppData.path, 'DotsVoiceRelay', 'settings.json'),
      );
      await settingsFile.parent.create(recursive: true);
      await settingsFile.writeAsString(jsonEncode({
        'fish_key': 'DpApI:fish-ciphertext',
        'gemini_key': 'dpapi:gemini-ciphertext',
      }));

      final decrypted = await bridge(
        dpapiUnprotector: (ciphertext) async => 'plain-$ciphertext',
      ).discover();
      expect(decrypted.autoFishApiKey, 'plain-fish-ciphertext');
      expect(decrypted.autoGeminiApiKey, 'plain-gemini-ciphertext');

      final failed = await bridge(
        dpapiUnprotector: (_) async => throw StateError('decrypt failed'),
      ).discover();
      expect(failed.autoFishApiKey, '');
      expect(failed.autoGeminiApiKey, '');
      expect(failed.autoFishApiKey, isNot(startsWith('dpapi:')));
      expect(failed.autoGeminiApiKey, isNot(startsWith('dpapi:')));
    });

    test('merges pack folders and reads settings without caching secrets', () async {
      final first = Directory(p.join(temp.path, 'portable-a', 'steam-voices'));
      final second = Directory(p.join(temp.path, 'portable-b', 'steam-voices'));
      await first.create(recursive: true);
      await second.create(recursive: true);
      await File(p.join(first.path, 'HatsuneMiku-JP.msgpack')).writeAsBytes([1]);
      await File(p.join(second.path, 'HatsuneMiku-KR.msgpack')).writeAsBytes([2]);
      await File(p.join(second.path, 'Arona-JP.msgpack')).writeAsBytes([3]);

      final settingsFile = File(
        p.join(localAppData.path, 'DotsVoiceRelay', 'settings.json'),
      );
      await settingsFile.parent.create(recursive: true);
      await settingsFile.writeAsString(jsonEncode({
        'fish_key': 'fish-secret',
        'model': 'fish-model',
        'gemini_key': 'gemini-secret',
        'voice_directions': {'steam:HatsuneMiku:JP': 'calm'},
        'pronunciations': {'初音ミク': 'はつねみく'},
      }));

      final result = await bridge(roots: [temp.path]).discover(customDir: first.parent.path);

      expect(result.voicePackDirs, containsAll([first.path, second.path]));
      expect(result.autoFishApiKey, 'fish-secret');
      expect(result.autoFishModel, 'fish-model');
      expect(result.autoGeminiApiKey, 'gemini-secret');
      expect(result.directionFor('hatsunemiku', VoiceLanguage.jp), 'calm');
      expect(result.applyPronunciations('初音ミクです'), 'はつねみくです');

      final resolved = result.resolveVoicePack('hatsune_miku', VoiceLanguage.jp);
      expect(resolved?.path, p.join(first.path, 'HatsuneMiku-JP.msgpack'));
      expect(resolved?.packKey, 'HatsuneMiku');
      expect(resolved?.language, VoiceLanguage.jp);

      final cacheText = await File(p.join(relay.path, 'bridge.json')).readAsString();
      expect(cacheText, isNot(contains('fish-secret')));
      expect(cacheText, isNot(contains('gemini-secret')));
      expect(cacheText, isNot(contains('fish_key')));
      expect(cacheText, isNot(contains('gemini_key')));
    });

    test('ignores a cached path after it disappears', () async {
      final cached = Directory(p.join(temp.path, 'gone', 'steam-voices'));
      await cached.create(recursive: true);
      await File(p.join(cached.path, 'Arona-JP.msgpack')).writeAsBytes([1]);
      await relay.create(recursive: true);
      await File(p.join(relay.path, 'bridge.json')).writeAsString(jsonEncode({
        'dotsVoiceDir': cached.parent.path,
        'voicePackDirs': [cached.path],
      }));
      await cached.parent.delete(recursive: true);

      final result = await bridge().discover();

      expect(result.voicePackDirs, isEmpty);
      expect(result.resolveVoicePack('Arona', VoiceLanguage.jp), isNull);
    });

    test('syncs only missing msgpack files into the relay folder', () async {
      final source = Directory(p.join(temp.path, 'portable', 'steam-voices'));
      await source.create(recursive: true);
      await File(p.join(source.path, 'Arona-JP.msgpack')).writeAsBytes([1, 2]);
      await File(p.join(source.path, 'Arona-KR.msgpack')).writeAsBytes([3, 4]);
      await File(p.join(source.path, 'ignored.txt')).writeAsString('no');
      final instance = bridge();
      final discovery = await instance.discover(customDir: source.path);

      expect(await instance.syncPacksToRelayFolder(discovery), 2);
      expect(await instance.syncPacksToRelayFolder(discovery), 0);
      expect(
        await File(p.join(relay.path, 'steam-voices', 'Arona-JP.msgpack')).readAsBytes(),
        [1, 2],
      );
      expect(File(p.join(relay.path, 'steam-voices', 'ignored.txt')).existsSync(), isFalse);
    });
  });
}
