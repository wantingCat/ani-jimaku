import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'subtitle_models.dart';

class SubtitleParser {
  /// Reads a subtitle file resiliently across UTF-8, UTF-16 LE/BE (common on
  /// Kitsunekko / Jimaku / Windows Notepad exports), and Latin1/malformed bytes
  /// so `FileSystemException` never aborts subtitle loading.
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

    // Heuristic for BOM-less UTF-16 LE (every odd ASCII byte == 0x00)
    if (bytes.length >= 8 &&
        bytes[1] == 0x00 &&
        bytes[3] == 0x00 &&
        bytes[0] != 0x00) {
      return _decodeUtf16Le(bytes);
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
  static List<SubtitleCue> parse(String content, {String? fileName}) {
    final trimmed = content.replaceFirst('\uFEFF', '').trimLeft();
    final lowerName = (fileName ?? '').toLowerCase();

    if (lowerName.endsWith('.ass') ||
        lowerName.endsWith('.ssa') ||
        trimmed.contains('[Script Info]') ||
        trimmed.contains('[Events]')) {
      return _parseAss(trimmed);
    }
    return _parseSrtOrVtt(trimmed);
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

  static List<SubtitleCue> _parseSrtOrVtt(String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final blocks = normalized.split(RegExp(r'\n\s*\n'));
    final cues = <SubtitleCue>[];
    final timeRe = RegExp(
      r'(\d{1,2}:)?(\d{2}):(\d{2})[,.](\d{3})\s*-->\s*(\d{1,2}:)?(\d{2}):(\d{2})[,.](\d{3})',
    );

    int idx = 0;
    for (final block in blocks) {
      final lines = block.split('\n').map((l) => l.trim()).toList();
      if (lines.isEmpty || lines.first.startsWith('WEBVTT')) continue;

      int timeLineIdx = -1;
      RegExpMatch? match;
      for (int i = 0; i < lines.length && i < 3; i++) {
        match = timeRe.firstMatch(lines[i]);
        if (match != null) {
          timeLineIdx = i;
          break;
        }
      }
      if (timeLineIdx == -1 || match == null) continue;

      final startMs = _hmsToMs(
        match.group(1),
        match.group(2)!,
        match.group(3)!,
        match.group(4)!,
      );
      final endMs = _hmsToMs(
        match.group(5),
        match.group(6)!,
        match.group(7)!,
        match.group(8)!,
      );
      if (endMs <= startMs) continue;

      final textLines = lines.sublist(timeLineIdx + 1).where((l) => l.isNotEmpty);
      final raw = textLines.join('\n').trim();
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
    return cues;
  }

  static List<SubtitleCue> _parseAss(String text) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    bool inEvents = false;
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

    final cues = <SubtitleCue>[];
    int idx = 0;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith(';')) continue;

      if (line.startsWith('[') && line.endsWith(']')) {
        inEvents = line.toLowerCase() == '[events]';
        continue;
      }
      if (!inEvents) continue;

      if (line.toLowerCase().startsWith('format:')) {
        formatCols = line
            .substring(7)
            .split(',')
            .map((s) => s.trim().toLowerCase())
            .toList();
        startCol = formatCols.indexOf('start');
        endCol = formatCols.indexOf('end');
        styleCol = formatCols.indexOf('style');
        effectCol = formatCols.indexOf('effect');
        textCol = formatCols.indexOf('text');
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
      if (RegExp(r'\{\\[^}]*\\p[1-9]').hasMatch(rawDialogue)) continue;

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
    return _mergeSimultaneousIdenticalCues(cues);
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
    final m = RegExp(r'^(\d+):(\d{2}):(\d{2})\.(\d{1,3})$').firstMatch(raw.trim());
    if (m == null) return null;
    final h = int.parse(m.group(1)!);
    final min = int.parse(m.group(2)!);
    final sec = int.parse(m.group(3)!);
    final fracStr = m.group(4)!;
    final ms = fracStr.length == 2
        ? int.parse(fracStr) * 10
        : int.parse(fracStr.padRight(3, '0'));
    return h * 3600000 + min * 60000 + sec * 1000 + ms;
  }

  static int _hmsToMs(String? hGroup, String mStr, String sStr, String msStr) {
    final h = hGroup == null
        ? 0
        : int.parse(hGroup.replaceAll(':', '').trim());
    final m = int.parse(mStr);
    final s = int.parse(sStr);
    final ms = int.parse(msStr);
    return h * 3600000 + m * 60000 + s * 1000 + ms;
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
  /// 2. Optionally strips closed-caption sound effects like `[ドアが開く音]` or `（爆発音）`.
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
    // Strip remaining HTML tags like <i>, <b>, <font>
    working = working.replaceAll(RegExp(r'<[^>]+>'), '');

    if (filterSoundEffects) {
      // Remove full-width/half-width bracketed sound cues: ［ドアが開く音］, [効果音]
      working = working.replaceAll(RegExp(r'[\[［][^\]］]{1,24}[\]］]'), '');
    }

    // Convert inline broadcast furigana: KanjiSpan followed immediately by (kana) or （かな）
    // Only matches when parentheses contain purely hiragana/katakana/prolonged mark
    // so speaker tags with kanji or punctuation aren't misread as furigana.
    final inlineRubyRe = RegExp(
      r'([一-龯々ヶ〆]+)[（(]([ぁ-んァ-ヶー]+)[）)]',
    );
    working = working.replaceAllMapped(
      inlineRubyRe,
      (m) => '\uE000${m.group(1)}\uE001${m.group(2)}\uE002',
    );

    if (filterSoundEffects) {
      // Strip leading speaker tags at start of line e.g. （フリーレン） or (アイゼン)
      working = working.replaceAll(
        RegExp(r'^\s*[（(][ァ-ヶー一-龯々]{1,12}[）)]\s*', multiLine: true),
        '',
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
