import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/theme/kyomi_theme.dart';
import '../subtitles/subtitle_models.dart';
import '../subtitles/subtitle_parser.dart';

typedef SubtitleCharacterTapCallback = void Function(
  int charIndex,
  Rect anchorGlobalRect,
);

class SubtitleStyleConfig {
  /// Font size on iPad landscape (automatically scaled proportionally on compact phone screens).
  final double ipadFontSize;
  final double strokeWidth;
  final double bottomMargin;
  final bool showFurigana;
  final bool filterSoundEffects;
  final bool showBackgroundWindow;

  const SubtitleStyleConfig({
    this.ipadFontSize = 42.0,
    this.strokeWidth = 5.2,
    this.bottomMargin = 34.0,
    this.showFurigana = true,
    this.filterSoundEffects = true,
    this.showBackgroundWindow = false,
  });

  SubtitleStyleConfig copyWith({
    double? ipadFontSize,
    double? strokeWidth,
    double? bottomMargin,
    bool? showFurigana,
    bool? filterSoundEffects,
    bool? showBackgroundWindow,
  }) {
    return SubtitleStyleConfig(
      ipadFontSize: ipadFontSize ?? this.ipadFontSize,
      strokeWidth: strokeWidth ?? this.strokeWidth,
      bottomMargin: bottomMargin ?? this.bottomMargin,
      showFurigana: showFurigana ?? this.showFurigana,
      filterSoundEffects: filterSoundEffects ?? this.filterSoundEffects,
      showBackgroundWindow: showBackgroundWindow ?? this.showBackgroundWindow,
    );
  }
}

/// Renders Netflix / Crunchyroll-grade large Japanese subtitles with true
/// dual-pass rounded black vector stroke + cinema shadow, continuous character
/// spacing, optional ruby furigana, zero-shift active word highlighting, and
/// horizontal swipe-to-jump-line gestures.
class CinemaSubtitleOverlay extends StatelessWidget {
  final SubtitleCue? primaryCue;
  final SubtitleCue? secondaryCue;
  final bool showSecondary;
  final bool hudVisible;
  final double hudBottomClearance;
  final double extraRightMargin;
  final SubtitleStyleConfig config;
  final int? highlightedStart;
  final int? highlightedEnd;
  final SubtitleCharacterTapCallback onTapCharacter;
  final VoidCallback? onSwipePreviousLine;
  final VoidCallback? onSwipeNextLine;

  const CinemaSubtitleOverlay({
    super.key,
    required this.primaryCue,
    this.secondaryCue,
    this.showSecondary = false,
    this.hudVisible = false,
    this.hudBottomClearance = 0.0,
    this.extraRightMargin = 0.0,
    required this.config,
    this.highlightedStart,
    this.highlightedEnd,
    required this.onTapCharacter,
    this.onSwipePreviousLine,
    this.onSwipeNextLine,
  });

