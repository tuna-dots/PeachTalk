import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

final class PhysicalKeyActivator implements ShortcutActivator {
  const PhysicalKeyActivator(
    this.trigger, {
    this.control = false,
    this.meta = false,
    this.shift = false,
    this.includeRepeats = false,
  });

  final PhysicalKeyboardKey trigger;
  final bool control;
  final bool meta;
  final bool shift;
  final bool includeRepeats;

  @override
  Iterable<LogicalKeyboardKey>? get triggers => null;

  @override
  String debugDescribeKeys() =>
      '${control ? 'Ctrl+' : ''}${meta ? 'Meta+' : ''}${shift ? 'Shift+' : ''}'
      '${trigger.debugName ?? trigger.usbHidUsage}';

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) {
    return (event is KeyDownEvent ||
            (includeRepeats && event is KeyRepeatEvent)) &&
        event.physicalKey == trigger &&
        state.isControlPressed == control &&
        state.isMetaPressed == meta &&
        state.isShiftPressed == shift &&
        !state.isAltPressed;
  }
}

class DesktopTextShortcuts extends StatelessWidget {
  const DesktopTextShortcuts({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        for (final meta in [false, true]) ...{
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyC,
            control: !meta,
            meta: meta,
          ): CopySelectionTextIntent.copy,
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyX,
            control: !meta,
            meta: meta,
          ): const CopySelectionTextIntent.cut(
            SelectionChangedCause.keyboard,
          ),
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyV,
            control: !meta,
            meta: meta,
          ): const PasteTextIntent(SelectionChangedCause.keyboard),
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyA,
            control: !meta,
            meta: meta,
          ): const SelectAllTextIntent(SelectionChangedCause.keyboard),
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyZ,
            control: !meta,
            meta: meta,
          ): const UndoTextIntent(SelectionChangedCause.keyboard),
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyZ,
            control: !meta,
            meta: meta,
            shift: true,
          ): const RedoTextIntent(SelectionChangedCause.keyboard),
          PhysicalKeyActivator(
            PhysicalKeyboardKey.keyY,
            control: !meta,
            meta: meta,
          ): const RedoTextIntent(SelectionChangedCause.keyboard),
        },
      },
      child: child,
    );
  }
}
