import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../player/player.dart';
import 'actions.dart';
import 'common.dart';
import 'detail_page.dart';
import 'equalizer_sheet.dart';
import 'lyrics_view.dart';
import 'theme.dart';

void openNowPlaying(BuildContext context) {
  Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, _, _) => const NowPlayingPage(),
      transitionsBuilder: (context, animation, _, child) => MediaQuery.disableAnimationsOf(context)
          ? FadeTransition(opacity: animation, child: child)
          : SlideTransition(
              position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic)),
              child: child,
            ),
    ),
  );
}

class PlayPauseButton extends StatelessWidget {
  const PlayPauseButton({super.key, this.size = 40, this.filled = false});
  final double size;
  final bool filled;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: player.playing,
    builder: (context, playing, _) => IconButton(
      tooltip: playing ? 'Pause' : 'Play',
      onPressed: player.toggle,
      style: filled ? IconButton.styleFrom(backgroundColor: Palette.saffron, foregroundColor: Palette.ink, fixedSize: Size.square(size * 1.7)) : null,
      icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: size),
    ),
  );
}

/// The strip above the navigation bar on phones.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) => PlayingBuilder(
    builder: (context, t, _) {
      if (t == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Material(
        color: theme.colorScheme.surfaceContainer,
        child: GestureDetector(
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < -200) openNowPlaying(context);
          },
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v < -300) player.next();
            if (v > 300) player.previous();
          },
          child: InkWell(
            onTap: () => openNowPlaying(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _ThinProgress(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 7, 4, 7),
                  child: Row(
                    children: [
                      Cover(t.cover, size: 46, icon: Icons.music_note_rounded),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall!.copyWith(fontSize: 15)),
                            Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                      const PlayPauseButton(size: 30),
                      IconButton(tooltip: 'Next', onPressed: player.next, icon: const Icon(Icons.skip_next_rounded, size: 28)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _ThinProgress extends StatelessWidget {
  const _ThinProgress();

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ListenableBuilder(
      listenable: Listenable.merge([player.position, player.duration]),
      builder: (context, _) {
        final total = player.duration.value.inMilliseconds;
        return LinearProgressIndicator(value: total == 0 ? 0 : (player.position.value.inMilliseconds / total).clamp(0, 1), minHeight: 2);
      },
    ),
  );
}

/// The bar along the bottom on tablets and desktops.
class PlayerBar extends StatelessWidget {
  const PlayerBar({super.key});

  @override
  Widget build(BuildContext context) => PlayingBuilder(
    builder: (context, t, _) {
      if (t == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final roomy = MediaQuery.sizeOf(context).width >= 1000;
      return Material(
        color: theme.colorScheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: InkWell(
                  onTap: () => openNowPlaying(context),
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    children: [
                      Cover(t.cover, size: 58),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                            Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                flex: 4,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const ShuffleButton(),
                        IconButton(tooltip: 'Previous', onPressed: player.previous, icon: const Icon(Icons.skip_previous_rounded, size: 28)),
                        const PlayPauseButton(size: 34),
                        IconButton(tooltip: 'Next', onPressed: player.next, icon: const Icon(Icons.skip_next_rounded, size: 28)),
                        const RepeatButton(),
                      ],
                    ),
                    const SeekBar(compact: true),
                  ],
                ),
              ),
              Expanded(
                flex: 3,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FavouriteButton(t),
                    const EqualizerButton(),
                    IconButton(
                      tooltip: 'Lyrics',
                      onPressed: () {
                        store.set('show_lyrics', true);
                        openNowPlaying(context);
                      },
                      icon: const Icon(Icons.lyrics_outlined),
                    ),
                    IconButton(tooltip: 'Queue', onPressed: () => showQueue(context), icon: const Icon(Icons.queue_music_rounded)),
                    if (roomy) Flexible(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 160), child: const VolumeSlider())),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class VolumeSlider extends StatelessWidget {
  const VolumeSlider({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: player.volume,
    builder: (context, v, _) => Row(
      children: [
        Icon(v == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded, size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
        Expanded(child: Slider(value: v, onChanged: player.setVolume, semanticFormatterCallback: (v) => 'Volume ${(v * 100).round()} percent')),
      ],
    ),
  );
}

class ShuffleButton extends StatelessWidget {
  const ShuffleButton({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: player.shuffle,
    builder: (context, on, _) => IconButton(
      tooltip: on ? 'Shuffle is on' : 'Shuffle is off',
      isSelected: on,
      color: on ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant,
      onPressed: () => player.setShuffle(!on),
      icon: const Icon(Icons.shuffle_rounded),
    ),
  );
}

class RepeatButton extends StatelessWidget {
  const RepeatButton({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: player.repeat,
    builder: (context, r, _) => IconButton(
      tooltip: switch (r) { RepeatKind.off => 'Repeat is off', RepeatKind.all => 'Repeating the queue', RepeatKind.one => 'Repeating this song' },
      color: r == RepeatKind.off ? Theme.of(context).colorScheme.onSurfaceVariant : Theme.of(context).colorScheme.primary,
      onPressed: player.cycleRepeat,
      icon: Icon(r == RepeatKind.one ? Icons.repeat_one_rounded : Icons.repeat_rounded),
    ),
  );
}

class FavouriteButton extends StatelessWidget {
  const FavouriteButton(this.track, {super.key});
  final Track track;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => IconButton(
      tooltip: track.favourite ? 'Remove from favourites' : 'Add to favourites',
      color: track.favourite ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant,
      onPressed: () => store.setFavourite([track], !track.favourite),
      icon: Icon(track.favourite ? Icons.favorite_rounded : Icons.favorite_border_rounded),
    ),
  );
}

class SeekBar extends StatefulWidget {
  const SeekBar({super.key, this.compact = false});
  final bool compact;
  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ListenableBuilder(
      listenable: Listenable.merge([player.position, player.duration]),
      builder: (context, _) {
        final total = player.duration.value.inMilliseconds.toDouble();
        final at = (_drag ?? player.position.value.inMilliseconds.toDouble()).clamp(0.0, total <= 0 ? 0.0 : total);
        final style = Theme.of(context).textTheme.bodySmall!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
        final slider = SliderTheme(
          data: SliderTheme.of(context).copyWith(overlayShape: const RoundSliderOverlayShape(overlayRadius: 14)),
          child: Slider(
            value: at,
            max: total <= 0 ? 1 : total,
            semanticFormatterCallback: (v) => clock(Duration(milliseconds: v.round())),
            onChangeStart: (v) => setState(() => _drag = v),
            onChanged: (v) => setState(() => _drag = v),
            onChangeEnd: (v) {
              player.seek(Duration(milliseconds: v.round()));
              setState(() => _drag = null);
            },
          ),
        );
        final left = Text(clock(Duration(milliseconds: at.round())), style: style);
        final right = Text(clock(Duration(milliseconds: total.round())), style: style);
        if (widget.compact) {
          return SizedBox(height: 26, child: Row(children: [left, Expanded(child: slider), right]));
        }
        return Column(
          children: [
            slider,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [left, right]),
            ),
          ],
        );
      },
    ),
  );
}

/// A background tone taken from the cover, dark or light to suit the theme.
class _Tones {
  static final Map<String, Color> _known = {};

  static Future<Color?> of(String art, Brightness brightness) async {
    final key = '$art$brightness';
    if (_known[key] case final c?) return c;
    try {
      final scheme = await ColorScheme.fromImageProvider(
        provider: ResizeImage(FileImage(File(store.artPath(art))), width: 96),
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      );
      final hsl = HSLColor.fromColor(scheme.primary);
      return _known[key] = hsl
          .withLightness(brightness == Brightness.dark ? 0.17 : 0.88)
          .withSaturation((hsl.saturation * 0.75).clamp(0, 0.5))
          .toColor();
    } on Object {
      return null;
    }
  }
}

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key});
  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  Color? _tone;
  String? _toneFor;

  void _updateTone(Track t) {
    final brightness = Theme.of(context).brightness;
    final key = '${t.cover}$brightness';
    if (key == _toneFor) return;
    _toneFor = key;
    if (t.cover.isEmpty) {
      _tone = null;
      return;
    }
    unawaited(
      _Tones.of(t.cover, brightness).then((c) {
        if (mounted && _toneFor == key) setState(() => _tone = c);
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) => _page(store.flag('show_lyrics')));

  Widget _page(bool words) => PlayingBuilder(
    builder: (context, t, _) {
      if (t == null) {
        return Scaffold(appBar: AppBar(), body: const EmptyState(title: 'Nothing is playing', message: 'Pick a song or an album to start.'));
      }
      _updateTone(t);
      final theme = Theme.of(context);
      final size = MediaQuery.sizeOf(context);
      final side = size.width > size.height && size.width > 640;
      final coverSize = side
          ? (size.height - 160).clamp(120.0, 520.0).clamp(0.0, size.width * 0.44)
          : (size.width - 56).clamp(120.0, (size.height * 0.46).clamp(120.0, 520.0));
      final cover = GestureDetector(
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v < -300) player.next();
          if (v > 300) player.previous();
        },
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: Cover(t.cover, key: ValueKey(t.cover), size: coverSize, radius: 12),
        ),
      );
      final facts = [quality(t), if (store.isRemote(t) && t.offline.isEmpty) store.sourceOf(t)?.name ?? 'NAS'].join(' · ');
      final controls = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.headlineSmall),
                        const SizedBox(height: 2),
                        InkWell(
                          onTap: () {
                            final g = t.artist.isEmpty ? null : findArtist(t.artist);
                            if (g != null) openGroup(Navigator.of(context), g, GroupKind.artist);
                          },
                          child: Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium!.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                        ),
                      ],
                    ),
                  ),
                  FavouriteButton(t),
                ],
              ),
            ),
            const SizedBox(height: 14),
            const SeekBar(),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                const ShuffleButton(),
                IconButton(tooltip: 'Previous', onPressed: player.previous, icon: const Icon(Icons.skip_previous_rounded, size: 38)),
                const PlayPauseButton(size: 40, filled: true),
                IconButton(tooltip: 'Next', onPressed: player.next, icon: const Icon(Icons.skip_next_rounded, size: 38)),
                const RepeatButton(),
              ],
            ),
            const SizedBox(height: 14),
            Text(facts, style: theme.textTheme.bodySmall),
          ],
        ),
      );
      return GestureDetector(
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 300) Navigator.maybePop(context);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 350),
          color: _tone ?? theme.colorScheme.surface,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              leading: IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.expand_more_rounded, size: 30), tooltip: 'Close'),
              title: InkWell(
                onTap: t.albumRef == null ? null : () => openAlbum(Navigator.of(context), t.albumRef!),
                child: Text(t.album, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
              ),
              centerTitle: true,
              actions: [
                const EqualizerButton(),
                IconButton(onPressed: () => showTrackActions(context, [t]), icon: const Icon(Icons.more_vert_rounded), tooltip: 'More'),
                const SizedBox(width: 4),
              ],
            ),
            body: SafeArea(
              child: side
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (words) SizedBox(width: size.width * 0.44, child: LyricsView(t)) else cover,
                        SizedBox(width: size.width * 0.04),
                        SizedBox(
                          width: (size.width * 0.44).clamp(280.0, 480.0),
                          child: Center(
                            child: SingleChildScrollView(
                              child: Column(children: [controls, const SizedBox(height: 12), const FittedBox(fit: BoxFit.scaleDown, child: _Extras())]),
                            ),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      children: [
                        if (words) ...[
                          Expanded(child: LyricsView(t)),
                          const SizedBox(height: 12),
                        ] else ...[
                          const Spacer(),
                          cover,
                          const Spacer(),
                        ],
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: controls),
                        if (words) const SizedBox(height: 6) else const Spacer(),
                        const FittedBox(fit: BoxFit.scaleDown, child: _Extras()),
                        const SizedBox(height: 8),
                      ],
                    ),
            ),
          ),
        ),
      );
    },
  );
}

