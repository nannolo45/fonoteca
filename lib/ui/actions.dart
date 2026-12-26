import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import 'common.dart';
import 'detail_page.dart';
import 'edit_tags.dart';
import 'folders_view.dart';

/// Everything that can be done with one or more songs.
Future<void> showTrackActions(BuildContext context, List<Track> tracks, {String? title, VoidCallback? done}) {
  if (tracks.isEmpty) return Future.value();
  final navigator = Navigator.of(context);
  final messengerContext = context;
  final first = tracks.first;
  final single = tracks.length == 1;
  final remote = tracks.where(store.isRemote).toList();
  final allFavourite = tracks.every((t) => t.favourite);
  void finish(String? message) {
    done?.call();
    if (message != null && messengerContext.mounted) snack(messengerContext, message);
  }

  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget item(IconData icon, String label, VoidCallback run) => ListTile(
        leading: Icon(icon),
        title: Text(label),
        onTap: () {
          Navigator.pop(sheet);
          run();
        },
      );
      final artists = first.artist.isEmpty ? null : findArtist(first.albumArtist.isNotEmpty && first.artist.isEmpty ? first.albumArtist : first.artist);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.85),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: Cover(first.cover, size: 48, icon: Icons.music_note_rounded),
                title: Text(title ?? (single ? first.title : count(tracks.length, 'song')), maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(single ? first.displayArtist : longTime(tracks.fold(0, (a, t) => a + t.durationMs))),
              ),
              const Divider(),
              item(Icons.playlist_play_rounded, 'Play next', () {
                player.playNext(tracks);
                finish(single ? 'Playing next' : '${count(tracks.length, 'song')} playing next');
              }),
              item(Icons.queue_music_rounded, 'Add to queue', () {
                player.addToQueue(tracks);
                finish('Added to the queue');
              }),
              item(Icons.playlist_add_rounded, 'Add to playlist', () => addToPlaylist(messengerContext, tracks, done)),
              item(
                allFavourite ? Icons.heart_broken_outlined : Icons.favorite_border_rounded,
                allFavourite ? 'Remove from favourites' : 'Add to favourites',
                () {
                  store.setFavourite(tracks, !allFavourite);
                  finish(null);
                },
              ),
              if (single && first.albumRef != null)
                item(Icons.album_outlined, 'Go to album', () {
                  finish(null);
                  openAlbum(navigator, first.albumRef!);
                }),
              if (single && artists != null)
                item(Icons.person_outline_rounded, 'Go to artist', () {
                  finish(null);
                  openGroup(navigator, artists, GroupKind.artist);
                }),
              if (single)
                item(Icons.folder_outlined, 'Go to folder', () {
                  finish(null);
                  openFolderOf(navigator, first);
                }),
              if (remote.any((t) => t.offline.isEmpty))
                item(Icons.download_rounded, 'Save from the NAS to this device', () {
                  store.keepOffline(remote);
                  finish('Saving ${count(remote.length, 'song')}');
                }),
              if (remote.any((t) => t.offline.isNotEmpty))
                item(Icons.delete_outline_rounded, 'Remove the copy on this device', () {
                  store.removeOffline(remote);
                  finish(null);
                }),
              item(Icons.edit_outlined, 'Edit tags', () {
                done?.call();
                openTagEditor(messengerContext, tracks);
              }),
              if (single) item(Icons.info_outline_rounded, 'File details', () => _details(messengerContext, first)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> addToPlaylist(BuildContext context, List<Track> tracks, [VoidCallback? done]) async {
  final id = await showModalBottomSheet<int>(
    context: context,
    useRootNavigator: true,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(leading: const Icon(Icons.add_rounded), title: const Text('New playlist'), onTap: () => Navigator.pop(sheet, -1)),
          for (final l in store.library.playlists)
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: Text(l.name),
              subtitle: Text(count(l.trackIds.length, 'song')),
              onTap: () => Navigator.pop(sheet, l.id),
            ),
        ],
      ),
    ),
  );
  if (id == null || !context.mounted) return;
  var target = id;
  if (id == -1) {
    final name = await askText(context, title: 'New playlist', confirm: 'Create', hint: 'Name');
    if (name == null || name.isEmpty) return;
    target = store.createPlaylist(name);
  }
  store.addToPlaylist(target, tracks);
  done?.call();
  if (context.mounted) {
    snack(context, 'Added ${count(tracks.length, 'song')} to ${store.library.playlists.firstWhere((l) => l.id == target).name}');
  }
}

void _details(BuildContext context, Track t) {
  final source = store.sourceOf(t);
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('File details'),
      content: SelectionArea(
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (k, v) in [
                ('Format', quality(t)),
                if (t.lossless && t.bitrate > 0) ('Bitrate', '${t.bitrate} kbps'),
                ('Length', clock(Duration(milliseconds: t.durationMs))),
                ('Size', fileSize(t.size)),
                ('Played', count(t.plays, 'time')),
                ('Source', source?.name ?? ''),
                ('File', t.path),
              ]) ...[
                Text(k, style: Theme.of(context).textTheme.bodySmall),
                Text(v),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    ),
  );
}
