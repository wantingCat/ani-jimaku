import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../core/theme/kyomi_theme.dart';
import '../player/video_player_screen.dart';
import 'library_repository.dart';
import 'series_detail_screen.dart';
import 'series_metadata_service.dart';

class LibraryView extends StatefulWidget {
  final VoidCallback onOpenWifiTransfer;

  const LibraryView({super.key, required this.onOpenWifiTransfer});

  @override
  State<LibraryView> createState() => LibraryViewState();
}

class LibraryViewState extends State<LibraryView> {
  LibrarySnapshot? _snapshot;
  bool _loading = true;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    if (_snapshot == null) {
      setState(() => _loading = true);
    }
    final snap = await LibraryRepository.scanLibrary();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _loading = false;
    });

    // Non-blocking background AniList artwork/episode metadata resolution
    unawaited(_backgroundHydrateMetadata(snap.seriesList));
  }

  Future<void> _backgroundHydrateMetadata(List<SeriesFolder> folders) async {
    for (final folder in folders) {
      if (!mounted) return;
      if (folder.metadata != null) continue;
      final updated = await SeriesMetadataService.ensureFetchedForSeries(
        seriesDirPath: folder.directoryPath,
        folderName: folder.name,
        sampleVideoPath:
            folder.episodes.isNotEmpty ? folder.episodes.first.videoPath : null,
      );
      if (updated && mounted) {
        final refreshed = await LibraryRepository.scanLibrary();
        if (mounted) {
          setState(() => _snapshot = refreshed);
        }
      }
    }
  }

  Future<void> _promptNewSeries() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KyomiColors.bgSurface,
        title: const Text('New Anime Folder'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'e.g. Sousou no Frieren',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      await LibraryRepository.ensureSeriesFolder(name);
      await _importFromDeviceFiles(targetSeries: name);
    }
  }

  Future<void> _importFromDeviceFiles({String? targetSeries}) async {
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

    String series = targetSeries ?? 'Unsorted Anime';
    if (targetSeries == null) {
      final picked = await _askTargetSeriesDialog();
      if (picked == null) return;
      series = picked;
    }

    setState(() => _importing = true);
    try {
      final destDir = await LibraryRepository.ensureSeriesFolder(series);
      for (final f in result.files) {
        if (f.path == null) continue;
        final src = File(f.path!);
        final destPath = p.join(destDir.path, p.basename(f.path!));
        if (src.path != destPath) {
          await src.copy(destPath);
        }
      }
      await reload();
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<String?> _askTargetSeriesDialog() async {
    final existing = _snapshot?.seriesList.map((s) => s.name).toList() ?? [];
    final options = <String>{...existing, 'Unsorted Anime'}.toList();
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: KyomiColors.bgSurface,
        title: const Text('Import Into Anime Series'),
        children: [
          SimpleDialogOption(
            onPressed: () async {
              Navigator.pop(ctx);
              await _promptNewSeries();
            },
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.add_rounded, size: 18, color: KyomiColors.accent),
                  SizedBox(width: 10),
                  Text(
                    'Create New Series Folder...',
                    style: TextStyle(
                      fontSize: 14.5,
                      color: KyomiColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          for (final s in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text('🎬  $s', style: const TextStyle(fontSize: 15)),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openSeriesDetail(SeriesFolder folder) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SeriesDetailScreen(initialFolder: folder),
      ),
    );
    await reload();
  }

  Future<void> _openPlayer(EpisodeItem ep, SeriesFolder folder) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoPlayerScreen(
          episode: ep,
          availableSeriesSubtitles: folder.allSubtitlePaths,
        ),
      ),
    );
    await reload();
  }

  Future<void> _showPosterContextMenu(SeriesFolder folder) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(
                  Icons.movie_filter_rounded,
                  color: KyomiColors.accent,
                ),
                title: Text(
                  folder.displayTitle,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  '${folder.episodes.length} episodes • ${LibraryRepository.formatBytes(folder.totalBytes)}',
                  style: const TextStyle(color: KyomiColors.textSecondary),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.add_circle_outline_rounded),
                title: const Text('Add Episodes or Subtitles'),
                onTap: () => Navigator.pop(ctx, 'add'),
              ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: KyomiColors.danger,
                ),
                title: const Text(
                  'Delete Series & Cached Artwork',
                  style: TextStyle(color: KyomiColors.danger),
                ),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );

    if (action == 'add') {
      await _importFromDeviceFiles(targetSeries: folder.name);
    } else if (action == 'delete' && mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: KyomiColors.bgSurface,
          title: Text('Delete "${folder.displayTitle}"?'),
          content: Text(
            'This removes all episodes, subtitles, and cached poster/banner metadata (${LibraryRepository.formatBytes(folder.totalBytes)}) from your device.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: KyomiColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (ok == true) {
        await LibraryRepository.deleteSeries(folder);
        await reload();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final screenW = MediaQuery.sizeOf(context).width;
    final isWide = screenW >= 680;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: isWide ? 24 : 16,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF231D3F), Color(0xFF16192B)],
                ),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: const Color(0x44A78BFA)),
              ),
              child: const Text(
                '興味',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                ),
              ),
            ),
            const SizedBox(width: 12),
            const Flexible(
              child: Text(
                'Kyomi',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 19),
              ),
            ),
            if (isWide) ...[
              const SizedBox(width: 8),
              const Text(
                'ライブラリ',
                style: TextStyle(
                  fontSize: 12,
                  color: KyomiColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (snap != null && snap.totalStorageBytes > 0) ...[
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: KyomiColors.bgSurface,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: KyomiColors.borderSubtle),
                ),
                child: Text(
                  LibraryRepository.formatBytes(snap.totalStorageBytes),
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: KyomiColors.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          if (isWide) ...[
            TextButton.icon(
              onPressed: _promptNewSeries,
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('New Show'),
            ),
            TextButton.icon(
              onPressed: _importing ? null : () => _importFromDeviceFiles(),
              icon: const Icon(Icons.file_open_outlined, size: 18),
              label: Text(_importing ? 'Importing...' : 'Import Files'),
            ),
          ] else ...[
            IconButton(
              tooltip: 'New Show Folder',
              onPressed: _promptNewSeries,
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
            IconButton(
              tooltip: 'Import Files',
              onPressed: _importing ? null : () => _importFromDeviceFiles(),
              icon: const Icon(Icons.file_open_outlined),
            ),
          ],
          IconButton(
            tooltip: 'Refresh Library',
            onPressed: reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          SizedBox(width: isWide ? 12 : 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : (snap == null || snap.seriesList.isEmpty)
              ? _buildEmptyState()
              : RefreshIndicator(
                  onRefresh: reload,
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      if (snap.continueWatching != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              isWide ? 28 : 16,
                              12,
                              isWide ? 28 : 16,
                              26,
                            ),
                            child: _buildContinueWatchingHero(snap, isWide),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            isWide ? 28 : 16,
                            snap.continueWatching == null ? 14 : 0,
                            isWide ? 28 : 16,
                            14,
                          ),
                          child: Row(
                            children: [
                              const Text(
                                'LIBRARY',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.3,
                                  color: KyomiColors.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'ライブラリ',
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
                                  '${snap.seriesList.length}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: KyomiColors.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          isWide ? 28 : 16,
                          0,
                          isWide ? 28 : 16,
                          44,
                        ),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: isWide ? 205 : 170,
                            mainAxisSpacing: isWide ? 24 : 18,
                            crossAxisSpacing: isWide ? 20 : 14,
                            childAspectRatio: 0.55,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (ctx, idx) =>
                                _buildPosterCard(snap.seriesList[idx]),
                            childCount: snap.seriesList.length,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _buildContinueWatchingHero(LibrarySnapshot snap, bool isWide) {
    final ep = snap.continueWatching!;
    final folder = snap.seriesList.firstWhere(
      (s) => s.name == ep.seriesName,
      orElse: () => snap.seriesList.first,
    );
    final backdrop = folder.bannerPath ?? folder.posterPath;

    return Container(
      decoration: BoxDecoration(
        color: KyomiColors.bgSurface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 24,
            offset: Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (backdrop != null)
            Positioned.fill(
              child: Opacity(
                opacity: 0.28,
                child: Image.file(
                  File(backdrop),
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    const Color(0xF20F111C),
                    const Color(0xD912141F),
                    const Color(0xB8181B29),
                  ],
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                ),
              ),
            ),
          ),
          InkWell(
            onTap: () => _openSeriesDetail(folder),
            child: Padding(
              padding: EdgeInsets.all(isWide ? 22 : 16),
              child: Row(
                children: [
                  if (folder.posterPath != null) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        File(folder.posterPath!),
                        width: isWide ? 68 : 54,
                        height: isWide ? 102 : 81,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                    SizedBox(width: isWide ? 18 : 14),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Text(
                              'CONTINUE WATCHING',
                              style: TextStyle(
                                fontSize: 10.5,
                                letterSpacing: 1.2,
                                fontWeight: FontWeight.w800,
                                color: KyomiColors.accent,
                              ),
                            ),
                            SizedBox(width: 8),
                            Text(
                              '続きから',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: KyomiColors.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          folder.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: isWide ? 20 : 16.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${ep.formattedEpisodeBadge}  •  ${ep.episodeTitleEn ?? ep.displayTitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: KyomiColors.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: SizedBox(
                            height: 5,
                            width: double.infinity,
                            child: ColoredBox(
                              color: const Color(0x24FFFFFF),
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: ep.progressFraction.clamp(0.03, 1.0),
                                child: const DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: KyomiColors.progressGradient,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: isWide ? 22 : 12),
                  GradientCtaButton(
                    onPressed: () => _openPlayer(ep, folder),
                    icon: Icons.play_arrow_rounded,
                    label: isWide ? 'Resume' : 'Play',
                    padding: EdgeInsets.symmetric(
                      horizontal: isWide ? 20 : 14,
                      vertical: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPosterCard(SeriesFolder folder) {
    final meta = folder.metadata;
    final subLabel = meta?.titleNative ??
        (meta?.seasonYear != null
            ? '${meta!.seasonYear} • ${LibraryRepository.formatBytes(folder.totalBytes)}'
            : LibraryRepository.formatBytes(folder.totalBytes));

    return GestureDetector(
      onTap: () => _openSeriesDetail(folder),
      onLongPress: () => _showPosterContextMenu(folder),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 2:3 Poster Image Card
          AspectRatio(
            aspectRatio: 2 / 3,
            child: Container(
              decoration: BoxDecoration(
                color: KyomiColors.bgSurface,
                borderRadius: BorderRadius.circular(13),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 16,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (folder.posterPath != null)
                    Image.file(
                      File(folder.posterPath!),
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) =>
                          _buildPosterFallback(folder),
                    )
                  else
                    _buildPosterFallback(folder),

                  // Bottom subtle dark vignette for progress readability
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 54,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xCC080910)],
                        ),
                      ),
                    ),
                  ),

                  // Top-left AniList Score Pill
                  if (meta?.averageScore != null)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xCC0B0D14),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          '★ ${(meta!.averageScore! / 10).toStringAsFixed(1)}',
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: KyomiColors.highlightGold,
                          ),
                        ),
                      ),
                    ),

                  // Top-right Episode Count Pill
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC0B0D14),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        folder.watchedEpisodesCount > 0
                            ? '${folder.watchedEpisodesCount}/${folder.episodes.length} EP'
                            : '${folder.episodes.length} EP',
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),

                  // Bottom Watch Progress Strip
                  if (folder.seriesProgressFraction > 0.01)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 4,
                      child: ColoredBox(
                        color: const Color(0x44000000),
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: folder.seriesProgressFraction,
                          child: const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: KyomiColors.progressGradient,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 9),
          Text(
            folder.displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: KyomiColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              color: KyomiColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPosterFallback(SeriesFolder folder) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF231D3F), Color(0xFF131626)],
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
          const SizedBox(height: 10),
          Text(
            folder.displayTitle,
            maxLines: 3,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.3,
              color: KyomiColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF231D3F), Color(0xFF131626)],
                  ),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: const Color(0x44A78BFA)),
                ),
                child: const Text(
                  '興味',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Your Anime Library is Empty',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              const Text(
                'Drop .MKV videos, Japanese .SRT / .ASS subtitles, and Yomitan .ZIP dictionaries from your PC browser over Wi-Fi — Kyomi automatically pairs episodes and fetches posters.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: KyomiColors.textSecondary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  GradientCtaButton(
                    onPressed: widget.onOpenWifiTransfer,
                    icon: Icons.wifi_tethering_rounded,
                    label: 'Start Wi-Fi Transfer',
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _importFromDeviceFiles(),
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Import from Files'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
