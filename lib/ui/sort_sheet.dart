import 'package:material_ui/material_ui.dart';

import '../library/views.dart';
import 'common.dart';

/// Reads a saved order such as "added:down,title:up".
List<SortLevel<T>> loadSort<T extends Enum>(String key, List<T> values, List<SortLevel<T>> fallback) {
  final names = values.asNameMap();
  final levels = <SortLevel<T>>[];
  for (final part in store.setting(key).split(',')) {
    final [name, ...rest] = part.split(':');
    final value = names[name];
    if (value == null || levels.any((l) => l.$1 == value)) continue;
    // Before several levels were possible, the direction was saved apart.
    levels.add((value, rest.isEmpty ? store.flag('${key}_down') : rest.first == 'down'));
  }
  return levels.isEmpty ? fallback : levels;
}

void saveSort<T extends Enum>(String key, List<SortLevel<T>> levels) =>
    store.set(key, [for (final (v, down) in levels) '${v.name}:${down ? 'down' : 'up'}'].join(','), notify: false);

/// Shows the current order and opens the sheet to change it.
class SortButton<T extends SortField> extends StatelessWidget {
  const SortButton({super.key, required this.levels, required this.values, required this.onChanged});
  final List<SortLevel<T>> levels;
  final List<T> values;
  final ValueChanged<List<SortLevel<T>>> onChanged;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: TextButton.icon(
        onPressed: () => showSortSheet(context, values, levels, onChanged),
        style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
        icon: Icon(levels.first.$2 ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 18),
        label: Text(levels.map((l) => l.$1.label).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );
}

/// Picks one thing to sort by with one tap, or builds up several levels.
/// [onChanged] runs on every change, so the list behind the sheet follows.
Future<void> showSortSheet<T extends SortField>(BuildContext context, List<T> values, List<SortLevel<T>> current, ValueChanged<List<SortLevel<T>>> onChanged) =>
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      builder: (_) => _SortSheet<T>(values, current, onChanged),
    );

class _SortSheet<T extends SortField> extends StatefulWidget {
  const _SortSheet(this.values, this.current, this.onChanged);
  final List<T> values;
  final List<SortLevel<T>> current;
  final ValueChanged<List<SortLevel<T>>> onChanged;

  @override
  State<_SortSheet<T>> createState() => _SortSheetState<T>();
}

class _SortSheetState<T extends SortField> extends State<_SortSheet<T>> {
  late List<SortLevel<T>> _levels = widget.current;

  void _set(List<SortLevel<T>> levels) {
    setState(() => _levels = levels);
    widget.onChanged(levels);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rest = widget.values.where((v) => !_levels.any((l) => l.$1 == v)).toList();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: CustomScrollView(
          shrinkWrap: true,
          slivers: [
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 6), child: Text('Sort by', style: theme.textTheme.titleLarge))),
            SliverReorderableList(
              itemCount: _levels.length,
              onReorderItem: (from, to) {
                final levels = List.of(_levels);
                final moved = levels.removeAt(from);
                _set(levels..insert(to, moved));
              },
              itemBuilder: (context, i) {
                final (value, down) = _levels[i];
                return Material(
                  key: ValueKey(value),
                  color: Colors.transparent,
                  child: ListTile(
                    contentPadding: const EdgeInsets.only(left: 20, right: 8),
                    leading: CircleAvatar(
                      radius: 13,
                      backgroundColor: scheme.primary,
                      child: Text('${i + 1}', style: theme.textTheme.labelMedium!.copyWith(color: scheme.onPrimary)),
                    ),
                    title: Text(value.label),
                    subtitle: Text(value.order(down)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(down ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 20, color: scheme.primary),
                        if (_levels.length > 1) ...[
                          IconButton(tooltip: 'Remove ${value.label}', onPressed: () => _set(List.of(_levels)..removeAt(i)), icon: const Icon(Icons.close_rounded, size: 20)),
                          ReorderableDragStartListener(
                            index: i,
                            child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.drag_handle_rounded, semanticLabel: 'Drag to change the order')),
                          ),
                        ] else
                          const SizedBox(width: 14),
                      ],
                    ),
                    // Tapping turns this level around.
                    onTap: () => _set(List.of(_levels)..[i] = (value, !down)),
                  ),
                );
              },
            ),
            const SliverToBoxAdapter(child: Divider()),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text('Tap to sort by that alone, or + to add it as the next step.', style: theme.textTheme.bodySmall),
              ),
            ),
            SliverList.builder(
              itemCount: rest.length,
              itemBuilder: (context, i) {
                final v = rest[i];
                return ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 20, right: 8),
                  title: Text(v.label, style: theme.textTheme.titleMedium),
                  trailing: IconButton(tooltip: 'Then by ${v.label}', onPressed: () => _set([..._levels, (v, v.startsDescending)]), icon: const Icon(Icons.add_rounded)),
                  onTap: () {
                    _set([(v, v.startsDescending)]);
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
