import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import 'episode_matcher.dart';

class EpisodeItem {
  final String videoPath;
  final String seriesName;
  final String displayTitle;
  final double? episodeNumber;
  final int fileSizeBytes;
  final String? primarySubtitlePath;
  final String? secondarySubtitlePath;
  final int watchedPositionMs;
  final int totalDurationMs;
  final int subtitleOffsetMs;
  final DateTime? lastWatchedAt;

  const EpisodeItem({
    required this.videoPath,
    required this.seriesName,
    required this.displayTitle,
    this.episodeNumber,
    required this.fileSizeBytes,
    this.primarySubtitlePath,
    this.secondarySubtitlePath,
    this.watchedPositionMs = 0,
    this.totalDurationMs = 0,
    this.subtitleOffsetMs = 0,
    this.lastWatchedAt,
  });

  double get progressFraction {
    if (totalDurationMs <= 0) return 0.0;
    return (watchedPositionMs / totalDurationMs).clamp(0.0, 1.0);
  }

  bool get hasExternalSubtitle =>
      primarySubtitlePath != null && primarySubtitlePath!.isNotEmpty;
}

class SeriesFolder {
  final String name;
  final String directoryPath;
  final List<EpisodeItem> episodes;
  final List<String> allSubtitlePaths;
  final int totalBytes;

  const SeriesFolder({
    required this.name,
    required this.directoryPath,
    required this.episodes,
    required this.allSubtitlePaths,
    required this.totalBytes,
  });
}

class LibrarySnapshot {
  final List<SeriesFolder> seriesList;
  final EpisodeItem? continueWatching;
  final int totalStorageBytes;

  const LibrarySnapshot({
    required this.seriesList,
    this.continueWatching,
    required this.totalStorageBytes,
  });
}

class LibraryRepository {
  static String? _overrideRootPath;

  static void setTestRootPath(String? path) {
    _overrideRootPath = path;
  }

  static Future<Directory> mediaRootDir() async {
    if (_overrideRootPath != null) {
      final d = Directory(_overrideRootPath!);
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    }
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory(p.join(docs.path, 'Media'));
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  static String sanitizeFolderName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim();
    return cleaned.isEmpty ? 'Unsorted Anime' : cleaned;
  }

  static Future<Directory> ensureSeriesFolder(String seriesName) async {
    final root = await mediaRootDir();
    final safe = sanitizeFolderName(seriesName);
    final dir = Directory(p.join(root.path, safe));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Scans `Documents/Media/` (plus any loose files dropped directly into `Documents/`
  /// via iOS Files / Finder sharing) and pairs videos with subtitles.
  static Future<LibrarySnapshot> scanLibrary() async {
    final root = await mediaRootDir();
    await _migrateLooseDocumentsFiles(root);

    final db = await AppDatabase.instance();
    final progressRows = await db.query('watch_progress');
    final progressMap = <String, Map<String, Object?>>{
      for (final r in progressRows) (r['video_path'] as String): r,
    };

    final subDirs = <Directory>[];
    final looseFiles = <File>[];

    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory) {
        subDirs.add(entity);
      } else if (entity is File) {
        looseFiles.add(entity);
      }
    }

    // Move any loose root files into "Unsorted Anime"
    if (looseFiles.isNotEmpty) {
      final unsorted = await ensureSeriesFolder('Unsorted Anime');
      for (final f in looseFiles) {
        final target = p.join(unsorted.path, p.basename(f.path));
        if (!await File(target).exists()) {
          await f.rename(target);
        }
      }
      if (subDirs.every((d) => d.path != unsorted.path)) {
        subDirs.add(unsorted);
      }
    }

    final seriesList = <SeriesFolder>[];
    int grandTotalBytes = 0;
    EpisodeItem? latestWatched;

    for (final dir in subDirs) {
      final seriesName = p.basename(dir.path);
      final videos = <File>[];
      final subs = <String>[];
      int folderBytes = 0;

      await for (final f in dir.list(followLinks: false)) {
        if (f is! File) continue;
        final stat = await f.stat();
        folderBytes += stat.size;
        if (EpisodeMatcher.isVideoFile(f.path)) {
          videos.add(f);
        } else if (EpisodeMatcher.isSubtitleFile(f.path)) {
          subs.add(f.path);
        }
      }

      subs.sort();
      final episodes = <EpisodeItem>[];
      for (final vFile in videos) {
        final size = await vFile.length();
        final matched = EpisodeMatcher.matchSubtitlesForVideo(vFile.path, subs);
        final prog = progressMap[vFile.path];

        final manualSub = prog?['external_sub_path'] as String?;
        final validManualSub =
            (manualSub != null && await File(manualSub).exists())
                ? manualSub
                : null;

        final updatedAtMs = prog?['updated_at'] as int?;
        final item = EpisodeItem(
          videoPath: vFile.path,
          seriesName: seriesName,
          displayTitle: EpisodeMatcher.cleanDisplayTitle(vFile.path),
          episodeNumber: EpisodeMatcher.extractEpisodeNumber(vFile.path),
          fileSizeBytes: size,
          primarySubtitlePath: validManualSub ?? matched.primarySubtitle,
          secondarySubtitlePath: matched.secondarySubtitle,
          watchedPositionMs: (prog?['position_ms'] as int?) ?? 0,
          totalDurationMs: (prog?['duration_ms'] as int?) ?? 0,
          subtitleOffsetMs: (prog?['subtitle_offset_ms'] as int?) ?? 0,
          lastWatchedAt: updatedAtMs != null
              ? DateTime.fromMillisecondsSinceEpoch(updatedAtMs)
              : null,
        );
        episodes.add(item);

        if (item.lastWatchedAt != null) {
          if (latestWatched == null ||
              item.lastWatchedAt!.isAfter(latestWatched.lastWatchedAt!)) {
            latestWatched = item;
          }
        }
      }

      episodes.sort((a, b) {
        if (a.episodeNumber != null && b.episodeNumber != null) {
          final cmp = a.episodeNumber!.compareTo(b.episodeNumber!);
          if (cmp != 0) return cmp;
        }
        return a.videoPath.compareTo(b.videoPath);
      });

      if (episodes.isNotEmpty || subs.isNotEmpty) {
        seriesList.add(
          SeriesFolder(
            name: seriesName,
            directoryPath: dir.path,
            episodes: episodes,
            allSubtitlePaths: subs,
            totalBytes: folderBytes,
          ),
        );
        grandTotalBytes += folderBytes;
      }
    }

    seriesList.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    return LibrarySnapshot(
      seriesList: seriesList,
      continueWatching: latestWatched,
      totalStorageBytes: grandTotalBytes,
    );
  }

