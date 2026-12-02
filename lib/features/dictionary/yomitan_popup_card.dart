import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/theme/kyomi_theme.dart';
import 'dictionary_models.dart';
import 'pitch_accent_widget.dart';
import 'structured_content_view.dart';
import 'yomitan_lookup_service.dart';

/// Smoked-glass floating Yomitan popup card anchored near the tapped word on
/// iPad (and compact floating card above subtitles on iPhone).
///
/// Features:
/// - Prefix match list (longest match at top + sub-matches below)
/// - Clickable kanji inside headword to inspect `kanji_bank` readings/meanings/stats
/// - Deinflection chain pills (`past ← negative ← causative`)
/// - Pitch accent contour graphs + Frequency pills
/// - iOS Japanese TTS button + 1-tap Star/Bookmark into Saved Words
class YomitanPopupCard extends StatefulWidget {
  final List<YomitanTermResult> results;
  final Rect anchorRect;
  final String contextSentence;
  final String seriesTitle;
  final String episodeTitle;
  final int timestampMs;
  final void Function(String textToSpeak) onSpeak;
  final VoidCallback onClose;

  const YomitanPopupCard({
    super.key,
    required this.results,
    required this.anchorRect,
    required this.contextSentence,
    required this.seriesTitle,
    required this.episodeTitle,
    required this.timestampMs,
    required this.onSpeak,
    required this.onClose,
  });

  @override
  State<YomitanPopupCard> createState() => _YomitanPopupCardState();
}

class _YomitanPopupCardState extends State<YomitanPopupCard> {
  final Set<String> _savedKeys = {};
  KanjiDetailResult? _activeKanji;
  bool _kanjiLoading = false;

  @override
  void initState() {
    super.initState();
    _refreshSavedStates();
  }

