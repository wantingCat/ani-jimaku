import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

class EpisodeMetaEntry {
  final int episodeNumber;
  final String? titleEn;
  final String? titleJa;
  final String? titleRomaji;
  final String? airDate;
  final int? runtimeMinutes;

  const EpisodeMetaEntry({
    required this.episodeNumber,
    this.titleEn,
    this.titleJa,
    this.titleRomaji,
    this.airDate,
    this.runtimeMinutes,
  });

  Map<String, dynamic> toJson() => {
        'episodeNumber': episodeNumber,
        if (titleEn != null) 'titleEn': titleEn,
        if (titleJa != null) 'titleJa': titleJa,
        if (titleRomaji != null) 'titleRomaji': titleRomaji,
        if (airDate != null) 'airDate': airDate,
        if (runtimeMinutes != null) 'runtimeMinutes': runtimeMinutes,
      };

  factory EpisodeMetaEntry.fromJson(Map<String, dynamic> json) {
    return EpisodeMetaEntry(
      episodeNumber: (json['episodeNumber'] as num?)?.toInt() ?? 0,
      titleEn: json['titleEn'] as String?,
      titleJa: json['titleJa'] as String?,
      titleRomaji: json['titleRomaji'] as String?,
      airDate: json['airDate'] as String?,
      runtimeMinutes: (json['runtimeMinutes'] as num?)?.toInt(),
    );
  }
}

class AniListCandidate {
  final int anilistId;
  final String? titleRomaji;
  final String? titleEnglish;
  final String? titleNative;
  final String? synopsis;
  final String? format;
  final String? status;
  final String? season;
  final int? seasonYear;
  final int? averageScore;
  final int? totalEpisodes;
  final String? studio;
  final List<String> genres;
  final String? coverImageUrl;
  final String? bannerImageUrl;
  final String? coverColorHex;

  const AniListCandidate({
    required this.anilistId,
    this.titleRomaji,
    this.titleEnglish,
    this.titleNative,
    this.synopsis,
    this.format,
    this.status,
    this.season,
    this.seasonYear,
    this.averageScore,
    this.totalEpisodes,
    this.studio,
    this.genres = const [],
    this.coverImageUrl,
    this.bannerImageUrl,
    this.coverColorHex,
  });

  String get displayTitle =>
      titleEnglish ?? titleRomaji ?? titleNative ?? 'Unknown Anime';

  factory AniListCandidate.fromGraphQl(Map<String, dynamic> m) {
    final title = (m['title'] as Map<String, dynamic>?) ?? const {};
    final cover = (m['coverImage'] as Map<String, dynamic>?) ?? const {};
    final studiosObj = (m['studios'] as Map<String, dynamic>?) ?? const {};
    final studioNodes = (studiosObj['nodes'] as List<dynamic>?) ?? const [];
    String? mainStudio;
    if (studioNodes.isNotEmpty && studioNodes.first is Map) {
      mainStudio = (studioNodes.first as Map)['name']?.toString();
    }

    final rawGenres = (m['genres'] as List<dynamic>?) ?? const [];
    return AniListCandidate(
      anilistId: (m['id'] as num?)?.toInt() ?? 0,
      titleRomaji: _cleanNonEmpty(title['romaji']),
      titleEnglish: _cleanNonEmpty(title['english']),
      titleNative: _cleanNonEmpty(title['native']),
      synopsis: SeriesMetadataService.cleanSynopsis(m['description']?.toString()),
      format: _cleanNonEmpty(m['format']),
      status: _cleanNonEmpty(m['status']),
      season: _cleanNonEmpty(m['season']),
      seasonYear: (m['seasonYear'] as num?)?.toInt(),
      averageScore: (m['averageScore'] as num?)?.toInt(),
      totalEpisodes: (m['episodes'] as num?)?.toInt(),
      studio: _cleanNonEmpty(mainStudio),
      genres: rawGenres
          .map((g) => g.toString().trim())
          .where((g) => g.isNotEmpty)
          .take(4)
          .toList(),
      coverImageUrl:
          _cleanNonEmpty(cover['extraLarge']) ?? _cleanNonEmpty(cover['large']),
      bannerImageUrl: _cleanNonEmpty(m['bannerImage']),
      coverColorHex: _cleanNonEmpty(cover['color']),
    );
  }

