import 'dart:ui';
import 'package:flutter/material.dart';

class KyomiColors {
  // Kura Tokyo Night (蔵 · 東京ナイト) surface hierarchy
  static const Color bgDeep = Color(0xFF0B0D14);
  static const Color bgAbyss = Color(0xFF080910);
  static const Color bgSurface = Color(0xFF12141F);
  static const Color bgElevated = Color(0xFF181B29);
  static const Color bgHover = Color(0xFF222537);

  static const Color borderSubtle = Color(0xFF222638);
  static const Color glassBorder = Color(0x2EFFFFFF);
  static const Color glassTint = Color(0xD80D0F18); // ~85% smoked Tokyo Night

  static const Color textPrimary = Color(0xFFF3F4F8);
  static const Color textSecondary = Color(0xFFA2A9BE);
  static const Color textMuted = Color(0xFF687089);

  static const Color accent = Color(0xFFA78BFA); // Tokyo Night Violet
  static const Color accentBright = Color(0xFF8B5CF6);
  static const Color accentPink = Color(0xFFF472B6);
  static const Color accentSoft = Color(0x288B5CF6);
  static const Color highlightGold = Color(0xFFFFD166);
  static const Color pitchAccent = Color(0xFFFF6B7A);
  static const Color freqGreen = Color(0xFF4ADE80);
  static const Color danger = Color(0xFFEF5350);

  static const LinearGradient ctaGradient = LinearGradient(
    colors: [Color(0xFF7C3AED), Color(0xFFBE185D)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient progressGradient = LinearGradient(
    colors: [Color(0xFF8B5CF6), Color(0xFFF472B6)],
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
  );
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
        backgroundColor: KyomiColors.bgAbyss,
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
        backgroundColor: KyomiColors.bgAbyss,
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

/// Signature Kura Tokyo Night Violet -> Pink primary CTA pill button.
class GradientCtaButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final IconData icon;
  final String label;
  final EdgeInsetsGeometry padding;

  const GradientCtaButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(99),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(99),
        child: Ink(
          padding: padding,
          decoration: BoxDecoration(
            gradient: onPressed != null
                ? KyomiColors.ctaGradient
                : const LinearGradient(
                    colors: [Color(0xFF2B2E42), Color(0xFF2B2E42)],
                  ),
            borderRadius: BorderRadius.circular(99),
            boxShadow: onPressed != null
                ? const [
                    BoxShadow(
                      color: Color(0x557C3AED),
                      blurRadius: 18,
                      offset: Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: Colors.white),
              const SizedBox(width: 7),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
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
