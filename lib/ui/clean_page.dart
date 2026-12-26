import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../library/store.dart';
import '../meta/cleaner.dart';
import 'common.dart';
import 'track_list.dart' show trackRowHeight;

const _fieldNames = {
  'title': 'Title',
  'artist': 'Artist',
  'album': 'Album',
  'album_artist': 'Album artist',
  'genre': 'Genre',
  'composer': 'Composer',
  'year': 'Year',
  'track': 'Track',
  'disc': 'Disc',
  'art': 'Cover',
};

/// Shows every proposed repair before it happens, and undoes any that did.
class CleanPage extends StatefulWidget {
  const CleanPage({super.key});

  @override
  State<CleanPage> createState() => _CleanPageState();
}

class _CleanPageState extends State<CleanPage> {
  List<Fix>? _fixes;
  final Set<String> _off = {};
  final Set<String> _on = {};
  FixKind? _open;
  Snapshot? _seen;
  bool _busy = false;

  static String _key(Fix f) => '${f.trackId}.${f.field}.${f.after}';
  bool _ticked(Fix f) => f.sure ? !_off.contains(_key(f)) : _on.contains(_key(f));

  @override
  void initState() {
    super.initState();
    store.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!identical(_seen, store.library)) _load();
  }

  Future<void> _load() async {
    _seen = store.library;
    final f = await store.suggestions();
    if (mounted) setState(() => _fixes = f);
  }

  void _tick(Fix f, bool on) => setState(() {
    if (f.sure) {
      on ? _off.remove(_key(f)) : _off.add(_key(f));
    } else {
      on ? _on.add(_key(f)) : _on.remove(_key(f));
    }
  });

  Future<void> _apply(List<Fix> fixes) async {
    setState(() => _busy = true);
    await store.applyFixes(fixes);
    await _load();
    if (!mounted) return;
    setState(() => _busy = false);
    final batch = store.history().firstOrNull;
    snack(context, '${count(fixes.length, 'fix', 'fixes')} applied', action: batch == null ? null : 'Undo', onAction: () => store.undo(batch!.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fixes = _fixes;
    final groups = <FixKind, List<Fix>>{
      for (final k in FixKind.values)
        if (fixes?.where((f) => f.kind == k).toList() case final l? when l.isNotEmpty) k: l,
    };
    final chosen = fixes?.where(_ticked).toList() ?? const <Fix>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Clean up'),
        actions: [
          IconButton(
            tooltip: 'Past changes',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HistoryPage())),
            icon: const Icon(Icons.history_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      bottomNavigationBar: chosen.isEmpty
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton(
                  onPressed: _busy ? null : () => _apply(chosen),
                  child: Text(_busy ? 'Applying…' : 'Apply ${count(chosen.length, 'fix', 'fixes')}'),
                ),
              ),
            ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _Online(onDone: _load)),
          if (fixes == null)
            const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())))
          else if (fixes.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(20, 24, 20, 20),
                child: Text('Titles, artists and track numbers look tidy. New problems show up here after each scan.'),
              ),
            ),
          for (final MapEntry(key: kind, value: list) in groups.entries) ...[
            SliverToBoxAdapter(
              child: ListTile(
                title: Text(kind.label, style: theme.textTheme.titleMedium),
                subtitle: Text('${list.where(_ticked).length} of ${thousands(list.length)} selected'),
                leading: Checkbox(
                  tristate: true,
                  value: list.every(_ticked) ? true : (list.any(_ticked) ? null : false),
                  onChanged: (_) {
                    final on = !list.every(_ticked);
                    for (final f in list) {
                      _tick(f, on);
                    }
                  },
                ),
                trailing: Icon(_open == kind ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                onTap: () => setState(() => _open = _open == kind ? null : kind),
              ),
            ),
            if (_open == kind)
              SliverPrototypeExtentList.builder(
                prototypeItem: _FixRow(fix: list.first, on: false, onChanged: (_) {}),
                itemCount: list.length,
                itemBuilder: (context, i) => _FixRow(fix: list[i], on: _ticked(list[i]), onChanged: (v) => _tick(list[i], v)),
              ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 20)),
        ],
      ),
    );
  }
}

class _FixRow extends StatelessWidget {
  const _FixRow({required this.fix, required this.on, required this.onChanged});
  final Fix fix;
  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final before = fix.before == '' || fix.before == 0 ? 'empty' : '${fix.before}';
    final t = store.library.byId[fix.trackId];
    return InkWell(
      onTap: () => onChanged(!on),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: Row(
          children: [
            Checkbox(value: on, onChanged: (v) => onChanged(v!)),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('${fix.after}', maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall!.copyWith(fontSize: 15)),
                  Text(
                    '${_fieldNames[fix.field]}, was $before',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(t?.fileName ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall!.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Online extends StatelessWidget {
  const _Online({required this.onDone});
  final Future<void> Function() onDone;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, store.lookingUp]),
    builder: (context, _) {
      final theme = Theme.of(context);
      final missing = store.library.albums.where((a) => a.art.isEmpty).length;
      final gaps = store.library.albums.where(Store.needsLookup).length;
      final busy = store.lookingUp.value != null;
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              gaps == 0 ? 'Every album has a cover, year and genre.' : '${count(gaps, 'album')} with gaps, ${thousands(missing)} without a cover.',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'Covers and missing details come from MusicBrainz and the Cover Art Archive. Only names and song lengths are sent, about one album every few seconds.',
              style: theme.textTheme.bodySmall,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Fill in gaps automatically'),
              value: store.autoOnline,
              onChanged: (v) {
                store.set('auto_online', v);
                if (v) {
                  store.lookUpMissing().then((_) => onDone());
                } else {
                  store.stopLookup();
                }
              },
            ),
            if (busy) TextButton(onPressed: store.stopLookup, child: const Text('Pause the lookup for now')),
          ],
        ),
      );
    },
  );
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final batches = store.history();
      return Scaffold(
        appBar: AppBar(title: const Text('Past changes')),
        body: batches.isEmpty
            ? const EmptyState(title: 'No changes yet', message: 'Every edit and clean-up is listed here and can be undone.')
            : ListView.builder(
                itemCount: batches.length,
                itemExtent: trackRowHeight + 10,
                itemBuilder: (context, i) {
                  final b = batches[i];
                  final when = '${MaterialLocalizations.of(context).formatMediumDate(b.at)}, ${TimeOfDay.fromDateTime(b.at).format(context)}';
                  return ListTile(
                    title: Text(b.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('$when · ${count(b.changes, 'change')} in ${count(b.tracks, 'song')}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: TextButton(onPressed: () => store.undo(b.id), child: const Text('Undo')),
                  );
                },
              ),
      );
    },
  );
}
