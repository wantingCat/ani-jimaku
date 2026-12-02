/// Rule-based Japanese suffix deinflector modeled after Yomitan's
/// `japanese-transforms` engine.
///
/// Given a surface substring (e.g. `食べさせられなかった`), recursively strips/replaces
/// inflected suffixes while validating part-of-speech condition bitmasks so
/// invalid chains are pruned immediately.
class DeinflectionCandidate {
  final String term;
  final int conditions; // Bitmask of allowed dictionary POS conditions (0 = any)
  final List<String> reasons;

  const DeinflectionCandidate({
    required this.term,
    required this.conditions,
    required this.reasons,
  });
}

class _Rule {
  final String inflected;
  final String deinflected;
  final int conditionsIn;
  final int conditionsOut;
  final String reason;

  const _Rule(
    this.inflected,
    this.deinflected,
    this.conditionsIn,
    this.conditionsOut,
    this.reason,
  );
}

class JapaneseDeinflector {
  // Condition bitflags matching Yomitan POS categories
  static const int cV1 = 1 << 0; // Ichidan verb (食べる)
  static const int cV5 = 1 << 1; // Godan verb (読む, 書く, 話す)
  static const int cVk = 1 << 2; // Kuru verb (来る, くる)
  static const int cVs = 1 << 3; // Suru verb (する, 勉強する)
  static const int cAdjI = 1 << 4; // -i adjective (高い, いい)
  static const int cTe = 1 << 5; // Intermediate -te/-de stem

  static const int cAnyVerb = cV1 | cV5 | cVk | cVs;

  static int posMaskFromTags(String rawTags) {
    if (rawTags.isEmpty) return 0;
    final parts = rawTags.split(RegExp(r'[\s,]+'));
    int mask = 0;
    for (final p in parts) {
      if (p == 'v1' || p.startsWith('v1-')) mask |= cV1;
      if (p.startsWith('v5') || p == 'v5r-i' || p == 'v5u-s' || p == 'v5k-s') {
        mask |= cV5;
      }
      if (p == 'vk') mask |= cVk;
      if (p == 'vs' || p == 'vs-i' || p == 'vs-s' || p == 'vs-c') mask |= cVs;
      if (p == 'adj-i' || p == 'adj-ix') mask |= cAdjI;
    }
    return mask;
  }

  static bool matchesDictionaryPos(int candidateConditions, String dictPosTags) {
    if (candidateConditions == 0) return true;
    final dictMask = posMaskFromTags(dictPosTags);
    // If dictionary has no standard POS tags (e.g., custom/monolingual dict), allow match
    if (dictMask == 0) return true;
    return (candidateConditions & dictMask) != 0;
  }