  @override
  Widget build(BuildContext context) {
    if (primaryCue == null && (!showSecondary || secondaryCue == null)) {
      return const SizedBox.shrink();
    }

    final size = MediaQuery.sizeOf(context);
    final isCompactPhone = size.shortestSide < 520;
    final effectiveFontSize = isCompactPhone
        ? (config.ipadFontSize * 0.64).clamp(20.0, 44.0)
        : config.ipadFontSize.clamp(24.0, 72.0);
    final effectiveStroke = isCompactPhone
        ? (config.strokeWidth * 0.75).clamp(3.0, 7.0)
        : config.strokeWidth;

    final parsedJp = primaryCue != null
        ? SubtitleParser.parseJapaneseCue(
            primaryCue!.rawText,
            filterSoundEffects: config.filterSoundEffects,
          )
        : null;

    if ((parsedJp == null || parsedJp.isSoundEffectOnly) &&
        (!showSecondary || secondaryCue == null)) {
      return const SizedBox.shrink();
    }

    final safePadding = MediaQuery.paddingOf(context);
    final safeBottom = math.max(
      safePadding.bottom,
      MediaQuery.viewPaddingOf(context).bottom * 0.6,
    );

    final baseBottom = (isCompactPhone
            ? (config.bottomMargin * 0.55).clamp(12.0, 60.0)
            : config.bottomMargin) +
        (safeBottom * 0.5);

    // Respect exact measured bottom HUD height + SafeArea home indicator + breathing gap!
    final fallbackHudClearance =
        safeBottom + (isCompactPhone ? 138.0 : 152.0);
    final minHudClearance = hudBottomClearance > 0
        ? hudBottomClearance + 16.0
        : fallbackHudClearance;
    final liftedBottom =
        hudVisible ? math.max(baseBottom, minHudClearance) : baseBottom;

    final horizontalEdge = isCompactPhone ? 20.0 : 32.0;
    final rightEdge = size.width >= 680
        ? horizontalEdge + extraRightMargin
        : horizontalEdge;

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      left: horizontalEdge,
      right: rightEdge,
      bottom: liftedBottom,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragEnd: (details) {
          final vx = details.primaryVelocity ?? 0;
          if (vx > 260) {
            // Swipe right -> replay / previous subtitle line
            onSwipePreviousLine?.call();
          } else if (vx < -260) {
            // Swipe left -> next subtitle line
            onSwipeNextLine?.call();
          }
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showSecondary && secondaryCue != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _SecondaryEnglishLine(
                  text: secondaryCue!.plainText,
                  fontSize: (effectiveFontSize * 0.56).clamp(15.0, 30.0),
                ),
              ),
            if (parsedJp != null && !parsedJp.isSoundEffectOnly)
              Container(
                padding: config.showBackgroundWindow
                    ? const EdgeInsets.symmetric(horizontal: 18, vertical: 6)
                    : EdgeInsets.zero,
                decoration: config.showBackgroundWindow
                    ? BoxDecoration(
                        color: const Color(0x9E08090C),
                        borderRadius: BorderRadius.circular(10),
                      )
                    : null,
                child: _buildJapaneseLines(
                  parsedJp,
                  effectiveFontSize,
                  effectiveStroke,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildJapaneseLines(
    ParsedJapaneseLine parsed,
    double fontSize,
    double strokeWidth,
  ) {
    // Split tokens across explicit '\n' linebreaks while preserving exact cleanIndex!
    final lines = <List<_RenderUnit>>[[]];

    for (final token in parsed.tokens) {
      if (token.reading != null && config.showFurigana && !token.baseText.contains('\n')) {
        lines.last.add(
          _RenderUnit(
            text: token.baseText,
            reading: token.reading,
            cleanStart: token.cleanStart,
          ),
        );
      } else {
        int offset = 0;
        for (final rune in token.baseText.runes) {
          final ch = String.fromCharCode(rune);
          if (ch == '\n') {
            lines.add([]);
          } else {
            lines.last.add(
              _RenderUnit(
                text: ch,
                reading: null,
                cleanStart: token.cleanStart + offset,
              ),
            );
          }
          offset += ch.length;
        }
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final lineUnits in lines)
          if (lineUnits.isNotEmpty)
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                for (final unit in lineUnits)
                  _buildUnitWidget(unit, fontSize, strokeWidth),
              ],
            ),
      ],
    );
  }

  Widget _buildUnitWidget(
    _RenderUnit unit,
    double fontSize,
    double strokeWidth,
  ) {
    // If ruby group (e.g. 魔法 with まほう above), render individual tappable base chars with shared ruby header
    if (unit.reading != null && unit.reading!.isNotEmpty) {
      final chars = <({String ch, int cleanIdx})>[];
      int localOff = 0;
      for (final rune in unit.text.runes) {
        final s = String.fromCharCode(rune);
        chars.add((ch: s, cleanIdx: unit.cleanStart + localOff));
        localOff += s.length;
      }

      final anyHighlighted = highlightedStart != null &&
          highlightedEnd != null &&
          unit.cleanStart < highlightedEnd! &&
          (unit.cleanStart + unit.text.length) > highlightedStart!;

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StrokedCinemaText(
            text: unit.reading!,
            fontSize: (fontSize * 0.42).clamp(11.0, 28.0),
            strokeWidth: (strokeWidth * 0.62).clamp(2.2, 4.5),
            fillColor: anyHighlighted ? KyomiColors.highlightGold : Colors.white,
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final c in chars)
                _TappableCinemaChar(
                  charText: c.ch,
                  cleanIndex: c.cleanIdx,
                  fontSize: fontSize,
                  strokeWidth: strokeWidth,
                  isHighlighted: _isIdxHighlighted(c.cleanIdx),
                  onTap: onTapCharacter,
                ),
            ],
          ),
        ],
      );
    }

    return _TappableCinemaChar(
      charText: unit.text,
      cleanIndex: unit.cleanStart,
      fontSize: fontSize,
      strokeWidth: strokeWidth,
      isHighlighted: _isIdxHighlighted(unit.cleanStart),
      onTap: onTapCharacter,
    );
  }

  bool _isIdxHighlighted(int idx) {
    if (highlightedStart == null || highlightedEnd == null) return false;
    return idx >= highlightedStart! && idx < highlightedEnd!;
  }
}

