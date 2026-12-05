import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/core/launch_config.dart';

void main() {
  group('PeachTalkLaunchConfig.parse', () {
    test('returns the main-window config for empty arguments', () {
      final config = PeachTalkLaunchConfig.parse(const []);

      expect(config.chatStudentId, isNull);
      expect(config.tempStudentId, isNull);
      expect(config.windowTitle, isNull);
    });

    test('parses a persistent chat window', () {
      final config = PeachTalkLaunchConfig.parse(const [
        '--chat',
        'student-1',
        '--title',
        '치히로',
      ]);

      expect(config.chatStudentId, 'student-1');
      expect(config.tempStudentId, isNull);
      expect(config.windowTitle, '치히로');
    });

    test('parses a temporary chat window', () {
      final config = PeachTalkLaunchConfig.parse(const [
        '--temp-student',
        'student-2',
        '--title',
        '아리스 (임시)',
      ]);

      expect(config.chatStudentId, isNull);
      expect(config.tempStudentId, 'student-2');
      expect(config.windowTitle, '아리스 (임시)');
    });

    test('ignores missing and flag-shaped values', () {
      final config = PeachTalkLaunchConfig.parse(const ['--chat', '--title']);

      expect(config.chatStudentId, isNull);
      expect(config.windowTitle, isNull);
    });
  });
}