class _Extras extends StatelessWidget {
  const _Extras();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final on = store.flag('show_lyrics');
          return Semantics(
            toggled: on,
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: on ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurface),
              onPressed: () => store.set('show_lyrics', !on),
              icon: Icon(on ? Icons.lyrics_rounded : Icons.lyrics_outlined),
              label: const Text('Lyrics'),
            ),
          );
        },
      ),
      TextButton.icon(
        style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
        onPressed: () => showQueue(context),
        icon: const Icon(Icons.queue_music_rounded),
        label: const Text('Queue'),
      ),
      ValueListenableBuilder(
        valueListenable: player.speed,
        builder: (context, v, _) => TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
          onPressed: () => _choose<double>(context, 'Playback speed', {for (final s in const [0.75, 1.0, 1.25, 1.5, 2.0]) '${s}x': s}, v, player.setSpeed),
          icon: const Icon(Icons.speed_rounded),
          label: Text(v == 1 ? 'Speed' : '${v}x'),
        ),
      ),
      ValueListenableBuilder(
        valueListenable: player.sleepAt,
        builder: (context, at, _) => TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
          onPressed: () => _choose<int>(
            context,
            'Stop playing after',
            {if (at != null) 'Turn off': 0, '15 minutes': 15, '30 minutes': 30, '45 minutes': 45, '1 hour': 60, '2 hours': 120},
            null,
            (m) => player.sleepIn(m == 0 ? null : Duration(minutes: m)),
          ),
          icon: Icon(at == null ? Icons.bedtime_outlined : Icons.bedtime_rounded),
          label: Text(at == null ? 'Sleep' : 'Until ${TimeOfDay.fromDateTime(at).format(context)}'),
        ),
      ),
    ],
  );

  static void _choose<T>(BuildContext context, String title, Map<String, T> options, T? current, void Function(T) pick) => showModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(title, style: Theme.of(sheet).textTheme.titleLarge)),
          for (final MapEntry(:key, :value) in options.entries)
            ListTile(
              title: Text(key),
              selected: value == current,
              trailing: value == current ? const Icon(Icons.check_rounded) : null,
              onTap: () {
                pick(value);
                Navigator.pop(sheet);
              },
            ),
        ],
      ),
    ),
  );
}

