import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import 'dictionary_models.dart';

typedef ImportProgressCallback = void Function(double progress, String status);

class YomitanImporter {
  /// Imports a standard Yomitan / Yomichan `.zip` dictionary from disk into SQLite.
  /// Streams bank files one by one so large dictionaries like Jitendex (~250MB unzipped)
  /// never spike iPad/iPhone RAM.
  static Future<InstalledDictionary> importZipFile(
    File zipFile, {
    ImportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0.02, 'Opening dictionary archive...');
    final inputStream = InputFileStream(zipFile.path);
    try {
      final archive = ZipDecoder().decodeBuffer(inputStream);

      ArchiveFile? indexEntry;
      final bankEntries = <ArchiveFile>[];

      for (final file in archive.files) {
        if (!file.isFile) continue;
        final name = file.name.split('/').last;
        if (name == 'index.json') {
          indexEntry = file;
        } else if (name.endsWith('.json') &&
            (name.startsWith('term_bank_') ||
                name.startsWith('term_meta_bank_') ||
                name.startsWith('kanji_bank_'))) {
          bankEntries.add(file);
        }
      }

      if (indexEntry == null) {
        throw const FormatException(
          'Invalid Yomitan dictionary: missing index.json inside ZIP.',
        );
      }

      final indexMap = _decodeJsonEntry(indexEntry) as Map<String, dynamic>;
      final title = (indexMap['title']?.toString() ?? 'Unknown Dictionary').trim();
      final revision = (indexMap['revision']?.toString() ?? '').trim();

      final db = await AppDatabase.instance();

      // Determine next priority order
      final maxPrioRows = await db.rawQuery(
        'SELECT COALESCE(MAX(priority), -1) AS max_p FROM dictionaries',
      );
      final nextPriority = ((maxPrioRows.first['max_p'] as int?) ?? -1) + 1;

      final dictId = await db.insert('dictionaries', {
        'title': title,
        'revision': revision,
        'priority': nextPriority,
        'enabled': 1,
        'term_count': 0,
        'meta_count': 0,
        'kanji_count': 0,
        'imported_at': DateTime.now().millisecondsSinceEpoch,
      });

      int termCount = 0;
      int metaCount = 0;
      int kanjiCount = 0;

      try {
        // Temporarily relax fsync for bulk speed
        await db.execute('PRAGMA synchronous = NORMAL');

        for (int i = 0; i < bankEntries.length; i++) {
          final entry = bankEntries[i];
          final shortName = entry.name.split('/').last;
          final pct = 0.05 + (0.88 * (i / (bankEntries.isEmpty ? 1 : bankEntries.length)));
          onProgress?.call(pct, 'Importing $title ($shortName)...');

          final decoded = _decodeJsonEntry(entry);
          if (decoded is! List) continue;

          if (shortName.startsWith('term_bank_')) {
            termCount += await _insertTermBank(db, dictId, decoded);
          } else if (shortName.startsWith('term_meta_bank_')) {
            metaCount += await _insertMetaBank(db, dictId, decoded);
          } else if (shortName.startsWith('kanji_bank_')) {
            kanjiCount += await _insertKanjiBank(db, dictId, decoded);
          }
          // Release decompressed buffer immediately so GC reclaims bank memory
          entry.clear();
        }

        onProgress?.call(0.95, 'Finalizing lookup indexes...');
        await AppDatabase.ensureLookupIndexes(db);

        await db.update(
          'dictionaries',
          {
            'term_count': termCount,
            'meta_count': metaCount,
            'kanji_count': kanjiCount,
          },
          where: 'id = ?',
          whereArgs: [dictId],
        );

        onProgress?.call(1.0, 'Imported $title!');
        final rows = await db.query(
          'dictionaries',
          where: 'id = ?',
          whereArgs: [dictId],
        );
        return InstalledDictionary.fromRow(rows.first);
      } catch (e) {
        // Clean up partial import on failure
        await db.delete('dictionaries', where: 'id = ?', whereArgs: [dictId]);
        rethrow;
      }
    } finally {
      await inputStream.close();
    }
  }

