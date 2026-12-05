import 'dart:convert';
import 'dart:math' as math;
import '../../core/db/app_database.dart';
import 'deinflector.dart';
import 'dictionary_models.dart';

class YomitanLookupService {
  /// Performs a true Yomitan-style longest-prefix + deinflection lookup starting
  /// at [charIndex] inside [cleanSentence].
  ///
  /// Returns results sorted by:
  /// 1. Longest matched substring length in the subtitle sentence
  /// 2. Fewest deinflection hops (exact match before conjugated match)
  /// 3. Highest dictionary popularity score
  static Future<List<YomitanTermResult>> lookupAtPosition(
    String cleanSentence,
    int charIndex, {
    int maxScanLength = 18,
  }) async {
    if (cleanSentence.isEmpty ||
        charIndex < 0 ||
        charIndex >= cleanSentence.length) {
      return const [];
    }

    final db = await AppDatabase.instance();
    final dictRows = await db.query(
      'dictionaries',
      where: 'enabled = 1',
      orderBy: 'priority ASC, id ASC',
    );
    if (dictRows.isEmpty) return const [];

    final dictById = <int, InstalledDictionary>{
      for (final r in dictRows)
        (r['id'] as int): InstalledDictionary.fromRow(r),
    };

    final remaining = cleanSentence.substring(charIndex);
    // Stop scanning across linebreaks or hard Japanese sentence punctuation
    final punctMatch =
        RegExp(r'[\n\r。！？!?「」『』（）()\[\]［］\s]').firstMatch(remaining);
    final scanWindow = punctMatch != null && punctMatch.start > 0
        ? remaining.substring(0, math.min(maxScanLength, punctMatch.start))
        : remaining.substring(0, math.min(maxScanLength, remaining.length));

    if (scanWindow.isEmpty) return const [];

    // Collect all candidate lemmas across substrings from longest -> 1 char
    final candidateMap = <String, List<_SubstringCandidate>>{};
    for (int len = scanWindow.length; len >= 1; len--) {
      final surface = scanWindow.substring(0, len);
      final deinflected = JapaneseDeinflector.deinflect(surface);
      for (final c in deinflected) {
        candidateMap.putIfAbsent(c.term, () => []).add(
              _SubstringCandidate(
                surface: surface,
                surfaceLength: len,
                conditions: c.conditions,
                reasons: c.reasons,
              ),
            );
      }
    }

    if (candidateMap.isEmpty) return const [];

    final allTerms = candidateMap.keys.toList();
    final placeholders = List.filled(allTerms.length, '?').join(',');
    final enabledIds = dictById.keys.toList();
    final dictPlaceholders = List.filled(enabledIds.length, '?').join(',');

    final rawMatches = await db.rawQuery(
      'SELECT dict_id, expression, reading, def_tags, rules, score, glossary_json, term_tags '
      'FROM dict_terms '
      'WHERE dict_id IN ($dictPlaceholders) '
      'AND (expression IN ($placeholders) OR reading IN ($placeholders))',
      [...enabledIds, ...allTerms, ...allTerms],
    );

    if (rawMatches.isEmpty) return const [];

    // Group valid POS-checked entries by (expression, reading)
    final grouped = <String, _GroupedTermAccumulator>{};

    for (final row in rawMatches) {
      final dictId = row['dict_id'] as int;
      final dict = dictById[dictId];
      if (dict == null) continue;

      final expr = row['expression'] as String;
      final reading = row['reading'] as String;
      final defTags = (row['def_tags'] as String?) ?? '';
      final rules = (row['rules'] as String?) ?? '';
      final score = (row['score'] as int?) ?? 0;
      final termTags = (row['term_tags'] as String?) ?? '';
      final combinedPos = '$rules $defTags'.trim();

      // Match against candidates for either expression or reading (when expression is kana-matched)
      final matchingCands = <_SubstringCandidate>[
        ...?candidateMap[expr],
        if (reading != expr) ...?candidateMap[reading],
      ];

      _SubstringCandidate? bestCand;
      for (final cand in matchingCands) {
        // If word contains kanji in dictionary expression, require kana-only candidate
        // or exact expression match so homophones don't misfire wildly when kanji differs
        if (cand.surface != expr && _containsKanji(cand.surface) && !_sharesLeadingKanji(cand.surface, expr)) {
          continue;
        }
        if (!JapaneseDeinflector.matchesDictionaryPos(
          cand.conditions,
          combinedPos,
        )) {
          continue;
        }
        if (bestCand == null ||
            cand.surfaceLength > bestCand.surfaceLength ||
            (cand.surfaceLength == bestCand.surfaceLength &&
                cand.reasons.length < bestCand.reasons.length)) {
          bestCand = cand;
        }
      }

      if (bestCand == null) continue;

      final key = '$expr|$reading';
      final acc = grouped.putIfAbsent(
        key,
        () => _GroupedTermAccumulator(
          expression: expr,
          reading: reading,
          matchedSurface: bestCand!.surface,
          matchedLength: bestCand.surfaceLength,
          reasons: bestCand.reasons,
        ),
      );

      if (bestCand.surfaceLength > acc.matchedLength ||
          (bestCand.surfaceLength == acc.matchedLength &&
              bestCand.reasons.length < acc.reasons.length)) {
        acc.matchedSurface = bestCand.surface;
        acc.matchedLength = bestCand.surfaceLength;
        acc.reasons = bestCand.reasons;
      }

      if (score > acc.maxScore) acc.maxScore = score;
      for (final t in termTags.split(RegExp(r'\s+'))) {
        if (t.isNotEmpty) acc.termTags.add(t);
      }

      List<dynamic> glossaryItems = const [];
      try {
        final parsed = jsonDecode(row['glossary_json'] as String);
        if (parsed is List) glossaryItems = parsed;
      } catch (_) {}

      acc.senses.add(
        DictionaryDefinitionSense(
          dictionaryTitle: dict.title,
          dictionaryPriority: dict.priority,
          tags: defTags
              .split(RegExp(r'\s+'))
              .where((s) => s.isNotEmpty)
              .toList(),
          rawGlossaryItems: glossaryItems,
        ),
      );
    }

    if (grouped.isEmpty) return const [];

    // Fetch frequency & pitch accent metadata for matched expressions
    final matchedExprs =
        grouped.values.map((g) => g.expression).toSet().toList();
    final metaPlaceholders = List.filled(matchedExprs.length, '?').join(',');
    final metaRows = await db.rawQuery(
      'SELECT dict_id, expression, mode, reading, data_json '
      'FROM dict_meta '
      'WHERE dict_id IN ($dictPlaceholders) AND expression IN ($metaPlaceholders)',
      [...enabledIds, ...matchedExprs],
    );

    final metaByExpr = <String, List<Map<String, Object?>>>{};
    for (final m in metaRows) {
      final e = m['expression'] as String;
      metaByExpr.putIfAbsent(e, () => []).add(m);
    }

    final results = <YomitanTermResult>[];
    for (final acc in grouped.values) {
      acc.senses.sort(
        (a, b) => a.dictionaryPriority.compareTo(b.dictionaryPriority),
      );
      final freqs = <FrequencyBadge>[];
      final pitches = <PitchAccentPattern>[];

      for (final m in metaByExpr[acc.expression] ?? const []) {
        final dict = dictById[m['dict_id'] as int];
        if (dict == null) continue;
        final mode = m['mode'] as String;
        final metaReading = (m['reading'] as String?) ?? '';
        if (metaReading.isNotEmpty &&
            metaReading != acc.reading &&
            acc.reading != acc.expression) {
          continue;
        }
        try {
          final data = jsonDecode(m['data_json'] as String);
          if (mode == 'freq') {
            final badge = _parseFrequency(dict.title, data);
            if (badge != null) freqs.add(badge);
          } else if (mode == 'pitch') {
            pitches.addAll(_parsePitches(dict.title, acc.reading, data));
          }
        } catch (_) {}
      }

      results.add(
        YomitanTermResult(
          expression: acc.expression,
          reading: acc.reading,
          matchedSurface: acc.matchedSurface,
          matchedLength: acc.matchedLength,
          deinflectionReasons: acc.reasons,
          termTags: acc.termTags.toList(),
          maxScore: acc.maxScore,
          frequencies: freqs,
          pitches: pitches,
          senses: acc.senses,
        ),
      );
    }

    results.sort((a, b) {
      final lenCmp = b.matchedLength.compareTo(a.matchedLength);
      if (lenCmp != 0) return lenCmp;
      // Prefer exact surface match before homophones
      final aExact = a.expression == a.matchedSurface ? 1 : 0;
      final bExact = b.expression == b.matchedSurface ? 1 : 0;
      if (bExact != aExact) return bExact.compareTo(aExact);
      final reasonCmp =
          a.deinflectionReasons.length.compareTo(b.deinflectionReasons.length);
      if (reasonCmp != 0) return reasonCmp;
      return b.maxScore.compareTo(a.maxScore);
    });

    return results.take(25).toList();
  }

