class InstalledDictionary {
  final int id;
  final String title;
  final String revision;
  final int priority;
  final bool enabled;
  final int termCount;
  final int metaCount;
  final int kanjiCount;
  final DateTime importedAt;

  const InstalledDictionary({
    required this.id,
    required this.title,
    required this.revision,
    required this.priority,
    required this.enabled,
    required this.termCount,
    required this.metaCount,
    required this.kanjiCount,
    required this.importedAt,
  });

  factory InstalledDictionary.fromRow(Map<String, Object?> row) {
    return InstalledDictionary(
      id: row['id'] as int,
      title: row['title'] as String,
      revision: (row['revision'] as String?) ?? '',
      priority: (row['priority'] as int?) ?? 0,
      enabled: ((row['enabled'] as int?) ?? 1) == 1,
      termCount: (row['term_count'] as int?) ?? 0,
      metaCount: (row['meta_count'] as int?) ?? 0,
      kanjiCount: (row['kanji_count'] as int?) ?? 0,
      importedAt: DateTime.fromMillisecondsSinceEpoch(
        (row['imported_at'] as int?) ?? 0,
      ),
    );
  }
}

class FrequencyBadge {
  final String dictionaryTitle;
  final String displayValue;
  final int? numericValue;

  const FrequencyBadge({
    required this.dictionaryTitle,
    required this.displayValue,
    this.numericValue,
  });
}

class PitchAccentPattern {
  final String dictionaryTitle;
  final String reading;
  final int downstepPosition; // 0 = heiban, 1 = atamadaka, >=2 = nakadaka/odaka

  const PitchAccentPattern({
    required this.dictionaryTitle,
    required this.reading,
    required this.downstepPosition,
  });
}

class DictionaryDefinitionSense {
  final String dictionaryTitle;
  final int dictionaryPriority;
  final List<String> tags;
  final List<dynamic> rawGlossaryItems; // Strings or structured-content maps

  const DictionaryDefinitionSense({
    required this.dictionaryTitle,
    required this.dictionaryPriority,
    required this.tags,
    required this.rawGlossaryItems,
  });
}

class YomitanTermResult {
  final String expression;
  final String reading;
  final String matchedSurface;
  final int matchedLength; // Length in clean subtitle text characters
  final List<String> deinflectionReasons;
  final List<String> termTags;
  final int maxScore;
  final List<FrequencyBadge> frequencies;
  final List<PitchAccentPattern> pitches;
  final List<DictionaryDefinitionSense> senses;

  const YomitanTermResult({
    required this.expression,
    required this.reading,
    required this.matchedSurface,
    required this.matchedLength,
    required this.deinflectionReasons,
    required this.termTags,
    required this.maxScore,
    required this.frequencies,
    required this.pitches,
    required this.senses,
  });

  String get plainSummary {
    final buf = <String>[];
    for (final sense in senses) {
      for (final item in sense.rawGlossaryItems) {
        final extracted = _extractPlainText(item).trim();
        if (extracted.isNotEmpty) {
          buf.add(extracted);
          if (buf.length >= 3) break;
        }
      }
      if (buf.length >= 3) break;
    }
    return buf.join('; ');
  }

  static String _extractPlainText(dynamic node) {
    if (node == null) return '';
    if (node is String) return node;
    if (node is List) {
      return node.map(_extractPlainText).where((s) => s.isNotEmpty).join(' ');
    }
    if (node is Map) {
      if (node['type'] == 'text' && node['text'] is String) {
        return node['text'] as String;
      }
      if (node.containsKey('content')) {
        return _extractPlainText(node['content']);
      }
    }
    return '';
  }
}

class KanjiDetailResult {
  final String character;
  final List<String> onyomi;
  final List<String> kunyomi;
  final List<String> meanings;
  final Map<String, String> stats;
  final String dictionaryTitle;

  const KanjiDetailResult({
    required this.character,
    required this.onyomi,
    required this.kunyomi,
    required this.meanings,
    required this.stats,
    required this.dictionaryTitle,
  });
}

class SavedWordEntry {
  final int id;
  final String expression;
  final String reading;
  final String glossarySummary;
  final String sentence;
  final String seriesTitle;
  final String episodeTitle;
  final int timestampMs;
  final DateTime createdAt;

  const SavedWordEntry({
    required this.id,
    required this.expression,
    required this.reading,
    required this.glossarySummary,
    required this.sentence,
    required this.seriesTitle,
    required this.episodeTitle,
    required this.timestampMs,
    required this.createdAt,
  });

  factory SavedWordEntry.fromRow(Map<String, Object?> row) {
    return SavedWordEntry(
      id: row['id'] as int,
      expression: row['expression'] as String,
      reading: row['reading'] as String,
      glossarySummary: row['glossary_summary'] as String,
      sentence: (row['sentence'] as String?) ?? '',
      seriesTitle: (row['series_title'] as String?) ?? '',
      episodeTitle: (row['episode_title'] as String?) ?? '',
      timestampMs: (row['timestamp_ms'] as int?) ?? 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as int?) ?? 0,
      ),
    );
  }
}
