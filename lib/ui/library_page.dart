import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../library/text.dart';
import '../library/views.dart';
import 'add_source.dart';
import 'common.dart';
import 'detail_page.dart';
import 'folders_view.dart';
import 'sort_sheet.dart';
import 'track_list.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> with SingleTickerProviderStateMixin {
  static const _names = ['Albums', 'Artists', 'Songs', 'Folders', 'Genres', 'Years', 'Composers'];
  late final TabController _tabs = TabController(length: _names.length, vsync: this, initialIndex: _names.indexOf(store.setting('library_view')).clamp(0, _names.length - 1))
    ..addListener(() {
      if (!_tabs.indexIsChanging) store.set('library_view', _names[_tabs.index], notify: false);
    });

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      if (!store.loaded) return const SizedBox.shrink();
      if (store.library.tracks.isEmpty) return const _Welcome();
      final l = store.library;
      return Column(
        children: [
          SizedBox(
            height: 52,
            child: TabBar(
              controller: _tabs,
              isScrollable: true,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              labelPadding: const EdgeInsets.symmetric(horizontal: 12),
              tabs: [for (final n in _names) Tab(text: n)],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                const _Albums(),
                _Groups(l.artists, GroupKind.artist),
                const _Songs(),
                const FoldersView(),
                _Groups(l.genres, GroupKind.genre),
                _Groups(l.years, GroupKind.year),
                _Groups(l.composers, GroupKind.composer),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _Welcome extends StatelessWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: store.scanning,
    builder: (context, scan, _) {
      if (scan != null) {
        return const EmptyState(title: 'Reading your music', message: 'Albums appear here as they are found.');
      }
      final failed = store.sourceErrors.value;
      if (store.sources.isNotEmpty) {
        return EmptyState(
          title: 'No music found',
          message: failed.isEmpty ? 'The places you added hold no audio files this app can play.' : failed.values.first,
          actions: [
            FilledButton(onPressed: () => showAddSource(context), child: const Text('Add another place')),
            OutlinedButton(onPressed: store.scan, child: const Text('Scan again')),
          ],
        );
      }
      return EmptyState(
        title: 'Where is your music?',
        message: 'Add the music on this device, a folder, or a NAS. You can add more places later in Settings.',
        actions: [FilledButton(onPressed: () => showAddSource(context), child: const Text('Add music'))],
      );
    },
  );
}

// ---------------------------------------------------------------- Sorting bar

class _SortBar extends StatelessWidget {
  const _SortBar({required this.count, required this.sort, required this.descending, required this.onSort, this.filters = 0, this.onFilter, this.trailing});
  final String count;
  final String sort;
  final bool descending;
  final VoidCallback onSort;
  final int filters;
  final VoidCallback? onFilter;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 46,
      child: Row(
        children: [
          const SizedBox(width: 8),
          // A long order gives way first, so that the count stays readable.
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: TextButton.icon(
                    onPressed: onSort,
                    style: TextButton.styleFrom(foregroundColor: theme.colorScheme.onSurface),
                    icon: Icon(descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 18),
                    label: Text(sort, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (onFilter != null)
                  TextButton.icon(
                    onPressed: onFilter,
                    style: TextButton.styleFrom(foregroundColor: filters > 0 ? theme.colorScheme.primary : theme.colorScheme.onSurface),
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: Text(filters > 0 ? 'Filter ($filters)' : 'Filter'),
                  ),
              ],
            ),
          ),
          Text(count, style: theme.textTheme.bodySmall),
          trailing ?? const SizedBox(width: 20),
        ],
      ),
    );
  }
}

Future<void> _pickSort<T extends Enum>(
  BuildContext context,
  List<T> values,
  String Function(T) label,
  bool Function(T) startsDescending,
  T current,
  bool descending,
  void Function(T, bool) onPick,
) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Sort by', style: Theme.of(sheet).textTheme.titleLarge)),
        for (final v in values)
          ListTile(
            dense: true,
            title: Text(label(v), style: Theme.of(sheet).textTheme.titleMedium),
            selected: v == current,
            trailing: v == current ? Icon(descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded) : null,
            onTap: () {
              // Picking the current order again turns it around.
              onPick(v, v == current ? !descending : startsDescending(v));
              Navigator.pop(sheet);
            },
          ),
      ],
    ),
  ),
);

