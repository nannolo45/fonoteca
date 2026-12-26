import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../library/text.dart';
import '../library/views.dart';
import 'actions.dart';
import 'common.dart';
import 'detail_page.dart';
import 'track_list.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _text = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _text,
            focusNode: _focus,
            autofocus: true,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Songs, albums, artists',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _text.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        _text.clear();
                        setState(() {});
                        _focus.requestFocus();
                      },
                    ),
            ),
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: store,
            builder: (context, _) {
              final query = fold(_text.text.trim());
              if (query.isEmpty) return const SizedBox.shrink();
              final r = searchLibrary(store.library, query);
              if (r.tracks.isEmpty && r.albums.isEmpty && r.artists.isEmpty) {
                return EmptyState(title: 'No results', message: 'Nothing in your library matches "${_text.text.trim()}".');
              }
              Widget heading(String s, int n) => SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Row(children: [Expanded(child: Text(s, style: theme.textTheme.titleLarge)), Text(thousands(n), style: theme.textTheme.bodySmall)]),
                ),
              );
              return CustomScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  if (r.artists.isNotEmpty) ...[
                    heading('Artists', r.artists.length),
                    SliverToBoxAdapter(child: _strip(112, r.artists.length, (i) => _artist(context, r.artists[i]))),
                  ],
                  if (r.albums.isNotEmpty) ...[
                    heading('Albums', r.albums.length),
                    SliverToBoxAdapter(
                      child: _strip(140 + 9 + MediaQuery.textScalerOf(context).scale(42), r.albums.length, (i) => SizedBox(width: 140, child: AlbumCard(r.albums[i]))),
                    ),
                  ],
                  if (r.tracks.isNotEmpty) ...[
                    heading('Songs', r.tracks.length),
                    SliverFixedExtentList.builder(
                      itemExtent: trackRowHeight,
                      itemCount: r.tracks.length,
                      itemBuilder: (context, i) => TrackRow(
                        track: r.tracks[i],
                        onTap: () => player.playAll(r.tracks, start: i),
                        onLongPress: () => showTrackActions(context, [r.tracks[i]]),
                        onMenu: () => showTrackActions(context, [r.tracks[i]]),
                      ),
                    ),
                  ],
                  const SliverToBoxAdapter(child: SizedBox(height: 20)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _strip(double height, int n, Widget Function(int) item) => SizedBox(
    height: height,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      itemCount: n > 40 ? 40 : n,
      separatorBuilder: (_, _) => const SizedBox(width: 14),
      itemBuilder: (_, i) => item(i),
    ),
  );

  Widget _artist(BuildContext context, Group g) => InkWell(
    borderRadius: BorderRadius.circular(8),
    onTap: () => openGroup(Navigator.of(context), g, GroupKind.artist),
    child: SizedBox(
      width: 84,
      child: Column(
        children: [
          Cover(g.art, size: 76, radius: 38, icon: Icons.person_rounded),
          const SizedBox(height: 6),
          Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
    ),
  );
}
