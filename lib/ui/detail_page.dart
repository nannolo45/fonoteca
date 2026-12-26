import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../library/text.dart';
import '../library/views.dart';
import 'actions.dart';
import 'common.dart';
import 'edit_tags.dart';
import 'track_list.dart';

enum GroupKind { artist, genre, composer, year, folder }

Group? findArtist(String name) {
  final key = looseKey(splitArtists(name).first);
  for (final a in store.library.artists) {
    if (looseKey(a.name) == key) return a;
  }
  return null;
}

void openAlbum(NavigatorState nav, Album a) => nav.push(MaterialPageRoute<void>(builder: (_) => AlbumPage(a)));
void openGroup(NavigatorState nav, Group g, GroupKind kind) => nav.push(MaterialPageRoute<void>(builder: (_) => GroupPage(g, kind)));
void openTracks(NavigatorState nav, String title, List<Track> Function() tracks) =>
    nav.push(MaterialPageRoute<void>(builder: (_) => TracksPage(title: title, tracks: tracks)));

class PlayButtons extends StatelessWidget {
  const PlayButtons(this.tracks, {super.key});
  final List<Track> tracks;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 10,
    runSpacing: 10,
    children: [
      FilledButton.icon(onPressed: () => player.playAll(tracks, shuffled: false), icon: const Icon(Icons.play_arrow_rounded), label: const Text('Play')),
      OutlinedButton.icon(onPressed: () => player.playAll(tracks, shuffled: true), icon: const Icon(Icons.shuffle_rounded, size: 20), label: const Text('Shuffle')),
    ],
  );
}

class AlbumPage extends StatelessWidget {
  const AlbumPage(this.album, {super.key});
  final Album album;

  /// The same album in the current library: fixes may have renamed it.
  Album get _live {
    for (final t in album.tracks) {
      final now = store.library.byId[t.id]?.albumRef;
      if (now != null) return now;
    }
    return album;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final a = _live;
      final theme = Theme.of(context);
      final discs = {for (final t in a.tracks) t.disc == 0 ? 1 : t.disc};
      final sameArtist = a.tracks.every((t) => t.artist == a.artist);
      final wide = isWide(context);
      final rows = <Widget>[];
      int? disc;
      for (final (i, t) in a.tracks.indexed) {
        final d = t.disc == 0 ? 1 : t.disc;
        if (discs.length > 1 && d != disc) {
          disc = d;
          rows.add(Padding(padding: const EdgeInsets.fromLTRB(20, 18, 16, 6), child: Text('Disc $d', style: theme.textTheme.titleSmall)));
        }
        rows.add(
          TrackRow(
            track: t,
            number: true,
            detail: sameArtist ? TrackDetail.quality : TrackDetail.artist,
            onTap: () => player.playAll(a.tracks, start: i),
            onLongPress: () => showTrackActions(context, [t]),
            onMenu: () => showTrackActions(context, [t]),
          ),
        );
      }
      final facts = [
        if (a.year > 0) '${a.year}',
        count(a.tracks.length, 'song'),
        longTime(a.durationMs),
        if (a.lossless) quality(a.tracks.first),
      ].join(' · ');
      final info = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(a.title, style: theme.textTheme.displaySmall!.copyWith(fontSize: wide ? 34 : 27)),
          const SizedBox(height: 4),
          InkWell(
            onTap: () {
              final g = findArtist(a.artist);
              if (g != null) openGroup(Navigator.of(context), g, GroupKind.artist);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(a.artist.isEmpty ? 'Unknown artist' : a.artist, style: theme.textTheme.titleMedium!.copyWith(color: theme.colorScheme.primary)),
            ),
          ),
          Text(facts, style: theme.textTheme.bodySmall),
          const SizedBox(height: 16),
          PlayButtons(a.tracks),
        ],
      );
      return Scaffold(
        appBar: AppBar(
          actions: [
            IconButton(
              tooltip: 'Look up online',
              onPressed: () => lookUp(context, a),
              icon: const Icon(Icons.travel_explore_rounded),
            ),
            IconButton(tooltip: 'Edit album', onPressed: () => openTagEditor(context, a.tracks), icon: const Icon(Icons.edit_outlined)),
            IconButton(
              tooltip: 'More',
              onPressed: () => showTrackActions(context, a.tracks, title: a.title),
              icon: const Icon(Icons.more_vert_rounded),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [Cover(a.art, size: 230, radius: 10), const SizedBox(width: 28), Expanded(child: info)],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [Cover(a.art, size: 220, radius: 10), const SizedBox(height: 18), info],
                    ),
            ),
            ...rows,
          ],
        ),
      );
    },
  );
}

/// Looks an album up on request and says what came of it.
Future<void> lookUp(BuildContext context, Album a) async {
  snack(context, 'Looking up ${a.title}…');
  try {
    final m = await store.lookUpAlbum(a);
    if (!context.mounted) return;
    snack(
      context,
      m == null
          ? 'No match found for ${a.title}.'
          : m.score >= 0.86
          ? 'Matched to ${m.artist}, ${m.title}. Differences are waiting in Clean up.'
          : 'Only an uncertain match was found. Check it in Clean up.',
    );
  } on Object {
    if (context.mounted) snack(context, 'The music database could not be reached. Check your connection.');
  }
}