// ---------------------------------------------------------------- Filter

final ValueNotifier<LibraryFilter> libraryFilter = ValueNotifier(const LibraryFilter());

Future<void> _pickFilter(BuildContext context) {
  final codecs = <String, int>{};
  final decades = <int, int>{};
  final genres = <String, (String, int)>{};
  for (final t in store.library.tracks) {
    codecs.update(t.codec, (n) => n + 1, ifAbsent: () => 1);
    if (t.year > 0) decades.update(t.year ~/ 10 * 10, (n) => n + 1, ifAbsent: () => 1);
    for (final g in splitGenres(t.genre)) {
      genres.update(looseKey(g), (e) => (e.$1, e.$2 + 1), ifAbsent: () => (g, 1));
    }
  }
  // The rest are single songs with odd tags, and would fill the screen.
  final genreList = (genres.keys.toList()..sort((a, b) => genres[b]!.$2 - genres[a]!.$2)).take(24);
  final codecList = codecs.keys.toList()..sort((a, b) => codecs[b]! - codecs[a]!);
  final decadeList = decades.keys.toList()..sort((a, b) => b - a);
  Set<E> flip<E>(Set<E> s, E e) => s.contains(e) ? ({...s}..remove(e)) : {...s, e};
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: ValueListenableBuilder(
        valueListenable: libraryFilter,
        builder: (sheet, f, _) {
          final text = Theme.of(sheet).textTheme;
          Widget chips(String title, List<Widget> children) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(title, style: text.titleSmall), const SizedBox(height: 8), Wrap(spacing: 8, runSpacing: 4, children: children)],
            ),
          );
          Widget chip(String label, bool on, LibraryFilter Function() next) =>
              FilterChip(label: Text(label), selected: on, onSelected: (_) => libraryFilter.value = next());
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                  child: Row(
                    children: [
                      Expanded(child: Text('Filter', style: text.titleLarge)),
                      if (f.active > 0) TextButton(onPressed: () => libraryFilter.value = const LibraryFilter(), child: const Text('Clear all')),
                    ],
                  ),
                ),
                chips('Show only', [
                  chip('Favourites', f.favourite, () => f.copyWith(favourite: !f.favourite)),
                  chip('Never played', f.neverPlayed, () => f.copyWith(neverPlayed: !f.neverPlayed)),
                  chip('Lossless', f.lossless, () => f.copyWith(lossless: !f.lossless)),
                  chip('Hi-res', f.hiRes, () => f.copyWith(hiRes: !f.hiRes)),
                  if (store.sources.any((s) => s.remote)) chip('Playable offline', f.offline, () => f.copyWith(offline: !f.offline)),
                ]),
                if (store.sources.length > 1)
                  chips('Place', [for (final s in store.sources) chip(s.name, f.sources.contains(s.id), () => f.copyWith(sources: flip(f.sources, s.id)))]),
                if (genreList.isNotEmpty)
                  chips('Genre', [for (final g in genreList) chip(genres[g]!.$1, f.genres.contains(g), () => f.copyWith(genres: flip(f.genres, g)))]),
                chips('Format', [for (final c in codecList) chip(c, f.codecs.contains(c), () => f.copyWith(codecs: flip(f.codecs, c)))]),
                if (decadeList.isNotEmpty)
                  chips('Decade', [for (final d in decadeList) chip('${d}s', f.decades.contains(d), () => f.copyWith(decades: flip(f.decades, d)))]),
              ],
            ),
          );
        },
      ),
    ),
  );
}

const _noMatch = EmptyState(title: 'Nothing matches', message: 'No music fits the current filter.');

// ---------------------------------------------------------------- Songs

class _Songs extends StatefulWidget {
  const _Songs();
  @override
  State<_Songs> createState() => _SongsState();
}

class _SongsState extends State<_Songs> with AutomaticKeepAliveClientMixin {
  List<SortLevel<TrackSort>> _sort = loadSort('sort_tracks', TrackSort.values, const [(TrackSort.title, false)]);
  TrackSort get _first => _sort.first.$1;
  List<Track>? _source;
  LibraryFilter? _filter;
  List<Track> _tracks = const [];

  @override
  bool get wantKeepAlive => true;

