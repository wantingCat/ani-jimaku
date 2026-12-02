import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'subtitle_models.dart';

class SubtitleParser {
  /// Reads a subtitle file resiliently across UTF-8, UTF-16 LE/BE, and
  /// malformed byte sequences so `FileSystemException` never aborts loading.
  static Future<String> readSubtitleFile(File file) async {
    final bytes = await file.readAsBytes();
    return decodeSubtitleBytes(bytes);
  }

  static String decodeSubtitleBytes(Uint8List bytes) {
    if (bytes.isEmpty) return '';

    // UTF-8 BOM
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }

    // UTF-16 LE BOM (FF FE)
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16Le(bytes.sublist(2));
    }

    // UTF-16 BE BOM (FE FF)
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16Be(bytes.sublist(2));
    }

    // Heuristic for BOM-less UTF-16 LE / BE
    if (bytes.length >= 8) {
      if (bytes[1] == 0x00 && bytes[3] == 0x00 && bytes[0] != 0x00) {
        return _decodeUtf16Le(bytes);
      }
      if (bytes[0] == 0x00 && bytes[2] == 0x00 && bytes[1] != 0x00) {
        return _decodeUtf16Be(bytes);
      }
    }

    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _decodeUtf16Le(Uint8List bytes) {
    final len = bytes.length & ~1;
    final codeUnits = Uint16List(len >> 1);
    for (int i = 0; i < len; i += 2) {
      codeUnits[i >> 1] = bytes[i] | (bytes[i + 1] << 8);
    }
    return String.fromCharCodes(codeUnits);
  }

  static String _decodeUtf16Be(Uint8List bytes) {
    final len = bytes.length & ~1;
    final codeUnits = Uint16List(len >> 1);
    for (int i = 0; i < len; i += 2) {
      codeUnits[i >> 1] = (bytes[i] << 8) | bytes[i + 1];
    }
    return String.fromCharCodes(codeUnits);
  }

  /// Parses `.srt`, `.vtt`, or `.ass`/`.ssa` content into sorted [SubtitleCue]s.
  /// Ported directly from Kura's `src-tauri/src/subtitles.rs` line-by-line
  /// scanner so real-world Jimaku / Kitsunekko / Netflix files with 1–3 digit
  /// milliseconds, WebVTT headers, cue settings, or missing blank lines parse 100%.
  static List<SubtitleCue> parse(String content, {String? fileName}) {
    final cleaned = content.replaceFirst('\uFEFF', '');
    final lowerName = (fileName ?? '').toLowerCase();

    final looksLikeAss = lowerName.endsWith('.ass') ||
        lowerName.endsWith('.ssa') ||
        cleaned.contains('[Script Info]') ||
        cleaned.contains('[Events]') ||
        RegExp(r'^\s*Dialogue\s*:', multiLine: true, caseSensitive: false)
            .hasMatch(cleaned);

    if (looksLikeAss) {
      final assCues = _parseAss(cleaned);
      if (assCues.isNotEmpty) return assCues;
    }
    return _parseSrtOrVttLineByLine(cleaned);
  }

  /// Exports a list of [SubtitleCue]s back to `.srt` format (e.g. after Auto-Retime).
  static String toSrt(List<SubtitleCue> cues) {
    final sb = StringBuffer();
    for (int i = 0; i < cues.length; i++) {
      final c = cues[i];
      sb.writeln(i + 1);
      sb.writeln('${_formatSrtTime(c.startMs)} --> ${_formatSrtTime(c.endMs)}');
      sb.writeln(c.rawText.trim());
      sb.writeln();
    }
    return sb.toString();
  }

  static String _formatSrtTime(int ms) {
    final clamped = ms < 0 ? 0 : ms;
    final h = clamped ~/ 3600000;
    final m = (clamped % 3600000) ~/ 60000;
    final s = (clamped % 60000) ~/ 1000;
    final milli = clamped % 1000;
    return '${h.toString().padLeft(2, '0')}:'
        '${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')},'
        '${milli.toString().padLeft(3, '0')}';
  }

  /// Parses `HH:MM:SS,mmm`, `HH:MM:SS.mmm`, `MM:SS.mmm`, `HH:MM:SS.m` (1–3 digits),
  /// or `HH:MM:SS` (0 fractional digits), ignoring trailing cue attributes/notes.
  static int? parseSrtVttTimestamp(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final parts = s.split(':');
    int h = 0;
    int m = 0;
    String secPart;

    if (parts.length == 3) {
      final ph = int.tryParse(parts[0].trim());
      final pm = int.tryParse(parts[1].trim());
      if (ph == null || pm == null) return null;
      h = ph;
      m = pm;
      secPart = parts[2].trim();
    } else if (parts.length == 2) {
      final pm = int.tryParse(parts[0].trim());
      if (pm == null) return null;
      m = pm;
      secPart = parts[1].trim();
    } else {
      return null;
    }

    final sepMatch = RegExp(r'^(\d+)(?:[,.](\d+))?').firstMatch(secPart);
    if (sepMatch == null) return null;
    final sec = int.tryParse(sepMatch.group(1)!);
    if (sec == null) return null;

    int msNorm = 0;
    final frac = sepMatch.group(2);
    if (frac != null && frac.isNotEmpty) {
      final digits = frac.length > 3 ? frac.substring(0, 3) : frac;
      final parsedFrac = int.tryParse(digits) ?? 0;
      if (digits.length == 1) {
        msNorm = parsedFrac * 100;
      } else if (digits.length == 2) {
        msNorm = parsedFrac * 10;
      } else {
        msNorm = parsedFrac;
      }
    }

    return h * 3600000 + m * 60000 + sec * 1000 + msNorm;
  }

  /// Line-by-line `-->` scanner ported from Kura (`subtitles.rs`).
  static List<SubtitleCue> _parseSrtOrVttLineByLine(String text) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final cues = <SubtitleCue>[];
    int idx = 0;
    int i = 0;

    while (i < lines.length) {
      final line = lines[i];
      i++;
      final arrowIdx = line.indexOf('-->');
      if (arrowIdx == -1) continue;

      final left = line.substring(0, arrowIdx).trim();
      final rightFull = line.substring(arrowIdx + 3).trim();
      final rightTimeToken = rightFull.split(RegExp(r'\s+')).first;

      final startMs = parseSrtVttTimestamp(left);
      final endMs = parseSrtVttTimestamp(rightTimeToken);
      if (startMs == null || endMs == null || endMs <= startMs) {
        continue;
      }

      final textLines = <String>[];
      while (i < lines.length) {
        final peek = lines[i];
        final peekTrim = peek.trim();
        if (peekTrim.isEmpty || peek.contains('-->')) {
          break;
        }
        // If single-newline SRT has a bare cue sequence number right before a timestamp line, stop!
        if (RegExp(r'^\d+$').hasMatch(peekTrim) &&
            i + 1 < lines.length &&
            lines[i + 1].contains('-->')) {
          break;
        }
        textLines.add(peekTrim);
        i++;
      }

      final raw = textLines
          .join('\n')
          .replaceAll(r'\N', '\n')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\h', ' ')
          .trim();
      if (raw.isEmpty) continue;

      final plain = stripFormatting(raw);
      if (plain.isEmpty) continue;

      final isSong = plain.startsWith('♪') || plain.endsWith('♪');
      cues.add(
        SubtitleCue(
          index: idx++,
          startMs: startMs,
          endMs: endMs,
          rawText: raw,
          plainText: plain,
          isSignOrSong: isSong,
        ),
      );
    }

    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    return _reindexCues(cues);
  }

  static List<SubtitleCue> _parseAss(String text) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    List<String> formatCols = [
      'layer',
      'start',
      'end',
      'style',
      'name',
      'marginl',
      'marginr',
      'marginv',
      'effect',
      'text',
    ];

    int startCol = 1;
    int endCol = 2;
    int styleCol = 3;
    int effectCol = 8;
    int textCol = 9;
    bool inEvents = false;
    bool sawSections = false;

    final cues = <SubtitleCue>[];
    int idx = 0;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith(';')) continue;

      if (line.startsWith('[') && line.endsWith(']')) {
        sawSections = true;
        inEvents = line.toLowerCase().contains('events');
        continue;
      }

      if (sawSections && !inEvents && !line.toLowerCase().startsWith('dialogue:')) {
        continue;
      }

      if (line.toLowerCase().startsWith('format:') && (inEvents || !sawSections)) {
        final cols = line
            .substring(7)
            .split(',')
            .map((s) => s.trim().toLowerCase())
            .toList();
        if (cols.contains('start') && cols.contains('end') && cols.contains('text')) {
          formatCols = cols;
          startCol = formatCols.indexOf('start');
          endCol = formatCols.indexOf('end');
          styleCol = formatCols.indexOf('style');
          effectCol = formatCols.indexOf('effect');
          textCol = formatCols.indexOf('text');
        }
        continue;
      }

      if (!line.toLowerCase().startsWith('dialogue:')) continue;
      final payload = line.substring(9).trimLeft();
      final parts = _splitAssColumns(payload, formatCols.length);
      if (startCol < 0 ||
          endCol < 0 ||
          textCol < 0 ||
          parts.length <= textCol) {
        continue;
      }

      final startMs = _parseAssTime(parts[startCol]);
      final endMs = _parseAssTime(parts[endCol]);
      if (startMs == null || endMs == null || endMs <= startMs) continue;

      final style = styleCol >= 0 && styleCol < parts.length
          ? parts[styleCol].toLowerCase()
          : '';
      final effect = effectCol >= 0 && effectCol < parts.length
          ? parts[effectCol].toLowerCase()
          : '';
      final rawDialogue = parts[textCol];

      // Skip vector drawing commands {\p1}...
      if (RegExp(r'\{\\[^}]*\\p[1-9]').hasMatch(rawDialogue) ||
          rawDialogue.contains(r'\p1')) {
        continue;
      }

      final hasPosTag =
          RegExp(r'\{\\[^}]*\\(pos|move|org)\(').hasMatch(rawDialogue);
      final isSignStyle = style.contains('sign') ||
          style.contains('title') ||
          style.contains('op') ||
          style.contains('ed') ||
          style.contains('kara') ||
          style.contains('song') ||
          style.contains('lyric') ||
          effect.contains('kara');

      final cleanedRaw = rawDialogue
          .replaceAll(RegExp(r'\{[^}]*\}'), '')
          .replaceAll(r'\N', '\n')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\h', ' ')
          .trim();
      if (cleanedRaw.isEmpty) continue;

      final plain = stripFormatting(cleanedRaw);
      if (plain.isEmpty) continue;

      cues.add(
        SubtitleCue(
          index: idx++,
          startMs: startMs,
          endMs: endMs,
          rawText: cleanedRaw,
          plainText: plain,
          isSignOrSong:
              hasPosTag || isSignStyle || plain.startsWith('♪') || plain.endsWith('♪'),
        ),
      );
    }

    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    return _reindexCues(_mergeSimultaneousIdenticalCues(cues));
  }

  static List<SubtitleCue> _reindexCues(List<SubtitleCue> cues) {
    return [
      for (int i = 0; i < cues.length; i++)
        SubtitleCue(
          index: i,
          startMs: cues[i].startMs,
          endMs: cues[i].endMs,
          rawText: cues[i].rawText,
          plainText: cues[i].plainText,
          isSignOrSong: cues[i].isSignOrSong,
        ),
    ];
  }

  static List<SubtitleCue> _mergeSimultaneousIdenticalCues(
    List<SubtitleCue> cues,
  ) {
    if (cues.length < 2) return cues;
    final out = <SubtitleCue>[cues.first];
    for (int i = 1; i < cues.length; i++) {
      final prev = out.last;
      final cur = cues[i];
      if (prev.plainText == cur.plainText &&
          (cur.startMs - prev.endMs).abs() <= 50) {
        out[out.length - 1] = prev.copyWithTiming(
          startMs: prev.startMs,
          endMs: cur.endMs > prev.endMs ? cur.endMs : prev.endMs,
        );
      } else {
        out.add(cur);
      }
    }
    return out;
  }

  static List<String> _splitAssColumns(String line, int columnCount) {
    final result = <String>[];
    int start = 0;
    for (int col = 0; col < columnCount - 1; col++) {
      final comma = line.indexOf(',', start);
      if (comma == -1) {
        result.add(line.substring(start).trim());
        return result;
      }
      result.add(line.substring(start, comma).trim());
      start = comma + 1;
    }
    result.add(line.substring(start));
    return result;
  }

  static int? _parseAssTime(String raw) {
    return parseSrtVttTimestamp(raw);
  }

  static String stripFormatting(String raw) {
    return raw
        .replaceAll(RegExp(r'<rt>.*?</rt>', dotAll: true), '')
        .replaceAll(RegExp(r'<rp>.*?</rp>', dotAll: true), '')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\{[^}]*\}'), '')
        .trim();
  }

  /// Normalizes Japanese broadcast subtitles:
  /// 1. Converts `<ruby>魔法<rt>まほう</rt></ruby>` and inline `魔法（まほう）` / `魔法(まほう)`
  ///    into [RubyToken]s while keeping `cleanText` strictly `魔法` so Yomitan
  ///    scans unbroken surface kanji.
  /// 2. Optionally strips closed-caption sound effects like `[ドアが開く音]` without
  ///    accidentally wiping parenthesized spoken dialogue!
  static ParsedJapaneseLine parseJapaneseCue(
    String rawText, {
    bool filterSoundEffects = true,
  }) {
    String working = rawText
        .replaceAll(RegExp(r'\{[^}]*\}'), '')
        .replaceAll(RegExp(r'<rp>.*?</rp>', dotAll: true), '');

    // Convert HTML <ruby>base<rt>reading</rt></ruby> into unified marker \uE000base\uE001reading\uE002
    working = working.replaceAllMapped(
      RegExp(r'<ruby>\s*([^<]+?)\s*<rt>\s*([^<]+?)\s*</rt>\s*</ruby>'),
      (m) => '\uE000${m.group(1)}\uE001${m.group(2)}\uE002',
    );
    working = working.replaceAll(RegExp(r'<[^>]+>'), '');

    if (filterSoundEffects) {
      // Remove bracketed sound effects like ［ドアが開く音］, [爆発音]
      working = working.replaceAll(RegExp(r'[\[［][^\]］]{1,24}[\]］]'), '');
    }

    // Convert inline broadcast furigana: KanjiSpan followed immediately by (kana) or （かな）
    final inlineRubyRe = RegExp(
      r'([一-龯々ヶ〆]+)[（(]([ぁ-んァ-ヶー]+)[）)]',
    );
    working = working.replaceAllMapped(
      inlineRubyRe,
      (m) => '\uE000${m.group(1)}\uE001${m.group(2)}\uE002',
    );

    if (filterSoundEffects) {
      // Only strip leading speaker tag `（フリーレン）` when more dialogue text follows on that line!
      working = working.replaceAllMapped(
        RegExp(r'^(\s*)[（(][ァ-ヶー一-龯々]{1,12}[）)]\s*(?=\S)', multiLine: true),
        (m) => m.group(1) ?? '',
      );
    }

    working = working.trim();
    if (working.isEmpty) {
      return const ParsedJapaneseLine(
        cleanText: '',
        tokens: [],
        isSoundEffectOnly: true,
      );
    }

    final tokens = <RubyToken>[];
    final cleanBuf = StringBuffer();
    final markerRe = RegExp('\uE000([^\uE001]+)\uE001([^\uE002]+)\uE002');

    int cursor = 0;
    for (final match in markerRe.allMatches(working)) {
      if (match.start > cursor) {
        final plainSeg = working.substring(cursor, match.start);
        final startIdx = cleanBuf.length;
        cleanBuf.write(plainSeg);
        tokens.add(
          RubyToken(
            baseText: plainSeg,
            cleanStart: startIdx,
            cleanEnd: cleanBuf.length,
          ),
        );
      }
      final base = match.group(1)!;
      final reading = match.group(2)!;
      final startIdx = cleanBuf.length;
      cleanBuf.write(base);
      tokens.add(
        RubyToken(
          baseText: base,
          reading: reading,
          cleanStart: startIdx,
          cleanEnd: cleanBuf.length,
        ),
      );
      cursor = match.end;
    }

    if (cursor < working.length) {
      final tail = working.substring(cursor);
      final startIdx = cleanBuf.length;
      cleanBuf.write(tail);
      tokens.add(
        RubyToken(
          baseText: tail,
          cleanStart: startIdx,
          cleanEnd: cleanBuf.length,
        ),
      );
    }

    final cleanStr = cleanBuf.toString();
    return ParsedJapaneseLine(
      cleanText: cleanStr,
      tokens: tokens,
      isSoundEffectOnly: cleanStr.trim().isEmpty,
    );
  }
}
