import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../../core/theme/kyomi_theme.dart';
import '../dictionary/dictionary_models.dart';
import '../dictionary/yomitan_lookup_service.dart';

class SavedWordsView extends StatefulWidget {
  const SavedWordsView({super.key});

  @override
  State<SavedWordsView> createState() => SavedWordsViewState();
}

class SavedWordsViewState extends State<SavedWordsView> {
  final FlutterTts _tts = FlutterTts();
  List<SavedWordEntry> _words = const [];
  String _query = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _tts.setLanguage('ja-JP');
    reload();
  }

  @override
  void dispose() {
    _tts.stop();
    super.dispose();
  }

  Future<void> reload() async {
    setState(() => _loading = true);
    final list = await YomitanLookupService.listSavedWords();
    if (!mounted) return;
    setState(() {
      _words = list;
      _loading = false;
    });
  }

  void _copyTsvToClipboard() {
    final sb = StringBuffer();
    for (final w in _words) {
      final cleanSentence = w.sentence.replaceAll('\t', ' ').replaceAll('\n', ' ');
      final cleanGloss =
          w.glossarySummary.replaceAll('\t', ' ').replaceAll('\n', '; ');
      sb.writeln('${w.expression}\t${w.reading}\t$cleanGloss\t$cleanSentence\t${w.episodeTitle}');
    }
    Clipboard.setData(ClipboardData(text: sb.toString()));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied ${_words.length} saved words as TSV to clipboard!'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _query.trim().isEmpty
        ? _words
        : _words.where((w) {
            final q = _query.toLowerCase();
            return w.expression.toLowerCase().contains(q) ||
                w.reading.toLowerCase().contains(q) ||
                w.glossarySummary.toLowerCase().contains(q) ||
                w.sentence.toLowerCase().contains(q);
          }).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Saved Words (${_words.length})',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_words.isNotEmpty)
            TextButton.icon(
              onPressed: _copyTsvToClipboard,
              icon: const Icon(Icons.copy_all_rounded, size: 18),
              label: const Text('Copy TSV'),
            ),
          IconButton(
            onPressed: reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          if (_words.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
              child: TextField(
                decoration: InputDecoration(
                  hintText: 'Search saved words, readings, meanings, or anime lines...',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: KyomiColors.bgSurface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: KyomiColors.borderSubtle),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: KyomiColors.borderSubtle),
                  ),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? Center(
                        child: Text(
                          _words.isEmpty
                              ? 'Star words in the Yomitan popup while watching anime to save them here with their context sentence.'
                              : 'No matching words.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: KyomiColors.textSecondary),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(24, 4, 24, 32),
                        itemCount: filtered.length,
                        itemBuilder: (context, idx) {
                          final w = filtered[idx];
                          return _buildWordCard(w);
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildWordCard(SavedWordEntry w) {
    final min = (w.timestampMs ~/ 60000).toString().padLeft(2, '0');
    final sec = ((w.timestampMs % 60000) ~/ 1000).toString().padLeft(2, '0');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: KyomiColors.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: KyomiColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                w.expression,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (w.reading.isNotEmpty && w.reading != w.expression) ...[
                const SizedBox(width: 10),
                Text(
                  '【${w.reading}】',
                  style: const TextStyle(
                    fontSize: 15,
                    color: KyomiColors.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const Spacer(),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    _tts.speak(w.reading.isNotEmpty ? w.reading : w.expression),
                icon: const Icon(
                  Icons.volume_up_rounded,
                  size: 20,
                  color: KyomiColors.textSecondary,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () async {
                  await YomitanLookupService.deleteSavedWord(w.id);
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
          const SizedBox(height: 6),
          Text(
            w.glossarySummary,
            style: const TextStyle(
              fontSize: 14.5,
              color: KyomiColors.textPrimary,
              height: 1.4,
            ),
          ),
          if (w.sentence.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: KyomiColors.bgElevated,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    w.sentence,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                      color: KyomiColors.highlightGold,
                    ),
                  ),
                  if (w.episodeTitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${w.seriesTitle}  •  ${w.episodeTitle} ($min:$sec)',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: KyomiColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
