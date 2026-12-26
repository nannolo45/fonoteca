import 'package:flutter/services.dart';

import '../library/models.dart';
import 'source.dart';

/// A folder that another Android app shares through the system's folder
/// picker, such as a NAS opened in a file manager. The Android side is in
/// SharedFolders.kt.
///
/// Such folders know their files by ids that only the other app understands,
/// so paths here are made of names and turned into ids by listing.
class SharedFolderStore implements RemoteStore {
  SharedFolderStore._(this._tree, this._ids);

  static const _channel = MethodChannel('fonoteca/shared_folders');

  final String _tree;

  /// Path to id, for everything listed so far. The root has an empty path.
  final Map<String, String> _ids;
  final Map<String, Future<List<RemoteEntry>>> _listing = {};

  /// Keeps access to a folder that was just picked and returns the source for it.
  static Future<SourceInfo> keep(Uri tree) async {
    final root = await _call<Map<Object?, Object?>>('root', {'tree': '$tree'});
    return SourceInfo(id: 0, kind: SourceKind.shared, name: root['name'] as String? ?? 'Shared folder', root: '', host: '$tree', share: root['id']! as String);
  }

  static Future<SharedFolderStore> connect(RemoteLogin login) async {
    if (RootIsolateToken.instance == null && login.isolate != null) {
      BackgroundIsolateBinaryMessenger.ensureInitialized(login.isolate!);
    }
    return SharedFolderStore._(login.source.host, {'': login.source.share});
  }

  static Future<T> _call<T extends Object>(String method, Map<String, Object> arguments) async {
    try {
      return (await _channel.invokeMethod<T>(method, arguments))!;
    } on PlatformException catch (e) {
      throw SourceProblem(switch (e.code) {
        'denied' => 'Android no longer allows access to this folder. Remove it here and add it again.',
        'missing' => 'That folder or file is no longer there, or the app that shares it cannot reach it.',
        _ => 'The app that shares this folder did not answer. Open it and check that it reaches your files.',
      });
    } on MissingPluginException {
      throw const SourceProblem('Folders of other apps only work on Android.');
    }
  }

  @override
  Future<List<RemoteEntry>> list(String directory) => _listing[directory] ??= () async {
    try {
      final rows = await _call<List<Object?>>('list', {'tree': _tree, 'id': await _idOf(directory)});
      final out = <RemoteEntry>[];
      for (final row in rows.cast<List<Object?>>()) {
        final [id as String, name as String, folder as bool, size as int, modified as int] = row;
        // A slash would look like a folder.
        final path = '${directory.isEmpty ? '' : '$directory/'}${name.replaceAll('/', '_')}';
        // Two files may share a name here; only the first can be told apart.
        if (_ids.containsKey(path) && _ids[path] != id && out.any((e) => e.path == path)) continue;
        _ids[path] = id;
        out.add(RemoteEntry(path, folder, size, modified ~/ 1000));
      }
      return out;
    } finally {
      _listing.remove(directory)?.ignore();
    }
  }();

  Future<String> _idOf(String path) async {
    if (_ids[path] case final id?) return id;
    final slash = path.lastIndexOf('/');
    await list(slash < 0 ? '' : path.substring(0, slash));
    return _ids[path] ?? (throw const SourceProblem('That file is no longer there.'));
  }

  @override
  Future<int> size(String path) async {
    final slash = path.lastIndexOf('/');
    final entries = await list(slash < 0 ? '' : path.substring(0, slash));
    return entries.firstWhere((e) => e.path == path, orElse: () => throw const SourceProblem('That file is no longer there.')).size;
  }

  @override
  Future<Uint8List> read(String path, int offset, int length) async =>
      _call('read', {'tree': _tree, 'id': await _idOf(path), 'offset': offset, 'length': length});

  /// Other apps offer no way to swap a file in one step, and a connection that
  /// drops halfway would destroy it.
  @override
  Future<void> replace(String path, Stream<Uint8List> data, int length) =>
      throw const SourceProblem('Files in folders shared by another app are never changed.');

  @override
  Future<void> close() async {}
}
