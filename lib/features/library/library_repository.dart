import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import 'episode_matcher.dart';
import 'series_metadata_service.dart';

class EpisodeItem {
  final String videoPath;
  final String seriesName;
  final String displayTitle;
  final String? episodeTitleEn;
  final String? episodeTitleJa;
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
    this.episodeTitleEn,
    this.episodeTitleJa,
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

  bool get isCompleted => progressFraction >= 0.88;

  bool get hasExternalSubtitle =>
      primarySubtitlePath != null && primarySubtitlePath!.isNotEmpty;

  String get formattedEpisodeBadge {
    if (episodeNumber == null) return 'EP';
    final isInt = (episodeNumber! - episodeNumber!.roundToDouble()).abs() < 0.001;
    final numStr = isInt
        ? episodeNumber!.round().toString().padLeft(2, '0')
        : episodeNumber!.toString();
    return 'EP $numStr';
  }
}

class SeriesFolder {
  final String name;
  final String directoryPath;
  final List<EpisodeItem> episodes;
  final List<String> allSubtitlePaths;
  final int totalBytes;
  final SeriesMetadata? metadata;
  final String? posterPath;
  final String? bannerPath;

  const SeriesFolder({
    required this.name,
    required this.directoryPath,
    required this.episodes,
    required this.allSubtitlePaths,
    required this.totalBytes,
    this.metadata,
    this.posterPath,
    this.bannerPath,
  });

  String get displayTitle => metadata?.preferredTitle(name) ?? name;

  int get watchedEpisodesCount =>
      episodes.where((e) => e.isCompleted).length;

  double get seriesProgressFraction {
    if (episodes.isEmpty) return 0.0;
    double sum = 0.0;
    for (final ep in episodes) {
      sum += ep.progressFraction;
    }
    return (sum / episodes.length).clamp(0.0, 1.0);
  }

  /// Picks the most recently watched unfinished episode, or the next unwatched episode,
  /// or Episode 1 as fallback.
  EpisodeItem? get resumeEpisode {
    if (episodes.isEmpty) return null;
    EpisodeItem? latestInProgress;
    for (final ep in episodes) {
      if (ep.lastWatchedAt != null && !ep.isCompleted) {
        if (latestInProgress == null ||
            ep.lastWatchedAt!.isAfter(latestInProgress.lastWatchedAt!)) {
          latestInProgress = ep;
        }
      }
    }
    if (latestInProgress != null) return latestInProgress;

    for (final ep in episodes) {
      if (!ep.isCompleted) return ep;
    }
    return episodes.first;
  }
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

  static String _relativeMediaKey(String seriesName, String filePath) {
    return '${seriesName.toLowerCase()}/${p.basename(filePath).toLowerCase()}';
  }

