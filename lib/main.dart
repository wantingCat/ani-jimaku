import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/theme/kyomi_theme.dart';
import 'features/dictionary/dictionaries_settings_view.dart';
import 'features/library/library_view.dart';
import 'features/saved_words/saved_words_view.dart';
import 'features/transfer/wifi_transfer_server.dart';
import 'features/transfer/wifi_transfer_view.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const KyomiApp());
}

class KyomiApp extends StatelessWidget {
  const KyomiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kyomi',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: KyomiTheme.dark(),
      theme: KyomiTheme.dark(),
      home: const KyomiHomeShell(),
    );
  }
}

class KyomiHomeShell extends StatefulWidget {
  const KyomiHomeShell({super.key});

  @override
  State<KyomiHomeShell> createState() => _KyomiHomeShellState();
}

class _KyomiHomeShellState extends State<KyomiHomeShell> {
  final WifiTransferServer _transferServer = WifiTransferServer();
  final GlobalKey<LibraryViewState> _libraryKey = GlobalKey<LibraryViewState>();
  final GlobalKey<SavedWordsViewState> _savedWordsKey =
      GlobalKey<SavedWordsViewState>();
  final GlobalKey<DictionariesSettingsViewState> _dictsKey =
      GlobalKey<DictionariesSettingsViewState>();

  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _transferServer.onLibraryChanged.add(_handleServerUpdatedLibrary);
    unawaited(_maybeAutoStartLanServer());
  }

  Future<void> _maybeAutoStartLanServer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final autoStart = prefs.getBool('auto_start_lan_sync') ?? false;
      if (autoStart && !_transferServer.isRunning) {
        await _transferServer.start();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _transferServer.onLibraryChanged.remove(_handleServerUpdatedLibrary);
    _transferServer.stop();
    super.dispose();
  }

  void _handleServerUpdatedLibrary() {
    _libraryKey.currentState?.reload();
    _savedWordsKey.currentState?.reload();
    _dictsKey.currentState?.reload();
  }

  void _selectTab(int idx) {
    setState(() => _selectedIndex = idx);
    _transferServer.setViewKeepAwake(idx == 1);
    if (idx == 1 && !_transferServer.isRunning) {
      unawaited(_transferServer.start());
    }
    if (idx == 0) _libraryKey.currentState?.reload();
    if (idx == 2) _savedWordsKey.currentState?.reload();
    if (idx == 3) _dictsKey.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final useSidebarRail = width >= 700;

    final pages = <Widget>[
      LibraryView(
        key: _libraryKey,
        onOpenWifiTransfer: () => _selectTab(1),
      ),
      WifiTransferView(server: _transferServer),
      SavedWordsView(key: _savedWordsKey),
      DictionariesSettingsView(
        key: _dictsKey,
        transferServer: _transferServer,
      ),
    ];

    if (useSidebarRail) {
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: _selectedIndex,
              onDestinationSelected: _selectTab,
              labelType: NavigationRailLabelType.all,
              minWidth: 86,
              leading: Padding(
                padding: const EdgeInsets.only(top: 16, bottom: 20),
                child: Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: KyomiColors.bgElevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: KyomiColors.borderSubtle),
                  ),
                  child: const Text(
                    '興味',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ),
              destinations: const [
                NavigationRailDestination(
                  icon: Icon(Icons.video_library_outlined),
                  selectedIcon: Icon(Icons.video_library_rounded),
                  label: Text('Library'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.wifi_tethering_outlined),
                  selectedIcon: Icon(Icons.wifi_tethering_rounded),
                  label: Text('Wi-Fi Sync'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.star_border_rounded),
                  selectedIcon: Icon(Icons.star_rounded),
                  label: Text('Saved'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.tune_outlined),
                  selectedIcon: Icon(Icons.tune_rounded),
                  label: Text('Settings'),
                ),
              ],
            ),
            const VerticalDivider(width: 1, color: KyomiColors.borderSubtle),
            Expanded(
              child: IndexedStack(
                index: _selectedIndex,
                children: pages,
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: pages,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: _selectTab,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.video_library_outlined),
            selectedIcon: Icon(Icons.video_library_rounded),
            label: 'Library',
          ),
          NavigationDestination(
            icon: Icon(Icons.wifi_tethering_outlined),
            selectedIcon: Icon(Icons.wifi_tethering_rounded),
            label: 'Wi-Fi Sync',
          ),
          NavigationDestination(
            icon: Icon(Icons.star_border_rounded),
            selectedIcon: Icon(Icons.star_rounded),
            label: 'Saved',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune_rounded),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
