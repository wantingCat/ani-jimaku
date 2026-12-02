import 'dart:math' as math;
import 'subtitle_models.dart';

/// Language-agnostic subtitle-to-subtitle synchronizer inspired by `alass`.
///
/// Aligns an out-of-sync external subtitle track (e.g., Japanese TV rip `.srt`)
/// against a synced reference subtitle track (e.g., embedded English `.mkv` subs).
/// Handles both global constant offsets AND mid-episode commercial break splits.
class SubtitleRetimer {
  /// Synchronizes [targetCues] to [referenceCues] using candidate-offset
  /// Viterbi dynamic programming with a segment split penalty, followed by
  /// exact per-segment median refinement.
  static RetimeSummary alignToReference({
    required List<SubtitleCue> targetCues,
    required List<SubtitleCue> referenceCues,
    int maxSearchShiftMs = 180000, // +/- 3 minutes
    double splitPenaltyMs = 9500.0, // ~9.5s overlap equivalent required to justify a commercial break split
  }) {
    if (targetCues.isEmpty || referenceCues.isEmpty) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: 0,
        segmentOffsetsMs: const [0],
        matchConfidence: 0.0,
      );
    }

    // Filter out typesetting/signs/karaoke from reference so only spoken dialogue aligns
    final cleanRef = referenceCues.where((c) => !c.isSignOrSong).toList();
    final ref = cleanRef.length >= 15 ? cleanRef : referenceCues;

    // 1. Discover high-density candidate offsets (50ms bins) from pairwise cue differences
    final candidates = _discoverCandidateOffsets(
      target: targetCues,
      ref: ref,
      maxShiftMs: maxSearchShiftMs,
    );

    final int n = targetCues.length;
    final int kCount = candidates.length;

    // 2. Viterbi Dynamic Programming over N target cues x K candidate offsets
    // dp[k] = best cumulative overlap score (in ms) ending at state k
    List<double> prevDp = List<double>.filled(kCount, 0.0);
    final backpointers = List<List<int>>.generate(
      n,
      (_) => List<int>.filled(kCount, 0),
    );

    for (int i = 0; i < n; i++) {
      final cue = targetCues[i];
      // Find best global state from previous step to allow O(K) transitions!
      double bestPrevVal = double.negativeInfinity;
      int bestPrevIdx = 0;
      if (i > 0) {
        for (int k = 0; k < kCount; k++) {
          if (prevDp[k] > bestPrevVal) {
            bestPrevVal = prevDp[k];
            bestPrevIdx = k;
          }
        }
      }

      final nextDp = List<double>.filled(kCount, 0.0);
      for (int k = 0; k < kCount; k++) {
        final shiftedStart = cue.startMs + candidates[k];
        final shiftedEnd = cue.endMs + candidates[k];
        final reward = _intervalOverlapWithSortedRef(
          shiftedStart,
          shiftedEnd,
          ref,
        );

        if (i == 0) {
          nextDp[k] = reward;
          backpointers[0][k] = k;
        } else {
          final stayScore = prevDp[k];
          final switchScore = bestPrevVal - splitPenaltyMs;
          if (stayScore >= switchScore) {
            nextDp[k] = stayScore + reward;
            backpointers[i][k] = k;
          } else {
            nextDp[k] = switchScore + reward;
            backpointers[i][k] = bestPrevIdx;
          }
        }
      }
      prevDp = nextDp;
    }

    // Backtrack optimal offset sequence
    int bestFinalK = 0;
    double bestFinalScore = double.negativeInfinity;
    for (int k = 0; k < kCount; k++) {
      if (prevDp[k] > bestFinalScore) {
        bestFinalScore = prevDp[k];
        bestFinalK = k;
      }
    }

    final chosenK = List<int>.filled(n, 0);
    int curK = bestFinalK;
    for (int i = n - 1; i >= 0; i--) {
      chosenK[i] = curK;
      curK = backpointers[i][curK];
    }

    // 3. Group contiguous cues sharing the same candidate offset into segments
    //    and refine each segment's exact offset via median start/midpoint deltas.
    final segments = <_Segment>[];
    int segStart = 0;
    for (int i = 1; i <= n; i++) {
      if (i == n || chosenK[i] != chosenK[segStart]) {
        final coarseOffset = candidates[chosenK[segStart]];
        final refinedOffset = _refineSegmentOffset(
          targetCues: targetCues,
          startIdx: segStart,
          endIdx: i,
          coarseOffsetMs: coarseOffset,
          ref: ref,
        );
        segments.add(_Segment(segStart, i, refinedOffset));
        segStart = i;
      }
    }

    // 4. Apply refined offsets while preventing negative times or segment-boundary collisions
    final retimed = <SubtitleCue>[];
    int totalDurationMs = 0;
    double matchedOverlapMs = 0.0;

    for (final seg in segments) {
      for (int i = seg.startIdx; i < seg.endIdx; i++) {
        final orig = targetCues[i];
        int newStart = math.max(0, orig.startMs + seg.offsetMs);
        int newEnd = math.max(newStart + 200, orig.endMs + seg.offsetMs);

        if (retimed.isNotEmpty && newStart < retimed.last.startMs + 50) {
          newStart = retimed.last.startMs + 50;
          if (newEnd <= newStart) {
            newEnd = newStart + orig.durationMs.clamp(300, 5000);
          }
        }

        retimed.add(orig.copyWithTiming(startMs: newStart, endMs: newEnd));
        totalDurationMs += orig.durationMs;
        matchedOverlapMs += _intervalOverlapWithSortedRef(newStart, newEnd, ref);
      }
    }

    final confidence = totalDurationMs > 0
        ? (matchedOverlapMs / totalDurationMs).clamp(0.0, 1.0)
        : 0.0;

    return RetimeSummary(
      retimedCues: retimed,
      segmentsCount: segments.length,
      segmentOffsetsMs: segments.map((s) => s.offsetMs).toList(),
      matchConfidence: confidence,
    );
  }

  static List<int> _discoverCandidateOffsets({
    required List<SubtitleCue> target,
    required List<SubtitleCue> ref,
    required int maxShiftMs,
  }) {
    const int binSizeMs = 50;
    final histogram = <int, double>{0: 1.0};

    // Vote on 50ms offset bins from start-time differences of every nearby pair
    for (final t in target) {
      if (t.isSignOrSong) continue;
      // Binary search first ref cue >= t.startMs - maxShiftMs
      int lo = 0;
      int hi = ref.length;
      final minRefStart = t.startMs - maxShiftMs;
      final maxRefStart = t.startMs + maxShiftMs;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (ref[mid].startMs < minRefStart) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }

      for (int j = lo; j < ref.length && ref[j].startMs <= maxRefStart; j++) {
        final r = ref[j];
        final diff = r.startMs - t.startMs;
        final bin = (diff / binSizeMs).round() * binSizeMs;
        // Weight higher when cue durations are similar
        final durRatio = math.min(t.durationMs, r.durationMs) /
            math.max(1, math.max(t.durationMs, r.durationMs));
        final weight = 0.4 + 0.6 * durRatio;
        histogram[bin] = (histogram[bin] ?? 0.0) + weight;
        // Smooth into +/- 1 adjacent bin
        histogram[bin - binSizeMs] =
            (histogram[bin - binSizeMs] ?? 0.0) + weight * 0.45;
        histogram[bin + binSizeMs] =
            (histogram[bin + binSizeMs] ?? 0.0) + weight * 0.45;
      }
    }

    final sortedEntries = histogram.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // Keep top 72 distinct peaks separated by at least 100ms, plus 0ms
    final selected = <int>[0];
    for (final entry in sortedEntries) {
      if (selected.length >= 72) break;
      final candidate = entry.key;
      if (selected.every((existing) => (existing - candidate).abs() >= 100)) {
        selected.add(candidate);
      }
    }
    selected.sort();
    return selected;
  }

  static double _intervalOverlapWithSortedRef(
    int startMs,
    int endMs,
    List<SubtitleCue> ref,
  ) {
    if (endMs <= startMs || ref.isEmpty) return 0.0;

    // Binary search first ref cue whose endMs > startMs
    int lo = 0;
    int hi = ref.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (ref[mid].endMs <= startMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }

    double overlap = 0.0;
    for (int j = lo; j < ref.length && ref[j].startMs < endMs; j++) {
      final r = ref[j];
      final ovStart = math.max(startMs, r.startMs);
      final ovEnd = math.min(endMs, r.endMs);
      if (ovEnd > ovStart) {
        overlap += (ovEnd - ovStart);
        // Bonus for close start-time alignment (snaps speech onset crisply!)
        final onsetDelta = (startMs - r.startMs).abs();
        if (onsetDelta < 350) {
          overlap += (350 - onsetDelta) * 0.6;
        }
      }
    }
    return overlap;
  }

  static int _refineSegmentOffset({
    required List<SubtitleCue> targetCues,
    required int startIdx,
    required int endIdx,
    required int coarseOffsetMs,
    required List<SubtitleCue> ref,
  }) {
    final deltas = <int>[];
    for (int i = startIdx; i < endIdx; i++) {
      final t = targetCues[i];
      if (t.isSignOrSong) continue;
      final approxStart = t.startMs + coarseOffsetMs;

      // Find nearest reference onset within +/- 600ms
      int? bestDelta;
      int bestAbs = 601;
      int lo = 0;
      int hi = ref.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (ref[mid].startMs < approxStart - 600) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      for (int j = lo;
          j < ref.length && ref[j].startMs <= approxStart + 600;
          j++) {
        final d = ref[j].startMs - t.startMs;
        final absDiff = (d - coarseOffsetMs).abs();
        if (absDiff < bestAbs) {
          bestAbs = absDiff;
          bestDelta = d;
        }
      }
      if (bestDelta != null) {
        deltas.add(bestDelta);
      }
    }

    if (deltas.isEmpty) return coarseOffsetMs;
    deltas.sort();
    return deltas[deltas.length ~/ 2];
  }
}

class _Segment {
  final int startIdx;
  final int endIdx;
  final int offsetMs;

  const _Segment(this.startIdx, this.endIdx, this.offsetMs);
}
