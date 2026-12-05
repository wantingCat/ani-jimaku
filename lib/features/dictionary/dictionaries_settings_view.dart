import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/platform/browser_launcher.dart';
import '../../core/theme/kyomi_theme.dart';
import '../library/anilist_sync_service.dart';
import '../transfer/wifi_transfer_server.dart';
import 'dictionary_models.dart';
import 'yomitan_importer.dart';
import 'yomitan_lookup_service.dart';

class DictionariesSettingsView extends StatefulWidget {
  final WifiTransferServer? transferServer;

  const DictionariesSettingsView({super.key, this.transferServer});

  @override
  State<DictionariesSettingsView> createState() =>
      DictionariesSettingsViewState();
}

class DictionariesSettingsViewState extends State<DictionariesSettingsView> {
  List<InstalledDictionary> _dicts = const [];
  AniListAccountState _anilistState =
      const AniListAccountState(isConnected: false);
  bool _autoStartLanSync = false;
  bool _loading = true;
  bool _busy = false;
  bool _syncingAniList = false;
  double _progress = 0.0;
  String _statusText = '';

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    setState(() => _loading = true);
    final list = await YomitanLookupService.listDictionaries();
    final anilist = await AniListSyncService.getAccountState();
    final prefs = await SharedPreferences.getInstance();
    final autoLan = prefs.getBool('auto_start_lan_sync') ?? false;
    if (!mounted) return;
    setState(() {
      _dicts = list;
      _anilistState = anilist;
      _autoStartLanSync = autoLan;
      _loading = false;
    });
  }

  Future<void> _toggleAutoStartLanSync(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_start_lan_sync', enabled);
    if (enabled &&
        widget.transferServer != null &&
        !widget.transferServer!.isRunning) {
      try {
        await widget.transferServer!.start();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _autoStartLanSync = enabled);
  }

  Future<void> _openConnectAniListDialog() async {
    final connected = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _AniListConnectSheet(
        initialClientId: _anilistState.clientId,
      ),
    );
    if (connected == true) {
      await reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Connected to AniList as ${_anilistState.userName ?? "user"}!',
            ),
          ),
        );
      }
    }
  }

  Future<void> _runManualAniListSync() async {
    setState(() => _syncingAniList = true);
    try {
      final marked = await AniListSyncService.pullRemoteProgressForLocalLibrary();
      await reload();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            marked > 0
                ? 'AniList synced ($marked local ${marked == 1 ? "episode" : "episodes"} updated).'
                : 'AniList progress is up to date.',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _syncingAniList = false);
    }
  }

  Future<void> _importLocalZip() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      allowMultiple: true,
    );
    if (res == null || res.files.isEmpty) return;

    setState(() {
      _busy = true;
      _progress = 0.02;
      _statusText = 'Preparing dictionary import...';
    });

    try {
      for (final file in res.files) {
        if (file.path == null) continue;
        await YomitanImporter.importZipFile(
          File(file.path!),
          onProgress: (prog, msg) {
            if (mounted) {
              setState(() {
                _progress = prog;
                _statusText = msg;
              });
            }
          },
        );
      }
      await reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Import failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Resolves the latest release asset matching [assetSubstring] from a public
  /// GitHub repository and imports it straight into Kyomi's SQLite DB.
  Future<void> _downloadStarterFromGithub({
    required String label,
    required String repo,
    required String assetSubstring,
  }) async {
    setState(() {
      _busy = true;
      _progress = 0.02;
      _statusText = 'Checking latest $label release on GitHub...';
    });

    final client = HttpClient();
    File? tempFile;
    try {
      final apiReq = await client.getUrl(
        Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
      );
      apiReq.headers.set(HttpHeaders.userAgentHeader, 'Kyomi-App');
      final apiRes = await apiReq.close();
      if (apiRes.statusCode != 200) {
        throw HttpException('GitHub API returned HTTP ${apiRes.statusCode}');
      }
      final body = await apiRes.transform(utf8.decoder).join();
      final releaseJson = jsonDecode(body) as Map<String, dynamic>;
      final assets = (releaseJson['assets'] as List?) ?? const [];

      String? downloadUrl;
      String fileName = 'starter_dict.zip';
      for (final a in assets) {
        if (a is Map) {
          final name = a['name']?.toString() ?? '';
          if (name.toLowerCase().contains(assetSubstring.toLowerCase()) &&
              name.toLowerCase().endsWith('.zip')) {
            downloadUrl = a['browser_download_url']?.toString();
            fileName = name;
            break;
          }
        }
      }
      if (downloadUrl == null) {
        throw StateError('Could not find matching .zip asset in $repo');
      }

      final tmpDir = await getTemporaryDirectory();
      tempFile = File(p.join(tmpDir.path, fileName));
      final dlReq = await client.getUrl(Uri.parse(downloadUrl));
      dlReq.headers.set(HttpHeaders.userAgentHeader, 'Kyomi-App');
      final dlRes = await dlReq.close();
      final total = dlRes.contentLength;
      int received = 0;

      final sink = tempFile.openWrite();
      await for (final chunk in dlRes) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && mounted) {
          setState(() {
            _progress = (received / total) * 0.5;
            _statusText =
                'Downloading $label (${(received / 1048576).toStringAsFixed(1)} MB)...';
          });
        }
      }
      await sink.flush();
      await sink.close();

      await YomitanImporter.importZipFile(
        tempFile,
        onProgress: (prog, msg) {
          if (mounted) {
            setState(() {
              _progress = 0.5 + prog * 0.5;
              _statusText = msg;
            });
          }
        },
      );
      await reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download failed: $e')),
        );
      }
    } finally {
      client.close();
      if (tempFile != null && await tempFile.exists()) {
        await tempFile.delete();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Dictionaries & Sync Settings',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          FilledButton.icon(
            onPressed: _busy ? null : _importLocalZip,
            icon: const Icon(Icons.upload_file_rounded, size: 18),
            label: const Text('Import .ZIP'),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          _buildSyncAndAniListCard(),
          const SizedBox(height: 28),

          if (_busy)
            Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: KyomiColors.bgElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0x55A78BFA)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _statusText,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _progress,
                      minHeight: 6,
                    ),
                  ),
                ],
              ),
            ),

          const Text(
            'Installed Yomitan Dictionaries',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          const Text(
            'Supports any standard Yomitan .zip archive (term dictionaries, structured-content, pitch accent, frequency, and kanji).',
            style: TextStyle(color: KyomiColors.textSecondary, fontSize: 13.5),
          ),
          const SizedBox(height: 14),

          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_dicts.isEmpty)
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: KyomiColors.bgSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: KyomiColors.borderSubtle),
              ),
              child: const Text(
                'No dictionaries installed yet. Import a Yomitan .zip file via Wi-Fi Sync, Files, or use the 1-tap open-source starter downloads below.',
                style: TextStyle(color: KyomiColors.textSecondary, height: 1.45),
              ),
            )
          else
            for (final d in _dicts)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                decoration: BoxDecoration(
                  color: KyomiColors.bgSurface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: KyomiColors.borderSubtle),
                ),
                child: Row(
                  children: [
                    Switch(
                      value: d.enabled,
                      onChanged: (v) async {
                        await YomitanLookupService.toggleDictionary(d.id, v);
                        await reload();
                      },
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            d.title,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            [
                              if (d.termCount > 0) '${d.termCount} terms',
                              if (d.metaCount > 0)
                                '${d.metaCount} freq/pitch entries',
                              if (d.kanjiCount > 0) '${d.kanjiCount} kanji',
                              if (d.revision.isNotEmpty) 'rev ${d.revision}',
                            ].join('  •  '),
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: KyomiColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Remove Dictionary',
                      onPressed: () async {
                        await YomitanLookupService.deleteDictionary(d.id);
                        await reload();
                      },
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        color: KyomiColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),

          const SizedBox(height: 28),
          const Text(
            '1-Tap Open-Source Starter Dictionaries',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          const Text(
            'Quickly fetch the latest open-source Yomitan dictionaries straight from GitHub Releases.',
            style: TextStyle(color: KyomiColors.textSecondary, fontSize: 13.5),
          ),
          const SizedBox(height: 14),

          _buildStarterTile(
            title: 'Jitendex (Recommended English-Japanese Term Dictionary)',
            subtitle:
                'Rich modern JMdict edition with example sentences, grammar notes & structured formatting.',
            onDownload: () => _downloadStarterFromGithub(
              label: 'Jitendex',
              repo: 'stephenmk/jitendex',
              assetSubstring: 'jitendex-yomitan',
            ),
          ),
          _buildStarterTile(
            title: 'KANJIDIC (English Kanji Breakdown)',
            subtitle:
                'Enables tapping individual kanji inside headwords to view On/Kun readings, stroke counts & JLPT.',
            onDownload: () => _downloadStarterFromGithub(
              label: 'KANJIDIC',
              repo: 'yomidevs/jmdict-yomitan',
              assetSubstring: 'KANJIDIC_english',
            ),
          ),
          _buildStarterTile(
            title: 'CC100 / JPDB Frequency Starter (JMnedict / Term Meta)',
            subtitle:
                'Or drag any custom JPDB / NHK Pitch Accent .zip into the Wi-Fi Sync page.',
            onDownload: () => _downloadStarterFromGithub(
              label: 'JMnedict Names',
              repo: 'yomidevs/jmdict-yomitan',
              assetSubstring: 'JMnedict',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSyncAndAniListCard() {
    final s = _anilistState;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: KyomiColors.bgSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: KyomiColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.sync_rounded, color: KyomiColors.accent, size: 22),
              const SizedBox(width: 10),
              const Text(
                'AniList & Desktop Sync',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
              const SizedBox(width: 8),
              const Text(
                '自動同期',
                style: TextStyle(
                  fontSize: 11.5,
                  color: KyomiColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (s.queuedScrobbles > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x26FFD166),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    '${s.queuedScrobbles} queued offline',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: KyomiColors.highlightGold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),

          if (!s.isConnected) ...[
            const Text(
              'Silently updates watched episode progress on AniList (with an offline queue for flights/trains) without regressing progress. You can also link automatically in 1 click from Kyomi Desktop over Wi-Fi.',
              style: TextStyle(
                fontSize: 13,
                color: KyomiColors.textSecondary,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 14),
            GradientCtaButton(
              onPressed: _openConnectAniListDialog,
              icon: Icons.link_rounded,
              label: 'Connect AniList',
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            ),
          ] else ...[
            Row(
              children: [
                if (s.avatarUrl != null && s.avatarUrl!.isNotEmpty)
                  ClipOval(
                    child: Image.network(
                      s.avatarUrl!,
                      width: 38,
                      height: 38,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _buildAvatarFallback(s),
                    ),
                  )
                else
                  _buildAvatarFallback(s),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.userName ?? 'AniList User',
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Text(
                        'Connected • Silent episode tracking active',
                        style: TextStyle(
                          fontSize: 12,
                          color: KyomiColors.freqGreen,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _syncingAniList ? null : _runManualAniListSync,
                  icon: _syncingAniList
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded, size: 17),
                  label: const Text('Sync Now'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () async {
                    await AniListSyncService.disconnect();
                    await reload();
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: KyomiColors.danger,
                  ),
                  child: const Text('Disconnect'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Auto-update episode progress on AniList',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'Scrobbles at 88% completion and queues offline when disconnected.',
                style: TextStyle(fontSize: 12, color: KyomiColors.textMuted),
              ),
              value: s.autoSync,
              onChanged: (v) async {
                await AniListSyncService.setAutoSync(v);
                await reload();
              },
            ),
          ],

          const Divider(height: 24, color: KyomiColors.borderSubtle),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Auto-start LAN Sync on Launch (Home Wi-Fi)',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Lets Kyomi Desktop discover this device immediately without opening the Wi-Fi Sync tab. Keep off on public Wi-Fi.',
              style: TextStyle(fontSize: 12, color: KyomiColors.textMuted),
            ),
            value: _autoStartLanSync,
            onChanged: _toggleAutoStartLanSync,
          ),
        ],
      ),
    );
  }

  Widget _buildAvatarFallback(AniListAccountState s) {
    final initial = (s.userName != null && s.userName!.isNotEmpty)
        ? s.userName![0].toUpperCase()
        : 'A';
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: KyomiColors.accentSoft,
        shape: BoxShape.circle,
      ),
      child: Text(
        initial,
        style: const TextStyle(
          fontWeight: FontWeight.w800,
          color: KyomiColors.accent,
        ),
      ),
    );
  }

  Widget _buildStarterTile({
    required String title,
    required String subtitle,
    required VoidCallback onDownload,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: KyomiColors.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: KyomiColors.borderSubtle),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: KyomiColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          OutlinedButton.icon(
            onPressed: _busy ? null : onDownload,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Download'),
          ),
        ],
      ),
    );
  }
}

