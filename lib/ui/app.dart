import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../library/store.dart';
import '../update/update_tile.dart';
import '../update/updater.dart';
import 'clean_page.dart';
import 'common.dart';
import 'library_page.dart';
import 'now_playing.dart';
import 'playlists_page.dart';
import 'search_page.dart';
import 'settings_page.dart';
import 'theme.dart';

class FonotecaApp extends StatelessWidget {
  const FonotecaApp({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final mode = store.setting('theme', 'system');
      return MaterialApp(
        title: 'Fonoteca',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark, black: mode == 'black'),
        themeMode: switch (mode) { 'light' => ThemeMode.light, 'dark' || 'black' => ThemeMode.dark, _ => ThemeMode.system },
        home: const Shell(),
      );
    },
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => ShellState();
}

class ShellState extends State<Shell> with WidgetsBindingObserver {
  final _nav = GlobalKey<NavigatorState>();
  final ValueNotifier<int> tabs = ValueNotifier(0);
  int get _tab => tabs.value;
  StreamSubscription<String>? _messages;

  static const _places = [
    (Icons.library_music_outlined, Icons.library_music_rounded, 'Library'),
    (Icons.search_rounded, Icons.search_rounded, 'Search'),
    (Icons.queue_music_outlined, Icons.queue_music_rounded, 'Playlists'),
    (Icons.auto_fix_high_outlined, Icons.auto_fix_high_rounded, 'Clean up'),
    (Icons.settings_outlined, Icons.settings_rounded, 'Settings'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _messages = store.messages.listen((m) {
      if (mounted) snack(context, m);
    });
    unawaited(_offerUpdate());
  }

  Future<void> _offerUpdate() async {
    final update = await checkForUpdate();
    if (update == null || !mounted) return;
    // It is offered only once, so leave time to see it.
    snack(context, 'Update to ${update.version} is ready', action: 'See', duration: const Duration(seconds: 12), onAction: () {
      if (mounted) showUpdate(context);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _messages?.cancel();
    tabs.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) store.savePlayer();
  }

  void _go(int tab) {
    _nav.currentState!.popUntil((r) => r.isFirst);
    setState(() => tabs.value = tab);
  }

  bool get _typing => FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final control = HardwareKeyboard.instance.isControlPressed;
    final key = e.logicalKey;
    if (control && key == LogicalKeyboardKey.keyF) {
      _go(1);
    } else if (_typing) {
      return KeyEventResult.ignored;
    } else if (key == LogicalKeyboardKey.space) {
      player.toggle();
    } else if (control && key == LogicalKeyboardKey.arrowRight) {
      player.next();
    } else if (control && key == LogicalKeyboardKey.arrowLeft) {
      player.previous();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    // Screens stay alive, so switching is instant and keeps scroll positions.
    final pages = Navigator(
      key: _nav,
      onGenerateRoute: (_) => PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => _Tabs(this),
      ),
    );
    final body = NavigatorPopHandler(
      onPopWithResult: (_) => _nav.currentState!.maybePop(),
      child: pages,
    );
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: wide
              ? Column(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          NavigationRail(
                            backgroundColor: Theme.of(context).colorScheme.surface,
                            selectedIndex: _tab,
                            onDestinationSelected: _go,
                            extended: MediaQuery.sizeOf(context).width >= 1100,
                            minExtendedWidth: 190,
                            labelType: MediaQuery.sizeOf(context).width >= 1100 ? null : NavigationRailLabelType.all,
                            indicatorColor: Theme.of(context).colorScheme.secondaryContainer,
                            destinations: [
                              for (final (icon, on, label) in _places)
                                NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(on), label: Text(label)),
                            ],
                          ),
                          Expanded(child: body),
                        ],
                      ),
                    ),
                    const ActivityLine(),
                    const PlayerBar(),
                  ],
                )
              : Column(children: [Expanded(child: body), const ActivityLine(), const MiniPlayer()]),
        ),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: _go,
                destinations: [for (final (icon, on, label) in _places) NavigationDestination(icon: Icon(icon), selectedIcon: Icon(on), label: label)],
              ),
      ),
    );
  }
}

class _Tabs extends StatefulWidget {
  const _Tabs(this.shell);
  final ShellState shell;
  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  final _opened = <int>{0};

  @override
  Widget build(BuildContext context) => _TabWatcher(
    shell: widget.shell,
    builder: (tab) {
      _opened.add(tab);
      return PopScope(
        canPop: tab == 0,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) widget.shell._go(0);
        },
        child: IndexedStack(
          index: tab,
          children: [
            for (final (i, page) in const [LibraryPage(), SearchPage(), PlaylistsPage(), CleanPage(), SettingsPage()].indexed)
              _opened.contains(i) ? TickerMode(enabled: i == tab, child: page) : const SizedBox.shrink(),
          ],
        ),
      );
    },
  );
}

/// Rebuilds the root route when the shell switches tabs.
class _TabWatcher extends StatelessWidget {
  const _TabWatcher({required this.shell, required this.builder});
  final ShellState shell;
  final Widget Function(int) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(valueListenable: shell.tabs, builder: (_, tab, _) => builder(tab));
}

/// One thin line for scans, lookups and downloads. Absent when idle.
class ActivityLine extends StatelessWidget {
  const ActivityLine({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store.scanning, store.writing, store.downloading, store.lookingUp, store.lyrics.gathering]),
    builder: (context, _) {
      final Activity? a = store.writing.value ?? store.downloading.value ?? store.scanning.value ?? store.lookingUp.value ?? switch (store.lyrics.gathering.value) {
        (:final done, :final total) => Activity('Getting lyrics', done, total),
        null => null,
      };
      if (a == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Semantics(
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
              child: Row(
                children: [
                  Expanded(child: Text(a.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall)),
                  if (a.total > 0) Text('${thousands(a.done)} of ${thousands(a.total)}', style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            LinearProgressIndicator(value: a.total > 0 ? a.done / a.total : null, minHeight: 2),
          ],
        ),
      );
    },
  );
}
