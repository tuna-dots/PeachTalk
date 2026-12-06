import 'package:material_ui/material_ui.dart';

import '../../features/chat/sticker_catalog.dart';

void insertTextAtSelection(TextEditingController controller, String text) {
  final value = controller.value;
  final selection = value.selection;
  final validSelection = selection.isValid &&
      selection.start >= 0 &&
      selection.end >= 0 &&
      selection.start <= value.text.length &&
      selection.end <= value.text.length;
  final start = validSelection ? selection.start : value.text.length;
  final end = validSelection ? selection.end : value.text.length;
  final updated = value.text.replaceRange(start, end, text);

  controller.value = value.copyWith(
    text: updated,
    selection: TextSelection.collapsed(offset: start + text.length),
    composing: TextRange.empty,
  );
}

class PromptSymbolBar extends StatelessWidget {
  const PromptSymbolBar({super.key, required this.controller});

  final TextEditingController controller;

  static const _symbols = ['→', '♥', '☆', '★', '♪', '…', '~', '·', '「」'];

  Future<void> _showEmojiPicker(BuildContext context) async {
    final emoji = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560, maxHeight: 440),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            for (final category in kEmojiCategories.entries) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                child: Text(
                  category.key,
                  style: Theme.of(sheetContext).textTheme.labelLarge,
                ),
              ),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 48,
                  mainAxisExtent: 44,
                  crossAxisSpacing: 4,
                  mainAxisSpacing: 4,
                ),
                itemCount: category.value.length,
                itemBuilder: (_, index) {
                  final value = category.value[index];
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => Navigator.of(sheetContext).pop(value),
                    child: Center(
                      child: Text(value, style: const TextStyle(fontSize: 24)),
                    ),
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
    if (emoji != null) insertTextAtSelection(controller, emoji);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 5,
          runSpacing: 5,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final symbol in _symbols)
              ActionChip(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                label: Text(symbol),
                onPressed: () => insertTextAtSelection(controller, symbol),
              ),
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () => _showEmojiPicker(context),
              icon: const Text('😊'),
              label: const Text('이모지'),
            ),
          ],
        ),
      );
}