  /// Looks up a single kanji character across enabled `kanji_bank` dictionaries.
  static Future<KanjiDetailResult?> lookupKanji(String character) async {
    if (character.isEmpty) return null;
    final ch = String.fromCharCode(character.runes.first);
    final db = await AppDatabase.instance();
    final rows = await db.rawQuery(
      'SELECT k.*, d.title AS dict_title '
      'FROM dict_kanji k '
      'JOIN dictionaries d ON d.id = k.dict_id '
      'WHERE d.enabled = 1 AND k.character = ? '
      'ORDER BY d.priority ASC, d.id ASC LIMIT 1',
      [ch],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;

    List<String> meanings = const [];
    Map<String, String> stats = const {};
    try {
      final m = jsonDecode(row['meanings_json'] as String);
      if (m is List) meanings = m.map((e) => e.toString()).toList();
    } catch (_) {}
    try {
      final s = jsonDecode(row['stats_json'] as String);
      if (s is Map) {
        stats = s.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}

    return KanjiDetailResult(
      character: ch,
      onyomi: (row['onyomi'] as String)
          .split(RegExp(r'\s+'))
          .where((s) => s.isNotEmpty)
          .toList(),
      kunyomi: (row['kunyomi'] as String)
          .split(RegExp(r'\s+'))
          .where((s) => s.isNotEmpty)
          .toList(),
      meanings: meanings,
      stats: stats,
      dictionaryTitle: row['dict_title'] as String,
    );
  }

  static bool isKanjiRune(int rune) {
    return (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0x3400 && rune <= 0x4DBF) ||
        rune == 0x3005;
  }

  static bool _containsKanji(String s) => s.runes.any(isKanjiRune);

  static bool _sharesLeadingKanji(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    return a.runes.first == b.runes.first;
  }

  static FrequencyBadge? _parseFrequency(String dictTitle, dynamic data) {
    if (data is num) {
      return FrequencyBadge(
        dictionaryTitle: dictTitle,
        displayValue: data.toString(),
        numericValue: data.round(),
      );
    }
    if (data is String && data.isNotEmpty) {
      return FrequencyBadge(
        dictionaryTitle: dictTitle,
        displayValue: data,
        numericValue: int.tryParse(data),
      );
    }
    if (data is Map) {
      if (data.containsKey('frequency')) {
        return _parseFrequency(dictTitle, data['frequency']);
      }
      final disp = data['displayValue']?.toString() ?? data['value']?.toString();
      final numVal = data['value'] is num ? (data['value'] as num).round() : null;
      if (disp != null && disp.isNotEmpty) {
        return FrequencyBadge(
          dictionaryTitle: dictTitle,
          displayValue: disp,
          numericValue: numVal,
        );
      }
    }
    return null;
  }

  static List<PitchAccentPattern> _parsePitches(
    String dictTitle,
    String fallbackReading,
    dynamic data,
  ) {
    final out = <PitchAccentPattern>[];
    if (data is Map) {
      final reading = data['reading']?.toString() ?? fallbackReading;
      final pitches = data['pitches'];
      if (pitches is List) {
        for (final p in pitches) {
          if (p is Map && p['position'] is num) {
            out.add(
              PitchAccentPattern(
                dictionaryTitle: dictTitle,
                reading: reading,
                downstepPosition: (p['position'] as num).round(),
              ),
            );
          }
        }
      }
    }
    return out;
  }

  // --- Dictionary Management & Saved Words Helpers ---

  static Future<List<InstalledDictionary>> listDictionaries() async {
    final db = await AppDatabase.instance();
    final rows = await db.query('dictionaries', orderBy: 'priority ASC, id ASC');
    return rows.map(InstalledDictionary.fromRow).toList();
  }

  static Future<void> toggleDictionary(int id, bool enabled) async {
    final db = await AppDatabase.instance();
    await db.update(
      'dictionaries',
      {'enabled': enabled ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  static Future<void> deleteDictionary(int id) async {
    final db = await AppDatabase.instance();
    await db.delete('dictionaries', where: 'id = ?', whereArgs: [id]);
  }

  static Future<bool> isWordSaved(String expression, String reading) async {
    final db = await AppDatabase.instance();
    final rows = await db.query(
      'saved_words',
      columns: ['id'],
      where: 'expression = ? AND reading = ?',
      whereArgs: [expression, reading],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  static Future<bool> toggleSavedWord({
    required YomitanTermResult term,
    required String sentence,
    required String seriesTitle,
    required String episodeTitle,
    required int timestampMs,
  }) async {
    final db = await AppDatabase.instance();
    final existing = await db.query(
      'saved_words',
      columns: ['id'],
      where: 'expression = ? AND reading = ?',
      whereArgs: [term.expression, term.reading],
    );
    if (existing.isNotEmpty) {
      await db.delete(
        'saved_words',
        where: 'expression = ? AND reading = ?',
        whereArgs: [term.expression, term.reading],
      );
      return false;
    }
    await db.insert('saved_words', {
      'expression': term.expression,
      'reading': term.reading,
      'glossary_summary': term.plainSummary,
      'sentence': sentence,
      'series_title': seriesTitle,
      'episode_title': episodeTitle,
      'timestamp_ms': timestampMs,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
    return true;
  }

  static Future<List<SavedWordEntry>> listSavedWords() async {
    final db = await AppDatabase.instance();
    final rows = await db.query('saved_words', orderBy: 'created_at DESC');
    return rows.map(SavedWordEntry.fromRow).toList();
  }

  static Future<List<SavedWordEntry>> listSavedWordsSince(int sinceMs) async {
    final db = await AppDatabase.instance();
    final rows = await db.query(
      'saved_words',
      where: 'created_at >= ?',
      whereArgs: [sinceMs],
      orderBy: 'created_at ASC',
    );
    return rows.map(SavedWordEntry.fromRow).toList();
  }

  /// Upserts words synced from Kyomi Desktop, deduplicating on
  /// `(expression, reading, sentence)`. Returns count of newly inserted rows.
  static Future<int> upsertSyncedWords(
    List<Map<String, dynamic>> incomingWords,
  ) async {
    if (incomingWords.isEmpty) return 0;
    final db = await AppDatabase.instance();
    int inserted = 0;

    await db.transaction((txn) async {
      for (final item in incomingWords) {
        final expr = (item['expression']?.toString() ?? '').trim();
        if (expr.isEmpty) continue;
        final reading = (item['reading']?.toString() ?? '').trim();
        final sentence = (item['sentence']?.toString() ?? '').trim();
        final glossary = (item['glossarySummary'] ??
                    item['glossary_summary'] ??
                    item['meaning'] ??
                    '')
                .toString()
                .trim();
        final seriesTitle =
            (item['seriesTitle'] ?? item['series_title'] ?? '').toString().trim();
        final episodeTitle =
            (item['episodeTitle'] ?? item['episode_title'] ?? '').toString().trim();
        final timestampMs =
            (item['timestampMs'] ?? item['timestamp_ms'] as num?) is num
                ? ((item['timestampMs'] ?? item['timestamp_ms']) as num).toInt()
                : 0;
        final createdAt =
            (item['createdAt'] ?? item['created_at']) is num
                ? ((item['createdAt'] ?? item['created_at']) as num).toInt()
                : DateTime.now().millisecondsSinceEpoch;

        final existing = await txn.query(
          'saved_words',
          columns: ['id', 'glossary_summary'],
          where: 'expression = ? AND reading = ? AND sentence = ?',
          whereArgs: [expr, reading, sentence],
          limit: 1,
        );

        if (existing.isEmpty) {
          await txn.insert('saved_words', {
            'expression': expr,
            'reading': reading,
            'glossary_summary': glossary,
            'sentence': sentence,
            'series_title': seriesTitle,
            'episode_title': episodeTitle,
            'timestamp_ms': timestampMs,
            'created_at': createdAt,
          });
          inserted++;
        } else if (glossary.isNotEmpty &&
            ((existing.first['glossary_summary'] as String?) ?? '').isEmpty) {
          await txn.update(
            'saved_words',
            {'glossary_summary': glossary},
            where: 'id = ?',
            whereArgs: [existing.first['id']],
          );
        }
      }
    });

    return inserted;
  }

  static Future<void> deleteSavedWord(int id) async {
    final db = await AppDatabase.instance();
    await db.delete('saved_words', where: 'id = ?', whereArgs: [id]);
  }
}

class _SubstringCandidate {
  final String surface;
  final int surfaceLength;
  final int conditions;
  final List<String> reasons;

  const _SubstringCandidate({
    required this.surface,
    required this.surfaceLength,
    required this.conditions,
    required this.reasons,
  });
}

class _GroupedTermAccumulator {
  final String expression;
  final String reading;
  String matchedSurface;
  int matchedLength;
  List<String> reasons;
  int maxScore = 0;
  final Set<String> termTags = {};
  final List<DictionaryDefinitionSense> senses = [];

  _GroupedTermAccumulator({
    required this.expression,
    required this.reading,
    required this.matchedSurface,
    required this.matchedLength,
    required this.reasons,
  });
}
