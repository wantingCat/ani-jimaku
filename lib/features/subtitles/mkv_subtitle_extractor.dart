import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'subtitle_models.dart';

class EmbeddedSubtitleTrackInfo {
  final int trackNumber;
  final String codecId;
  final String language;
  final String name;
  final bool isZlibCompressed;
  final bool isForced;
  final bool isDefault;

  const EmbeddedSubtitleTrackInfo({
    required this.trackNumber,
    required this.codecId,
    required this.language,
    required this.name,
    this.isZlibCompressed = false,
    this.isForced = false,
    this.isDefault = true,
  });

  bool get isTextTrack =>
      codecId.startsWith('S_TEXT/') || codecId == 'S_UTF8' || codecId == 'S_ASS' || codecId == 'S_SSA';

  bool get isJapanese {
    final l = language.toLowerCase();
    final n = name.toLowerCase();
    return l.startsWith('ja') ||
        l.startsWith('jpn') ||
        n.contains('japan') ||
        n.contains('日本語');
  }

  bool get isEnglish {
    final l = language.toLowerCase();
    final n = name.toLowerCase();
    return l.startsWith('en') || n.contains('english');
  }

  bool get isSignsOnly {
    if (isForced) return true;
    final n = name.toLowerCase();
    return n.contains('s&s') ||
        n.contains('s & s') ||
        n.contains('sign') ||
        n.contains('song') ||
        n.contains('forced') ||
        n.contains('typeset') ||
        n.contains('karaoke');
  }

  String get displayLabel {
    final parts = <String>[
      if (name.isNotEmpty) name,
      if (isForced && !name.toLowerCase().contains('forced')) '(Forced)',
      if (language.isNotEmpty) '[${language.toUpperCase()}]',
      '(#$trackNumber)',
    ];
    return parts.join(' ');
  }
}

class ExtractedMkvSubtitles {
  final List<EmbeddedSubtitleTrackInfo> tracks;
  final Map<int, List<SubtitleCue>> cuesByTrack;

  const ExtractedMkvSubtitles({
    required this.tracks,
    required this.cuesByTrack,
  });
}

/// Fast, zero-dependency streaming EBML / Matroska (`.mkv` / `.webm`) text
/// subtitle demuxer. Runs in a background `Isolate` (`compute`), seeking past
/// video/audio blocks in `O(blocks)` without buffering video frames in memory.
class MkvSubtitleExtractor {
  static final RegExp _earlyDistributorBumperRe = RegExp(
    r'\b(netflix|crunchyroll|aniplex|funimation|hidive)\b',
    caseSensitive: false,
  );

  static bool isEarlyBumperCue(int startMs, String plainText) {
    if (startMs > 20000) return false;
    return _earlyDistributorBumperRe.hasMatch(plainText);
  }

  /// Counts deduplicated spoken dialogue cues (`!c.isSignOrSong`), collapsing
  /// simultaneous `<40ms` ASS typesetting/animation frames into a single event.
  static int countUniqueDialogueCues(List<SubtitleCue> cues) {
    if (cues.isEmpty) return 0;
    int count = 0;
    int? lastStartMs;
    for (final c in cues) {
      if (c.isSignOrSong || isEarlyBumperCue(c.startMs, c.plainText)) continue;
      if (lastStartMs == null || (c.startMs - lastStartMs).abs() >= 40) {
        count++;
        lastStartMs = c.startMs;
      }
    }
    return count;
  }

  /// Selects the best spoken dialogue reference track (for Peek EN & Auto-Retime),
  /// strictly excluding `FlagForced` / `S&S` / `Signs & Songs` tracks first and
  /// ranking candidates by deduplicated spoken dialogue cue density.
  static EmbeddedSubtitleTrackInfo? selectBestReferenceTrack(
    ExtractedMkvSubtitles extracted,
  ) {
    if (extracted.tracks.isEmpty) return null;

    EmbeddedSubtitleTrackInfo? pickDensest(
      Iterable<EmbeddedSubtitleTrackInfo> candidates, {
      int minDialogueCues = 1,
    }) {
      EmbeddedSubtitleTrackInfo? best;
      int bestCount = minDialogueCues - 1;
      for (final t in candidates) {
        final cues = extracted.cuesByTrack[t.trackNumber] ?? const [];
        final count = countUniqueDialogueCues(cues);
        if (count > bestCount) {
          bestCount = count;
          best = t;
        }
      }
      return best;
    }

    // 1. Non-forced, non-signs English dialogue tracks ranked by spoken cue count
    final enDialogue = pickDensest(
      extracted.tracks.where((t) => t.isEnglish && !t.isForced && !t.isSignsOnly),
    );
    if (enDialogue != null) return enDialogue;

    // 2. Non-forced, non-signs non-Japanese dialogue tracks (e.g. untagged [UND] full dialogue)
    final nonJpDialogue = pickDensest(
      extracted.tracks.where((t) => !t.isJapanese && !t.isForced && !t.isSignsOnly),
    );
    if (nonJpDialogue != null) return nonJpDialogue;

    // 3. Fallback only if an MKV mis-flagged its sole full English dialogue track as forced
    return pickDensest(
      extracted.tracks.where((t) => t.isEnglish),
      minDialogueCues: 25,
    );
  }