  /// Automatically moves `.mkv`/`.srt`/`.ass` dropped into top-level `Documents/`
  /// via iPadOS Files app / USB Finder sharing into `Documents/Media/Unsorted Anime/`.
  static Future<void> _migrateLooseDocumentsFiles(Directory mediaRoot) async {
    if (_overrideRootPath != null) return;
    final docs = await getApplicationDocumentsDirectory();
    await for (final entity in docs.list(followLinks: false)) {
      if (entity is! File) continue;
      if (EpisodeMatcher.isVideoFile(entity.path) ||
          EpisodeMatcher.isSubtitleFile(entity.path)) {
        final unsorted = await ensureSeriesFolder('Unsorted Anime');
        final dest = p.join(unsorted.path, p.basename(entity.path));
        if (!await File(dest).exists()) {
          await entity.rename(dest);
        }
      }
    }
  }

  static Future<void> saveWatchProgress({
    required String videoPath,
    required int positionMs,
    required int durationMs,
    int? subtitleOffsetMs,
    String? externalSubPath,
  }) async {
    final db = await AppDatabase.instance();
    final existing = await db.query(
      'watch_progress',
      where: 'video_path = ?',
      whereArgs: [videoPath],
      limit: 1,
    );
    final prev = existing.isNotEmpty ? existing.first : null;

    await db.insert(
      'watch_progress',
      {
        'video_path': videoPath,
        'position_ms': positionMs,
        'duration_ms': durationMs > 0
            ? durationMs
            : ((prev?['duration_ms'] as int?) ?? 0),
        'subtitle_offset_ms': subtitleOffsetMs ??
            ((prev?['subtitle_offset_ms'] as int?) ?? 0),
        'external_sub_path':
            externalSubPath ?? (prev?['external_sub_path'] as String?),
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> deleteEpisode(EpisodeItem episode) async {
    final vFile = File(episode.videoPath);
    if (await vFile.exists()) {
      await vFile.delete();
    }
    final db = await AppDatabase.instance();
    await db.delete(
      'watch_progress',
      where: 'video_path = ?',
      whereArgs: [episode.videoPath],
    );
  }

  static Future<void> deleteSeries(SeriesFolder folder) async {
    final dir = Directory(folder.directoryPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
