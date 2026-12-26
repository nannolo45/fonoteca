import 'dart:async';
import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../lyrics/lrclib.dart';
import '../lyrics/lyrics.dart';
import '../lyrics/lyrics_book.dart';
import 'common.dart';

/// The lyrics of [track], in the place of the cover.
class LyricsView extends StatefulWidget {
  const LyricsView(this.track, {super.key});
  final Track track;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void didUpdateWidget(LyricsView old) {
    super.didUpdateWidget(old);
    if (!identical(old.track, widget.track)) _find();
  }

  // Finding tells its listeners, which must not happen during a build.
  void _find() => scheduleMicrotask(() => store.lyrics.find(widget.track));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store.lyrics,
    builder: (context, _) {
      final t = widget.track;
      final found = store.lyrics.known(t);
      final pick = OutlinedButton(onPressed: () => pickLyrics(context, t), child: const Text('Search by hand'));
      return switch (found?.state) {
        null || LyricsState.looking => const _Note('Looking for lyrics'),
        LyricsState.found => _Words(found!, t, key: ValueKey((t.id, found.lyrics))),
        LyricsState.instrumental => _Note('This song is instrumental', [pick]),
        LyricsState.none => _Note('No lyrics found for this song', [pick]),
        LyricsState.hidden => _Note('Lyrics are turned off for this song', [
          OutlinedButton(onPressed: () => store.lyrics.reset(t), child: const Text('Find lyrics')),
        ]),
        LyricsState.failed => _Note('The lyrics could not be reached. Check your connection.', [
          OutlinedButton(onPressed: () => store.lyrics.find(t, ask: true), child: const Text('Try again')),
        ]),
        LyricsState.off => _Note('This file has no lyrics, and fetching them automatically is off.', [
          OutlinedButton(onPressed: () => store.lyrics.find(t, ask: true), child: const Text('Look online')),
        ]),
      };
    },
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text, [this.actions = const []]);
  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium!.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          if (actions.isNotEmpty) const SizedBox(height: 16),
          ...actions,
        ],
      ),
    ),
  );
}

/// Timed lyrics follow the song and jump to a line on tap; others just scroll.
class _Words extends StatefulWidget {
  const _Words(this.found, this.track, {super.key});
  final SongLyrics found;
  final Track track;

  @override
  State<_Words> createState() => _WordsState();
}

class _WordsState extends State<_Words> {
  late final Lyrics _lyrics = widget.found.lyrics!;
  late final List<GlobalKey> _keys = [for (final _ in _lyrics.lines) GlobalKey()];
  final _scroll = ScrollController();
  final ValueNotifier<int> _line = ValueNotifier(-1);
  Timer? _hold;

  /// Shows a line just before it is sung, so that it can be read in time.
  static const _lead = Duration(milliseconds: 200);