  /// Scans `Documents/Media/` (plus any loose files dropped directly into `Documents/`
  /// via iOS Files / Finder sharing), pairs videos with subtitles, attaches cached
  /// `.kyomi_meta` posters/banners, and prunes any orphaned metadata or DB rows.
  static Future<LibrarySnapshot> scanLibrary() async {
    final root = await mediaRootDir();
    await _migrateLooseDocumentsFiles(root);

    final db = await AppDatabase.instance();
    final progressRows = await db.query('watch_progress');
    final exactProgressMap = <String, Map<String, Object?>>{};
    final relProgressMap = <String, Map<String, Object?>>{};

    for (final r in progressRows) {
      final vp = r['video_path'] as String;
      exactProgressMap[vp] = r;
      final parentName = p.basename(p.dirname(vp));
      relProgressMap[_relativeMediaKey(parentName, vp)] = r;
    }

    final subDirs = <Directory>[];
    final looseFiles = <File>[];

    await for (final entity in root.list(followLinks: false)) {
      final base = p.basename(entity.path);
      if (base.startsWith('.')) continue;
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
    final activeRelKeys = <String>{};
    int grandTotalBytes = 0;
    EpisodeItem? latestWatched;

    for (final dir in subDirs) {
      if (!await dir.exists()) continue;
      final seriesName = p.basename(dir.path);
      final videos = <File>[];
      final subs = <String>[];
      int folderBytes = 0;

      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          // Count `.kyomi_meta` bytes accurately in storage usage
          if (name == SeriesMetadataService.metaFolderName) {
            await for (final mf in entity.list(recursive: true, followLinks: false)) {
              if (mf is File) {
                folderBytes += (await mf.stat()).size;
              }
            }
          }
          continue;
        }
        if (entity is! File) continue;
        final stat = await entity.stat();
        folderBytes += stat.size;
        if (EpisodeMatcher.isVideoFile(entity.path)) {
          videos.add(entity);
        } else if (EpisodeMatcher.isSubtitleFile(entity.path)) {
          subs.add(entity.path);
        }
      }

      // Zero-leftover rule: if a series folder has NO videos and NO subtitles left
      // (e.g. episodes were deleted in the Files app), purge `.kyomi_meta/` immediately!
      if (videos.isEmpty && subs.isEmpty) {
        await cleanupSeriesFolderIfEmpty(dir);
        continue;
      }

      final cachedMeta = await SeriesMetadataService.readCached(dir.path);

      subs.sort();
      final episodes = <EpisodeItem>[];
      for (final vFile in videos) {
        final size = await vFile.length();
        final relKey = _relativeMediaKey(seriesName, vFile.path);
        activeRelKeys.add(relKey);

        final matched = EpisodeMatcher.matchSubtitlesForVideo(vFile.path, subs);
        final prog = exactProgressMap[vFile.path] ?? relProgressMap[relKey];

        final manualSub = prog?['external_sub_path'] as String?;
        String? validManualSub;
        if (manualSub != null && manualSub.isNotEmpty) {
          if (await File(manualSub).exists()) {
            validManualSub = manualSub;
          } else {
            // Re-anchor across iOS AltStore container UUID changes!
            final relocated = p.join(dir.path, p.basename(manualSub));
            if (await File(relocated).exists()) {
              validManualSub = relocated;
            }
          }
        }

        final epNum = EpisodeMatcher.extractEpisodeNumber(vFile.path);
        final epMeta = cachedMeta.metadata?.episodeForNumber(epNum);

        final updatedAtMs = prog?['updated_at'] as int?;
        final item = EpisodeItem(
          videoPath: vFile.path,
          seriesName: seriesName,
          displayTitle: EpisodeMatcher.cleanDisplayTitle(vFile.path),
          episodeTitleEn: epMeta?.titleEn ?? epMeta?.titleRomaji,
          episodeTitleJa: epMeta?.titleJa,
          episodeNumber: epNum,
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

      seriesList.add(
        SeriesFolder(
          name: seriesName,
          directoryPath: dir.path,
          episodes: episodes,
          allSubtitlePaths: subs,
          totalBytes: folderBytes,
          metadata: cachedMeta.metadata,
          posterPath: cachedMeta.posterPath,
          bannerPath: cachedMeta.bannerPath,
        ),
      );
      grandTotalBytes += folderBytes;
    }

    // Prune orphaned watch_progress SQLite rows for deleted episodes/series
    for (final row in progressRows) {
      final vp = row['video_path'] as String;
      final relKey = _relativeMediaKey(p.basename(p.dirname(vp)), vp);
      if (!activeRelKeys.contains(relKey)) {
        await db.delete(
          'watch_progress',
          where: 'video_path = ?',
          whereArgs: [vp],
        );
      }
    }

    seriesList.sort(
      (a, b) => a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase()),
    );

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
    final seriesName = p.basename(p.dirname(videoPath));
    final targetRelKey = _relativeMediaKey(seriesName, videoPath);

    Map<String, Object?>? prev;
    final allRows = await db.query('watch_progress');
    for (final r in allRows) {
      final vp = r['video_path'] as String;
      if (vp == videoPath ||
          _relativeMediaKey(p.basename(p.dirname(vp)), vp) == targetRelKey) {
        prev = r;
        if (vp != videoPath) {
          await db.delete('watch_progress', where: 'video_path = ?', whereArgs: [vp]);
        }
        break;
      }
    }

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

  /// If [seriesDir] no longer has any video or subtitle files, deletes `.kyomi_meta/`
  /// (poster, banner, JSON metadata) and removes the empty folder so zero leftover
  /// cache bytes remain on device.
  static Future<void> cleanupSeriesFolderIfEmpty(Directory seriesDir) async {
    if (!await seriesDir.exists()) return;
    bool hasMedia = false;
    await for (final entity in seriesDir.list(followLinks: false)) {
      if (entity is File &&
          (EpisodeMatcher.isVideoFile(entity.path) ||
              EpisodeMatcher.isSubtitleFile(entity.path))) {
        hasMedia = true;
        break;
      }
    }
    if (!hasMedia) {
      await SeriesMetadataService.deleteSeriesMetadata(seriesDir.path);
      try {
        final remaining = await seriesDir.list(followLinks: false).toList();
        if (remaining.isEmpty) {
          await seriesDir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  static Future<void> deleteEpisode(EpisodeItem episode) async {
    final vFile = File(episode.videoPath);
    final parentDir = vFile.parent;
    if (await vFile.exists()) {
      await vFile.delete();
    }
    final db = await AppDatabase.instance();
    await db.delete(
      'watch_progress',
      where: 'video_path = ?',
      whereArgs: [episode.videoPath],
    );
    await cleanupSeriesFolderIfEmpty(parentDir);
  }

  /// Deletes the entire series directory recursively — wiping all episodes,
  /// subtitles, `.kyomi_meta/poster.jpg`, `.kyomi_meta/banner.jpg`, and
  /// `.kyomi_meta/meta.json` — plus all SQLite `watch_progress` entries.
  static Future<void> deleteSeries(SeriesFolder folder) async {
    await SeriesMetadataService.evictCachedImages(folder.directoryPath);
    final dir = Directory(folder.directoryPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    final db = await AppDatabase.instance();
    final rows = await db.query('watch_progress');
    final prefix = p.normalize(folder.directoryPath).toLowerCase();
    for (final r in rows) {
      final vp = r['video_path'] as String;
      final normVp = p.normalize(vp).toLowerCase();
      if (normVp.startsWith(prefix) ||
          p.basename(p.dirname(vp)).toLowerCase() == folder.name.toLowerCase()) {
        await db.delete(
          'watch_progress',
          where: 'video_path = ?',
          whereArgs: [vp],
        );
      }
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