void showQueue(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => const _QueueSheet(),
);

class _QueueSheet extends StatefulWidget {
  const _QueueSheet();
  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  static const _row = 60.0;
  late final _scroll = ScrollController(initialScrollOffset: (player.index - 1).clamp(0, 1 << 30) * _row);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: ListenableBuilder(
        listenable: Listenable.merge([player.queue, player.current]),
        builder: (context, _) {
          final theme = Theme.of(context);
          final queue = player.queue.value;
          final now = player.current.value;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
                child: Row(
                  children: [
                    Expanded(child: Text('Queue', style: theme.textTheme.titleLarge)),
                    Text(queue.isEmpty ? '' : '${player.index + 1} of ${thousands(queue.length)}', style: theme.textTheme.bodySmall),
                    const SizedBox(width: 6),
                    TextButton(
                      onPressed: queue.isEmpty
                          ? null
                          : () {
                              player.clear();
                              Navigator.pop(context);
                            },
                      child: const Text('Clear'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ReorderableListView.builder(
                  scrollController: _scroll,
                  itemExtent: _row,
                  itemCount: queue.length,
                  buildDefaultDragHandles: false,
                  onReorderItem: player.moveEntry,
                  itemBuilder: (context, i) {
                    final e = queue[i];
                    final current = identical(e, now);
                    return Dismissible(
                      key: ObjectKey(e),
                      onDismissed: (_) => player.removeEntry(e),
                      background: ColoredBox(color: theme.colorScheme.surfaceContainerHighest),
                      child: Material(
                        color: current ? theme.colorScheme.secondaryContainer : Colors.transparent,
                        child: ListTile(
                          dense: true,
                          onTap: () => player.jumpTo(e),
                          leading: Cover(e.track.cover, size: 42, icon: Icons.music_note_rounded),
                          title: Text(e.track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(e.track.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: ReorderableDragStartListener(
                            index: i,
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Icon(Icons.drag_handle_rounded, color: theme.colorScheme.onSurfaceVariant, semanticLabel: 'Move ${e.track.title}'),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
