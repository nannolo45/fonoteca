import 'models.dart';
import 'text.dart';

/// A folder with music somewhere inside it.
class Folder {
  Folder(this.name, this.source, this.path);
  final String name;

  /// The music place it belongs to.
  final int source;

  /// Folder names below the music place, joined by '/'. Empty at the top.
  final String path;
  final List<Folder> folders = [];

  /// Songs directly in this folder, in file name order.
  final List<Track> songs = [];

  /// Songs here and in all folders below.
  int total = 0;

  /// Everything inside, folder by folder.
  Iterable<Track> get all sync* {
    yield* songs;
    for (final f in folders) {
      yield* f.all;
    }
  }

  String get art {
    for (final t in songs) {
      if (t.cover.isNotEmpty) return t.cover;
    }
    for (final f in folders) {
      final a = f.art;
      if (a.isNotEmpty) return a;
    }
    return '';
  }

  /// This folder or one below it, or the closest one that still exists.
  Folder find(String wanted) {
    var at = this;
    for (final name in wanted.split('/')) {
      if (name.isEmpty) continue;
      final next = at.folders.where((f) => f.name == name).firstOrNull;
      if (next == null) break;
      at = next;
    }
    return at;
  }
}

final _slash = RegExp(r'[/\\]');

/// Folder names between a music place and a song.
List<String> foldersOf(Track t, SourceInfo s) {
  final parts = t.path.split(_slash).where((e) => e.isNotEmpty).toList()..removeLast();
  final root = s.root.split(_slash).where((e) => e.isNotEmpty).toList();
  var same = 0;
  while (same < root.length && same < parts.length && root[same] == parts[same]) {
    same++;
  }
  if (same == root.length) return parts.sublist(same);
  // The whole-device place also covers memory cards, at /storage/ABCD-1234.
  if (s.auto && parts.length >= 2 && parts.first == 'storage') return ['Memory card ${parts[1]}', ...parts.sublist(2)];
  return parts;
}

/// One tree per music place. [tracks] includes songs that other lists show
/// only once, so that every folder looks the way it does on disk.
List<Folder> buildFolders(Iterable<Track> tracks, List<SourceInfo> sources) {
  final byId = {for (final s in sources) s.id: s};
  final roots = {for (final s in sources) s.id: Folder(s.name, s.id, '')};
  final known = <String, Folder>{};
  Folder under(Folder root, List<String> names) {
    var at = root;
    for (final n in names) {
      final path = at.path.isEmpty ? n : '${at.path}/$n';
      at = known['${root.source}:$path'] ??= () {
        final f = Folder(n, root.source, path);
        at.folders.add(f);
        return f;
      }();
    }
    return at;
  }

  // Songs of one folder come together, so most need no walk down the tree.
  final direct = <String, Folder>{};
  for (final t in tracks) {
    final source = byId[t.sourceId];
    if (source == null) continue;
    (direct['${t.sourceId}:${t.folder}'] ??= under(roots[t.sourceId]!, foldersOf(t, source))).songs.add(t);
  }
  int finish(Folder f) {
    f.songs.sort((a, b) => compareNames(a.path, b.path));
    f.folders.sort((a, b) => compareNames(a.name, b.name));
    return f.total = f.songs.length + f.folders.fold(0, (n, c) => n + finish(c));
  }

  return [
    for (final r in roots.values)
      if (finish(r) > 0) r,
  ];
}
