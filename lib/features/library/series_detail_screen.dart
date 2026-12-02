import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../core/theme/kyomi_theme.dart';
import '../player/video_player_screen.dart';
import 'library_repository.dart';
import 'series_metadata_service.dart';

class SeriesDetailScreen extends StatefulWidget {
  final SeriesFolder initialFolder;

  const SeriesDetailScreen({super.key, required this.initialFolder});

  @override
  State<SeriesDetailScreen> createState() => _SeriesDetailScreenState();
}

class _SeriesDetailScreenState extends State<SeriesDetailScreen> {
  late SeriesFolder _folder;
  bool _synopsisExpanded = false;
  bool _importing = false;
  bool _fetchingMeta = false;

  @override
  void initState() {
    super.initState();
    _folder = widget.initialFolder;
    _autoEnsureMetadata();
  }

  Future<void> _autoEnsureMetadata() async {
    if (_folder.metadata != null) return;
    setState(() => _fetchingMeta = true);
    final updated = await SeriesMetadataService.ensureFetchedForSeries(
      seriesDirPath: _folder.directoryPath,
      folderName: _folder.name,
      sampleVideoPath:
          _folder.episodes.isNotEmpty ? _folder.episodes.first.videoPath : null,
    );
    if (!mounted) return;
    setState(() => _fetchingMeta = false);
    if (updated) {
      await _reloadFolder();
    }
  }

  Future<void> _reloadFolder() async {
    final snap = await LibraryRepository.scanLibrary();
    if (!mounted) return;
    final match = snap.seriesList
        .where(
          (s) =>
              p.normalize(s.directoryPath).toLowerCase() ==
              p.normalize(_folder.directoryPath).toLowerCase(),
        )
        .firstOrNull;
    if (match == null) {
      // Series folder was emptied or deleted — return cleanly to Library!
      Navigator.of(context).pop();
      return;
    }
    setState(() => _folder = match);
  }

