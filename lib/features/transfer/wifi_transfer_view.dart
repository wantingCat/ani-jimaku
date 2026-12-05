import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/theme/kyomi_theme.dart';
import 'wifi_transfer_server.dart';

class WifiTransferView extends StatefulWidget {
  final WifiTransferServer server;

  const WifiTransferView({super.key, required this.server});

  @override
  State<WifiTransferView> createState() => _WifiTransferViewState();
}

class _WifiTransferViewState extends State<WifiTransferView> {
  StreamSubscription<TransferEvent>? _sub;
  final List<TransferEvent> _recentEvents = [];
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _sub = widget.server.events.listen((ev) {
      if (!mounted) return;
      setState(() {
        final idx = _recentEvents.indexWhere((e) => e.fileName == ev.fileName);
        if (idx >= 0) {
          _recentEvents[idx] = ev;
        } else {
          _recentEvents.insert(0, ev);
          if (_recentEvents.length > 20) _recentEvents.removeLast();
        }
      });
    });

    if (!widget.server.isRunning) {
      _toggleServer();
    } else {
      widget.server.setViewKeepAwake(true);
    }
  }

  @override
  void dispose() {
    widget.server.setViewKeepAwake(false);
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _toggleServer() async {
    setState(() => _starting = true);
    try {
      if (widget.server.isRunning) {
        widget.server.setViewKeepAwake(false);
        await widget.server.stop();
      } else {
        widget.server.setViewKeepAwake(true);
        await widget.server.start();
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final running = widget.server.isRunning;
    final url = widget.server.activeUrl;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Wi-Fi Browser Transfer',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: KyomiColors.bgSurface,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: KyomiColors.borderSubtle),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: running
                                ? const Color(0x224ADE80)
                                : KyomiColors.bgElevated,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            Icons.wifi_tethering_rounded,
                            size: 28,
                            color: running
                                ? KyomiColors.freqGreen
                                : KyomiColors.textMuted,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                running
                                    ? 'Local Server Active (Screen Awake)'
                                    : 'Wi-Fi Server Stopped',
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'Open the address below on your PC browser (on the same Wi-Fi) to drag & drop MKVs, subtitles, and Yomitan .zip dictionaries.',
                                style: TextStyle(
                                  color: KyomiColors.textSecondary,
                                  fontSize: 13.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: running
                                ? KyomiColors.danger
                                : KyomiColors.accent,
                          ),
                          onPressed: _starting ? null : _toggleServer,
                          icon: Icon(
                            running
                                ? Icons.stop_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(running ? 'Stop' : 'Start'),
                        ),
                      ],
                    ),
                    if (running && url != null) ...[
                      const SizedBox(height: 24),
                      const Divider(color: KyomiColors.borderSubtle),
                      const SizedBox(height: 24),
                      Wrap(
                        spacing: 28,
                        runSpacing: 20,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: QrImageView(
                              data: url,
                              size: 148,
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'TYPE IN YOUR PC BROWSER:',
                                style: TextStyle(
                                  fontSize: 11,
                                  letterSpacing: 1.2,
                                  fontWeight: FontWeight.w700,
                                  color: KyomiColors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: KyomiColors.bgElevated,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: const Color(0x557B93FF),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SelectableText(
                                      url,
                                      style: const TextStyle(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w700,
                                        color: KyomiColors.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    IconButton(
                                      tooltip: 'Copy URL',
                                      onPressed: () {
                                        Clipboard.setData(
                                          ClipboardData(text: url),
                                        );
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text('Copied server URL'),
                                          ),
                                        );
                                      },
                                      icon: const Icon(
                                        Icons.copy_rounded,
                                        size: 18,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 10),
                              const Text(
                                '• Streams multi-GB MKVs directly to storage\n• Keep Kyomi open while transfers complete',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: KyomiColors.textSecondary,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (_recentEvents.isNotEmpty) ...[
            const SizedBox(height: 24),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Live Transfer Activity',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final ev in _recentEvents)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: KyomiColors.bgSurface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: KyomiColors.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    ev.fileName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  ev.error != null
                                      ? 'Failed'
                                      : ev.completed
                                          ? 'Done ✓'
                                          : '${(ev.progress * 100).round()}%',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: ev.error != null
                                        ? KyomiColors.danger
                                        : ev.completed
                                            ? KyomiColors.freqGreen
                                            : KyomiColors.accent,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              ev.error ?? ev.targetLabel,
                              style: const TextStyle(
                                fontSize: 12,
                                color: KyomiColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                value: ev.progress,
                                minHeight: 4,
                                color: ev.completed
                                    ? KyomiColors.freqGreen
                                    : KyomiColors.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