  void _update(LibraryFilter f, {bool force = false}) {
    // Favourites change without a new library, so that filter always recomputes.
    if (!force && identical(_source, store.library.tracks) && identical(_filter, f) && !f.favourite) return;
    _source = store.library.tracks;
    _filter = f;
    _tracks = sortTracks(f.active == 0 ? _source! : _source!.where((t) => f.matches(t, store.isRemote)), _sort);
  }

  String _label(Track t) => switch (_first) {
    TrackSort.title => letter(t.search),
    TrackSort.artist => t.artist.isEmpty ? '#' : letter(fold(t.artist)),
    TrackSort.album => t.album.isEmpty ? '#' : letter(fold(t.album)),
    TrackSort.year => t.year > 0 ? '${t.year}' : 'No year',
    TrackSort.added => '${DateTime.fromMillisecondsSinceEpoch(t.added * 1000).year}',
    TrackSort.lastPlayed => t.lastPlayed == 0 ? 'Never' : '${DateTime.fromMillisecondsSinceEpoch(t.lastPlayed * 1000).year}',
    TrackSort.plays => '${t.plays}',
    TrackSort.duration => clock(Duration(milliseconds: t.durationMs)),
    TrackSort.bitrate => '${t.bitrate}',
    TrackSort.size => fileSize(t.size),
    TrackSort.format => t.codec,
    TrackSort.folder => t.folder.split(RegExp(r'[/\\]')).last,
    TrackSort.genre => t.genre.isEmpty ? 'None' : letter(fold(t.genre)),
    TrackSort.number => '${t.track}',
  };

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ValueListenableBuilder(
      valueListenable: libraryFilter,
      builder: (context, f, _) {
        _update(f);
        final bar = _SortBar(
          count: count(_tracks.length, 'song'),
          sort: _sort.map((l) => l.$1.label).join(', '),
          descending: _sort.first.$2,
          filters: f.active,
          onFilter: () => _pickFilter(context),
          onSort: () => showSortSheet(context, TrackSort.values, _sort, (s) {
            saveSort('sort_tracks', s);
            setState(() {
              _sort = s;
              _update(f, force: true);
            });
          }),
          trailing: IconButton(
            tooltip: 'Shuffle these songs',
            onPressed: () => player.playAll(_tracks, shuffled: true),
            icon: const Icon(Icons.shuffle_rounded, size: 20),
          ),
        );
        if (_tracks.isEmpty) return Column(children: [bar, const Expanded(child: _noMatch)]);
        return TrackListView(
          tracks: _tracks,
          header: bar,
          label: _label,
          detail: switch (_first) {
            TrackSort.plays => TrackDetail.plays,
            TrackSort.bitrate || TrackSort.size || TrackSort.format => TrackDetail.quality,
            TrackSort.year => TrackDetail.year,
            TrackSort.added => TrackDetail.added,
            _ => TrackDetail.artistAlbum,
          },
        );
      },
    );
  }
}

// ---------------------------------------------------------------- Albums

class _Albums extends StatefulWidget {
  const _Albums();
  @override
  State<_Albums> createState() => _AlbumsState();
}

