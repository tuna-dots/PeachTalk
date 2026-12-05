import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/peachtalk_theme.dart';

class StudentAvatar extends StatelessWidget {
  const StudentAvatar({
    super.key,
    required this.name,
    required this.avatarPath,
    this.radius = 24,
    this.showRing = false,
  });

  final String name;
  final String avatarPath;
  final double radius;
  final bool showRing;

  @override
  Widget build(BuildContext context) {
    final path = avatarPath.trim();
    final fallback = _MonogramAvatar(name: name, radius: radius);
    final backdrop = _MonogramAvatar.tintFor(name);

    Widget avatar;

    if (path.startsWith('assets/')) {
      avatar = ColoredBox(
        color: backdrop,
        child: Image.asset(
          path,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    } else if (path.isNotEmpty && File(path).existsSync()) {
      avatar = ColoredBox(
        color: backdrop,
        child: Image.file(
          File(path),
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    } else {
      avatar = fallback;
    }

    return _AvatarFrame(radius: radius, showRing: showRing, child: avatar);
  }
}

class _AvatarFrame extends StatelessWidget {
  const _AvatarFrame({
    required this.radius,
    required this.showRing,
    required this.child,
  });

  final double radius;
  final bool showRing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: radius * 2,
      height: radius * 2,
      padding: EdgeInsets.all(showRing ? 2.5 : 1.5),
      decoration: BoxDecoration(
        color: showRing
            ? PeachTalkColors.pinkPrimary
            : PeachTalkColors.surfaceWhite,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: PeachTalkColors.railDark.withValues(alpha: 0.16),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Container(
        padding: const EdgeInsets.all(1.5),
        decoration: const BoxDecoration(
          color: PeachTalkColors.surfaceWhite,
          shape: BoxShape.circle,
        ),
        child: ClipOval(child: child),
      ),
    );
  }
}

class _MonogramAvatar extends StatelessWidget {
  const _MonogramAvatar({required this.name, required this.radius});

  final String name;
  final double radius;

  static const _pastels = [
    Color(0xFFFFE5EC),
    Color(0xFFE5F1FF),
    Color(0xFFE8F7EF),
    Color(0xFFFFF1D9),
    Color(0xFFF0E8FF),
    Color(0xFFE4F7F7),
    Color(0xFFFFEADB),
  ];

  static Color tintFor(String name) {
    final hash = name.trim().runes.fold<int>(0, (value, rune) {
      return (value * 31 + rune) & 0x7fffffff;
    });
    return _pastels[hash % _pastels.length];
  }

  @override
  Widget build(BuildContext context) {
    final trimmedName = name.trim();
    final monogram = trimmedName.isEmpty
        ? '?'
        : String.fromCharCode(trimmedName.runes.first);
    final tint = tintFor(trimmedName);

    return ColoredBox(
      color: tint,
      child: SizedBox.expand(
        child: Align(
          alignment: Alignment.center,
          child: Text(
            monogram,
            style: TextStyle(
              color: PeachTalkColors.pinkDeep,
              fontSize: radius * 0.75,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}
