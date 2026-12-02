import 'dart:ui';
import 'package:flutter/material.dart';

class KyomiColors {
  static const Color bgDeep = Color(0xFF0A0B0F);
  static const Color bgSurface = Color(0xFF13151C);
  static const Color bgElevated = Color(0xFF1B1E28);
  static const Color bgHover = Color(0xFF242836);

  static const Color borderSubtle = Color(0xFF262A38);
  static const Color glassBorder = Color(0x33FFFFFF);
  static const Color glassTint = Color(0xD4101218); // ~83% smoked charcoal

  static const Color textPrimary = Color(0xFFF5F4F0);
  static const Color textSecondary = Color(0xFFA7AEBE);
  static const Color textMuted = Color(0xFF6B7284);

  static const Color accent = Color(0xFF7B93FF);
  static const Color accentSoft = Color(0x267B93FF);
  static const Color highlightGold = Color(0xFFFFD166);
  static const Color pitchAccent = Color(0xFFFF6B7A);
  static const Color freqGreen = Color(0xFF4ADE80);
  static const Color danger = Color(0xFFEF5350);
}

class KyomiTheme {
  static const List<String> japaneseFontFallback = [
    'Hiragino Sans',
    'Hiragino Kaku Gothic ProN',
    'Yu Gothic UI',
    'Yu Gothic',
    'Meiryo',
    'Noto Sans JP',
  ];

  static ThemeData dark() {
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: KyomiColors.bgDeep,
      canvasColor: KyomiColors.bgSurface,
      cardColor: KyomiColors.bgSurface,
      dividerColor: KyomiColors.borderSubtle,
      colorScheme: const ColorScheme.dark(
        primary: KyomiColors.accent,
        secondary: KyomiColors.highlightGold,
        surface: KyomiColors.bgSurface,
        error: KyomiColors.danger,
        onPrimary: Colors.white,
        onSurface: KyomiColors.textPrimary,
      ),
      textTheme: base.textTheme.apply(
        bodyColor: KyomiColors.textPrimary,
        displayColor: KyomiColors.textPrimary,
        fontFamilyFallback: japaneseFontFallback,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: KyomiColors.bgDeep,
        foregroundColor: KyomiColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      navigationRailTheme: const NavigationRailThemeData(
        backgroundColor: KyomiColors.bgSurface,
        selectedIconTheme: IconThemeData(color: KyomiColors.accent),
        unselectedIconTheme: IconThemeData(color: KyomiColors.textMuted),
        selectedLabelTextStyle: TextStyle(
          color: KyomiColors.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 12,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: KyomiColors.textMuted,
          fontSize: 12,
        ),
        indicatorColor: KyomiColors.accentSoft,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: KyomiColors.bgSurface,
        indicatorColor: KyomiColors.accentSoft,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? KyomiColors.textPrimary : KyomiColors.textMuted,
          );
        }),
      ),
      sliderTheme: const SliderThemeData(
        activeTrackColor: KyomiColors.accent,
        thumbColor: Colors.white,
        inactiveTrackColor: Color(0x44FFFFFF),
      ),
    );
  }
}

/// Dark smoked frosted glass container used strictly on floating player HUD
/// pills, transcript drawer, and Yomitan popups so anime colors softly glow
/// behind overlays while keeping high kanji contrast.
class SmokedGlassPanel extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? tintColor;
  final double blurSigma;

  const SmokedGlassPanel({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.padding,
    this.tintColor,
    this.blurSigma = 26.0,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: tintColor ?? KyomiColors.glassTint,
            borderRadius: borderRadius,
            border: Border.all(
              color: KyomiColors.glassBorder,
              width: 1.0,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 24,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}
