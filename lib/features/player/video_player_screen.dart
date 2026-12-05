import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../core/theme/kyomi_theme.dart';
import '../dictionary/dictionary_models.dart';
import '../dictionary/yomitan_lookup_service.dart';
import '../dictionary/yomitan_popup_card.dart';
import '../library/episode_matcher.dart';
import '../library/library_repository.dart';
import '../subtitles/mkv_subtitle_extractor.dart';
import '../subtitles/subtitle_models.dart';
import '../subtitles/subtitle_parser.dart';
import '../subtitles/subtitle_retimer.dart';
import 'cinema_subtitle_overlay.dart';

class VideoPlayerScreen extends StatefulWidget {
  final EpisodeItem episode;
  final List<String> availableSeriesSubtitles;

  const VideoPlayerScreen({
    super.key,
    required this.episode,
    this.availableSeriesSubtitles = const [],
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  late final Player _player;
  late final VideoController _videoController;
  final FlutterTts _tts = FlutterTts();

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<bool>? _playSub;
  StreamSubscription<Tracks>? _tracksSub;
  Timer? _hudHideTimer;
  Timer? _saveProgressTimer;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isPlaying = false;
  bool _hudVisible = true;
  bool _transcriptOpen = false;
  bool _showEnglishSecondary = false;
  bool _autoResumeOnDismiss = true;
  bool _pausedByWordTap = false;
  bool _initialSeekDone = false;
  bool _audioAutoSelected = false;
  double _playbackRate = 1.0;
  final GlobalKey _bottomHudKey = GlobalKey();
  double _measuredBottomHudTopFromBottom = 0.0;

  // Subtitles & Auto-Retime state
  String? _activePrimarySubPath;
  String? _preRetimeOriginalSubPath;
  List<SubtitleCue> _primaryCues = const [];
  List<SubtitleCue>? _preRetimeBackupCues;
  List<SubtitleCue> _secondaryCues = const [];
  ExtractedMkvSubtitles _embeddedSubs =
      const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
  int? _selectedEmbeddedPrimaryTrack;
  int? _selectedEmbeddedSecondaryTrack;
  int _subtitleOffsetMs = 0;
  bool _extractingEmbedded = false;
  bool _retiming = false;

  SubtitleStyleConfig _subStyle = const SubtitleStyleConfig();

  // Active Yomitan lookup state
  List<YomitanTermResult>? _popupResults;
  Rect _popupAnchorRect = Rect.zero;
  int? _highlightStart;
  int? _highlightEnd;
  String _activeLookupSentence = '';

  @override
  void initState() {
    super.initState();
    _subtitleOffsetMs = widget.episode.subtitleOffsetMs;
    _activePrimarySubPath = widget.episode.primarySubtitlePath;

    _enterCinemaOrientation();
    _loadUserPreferences();
    _initTts();
    _initPlayer();
    _loadSubtitles();
  }

  Future<void> _enterCinemaOrientation() async {
    if (Platform.isIOS || Platform.isAndroid) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    try {
      await WakelockPlus.enable();
    } catch (_) {}
  }

  Future<void> _restoreSystemOrientation() async {
    if (Platform.isIOS || Platform.isAndroid) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    try {
      await WakelockPlus.disable();
    } catch (_) {}
  }

  Future<void> _loadUserPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _autoResumeOnDismiss = prefs.getBool('auto_resume_popup') ?? true;
      _subStyle = SubtitleStyleConfig(
        ipadFontSize: prefs.getDouble('sub_ipad_font_size') ?? 42.0,
        strokeWidth: prefs.getDouble('sub_stroke_width') ?? 5.2,
        bottomMargin: prefs.getDouble('sub_bottom_margin') ?? 34.0,
        showFurigana: prefs.getBool('sub_show_furigana') ?? true,
        filterSoundEffects: prefs.getBool('sub_filter_sfx') ?? true,
        showBackgroundWindow: prefs.getBool('sub_bg_window') ?? false,
      );
    });
  }

  Future<void> _persistSubPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_resume_popup', _autoResumeOnDismiss);
    await prefs.setDouble('sub_ipad_font_size', _subStyle.ipadFontSize);
    await prefs.setDouble('sub_stroke_width', _subStyle.strokeWidth);
    await prefs.setDouble('sub_bottom_margin', _subStyle.bottomMargin);
    await prefs.setBool('sub_show_furigana', _subStyle.showFurigana);
    await prefs.setBool('sub_filter_sfx', _subStyle.filterSoundEffects);
    await prefs.setBool('sub_bg_window', _subStyle.showBackgroundWindow);
  }

  Future<void> _initTts() async {
    try {
      await _tts.setLanguage('ja-JP');
      await _tts.setSpeechRate(0.45);
    } catch (_) {}
  }

  Future<void> _initPlayer() async {
    _player = Player(
      configuration: const PlayerConfiguration(
        osc: false,
        title: 'Kyomi',
      ),
    );
    _videoController = VideoController(_player);

    _posSub = _player.stream.position.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });

    _durSub = _player.stream.duration.listen((dur) {
      if (!mounted) return;
      setState(() => _duration = dur);
      if (!_initialSeekDone &&
          dur.inMilliseconds > 0 &&
          widget.episode.watchedPositionMs > 2000 &&
          widget.episode.watchedPositionMs < dur.inMilliseconds - 15000) {
        _initialSeekDone = true;
        _player.seek(Duration(milliseconds: widget.episode.watchedPositionMs));
      }
    });

    _playSub = _player.stream.playing.listen((playing) {
      if (!mounted) return;
      setState(() => _isPlaying = playing);
      if (playing) _scheduleHudHide();
    });

    _tracksSub = _player.stream.tracks.listen((tracks) {
      // Hide libmpv burned-in subtitle track so only our crisp interactive overlay renders
      _player.setSubtitleTrack(SubtitleTrack.no());

      // Auto-select Japanese audio track on Dual-Audio MKVs!
      if (!_audioAutoSelected && tracks.audio.isNotEmpty) {
        for (final a in tracks.audio) {
          final lang = (a.language ?? '').toLowerCase();
          final title = (a.title ?? '').toLowerCase();
          if (lang.startsWith('ja') ||
              lang.startsWith('jpn') ||
              title.contains('japan')) {
            _audioAutoSelected = true;
            _player.setAudioTrack(a);
            break;
          }
        }
      }
    });

    await _player.open(Media(widget.episode.videoPath));

    _saveProgressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistWatchProgress();
    });
    _scheduleHudHide();
  }

  bool _cuesContainJapanese(List<SubtitleCue> cues) {
    final jpRe = RegExp(r'[ぁ-んァ-ヶ一-龯]');
    for (final c in cues.take(25)) {
      if (jpRe.hasMatch(c.plainText)) return true;
    }
    return false;
  }

  Future<void> _loadSubtitles() async {
    // 1. Load external primary subtitle if present (UTF-8 / UTF-16 resilient)
    if (_activePrimarySubPath != null &&
        await File(_activePrimarySubPath!).exists()) {
      if (!_activePrimarySubPath!.toLowerCase().endsWith('.retimed.srt')) {
        _preRetimeOriginalSubPath = _activePrimarySubPath;
      } else {
        _preRetimeOriginalSubPath = _findOriginalNonRetimedSubPath();
      }
      try {
        final raw =
            await SubtitleParser.readSubtitleFile(File(_activePrimarySubPath!));
        final parsed =
            SubtitleParser.parse(raw, fileName: _activePrimarySubPath!);
        if (mounted && parsed.isNotEmpty) {
          setState(() => _primaryCues = parsed);
        }
      } catch (_) {}
    }

    // 2. Load external secondary English subtitle if present
    if (widget.episode.secondarySubtitlePath != null &&
        await File(widget.episode.secondarySubtitlePath!).exists()) {
      try {
        final raw = await SubtitleParser.readSubtitleFile(
          File(widget.episode.secondarySubtitlePath!),
        );
        final parsed = SubtitleParser.parse(
          raw,
          fileName: widget.episode.secondarySubtitlePath!,
        );
        if (mounted && parsed.isNotEmpty) {
          setState(() => _secondaryCues = parsed);
        }
      } catch (_) {}
    }

    // 3. Extract embedded MKV subtitle tracks in background Isolate
    if (mounted) setState(() => _extractingEmbedded = true);
    final extracted =
        await MkvSubtitleExtractor.extractFromFile(widget.episode.videoPath);
    if (!mounted) return;

    setState(() {
      _extractingEmbedded = false;
      _embeddedSubs = extracted;

      // Pick best embedded reference/English dialogue track by deduplicated spoken dialogue density
      // (strictly excluding FlagForced / "S&S" / Signs & Songs tracks first)
      final enFull = MkvSubtitleExtractor.selectBestReferenceTrack(extracted);

      if (_secondaryCues.isEmpty && enFull != null) {
        _selectedEmbeddedSecondaryTrack = enFull.trackNumber;
        _secondaryCues = extracted.cuesByTrack[enFull.trackNumber] ?? const [];
      }

      // Auto-populate Primary Subtitles if no external file was paired yet:
      if (_primaryCues.isEmpty && extracted.tracks.isNotEmpty) {
        // Check explicit Japanese tag first, then untagged [UND] tracks containing kana/kanji,
        // and finally fall back to the first dialogue subtitle track so subs are NEVER blank!
        EmbeddedSubtitleTrackInfo? chosenPrimary =
            extracted.tracks.where((t) => t.isJapanese).firstOrNull;

        chosenPrimary ??= extracted.tracks.where((t) {
          final cues = extracted.cuesByTrack[t.trackNumber] ?? const [];
          return _cuesContainJapanese(cues);
        }).firstOrNull;

        chosenPrimary ??= enFull ?? extracted.tracks.first;

        _selectedEmbeddedPrimaryTrack = chosenPrimary.trackNumber;
        _primaryCues =
            extracted.cuesByTrack[chosenPrimary.trackNumber] ?? const [];
      }
    });
  }

  Future<void> _persistWatchProgress() async {
    await LibraryRepository.saveWatchProgress(
      videoPath: widget.episode.videoPath,
      positionMs: _position.inMilliseconds,
      durationMs: _duration.inMilliseconds,
      subtitleOffsetMs: _subtitleOffsetMs,
      externalSubPath: _activePrimarySubPath,
    );
  }

  @override
  void dispose() {
    _hudHideTimer?.cancel();
    _saveProgressTimer?.cancel();
    _persistWatchProgress();
    _posSub?.cancel();
    _durSub?.cancel();
    _playSub?.cancel();
    _tracksSub?.cancel();
    _tts.stop();
    _player.dispose();
    _restoreSystemOrientation();
    super.dispose();
  }

  // --- Cue Timing Lookup ---

  int get _effectiveSubTimeMs => _position.inMilliseconds - _subtitleOffsetMs;

  SubtitleCue? _findActiveCue(List<SubtitleCue> cues, int timeMs) {
    if (cues.isEmpty) return null;
    int lo = 0;
    int hi = cues.length - 1;
    int lastStarted = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= timeMs) {
        lastStarted = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (lastStarted < 0) return null;

    // Scan recent cues to capture simultaneous spoken lines or overlapping ASS sign layers
    final active = <SubtitleCue>[];
    final minScanIdx = (lastStarted - 45).clamp(0, lastStarted);
    for (int i = minScanIdx; i <= lastStarted; i++) {
      final c = cues[i];
      if (c.startMs <= timeMs && timeMs <= c.endMs) {
        active.add(c);
      }
    }
    if (active.isEmpty) return null;
    if (active.length == 1) return active.first;

    // Prioritize spoken dialogue cues over positioned ASS signs/karaoke
    final dialogueOnly = active.where((c) => !c.isSignOrSong).toList();
    final chosen = dialogueOnly.isNotEmpty
        ? dialogueOnly
        : active.take(2).toList();

    final seenPlain = <String>{};
    final unique = <SubtitleCue>[];
    for (final c in chosen) {
      if (seenPlain.add(c.plainText.trim())) {
        unique.add(c);
      }
    }
    if (unique.length == 1) return unique.first;

    return SubtitleCue(
      index: unique.last.index,
      startMs: unique.first.startMs,
      endMs: unique.last.endMs,
      rawText: unique.map((c) => c.rawText).join('\n'),
      plainText: unique.map((c) => c.plainText).join('\n'),
      isSignOrSong: unique.every((c) => c.isSignOrSong),
    );
  }

  void _jumpRelativeSubtitleLine(int delta) {
    if (_primaryCues.isEmpty) return;
    final nowMs = _effectiveSubTimeMs;
    int curIdx = _primaryCues.lastIndexWhere((c) => c.startMs <= nowMs + 120);
    if (curIdx < 0) curIdx = 0;

    int targetIdx;
    if (delta == 0) {
      // Replay current line
      targetIdx = curIdx;
    } else if (delta < 0) {
      targetIdx = (curIdx - 1).clamp(0, _primaryCues.length - 1);
    } else {
      targetIdx = (curIdx + 1).clamp(0, _primaryCues.length - 1);
    }

    final targetStartMs =
        (_primaryCues[targetIdx].startMs + _subtitleOffsetMs).clamp(0, 999999999);
    _dismissPopup(allowAutoResume: false);
    _player.seek(Duration(milliseconds: targetStartMs));
  }

  // --- Tap-to-Pause + Yomitan Lookup ---

  Future<void> _onTapSubtitleCharacter(
    SubtitleCue cue,
    int charIndex,
    Rect anchorRect,
  ) async {
    _hudHideTimer?.cancel();
    if (_popupResults == null) {
      _pausedByWordTap = _isPlaying;
      if (_isPlaying) {
        await _player.pause();
      }
    }

    final parsed = SubtitleParser.parseJapaneseCue(
      cue.rawText,
      filterSoundEffects: _subStyle.filterSoundEffects,
    );
    if (charIndex < 0 || charIndex >= parsed.cleanText.length) return;

    final matches = await YomitanLookupService.lookupAtPosition(
      parsed.cleanText,
      charIndex,
    );
    if (!mounted) return;

    final matchedLen = matches.isNotEmpty ? matches.first.matchedLength : 1;
    setState(() {
      _popupResults = matches;
      _popupAnchorRect = anchorRect;
      _highlightStart = charIndex;
      _highlightEnd = (charIndex + matchedLen).clamp(0, parsed.cleanText.length);
      _activeLookupSentence = parsed.cleanText;
      _hudVisible = false;
    });
  }

  void _dismissPopup({bool allowAutoResume = true}) {
    if (_popupResults == null) return;
    final shouldResume =
        allowAutoResume && _pausedByWordTap && _autoResumeOnDismiss;
    setState(() {
      _popupResults = null;
      _highlightStart = null;
      _highlightEnd = null;
      _pausedByWordTap = false;
    });
    if (shouldResume) {
      _player.play();
    }
  }

  // --- 1-Tap Auto-Retime Subtitles ---

  String _retimedSidecarPath() {
    final dir = p.dirname(widget.episode.videoPath);
    final stem = p.basenameWithoutExtension(widget.episode.videoPath);
    return p.join(dir, '$stem.ja.retimed.srt');
  }

  String? _findOriginalNonRetimedSubPath() {
    if (_preRetimeOriginalSubPath != null &&
        !_preRetimeOriginalSubPath!.toLowerCase().endsWith('.retimed.srt')) {
      return _preRetimeOriginalSubPath;
    }
    final nonRetimed = widget.availableSeriesSubtitles
        .where((s) => !s.toLowerCase().endsWith('.retimed.srt'))
        .toList();
    return EpisodeMatcher.matchSubtitlesForVideo(
      widget.episode.videoPath,
      nonRetimed,
    ).primarySubtitle;
  }

  bool get _canUndoRetime =>
      _preRetimeBackupCues != null ||
      (_activePrimarySubPath?.toLowerCase().endsWith('.retimed.srt') ?? false);

  Future<void> _runAutoRetime() async {
    if (_primaryCues.isEmpty) {
      _showToast('Load a Japanese subtitle file first.');
      return;
    }
    if (_secondaryCues.isEmpty) {
      _showToast(
        _extractingEmbedded
            ? 'Still scanning MKV embedded subtitles — try again in a moment.'
            : 'No synced reference subtitle track found in this MKV.',
      );
      return;
    }

    setState(() => _retiming = true);
    await Future<void>.delayed(const Duration(milliseconds: 16));

    final originalPath = (_activePrimarySubPath != null &&
            !_activePrimarySubPath!.toLowerCase().endsWith('.retimed.srt'))
        ? _activePrimarySubPath
        : _findOriginalNonRetimedSubPath();
    if (originalPath != null) {
      _preRetimeOriginalSubPath = originalPath;
    }

    List<SubtitleCue> sourceCues = _preRetimeBackupCues ?? _primaryCues;
    bool loadedCleanOriginalFromDisk = false;
    if (_preRetimeBackupCues == null &&
        (_activePrimarySubPath?.toLowerCase().endsWith('.retimed.srt') ?? false) &&
        originalPath != null &&
        await File(originalPath).exists()) {
      try {
        final raw = await SubtitleParser.readSubtitleFile(File(originalPath));
        final parsed = SubtitleParser.parse(raw, fileName: originalPath);
        if (parsed.isNotEmpty) {
          sourceCues = parsed;
          loadedCleanOriginalFromDisk = true;
        }
      } catch (_) {}
    }

    final summary = SubtitleRetimer.alignToReference(
      targetCues: sourceCues,
      referenceCues: _secondaryCues,
    );

    if (!summary.applied) {
      // If a stale .ja.retimed.srt was active from a prior run, clean it up and restore original!
      if (loadedCleanOriginalFromDisk && originalPath != null) {
        final staleFile = File(_retimedSidecarPath());
        if (await staleFile.exists()) {
          try {
            await staleFile.delete();
          } catch (_) {}
        }
        if (!mounted) return;
        setState(() {
          _primaryCues = sourceCues;
          _activePrimarySubPath = originalPath;
          _preRetimeBackupCues = null;
          _subtitleOffsetMs = 0;
          _retiming = false;
        });
        await _persistWatchProgress();
      } else {
        if (!mounted) return;
        setState(() => _retiming = false);
      }

      _showToast(
        summary.alreadyInSync
            ? 'Already in sync — kept original subtitle timing.'
            : 'Could not find a reliable sync match — kept original timing.',
      );
      return;
    }

    // Save retimed `.ja.retimed.srt` alongside the video only when confidence gate passed!
    String? savedPath;
    try {
      savedPath = _retimedSidecarPath();
      await File(savedPath).writeAsString(
        SubtitleParser.toSrt(summary.retimedCues),
      );
    } catch (_) {
      savedPath = null;
    }

    if (!mounted) return;
    setState(() {
      _preRetimeBackupCues ??= List.of(sourceCues);
      _primaryCues = summary.retimedCues;
      _subtitleOffsetMs = 0;
      if (savedPath != null) _activePrimarySubPath = savedPath;
      _retiming = false;
    });
    await _persistWatchProgress();

    final offsetsLabel = summary.segmentOffsetsMs
        .take(3)
        .map((ms) => '${ms >= 0 ? "+" : ""}${(ms / 1000).toStringAsFixed(1)}s')
        .join(', ');
    _showToast(
      'Auto-retimed! (${summary.segmentsCount} ${summary.segmentsCount == 1 ? "segment" : "segments"}: $offsetsLabel)',
    );
  }

  Future<void> _undoAutoRetime() async {
    if (!_canUndoRetime) return;

    // Delete persisted `$stem.ja.retimed.srt` on disk so EpisodeMatcher won't reload it!
    final retimedPath = _retimedSidecarPath();
    final pathsToDelete = <String>{
      retimedPath,
      if (_activePrimarySubPath != null &&
          _activePrimarySubPath!.toLowerCase().endsWith('.retimed.srt'))
        _activePrimarySubPath!,
    };
    for (final pth in pathsToDelete) {
      try {
        final f = File(pth);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }

    final restoredPath = _findOriginalNonRetimedSubPath();
    List<SubtitleCue>? restoredCues = _preRetimeBackupCues;
    if (restoredCues == null &&
        restoredPath != null &&
        await File(restoredPath).exists()) {
      try {
        final raw = await SubtitleParser.readSubtitleFile(File(restoredPath));
        final parsed = SubtitleParser.parse(raw, fileName: restoredPath);
        if (parsed.isNotEmpty) restoredCues = parsed;
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      if (restoredCues != null) {
        _primaryCues = restoredCues;
      }
      _preRetimeBackupCues = null;
      _activePrimarySubPath = restoredPath;
      _subtitleOffsetMs = 0;
    });

    await LibraryRepository.saveWatchProgress(
      videoPath: widget.episode.videoPath,
      positionMs: _position.inMilliseconds,
      durationMs: _duration.inMilliseconds,
      subtitleOffsetMs: _subtitleOffsetMs,
      externalSubPath: restoredPath,
      clearExternalSub: restoredPath == null,
    );
    _showToast('Restored original subtitle timing.');
  }

  Future<void> _pickCustomExternalSubtitle() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['srt', 'ass', 'ssa', 'vtt'],
    );
    if (res == null || res.files.single.path == null) return;
    final srcPath = res.files.single.path!;

    // Copy into series directory so iOS doesn't purge FilePicker's tmp/ inbox!
    String persistentPath = srcPath;
    try {
      final seriesDir = p.dirname(widget.episode.videoPath);
      final dest = p.join(seriesDir, p.basename(srcPath));
      if (srcPath != dest) {
        await File(srcPath).copy(dest);
      }
      persistentPath = dest;
    } catch (_) {}

    final content = await SubtitleParser.readSubtitleFile(File(persistentPath));
    final parsed = SubtitleParser.parse(content, fileName: persistentPath);
    if (!mounted) return;
    if (parsed.isEmpty) {
      _showToast(
        'No readable subtitle timings found in ${p.basename(persistentPath)}',
      );
      return;
    }
    setState(() {
      _activePrimarySubPath = persistentPath;
      if (!persistentPath.toLowerCase().endsWith('.retimed.srt')) {
        _preRetimeOriginalSubPath = persistentPath;
      }
      _selectedEmbeddedPrimaryTrack = null;
      _primaryCues = parsed;
      _preRetimeBackupCues = null;
      _subtitleOffsetMs = 0;
    });
    await _persistWatchProgress();
    _showToast('Loaded ${p.basename(persistentPath)} (${parsed.length} lines)');
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          backgroundColor: const Color(0xE61B1E28),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  void _scheduleHudHide() {
    _hudHideTimer?.cancel();
    if (!_isPlaying) return;
    _hudHideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _isPlaying && _popupResults == null && !_transcriptOpen) {
        setState(() => _hudVisible = false);
      }
    });
  }

  void _toggleHudOrDismissPopup() {
    if (_popupResults != null) {
      _dismissPopup(allowAutoResume: true);
      return;
    }
    setState(() => _hudVisible = !_hudVisible);
    if (_hudVisible) _scheduleHudHide();
  }

  void _measureBottomHud() {
    if (!_hudVisible) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _bottomHudKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        // Bottom HUD is Positioned(bottom: 14), so top edge from screen bottom is 14 + box.size.height
        final totalFromBottom = 14.0 + box.size.height;
        if ((totalFromBottom - _measuredBottomHudTopFromBottom).abs() > 1.0) {
          setState(() => _measuredBottomHudTopFromBottom = totalFromBottom);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_hudVisible) {
      _measureBottomHud();
    }
    final nowSubMs = _effectiveSubTimeMs;
    final activePrimary = _findActiveCue(_primaryCues, nowSubMs);
    final activeSecondary =
        _findActiveCue(_secondaryCues, _position.inMilliseconds);

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Hardware-decoded libmpv Video Surface
          Center(
            child: Video(
              controller: _videoController,
              controls: NoVideoControls,
              fill: Colors.black,
            ),
          ),

          // 2. Touch Gesture Layer (Single-tap HUD / dismiss popup; Double-tap +/-10s edges)
          Row(
            children: [
              Expanded(
                flex: 3,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleHudOrDismissPopup,
                  onDoubleTap: () {
                    final target = (_position.inMilliseconds - 10000).clamp(
                      0,
                      _duration.inMilliseconds > 0
                          ? _duration.inMilliseconds
                          : 999999999,
                    );
                    _player.seek(Duration(milliseconds: target));
                  },
                ),
              ),
              Expanded(
                flex: 4,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleHudOrDismissPopup,
                  onDoubleTap: () => _player.playOrPause(),
                ),
              ),
              Expanded(
                flex: 3,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleHudOrDismissPopup,
                  onDoubleTap: () {
                    final maxMs = _duration.inMilliseconds > 0
                        ? _duration.inMilliseconds
                        : 999999999;
                    final target =
                        (_position.inMilliseconds + 10000).clamp(0, maxMs);
                    _player.seek(Duration(milliseconds: target));
                  },
                ),
              ),
            ],
          ),

          // 3. Smoked-Glass Bottom Player HUD (rendered beneath subtitle layer so glass blur never hides text)
          if (_hudVisible) _buildBottomHud(),

          // 4. Cinema-Grade Crunchyroll / Netflix Japanese Subtitle Overlay
          CinemaSubtitleOverlay(
            primaryCue: activePrimary,
            secondaryCue: activeSecondary,
            showSecondary: _showEnglishSecondary,
            hudVisible: _hudVisible,
            hudBottomClearance: _measuredBottomHudTopFromBottom,
            extraRightMargin: _transcriptOpen ? 348.0 : 0.0,
            config: _subStyle,
            highlightedStart: _highlightStart,
            highlightedEnd: _highlightEnd,
            onTapCharacter: (charIdx, rect) {
              if (activePrimary != null) {
                _onTapSubtitleCharacter(activePrimary, charIdx, rect);
              }
            },
            onSwipePreviousLine: () => _jumpRelativeSubtitleLine(-1),
            onSwipeNextLine: () => _jumpRelativeSubtitleLine(1),
          ),

          // 5. Smoked-Glass Top Player HUD
          if (_hudVisible) _buildTopHud(),

          // 5. Collapsible Live Transcript Drawer
          if (_transcriptOpen) _buildTranscriptDrawer(activePrimary),

          // 6. Floating Yomitan Popup Card (Above Subtitle Sentence)
          if (_popupResults != null)
            YomitanPopupCard(
              results: _popupResults!,
              anchorRect: _popupAnchorRect,
              contextSentence: _activeLookupSentence,
              seriesTitle: widget.episode.seriesName,
              episodeTitle: widget.episode.displayTitle,
              timestampMs: _position.inMilliseconds,
              onSpeak: (text) => _tts.speak(text),
              onClose: () => _dismissPopup(allowAutoResume: true),
            ),
        ],
      ),
    );
  }

  Widget _buildTopHud() {
    return Positioned(
      top: 16,
      left: 20,
      right: 20,
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            SmokedGlassPanel(
              borderRadius: BorderRadius.circular(99),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        widget.episode.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            SmokedGlassPanel(
              borderRadius: BorderRadius.circular(99),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 1-Tap Auto-Retime Quick Action
                  if (_secondaryCues.isNotEmpty && _primaryCues.isNotEmpty)
                    TextButton.icon(
                      onPressed: _retiming ? null : _runAutoRetime,
                      style: TextButton.styleFrom(
                        foregroundColor: KyomiColors.highlightGold,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      icon: _retiming
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_fix_high_rounded, size: 17),
                      label: const Text(
                        'Auto-Retime',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  // Secondary English Peek Toggle
                  if (_secondaryCues.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        setState(
                          () => _showEnglishSecondary = !_showEnglishSecondary,
                        );
                        _scheduleHudHide();
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: _showEnglishSecondary
                            ? KyomiColors.accent
                            : KyomiColors.textSecondary,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      child: Text(
                        _showEnglishSecondary ? 'EN: ON' : 'Peek EN',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Subtitle Size, Sync & Tracks',
                    visualDensity: VisualDensity.compact,
                    onPressed: _openSubtitleSettingsSheet,
                    icon: const Icon(Icons.subtitles_rounded, size: 20),
                  ),
                  IconButton(
                    tooltip: 'Audio Track & Speed',
                    visualDensity: VisualDensity.compact,
                    onPressed: _openAudioAndSpeedSheet,
                    icon: const Icon(Icons.tune_rounded, size: 20),
                  ),
                  IconButton(
                    tooltip: 'Live Transcript',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      setState(() => _transcriptOpen = !_transcriptOpen);
                    },
                    icon: Icon(
                      Icons.menu_book_rounded,
                      size: 20,
                      color: _transcriptOpen
                          ? KyomiColors.accent
                          : KyomiColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomHud() {
    final posMs = _position.inMilliseconds;
    final durMs = _duration.inMilliseconds;
    final sliderMax = durMs > 0 ? durMs.toDouble() : 1.0;
    final sliderVal = posMs.clamp(0, durMs > 0 ? durMs : 1).toDouble();

    return Positioned(
      left: 24,
      right: 24,
      bottom: 14,
      child: SafeArea(
        key: _bottomHudKey,
        top: false,
        child: SmokedGlassPanel(
          borderRadius: BorderRadius.circular(20),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    _formatTime(_position),
                    style: const TextStyle(
                      fontSize: 12,
                      color: KyomiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3.5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6.5,
                        ),
                      ),
                      child: Slider(
                        value: sliderVal,
                        min: 0,
                        max: sliderMax,
                        onChanged: (v) {
                          _hudHideTimer?.cancel();
                          _player.seek(Duration(milliseconds: v.round()));
                        },
                        onChangeEnd: (_) => _scheduleHudHide(),
                      ),
                    ),
                  ),
                  Text(
                    _formatTime(_duration),
                    style: const TextStyle(
                      fontSize: 12,
                      color: KyomiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Subtitle Offset Pill
                  if (_subtitleOffsetMs != 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        'Sub ${_subtitleOffsetMs > 0 ? "+" : ""}${(_subtitleOffsetMs / 1000).toStringAsFixed(1)}s',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: KyomiColors.highlightGold,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Previous Subtitle Line',
                    onPressed: () => _jumpRelativeSubtitleLine(-1),
                    icon: const Icon(Icons.skip_previous_rounded, size: 26),
                  ),
                  IconButton(
                    tooltip: 'Replay Current Line',
                    onPressed: () => _jumpRelativeSubtitleLine(0),
                    icon: const Icon(Icons.replay_rounded, size: 22),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: () {
                      _player.playOrPause();
                      _scheduleHudHide();
                    },
                    iconSize: 36,
                    icon: Icon(
                      _isPlaying
                          ? Icons.pause_circle_filled_rounded
                          : Icons.play_circle_filled_rounded,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Next Subtitle Line',
                    onPressed: () => _jumpRelativeSubtitleLine(1),
                    icon: const Icon(Icons.skip_next_rounded, size: 26),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTranscriptDrawer(SubtitleCue? activeCue) {
    return Positioned(
      top: 74,
      bottom: 96,
      right: 20,
      width: 340,
      child: SmokedGlassPanel(
        borderRadius: BorderRadius.circular(18),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
              child: Row(
                children: [
                  Text(
                    'Transcript (${_primaryCues.length})',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _transcriptOpen = false),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0x22FFFFFF)),
            Expanded(
              child: _primaryCues.isEmpty
                  ? const Center(
                      child: Text(
                        'No Japanese subtitles loaded.',
                        style: TextStyle(color: KyomiColors.textSecondary),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: _primaryCues.length,
                      itemBuilder: (context, idx) {
                        final c = _primaryCues[idx];
                        final isCurrent = activeCue?.index == c.index;
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            final seekMs = (c.startMs + _subtitleOffsetMs)
                                .clamp(0, 999999999);
                            _player.seek(Duration(milliseconds: seekMs));
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isCurrent
                                  ? KyomiColors.accentSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _formatTime(Duration(milliseconds: c.startMs)),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: isCurrent
                                        ? KyomiColors.accent
                                        : KyomiColors.textMuted,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    c.plainText,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: isCurrent
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                      color: isCurrent
                                          ? KyomiColors.highlightGold
                                          : KyomiColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _openSubtitleSettingsSheet() {
    _hudHideTimer?.cancel();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            void updateStyle(SubtitleStyleConfig next) {
              setState(() => _subStyle = next);
              setModalState(() {});
              _persistSubPreferences();
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
                  maxWidth: 620,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'Subtitles, Appearance & Auto-Retime',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _pickCustomExternalSubtitle();
                            },
                            icon: const Icon(Icons.folder_open_rounded, size: 17),
                            label: const Text('Load .SRT / .ASS'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Auto-Retime + Manual Offset Row
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton.icon(
                            onPressed: _secondaryCues.isEmpty
                                ? null
                                : () {
                                    Navigator.pop(ctx);
                                    _runAutoRetime();
                                  },
                            icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                            label: Text(
                              _secondaryCues.isEmpty
                                  ? 'Auto-Retime (No Reference Track)'
                                  : 'Auto-Retime to Embedded Subs',
                            ),
                          ),
                          if (_canUndoRetime)
                            OutlinedButton(
                              onPressed: () async {
                                await _undoAutoRetime();
                                if (ctx.mounted) setModalState(() {});
                              },
                              child: const Text('Undo Retime'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // Manual Fine Offset Buttons
                      Row(
                        children: [
                          const Text(
                            'Manual Timing Offset:',
                            style: TextStyle(color: KyomiColors.textSecondary),
                          ),
                          const SizedBox(width: 12),
                          for (final delta in [-1000, -100, 100, 1000])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  minimumSize: const Size(0, 34),
                                ),
                                onPressed: () {
                                  setState(() => _subtitleOffsetMs += delta);
                                  setModalState(() {});
                                },
                                child: Text(
                                  '${delta > 0 ? "+" : ""}${(delta / 1000).toStringAsFixed(1)}s',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          TextButton(
                            onPressed: () {
                              setState(() => _subtitleOffsetMs = 0);
                              setModalState(() {});
                            },
                            child: Text(
                              '${(_subtitleOffsetMs / 1000).toStringAsFixed(1)}s (Reset)',
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 24),

                      // Live Cinema Size Slider
                      Text(
                        'Cinema Font Size (${_subStyle.ipadFontSize.round()} pt)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Slider(
                        value: _subStyle.ipadFontSize,
                        min: 24,
                        max: 72,
                        divisions: 48,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(ipadFontSize: v)),
                      ),

                      Text(
                        'Black Outline Thickness (${_subStyle.strokeWidth.toStringAsFixed(1)} px)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Slider(
                        value: _subStyle.strokeWidth,
                        min: 2.0,
                        max: 9.0,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(strokeWidth: v)),
                      ),

                      Text(
                        'Vertical Bottom Margin (${_subStyle.bottomMargin.round()} px)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Slider(
                        value: _subStyle.bottomMargin,
                        min: 10,
                        max: 120,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(bottomMargin: v)),
                      ),

                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Auto-Resume Video When Closing Yomitan Popup'),
                        value: _autoResumeOnDismiss,
                        onChanged: (v) {
                          setState(() => _autoResumeOnDismiss = v);
                          setModalState(() {});
                          _persistSubPreferences();
                        },
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Render Inline Broadcast Furigana (魔法(まほう))'),
                        value: _subStyle.showFurigana,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(showFurigana: v)),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Hide Closed-Caption Sound Effects [効果音]'),
                        value: _subStyle.filterSoundEffects,
                        onChanged: (v) => updateStyle(
                          _subStyle.copyWith(filterSoundEffects: v),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Show Semi-Transparent Dark Subtitle Box'),
                        value: _subStyle.showBackgroundWindow,
                        onChanged: (v) => updateStyle(
                          _subStyle.copyWith(showBackgroundWindow: v),
                        ),
                      ),

                      if (widget.availableSeriesSubtitles.isNotEmpty ||
                          _embeddedSubs.tracks.isNotEmpty ||
                          _primaryCues.isNotEmpty) ...[
                        const Divider(height: 24),
                        Text(
                          'Primary Subtitle Track (${_primaryCues.length} lines active)',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('Off'),
                              selected: _primaryCues.isEmpty,
                              onSelected: (_) {
                                setState(() {
                                  _primaryCues = const [];
                                  _selectedEmbeddedPrimaryTrack = null;
                                  _activePrimarySubPath = null;
                                });
                                setModalState(() {});
                              },
                            ),
                            for (final extPath in widget.availableSeriesSubtitles)
                              ChoiceChip(
                                label: Text(p.basename(extPath)),
                                selected: _activePrimarySubPath == extPath &&
                                    _selectedEmbeddedPrimaryTrack == null &&
                                    _primaryCues.isNotEmpty,
                                onSelected: (_) async {
                                  final raw = await SubtitleParser.readSubtitleFile(
                                    File(extPath),
                                  );
                                  final parsed = SubtitleParser.parse(
                                    raw,
                                    fileName: extPath,
                                  );
                                  if (!mounted) return;
                                  setState(() {
                                    _activePrimarySubPath = extPath;
                                    if (!extPath.toLowerCase().endsWith('.retimed.srt')) {
                                      _preRetimeOriginalSubPath = extPath;
                                    }
                                    _selectedEmbeddedPrimaryTrack = null;
                                    _primaryCues = parsed;
                                    _preRetimeBackupCues = null;
                                  });
                                  setModalState(() {});
                                  await _persistWatchProgress();
                                },
                              ),
                            for (final t in _embeddedSubs.tracks)
                              ChoiceChip(
                                label: Text('MKV: ${t.displayLabel}'),
                                selected: _selectedEmbeddedPrimaryTrack ==
                                        t.trackNumber &&
                                    _primaryCues.isNotEmpty,
                                onSelected: (_) {
                                  final cues =
                                      _embeddedSubs.cuesByTrack[t.trackNumber] ??
                                          const [];
                                  setState(() {
                                    _selectedEmbeddedPrimaryTrack = t.trackNumber;
                                    _activePrimarySubPath = null;
                                    _primaryCues = cues;
                                  });
                                  setModalState(() {});
                                },
                              ),
                          ],
                        ),
                      ],

                      if (_embeddedSubs.tracks.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Reference / Peek English Track (Used for Auto-Retime)',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final t in _embeddedSubs.tracks)
                              ChoiceChip(
                                label: Text(t.displayLabel),
                                selected: _selectedEmbeddedSecondaryTrack ==
                                    t.trackNumber,
                                onSelected: (_) {
                                  final cues =
                                      _embeddedSubs.cuesByTrack[t.trackNumber] ??
                                          const [];
                                  setState(() {
                                    _selectedEmbeddedSecondaryTrack =
                                        t.trackNumber;
                                    _secondaryCues = cues;
                                  });
                                  setModalState(() {});
                                },
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openAudioAndSpeedSheet() {
    final audioTracks = _player.state.tracks.audio;
    final currentAudio = _player.state.track.audio;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Audio Track',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final track in audioTracks)
                          if (track.id != 'no')
                            ChoiceChip(
                              label: Text(
                                [
                                  if (track.title != null && track.title!.isNotEmpty)
                                    track.title!,
                                  if (track.language != null &&
                                      track.language!.isNotEmpty)
                                    '[${track.language!.toUpperCase()}]',
                                  if (track.title == null && track.language == null)
                                    'Track ${track.id}',
                                ].join(' '),
                              ),
                              selected: currentAudio.id == track.id,
                              onSelected: (_) {
                                _player.setAudioTrack(track);
                                Navigator.pop(ctx);
                              },
                            ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Playback Speed',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final rate in [0.75, 0.9, 1.0, 1.15, 1.25, 1.5])
                          ChoiceChip(
                            label: Text('${rate}x'),
                            selected: (_playbackRate - rate).abs() < 0.01,
                            onSelected: (_) {
                              setState(() => _playbackRate = rate);
                              _player.setRate(rate);
                              setModalState(() {});
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _formatTime(Duration d) {
    final totalSec = d.inSeconds;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
