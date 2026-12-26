import 'package:material_ui/material_ui.dart';

import '../library/folders.dart';
import '../library/models.dart';
import '../library/views.dart';
import 'actions.dart';
import 'common.dart';
import 'detail_page.dart';
import 'sort_sheet.dart';
import 'track_list.dart';

/// The Folders tab: the music places, or the folders of the only one.
class FoldersView extends StatefulWidget {
  const FoldersView({super.key});

  @override
  State<FoldersView> createState() => _FoldersViewState();
}

class _FoldersViewState extends State<FoldersView> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final roots = store.library.folders;
    if (roots.length == 1) return _FolderList(roots.single, top: true);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        for (final r in roots)
          _FolderRow(
            r,
            icon: switch (store.sources.where((s) => s.id == r.source).firstOrNull) {
              SourceInfo(kind: SourceKind.shared) => Icons.folder_shared_outlined,
              SourceInfo(remote: true) => Icons.dns_outlined,
              SourceInfo(auto: true) => Icons.smartphone_rounded,
              _ => Icons.folder_outlined,
            },
          ),
      ],
    );
  }
}

void openFolder(NavigatorState nav, int source, String path) => nav.push(MaterialPageRoute<void>(builder: (_) => FolderPage(source, path)));

/// Opens the folder a song is stored in.
void openFolderOf(NavigatorState nav, Track t) {
  final source = store.sourceOf(t);
  if (source != null) openFolder(nav, source.id, foldersOf(t, source).join('/'));
}

class FolderPage extends StatelessWidget {
  const FolderPage(this.source, this.path, {super.key});
  final int source;
  final String path;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final root = store.library.folders.where((f) => f.source == source).firstOrNull;
      if (root == null) {
        return Scaffold(appBar: AppBar(), body: const EmptyState(title: 'This folder is gone', message: 'Its music place was removed.'));
      }
      final folder = root.find(path);
      return Scaffold(
        appBar: AppBar(
          title: Text(folder.name),
          actions: [
            IconButton(
              tooltip: 'More',
              onPressed: () => showTrackActions(context, folder.all.toList(), title: folder.name),
              icon: const Icon(Icons.more_vert_rounded),
            ),
          ],
        ),
        body: _FolderList(folder),
      );
    },
  );
}

class _FolderRow extends StatelessWidget {
  const _FolderRow(this.folder, {this.icon = Icons.folder_rounded});
  final Folder folder;
  final IconData icon;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.only(left: 16, right: 4),
    leading: SizedBox(width: 46, height: 46, child: Icon(icon, size: 30, color: Theme.of(context).colorScheme.primary)),
    title: Text(folder.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text([if (folder.folders.isNotEmpty) count(folder.folders.length, 'folder'), count(folder.total, 'song')].join(' · ')),
    trailing: IconButton(
      tooltip: 'Play ${folder.name}',
      onPressed: () => player.playAll(folder.all.toList(), shuffled: false),
      icon: const Icon(Icons.play_arrow_rounded),
    ),
    onTap: () => openFolder(Navigator.of(context), folder.source, folder.path),
    onLongPress: () => showTrackActions(context, folder.all.toList(), title: folder.name),
  );
}

class _FolderList extends StatefulWidget {
  const _FolderList(this.folder, {this.top = false});
  final Folder folder;

  /// The start of the Folders tab, which has no page title above it.
  final bool top;

  @override
  State<_FolderList> createState() => _FolderListState();
}

class _FolderListState extends State<_FolderList> {
  static const _byName = [(TrackSort.folder, false)];
  List<SortLevel<TrackSort>> _sort = loadSort('sort_folders', TrackSort.values, _byName);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final f = widget.folder;
    // Already in file name order.
    final songs = _sort.length == 1 && _sort.first == _byName.first ? f.songs : sortTracks(f.songs, _sort);
    final above = f.path.isEmpty ? const <String>[] : (f.path.split('/')..removeLast());
    final place = store.library.folders.where((r) => r.source == f.source).firstOrNull?.name ?? '';
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (f.path.isNotEmpty)
                  // Where this folder is; each part leads there.
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final (i, name) in [place, ...above].indexed) ...[
                        if (i > 0) Icon(Icons.chevron_right_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => openFolder(Navigator.of(context), f.source, above.take(i).join('/')),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                            child: Text(name, style: theme.textTheme.bodyMedium!.copyWith(color: theme.colorScheme.primary)),
                          ),
                        ),
                      ],
                    ],
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 4, 12),
                  child: Text(
                    [if (widget.top) f.name, if (f.folders.isNotEmpty) count(f.folders.length, 'folder'), count(f.total, 'song')].join(' · '),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                PlayButtons(f.songs.isEmpty || f.folders.isNotEmpty ? f.all.toList() : songs),
              ],
            ),
          ),
        ),
        SliverList.builder(itemCount: f.folders.length, itemBuilder: (context, i) => _FolderRow(f.folders[i])),
        if (songs.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: SortButton<TrackSort>(
              levels: _sort,
              values: TrackSort.values,
              onChanged: (s) {
                saveSort('sort_folders', s);
                setState(() => _sort = s);
              },
            ),
          ),
          SliverFixedExtentList.builder(
            itemExtent: trackRowHeight,
            itemCount: songs.length,
            itemBuilder: (context, i) => TrackRow(
              track: songs[i],
              onTap: () => player.playAll(songs, start: i),
              onLongPress: () => showTrackActions(context, [songs[i]]),
              onMenu: () => showTrackActions(context, [songs[i]]),
            ),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}
