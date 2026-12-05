import 'package:path/path.dart' as p;

/// Smart anime episode number extractor and subtitle auto-pairer.
///
/// Handles fansub / release naming conventions so dropping 12 `.mkv`s and 12
/// differently named `.srt`/`.ass` files into a Series folder pairs them
/// accurately without manual renaming.
class EpisodeMatcher {
  static const Set<String> videoExtensions = {
    '.mkv',
    '.mp4',
    '.webm',
    '.m4v',
    '.mov',
    '.avi',
  };

  static const Set<String> subtitleExtensions = {
    '.srt',
    '.ass',
    '.ssa',
    '.vtt',
  };

  static bool isVideoFile(String filePath) =>
      videoExtensions.contains(p.extension(filePath).toLowerCase());

  static bool isSubtitleFile(String filePath) =>
      subtitleExtensions.contains(p.extension(filePath).toLowerCase());

  static bool isDictionaryZip(String filePath) =>
      p.extension(filePath).toLowerCase() == '.zip';

  /// Strips subtitle extension and trailing language/CC/retimed tags so
  /// `<stem>.ja.srt`, `<stem>.ja.cc.srt`, and `<stem>.ja.retimed.srt` all
  /// resolve to `<stem>`.
  static String baseStemWithoutTrackSuffixes(String filePathOrName) {
    String stem = p.basenameWithoutExtension(filePathOrName);
    stem = stem.replaceAll(
      RegExp(
        r'(?:\.(?:ja|jp|jpn|japanese|en|eng|english|chs|cht))?(?:\.(?:cc|retimed|sdh|forced))+$|\.(?:ja|jp|jpn|japanese|en|eng|english|chs|cht)$',
        caseSensitive: false,
      ),
      '',
    );
    return stem.trim();
  }