  static String? _cleanNonEmpty(Object? v) {
    final s = v?.toString().trim();
    return (s == null || s.isEmpty) ? null : s;
  }
}

class SeriesMetadata {
  final int? anilistId;
  final String? titleRomaji;
  final String? titleEnglish;
  final String? titleNative;
  final String? synopsis;
  final String? format;
  final String? status;
  final String? season;
  final int? seasonYear;
  final int? averageScore;
  final int? totalEpisodes;
  final String? studio;
  final List<String> genres;
  final String? coverColorHex;
  final Map<int, EpisodeMetaEntry> episodes;
  final bool unmatched;

  const SeriesMetadata({
    this.anilistId,
    this.titleRomaji,
    this.titleEnglish,
    this.titleNative,
    this.synopsis,
    this.format,
    this.status,
    this.season,
    this.seasonYear,
    this.averageScore,
    this.totalEpisodes,
    this.studio,
    this.genres = const [],
    this.coverColorHex,
    this.episodes = const {},
    this.unmatched = false,
  });

  bool get hasMatch => !unmatched && anilistId != null && anilistId! > 0;

  String preferredTitle(String fallbackFolderName) {
    if (unmatched) return fallbackFolderName;
    return titleRomaji ?? titleEnglish ?? titleNative ?? fallbackFolderName;
  }

  String? get englishOrAltTitle {
    if (unmatched) return null;
    final primary = titleRomaji ?? titleEnglish;
    if (titleEnglish != null && titleEnglish != primary) {
      return titleEnglish;
    }
    return null;
  }

  EpisodeMetaEntry? episodeForNumber(double? epNum) {
    if (epNum == null) return null;
    if ((epNum - epNum.roundToDouble()).abs() > 0.001) return null;
    return episodes[epNum.round()];
  }

  Map<String, dynamic> toJson() => {
        if (anilistId != null) 'anilistId': anilistId,
        if (titleRomaji != null) 'titleRomaji': titleRomaji,
        if (titleEnglish != null) 'titleEnglish': titleEnglish,
        if (titleNative != null) 'titleNative': titleNative,
        if (synopsis != null) 'synopsis': synopsis,
        if (format != null) 'format': format,
        if (status != null) 'status': status,
        if (season != null) 'season': season,
        if (seasonYear != null) 'seasonYear': seasonYear,
        if (averageScore != null) 'averageScore': averageScore,
        if (totalEpisodes != null) 'totalEpisodes': totalEpisodes,
        if (studio != null) 'studio': studio,
        if (genres.isNotEmpty) 'genres': genres,
        if (coverColorHex != null) 'coverColorHex': coverColorHex,
        if (unmatched) 'unmatched': true,
        if (episodes.isNotEmpty)
          'episodes': {
            for (final entry in episodes.entries)
              entry.key.toString(): entry.value.toJson(),
          },
      };

  factory SeriesMetadata.fromJson(Map<String, dynamic> json) {
    final epMap = <int, EpisodeMetaEntry>{};
    final rawEps = json['episodes'];
    if (rawEps is Map) {
      for (final entry in rawEps.entries) {
        final k = int.tryParse(entry.key.toString());
        if (k != null && entry.value is Map) {
          epMap[k] = EpisodeMetaEntry.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
        }
      }
    }

    final rawGenres = (json['genres'] as List<dynamic>?) ?? const [];
    return SeriesMetadata(
      anilistId: (json['anilistId'] as num?)?.toInt(),
      titleRomaji: json['titleRomaji'] as String?,
      titleEnglish: json['titleEnglish'] as String?,
      titleNative: json['titleNative'] as String?,
      synopsis: json['synopsis'] as String?,
      format: json['format'] as String?,
      status: json['status'] as String?,
      season: json['season'] as String?,
      seasonYear: (json['seasonYear'] as num?)?.toInt(),
      averageScore: (json['averageScore'] as num?)?.toInt(),
      totalEpisodes: (json['totalEpisodes'] as num?)?.toInt(),
      studio: json['studio'] as String?,
      genres: rawGenres.map((e) => e.toString()).toList(),
      coverColorHex: json['coverColorHex'] as String?,
      episodes: epMap,
      unmatched: json['unmatched'] == true,
    );
  }
}

