import 'dart:io';

import 'package:material_ui/material_ui.dart';

abstract final class PeachTalkColors {
  static const pinkPrimary = Color(0xFFFA7A9B);
  static const pinkDeep = Color(0xFFF46188);
  static const pinkSoft = Color(0xFFFFF0F4);
  static const surfaceWhite = Color(0xFFFFFFFF);
  static const chatCanvas = Color(0xFFF3F6FA);
  static const studentBubble = Color(0xFF4C5B70);
  static const teacherBubble = Color(0xFF4A8FE7);
  static const choiceBlue = Color(0xFF3D8CE7);
  static const railDark = Color(0xFF4C5B70);
  static const railActive = Color(0xFF63748C);
  static const choiceCardHeader = Color(0xFFEAF3FD);
  static const choiceBorder = Color(0xFF8CC0F5);
  static const dateBadgeBg = Color(0xFFDCE3EE);
  static const statusPillBg = Color(0xFFF1F5F9);
  static const unreadRed = Color(0xFFEF4444);
  static const textPrimary = Color(0xFF1F2937);
  static const textSecondary = Color(0xFF64748B);
  static const borderSubtle = Color(0xFFE2E8F0);
}

ThemeData buildPeachTalkTheme() {
  final colorScheme = ColorScheme.fromSeed(
    seedColor: PeachTalkColors.pinkPrimary,
    brightness: Brightness.light,
    surface: PeachTalkColors.surfaceWhite,
  ).copyWith(
    primary: PeachTalkColors.pinkDeep,
    secondary: PeachTalkColors.choiceBlue,
    outline: PeachTalkColors.borderSubtle,
  );

  final primaryFontFamily = Platform.isMacOS
      ? 'Apple SD Gothic Neo'
      : Platform.isWindows
      ? 'Pretendard'
      : null;
  final fallbackFontFamilies = Platform.isMacOS
      ? const [
          '.AppleSystemUIFont',
          'Helvetica Neue',
          'Apple Symbols',
          'Apple Color Emoji',
        ]
      : Platform.isWindows
      ? const [
          'Malgun Gothic',
          'Segoe UI',
          'Segoe UI Symbol',
          'Segoe UI Emoji',
        ]
      : const [
          'Noto Sans CJK KR',
          'Noto Color Emoji',
        ];

  return ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: PeachTalkColors.chatCanvas,
    fontFamily: primaryFontFamily,
    fontFamilyFallback: fallbackFontFamilies,
    appBarTheme: const AppBarTheme(
      backgroundColor: PeachTalkColors.surfaceWhite,
      surfaceTintColor: Colors.transparent,
      foregroundColor: PeachTalkColors.textPrimary,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: PeachTalkColors.textPrimary,
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
    ),
    cardTheme: const CardThemeData(
      color: PeachTalkColors.surfaceWhite,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        side: BorderSide(color: PeachTalkColors.borderSubtle),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: PeachTalkColors.surfaceWhite,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(color: PeachTalkColors.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(color: PeachTalkColors.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(
          color: PeachTalkColors.pinkPrimary,
          width: 1.5,
        ),
      ),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: PeachTalkColors.textPrimary),
      bodyMedium: TextStyle(color: PeachTalkColors.textPrimary),
      bodySmall: TextStyle(color: PeachTalkColors.textSecondary),
    ),
    iconTheme: const IconThemeData(color: PeachTalkColors.textSecondary),
    dividerColor: PeachTalkColors.borderSubtle,
    splashFactory: InkRipple.splashFactory,
  );
}