class _AlbumsState extends State<_Albums> with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();
  List<SortLevel<AlbumSort>> _sort = loadSort('sort_albums', AlbumSort.values, const [(AlbumSort.artist, false)]);
  AlbumSort get _first => _sort.first.$1;
  List<Album>? _source;
  LibraryFilter? _filter;
  List<Album> _albums = const [];

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _update(LibraryFilter f, {bool force = false}) {
    if (!force && identical(_source, store.library.albums) && identical(_filter, f) && !f.favourite) return;
    _source = store.library.albums;
    _filter = f;
    _albums = sortAlbums(f.active == 0 ? _source! : _source!.where((a) => a.tracks.any((t) => f.matches(t, store.isRemote))), _sort);
  }

  String _label(Album a) => switch (_first) {
    AlbumSort.title => letter(a.search),
    AlbumSort.artist => a.artist.isEmpty ? '#' : letter(fold(a.artist)),
    AlbumSort.year => a.year > 0 ? '${a.year}' : 'No year',
    AlbumSort.added => '${DateTime.fromMillisecondsSinceEpoch(a.added * 1000).year}',
    AlbumSort.plays => '${a.plays}',
    AlbumSort.duration => longTime(a.durationMs),
    AlbumSort.count => '${a.tracks.length}',
  };

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ValueListenableBuilder(
      valueListenable: libraryFilter,
      builder: (context, f, _) {
        _update(f);
        return Column(
          children: [
            _SortBar(
              count: count(_albums.length, 'album'),
              sort: _sort.map((l) => l.$1.label).join(', '),
              descending: _sort.first.$2,
              filters: f.active,
              onFilter: () => _pickFilter(context),
              onSort: () => showSortSheet(context, AlbumSort.values, _sort, (s) {
                saveSort('sort_albums', s);
                setState(() {
                  _sort = s;
                  _update(f, force: true);
                });
          }),
            ),
            Expanded(
              child: _albums.isEmpty
                  ? (f.active > 0 ? _noMatch : const EmptyState(title: 'No albums yet', message: 'None of your songs name an album. Clean up can look them up online.'))
                  : FastScroll(
                      controller: _scroll,
                      count: _albums.length,
                      label: (i) => _label(_albums[i]),
                      child: LayoutBuilder(
                        builder: (context, box) => GridView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
                          gridDelegate: AlbumGrid.delegate(context, box.maxWidth - 32),
                          itemCount: _albums.length,
                          itemBuilder: (context, i) => AlbumCard(_albums[i]),
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------- Artists, genres, years, composers

class _Groups extends StatefulWidget {
  const _Groups(this.groups, this.kind);
  final List<Group> groups;
  final GroupKind kind;

  @override
  State<_Groups> createState() => _GroupsState();
}

class _GroupsState extends State<_Groups> with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();
  late bool _bySize = store.flag('sort_${widget.kind.name}_size');
  late bool _down = store.flag('sort_${widget.kind.name}_down');

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    var groups = widget.groups;
    if (_bySize) groups = List.of(groups)..sort((a, b) => a.tracks.length - b.tracks.length);
    if (_down) groups = groups.reversed.toList();
    if (groups.isEmpty) {
      return EmptyState(title: 'Nothing here yet', message: 'Your songs have no ${widget.kind == GroupKind.year ? 'year' : widget.kind.name} in their tags. Clean up can fill in many of them.');
    }
    final names = switch (widget.kind) {
      GroupKind.artist => 'artist',
      GroupKind.genre => 'genre',
      GroupKind.composer => 'composer',
      GroupKind.year => 'year',
    };
    return Column(
      children: [
        _SortBar(
          count: count(groups.length, names),
          sort: _bySize ? 'Number of songs' : 'Name',
          descending: _down,
          onSort: () => _pickSort<_GroupSort>(context, _GroupSort.values, (v) => v.label, (v) => v == _GroupSort.size, _bySize ? _GroupSort.size : _GroupSort.name, _down, (s, d) {
            store.set('sort_${widget.kind.name}_size', s == _GroupSort.size, notify: false);
            store.set('sort_${widget.kind.name}_down', d, notify: false);
            setState(() {
              _bySize = s == _GroupSort.size;
              _down = d;
            });
          }),
        ),
        Expanded(
          child: FastScroll(
            controller: _scroll,
            count: groups.length,
            label: (i) => _bySize ? '${groups[i].tracks.length}' : (widget.kind == GroupKind.year ? groups[i].name : letter(groups[i].search)),
            child: ListView.builder(
              controller: _scroll,
              itemExtent: 66,
              itemCount: groups.length,
              padding: const EdgeInsets.only(bottom: 16),
              itemBuilder: (context, i) {
                final g = groups[i];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  leading: Cover(
                    g.art,
                    size: 50,
                    radius: widget.kind == GroupKind.artist ? 25 : 6,
                    icon: switch (widget.kind) {
                      GroupKind.artist || GroupKind.composer => Icons.person_rounded,
                      _ => Icons.album_rounded,
                    },
                  ),
                  title: Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    [if (g.albums.isNotEmpty) count(g.albums.length, 'album'), count(g.tracks.length, 'song')].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => openGroup(Navigator.of(context), g, widget.kind),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

enum _GroupSort {
  name('Name'),
  size('Number of songs');

  const _GroupSort(this.label);
  final String label;
}
