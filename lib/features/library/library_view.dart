import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../core/theme/kyomi_theme.dart';
import '../player/video_player_screen.dart';
import 'library_repository.dart';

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
    setState(() => _loading = true);
    final snap = await LibraryRepository.scanLibrary();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _loading = false;
    });
  }

  Future<void> _promptNewSeries() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KyomiColors.bgSurface,
        title: const Text('New Series Folder'),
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
      await reload();
    }
  }

  Future<void> _importFromDeviceFiles({String? targetSeries}) async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['mkv', 'mp4', 'webm', 'm4v', 'mov', 'srt', 'ass', 'ssa', 'vtt'],
    );
    if (result == null || result.files.isEmpty) return;

    String series = targetSeries ?? 'Unsorted Anime';
    if (targetSeries == null && (_snapshot?.seriesList.isNotEmpty ?? false)) {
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
    final options = <String>{'Unsorted Anime', ...existing}.toList();
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: KyomiColors.bgSurface,
        title: const Text('Import Into Series Folder'),
        children: [
          for (final s in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text('📁  $s', style: const TextStyle(fontSize: 15)),
              ),
            ),
        ],
      ),
    );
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

  Future<void> _manualPairSubtitle(
    EpisodeItem ep,
    SeriesFolder folder,
  ) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Pair Subtitle for ${ep.displayTitle}',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              if (folder.allSubtitlePaths.isEmpty)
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
                      for (final sp in folder.allSubtitlePaths)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.subtitles_outlined),
                          title: Text(p.basename(sp)),
                          selected: sp == ep.primarySubtitlePath,
                          onTap: () => Navigator.pop(ctx, sp),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final res = await FilePicker.platform.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['srt', 'ass', 'ssa', 'vtt'],
                  );
                  if (res != null && res.files.single.path != null && ctx.mounted) {
                    final src = File(res.files.single.path!);
                    final dest = p.join(
                      folder.directoryPath,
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
      await reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: KyomiColors.bgElevated,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: KyomiColors.borderSubtle),
              ),
              child: const Text(
                '興味',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                ),
              ),
            ),
            const SizedBox(width: 12),
            const Text(
              'Kyomi Library',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            if (snap != null && snap.totalStorageBytes > 0) ...[
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: KyomiColors.bgSurface,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: KyomiColors.borderSubtle),
                ),
                child: Text(
                  LibraryRepository.formatBytes(snap.totalStorageBytes),
                  style: const TextStyle(
                    fontSize: 12,
                    color: KyomiColors.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: _promptNewSeries,
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text('New Folder'),
          ),
          TextButton.icon(
            onPressed: _importing ? null : () => _importFromDeviceFiles(),
            icon: const Icon(Icons.file_open_outlined, size: 18),
            label: Text(_importing ? 'Importing...' : 'Import Files'),
          ),
          IconButton(
            tooltip: 'Refresh Library',
            onPressed: reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : (snap == null || snap.seriesList.isEmpty)
              ? _buildEmptyState()
              : RefreshIndicator(
                  onRefresh: reload,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 40),
                    children: [
                      if (snap.continueWatching != null)
                        _buildContinueWatchingBanner(snap),
                      for (final folder in snap.seriesList)
                        _buildSeriesCard(folder),
                    ],
                  ),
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
                  color: KyomiColors.bgSurface,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: KyomiColors.borderSubtle),
                ),
                child: const Text(
                  '興味',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Your Anime Library is Empty',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'Drop .MKV videos, Japanese .SRT / .ASS subtitles, and Yomitan .ZIP dictionaries from your PC browser over Wi-Fi — or import directly from the Files app.',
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
                  FilledButton.icon(
                    onPressed: widget.onOpenWifiTransfer,
                    icon: const Icon(Icons.wifi_tethering_rounded),
                    label: const Text('Start Wi-Fi Transfer'),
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

  Widget _buildContinueWatchingBanner(LibrarySnapshot snap) {
    final ep = snap.continueWatching!;
    final folder = snap.seriesList.firstWhere(
      (s) => s.name == ep.seriesName,
      orElse: () => snap.seriesList.first,
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 22),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1D2233), Color(0xFF13151C)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x447B93FF)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'CONTINUE WATCHING',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w700,
                    color: KyomiColors.accent,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  ep.displayTitle,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  ep.seriesName,
                  style: const TextStyle(
                    fontSize: 13.5,
                    color: KyomiColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: ep.progressFraction,
                    minHeight: 5,
                    backgroundColor: const Color(0x22FFFFFF),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          FilledButton.icon(
            onPressed: () => _openPlayer(ep, folder),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('Resume'),
          ),
        ],
      ),
    );
  }

  Widget _buildSeriesCard(SeriesFolder folder) {
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      decoration: BoxDecoration(
        color: KyomiColors.bgSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: KyomiColors.borderSubtle),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          title: Row(
            children: [
              const Icon(
                Icons.folder_rounded,
                color: KyomiColors.accent,
                size: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  folder.name,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '${folder.episodes.length} ep  •  ${LibraryRepository.formatBytes(folder.totalBytes)}',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: KyomiColors.textSecondary,
                ),
              ),
              IconButton(
                tooltip: 'Add Files to Series',
                onPressed: () =>
                    _importFromDeviceFiles(targetSeries: folder.name),
                icon: const Icon(Icons.add_circle_outline_rounded, size: 20),
              ),
              IconButton(
                tooltip: 'Delete Entire Series Folder',
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      backgroundColor: KyomiColors.bgSurface,
                      title: Text('Delete "${folder.name}"?'),
                      content: const Text(
                        'This deletes all video and subtitle files in this folder from your device.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: KyomiColors.danger,
                          ),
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
                },
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: KyomiColors.textMuted,
                ),
              ),
            ],
          ),
          children: [
            if (folder.episodes.isEmpty)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Subtitles uploaded — waiting for matching .mkv video files.',
                  style: TextStyle(color: KyomiColors.textSecondary),
                ),
              ),
            for (final ep in folder.episodes) _buildEpisodeTile(ep, folder),
          ],
        ),
      ),
    );
  }

  Widget _buildEpisodeTile(EpisodeItem ep, SeriesFolder folder) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: KyomiColors.bgElevated,
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _openPlayer(ep, folder),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: KyomiColors.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      color: KyomiColors.accent,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ep.displayTitle,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              LibraryRepository.formatBytes(ep.fileSizeBytes),
                              style: const TextStyle(
                                fontSize: 12,
                                color: KyomiColors.textMuted,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: ep.hasExternalSubtitle
                                    ? const Color(0x224ADE80)
                                    : const Color(0x22FFD166),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                ep.hasExternalSubtitle
                                    ? 'JP Sub: ${p.basename(ep.primarySubtitlePath!)}'
                                    : 'Embedded Sub / Tap to Pair',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: ep.hasExternalSubtitle
                                      ? KyomiColors.freqGreen
                                      : KyomiColors.highlightGold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Pair / Change Subtitle File',
                    onPressed: () => _manualPairSubtitle(ep, folder),
                    icon: const Icon(
                      Icons.subtitles_outlined,
                      size: 20,
                      color: KyomiColors.textSecondary,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Delete Episode',
                    onPressed: () async {
                      await LibraryRepository.deleteEpisode(ep);
                      await reload();
                    },
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: KyomiColors.textMuted,
                    ),
                  ),
                ],
              ),
              if (ep.progressFraction > 0.01) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: ep.progressFraction,
                    minHeight: 3.5,
                    backgroundColor: const Color(0x18FFFFFF),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
