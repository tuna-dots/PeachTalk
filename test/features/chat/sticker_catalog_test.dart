import 'package:flutter_test/flutter_test.dart';
import 'package:peachtalk/features/chat/sticker_catalog.dart';

void main() {
  test('sticker catalog provides 36 unique Blue Archive SD stickers', () {
    expect(kBlueArchiveStickers, hasLength(36));
    final ids = kBlueArchiveStickers.map((s) => s.id).toSet();
    expect(ids, hasLength(36));
  });

  test('sticker wire parsing, preview, and emotion-only LLM formatting', () {
    final wire = stickerWireText('aru_shock');
    expect(wire, '[sticker:aru_shock]');

    final parsed = parseStickerMessage(wire);
    expect(parsed, isNotNull);
    expect(parsed!.caption, '헐?!');
    expect(formatMessagePreview(wire), '(이모티콘) 헐?!');

    final llmText = formatMessageForLlm(wire);
    expect(llmText, contains('충격'));
    for (final characterName in ['아로나', '아스나', '유우카', '아루', '마키', '네루']) {
      for (final sticker in kBlueArchiveStickers) {
        expect(sticker.llmDescription, isNot(contains(characterName)));
        expect(formatMessagePreview(stickerWireText(sticker.id)),
            isNot(contains(characterName)));
      }
    }
  });
}