class GroupPage extends StatelessWidget {
  const GroupPage(this.group, this.kind, {super.key});
  final Group group;
  final GroupKind kind;

  Group get _live {
    final l = store.library;
    final all = switch (kind) {
      GroupKind.artist => l.artists,
      GroupKind.genre => l.genres,
      GroupKind.composer => l.composers,
      GroupKind.year => l.years,
      GroupKind.folder => l.folders,
    };
    final key = looseKey(group.name);
    for (final g in all) {
      if (kind == GroupKind.folder ? g.name == group.name : looseKey(g.name) == key) return g;
    }
    return group;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final g = _live;
      final theme = Theme.of(context);
      final tracks = kind == GroupKind.folder ? sortTracks(g.tracks, TrackSort.folder, false) : sortTracks(g.tracks, TrackSort.album, false);
      final top = kind == GroupKind.artist ? (g.tracks.where((t) => t.plays > 0).toList()..sort((a, b) => b.plays - a.plays)).take(5).toList() : const <Track>[];
      final name = kind == GroupKind.folder ? folderName(g.name) : g.name;
      Widget heading(String s) => SliverToBoxAdapter(
        child: Padding(padding: const EdgeInsets.fromLTRB(20, 22, 16, 10), child: Text(s, style: theme.textTheme.titleLarge)),
      );
      Widget list(List<Track> l, TrackDetail d) => SliverFixedExtentList.builder(
        itemExtent: trackRowHeight,
        itemCount: l.length,
        itemBuilder: (context, i) => TrackRow(
          track: l[i],
          detail: d,
          onTap: () => player.playAll(l, start: i),
          onLongPress: () => showTrackActions(context, [l[i]]),
          onMenu: () => showTrackActions(context, [l[i]]),
        ),
      );
      return Scaffold(
        appBar: AppBar(
          actions: [
            IconButton(
              tooltip: 'More',
              onPressed: () => showTrackActions(context, tracks, title: name),
              icon: const Icon(Icons.more_vert_rounded),
            ),
          ],
        ),
        body: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: theme.textTheme.displaySmall),
                    const SizedBox(height: 6),
                    Text(
                      [
                        if (g.albums.isNotEmpty) count(g.albums.length, 'album'),
                        count(g.tracks.length, 'song'),
                        longTime(g.tracks.fold(0, (a, t) => a + t.durationMs)),
                      ].join(' · '),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    PlayButtons(tracks),
                  ],
                ),
              ),
            ),
            if (top.length >= 3) ...[heading('Most played'), list(top, TrackDetail.plays)],
            if (g.albums.isNotEmpty) ...[
              heading('Albums'),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: AlbumGrid.sliver(g.albums, byYear: kind == GroupKind.artist),
              ),
            ],
            heading('All songs'),
            list(tracks, TrackDetail.artistAlbum),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      );
    },
  );
}

String folderName(String path) {
  final parts = path.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).toList();
  return parts.isEmpty ? 'Top folder' : parts.last;
}

class AlbumCard extends StatelessWidget {
  const AlbumCard(this.album, {super.key, this.byYear = false});
  final Album album;
  final bool byYear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => openAlbum(Navigator.of(context), album),
      onLongPress: () => showTrackActions(context, album.tracks, title: album.title),
      onSecondaryTap: () => showTrackActions(context, album.tracks, title: album.title),
      child: LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Cover(album.art, size: box.maxWidth, radius: 8),
            const SizedBox(height: 7),
            Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
            Text(
              byYear && album.year > 0 ? '${album.year}' : (album.artist.isEmpty ? 'Unknown artist' : album.artist),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class AlbumGrid {
  static SliverGridDelegate delegate(BuildContext context, double width) {
    final columns = (width / (isWide(context) ? 176 : 170)).floor().clamp(2, 12);
    final cell = (width - (columns - 1) * 14) / columns;
    final text = MediaQuery.textScalerOf(context).scale(42);
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: 14,
      mainAxisSpacing: 16,
      mainAxisExtent: cell + 9 + text,
    );
  }

  static Widget sliver(List<Album> albums, {bool byYear = false}) => SliverLayoutBuilder(
    builder: (context, box) => SliverGrid.builder(
      gridDelegate: delegate(context, box.crossAxisExtent),
      itemCount: albums.length,
      itemBuilder: (context, i) => AlbumCard(albums[i], byYear: byYear),
    ),
  );
}

/// A plain list of songs under a title, such as a smart playlist.
class TracksPage extends StatelessWidget {
  const TracksPage({super.key, required this.title, required this.tracks});
  final String title;
  final List<Track> Function() tracks;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final list = tracks();
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: list.isEmpty
            ? const EmptyState(title: 'Nothing here yet', message: 'This list fills itself as you play and mark songs.')
            : TrackListView(
                tracks: list,
                header: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Row(children: [PlayButtons(list), const Spacer(), Text(count(list.length, 'song'), style: Theme.of(context).textTheme.bodySmall)]),
                ),
              ),
      );
    },
  );
}
