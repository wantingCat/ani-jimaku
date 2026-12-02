import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../../core/theme/kyomi_theme.dart';
import 'dictionary_models.dart';
import 'yomitan_importer.dart';
import 'yomitan_lookup_service.dart';

class DictionariesSettingsView extends StatefulWidget {
  const DictionariesSettingsView({super.key});

  @override
  State<DictionariesSettingsView> createState() =>
      DictionariesSettingsViewState();
}

class DictionariesSettingsViewState extends State<DictionariesSettingsView> {
  List<InstalledDictionary> _dicts = const [];
  bool _loading = true;
  bool _busy = false;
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
    if (!mounted) return;
    setState(() {
      _dicts = list;
      _loading = false;
    });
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
          'Yomitan Dictionaries & Settings',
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
          if (_busy)
            Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: KyomiColors.bgElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0x557B93FF)),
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
            'Installed Dictionaries',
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
                'No dictionaries installed yet. Import a Yomitan .zip file via Wi-Fi Transfer, Files, or use the 1-tap open-source starter downloads below.',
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
                              if (d.metaCount > 0) '${d.metaCount} freq/pitch entries',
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
            title: 'CC100 / JPDB Frequency Starter (Innocent / Term Meta)',
            subtitle:
                'Or drag any custom JPDB / NHK Pitch Accent .zip into the Wi-Fi Transfer page.',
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