class _RenderUnit {
  final String text;
  final String? reading;
  final int cleanStart;

  const _RenderUnit({
    required this.text,
    required this.reading,
    required this.cleanStart,
  });
}

class _TappableCinemaChar extends StatelessWidget {
  final String charText;
  final int cleanIndex;
  final double fontSize;
  final double strokeWidth;
  final bool isHighlighted;
  final SubtitleCharacterTapCallback onTap;

  const _TappableCinemaChar({
    required this.charText,
    required this.cleanIndex,
    required this.fontSize,
    required this.strokeWidth,
    required this.isHighlighted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final box = context.findRenderObject() as RenderBox?;
        final rect = box != null
            ? box.localToGlobal(Offset.zero) & box.size
            : Rect.zero;
        onTap(cleanIndex, rect);
      },
      child: Padding(
        // Generous vertical tap target without adding horizontal gaps between kanji!
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: isHighlighted
                ? const Border(
                    bottom: BorderSide(
                      color: KyomiColors.highlightGold,
                      width: 3.0,
                    ),
                  )
                : null,
          ),
          child: _StrokedCinemaText(
            text: charText,
            fontSize: fontSize,
            strokeWidth: strokeWidth,
            fillColor: isHighlighted ? KyomiColors.highlightGold : Colors.white,
          ),
        ),
      ),
    );
  }
}

/// True broadcast two-pass stroke + fill text matching Crunchyroll / Netflix
/// libass subtitles (Hiragino Sans SemiBold/Bold + rounded black vector outline).
class _StrokedCinemaText extends StatelessWidget {
  final String text;
  final double fontSize;
  final double strokeWidth;
  final Color fillColor;

  const _StrokedCinemaText({
    required this.text,
    required this.fontSize,
    required this.strokeWidth,
    required this.fillColor,
  });

  @override
  Widget build(BuildContext context) {
    final baseStyle = TextStyle(
      fontSize: fontSize,
      height: 1.16,
      fontWeight: FontWeight.w700,
      fontFamilyFallback: KyomiTheme.japaneseFontFallback,
    );

    return Stack(
      children: [
        // Pass 1: Soft cinema drop shadow
        Text(
          text,
          style: baseStyle.copyWith(
            color: Colors.transparent,
            shadows: const [
              Shadow(
                color: Color(0xD8000000),
                offset: Offset(0, 2.5),
                blurRadius: 6.0,
              ),
            ],
          ),
        ),
        // Pass 2: Thick rounded black vector stroke
        Text(
          text,
          style: baseStyle.copyWith(
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = strokeWidth
              ..strokeJoin = StrokeJoin.round
              ..strokeCap = StrokeCap.round
              ..color = Colors.black,
          ),
        ),
        // Pass 3: Crisp solid fill
        Text(
          text,
          style: baseStyle.copyWith(color: fillColor),
        ),
      ],
    );
  }
}

class _SecondaryEnglishLine extends StatelessWidget {
  final String text;
  final double fontSize;

  const _SecondaryEnglishLine({required this.text, required this.fontSize});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xB80D0F16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: fontSize,
          height: 1.28,
          fontWeight: FontWeight.w600,
          color: const Color(0xFFE6EAF5),
        ),
      ),
    );
  }
}
