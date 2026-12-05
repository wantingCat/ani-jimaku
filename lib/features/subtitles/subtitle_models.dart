class RubyToken {
  final String baseText;
  final String? reading;
  final int cleanStart;
  final int cleanEnd;

  const RubyToken({
    required this.baseText,
    this.reading,
    required this.cleanStart,
    required this.cleanEnd,
  });
}

class ParsedJapaneseLine {
  final String cleanText;
  final List<RubyToken> tokens;
  final bool isSoundEffectOnly;

  const ParsedJapaneseLine({
    required this.cleanText,
    required this.tokens,
    required this.isSoundEffectOnly,
  });
}

class SubtitleCue {
  final int index;
  final int startMs;
  final int endMs;
  final String rawText;
  final String plainText;
  final bool isSignOrSong;

  const SubtitleCue({
    required this.index,
    required this.startMs,
    required this.endMs,
    required this.rawText,
    required this.plainText,
    this.isSignOrSong = false,
  });

  int get durationMs => (endMs - startMs).clamp(0, 600000);

  SubtitleCue copyWithTiming({required int startMs, required int endMs}) {
    return SubtitleCue(
      index: index,
      startMs: startMs,
      endMs: endMs,
      rawText: rawText,
      plainText: plainText,
      isSignOrSong: isSignOrSong,
    );
  }
}

class RetimeSummary {
  final List<SubtitleCue> retimedCues;
  final int segmentsCount;
  final List<int> segmentOffsetsMs;
  final double matchConfidence;
  final bool applied;
  final bool alreadyInSync;

  const RetimeSummary({
    required this.retimedCues,
    required this.segmentsCount,
    required this.segmentOffsetsMs,
    required this.matchConfidence,
    this.applied = true,
    this.alreadyInSync = false,
  });
}
