import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import 'episode_matcher.dart';
import 'library_repository.dart';
import 'series_metadata_service.dart';

typedef AniListGraphQlTransport = Future<({int statusCode, String body})?>
    Function(String query, Map<String, dynamic> variables, String token);

class AniListAccountState {
  final bool isConnected;
  final int? userId;
  final String? userName;
  final String? avatarUrl;
  final bool autoSync;
  final String clientId;
  final int queuedScrobbles;

  const AniListAccountState({
    required this.isConnected,
    this.userId,
    this.userName,
    this.avatarUrl,
    this.autoSync = true,
    this.clientId = AniListSyncService.defaultClientId,
    this.queuedScrobbles = 0,
  });
}

/// Lightweight, distraction-free AniList progress tracker with an offline SQLite
/// scrobble queue and strict non-regression protection.
class AniListSyncService {
  static const String defaultClientId = '55550';

  static const String _kToken = 'anilist_token';
  static const String _kUserId = 'anilist_user_id';
  static const String _kUserName = 'anilist_user_name';
  static const String _kAvatarUrl = 'anilist_avatar_url';
  static const String _kAutoSync = 'anilist_auto_sync';
  static const String _kClientId = 'anilist_client_id';

  static bool _flushing = false;
  static AniListGraphQlTransport? _testTransport;

  /// Allows unit tests to intercept GraphQL calls deterministically without network.
  static void setTestTransport(AniListGraphQlTransport? transport) {
    _testTransport = transport;
  }

  static String authorizeUrl({String? clientId}) {
    final cid = (clientId ?? '').trim().isEmpty
        ? defaultClientId
        : clientId!.trim();
    return 'https://anilist.co/api/v2/oauth/authorize?client_id=$cid&response_type=token';
  }

  /// Extracts a clean JWT from raw pasted tokens, `Bearer ...` headers, or full
  /// OAuth redirect URLs (`...#access_token=eyJ...&token_type=Bearer`).
  static String cleanToken(String rawInput) {
    String s = rawInput.trim();
    if (s.isEmpty) return '';

    // Strip surrounding quotes if user copied a JSON string
    if ((s.startsWith('"') && s.endsWith('"')) ||
        (s.startsWith("'") && s.endsWith("'"))) {
      s = s.substring(1, s.length - 1).trim();
    }

    // Check URL fragment or query parameter `access_token=...`
    final tokenParamMatch =
        RegExp(r'(?:[#?&]|^)access_token=([^&\s]+)').firstMatch(s);
    if (tokenParamMatch != null) {
      s = Uri.decodeComponent(tokenParamMatch.group(1)!).trim();
    }

    if (s.toLowerCase().startsWith('bearer ')) {
      s = s.substring(7).trim();
    }

    // Strip any accidental trailing `&token_type=...`
    final ampIdx = s.indexOf('&');
    if (ampIdx > 0) {
      s = s.substring(0, ampIdx).trim();
    }

    return s.replaceAll(RegExp(r'\s+'), '');
  }

