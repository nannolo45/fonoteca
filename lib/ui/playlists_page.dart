import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../library/views.dart';
import 'actions.dart';
import 'common.dart';
import 'detail_page.dart';
import 'track_list.dart';

class PlaylistsPage extends StatelessWidget {
  const PlaylistsPage({super.key});

  static const _icons = {
    SmartList.favourites: Icons.favorite_border_rounded,
    SmartList.recentlyAdded: Icons.library_add_outlined,
    SmartList.recentlyPlayed: Icons.history_rounded,
    SmartList.mostPlayed: Icons.trending_up_rounded,
    SmartList.neverPlayed: Icons.hourglass_empty_rounded,
    SmartList.offline: Icons.download_done_rounded,
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final lists = store.library.playlists;
      final byId = store.library.byId;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Playlists'),
          actions: [
            IconButton(
              tooltip: 'New playlist',
              icon: const Icon(Icons.add_rounded),
              onPressed: () async {
                final name = await askText(context, title: 'New playlist', confirm: 'Create', hint: 'Name');
                if (name != null && name.isNotEmpty) store.createPlaylist(name);
              },
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.only(bottom: 20),
          children: [
            for (final s in SmartList.values)
              if (s != SmartList.offline || store.sources.any((s) => s.remote))
                ListTile(
                  leading: Icon(_icons[s]),
                  title: Text(s.label),
                  onTap: () => openTracks(Navigator.of(context), s.label, () => s.tracks(store.library)),
                ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
              child: Text('Your playlists', style: Theme.of(context).textTheme.titleLarge),
            ),
            if (lists.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('Press and hold songs to select them, then add them to a playlist.', style: Theme.of(context).textTheme.bodyMedium),
              ),
            for (final l in lists)
              ListTile(
                leading: Cover(l.trackIds.map((id) => byId[id]?.cover ?? '').firstWhere((c) => c.isNotEmpty, orElse: () => ''), size: 48, icon: Icons.queue_music_rounded),
                title: Text(l.name),
                subtitle: Text(count(l.trackIds.length, 'song')),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PlaylistPage(l.id))),
              ),
          ],
        ),
      );
    },
  );
}

class PlaylistPage extends StatelessWidget {
  const PlaylistPage(this.id, {super.key});
  final int id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final Playlist? list = store.library.playlists.where((l) => l.id == id).firstOrNull;
      if (list == null) return const Scaffold();
      final tracks = [for (final t in list.trackIds) ?store.library.byId[t]];
      final theme = Theme.of(context);
      return Scaffold(
        appBar: AppBar(
          title: Text(list.name),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) async {
                if (v == 'rename') {
                  final name = await askText(context, title: 'Rename playlist', confirm: 'Rename', initial: list.name);
                  if (name != null && name.isNotEmpty) store.renamePlaylist(id, name);
                } else if (v == 'songs') {
                  await showTrackActions(context, tracks, title: list.name);
                } else {
                  final sure = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text('Delete ${list.name}?'),
                      content: const Text('The songs stay in your library.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
                      ],
                    ),
                  );
                  if (sure == true && context.mounted) {
                    Navigator.pop(context);
                    store.deletePlaylist(id);
                  }
                }
              },
              itemBuilder: (_) => [
                if (tracks.isNotEmpty) const PopupMenuItem(value: 'songs', child: Text('All songs…')),
                const PopupMenuItem(value: 'rename', child: Text('Rename')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ],
        ),
        body: tracks.isEmpty
            ? const EmptyState(title: 'This playlist is empty', message: 'Press and hold a song anywhere, then choose Add to playlist.')
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: Row(children: [PlayButtons(tracks), const Spacer(), Text(count(tracks.length, 'song'), style: theme.textTheme.bodySmall)]),
                  ),
                  Expanded(
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemExtent: trackRowHeight,
                      itemCount: tracks.length,
                      onReorderItem: (from, to) {
                        final ids = [for (final t in tracks) t.id];
                        ids.insert(to, ids.removeAt(from));
                        store.setPlaylistTracks(id, ids);
                      },
                      itemBuilder: (context, i) => Dismissible(
                        key: ValueKey('$i:${tracks[i].id}'),
                        background: ColoredBox(color: theme.colorScheme.surfaceContainerHighest),
                        onDismissed: (_) => store.setPlaylistTracks(id, [for (final (j, t) in tracks.indexed) if (j != i) t.id]),
                        child: TrackRow(
                          track: tracks[i],
                          onTap: () => player.playAll(tracks, start: i),
                          onLongPress: () => showTrackActions(context, [tracks[i]]),
                          trailing: ReorderableDragStartListener(
                            index: i,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Icon(Icons.drag_handle_rounded, color: theme.colorScheme.onSurfaceVariant, semanticLabel: 'Move ${tracks[i].title}'),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      );
    },
  );
}
