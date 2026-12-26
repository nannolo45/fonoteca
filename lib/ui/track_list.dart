import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import 'actions.dart';
import 'common.dart';

/// What the second line and the trailing edge of a row show.
enum TrackDetail { artistAlbum, artist, plays, quality, year, added }

const trackRowHeight = 62.0;

class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.track,
    required this.onTap,
    this.onLongPress,
    this.number = false,
    this.detail = TrackDetail.artistAlbum,
    this.selected,
    this.trailing,
    this.onMenu,
  });

  final Track track;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onMenu;

  /// Show the track number instead of the cover (inside an album).
  final bool number;
  final TrackDetail detail;

  /// Non-null while selecting.
  final bool? selected;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final t = track;
    final line = switch (detail) {
      TrackDetail.artist => t.displayArtist,
      TrackDetail.plays => '${t.displayArtist} · ${count(t.plays, 'play')}',
      TrackDetail.quality => '${quality(t)} · ${fileSize(t.size)}',
      TrackDetail.year => [if (t.year > 0) '${t.year}', t.displayArtist].join(' · '),
      TrackDetail.added => '${_date(t.added)} · ${t.displayArtist}',
      TrackDetail.artistAlbum => t.album.isEmpty ? t.displayArtist : '${t.displayArtist} · ${t.album}',
    };
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onMenu,
      child: Container(
        height: trackRowHeight,
        color: selected == true ? scheme.secondaryContainer : null,
        padding: const EdgeInsets.only(left: 16, right: 6),
        child: PlayingBuilder(
          builder: (context, now, playing) {
            final current = now?.id == t.id;
            return Row(
              children: [
                SizedBox(
                  width: number ? 32 : 46,
                  child: selected != null
                      ? Icon(selected! ? Icons.check_circle_rounded : Icons.circle_outlined, color: selected! ? scheme.primary : scheme.outline)
                      : number
                      ? current
                            ? Icon(playing ? Icons.graphic_eq_rounded : Icons.pause_rounded, size: 20, color: scheme.primary)
                            : Text(
                                t.track > 0 ? '${t.track}' : '–',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium!.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              )
                      : Cover(t.cover, size: 46, icon: Icons.music_note_rounded),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium!.copyWith(fontSize: 15.5, color: current ? scheme.primary : null),
                      ),
                      Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                if (t.favourite) Padding(padding: const EdgeInsets.only(left: 8), child: Icon(Icons.favorite_rounded, size: 16, color: scheme.primary)),
                if (t.offline.isNotEmpty)
                  Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.download_done_rounded, size: 16, color: scheme.onSurfaceVariant)),
                const SizedBox(width: 8),
                if (trailing != null)
                  trailing!
                else ...[
                  Text(
                    clock(Duration(milliseconds: t.durationMs)),
                    style: theme.textTheme.bodySmall!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                  if (onMenu != null)
                    IconButton(
                      onPressed: onMenu,
                      icon: const Icon(Icons.more_vert_rounded, size: 20),
                      tooltip: 'More for ${t.title}',
                      color: scheme.onSurfaceVariant,
                    )
                  else
                    const SizedBox(width: 10),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  static String _date(int seconds) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final d = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }
}

/// Selection shared by every list of songs.
class Selection extends ValueNotifier<Set<int>> {
  Selection() : super(const {});
  bool get active => value.isNotEmpty;
  void toggle(Track t) => value = value.contains(t.id) ? ({...value}..remove(t.id)) : {...value, t.id};
  void clear() => value = const {};
}

/// Replaces the header of a screen while songs are selected.
class SelectionBar extends StatelessWidget {
  const SelectionBar({super.key, required this.selection, required this.tracks});
  final Selection selection;

  /// Tracks on screen, in order.
  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    List<Track> chosen() => tracks.where((t) => selection.value.contains(t.id)).toList();
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: SizedBox(
        height: 56,
        child: Row(
          children: [
            IconButton(onPressed: selection.clear, icon: const Icon(Icons.close_rounded), tooltip: 'Cancel selection'),
            Expanded(child: Text('${selection.value.length} selected', style: Theme.of(context).textTheme.titleMedium)),
            IconButton(
              onPressed: () => selection.value = {for (final t in tracks) t.id},
              icon: const Icon(Icons.select_all_rounded),
              tooltip: 'Select all',
            ),
            IconButton(
              onPressed: () {
                player.playAll(chosen(), shuffled: false);
                selection.clear();
              },
              icon: const Icon(Icons.play_arrow_rounded),
              tooltip: 'Play',
            ),
            IconButton(
              onPressed: () => showTrackActions(context, chosen(), done: selection.clear),
              icon: const Icon(Icons.more_vert_rounded),
              tooltip: 'More',
            ),
          ],
        ),
      ),
    );
  }
}

/// Long, virtualised list of songs with selection and fast scrolling.
class TrackListView extends StatefulWidget {
  const TrackListView({
    super.key,
    required this.tracks,
    this.detail = TrackDetail.artistAlbum,
    this.label,
    this.header,
  });

  final List<Track> tracks;
  final TrackDetail detail;
  final String Function(Track)? label;
  final Widget? header;

  @override
  State<TrackListView> createState() => _TrackListViewState();
}

class _TrackListViewState extends State<TrackListView> {
  final _scroll = ScrollController();
  final _selection = Selection();

  @override
  void dispose() {
    _scroll.dispose();
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tracks = widget.tracks;
    return ValueListenableBuilder(
      valueListenable: _selection,
      builder: (context, selected, _) => PopScope(
        canPop: !_selection.active,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _selection.clear();
        },
        child: Column(
          children: [
            if (_selection.active) SelectionBar(selection: _selection, tracks: tracks) else ?widget.header,
            Expanded(
              child: FastScroll(
                controller: _scroll,
                count: tracks.length,
                label: (i) => (widget.label ?? initial)(tracks[i]),
                child: ListView.builder(
                  controller: _scroll,
                  itemExtent: trackRowHeight,
                  itemCount: tracks.length,
                  padding: const EdgeInsets.only(bottom: 16),
                  itemBuilder: (context, i) {
                    final t = tracks[i];
                    return TrackRow(
                      track: t,
                      detail: widget.detail,
                      selected: _selection.active ? selected.contains(t.id) : null,
                      onTap: () => _selection.active ? _selection.toggle(t) : player.playAll(tracks, start: i),
                      onLongPress: () => _selection.toggle(t),
                      onMenu: () => showTrackActions(context, [t]),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String initial(Track t) => letter(t.search);

/// First letter for the fast scroller. [folded] is already without accents.
String letter(String folded) {
  var s = folded;
  for (final a in const ['the ', 'an ', 'a ']) {
    if (s.startsWith(a) && s.length > a.length) s = s.substring(a.length);
  }
  final m = RegExp(r'[\p{L}\p{N}]', unicode: true).firstMatch(s.split('\n').first);
  if (m == null) return '#';
  return RegExp(r'\d').hasMatch(m[0]!) ? '#' : m[0]!.toUpperCase();
}