  static Future<ExtractedMkvSubtitles> extractFromFile(String filePath) async {
    final lower = filePath.toLowerCase();
    if (!lower.endsWith('.mkv') && !lower.endsWith('.webm')) {
      return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
    }
    if (!await File(filePath).exists()) {
      return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
    }
    return compute(_extractSync, filePath);
  }

  static ExtractedMkvSubtitles _extractSync(String filePath) {
    final raf = File(filePath).openSync(mode: FileMode.read);
    try {
      final fileLen = raf.lengthSync();
      if (fileLen < 32) {
        return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
      }

      // Verify EBML magic 0x1A45DFA3
      final headerId = _readElementId(raf, fileLen);
      if (headerId != 0x1A45DFA3) {
        return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
      }
      final headerSize = _readElementSize(raf, fileLen);
      if (headerSize == null) {
        return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
      }
      raf.setPositionSync(raf.positionSync() + headerSize);

      // Locate Segment 0x18538067
      int? segEnd;
      while (raf.positionSync() < fileLen) {
        final id = _readElementId(raf, fileLen);
        final sz = _readElementSize(raf, fileLen);
        if (id == null || sz == null) break;
        if (id == 0x18538067) {
          segEnd = sz < 0 ? fileLen : (raf.positionSync() + sz).clamp(0, fileLen);
          break;
        }
        if (sz < 0) break;
        raf.setPositionSync(raf.positionSync() + sz);
      }

      if (segEnd == null) {
        return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
      }

      int timestampScaleNs = 1000000; // Default 1ms per tick
      final tracks = <EmbeddedSubtitleTrackInfo>[];
      final segStartPos = raf.positionSync();

      // Pass 1: Scan top-level Segment elements for Info & Tracks (fseek past Clusters in <2ms
      // so even MKVs with Tracks written at the end of the file are found!)
      while (raf.positionSync() < segEnd) {
        final elemId = _readElementId(raf, segEnd);
        final elemSize = _readElementSize(raf, segEnd);
        if (elemId == null || elemSize == null) break;
        final elemStart = raf.positionSync();
        final elemEnd = elemSize < 0
            ? segEnd
            : (elemStart + elemSize).clamp(0, segEnd);

        if (elemId == 0x1549A966) {
          timestampScaleNs = _parseInfoScale(raf, elemEnd);
        } else if (elemId == 0x1654AE6B && tracks.isEmpty) {
          tracks.addAll(_parseSubtitleTracks(raf, elemEnd));
        }
        if (elemSize < 0) break;
        raf.setPositionSync(elemEnd);
      }

      final rawCues = <int, List<SubtitleCue>>{};
      final zlibTracks = <int>{};
      for (final t in tracks) {
        if (t.isTextTrack) {
          rawCues[t.trackNumber] = <SubtitleCue>[];
          if (t.isZlibCompressed) zlibTracks.add(t.trackNumber);
        }
      }
      if (rawCues.isEmpty) {
        return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
      }

      // Pass 2: Extract subtitle blocks from Clusters
      raf.setPositionSync(segStartPos);
      while (raf.positionSync() < segEnd) {
        final elemId = _readElementId(raf, segEnd);
        final elemSize = _readElementSize(raf, segEnd);
        if (elemId == null || elemSize == null) break;
        final elemStart = raf.positionSync();
        final elemEnd = elemSize < 0
            ? segEnd
            : (elemStart + elemSize).clamp(0, segEnd);

        if (elemId == 0x1F43B675) {
          _parseCluster(raf, elemEnd, timestampScaleNs, rawCues, zlibTracks);
        }

        if (elemSize < 0) break;
        raf.setPositionSync(elemEnd);
      }

      // Sort & index cues per track
      final finalized = <int, List<SubtitleCue>>{};
      for (final entry in rawCues.entries) {
        final list = entry.value..sort((a, b) => a.startMs.compareTo(b.startMs));
        final indexed = <SubtitleCue>[];
        for (int i = 0; i < list.length; i++) {
          final c = list[i];
          // Fill fallback duration if SimpleBlock had 0 duration
          int endMs = c.endMs;
          if (endMs <= c.startMs) {
            final nextStart = i + 1 < list.length ? list[i + 1].startMs : c.startMs + 2800;
            endMs = (c.startMs + 2800).clamp(c.startMs + 400, nextStart);
          }
          indexed.add(
            SubtitleCue(
              index: i,
              startMs: c.startMs,
              endMs: endMs,
              rawText: c.rawText,
              plainText: c.plainText,
              isSignOrSong: c.isSignOrSong,
            ),
          );
        }
        finalized[entry.key] = indexed;
      }

      return ExtractedMkvSubtitles(
        tracks: tracks.where((t) => t.isTextTrack).toList(),
        cuesByTrack: finalized,
      );
    } catch (_) {
      return const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
    } finally {
      raf.closeSync();
    }
  }

