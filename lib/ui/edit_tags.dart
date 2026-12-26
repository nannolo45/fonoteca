import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import 'common.dart';

void openTagEditor(BuildContext context, List<Track> tracks) {
  Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => TagEditor(tracks)));
}

/// Edits one song or many. With many, only the fields you touch change.
class TagEditor extends StatefulWidget {
  const TagEditor(this.tracks, {super.key});
  final List<Track> tracks;

  @override
  State<TagEditor> createState() => _TagEditorState();
}

class _TagEditorState extends State<TagEditor> {
  late final Map<String, TextEditingController> _fields;
  final Map<String, String> _initial = {};
  final Set<String> _mixed = {};
  Uint8List? _cover;

  static const _labels = {
    'title': 'Title',
    'artist': 'Artist',
    'album': 'Album',
    'album_artist': 'Album artist',
    'genre': 'Genre',
    'composer': 'Composer',
    'year': 'Year',
    'track': 'Track',
    'disc': 'Disc',
  };

  static String _read(Track t, String field) {
    String n(int v) => v == 0 ? '' : '$v';
    return switch (field) {
      'title' => t.titleMissing ? '' : t.title,
      'artist' => t.artist,
      'album' => t.album,
      'album_artist' => t.albumArtist,
      'genre' => t.genre,
      'composer' => t.composer,
      'year' => n(t.year),
      'track' => n(t.track),
      _ => n(t.disc),
    };
  }

  bool get _single => widget.tracks.length == 1;

  @override
  void initState() {
    super.initState();
    _fields = {
      for (final f in _labels.keys)
        if (_single || (f != 'title' && f != 'track')) f: TextEditingController(),
    };
    _fields.forEach((f, c) {
      final values = {for (final t in widget.tracks) _read(t, f)};
      if (values.length > 1) _mixed.add(f);
      _initial[f] = c.text = values.length == 1 ? values.first : '';
    });
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickCover() async {
    final bytes = await (await FilePicker.pickFile(type: FileType.image))?.readAsBytes();
    if (bytes != null && mounted) setState(() => _cover = bytes);
  }

  Future<void> _save() async {
    final changes = <({int trackId, String field, Object value})>[];
    _fields.forEach((f, c) {
      final v = c.text.trim();
      if (v == _initial[f]) return;
      final Object value = const {'year', 'track', 'disc'}.contains(f) ? int.tryParse(v) ?? 0 : v;
      for (final t in widget.tracks) {
        changes.add((trackId: t.id, field: f, value: value));
      }
    });
    Navigator.pop(context);
    final label = _single ? 'Edited ${widget.tracks.first.title}' : 'Edited ${count(widget.tracks.length, 'song')}';
    await store.applyChanges(label, changes);
    if (_cover != null) await store.setCover(widget.tracks, _cover!);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget field(String f) {
      final number = const {'year', 'track', 'disc'}.contains(f);
      return TextField(
        controller: _fields[f],
        keyboardType: number ? TextInputType.number : TextInputType.text,
        inputFormatters: [if (number) FilteringTextInputFormatter.digitsOnly, if (number) LengthLimitingTextInputFormatter(4)],
        textCapitalization: number ? TextCapitalization.none : TextCapitalization.words,
        decoration: InputDecoration(labelText: _labels[f], hintText: _mixed.contains(f) ? 'Different values, type to replace all' : null, floatingLabelBehavior: _mixed.contains(f) ? FloatingLabelBehavior.always : null),
      );
    }

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded), tooltip: 'Close'),
        title: Text(_single ? 'Edit tags' : 'Edit ${count(widget.tracks.length, 'song')}'),
        actions: [Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: _save, child: const Text('Save')))],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Row(
                children: [
                  if (_cover != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(_cover!, width: 110, height: 110, fit: BoxFit.cover, cacheWidth: 320),
                    )
                  else
                    Cover(widget.tracks.first.cover, size: 110, radius: 8),
                  const SizedBox(width: 16),
                  OutlinedButton.icon(onPressed: _pickCover, icon: const Icon(Icons.image_outlined), label: const Text('Choose cover')),
                ],
              ),
              const SizedBox(height: 20),
              for (final f in _fields.keys.where((f) => !const {'year', 'track', 'disc'}.contains(f))) ...[field(f), const SizedBox(height: 12)],
              Row(
                children: [
                  for (final (i, f) in ['year', 'track', 'disc'].where(_fields.containsKey).indexed) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(child: field(f)),
                  ],
                ],
              ),
              const SizedBox(height: 16),
              Text(
                store.writeFiles
                    ? 'Changes are also written into the files. You can undo them in Clean up.'
                    : 'Changes stay in this app; your files are not touched. You can undo them in Clean up, or turn on writing to files in Settings.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