/// Fetches and caches AniList + `api.ani.zip` series artwork and episode metadata
/// **strictly inside `<SeriesDirectory>/.kyomi_meta/`**.
///
/// Zero-leftover guarantee:
/// - No global image cache or orphan SQLite metadata tables are used.
/// - Deleting a series folder (in-app, via Wi-Fi Transfer, or in iPadOS Files)
///   atomically deletes `.kyomi_meta/meta.json`, `poster.jpg`, and `banner.jpg`.
class SeriesMetadataService {
  static const String metaFolderName = '.kyomi_meta';
  static const String _metaFileName = 'meta.json';
  static const String _posterFileName = 'poster.jpg';
  static const String _bannerFileName = 'banner.jpg';

  static final Set<String> _inFlightDirs = <String>{};

  static Directory metaDirForSeries(String seriesDirPath) =>
      Directory(p.join(seriesDirPath, metaFolderName));

  static Future<({
    SeriesMetadata? metadata,
    String? posterPath,
    String? bannerPath,
  })> readCached(String seriesDirPath) async {
    final metaDir = metaDirForSeries(seriesDirPath);
    if (!await metaDir.exists()) {
      return (metadata: null, posterPath: null, bannerPath: null);
    }

    SeriesMetadata? metadata;
    final metaFile = File(p.join(metaDir.path, _metaFileName));
    if (await metaFile.exists()) {
      try {
        final raw = await metaFile.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          metadata = SeriesMetadata.fromJson(decoded);
        }
      } catch (_) {}
    }

    final posterFile = File(p.join(metaDir.path, _posterFileName));
    final bannerFile = File(p.join(metaDir.path, _bannerFileName));
    final posterPath = await posterFile.exists() ? posterFile.path : null;
    final bannerPath = await bannerFile.exists() ? bannerFile.path : null;