  static int _parseInfoScale(RandomAccessFile raf, int endPos) {
    int scale = 1000000;
    while (raf.positionSync() < endPos) {
      final id = _readElementId(raf, endPos);
      final sz = _readElementSize(raf, endPos);
      if (id == null || sz == null || sz < 0) break;
      final next = raf.positionSync() + sz;
      if (id == 0x2AD7B1 && sz <= 8) {
        scale = _readUint(raf, sz);
      }
      raf.setPositionSync(next);
    }
    return scale > 0 ? scale : 1000000;
  }

  static List<EmbeddedSubtitleTrackInfo> _parseSubtitleTracks(
    RandomAccessFile raf,
    int endPos,
  ) {
    final result = <EmbeddedSubtitleTrackInfo>[];
    while (raf.positionSync() < endPos) {
      final id = _readElementId(raf, endPos);
      final sz = _readElementSize(raf, endPos);
      if (id == null || sz == null || sz < 0) break;
      final entryEnd = raf.positionSync() + sz;

      if (id == 0xAE) {
        // TrackEntry
        int trackNum = 0;
        int trackType = 0;
        String codecId = '';
        String lang = 'und';
        String langBcp = '';
        String name = '';
        bool isZlib = false;
        bool isDefault = true;
        bool isForced = false;

        while (raf.positionSync() < entryEnd) {
          final subId = _readElementId(raf, entryEnd);
          final subSz = _readElementSize(raf, entryEnd);
          if (subId == null || subSz == null || subSz < 0) break;
          final subEnd = raf.positionSync() + subSz;

          if (subId == 0xD7 && subSz <= 8) {
            trackNum = _readUint(raf, subSz);
          } else if (subId == 0x83 && subSz <= 8) {
            trackType = _readUint(raf, subSz);
          } else if (subId == 0x88 && subSz <= 8) {
            isDefault = _readUint(raf, subSz) != 0;
          } else if (subId == 0x55AA && subSz <= 8) {
            isForced = _readUint(raf, subSz) != 0;
          } else if (subId == 0x86 && subSz <= 64) {
            codecId = _readString(raf, subSz);
          } else if (subId == 0x22B59C && subSz <= 32) {
            lang = _readString(raf, subSz);
          } else if (subId == 0x22B59D && subSz <= 32) {
            langBcp = _readString(raf, subSz);
          } else if (subId == 0x536E && subSz <= 256) {
            name = _readString(raf, subSz);
          } else if (subId == 0x6D80) {
            // ContentEncodings -> check for zlib compression (ContentCompAlgo == 0)
            isZlib = _checkZlibEncoding(raf, subEnd);
          }
          raf.setPositionSync(subEnd);
        }

        // 0x11 == 17 == Subtitle track
        if (trackType == 0x11 && trackNum > 0) {
          result.add(
            EmbeddedSubtitleTrackInfo(
              trackNumber: trackNum,
              codecId: codecId,
              language: langBcp.isNotEmpty ? langBcp : lang,
              name: name,
              isZlibCompressed: isZlib,
              isForced: isForced,
              isDefault: isDefault,
            ),
          );
        }
      }
      raf.setPositionSync(entryEnd);
    }
    return result;
  }