class _AniListConnectSheet extends StatefulWidget {
  final String initialClientId;

  const _AniListConnectSheet({required this.initialClientId});

  @override
  State<_AniListConnectSheet> createState() => _AniListConnectSheetState();
}

class _AniListConnectSheetState extends State<_AniListConnectSheet> {
  late final TextEditingController _tokenCtrl;
  late final TextEditingController _clientIdCtrl;
  bool _showCustomClientId = false;
  bool _verifying = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tokenCtrl = TextEditingController();
    _clientIdCtrl = TextEditingController(text: widget.initialClientId);
  }

  @override
  void dispose() {
    _tokenCtrl.dispose();
    _clientIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _openAuthorizePage() async {
    final cid = _clientIdCtrl.text.trim();
    await AniListSyncService.setClientId(cid);
    final url = AniListSyncService.authorizeUrl(clientId: cid);
    final opened = await BrowserLauncher.openExternalUrl(url);
    if (!opened && mounted) {
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Copied AniList authorize URL to clipboard.'),
          ),
        );
      }
    }
  }

  Future<void> _verifyAndConnect() async {
    setState(() {
      _verifying = true;
      _error = null;
    });
    try {
      await AniListSyncService.setClientId(_clientIdCtrl.text);
      await AniListSyncService.connectWithToken(_tokenCtrl.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString());
      }
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(22, 20, 22, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Connect AniList Account',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            const Text(
              '1. Tap "Open AniList Authorize" and approve in your browser.\n'
              '2. Copy either the token shown on screen OR the full redirect URL and paste it below.',
              style: TextStyle(
                fontSize: 13,
                color: KyomiColors.textSecondary,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _openAuthorizePage,
                  icon: const Icon(Icons.open_in_new_rounded, size: 17),
                  label: const Text('Open AniList Authorize'),
                ),
                TextButton(
                  onPressed: () => setState(
                    () => _showCustomClientId = !_showCustomClientId,
                  ),
                  child: Text(
                    _showCustomClientId
                        ? 'Hide Client ID'
                        : 'Custom OAuth Client ID (${_clientIdCtrl.text})',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
            if (_showCustomClientId) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _clientIdCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'AniList OAuth Client ID (PIN / Implicit)',
                  filled: true,
                  fillColor: KyomiColors.bgElevated,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _tokenCtrl,
              maxLines: 3,
              minLines: 2,
              decoration: InputDecoration(
                hintText:
                    'Paste AniList token or full #access_token=... URL here',
                filled: true,
                fillColor: KyomiColors.bgElevated,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                suffixIcon: IconButton(
                  tooltip: 'Paste from Clipboard',
                  onPressed: () async {
                    final clip = await Clipboard.getData('text/plain');
                    if (clip?.text != null) {
                      _tokenCtrl.text = clip!.text!.trim();
                    }
                  },
                  icon: const Icon(Icons.content_paste_rounded),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: KyomiColors.danger,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _verifying ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                GradientCtaButton(
                  onPressed: _verifying ? null : _verifyAndConnect,
                  icon: Icons.check_rounded,
                  label: _verifying ? 'Verifying...' : 'Verify & Connect',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