  /// Converts Katakana characters (ァ-ヶ) to Hiragana (ぁ-ゖ) for lookup fallback.
  static String katakanaToHiragana(String input) {
    final sb = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0x30A1 && rune <= 0x30F6) {
        sb.writeCharCode(rune - 0x60);
      } else {
        sb.writeCharCode(rune);
      }
    }
    return sb.toString();
  }

  static List<DeinflectionCandidate> deinflect(String source) {
    final results = <String, DeinflectionCandidate>{};
    final queue = <DeinflectionCandidate>[];

    void enqueue(DeinflectionCandidate c) {
      if (c.term.isEmpty) return;
      final key = '${c.term}#${c.conditions}';
      if (!results.containsKey(key)) {
        results[key] = c;
        queue.add(c);
      }
    }

    enqueue(DeinflectionCandidate(term: source, conditions: 0, reasons: const []));
    final hira = katakanaToHiragana(source);
    if (hira != source) {
      enqueue(
        DeinflectionCandidate(
          term: hira,
          conditions: 0,
          reasons: const ['katakana'],
        ),
      );
    }

    int idx = 0;
    while (idx < queue.length && queue.length < 256) {
      final current = queue[idx++];
      if (current.reasons.length >= 6) continue;

      for (final rule in _rules) {
        if (current.conditions != 0 &&
            (current.conditions & rule.conditionsIn) == 0) {
          continue;
        }
        if (!current.term.endsWith(rule.inflected)) continue;
        final stemLen = current.term.length - rule.inflected.length;
        if (stemLen + rule.deinflected.length == 0) continue;
        // Require non-empty stem unless irregular kuru/suru/ii whole-word transform
        if (stemLen == 0 &&
            (rule.conditionsOut & (cVk | cVs | cAdjI)) == 0) {
          continue;
        }

        final nextTerm =
            current.term.substring(0, stemLen) + rule.deinflected;
        final nextReasons = <String>[...current.reasons, rule.reason];
        enqueue(
          DeinflectionCandidate(
            term: nextTerm,
            conditions: rule.conditionsOut,
            reasons: nextReasons,
          ),
        );
      }
    }

    // Filter out intermediate-only states like cTe that don't correspond to dictionary lemmas
    return results.values
        .where((c) => c.conditions != cTe)
        .toList(growable: false);
  }

  static const List<_Rule> _rules = [
    // --- Colloquial / Auxiliary contractions -> V1 / AdjI / Te ---
    _Rule('ちゃう', 'て', cV5, cTe, '-ちゃう'),
    _Rule('ちゃった', 'て', 0, cTe, '-ちゃった'),
    _Rule('ちゃって', 'て', cTe, cTe, '-ちゃって'),
    _Rule('じゃう', 'で', cV5, cTe, '-じゃう'),
    _Rule('じゃった', 'で', 0, cTe, '-じゃった'),
    _Rule('じゃって', 'で', cTe, cTe, '-じゃって'),
    _Rule('てる', 'て', cV1, cTe, '-てる'),
    _Rule('てた', 'て', 0, cTe, '-てた'),
    _Rule('でる', 'で', cV1, cTe, '-でる'),
    _Rule('でた', 'で', 0, cTe, '-でた'),
    _Rule('ている', 'て', cV1, cTe, '-ている'),
    _Rule('ていた', 'て', 0, cTe, '-ていた'),
    _Rule('でいる', 'で', cV1, cTe, '-でいる'),
    _Rule('でいた', 'で', 0, cTe, '-でいた'),
    _Rule('ておく', 'て', cV5, cTe, '-ておく'),
    _Rule('とく', 'て', cV5, cTe, '-とく'),
    _Rule('といた', 'て', 0, cTe, '-といた'),
    _Rule('どく', 'で', cV5, cTe, '-どく'),
    _Rule('てしまう', 'て', cV5, cTe, '-てしまう'),
    _Rule('でしまう', 'で', cV5, cTe, '-でしまう'),
    _Rule('てみる', 'て', cV1, cTe, '-てみる'),
    _Rule('でみる', 'で', cV1, cTe, '-でみる'),
    _Rule('ていく', 'て', cV5, cTe, '-ていく'),
    _Rule('てく', 'て', cV5, cTe, '-てく'),
    _Rule('てくる', 'て', cVk, cTe, '-てくる'),
    _Rule('でくる', 'で', cVk, cTe, '-でくる'),
    _Rule('てあげる', 'て', cV1, cTe, '-てあげる'),
    _Rule('てくれる', 'て', cV1, cTe, '-てくれる'),
    _Rule('てもらう', 'て', cV5, cTe, '-てもらう'),

    // --- Polite (-masu) ---
    _Rule('ませんでした', 'ます', 0, 0, 'polite past negative'),
    _Rule('ません', 'ます', 0, 0, 'polite negative'),
    _Rule('ました', 'ます', 0, 0, 'polite past'),
    _Rule('ましょう', 'ます', 0, 0, 'polite volitional'),
    _Rule('まして', 'ます', cTe, 0, 'polite -te'),
    _Rule('ます', 'る', 0, cV1, 'polite'),
    _Rule('います', 'う', 0, cV5, 'polite'),
    _Rule('きます', 'く', 0, cV5, 'polite'),
    _Rule('ぎます', 'ぐ', 0, cV5, 'polite'),
    _Rule('します', 'す', 0, cV5, 'polite'),
    _Rule('ちます', 'つ', 0, cV5, 'polite'),
    _Rule('にます', 'ぬ', 0, cV5, 'polite'),
    _Rule('びます', 'ぶ', 0, cV5, 'polite'),
    _Rule('みます', 'む', 0, cV5, 'polite'),
    _Rule('ります', 'る', 0, cV5, 'polite'),
    _Rule('きます', 'くる', 0, cVk, 'polite'),
    _Rule('来ます', '来る', 0, cVk, 'polite'),
    _Rule('します', 'する', 0, cVs, 'polite'),

    // --- Past (-ta / -da) ---
    _Rule('かった', 'い', 0, cAdjI, 'past'),
    _Rule('よかった', 'いい', 0, cAdjI, 'past'),
    _Rule('た', 'る', 0, cV1, 'past'),
    _Rule('いた', 'く', 0, cV5, 'past'),
    _Rule('いだ', 'ぐ', 0, cV5, 'past'),
    _Rule('した', 'す', 0, cV5, 'past'),
    _Rule('った', 'う', 0, cV5, 'past'),
    _Rule('った', 'つ', 0, cV5, 'past'),
    _Rule('った', 'る', 0, cV5, 'past'),
    _Rule('んだ', 'ぬ', 0, cV5, 'past'),
    _Rule('んだ', 'ぶ', 0, cV5, 'past'),
    _Rule('んだ', 'む', 0, cV5, 'past'),
    _Rule('いった', 'いく', 0, cV5, 'past'),
    _Rule('行った', '行く', 0, cV5, 'past'),
    _Rule('きた', 'くる', 0, cVk, 'past'),
    _Rule('来た', '来る', 0, cVk, 'past'),
    _Rule('した', 'する', 0, cVs, 'past'),

    // --- Te-form (-te / -de) ---
    _Rule('くて', 'い', cTe, cAdjI, '-te'),
    _Rule('よくて', 'いい', cTe, cAdjI, '-te'),
    _Rule('て', 'る', cTe, cV1, '-te'),
    _Rule('いて', 'く', cTe, cV5, '-te'),
    _Rule('いで', 'ぐ', cTe, cV5, '-te'),
    _Rule('して', 'す', cTe, cV5, '-te'),
    _Rule('って', 'う', cTe, cV5, '-te'),
    _Rule('って', 'つ', cTe, cV5, '-te'),
    _Rule('って', 'る', cTe, cV5, '-te'),
    _Rule('んで', 'ぬ', cTe, cV5, '-te'),
    _Rule('んで', 'ぶ', cTe, cV5, '-te'),
    _Rule('んで', 'む', cTe, cV5, '-te'),
    _Rule('いって', 'いく', cTe, cV5, '-te'),
    _Rule('行って', '行く', cTe, cV5, '-te'),
    _Rule('きて', 'くる', cTe, cVk, '-te'),
    _Rule('来て', '来る', cTe, cVk, '-te'),
    _Rule('して', 'する', cTe, cVs, '-te'),

    // --- Negative (-nai / -nu / -zu / colloquial -nee) ---
    _Rule('ねえ', 'ない', 0, cAdjI, 'colloquial'),
    _Rule('ねぇ', 'ない', 0, cAdjI, 'colloquial'),
    _Rule('ず', 'ない', 0, cAdjI, '-zu'),
    _Rule('ずに', 'ない', 0, cAdjI, '-zuni'),
    _Rule('ぬ', 'ない', 0, cAdjI, 'archaic negative'),
    _Rule('ん', 'ない', 0, cAdjI, 'contracted negative'),
    _Rule('くない', 'い', cAdjI, cAdjI, 'negative'),
    _Rule('よくない', 'いい', cAdjI, cAdjI, 'negative'),
    _Rule('ない', 'る', cAdjI, cV1, 'negative'),
    _Rule('わない', 'う', cAdjI, cV5, 'negative'),
    _Rule('かない', 'く', cAdjI, cV5, 'negative'),
    _Rule('がない', 'ぐ', cAdjI, cV5, 'negative'),
    _Rule('さない', 'す', cAdjI, cV5, 'negative'),
    _Rule('たない', 'つ', cAdjI, cV5, 'negative'),
    _Rule('なない', 'ぬ', cAdjI, cV5, 'negative'),
    _Rule('ばない', 'ぶ', cAdjI, cV5, 'negative'),
    _Rule('まない', 'む', cAdjI, cV5, 'negative'),
    _Rule('らない', 'る', cAdjI, cV5, 'negative'),
    _Rule('こない', 'くる', cAdjI, cVk, 'negative'),
    _Rule('来ない', '来る', cAdjI, cVk, 'negative'),
    _Rule('しない', 'する', cAdjI, cVs, 'negative'),

    // --- Potential & Passive ---
    _Rule('られる', 'る', cV1, cV1, 'potential/passive'),
    _Rule('れる', 'る', cV1, cV1, 'potential (ra-nuki)'),
    _Rule('こられる', 'くる', cV1, cVk, 'potential/passive'),
    _Rule('来られる', '来る', cV1, cVk, 'potential/passive'),
    _Rule('これる', 'くる', cV1, cVk, 'potential (ra-nuki)'),
    _Rule('来れる', '来る', cV1, cVk, 'potential (ra-nuki)'),
    _Rule('できる', 'する', cV1, cVs, 'potential'),
    _Rule('される', 'する', cV1, cVs, 'passive'),
    // Godan Potential (-eru -> -u)
    _Rule('える', 'う', cV1, cV5, 'potential'),
    _Rule('ける', 'く', cV1, cV5, 'potential'),
    _Rule('げる', 'ぐ', cV1, cV5, 'potential'),
    _Rule('せる', 'す', cV1, cV5, 'potential'),
    _Rule('てる', 'つ', cV1, cV5, 'potential'),
    _Rule('ねる', 'ぬ', cV1, cV5, 'potential'),
    _Rule('べる', 'ぶ', cV1, cV5, 'potential'),
    _Rule('める', 'む', cV1, cV5, 'potential'),
    _Rule('れる', 'る', cV1, cV5, 'potential'),
    // Godan Passive (-areru -> -u)
    _Rule('われる', 'う', cV1, cV5, 'passive'),
    _Rule('かれる', 'く', cV1, cV5, 'passive'),
    _Rule('がれる', 'ぐ', cV1, cV5, 'passive'),
    _Rule('される', 'す', cV1, cV5, 'passive'),
    _Rule('たれる', 'つ', cV1, cV5, 'passive'),
    _Rule('なれる', 'ぬ', cV1, cV5, 'passive'),
    _Rule('ばれる', 'ぶ', cV1, cV5, 'passive'),
    _Rule('まれる', 'む', cV1, cV5, 'passive'),
    _Rule('られる', 'る', cV1, cV5, 'passive'),

    // --- Causative & Causative-Passive ---
    _Rule('させられる', 'る', cV1, cV1, 'causative-passive'),
    _Rule('させる', 'る', cV1, cV1, 'causative'),
    _Rule('こさせる', 'くる', cV1, cVk, 'causative'),
    _Rule('来させる', '来る', cV1, cVk, 'causative'),
    _Rule('こさせられる', 'くる', cV1, cVk, 'causative-passive'),
    _Rule('来させられる', '来る', cV1, cVk, 'causative-passive'),
    _Rule('させる', 'する', cV1, cVs, 'causative'),
    _Rule('させられる', 'する', cV1, cVs, 'causative-passive'),
    _Rule('わせる', 'う', cV1, cV5, 'causative'),
    _Rule('かせる', 'く', cV1, cV5, 'causative'),
    _Rule('がせる', 'ぐ', cV1, cV5, 'causative'),
    _Rule('させる', 'す', cV1, cV5, 'causative'),
    _Rule('たせる', 'つ', cV1, cV5, 'causative'),
    _Rule('なせる', 'ぬ', cV1, cV5, 'causative'),
    _Rule('ばせる', 'ぶ', cV1, cV5, 'causative'),
    _Rule('ませる', 'む', cV1, cV5, 'causative'),
    _Rule('らせる', 'る', cV1, cV5, 'causative'),
    // Shortened Godan causative-passive (-sareru)
    _Rule('わされる', 'う', cV1, cV5, 'causative-passive'),
    _Rule('かされる', 'く', cV1, cV5, 'causative-passive'),
    _Rule('がされる', 'ぐ', cV1, cV5, 'causative-passive'),
    _Rule('たされる', 'つ', cV1, cV5, 'causative-passive'),
    _Rule('なされる', 'ぬ', cV1, cV5, 'causative-passive'),
    _Rule('ばされる', 'ぶ', cV1, cV5, 'causative-passive'),
    _Rule('まされる', 'む', cV1, cV5, 'causative-passive'),
    _Rule('らされる', 'る', cV1, cV5, 'causative-passive'),

    // --- Desiderative (-tai) ---
    _Rule('たい', 'る', cAdjI, cV1, '-たい'),
    _Rule('いたい', 'う', cAdjI, cV5, '-たい'),
    _Rule('きたい', 'く', cAdjI, cV5, '-たい'),
    _Rule('ぎたい', 'ぐ', cAdjI, cV5, '-たい'),
    _Rule('したい', 'す', cAdjI, cV5, '-たい'),
    _Rule('ちたい', 'つ', cAdjI, cV5, '-たい'),
    _Rule('にたい', 'ぬ', cAdjI, cV5, '-たい'),
    _Rule('びたい', 'ぶ', cAdjI, cV5, '-たい'),
    _Rule('みたい', 'む', cAdjI, cV5, '-たい'),
    _Rule('りたい', 'る', cAdjI, cV5, '-たい'),
    _Rule('きたい', 'くる', cAdjI, cVk, '-たい'),
    _Rule('来たい', '来る', cAdjI, cVk, '-たい'),
    _Rule('したい', 'する', cAdjI, cVs, '-たい'),

    // --- Volitional (-you / -ou) ---
    _Rule('よう', 'る', 0, cV1, 'volitional'),
    _Rule('おう', 'う', 0, cV5, 'volitional'),
    _Rule('こう', 'く', 0, cV5, 'volitional'),
    _Rule('ごう', 'ぐ', 0, cV5, 'volitional'),
    _Rule('そう', 'す', 0, cV5, 'volitional'),
    _Rule('とう', 'つ', 0, cV5, 'volitional'),
    _Rule('のう', 'ぬ', 0, cV5, 'volitional'),
    _Rule('ぼう', 'ぶ', 0, cV5, 'volitional'),
    _Rule('もう', 'む', 0, cV5, 'volitional'),
    _Rule('ろう', 'る', 0, cV5, 'volitional'),
    _Rule('こよう', 'くる', 0, cVk, 'volitional'),
    _Rule('来よう', '来る', 0, cVk, 'volitional'),
    _Rule('しよう', 'する', 0, cVs, 'volitional'),

    // --- Conditional (-ba / -tara) ---
    _Rule('ければ', 'い', 0, cAdjI, 'conditional'),
    _Rule('よければ', 'いい', 0, cAdjI, 'conditional'),
    _Rule('れば', 'る', 0, cV1, 'conditional'),
    _Rule('えば', 'う', 0, cV5, 'conditional'),
    _Rule('けば', 'く', 0, cV5, 'conditional'),
    _Rule('げば', 'ぐ', 0, cV5, 'conditional'),
    _Rule('せば', 'す', 0, cV5, 'conditional'),
    _Rule('てば', 'つ', 0, cV5, 'conditional'),
    _Rule('ねば', 'ぬ', 0, cV5, 'conditional'),
    _Rule('べば', 'ぶ', 0, cV5, 'conditional'),
    _Rule('めば', 'む', 0, cV5, 'conditional'),
    _Rule('れば', 'る', 0, cV5, 'conditional'),
    _Rule('くれば', 'くる', 0, cVk, 'conditional'),
    _Rule('来れば', '来る', 0, cVk, 'conditional'),
    _Rule('すれば', 'する', 0, cVs, 'conditional'),
    _Rule('たら', 'た', 0, 0, 'conditional -tara'),
    _Rule('だら', 'だ', 0, 0, 'conditional -dara'),

    // --- Imperative & Stems (-ro / -e / -ku / -sa / -sugiru) ---
    _Rule('ろ', 'る', 0, cV1, 'imperative'),
    _Rule('よ', 'る', 0, cV1, 'imperative'),
    _Rule('え', 'う', 0, cV5, 'imperative'),
    _Rule('け', 'く', 0, cV5, 'imperative'),
    _Rule('げ', 'ぐ', 0, cV5, 'imperative'),
    _Rule('せ', 'す', 0, cV5, 'imperative'),
    _Rule('て', 'つ', 0, cV5, 'imperative'),
    _Rule('ね', 'ぬ', 0, cV5, 'imperative'),
    _Rule('べ', 'ぶ', 0, cV5, 'imperative'),
    _Rule('め', 'む', 0, cV5, 'imperative'),
    _Rule('れ', 'る', 0, cV5, 'imperative'),
    _Rule('こい', 'くる', 0, cVk, 'imperative'),
    _Rule('来い', '来る', 0, cVk, 'imperative'),
    _Rule('しろ', 'する', 0, cVs, 'imperative'),
    _Rule('せよ', 'する', 0, cVs, 'imperative'),

    // Adverbial / -sugiru / -sou / noun-sa
    _Rule('く', 'い', 0, cAdjI, 'adverbial'),
    _Rule('よく', 'いい', 0, cAdjI, 'adverbial'),
    _Rule('さ', 'い', 0, cAdjI, '-sa'),
    _Rule('そう', 'い', 0, cAdjI, '-sou'),
    _Rule('すぎる', 'い', cV1, cAdjI, '-すぎる'),
    _Rule('すぎる', 'る', cV1, cV1, '-すぎる'),
    _Rule('いすぎる', 'う', cV1, cV5, '-すぎる'),
    _Rule('きすぎる', 'く', cV1, cV5, '-すぎる'),
    _Rule('ぎすぎる', 'ぐ', cV1, cV5, '-すぎる'),
    _Rule('しすぎる', 'す', cV1, cV5, '-すぎる'),
    _Rule('ちすぎる', 'つ', cV1, cV5, '-すぎる'),
    _Rule('にすぎる', 'ぬ', cV1, cV5, '-すぎる'),
    _Rule('びすぎる', 'ぶ', cV1, cV5, '-すぎる'),
    _Rule('みすぎる', 'む', cV1, cV5, '-すぎる'),
    _Rule('りすぎる', 'る', cV1, cV5, '-すぎる'),
  ];
}