  /// Extracts a canonical episode number (supports decimals like `12.5` for OVAs)
  /// from messy anime release filenames while ignoring `[CRC32]`, `(1080p)`,
  /// `x264`, `x265`, `10bit`, `264`, `720p`, `AAC2.0`, etc.
  static double? extractEpisodeNumber(String filePathOrName) {
    String name = p.basenameWithoutExtension(filePathOrName);
    // Strip trailing language + `.cc` / `.retimed` / `.sdh` / `.forced` suffixes on multi-dot extensions
    name = name.replaceAll(
      RegExp(
        r'(?:\.(?:ja|jp|jpn|en|eng|chs|cht))?(?:\.(?:cc|retimed|sdh|forced))+$|\.(?:ja|jp|jpn|en|eng|chs|cht)$',
        caseSensitive: false,
      ),
      '',
    );

    // Strip bracketed hashes/tags `[SubsPlease]`, `[A1B2C3D4]`, `(1080p)`, `(BD 1920x1080)`
    String cleaned = name
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(
          RegExp(
            r'\b(1080p|720p|480p|2160p|4k|x264|x265|h\.?264|h\.?265|hevc|av1|10bit|8bit|flac|aac\d?(?:\.\d)?|eac3|bdrip|web-?dl|webrip)\b',
            caseSensitive: false,
          ),
          ' ',
        );

    // 1. Explicit S01E05 / S2E12 / 01x05
    final seMatch = RegExp(
      r'(?:S\d{1,2}\s*E|(?:\b\d{1,2}x))(\d{1,3}(?:\.\d)?)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (seMatch != null) {
      return double.tryParse(seMatch.group(1)!);
    }

    // 2. Japanese 第05話 / 第5話
    final jpMatch = RegExp(r'第\s*(\d{1,3}(?:\.\d)?)\s*[話回]').firstMatch(name);
    if (jpMatch != null) {
      return double.tryParse(jpMatch.group(1)!);
    }

    // 3. Explicit EP05 / Episode 05 / E05
    final epMatch = RegExp(
      r'\b(?:EP|Episode|E)\s*(\d{1,3}(?:\.\d)?)\b',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (epMatch != null) {
      return double.tryParse(epMatch.group(1)!);
    }

    // 4. Dash-separated release style: `Sousou no Frieren - 08` or `Frieren - 08v2`
    final dashMatch = RegExp(
      r'-\s*(\d{1,3}(?:\.\d)?)(?:v\d)?(?:\b|\s|$)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (dashMatch != null) {
      return double.tryParse(dashMatch.group(1)!);
    }

    // 5. Fallback: last standalone 1–3 digit number (excluding years 1990–2039)
    final standaloneMatches = RegExp(r'(?<!\d)(\d{1,3}(?:\.\d)?)(?!\d)')
        .allMatches(cleaned.replaceAll('_', ' '))
        .toList();
    for (int i = standaloneMatches.length - 1; i >= 0; i--) {
      final val = double.tryParse(standaloneMatches[i].group(1)!);
      if (val != null && val >= 0 && val <= 999) {
        return val;
      }
    }
    return null;
  }

  /// Given a video path and all subtitle files in the same series folder,
  /// picks the best matching Japanese subtitle file (and optional secondary English file).
  static ({String? primarySubtitle, String? secondarySubtitle}) matchSubtitlesForVideo(
    String videoPath,
    List<String> subtitlePaths,
  ) {
    if (subtitlePaths.isEmpty) {
      return (primarySubtitle: null, secondarySubtitle: null);
    }

    final videoStem = p.basenameWithoutExtension(videoPath).toLowerCase();
    final videoEp = extractEpisodeNumber(videoPath);

    final candidates = <({String path, int score, bool isEnglish})>[];
    for (final subPath in subtitlePaths) {
      final fileNameLower = p.basename(subPath).toLowerCase();
      final subStem = p.basenameWithoutExtension(subPath).toLowerCase();
      final isEnglish = RegExp(r'(^|[._\-\s])(en|eng|english)([._\-\s]|$)').hasMatch(fileNameLower);
      final isJapanese = RegExp(r'(^|[._\-\s])(ja|jp|jpn|japanese)([._\-\s]|$)').hasMatch(fileNameLower);

      int score = 0;
      if (subStem == videoStem || subStem.startsWith('$videoStem.')) {
        score += 100;
      }
      final subEp = extractEpisodeNumber(subPath);
      if (videoEp != null && subEp != null && (videoEp - subEp).abs() < 0.001) {
        score += 60;
      }
      if (isJapanese) score += 15;
      // Prefer retimed `.kyomi.srt` if user already auto-retimed this episode!
      if (fileNameLower.endsWith('.retimed.srt')) score += 25;

      if (score > 0) {
        candidates.add((path: subPath, score: score, isEnglish: isEnglish));
      }
    }

    // If folder only has 1 video and 1 subtitle total, pair them even if unnamed!
    if (candidates.isEmpty && subtitlePaths.length == 1) {
      return (primarySubtitle: subtitlePaths.first, secondarySubtitle: null);
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));

    String? primary;
    String? secondary;
    for (final c in candidates) {
      if (!c.isEnglish && primary == null) {
        primary = c.path;
      } else if (c.isEnglish && secondary == null) {
        secondary = c.path;
      }
    }
    primary ??= candidates.isNotEmpty ? candidates.first.path : null;

    return (primarySubtitle: primary, secondarySubtitle: secondary);
  }

  /// Cleans a messy video filename into a readable display title.
  static String cleanDisplayTitle(String videoPath) {
    final ep = extractEpisodeNumber(videoPath);
    String base = p.basenameWithoutExtension(videoPath);
    base = base
        .replaceAll(RegExp(r'\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'\([^)]*\)'), '')
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (ep != null) {
      final epLabel = ep == ep.roundToDouble()
          ? ep.toInt().toString().padLeft(2, '0')
          : ep.toString();
      return 'Episode $epLabel — $base';
    }
    return base.isEmpty ? p.basename(videoPath) : base;
  }
}
