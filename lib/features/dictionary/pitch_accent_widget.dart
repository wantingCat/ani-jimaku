import 'package:flutter/material.dart';
import '../../core/theme/kyomi_theme.dart';
import 'dictionary_models.dart';

/// Renders a traditional Japanese pitch-accent mora contour diagram
/// (e.g., Heiban [0], Atamadaka [1], Nakadaka / Odaka [2+]) just like Yomitan.
class PitchAccentBadge extends StatelessWidget {
  final PitchAccentPattern pattern;

  const PitchAccentBadge({super.key, required this.pattern});

  static List<String> splitMorae(String kana) {
    const smallKana = {
      'ゃ', 'ゅ', 'ょ', 'ぁ', 'ぃ', 'ぅ', 'ぇ', 'ぉ', 'ゎ',
      'ャ', 'ュ', 'ョ', 'ァ', 'ィ', 'ゥ', 'ェ', 'ォ', 'ヮ',
    };
    final morae = <String>[];
    for (final rune in kana.runes) {
      final ch = String.fromCharCode(rune);
      if (smallKana.contains(ch) && morae.isNotEmpty) {
        morae[morae.length - 1] = '${morae.last}$ch';
      } else {
        morae.add(ch);
      }
    }
    return morae;
  }

  /// Returns true if mora index `i` (0-based, with `i == morae.length` representing
  /// the trailing particle `が`) is HIGH.
  static bool isMoraHigh(int moraIndex, int downstepPos) {
    if (downstepPos == 0) {
      // Heiban: L H H H (particle H)
      return moraIndex > 0;
    }
    if (downstepPos == 1) {
      // Atamadaka: H L L L (particle L)
      return moraIndex == 0;
    }
    // Nakadaka / Odaka: L H .. H (up to downstepPos - 1), then L
    return moraIndex > 0 && moraIndex < downstepPos;
  }

  @override
  Widget build(BuildContext context) {
    final morae = splitMorae(pattern.reading);
    if (morae.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x24FF6B7A),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0x4DFF6B7A), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(
            painter: _PitchContourPainter(
              moraCount: morae.length,
              downstepPosition: pattern.downstepPosition,
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 2, right: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final m in morae)
                    SizedBox(
                      width: m.length > 1 ? 24 : 16,
                      child: Text(
                        m,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.15,
                          fontWeight: FontWeight.w600,
                          color: KyomiColors.textPrimary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Text(
            '[${pattern.downstepPosition}]',
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: KyomiColors.pitchAccent,
            ),
          ),
        ],
      ),
    );
  }
}

class _PitchContourPainter extends CustomPainter {
  final int moraCount;
  final int downstepPosition;

  const _PitchContourPainter({
    required this.moraCount,
    required this.downstepPosition,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (moraCount <= 0) return;
    final usableWidth = size.width - 10;
    final step = usableWidth / moraCount;
    const highY = 3.0;
    final lowY = size.height - 1.5;

    final linePaint = Paint()
      ..color = KyomiColors.pitchAccent
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;

    final dotFill = Paint()
      ..color = KyomiColors.pitchAccent
      ..style = PaintingStyle.fill;

    final particleHollow = Paint()
      ..color = KyomiColors.bgElevated
      ..style = PaintingStyle.fill;

    final points = <Offset>[];
    for (int i = 0; i <= moraCount; i++) {
      final high = PitchAccentBadge.isMoraHigh(i, downstepPosition);
      final x = i < moraCount ? (i + 0.5) * step : usableWidth + 6;
      final y = high ? highY : lowY;
      points.add(Offset(x, y));
    }

    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i < points.length; i++) {
      path.lineTo(points[i].dx, points[i].dy);
    }
    canvas.drawPath(path, linePaint);

    for (int i = 0; i < moraCount; i++) {
      canvas.drawCircle(points[i], 2.3, dotFill);
    }
    // Hollow circle for trailing particle position
    canvas.drawCircle(points.last, 2.5, particleHollow);
    canvas.drawCircle(points.last, 2.5, linePaint);
  }

  @override
  bool shouldRepaint(covariant _PitchContourPainter oldDelegate) {
    return oldDelegate.moraCount != moraCount ||
        oldDelegate.downstepPosition != downstepPosition;
  }
}