  Future<void> _openPlayer(EpisodeItem ep) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoPlayerScreen(
          episode: ep,
          availableSeriesSubtitles: _folder.allSubtitlePaths,
        ),
      ),
    );
    await _reloadFolder();
  }

  Future<void> _importFilesIntoSeries() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: [
        'mkv',
        'mp4',
        'webm',
        'm4v',
        'mov',
        'srt',
        'ass',
        'ssa',
        'vtt',
      ],
    );
    if (result == null || result.files.isEmpty) return;

    setState(() => _importing = true);
    try {
      final destDir = await LibraryRepository.ensureSeriesFolder(_folder.name);
      for (final f in result.files) {
        if (f.path == null) continue;
        final src = File(f.path!);
        final destPath = p.join(destDir.path, p.basename(f.path!));
        if (src.path != destPath) {
          await src.copy(destPath);
        }
      }
      await _reloadFolder();
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _manualPairSubtitle(EpisodeItem ep) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Pair Subtitle for ${ep.formattedEpisodeBadge}',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              if (_folder.allSubtitlePaths.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'No subtitle files in this series folder yet.',
                    style: TextStyle(color: KyomiColors.textSecondary),
                  ),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final sp in _folder.allSubtitlePaths)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.subtitles_outlined,
                            color: KyomiColors.accent,
                          ),
                          title: Text(p.basename(sp)),
                          selected: sp == ep.primarySubtitlePath,
                          onTap: () => Navigator.pop(ctx, sp),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  final res = await FilePicker.platform.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['srt', 'ass', 'ssa', 'vtt'],
                  );
                  if (res != null &&
                      res.files.single.path != null &&
                      ctx.mounted) {
                    final src = File(res.files.single.path!);
                    final dest = p.join(
                      _folder.directoryPath,
                      p.basename(src.path),
                    );
                    if (src.path != dest) await src.copy(dest);
                    if (ctx.mounted) Navigator.pop(ctx, dest);
                  }
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('Browse Subtitle File from Device'),
              ),
            ],
          ),
        ),
      ),
    );

    if (chosen != null) {
      await LibraryRepository.saveWatchProgress(
        videoPath: ep.videoPath,
        positionMs: ep.watchedPositionMs,
        durationMs: ep.totalDurationMs,
        subtitleOffsetMs: ep.subtitleOffsetMs,
        externalSubPath: chosen,
      );
      await _reloadFolder();
    }
  }

  Future<void> _confirmDeleteSeries() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KyomiColors.bgSurface,
        title: Text('Delete "${_folder.displayTitle}"?'),
        content: Text(
          'This permanently deletes all ${_folder.episodes.length} episodes, subtitles, and cached poster/banner metadata (${LibraryRepository.formatBytes(_folder.totalBytes)}) from your device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: KyomiColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await LibraryRepository.deleteSeries(_folder);
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _openMatchAnimeSheet() async {
    final initialQuery = SeriesMetadataService.deriveSearchQuery(
      _folder.name,
      sampleVideoPath:
          _folder.episodes.isNotEmpty ? _folder.episodes.first.videoPath : null,
    );

    final picked = await showModalBottomSheet<AniListCandidate>(
      context: context,
      isScrollControlled: true,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _AniListMatchSheet(
        initialQuery: initialQuery.isEmpty ? _folder.name : initialQuery,
      ),
    );

    if (picked != null && mounted) {
      setState(() => _fetchingMeta = true);
      await SeriesMetadataService.applyCandidate(_folder.directoryPath, picked);
      if (!mounted) return;
      setState(() => _fetchingMeta = false);
      await _reloadFolder();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 700;
    final meta = _folder.metadata;
    final resumeEp = _folder.resumeEpisode;

    return Scaffold(
      backgroundColor: KyomiColors.bgDeep,
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: _buildHeroSection(isWide, meta, resumeEp),
          ),
          if (meta?.synopsis != null && meta!.synopsis!.isNotEmpty)
            SliverToBoxAdapter(
              child: _buildSynopsisSection(meta.synopsis!, isWide),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isWide ? 32 : 20,
                22,
                isWide ? 32 : 20,
                10,
              ),
              child: Row(
                children: [
                  const Text(
                    'EPISODES',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.3,
                      color: KyomiColors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'エピソード',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: KyomiColors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: KyomiColors.bgElevated,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      '${_folder.episodes.length}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: KyomiColors.accent,
                      ),
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _importing ? null : _importFilesIntoSeries,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text(_importing ? 'Importing...' : 'Add Files'),
                  ),
                ],
              ),
            ),
          ),
          if (_folder.episodes.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 32, vertical: 28),
                child: Text(
                  'Subtitles uploaded — drop or import matching .mkv/.mp4 video files to start watching.',
                  style: TextStyle(color: KyomiColors.textSecondary),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                isWide ? 32 : 16,
                0,
                isWide ? 32 : 16,
                48,
              ),
              sliver: SliverList.separated(
                itemCount: _folder.episodes.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (ctx, idx) =>
                    _buildEpisodeRow(_folder.episodes[idx], isWide),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeroSection(
    bool isWide,
    SeriesMetadata? meta,
    EpisodeItem? resumeEp,
  ) {
    final bannerHeight = isWide ? 290.0 : 210.0;
    final posterWidth = isWide ? 156.0 : 112.0;
    final posterHeight = posterWidth * 1.5;
    final heroBackdropPath = _folder.bannerPath ?? _folder.posterPath;
    final horizPad = isWide ? 32.0 : 20.0;

    return Stack(
      children: [
        // 1. Full-bleed 16:9 Banner Backdrop + Tokyo Night Vignette
        SizedBox(
          height: bannerHeight + (isWide ? 115 : 135),
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (heroBackdropPath != null)
                Image.file(
                  File(heroBackdropPath),
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  errorBuilder: (_, __, ___) => _buildAtmosphericFallback(),
                )
              else
                _buildAtmosphericFallback(),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.35, 0.72, 1.0],
                    colors: [
                      const Color(0x77080910),
                      const Color(0x990B0D14),
                      const Color(0xEB0B0D14),
                      KyomiColors.bgDeep,
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // 2. Top Navigation + Metadata Actions Bar
        SafeArea(
          bottom: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(horizPad, 12, horizPad, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SmokedGlassPanel(
                      borderRadius: BorderRadius.circular(99),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(
                              Icons.arrow_back_ios_new_rounded,
                              size: 17,
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.only(right: 12),
                            child: Text(
                              'Library',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    SmokedGlassPanel(
                      borderRadius: BorderRadius.circular(99),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_fetchingMeta)
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 10),
                              child: SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          IconButton(
                            tooltip: 'Match / Change Anime Poster (AniList)',
                            visualDensity: VisualDensity.compact,
                            onPressed: _openMatchAnimeSheet,
                            icon: const Icon(
                              Icons.manage_search_rounded,
                              size: 21,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Delete Series & Cached Metadata',
                            visualDensity: VisualDensity.compact,
                            onPressed: _confirmDeleteSeries,
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                              color: Color(0xFFFF8A80),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                SizedBox(height: isWide ? 110 : 72),

                // 3. Poster + Native Title + Display Title + Metadata Badges + Resume CTA
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // 2:3 Series Poster
                    Container(
                      width: posterWidth,
                      height: posterHeight,
                      decoration: BoxDecoration(
                        color: KyomiColors.bgSurface,
                        borderRadius: BorderRadius.circular(14),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x99000000),
                            blurRadius: 24,
                            offset: Offset(0, 10),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: _folder.posterPath != null
                          ? Image.file(
                              File(_folder.posterPath!),
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  _buildPosterPlaceholder(),
                            )
                          : _buildPosterPlaceholder(),
                    ),
                    SizedBox(width: isWide ? 24 : 16),

                    // Title & Badges Column
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (meta?.titleNative != null &&
                              meta!.titleNative!.isNotEmpty) ...[
                            Text(
                              meta.titleNative!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: KyomiColors.accent,
                                letterSpacing: 0.4,
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],
                          Text(
                            _folder.displayTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isWide ? 28 : 20,
                              fontWeight: FontWeight.w800,
                              height: 1.15,
                              letterSpacing: -0.3,
                            ),
                          ),
                          if (meta?.englishOrAltTitle != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              meta!.englishOrAltTitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                color: KyomiColors.textSecondary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 7,
                            runSpacing: 6,
                            children: [
                              if (meta?.format != null)
                                _buildMetaBadge(meta!.format!),
                              if (meta?.seasonYear != null)
                                _buildMetaBadge(
                                  meta!.season != null
                                      ? '${meta.season} ${meta.seasonYear}'
                                      : '${meta.seasonYear}',
                                ),
                              if (meta?.averageScore != null)
                                _buildMetaBadge(
                                  '★ ${(meta!.averageScore! / 10).toStringAsFixed(1)}',
                                  textColor: KyomiColors.highlightGold,
                                ),
                              if (meta?.studio != null)
                                _buildMetaBadge(meta!.studio!),
                              _buildMetaBadge(
                                LibraryRepository.formatBytes(_folder.totalBytes),
                              ),
                            ],
                          ),
                          if (meta != null && meta.genres.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final g in meta.genres)
                                  Text(
                                    '#$g',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: KyomiColors.textMuted,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (resumeEp != null)
                                GradientCtaButton(
                                  onPressed: () => _openPlayer(resumeEp),
                                  icon: Icons.play_arrow_rounded,
                                  label: resumeEp.watchedPositionMs > 5000
                                      ? 'Resume ${resumeEp.formattedEpisodeBadge}'
                                      : 'Play ${resumeEp.formattedEpisodeBadge}',
                                ),
                              if (meta == null || meta.unmatched)
                                OutlinedButton.icon(
                                  onPressed: _openMatchAnimeSheet,
                                  icon: const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 16,
                                  ),
                                  label: const Text('Match Poster'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSynopsisSection(String synopsis, bool isWide) {
    final horizPad = isWide ? 32.0 : 20.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizPad, 18, horizPad, 0),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _synopsisExpanded = !_synopsisExpanded),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: KyomiColors.bgSurface,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    'SYNOPSIS',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                      color: KyomiColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'あらすじ',
                    style: TextStyle(
                      fontSize: 11,
                      color: KyomiColors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _synopsisExpanded ? 'Show less' : 'Read more',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: KyomiColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                synopsis,
                maxLines: _synopsisExpanded ? 30 : 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: KyomiColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEpisodeRow(EpisodeItem ep, bool isWide) {
    final isIntEp = ep.episodeNumber != null &&
        (ep.episodeNumber! - ep.episodeNumber!.roundToDouble()).abs() < 0.001;
    final epNumLabel = ep.episodeNumber != null
        ? (isIntEp
            ? ep.episodeNumber!.round().toString().padLeft(2, '0')
            : ep.episodeNumber!.toString())
        : '—';
    final jpEpLabel =
        isIntEp ? '第${ep.episodeNumber!.round()}話' : null;

    final mainTitle = ep.episodeTitleEn ?? ep.displayTitle;

    return Material(
      color: KyomiColors.bgSurface,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openPlayer(ep),
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isWide ? 18 : 14,
                vertical: 13,
              ),
              child: Row(
                children: [
                  // Episode Number Tile
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: ep.isCompleted
                          ? const Color(0x1F4ADE80)
                          : KyomiColors.bgElevated,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          epNumLabel,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: ep.isCompleted
                                ? KyomiColors.freqGreen
                                : KyomiColors.accent,
                          ),
                        ),
                        if (jpEpLabel != null)
                          Text(
                            jpEpLabel,
                            style: const TextStyle(
                              fontSize: 9.5,
                              color: KyomiColors.textMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),

                  // Episode Title + Japanese Title + Subtitle & Size Badges
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          mainTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (ep.episodeTitleJa != null &&
                            ep.episodeTitleJa!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            ep.episodeTitleJa!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: KyomiColors.textSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              LibraryRepository.formatBytes(ep.fileSizeBytes),
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: KyomiColors.textMuted,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: ep.hasExternalSubtitle
                                    ? const Color(0x204ADE80)
                                    : const Color(0x20FFD166),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                ep.hasExternalSubtitle
                                    ? 'JP Sub: ${p.basename(ep.primarySubtitlePath!)}'
                                    : 'Embedded Sub · Pair',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: ep.hasExternalSubtitle
                                      ? KyomiColors.freqGreen
                                      : KyomiColors.highlightGold,
                                ),
                              ),
                            ),
                            if (ep.isCompleted)
                              const Text(
                                'Watched ✓',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: KyomiColors.freqGreen,
                                ),
                              )
                            else if (ep.progressFraction > 0.02)
                              Text(
                                '${(ep.progressFraction * 100).round()}%',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: KyomiColors.accent,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  IconButton(
                    tooltip: 'Pair / Change Subtitle File',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _manualPairSubtitle(ep),
                    icon: const Icon(
                      Icons.subtitles_outlined,
                      size: 20,
                      color: KyomiColors.textSecondary,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Delete Episode',
                    visualDensity: VisualDensity.compact,
                    onPressed: () async {
                      await LibraryRepository.deleteEpisode(ep);
                      await _reloadFolder();
                    },
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: KyomiColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (ep.progressFraction > 0.01)
              SizedBox(
                height: 3.5,
                width: double.infinity,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: ep.progressFraction,
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: KyomiColors.progressGradient,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetaBadge(String label, {Color? textColor}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: KyomiColors.bgElevated,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: textColor ?? KyomiColors.textSecondary,
        ),
      ),
    );
  }

  Widget _buildAtmosphericFallback() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color(0xFF261C4A),
            Color(0xFF16192B),
            KyomiColors.bgDeep,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
    );
  }

  Widget _buildPosterPlaceholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF231F3D), Color(0xFF141726)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      padding: const EdgeInsets.all(14),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Text(
            '興味',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: Color(0x55A78BFA),
              letterSpacing: 2,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _folder.name,
            maxLines: 3,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: KyomiColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _AniListMatchSheet extends StatefulWidget {
  final String initialQuery;

  const _AniListMatchSheet({required this.initialQuery});

  @override
  State<_AniListMatchSheet> createState() => _AniListMatchSheetState();
}

class _AniListMatchSheetState extends State<_AniListMatchSheet> {
  late final TextEditingController _ctrl;
  List<AniListCandidate> _results = const [];
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialQuery);
    _runSearch(widget.initialQuery);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _runSearch(String q) async {
    if (q.trim().isEmpty) return;
    setState(() => _searching = true);
    final res = await SeriesMetadataService.searchCandidates(q);
    if (!mounted) return;
    setState(() {
      _results = res;
      _searching = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 18, 20, 18 + bottomInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.78,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Match Anime Poster & Metadata (AniList)',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              const Text(
                'Cached inside this series folder — automatically deleted when the folder is removed.',
                style: TextStyle(fontSize: 12, color: KyomiColors.textMuted),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      autofocus: false,
                      decoration: InputDecoration(
                        hintText: 'Search anime title...',
                        filled: true,
                        fillColor: KyomiColors.bgElevated,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onSubmitted: _runSearch,
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _searching ? null : () => _runSearch(_ctrl.text),
                    child: const Text('Search'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_searching)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_results.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      'No AniList matches found. Check your connection or try another title.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: KyomiColors.textSecondary),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _results.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final c = _results[i];
                      return Material(
                        color: KyomiColors.bgElevated,
                        borderRadius: BorderRadius.circular(12),
                        child: ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          onTap: () => Navigator.pop(ctx, c),
                          title: Text(
                            c.titleRomaji ?? c.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            [
                              if (c.titleNative != null) c.titleNative!,
                              if (c.format != null) c.format!,
                              if (c.seasonYear != null) '${c.seasonYear}',
                              if (c.totalEpisodes != null)
                                '${c.totalEpisodes} eps',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: KyomiColors.textSecondary,
                            ),
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: KyomiColors.accent,
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