  @override
  void didUpdateWidget(covariant YomitanPopupCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.results != widget.results) {
      _activeKanji = null;
      _refreshSavedStates();
    }
  }

  Future<void> _refreshSavedStates() async {
    final next = <String>{};
    for (final r in widget.results) {
      final saved = await YomitanLookupService.isWordSaved(r.expression, r.reading);
      if (saved) next.add('${r.expression}|${r.reading}');
    }
    if (mounted) {
      setState(() {
        _savedKeys
          ..clear()
          ..addAll(next);
      });
    }
  }

  Future<void> _inspectKanji(String ch) async {
    setState(() => _kanjiLoading = true);
    final res = await YomitanLookupService.lookupKanji(ch);
    if (!mounted) return;
    setState(() {
      _kanjiLoading = false;
      _activeKanji = res ??
          KanjiDetailResult(
            character: ch,
            onyomi: const [],
            kunyomi: const [],
            meanings: const ['No kanji dictionary entry found (import Kanjidic .zip in Settings).'],
            stats: const {},
            dictionaryTitle: 'Kanji',
          );
    });
  }

  Future<void> _toggleSave(YomitanTermResult term) async {
    final nowSaved = await YomitanLookupService.toggleSavedWord(
      term: term,
      sentence: widget.contextSentence,
      seriesTitle: widget.seriesTitle,
      episodeTitle: widget.episodeTitle,
      timestampMs: widget.timestampMs,
    );
    if (!mounted) return;
    final key = '${term.expression}|${term.reading}';
    setState(() {
      if (nowSaved) {
        _savedKeys.add(key);
      } else {
        _savedKeys.remove(key);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final isIpad = screen.shortestSide >= 560;

    final double cardWidth = isIpad
        ? math.min(500.0, screen.width * 0.52)
        : math.min(430.0, screen.width - 32.0);

    // Position ABOVE the subtitle bar / anchorRect so the subtitle sentence stays 100% visible!
    final double anchorTop = widget.anchorRect == Rect.zero
        ? screen.height * 0.68
        : widget.anchorRect.top;
    final double availableAbove = (anchorTop - 20.0).clamp(160.0, screen.height * 0.68);
    final double maxCardHeight = isIpad
        ? math.min(390.0, availableAbove)
        : math.min(235.0, availableAbove);

    double left = isIpad && widget.anchorRect != Rect.zero
        ? widget.anchorRect.center.dx - (cardWidth / 2)
        : (screen.width - cardWidth) / 2;
    left = left.clamp(16.0, math.max(16.0, screen.width - cardWidth - 16.0));

    final double bottomFromScreen = (screen.height - anchorTop + 12.0)
        .clamp(92.0, math.max(96.0, screen.height - maxCardHeight - 14.0));

    return Positioned(
      left: left,
      bottom: bottomFromScreen,
      width: cardWidth,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxCardHeight),
        child: GestureDetector(
          // Absorb taps inside card so tapping definitions doesn't dismiss & resume video
          onTap: () {},
          child: SmokedGlassPanel(
            borderRadius: BorderRadius.circular(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildTopBar(),
                const Divider(height: 1, color: Color(0x24FFFFFF)),
                Flexible(
                  child: _activeKanji != null
                      ? _buildKanjiView(_activeKanji!)
                      : _buildResultsList(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      child: Row(
        children: [
          if (_activeKanji != null)
            TextButton.icon(
              onPressed: () => setState(() => _activeKanji = null),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.arrow_back_ios_new, size: 13),
              label: const Text('Back to Term', style: TextStyle(fontSize: 12.5)),
            )
          else
            Text(
              widget.results.isEmpty
                  ? 'No Dictionary Match'
                  : '${widget.results.length} ${widget.results.length == 1 ? "Entry" : "Entries"}  •  Tap Kanji for Breakdown',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: KyomiColors.textSecondary,
              ),
            ),
          const Spacer(),
          if (_kanjiLoading)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          IconButton(
            onPressed: widget.onClose,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            icon: const Icon(Icons.close_rounded, size: 19, color: KyomiColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildResultsList() {
    if (widget.results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Text(
          'No matching entries found.\nImport a Yomitan .zip dictionary (like Jitendex) via Wi-Fi Transfer or Settings.',
          style: TextStyle(fontSize: 14, color: KyomiColors.textSecondary, height: 1.45),
        ),
      );
    }

    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      itemCount: widget.results.length,
      separatorBuilder: (_, __) => const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Divider(height: 1, color: Color(0x22FFFFFF)),
      ),
      itemBuilder: (context, idx) {
        final term = widget.results[idx];
        final isSaved = _savedKeys.contains('${term.expression}|${term.reading}');
        return _buildTermEntry(term, isSaved);
      },
    );
  }

  Widget _buildTermEntry(YomitanTermResult term, bool isSaved) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header row: Furigana + Tappable Kanji Headword + TTS + Star
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (term.reading.isNotEmpty && term.reading != term.expression)
                    Text(
                      term.reading,
                      style: const TextStyle(
                        fontSize: 13,
                        color: KyomiColors.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 1,
                    children: [
                      for (final rune in term.expression.runes)
                        _buildHeadwordChar(String.fromCharCode(rune), rune),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Play Pronunciation',
              onPressed: () => widget.onSpeak(
                term.reading.isNotEmpty ? term.reading : term.expression,
              ),
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.volume_up_rounded,
                size: 20,
                color: KyomiColors.textSecondary,
              ),
            ),
            IconButton(
              tooltip: isSaved ? 'Remove from Saved Words' : 'Save Word + Sentence',
              onPressed: () => _toggleSave(term),
              visualDensity: VisualDensity.compact,
              icon: Icon(
                isSaved ? Icons.star_rounded : Icons.star_border_rounded,
                size: 22,
                color: isSaved ? KyomiColors.highlightGold : KyomiColors.textSecondary,
              ),
            ),
          ],
        ),

        // Deinflection + Pitch Accent + Frequency badges
        if (term.deinflectionReasons.isNotEmpty ||
            term.pitches.isNotEmpty ||
            term.frequencies.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (term.deinflectionReasons.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0x28FFD166),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      term.deinflectionReasons.join(' ← '),
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: KyomiColors.highlightGold,
                      ),
                    ),
                  ),
                for (final pitch in term.pitches.take(2))
                  PitchAccentBadge(pattern: pitch),
                for (final freq in term.frequencies.take(3))
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0x224ADE80),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0x444ADE80), width: 0.8),
                    ),
                    child: Text(
                      '${freq.dictionaryTitle}: ${freq.displayValue}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: KyomiColors.freqGreen,
                      ),
                    ),
                  ),
              ],
            ),
          ),

        const SizedBox(height: 6),

        // Senses / Definitions per dictionary
        for (final sense in term.senses) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 4, top: 2),
            child: Wrap(
              spacing: 5,
              runSpacing: 4,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: const Color(0x24FFFFFF),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    sense.dictionaryTitle,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: KyomiColors.textSecondary,
                    ),
                  ),
                ),
                for (final tag in sense.tags.take(4))
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: KyomiColors.accentSoft,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      tag,
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: KyomiColors.accent,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          for (final item in sense.rawGlossaryItems)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: StructuredContentView(item: item),
            ),
        ],
      ],
    );
  }

  Widget _buildHeadwordChar(String ch, int rune) {
    final isKanji = YomitanLookupService.isKanjiRune(rune);
    if (!isKanji) {
      return Text(
        ch,
        style: const TextStyle(
          fontSize: 25,
          fontWeight: FontWeight.w700,
          color: KyomiColors.textPrimary,
          height: 1.2,
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => _inspectKanji(ch),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            border: Border(
              bottom: BorderSide(color: Color(0x557B93FF), width: 1.5),
            ),
          ),
          child: Text(
            ch,
            style: const TextStyle(
              fontSize: 25,
              fontWeight: FontWeight.w700,
              color: KyomiColors.textPrimary,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKanjiView(KanjiDetailResult kanji) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 76,
            height: 76,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0x22FFFFFF),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: KyomiColors.glassBorder),
            ),
            child: Text(
              kanji.character,
              style: const TextStyle(
                fontSize: 44,
                fontWeight: FontWeight.w700,
                color: KyomiColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (kanji.meanings.isNotEmpty)
                  Text(
                    kanji.meanings.join(', '),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: KyomiColors.textPrimary,
                    ),
                  ),
                const SizedBox(height: 8),
                if (kanji.onyomi.isNotEmpty)
                  Text(
                    'On: ${kanji.onyomi.join('  •  ')}',
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: KyomiColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (kanji.kunyomi.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      'Kun: ${kanji.kunyomi.join('  •  ')}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: KyomiColors.highlightGold,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (kanji.stats.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final e in kanji.stats.entries.take(6))
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x1FFFFFFF),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${e.key}: ${e.value}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: KyomiColors.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
