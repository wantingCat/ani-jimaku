import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class AppDatabase {
  static Database? _instance;
  static String? _overridePath;

  /// Allows unit tests to inject an isolated temporary or in-memory DB path.
  static void setTestDatabasePath(String? path) {
    _overridePath = path;
  }

  static Future<Database> instance() async {
    if (_instance != null && _instance!.isOpen) {
      return _instance!;
    }

    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final String dbPath;
    if (_overridePath != null) {
      dbPath = _overridePath!;
    } else {
      final docsDir = await getApplicationDocumentsDirectory();
      final dbDir = Directory(p.join(docsDir.path, 'kyomi_db'));
      if (!await dbDir.exists()) {
        await dbDir.create(recursive: true);
      }
      dbPath = p.join(dbDir.path, 'kyomi.sqlite');
    }

    _instance = await openDatabase(
      dbPath,
      version: 2,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA journal_mode = WAL');
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await _createSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createV2Tables(db);
        }
      },
    );
    return _instance!;
  }

  static Future<void> close() async {
    if (_instance != null) {
      await _instance!.close();
      _instance = null;
    }
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE dictionaries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        revision TEXT NOT NULL DEFAULT '',
        priority INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1,
        term_count INTEGER NOT NULL DEFAULT 0,
        meta_count INTEGER NOT NULL DEFAULT 0,
        kanji_count INTEGER NOT NULL DEFAULT 0,
        imported_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE dict_terms (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        dict_id INTEGER NOT NULL REFERENCES dictionaries(id) ON DELETE CASCADE,
        expression TEXT NOT NULL,
        reading TEXT NOT NULL,
        def_tags TEXT NOT NULL DEFAULT '',
        rules TEXT NOT NULL DEFAULT '',
        score INTEGER NOT NULL DEFAULT 0,
        glossary_json TEXT NOT NULL,
        term_tags TEXT NOT NULL DEFAULT ''
      )
    ''');

    await db.execute('''
      CREATE TABLE dict_meta (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        dict_id INTEGER NOT NULL REFERENCES dictionaries(id) ON DELETE CASCADE,
        expression TEXT NOT NULL,
        mode TEXT NOT NULL,
        reading TEXT NOT NULL DEFAULT '',
        data_json TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE dict_kanji (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        dict_id INTEGER NOT NULL REFERENCES dictionaries(id) ON DELETE CASCADE,
        character TEXT NOT NULL,
        onyomi TEXT NOT NULL DEFAULT '',
        kunyomi TEXT NOT NULL DEFAULT '',
        tags TEXT NOT NULL DEFAULT '',
        meanings_json TEXT NOT NULL,
        stats_json TEXT NOT NULL DEFAULT '{}'
      )
    ''');

    await db.execute('''
      CREATE TABLE saved_words (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        expression TEXT NOT NULL,
        reading TEXT NOT NULL,
        glossary_summary TEXT NOT NULL,
        sentence TEXT NOT NULL DEFAULT '',
        series_title TEXT NOT NULL DEFAULT '',
        episode_title TEXT NOT NULL DEFAULT '',
        timestamp_ms INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE watch_progress (
        video_path TEXT PRIMARY KEY,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        subtitle_offset_ms INTEGER NOT NULL DEFAULT 0,
        external_sub_path TEXT,
        updated_at INTEGER NOT NULL
      )
    ''');

    await _createV2Tables(db);
    await ensureLookupIndexes(db);
  }

  static Future<void> _createV2Tables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS anilist_scrobble_queue (
        anilist_id INTEGER NOT NULL,
        episode_number INTEGER NOT NULL,
        total_episodes INTEGER,
        queued_at INTEGER NOT NULL,
        PRIMARY KEY (anilist_id, episode_number)
      )
    ''');
  }

  static Future<void> ensureLookupIndexes(DatabaseExecutor db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_terms_expr ON dict_terms(expression)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_terms_reading ON dict_terms(reading)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_meta_expr ON dict_meta(expression)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_kanji_char ON dict_kanji(character)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_saved_expr ON saved_words(expression)',
    );
  }
}