    return (
      metadata: metadata,
      posterPath: posterPath,
      bannerPath: bannerPath,
    );
  }

  /// Evicts cached poster/banner bitmaps from Flutter's RAM image cache.
  static Future<void> evictCachedImages(String seriesDirPath) async {
    try {
      final metaDir = metaDirForSeries(seriesDirPath);
      await FileImage(File(p.join(metaDir.path, _posterFileName))).evict();
      await FileImage(File(p.join(metaDir.path, _bannerFileName))).evict();
    } catch (_) {}
  }

  /// Deletes `.kyomi_meta/` inside [seriesDirPath] if present.
  static Future<void> deleteSeriesMetadata(String seriesDirPath) async {
    await evictCachedImages(seriesDirPath);
    final dir = metaDirForSeries(seriesDirPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// Derives a clean AniList search query from a folder name or sample video filename.
  static String deriveSearchQuery(
    String folderName, {
    String? sampleVideoPath,
  }) {
    String source = folderName.trim();
    if ((source.isEmpty || source.toLowerCase() == 'unsorted anime') &&
        sampleVideoPath != null) {
      source = p.basenameWithoutExtension(sampleVideoPath);
    }

    String cleaned = source
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll('_', ' ')
        .replaceAll('.', ' ')
        // Strip trailing episode numbers like `- 01`, `S01E01`, `EP01`
        .replaceAll(
          RegExp(
            r'(?:\bS\d{1,2}E\d{1,3}\b|\bS\d{1,2}\b|\bEP?\s*\d{1,3}\b|-\s*\d{1,3}(?:v\d)?\b).*$',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(1080p|720p|480p|2160p|x264|x265|hevc|av1|10bit|bdrip|web-?dl|webrip|flac|aac)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (cleaned.toLowerCase() == 'unsorted anime') return '';
    return cleaned;
  }

  /// Automatically fetches metadata for [seriesDirPath] once if `.kyomi_meta/meta.json`
  /// does not exist yet. Safe to call in background; returns `true` if updated on disk.
  static Future<bool> ensureFetchedForSeries({
    required String seriesDirPath,
    required String folderName,
    String? sampleVideoPath,
  }) async {
    if (!await Directory(seriesDirPath).exists()) return false;
    final metaFile = File(p.join(seriesDirPath, metaFolderName, _metaFileName));
    if (await metaFile.exists()) return false;

    final normKey = p.normalize(seriesDirPath);
    if (_inFlightDirs.contains(normKey)) return false;
    _inFlightDirs.add(normKey);

    try {
      final query = deriveSearchQuery(
        folderName,
        sampleVideoPath: sampleVideoPath,
      );
      if (query.isEmpty) return false;

      final candidates = await searchCandidates(query);
      // Verify the series directory wasn't deleted while network request was in flight!
      if (!await Directory(seriesDirPath).exists()) return false;

      if (candidates.isEmpty) {
        final metaDir = metaDirForSeries(seriesDirPath);
        await metaDir.create(recursive: true);
        const marker = SeriesMetadata(unmatched: true);
        await metaFile.writeAsString(jsonEncode(marker.toJson()));
        return true;
      }

      await applyCandidate(seriesDirPath, candidates.first);
      return true;
    } catch (_) {
      return false;
    } finally {
      _inFlightDirs.remove(normKey);
    }
  }

  /// Searches AniList GraphQL API (ported from Kura's `providers.rs`).
  static Future<List<AniListCandidate>> searchCandidates(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    const gql = r'''
      query ($search: String) {
        Page(page: 1, perPage: 8) {
          media(search: $search, type: ANIME, isAdult: false, sort: [SEARCH_MATCH, POPULARITY_DESC]) {
            id
            format
            status
            episodes
            season
            seasonYear
            averageScore
            genres
            description(asHtml: false)
            title { romaji english native }
            coverImage { extraLarge large color }
            bannerImage
            studios(isMain: true) { nodes { name } }
          }
        }
      }
    ''';

    final resText = await _httpRequestString(
      Uri.parse('https://graphql.anilist.co'),
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'accept': 'application/json',
      },
      body: jsonEncode({
        'query': gql,
        'variables': {'search': trimmed},
      }),
    );
    if (resText == null) return const [];

    final root = jsonDecode(resText);
    if (root is! Map) return const [];
    final mediaList = root['data']?['Page']?['media'];
    if (mediaList is! List) return const [];

    return mediaList
        .whereType<Map>()
        .map((m) => AniListCandidate.fromGraphQl(Map<String, dynamic>.from(m)))
        .where((c) => c.anilistId > 0)
        .toList();
  }

  /// Writes exact metadata + optional Base64-decoded poster/banner artwork
  /// pushed from Kyomi Desktop (`POST /api/series`) directly into `.kyomi_meta/`.
  /// If artwork wasn't bundled and [anilistId] is present, fetches missing art by exact ID.
  static Future<void> writeSyncedMetadata({
    required String seriesDirPath,
    int? anilistId,
    Map<String, dynamic>? rawMetadata,
    List<int>? posterBytes,
    List<int>? bannerBytes,
  }) async {
    final seriesDir = Directory(seriesDirPath);
    if (!await seriesDir.exists()) return;

    SeriesMetadata? parsedMeta;
    if (rawMetadata != null) {
      final merged = Map<String, dynamic>.from(rawMetadata);
      if (anilistId != null && merged['anilistId'] == null) {
        merged['anilistId'] = anilistId;
      }
      parsedMeta = SeriesMetadata.fromJson(merged);
    }

    final effectiveId = parsedMeta?.anilistId ?? anilistId;

    // If Desktop only sent `anilistId` without full metadata, try exact ID lookup online
    if (parsedMeta == null && effectiveId != null && effectiveId > 0) {
      final exact = await fetchCandidateById(effectiveId);
      if (exact != null && posterBytes == null && bannerBytes == null) {
        await applyCandidate(seriesDirPath, exact);
        return;
      }
      if (exact != null) {
        final aniZip = await _fetchAniZip(effectiveId);
        parsedMeta = SeriesMetadata(
          anilistId: exact.anilistId,
          titleRomaji: exact.titleRomaji,
          titleEnglish: exact.titleEnglish,
          titleNative: exact.titleNative,
          synopsis: exact.synopsis,
          format: exact.format,
          status: exact.status,
          season: exact.season,
          seasonYear: exact.seasonYear,
          averageScore: exact.averageScore,
          totalEpisodes: exact.totalEpisodes,
          studio: exact.studio,
          genres: exact.genres,
          coverColorHex: exact.coverColorHex,
          episodes: aniZip.episodes,
        );
      } else {
        parsedMeta = SeriesMetadata(anilistId: effectiveId);
      }
    }

    if (parsedMeta == null && posterBytes == null && bannerBytes == null) {
      return;
    }

    final metaDir = metaDirForSeries(seriesDirPath);
    await evictCachedImages(seriesDirPath);
    if (await metaDir.exists()) {
      await metaDir.delete(recursive: true);
    }
    await metaDir.create(recursive: true);

    if (parsedMeta != null) {
      final metaFile = File(p.join(metaDir.path, _metaFileName));
      await metaFile.writeAsString(jsonEncode(parsedMeta.toJson()));
    }

    if (posterBytes != null && posterBytes.isNotEmpty) {
      await File(p.join(metaDir.path, _posterFileName))
          .writeAsBytes(posterBytes);
    }
    if (bannerBytes != null && bannerBytes.isNotEmpty) {
      await File(p.join(metaDir.path, _bannerFileName))
          .writeAsBytes(bannerBytes);
    }

    // Best-effort online artwork fill if Desktop sent JSON metadata without base64 images
    if (effectiveId != null &&
        effectiveId > 0 &&
        (posterBytes == null || bannerBytes == null)) {
      final exact = await fetchCandidateById(effectiveId);
      if (exact != null && await seriesDir.exists()) {
        if (posterBytes == null && exact.coverImageUrl != null) {
          await _downloadFile(
            Uri.parse(exact.coverImageUrl!),
            File(p.join(metaDir.path, _posterFileName)),
          );
        }
        if (bannerBytes == null && exact.bannerImageUrl != null) {
          await _downloadFile(
            Uri.parse(exact.bannerImageUrl!),
            File(p.join(metaDir.path, _bannerFileName)),
          );
        }
      }
    }
  }

  /// Fetches an exact AniList media entry by numeric ID (`Media(id: $id)`).
  static Future<AniListCandidate?> fetchCandidateById(int anilistId) async {
    if (anilistId <= 0) return null;
    const gql = r'''
      query ($id: Int) {
        Media(id: $id, type: ANIME) {
          id
          format
          status
          episodes
          season
          seasonYear
          averageScore
          genres
          description(asHtml: false)
          title { romaji english native }
          coverImage { extraLarge large color }
          bannerImage
          studios(isMain: true) { nodes { name } }
        }
      }
    ''';

    final resText = await _httpRequestString(
      Uri.parse('https://graphql.anilist.co'),
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'accept': 'application/json',
      },
      body: jsonEncode({
        'query': gql,
        'variables': {'id': anilistId},
      }),
    );
    if (resText == null) return null;
    try {
      final root = jsonDecode(resText);
      final dataMap = root is Map ? root['data'] : null;
      final media = dataMap is Map ? dataMap['Media'] : null;
      if (media is Map) {
        return AniListCandidate.fromGraphQl(Map<String, dynamic>.from(media));
      }
    } catch (_) {}
    return null;
  }

  /// Saves the selected [candidate] + `api.ani.zip` episode titles + poster/banner
  /// strictly inside `<seriesDirPath>/.kyomi_meta/`, wiping any previous artwork first.
  static Future<void> applyCandidate(
    String seriesDirPath,
    AniListCandidate candidate,
  ) async {
    final seriesDir = Directory(seriesDirPath);
    if (!await seriesDir.exists()) return;

    final aniZip = await _fetchAniZip(candidate.anilistId);
    if (!await seriesDir.exists()) return;

    final metaDir = metaDirForSeries(seriesDirPath);
    await evictCachedImages(seriesDirPath);
    // Clean any old files inside `.kyomi_meta/` before writing the new match
    if (await metaDir.exists()) {
      await metaDir.delete(recursive: true);
    }
    await metaDir.create(recursive: true);

    final metadata = SeriesMetadata(
      anilistId: candidate.anilistId,
      titleRomaji: candidate.titleRomaji,
      titleEnglish: candidate.titleEnglish,
      titleNative: candidate.titleNative,
      synopsis: candidate.synopsis,
      format: candidate.format,
      status: candidate.status,
      season: candidate.season,
      seasonYear: candidate.seasonYear,
      averageScore: candidate.averageScore,
      totalEpisodes: candidate.totalEpisodes,
      studio: candidate.studio,
      genres: candidate.genres,
      coverColorHex: candidate.coverColorHex,
      episodes: aniZip.episodes,
    );

    final metaFile = File(p.join(metaDir.path, _metaFileName));
    await metaFile.writeAsString(jsonEncode(metadata.toJson()));

    final posterUrl = candidate.coverImageUrl ?? aniZip.posterUrl;
    if (posterUrl != null && await seriesDir.exists()) {
      await _downloadFile(
        Uri.parse(posterUrl),
        File(p.join(metaDir.path, _posterFileName)),
      );
    }

    final bannerUrl = candidate.bannerImageUrl ?? aniZip.bannerUrl;
    if (bannerUrl != null && await seriesDir.exists()) {
      await _downloadFile(
        Uri.parse(bannerUrl),
        File(p.join(metaDir.path, _bannerFileName)),
      );
    }
  }

  static Future<({
    Map<int, EpisodeMetaEntry> episodes,
    String? bannerUrl,
    String? posterUrl,
  })> _fetchAniZip(int anilistId) async {
    final episodes = <int, EpisodeMetaEntry>{};
    String? bannerUrl;
    String? posterUrl;

    try {
      final raw = await _httpRequestString(
        Uri.parse('https://api.ani.zip/mappings?anilist_id=$anilistId'),
      );
      if (raw == null) {
        return (episodes: episodes, bannerUrl: null, posterUrl: null);
      }

      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (episodes: episodes, bannerUrl: null, posterUrl: null);
      }

      final epsObj = decoded['episodes'];
      if (epsObj is Map) {
        for (final entry in epsObj.entries) {
          final key = entry.key.toString();
          if (key.startsWith('S') || key.startsWith('s')) continue;
          final epNum = int.tryParse(key);
          if (epNum == null || epNum <= 0 || entry.value is! Map) continue;

          final epData = entry.value as Map;
          final titleObj = epData['title'] is Map ? epData['title'] as Map : const {};
          final rawEn = titleObj['en']?.toString().trim();
          final rawJa = titleObj['ja']?.toString().trim();
          final rawRomaji = titleObj['x-jat']?.toString().trim();

          episodes[epNum] = EpisodeMetaEntry(
            episodeNumber: epNum,
            titleEn: _usefulEpisodeTitle(rawEn),
            titleJa: (rawJa != null && rawJa.isNotEmpty) ? rawJa : null,
            titleRomaji:
                (rawRomaji != null && rawRomaji.isNotEmpty) ? rawRomaji : null,
            airDate: (epData['airDate'] ?? epData['airdate'])?.toString().trim(),
            runtimeMinutes:
                (epData['runtime'] as num?)?.toInt() ??
                (epData['length'] as num?)?.toInt(),
          );
        }
      }

      final images = decoded['images'];
      if (images is List) {
        for (final img in images) {
          if (img is! Map) continue;
          final type = (img['coverType']?.toString() ?? '').toLowerCase();
          final url = img['url']?.toString().trim();
          if (url == null || url.isEmpty) continue;
          if ((type == 'fanart' || type == 'banner') && bannerUrl == null) {
            bannerUrl = url;
          } else if (type == 'poster' && posterUrl == null) {
            posterUrl = url;
          }
        }
      }
    } catch (_) {}

    return (episodes: episodes, bannerUrl: bannerUrl, posterUrl: posterUrl);
  }

  static String? _usefulEpisodeTitle(String? t) {
    if (t == null || t.isEmpty) return null;
    final lower = t.toLowerCase();
    if (lower.startsWith('episode ') &&
        RegExp(r'^s?\d+$').hasMatch(lower.substring(8).trim())) {
      return null;
    }
    return t;
  }

  static String? cleanSynopsis(String? raw) {
    if (raw == null) return null;
    final cleaned = raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\(Source:[^)]*\)\s*$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static Future<String?> _httpRequestString(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 7)
      ..userAgent = 'Kyomi/1.1 (+https://github.com/wantingCat/kyomi-mobile)';
    try {
      final req = await client.openUrl(method, uri);
      headers?.forEach(req.headers.set);
      if (body != null) {
        final bytes = utf8.encode(body);
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final resp = await req.close().timeout(const Duration(seconds: 9));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      return await resp.transform(utf8.decoder).join();
    } catch (_) {
      return null;
    } finally {
      client.close(force: false);
    }
  }

  static Future<void> _downloadFile(Uri uri, File target) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 7)
      ..userAgent = 'Kyomi/1.1 (+https://github.com/wantingCat/kyomi-mobile)';
    final temp = File('${target.path}.tmp');
    try {
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return;

      final sink = temp.openWrite();
      await resp.pipe(sink);
      await sink.close();
      if (await temp.exists() && await temp.length() > 0) {
        await temp.rename(target.path);
      }
    } catch (_) {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } catch (_) {}
      }
    } finally {
      client.close(force: false);
    }
  }
}