  static bool _checkZlibEncoding(RandomAccessFile raf, int endPos) {
    // Inside ContentEncodings (0x6D80) -> ContentEncoding (0x6240) -> ContentCompression (0x5034)
    // If ContentCompression exists without ContentCompAlgo (0x4254), Matroska default is 0 (zlib)!
    bool foundCompression = false;
    int compAlgo = 0;
    while (raf.positionSync() < endPos) {
      final id = _readElementId(raf, endPos);
      final sz = _readElementSize(raf, endPos);
      if (id == null || sz == null || sz < 0) break;
      final subEnd = raf.positionSync() + sz;
      if (id == 0x6240 || id == 0x5034) {
        if (id == 0x5034) foundCompression = true;
        // Descend into master element
        continue;
      } else if (id == 0x4254 && sz <= 8) {
        compAlgo = _readUint(raf, sz);
      }
      raf.setPositionSync(subEnd);
    }
    return foundCompression && compAlgo == 0;
  }

  static void _parseCluster(
    RandomAccessFile raf,
    int clusterEnd,
    int scaleNs,
    Map<int, List<SubtitleCue>> cuesOut,
    Set<int> zlibTracks,
  ) {
    int clusterTimeTicks = 0;

    while (raf.positionSync() < clusterEnd) {
      final id = _readElementId(raf, clusterEnd);
      final sz = _readElementSize(raf, clusterEnd);
      if (id == null || sz == null) break;
      final elemStart = raf.positionSync();
      final elemEnd = sz < 0
          ? clusterEnd
          : (elemStart + sz).clamp(0, clusterEnd);

      if (id == 0xE7 && sz > 0 && sz <= 8) {
        // Cluster Timestamp
        clusterTimeTicks = _readUint(raf, sz);
      } else if (id == 0xA3 && sz > 4) {
        // SimpleBlock
        _inspectBlock(
          raf,
          elemEnd,
          clusterTimeTicks,
          0,
          scaleNs,
          cuesOut,
          zlibTracks,
        );
      } else if (id == 0xA0 && sz > 4) {
        // BlockGroup (contains Block 0xA1 + BlockDuration 0x9B)
        int? blockPos;
        int? blockEnd;
        int blockDurationTicks = 0;

        while (raf.positionSync() < elemEnd) {
          final bgId = _readElementId(raf, elemEnd);
          final bgSz = _readElementSize(raf, elemEnd);
          if (bgId == null || bgSz == null || bgSz < 0) break;
          final bgSubEnd = raf.positionSync() + bgSz;
          if (bgId == 0xA1) {
            blockPos = raf.positionSync();
            blockEnd = bgSubEnd;
          } else if (bgId == 0x9B && bgSz <= 8) {
            blockDurationTicks = _readUint(raf, bgSz);
          }
          raf.setPositionSync(bgSubEnd);
        }

        if (blockPos != null && blockEnd != null) {
          raf.setPositionSync(blockPos);
          _inspectBlock(
            raf,
            blockEnd,
            clusterTimeTicks,
            blockDurationTicks,
            scaleNs,
            cuesOut,
            zlibTracks,
          );
        }
      }

      raf.setPositionSync(elemEnd);
    }
  }

  static void _inspectBlock(
    RandomAccessFile raf,
    int blockEnd,
    int clusterTimeTicks,
    int durationTicks,
    int scaleNs,
    Map<int, List<SubtitleCue>> cuesOut,
    Set<int> zlibTracks,
  ) {
    final trackNum = _readElementSize(raf, blockEnd);
    if (trackNum == null || !cuesOut.containsKey(trackNum)) {
      // Video/Audio frame -> skip immediately without reading bytes!
      return;
    }
    if (raf.positionSync() + 3 > blockEnd) return;
    final header = raf.readSync(3);
    int relTicks = (header[0] << 8) | header[1];
    if ((relTicks & 0x8000) != 0) relTicks -= 0x10000;

    final payloadLen = blockEnd - raf.positionSync();
    if (payloadLen <= 0 || payloadLen > 65536) return;
    List<int> bytes = raf.readSync(payloadLen);
    if (zlibTracks.contains(trackNum) ||
        (bytes.length >= 2 && bytes[0] == 0x78 && (bytes[1] == 0x9C || bytes[1] == 0xDA || bytes[1] == 0x01))) {
      try {
        bytes = zlib.decode(bytes);
      } catch (_) {}
    }
    final rawStr = utf8.decode(bytes, allowMalformed: true).replaceAll('\x00', '').trim();
    if (rawStr.isEmpty) return;

    final startMs = ((clusterTimeTicks + relTicks) * scaleNs) ~/ 1000000;
    final durMs = (durationTicks * scaleNs) ~/ 1000000;
    final endMs = durMs > 0 ? startMs + durMs : startMs;

    final clampedStart = startMs < 0 ? 0 : startMs;
    final clampedEnd = endMs < 0 ? 0 : endMs;

    // Matroska S_TEXT/ASS block format: ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
    final parsed = _decodeMkvSubBlock(rawStr);
    if (parsed.plainText.isEmpty) return;

    cuesOut[trackNum]!.add(
      SubtitleCue(
        index: 0,
        startMs: clampedStart,
        endMs: clampedEnd,
        rawText: parsed.rawText,
        plainText: parsed.plainText,
        isSignOrSong:
            parsed.isSignOrSong || isEarlyBumperCue(clampedStart, parsed.plainText),
      ),
    );
  }