  @override
  void initState() {
    super.initState();
    if (!_lyrics.timed) return;
    _line.value = _lyrics.lineAt(player.position.value + _lead);
    player.position.addListener(_follow);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(jump: true));
  }

  @override
  void dispose() {
    player.position.removeListener(_follow);
    _hold?.cancel();
    _scroll.dispose();
    _line.dispose();
    super.dispose();
  }

  void _follow() {
    final at = _lyrics.lineAt(player.position.value + _lead);
    if (at == _line.value) return;
    _line.value = at;
    if (_hold == null) _reveal();
  }

  void _reveal({bool jump = false}) {
    if (!mounted || !_scroll.hasClients) return;
    final to = _line.value < 0 ? null : _keys[_line.value].currentContext?.findRenderObject();
    final position = _scroll.position;
    var offset = 0.0;
    if (to != null) offset = RenderAbstractViewport.of(to).getOffsetToReveal(to, 0.35).offset;
    offset = offset.clamp(0.0, position.maxScrollExtent);
    if (jump || MediaQuery.disableAnimationsOf(context)) {
      position.jumpTo(offset);
    } else {
      unawaited(position.animateTo(offset, duration: const Duration(milliseconds: 420), curve: Curves.easeOutCubic));
    }
  }

  /// Someone reading ahead is left alone for a while.
  bool _onScroll(UserScrollNotification n) {
    if (!_lyrics.timed || n.direction == ScrollDirection.idle && _hold == null) return false;
    _hold?.cancel();
    _hold = Timer(const Duration(seconds: 4), () {
      _hold = null;
      _reveal();
    });
    return false;
  }

  void _jump(LyricLine l) {
    _hold?.cancel();
    _hold = null;
    unawaited(player.seek(l.at));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timed = _lyrics.timed;
    final style = timed ? theme.textTheme.headlineSmall!.copyWith(height: 1.25) : theme.textTheme.titleMedium!.copyWith(height: 1.5);
    final quiet = theme.colorScheme.onSurface.withValues(alpha: 0.5);
    final still = MediaQuery.disableAnimationsOf(context);
    Widget line(int i) {
      final l = _lyrics.lines[i];
      if (!timed) return Text(l.text, key: _keys[i], style: style);
      return InkWell(
        key: _keys[i],
        borderRadius: BorderRadius.circular(8),
        onTap: () => _jump(l),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: ValueListenableBuilder(
            valueListenable: _line,
            builder: (context, now, _) => AnimatedDefaultTextStyle(
              duration: still ? Duration.zero : const Duration(milliseconds: 220),
              style: style.copyWith(color: i == now ? theme.colorScheme.onSurface : quiet),
              // An empty line is a pause in the singing.
              child: Text(l.text.isEmpty ? '♪' : l.text, semanticsLabel: l.text.isEmpty ? 'Music' : null),
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) => ShaderMask(
        shaderCallback: (r) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00ffffff), Color(0xffffffff), Color(0xffffffff), Color(0x00ffffff)],
          stops: [0, 0.07, 0.9, 1],
        ).createShader(r),
        blendMode: BlendMode.dstIn,
        child: NotificationListener<UserScrollNotification>(
          onNotification: _onScroll,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: SingleChildScrollView(
              controller: _scroll,
              // Room below, so that the last lines reach the middle too.
              padding: EdgeInsets.fromLTRB(timed ? 18 : 28, 24, timed ? 18 : 28, timed ? max(24, box.maxHeight * 0.4) : 24),
              child: Material(
                type: MaterialType.transparency,
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < _lyrics.lines.length; i++) line(i),
                      const SizedBox(height: 20),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: timed ? 10 : 0),
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 4,
                          children: [
                            Text(
                              switch (widget.found.origin) {
                                LyricsOrigin.tags => 'From the song\'s tags.',
                                LyricsOrigin.file => 'From the lyrics file next to the song.',
                                _ => 'From LRCLIB.',
                              },
                              style: theme.textTheme.bodySmall,
                            ),
                            TextButton(onPressed: () => pickLyrics(context, widget.track), child: const Text('Not the right lyrics?')),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lets the user search for lyrics and pick some for [t].
Future<void> pickLyrics(BuildContext context, Track t) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => _PickSheet(t),
);

class _PickSheet extends StatefulWidget {
  const _PickSheet(this.track);
  final Track track;

  @override
  State<_PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends State<_PickSheet> {
  late final _words = TextEditingController(
    text: switch (LrcLib.namesOf(widget.track)) { (:final title, :final artist) => '$artist ${title.isEmpty ? widget.track.title : title}'.trim() },
  );
  List<OnlineLyrics>? _found;
  bool _failed = false;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final words = _words.text.trim();
    if (words.isEmpty) return;
    final run = ++_run;
    setState(() {
      _found = null;
      _failed = false;
    });
    List<OnlineLyrics>? found;
    try {
      found = (await store.lyrics.search(words)).where((l) => l.hasWords).toList();
      // Recordings of the right length first: only their times fit.
      final seconds = (widget.track.durationMs / 1000).round();
      int misfit(OnlineLyrics l) => (l.seconds - seconds).abs() <= 3 ? (l.synced.isNotEmpty ? 0 : 1) : 2;
      final order = {for (final (i, l) in found.indexed) l: i};
      found.sort((a, b) => misfit(a) != misfit(b) ? misfit(a) - misfit(b) : order[a]! - order[b]!);
    } on Object {
      found = null;
    }
    if (!mounted || run != _run) return;
    setState(() {
      _found = found;
      _failed = found == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final found = _found;
    final note = _failed ? 'The lyrics service cannot be reached.' : (found == null ? 'Searching' : (found.isEmpty ? 'Nothing found. Try fewer words.' : null));
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.7,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Pick lyrics', style: theme.textTheme.titleLarge),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  controller: _words,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  decoration: InputDecoration(
                    hintText: 'Artist and title',
                    suffixIcon: IconButton(tooltip: 'Search', onPressed: _search, icon: const Icon(Icons.search_rounded)),
                  ),
                ),
              ),
              Expanded(
                child: note != null
                    ? Center(child: Text(note, style: theme.textTheme.bodyLarge))
                    : ListView.builder(
                        itemCount: found!.length,
                        itemBuilder: (context, i) {
                          final l = found[i];
                          return ListTile(
                            title: Text(l.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                              [l.artist, if (l.album.isNotEmpty) l.album].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(clock(Duration(seconds: l.seconds)), style: theme.textTheme.bodySmall),
                                if (l.synced.isNotEmpty) Text('Timed', style: theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.primary)),
                              ],
                            ),
                            onTap: () {
                              store.lyrics.choose(widget.track, l);
                              Navigator.pop(context);
                            },
                          );
                        },
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () {
                        store.lyrics.hide(widget.track);
                        Navigator.pop(context);
                      },
                      child: const Text('No lyrics for this song'),
                    ),
                    TextButton(
                      onPressed: () {
                        unawaited(store.lyrics.reset(widget.track));
                        Navigator.pop(context);
                      },
                      child: const Text('Find automatically'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