  static Future<bool> isConnected() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_kToken);
      final uid = prefs.getInt(_kUserId);
      return token != null && token.isNotEmpty && uid != null && uid > 0;
    } catch (_) {
      return false;
    }
  }

  static Future<int> pendingQueueCount() async {
    final db = await AppDatabase.instance();
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM anilist_scrobble_queue',
    );
    if (rows.isEmpty) return 0;
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  static Future<AniListAccountState> getAccountState() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_kToken);
    final uid = prefs.getInt(_kUserId);
    final connected =
        token != null && token.isNotEmpty && uid != null && uid > 0;
    final queued = await pendingQueueCount();

    return AniListAccountState(
      isConnected: connected,
      userId: connected ? uid : null,
      userName: connected ? prefs.getString(_kUserName) : null,
      avatarUrl: connected ? prefs.getString(_kAvatarUrl) : null,
      autoSync: prefs.getBool(_kAutoSync) ?? true,
      clientId: prefs.getString(_kClientId) ?? defaultClientId,
      queuedScrobbles: queued,
    );
  }

  static Future<void> setAutoSync(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoSync, enabled);
    if (enabled) {
      unawaited(flushQueue());
    }
  }

  static Future<void> setClientId(String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final cleaned = clientId.trim();
    await prefs.setString(
      _kClientId,
      cleaned.isEmpty ? defaultClientId : cleaned,
    );
  }

  /// Verifies [rawTokenOrUrl] via AniList `Viewer` query and persists the session.
  /// Used both by Settings paste-login and 1-click Desktop LAN handoff.
  static Future<AniListAccountState> connectWithToken(
    String rawTokenOrUrl,
  ) async {
    final token = cleanToken(rawTokenOrUrl);
    if (token.isEmpty) {
      throw const FormatException('Please paste a valid AniList token or URL.');
    }

    const viewerQuery = '''
      query {
        Viewer {
          id
          name
          avatar {
            medium
            large
          }
        }
      }
    ''';

    final res = await _postGraphQl(viewerQuery, const {}, token);
    if (res == null || res.statusCode != 200) {
      throw HttpException(
        'AniList authentication failed (HTTP ${res?.statusCode ?? "offline"}).',
      );
    }

    final decoded = jsonDecode(res.body);
    final dataObj = decoded is Map ? decoded['data'] : null;
    final viewer = dataObj is Map ? dataObj['Viewer'] : null;
    if (viewer is! Map) {
      throw const FormatException('Invalid or expired AniList token.');
    }

    final userId = (viewer['id'] as num?)?.toInt() ?? 0;
    final userName = viewer['name']?.toString().trim() ?? '';
    final avatarObj = viewer['avatar'];
    final avatarUrl = avatarObj is Map
        ? (avatarObj['medium'] ?? avatarObj['large'])?.toString()
        : null;

    if (userId <= 0 || userName.isEmpty) {
      throw const FormatException('Could not read AniList Viewer profile.');
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kToken, token);
    await prefs.setInt(_kUserId, userId);
    await prefs.setString(_kUserName, userName);
    if (avatarUrl != null && avatarUrl.isNotEmpty) {
      await prefs.setString(_kAvatarUrl, avatarUrl);
    } else {
      await prefs.remove(_kAvatarUrl);
    }
    if (!prefs.containsKey(_kAutoSync)) {
      await prefs.setBool(_kAutoSync, true);
    }

    unawaited(flushQueue());
    return getAccountState();
  }

  static Future<void> disconnect() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kUserId);
    await prefs.remove(_kUserName);
    await prefs.remove(_kAvatarUrl);
  }

  /// Enqueues an episode completion into `anilist_scrobble_queue` first so
  /// offline completions (plane/train) are persisted safely on disk.
  static Future<void> enqueueScrobble({
    required int anilistId,
    required int episodeNumber,
    int? totalEpisodes,
  }) async {
    if (anilistId <= 0 || episodeNumber < 1) return;
    final db = await AppDatabase.instance();
    await db.insert(
      'anilist_scrobble_queue',
      {
        'anilist_id': anilistId,
        'episode_number': episodeNumber,
        'total_episodes': totalEpisodes,
        'queued_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Called silently from `LibraryRepository.saveWatchProgress` whenever an
  /// episode crosses the 88% completion threshold.
  static Future<void> maybeScrobbleCompletedVideo({
    required String videoPath,
    required int positionMs,
    required int durationMs,
  }) async {
    if (durationMs <= 0 || (positionMs / durationMs) < 0.88) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final autoSync = prefs.getBool(_kAutoSync) ?? true;
      final token = prefs.getString(_kToken);
      final uid = prefs.getInt(_kUserId);
      if (!autoSync || token == null || token.isEmpty || uid == null || uid <= 0) {
        return;
      }
    } catch (_) {
      return;
    }

    final epDouble = EpisodeMatcher.extractEpisodeNumber(videoPath);
    if (epDouble == null || epDouble < 1.0) return;
    if ((epDouble - epDouble.roundToDouble()).abs() > 0.001) return;
    final epNum = epDouble.round();

    final seriesDirPath = p.dirname(videoPath);
    final cached = await SeriesMetadataService.readCached(seriesDirPath);
    final meta = cached.metadata;
    if (meta == null || !meta.hasMatch || meta.anilistId == null) return;

    await enqueueScrobble(
      anilistId: meta.anilistId!,
      episodeNumber: epNum,
      totalEpisodes: meta.totalEpisodes,
    );
    unawaited(flushQueue());
  }

  /// Flushes queued scrobbles to AniList while strictly enforcing non-regression:
  /// if AniList already shows `progress >= episodeNumber` (and isn't `REPEATING`),
  /// the remote entry is NEVER downgraded.
  static Future<int> flushQueue() async {
    if (_flushing) return 0;
    _flushing = true;
    try {
      final SharedPreferences prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } catch (_) {
        return 0;
      }
      final token = prefs.getString(_kToken);
      final userId = prefs.getInt(_kUserId);
      final autoSync = prefs.getBool(_kAutoSync) ?? true;
      if (!autoSync ||
          token == null ||
          token.isEmpty ||
          userId == null ||
          userId <= 0) {
        return 0;
      }

      final db = await AppDatabase.instance();
      final rows = await db.query(
        'anilist_scrobble_queue',
        orderBy: 'anilist_id ASC, episode_number ASC',
      );
      if (rows.isEmpty) return 0;

      // Collapse multiple episodes of the same anime into its highest queued episode
      final highestByMedia = <int, ({int ep, int? total})>{};
      for (final r in rows) {
        final aid = r['anilist_id'] as int;
        final ep = r['episode_number'] as int;
        final total = r['total_episodes'] as int?;
        final prev = highestByMedia[aid];
        if (prev == null || ep >= prev.ep) {
          highestByMedia[aid] = (ep: ep, total: total ?? prev?.total);
        }
      }

      int syncedCount = 0;

      const getEntryGql = r'''
        query ($userId: Int, $mediaId: Int) {
          MediaList(userId: $userId, mediaId: $mediaId) {
            id
            status
            progress
          }
        }
      ''';

      const saveEntryGql = r'''
        mutation ($mediaId: Int, $progress: Int, $status: MediaListStatus) {
          SaveMediaListEntry(mediaId: $mediaId, progress: $progress, status: $status) {
            id
            status
            progress
          }
        }
      ''';

      for (final entry in highestByMedia.entries) {
        final mediaId = entry.key;
        final targetEp = entry.value.ep;
        final totalEps = entry.value.total;

        final checkRes = await _postGraphQl(
          getEntryGql,
          {'userId': userId, 'mediaId': mediaId},
          token,
        );
        // Network/offline error -> keep queued for next retry!
        if (checkRes == null) break;
        if (checkRes.statusCode >= 500 || checkRes.statusCode == 429) break;

        Map<String, dynamic>? existingMediaList;
        if (checkRes.statusCode == 200 || checkRes.statusCode == 404) {
          try {
            final parsed = jsonDecode(checkRes.body);
            if (parsed is Map) {
              final ml = parsed['data']?['MediaList'];
              if (ml is Map) {
                existingMediaList = Map<String, dynamic>.from(ml);
              } else {
                // Verify if errors is simply AniList's 404 "Not Found." for a new entry
                final errors = parsed['errors'];
                final isNotFound = errors is List &&
                    errors.any(
                      (e) =>
                          e is Map &&
                          ((e['status'] == 404) ||
                              (e['message']
                                      ?.toString()
                                      .toLowerCase()
                                      .contains('not found') ??
                                  false)),
                    );
                if (!isNotFound && checkRes.statusCode != 200) {
                  continue;
                }
              }
            }
          } catch (_) {
            continue;
          }
        } else {
          continue;
        }

        final remoteProgress =
            (existingMediaList?['progress'] as num?)?.toInt() ?? 0;
        final remoteStatus = existingMediaList?['status']?.toString();

        // Safety Rule: Never regress remote progress!
        if (existingMediaList != null &&
            remoteProgress >= targetEp &&
            remoteStatus != 'REPEATING') {
          await db.delete(
            'anilist_scrobble_queue',
            where: 'anilist_id = ? AND episode_number <= ?',
            whereArgs: [mediaId, targetEp],
          );
          continue;
        }

        final String nextStatus;
        if (remoteStatus == 'REPEATING') {
          nextStatus = 'REPEATING';
        } else if (totalEps != null && totalEps > 0 && targetEp >= totalEps) {
          nextStatus = 'COMPLETED';
        } else if (remoteStatus == null ||
            remoteStatus == 'PLANNING' ||
            remoteStatus == 'PAUSED') {
          nextStatus = 'CURRENT';
        } else {
          nextStatus = remoteStatus;
        }

        final vars = <String, dynamic>{
          'mediaId': mediaId,
          'progress': targetEp,
          'status': nextStatus,
        };

        final saveRes = await _postGraphQl(saveEntryGql, vars, token);
        if (saveRes != null && saveRes.statusCode == 200) {
          try {
            final savedJson = jsonDecode(saveRes.body);
            if (savedJson is Map &&
                savedJson['data']?['SaveMediaListEntry'] != null) {
              await db.delete(
                'anilist_scrobble_queue',
                where: 'anilist_id = ? AND episode_number <= ?',
                whereArgs: [mediaId, targetEp],
              );
              syncedCount++;
            }
          } catch (_) {}
        }
      }

      return syncedCount;
    } finally {
      _flushing = false;
    }
  }

  /// Batch-fetches AniList progress for series currently on-device and marks
  /// episodes `<= remoteProgress` completed locally if they have 0 local progress.
  static Future<int> pullRemoteProgressForLocalLibrary() async {
    await flushQueue();

    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_kToken);
    final userId = prefs.getInt(_kUserId);
    if (token == null || token.isEmpty || userId == null || userId <= 0) {
      return 0;
    }

    final snap = await LibraryRepository.scanLibrary();
    final foldersByAnilistId = <int, List<SeriesFolder>>{};
    for (final s in snap.seriesList) {
      final aid = s.metadata?.anilistId;
      if (aid != null && aid > 0) {
        foldersByAnilistId.putIfAbsent(aid, () => []).add(s);
      }
    }
    if (foldersByAnilistId.isEmpty) return 0;

    const pullGql = r'''
      query ($userId: Int, $mediaIds: [Int]) {
        Page(page: 1, perPage: 50) {
          mediaList(userId: $userId, mediaId_in: $mediaIds, type: ANIME) {
            mediaId
            progress
            status
          }
        }
      }
    ''';

    final res = await _postGraphQl(
      pullGql,
      {
        'userId': userId,
        'mediaIds': foldersByAnilistId.keys.toList(),
      },
      token,
    );
    if (res == null || res.statusCode != 200) return 0;

    int markedCount = 0;
    try {
      final decoded = jsonDecode(res.body);
      final dataMap = decoded is Map ? decoded['data'] : null;
      final pageMap = dataMap is Map ? dataMap['Page'] : null;
      final list = pageMap is Map ? pageMap['mediaList'] : null;
      if (list is! List) return 0;

      for (final item in list) {
        if (item is! Map) continue;
        final mediaId = (item['mediaId'] as num?)?.toInt();
        final remoteProg = (item['progress'] as num?)?.toInt() ?? 0;
        if (mediaId == null || remoteProg <= 0) continue;

        final folders = foldersByAnilistId[mediaId] ?? const [];
        for (final folder in folders) {
          for (final ep in folder.episodes) {
            final epNum = ep.episodeNumber;
            if (epNum == null || epNum < 1) continue;
            if ((epNum - epNum.roundToDouble()).abs() > 0.001) continue;
            if (epNum.round() <= remoteProg &&
                ep.watchedPositionMs == 0 &&
                !ep.isCompleted) {
              final dur = ep.totalDurationMs > 0 ? ep.totalDurationMs : 1;
              await LibraryRepository.saveWatchProgress(
                videoPath: ep.videoPath,
                positionMs: dur,
                durationMs: dur,
                triggerAniListScrobble: false,
              );
              markedCount++;
            }
          }
        }
      }
    } catch (_) {}

    return markedCount;
  }

  static Future<({int statusCode, String body})?> _postGraphQl(
    String query,
    Map<String, dynamic> variables,
    String token,
  ) async {
    if (_testTransport != null) {
      return _testTransport!(query, variables, token);
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'Kyomi/1.2 (+https://github.com/wantingCat/kyomi-mobile)';
    try {
      final req = await client.postUrl(Uri.parse('https://graphql.anilist.co'));
      req.headers.set('content-type', 'application/json');
      req.headers.set('accept', 'application/json');
      req.headers.set('authorization', 'Bearer $token');
      final payload = utf8.encode(
        jsonEncode({'query': query, 'variables': variables}),
      );
      req.contentLength = payload.length;
      req.add(payload);

      final resp = await req.close().timeout(const Duration(seconds: 10));
      final body = await resp.transform(utf8.decoder).join();
      return (statusCode: resp.statusCode, body: body);
    } catch (_) {
      return null;
    } finally {
      client.close(force: false);
    }
  }
}