  static ({String rawText, String plainText, bool isSignOrSong}) _decodeMkvSubBlock(
    String blockText,
  ) {
    // Check if Matroska ASS block (starts with digits + comma, at least 8 commas)
    if (RegExp(r'^\d+,').hasMatch(blockText)) {
      int commaCount = 0;
      int pos = 0;
      final cols = <String>[];
      while (commaCount < 8 && pos < blockText.length) {
        final idx = blockText.indexOf(',', pos);
        if (idx == -1) break;
        cols.add(blockText.substring(pos, idx));
        pos = idx + 1;
        commaCount++;
      }
      if (commaCount == 8) {
        final style = cols[2].toLowerCase();
        final effect = cols[7].toLowerCase();
        final dialogue = blockText.substring(pos);
        if (RegExp(r'\{\\[^}]*\\p[1-9]').hasMatch(dialogue)) {
          return (rawText: '', plainText: '', isSignOrSong: true);
        }
        final hasPos =
            RegExp(r'\{\\[^}]*\\(pos|move|org)\(').hasMatch(dialogue);
        final isSignStyle = style.contains('sign') ||
            style.contains('title') ||
            style.contains('op') ||
            style.contains('ed') ||
            style.contains('kara') ||
            style.contains('song') ||
            effect.contains('kara');
        final cleaned = dialogue
            .replaceAll(RegExp(r'\{[^}]*\}'), '')
            .replaceAll(r'\N', '\n')
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\h', ' ')
            .trim();
        final plain = cleaned.replaceAll(RegExp(r'<[^>]+>'), '').trim();
        return (
          rawText: cleaned,
          plainText: plain,
          isSignOrSong: hasPos || isSignStyle || plain.startsWith('♪'),
        );
      }
    }

    final cleaned = blockText
        .replaceAll(RegExp(r'\{[^}]*\}'), '')
        .replaceAll(r'\N', '\n')
        .trim();
    final plain = cleaned.replaceAll(RegExp(r'<[^>]+>'), '').trim();
    return (
      rawText: cleaned,
      plainText: plain,
      isSignOrSong: plain.startsWith('♪') || plain.endsWith('♪'),
    );
  }

  static int? _readElementId(RandomAccessFile raf, int limit) {
    if (raf.positionSync() >= limit) return null;
    final first = raf.readByteSync();
    if (first <= 0) return null;
    int len = 1;
    int mask = 0x80;
    while (len <= 4 && (first & mask) == 0) {
      len++;
      mask >>= 1;
    }
    if (len > 4 || raf.positionSync() + (len - 1) > limit) return null;
    int val = first;
    for (int i = 1; i < len; i++) {
      val = (val << 8) | raf.readByteSync();
    }
    return val;
  }

  static int? _readElementSize(RandomAccessFile raf, int limit) {
    if (raf.positionSync() >= limit) return null;
    final first = raf.readByteSync();
    if (first <= 0) return null;
    int len = 1;
    int mask = 0x80;
    while (len <= 8 && (first & mask) == 0) {
      len++;
      mask >>= 1;
    }
    if (len > 8 || raf.positionSync() + (len - 1) > limit) return null;
    int val = first & (mask - 1);
    bool allOnes = val == (mask - 1);
    for (int i = 1; i < len; i++) {
      final b = raf.readByteSync();
      if (b != 0xFF) allOnes = false;
      val = (val << 8) | b;
    }
    // Unknown/indefinite EBML size (e.g. live Segment)
    if (allOnes) return -1;
    return val;
  }

  static int _readUint(RandomAccessFile raf, int len) {
    if (len <= 0) return 0;
    final bytes = raf.readSync(len);
    int v = 0;
    for (final b in bytes) {
      v = (v << 8) | b;
    }
    return v;
  }

  static String _readString(RandomAccessFile raf, int len) {
    if (len <= 0) return '';
    final bytes = Uint8List.fromList(raf.readSync(len));
    int end = bytes.length;
    while (end > 0 && bytes[end - 1] == 0) {
      end--;
    }
    return utf8.decode(bytes.sublist(0, end), allowMalformed: true).trim();
  }
}
