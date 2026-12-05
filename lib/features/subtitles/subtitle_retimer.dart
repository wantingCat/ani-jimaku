import 'dart:math' as math;
import 'mkv_subtitle_extractor.dart';
import 'subtitle_models.dart';

/// Language-agnostic subtitle-to-subtitle synchronizer inspired by `alass`
/// and hardened with Kyomi Desktop's dialogue-overlap confidence gates.
///
/// Aligns an out-of-sync external subtitle track (e.g., Japanese TV/Web rip `.srt`)
/// against a synced reference subtitle track (e.g., embedded English `.mkv` dialogue).
/// Handles both global constant offsets AND mid-episode commercial break splits,
/// while refusing to corrupt already-synced or sparse sign-only tracks.
class SubtitleRetimer {
  /// Synchronizes [targetCues] to [referenceCues] using candidate-offset
  /// Viterbi dynamic programming with a segment split penalty, followed by
  /// exact per-segment median refinement and strict confidence gating.
  static RetimeSummary alignToReference({
    required List<SubtitleCue> targetCues,
    required List<SubtitleCue> referenceCues,
    int maxSearchShiftMs = 35000, // +/- 35 seconds (prevents 3-minute sign snaps)
    double splitPenaltyMs = 9500.0, // ~9.5s overlap equivalent required to justify a commercial break split
  }) {
    if (targetCues.isEmpty || referenceCues.isEmpty) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: 0,
        segmentOffsetsMs: const [0],
        matchConfidence: 0.0,
        applied: false,
        alreadyInSync: false,
      );
    }

    // 1. Filter out typesetting/signs/karaoke & early <20s bumpers, then collapse <40ms ASS frames
    final filteredRef = referenceCues
        .where(
          (c) =>
              !c.isSignOrSong &&
              !MkvSubtitleExtractor.isEarlyBumperCue(c.startMs, c.plainText),
        )
        .toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));

    final ref = _deduplicateSimultaneousFrames(filteredRef);

    // Reject sparse / sign-only reference tracks upfront
    if (ref.length < 15) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: 0,
        segmentOffsetsMs: const [0],
        matchConfidence: 0.0,
        applied: false,
        alreadyInSync: false,
      );
    }

    final spokenTargetIndices = <int>[];
    for (int i = 0; i < targetCues.length; i++) {
      final t = targetCues[i];
      if (!t.isSignOrSong &&
          !MkvSubtitleExtractor.isEarlyBumperCue(t.startMs, t.plainText)) {
        spokenTargetIndices.add(i);
      }
    }
    if (spokenTargetIndices.isEmpty) {
      for (int i = 0; i < targetCues.length; i++) {
        spokenTargetIndices.add(i);
      }
    }

    final targetSpanMs = targetCues[spokenTargetIndices.last].endMs -
        targetCues[spokenTargetIndices.first].startMs;
    final refSpanMs = ref.last.endMs - ref.first.startMs;

    if (targetCues.length >= 25 &&
        targetSpanMs > 0 &&
        refSpanMs < 0.55 * targetSpanMs) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: 0,
        segmentOffsetsMs: const [0],
        matchConfidence: 0.0,
        applied: false,
        alreadyInSync: false,
      );
    }

    // 2. Discover up to 10 distinct high-density candidate peaks (>= 350ms apart, including 0ms)
    final candidates = _discoverCandidateOffsets(
      target: targetCues,
      ref: ref,
      maxShiftMs: maxSearchShiftMs,
    );

    final int n = targetCues.length;
    final int kCount = candidates.length;

    // 3. Viterbi Dynamic Programming over N target cues x K candidate offsets
    List<double> prevDp = List<double>.filled(kCount, 0.0);
    final backpointers = List<List<int>>.generate(
      n,
      (_) => List<int>.filled(kCount, 0),
    );

    for (int i = 0; i < n; i++) {
      final cue = targetCues[i];
      final isIgnoredCue = cue.isSignOrSong ||
          MkvSubtitleExtractor.isEarlyBumperCue(cue.startMs, cue.plainText);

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
        final reward = isIgnoredCue
            ? 0.0
            : _intervalOverlapWithSortedRef(
                cue.startMs + candidates[k],
                cue.endMs + candidates[k],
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

    // 4. Group contiguous cues sharing the same candidate offset into segments
    //    and refine each segment's exact offset via median onset delta.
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

    // 5. Apply refined offsets per segment WITHOUT any global monotonic ratchet!
    //    Only trim/clamp local overlaps right at segment boundaries.
    final retimed = <SubtitleCue>[];
    int totalSpokenDurationMs = 0;
    double matchedDurationOverlapMs = 0.0;

    for (int sIdx = 0; sIdx < segments.length; sIdx++) {
      final seg = segments[sIdx];
      for (int i = seg.startIdx; i < seg.endIdx; i++) {
        final orig = targetCues[i];
        int newStart = math.max(0, orig.startMs + seg.offsetMs);
        int newEnd = math.max(newStart + 200, orig.endMs + seg.offsetMs);

        // Local boundary clamp ONLY at the transition between two segments
        if (sIdx > 0 && i == seg.startIdx && retimed.isNotEmpty) {
          final prev = retimed.last;
          if (prev.endMs > newStart) {
            if (newStart > prev.startMs + 150) {
              retimed[retimed.length - 1] = prev.copyWithTiming(
                startMs: prev.startMs,
                endMs: newStart,
              );
            } else if (prev.startMs - newStart <= 2500) {
              newStart = prev.startMs + 40;
              newEnd = math.max(newStart + 200, newEnd);
            }
          }
        }

        retimed.add(orig.copyWithTiming(startMs: newStart, endMs: newEnd));
      }
    }

    // 6. Confidence & Beat-0ms Gates (matches Kyomi Desktop rules)
    int retimedSpokenHits = 0;
    int unshiftedSpokenHits = 0;
    double retimedScore = 0.0;
    double unshiftedScore = 0.0;

    for (final i in spokenTargetIndices) {
      final orig = targetCues[i];
      final rt = retimed[i];
      totalSpokenDurationMs += orig.durationMs;

      final rtRawOv = _rawOverlapMs(rt.startMs, rt.endMs, ref);
      matchedDurationOverlapMs += rtRawOv;
      if (rtRawOv > 0) retimedSpokenHits++;
      retimedScore += _intervalOverlapWithSortedRef(rt.startMs, rt.endMs, ref);

      final unshiftedRawOv = _rawOverlapMs(orig.startMs, orig.endMs, ref);
      if (unshiftedRawOv > 0) unshiftedSpokenHits++;
      unshiftedScore +=
          _intervalOverlapWithSortedRef(orig.startMs, orig.endMs, ref);
    }

    final spokenCount = spokenTargetIndices.length;
    final retimedCueOverlapRatio =
        spokenCount > 0 ? retimedSpokenHits / spokenCount : 0.0;
    final unshiftedCueOverlapRatio =
        spokenCount > 0 ? unshiftedSpokenHits / spokenCount : 0.0;
    final durationConfidence = totalSpokenDurationMs > 0
        ? (matchedDurationOverlapMs / totalSpokenDurationMs).clamp(0.0, 1.0)
        : 0.0;
    final confidence = math.max(durationConfidence, retimedCueOverlapRatio);

    final maxAbsOffsetMs =
        segments.fold<int>(0, (m, s) => math.max(m, s.offsetMs.abs()));

    // Gate A: Require at least 30% of spoken target cues to overlap a reference cue
    if (retimedCueOverlapRatio < 0.30) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: segments.length,
        segmentOffsetsMs: segments.map((s) => s.offsetMs).toList(),
        matchConfidence: retimedCueOverlapRatio,
        applied: false,
        alreadyInSync: false,
      );
    }

    // Gate B: Already aligned within +/- 250ms -> keep untouched original cues
    if (maxAbsOffsetMs < 250) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: 1,
        segmentOffsetsMs: const [0],
        matchConfidence: confidence,
        applied: false,
        alreadyInSync: true,
      );
    }

    // Gate C: Non-zero shift (>= 250ms) must beat 0ms unshifted overlap score by >= 18%
    final beatsUnshifted = unshiftedScore <= 0.0
        ? retimedScore > 0.0
        : retimedScore >= unshiftedScore * 1.18;
    if (!beatsUnshifted) {
      return RetimeSummary(
        retimedCues: targetCues,
        segmentsCount: 1,
        segmentOffsetsMs: const [0],
        matchConfidence: unshiftedCueOverlapRatio,
        applied: false,
        alreadyInSync: unshiftedCueOverlapRatio >= 0.30,
      );
    }

    return RetimeSummary(
      retimedCues: retimed,
      segmentsCount: segments.length,
      segmentOffsetsMs: segments.map((s) => s.offsetMs).toList(),
      matchConfidence: confidence,
      applied: true,
      alreadyInSync: false,
    );
  }

  static List<SubtitleCue> _deduplicateSimultaneousFrames(
    List<SubtitleCue> sortedCues,
  ) {
    if (sortedCues.isEmpty) return const [];
    final out = <SubtitleCue>[sortedCues.first];
    for (int i = 1; i < sortedCues.length; i++) {
      final prev = out.last;
      final cur = sortedCues[i];
      if ((cur.startMs - prev.startMs).abs() < 40) {
        if (cur.endMs > prev.endMs) {
          out[out.length - 1] = prev.copyWithTiming(
            startMs: prev.startMs,
            endMs: cur.endMs,
          );
        }
      } else {
        out.add(cur);
      }
    }
    return out;
  }

  static List<int> _discoverCandidateOffsets({
    required List<SubtitleCue> target,
    required List<SubtitleCue> ref,
    required int maxShiftMs,
  }) {
    const int binSizeMs = 50;
    const int maxPeaks = 10;
    const int minPeakSeparationMs = 350;
    final histogram = <int, double>{0: 1.0};

    // Vote on 50ms offset bins from start-time differences within [-maxShiftMs, +maxShiftMs]
    for (final t in target) {
      if (t.isSignOrSong ||
          MkvSubtitleExtractor.isEarlyBumperCue(t.startMs, t.plainText)) {
        continue;
      }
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
        if (diff.abs() > maxShiftMs) continue;
        final bin = (diff / binSizeMs).round() * binSizeMs;
        final durRatio = math.min(t.durationMs, r.durationMs) /
            math.max(1, math.max(t.durationMs, r.durationMs));
        final weight = 0.4 + 0.6 * durRatio;
        histogram[bin] = (histogram[bin] ?? 0.0) + weight;
        if ((bin - binSizeMs).abs() <= maxShiftMs) {
          histogram[bin - binSizeMs] =
              (histogram[bin - binSizeMs] ?? 0.0) + weight * 0.45;
        }
        if ((bin + binSizeMs).abs() <= maxShiftMs) {
          histogram[bin + binSizeMs] =
              (histogram[bin + binSizeMs] ?? 0.0) + weight * 0.45;
        }
      }
    }

    final sortedEntries = histogram.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // Keep at most 10 distinct peaks separated by >= 350ms, always including 0ms
    final selected = <int>[0];
    for (final entry in sortedEntries) {
      if (selected.length >= maxPeaks) break;
      final candidate = entry.key;
      if (candidate.abs() > maxShiftMs) continue;
      if (selected.every(
        (existing) => (existing - candidate).abs() >= minPeakSeparationMs,
      )) {
        selected.add(candidate);
      }
    }
    selected.sort();
    return selected;
  }

  static double _rawOverlapMs(
    int startMs,
    int endMs,
    List<SubtitleCue> ref,
  ) {
    if (endMs <= startMs || ref.isEmpty) return 0.0;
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
      }
    }
    return overlap;
  }

  static double _intervalOverlapWithSortedRef(
    int startMs,
    int endMs,
    List<SubtitleCue> ref,
  ) {
    if (endMs <= startMs || ref.isEmpty) return 0.0;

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
      if (t.isSignOrSong ||
          MkvSubtitleExtractor.isEarlyBumperCue(t.startMs, t.plainText)) {
        continue;
      }
      final approxStart = t.startMs + coarseOffsetMs;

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