  static dynamic _decodeJsonEntry(ArchiveFile entry) {
    final content = entry.content;
    final bytes = content is List<int> ? content : <int>[];
    return jsonDecode(utf8.decode(bytes, allowMalformed: true));
  }

  static Future<int> _insertTermBank(
    Database db,
    int dictId,
    List<dynamic> rows,
  ) async {
    int inserted = 0;
    const int chunkSize = 1500;

    for (int offset = 0; offset < rows.length; offset += chunkSize) {
      final end = (offset + chunkSize < rows.length)
          ? offset + chunkSize
          : rows.length;

      await db.transaction((txn) async {
        final batch = txn.batch();
        for (int i = offset; i < end; i++) {
          final item = rows[i];
          if (item is! List || item.length < 6) continue;
          final expression = item[0]?.toString() ?? '';
          if (expression.isEmpty) continue;
          final reading = item[1]?.toString() ?? '';
          final defTags = item[2]?.toString() ?? '';
          final rules = item[3]?.toString() ?? '';
          final score = (item[4] is num) ? (item[4] as num).round() : 0;
          final glossaryJson = jsonEncode(item[5]);
          final termTags = item.length > 7 ? (item[7]?.toString() ?? '') : '';

          batch.rawInsert(
            'INSERT INTO dict_terms (dict_id, expression, reading, def_tags, rules, score, glossary_json, term_tags) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
            [
              dictId,
              expression,
              reading.isEmpty ? expression : reading,
              defTags,
              rules,
              score,
              glossaryJson,
              termTags,
            ],
          );
          inserted++;
        }
        await batch.commit(noResult: true);
      });
    }
    return inserted;
  }

  static Future<int> _insertMetaBank(
    Database db,
    int dictId,
    List<dynamic> rows,
  ) async {
    int inserted = 0;
    const int chunkSize = 2000;

    for (int offset = 0; offset < rows.length; offset += chunkSize) {
      final end = (offset + chunkSize < rows.length)
          ? offset + chunkSize
          : rows.length;

      await db.transaction((txn) async {
        final batch = txn.batch();
        for (int i = offset; i < end; i++) {
          final item = rows[i];
          if (item is! List || item.length < 3) continue;
          final expression = item[0]?.toString() ?? '';
          final mode = item[1]?.toString() ?? '';
          final data = item[2];
          if (expression.isEmpty || mode.isEmpty || data == null) continue;

          String reading = '';
          if (data is Map && data['reading'] != null) {
            reading = data['reading'].toString();
          }

          batch.rawInsert(
            'INSERT INTO dict_meta (dict_id, expression, mode, reading, data_json) '
            'VALUES (?, ?, ?, ?, ?)',
            [dictId, expression, mode, reading, jsonEncode(data)],
          );
          inserted++;
        }
        await batch.commit(noResult: true);
      });
    }
    return inserted;
  }

  static Future<int> _insertKanjiBank(
    Database db,
    int dictId,
    List<dynamic> rows,
  ) async {
    int inserted = 0;
    const int chunkSize = 1500;

    for (int offset = 0; offset < rows.length; offset += chunkSize) {
      final end = (offset + chunkSize < rows.length)
          ? offset + chunkSize
          : rows.length;

      await db.transaction((txn) async {
        final batch = txn.batch();
        for (int i = offset; i < end; i++) {
          final item = rows[i];
          if (item is! List || item.length < 5) continue;
          final character = item[0]?.toString() ?? '';
          if (character.isEmpty) continue;
          final onyomi = item[1]?.toString() ?? '';
          final kunyomi = item[2]?.toString() ?? '';
          final tags = item[3]?.toString() ?? '';
          final meaningsJson = jsonEncode(item[4] ?? const []);
          final statsJson =
              item.length > 5 && item[5] != null ? jsonEncode(item[5]) : '{}';

          batch.rawInsert(
            'INSERT INTO dict_kanji (dict_id, character, onyomi, kunyomi, tags, meanings_json, stats_json) '
            'VALUES (?, ?, ?, ?, ?, ?, ?)',
            [
              dictId,
              character,
              onyomi,
              kunyomi,
              tags,
              meaningsJson,
              statsJson,
            ],
          );
          inserted++;
        }
        await batch.commit(noResult: true);
      });
    }
    return inserted;
  }
}
