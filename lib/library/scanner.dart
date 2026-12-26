import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../sources/shared_folder.dart';
import '../sources/source.dart';
import '../tags/byte_source.dart';
import '../tags/tag_reader.dart';
import '../tags/tags.dart';
import 'database.dart';
import 'models.dart';

const audioExtensions = {
  'mp3', 'mp2', 'mpga', 'flac', 'm4a', 'm4b', 'mp4', 'aac', 'ogg', 'oga', 'opus', 'wav', 'wave', //
  'aif', 'aiff', 'aifc', 'wma', 'ape', 'wv', 'mpc', 'dsf', 'dff', 'tta', 'mka', 'ac3', 'dts', 'spx',
};

class ScanRequest {
  const ScanRequest(this.dbPath, this.artDir, this.logins, {this.full = false});
  final String dbPath;
  final String artDir;
  final List<RemoteLogin> logins;

  /// Re-read files even when size and date did not change.
  final bool full;
}

class ScanProgress {
  const ScanProgress(this.source, this.done, this.total);
  final String source;
  final int done;
  final int total;
}

class ScanResult {
  int added = 0;
  int updated = 0;
  int removed = 0;

  /// Source name to the reason it could not be read.
  final Map<String, String> failed = {};
  bool get changed => added + updated + removed > 0;
}

/// Runs a scan off the UI isolate. [onProgress] fires a few times a second.
Future<ScanResult> scanLibrary(ScanRequest request, void Function(ScanProgress) onProgress) async {
  final port = ReceivePort();
  final sub = port.listen((m) => onProgress(m as ScanProgress));
  try {
    final send = port.sendPort;
    return await _spawnScan(request, send);
  } finally {
    await sub.cancel();
    port.close();
  }
}

// Separate so the isolate closure captures only sendable values.
Future<ScanResult> _spawnScan(ScanRequest r, SendPort p) => Isolate.run(() => runScan(r, p.send));

class _File {
  _File(this.path, this.size, this.modified);
  final String path;
  final int size;
  final int modified;
  String get dir {
    final i = path.lastIndexOf(RegExp(r'[/\\]'));
    return i < 0 ? '' : path.substring(0, i);
  }

  String get name => path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);
}

class _Listing {
  final List<_File> files = [];
  final Map<String, String> covers = {};

  /// Directories that could not be read; their tracks must not be dropped.
  final List<String> unreadable = [];
}

class _Parsed {
  _Parsed(this.file, this.tags, this.art);
  final _File file;
  final Tags tags;
  final String art;
}

Future<ScanResult> runScan(ScanRequest request, void Function(ScanProgress) report) async {
  final result = ScanResult();
  final db = openDatabase(request.dbPath);
  try {
    Directory(request.artDir).createSync(recursive: true);
    for (final source in readSources(db)) {
      RemoteStore? store;
      try {
        report(ScanProgress(source.name, 0, 0));
        final _Listing listing;
        if (source.remote) {
          final login = request.logins.firstWhere((l) => l.source.id == source.id, orElse: () => RemoteLogin(source, ''));
          store = await RemoteStore.open(login);
          listing = await _listRemote(store, source.root);
        } else {
          listing = _listLocal(source);
        }
        await _syncSource(db, request, source, store, listing, result, report);
      } on Object catch (e) {
        result.failed[source.name] = source.remote ? friendlyNetworkError(e) : _localError(source, e);
      } finally {
        try {
          await store?.close();
        } on Object {
          // The connection was already gone.
        }
      }
    }
  } finally {
    db.close();
  }
  return result;
}

String _localError(SourceInfo s, Object e) =>
    e is FileSystemException ? 'The folder ${s.root} cannot be opened right now.' : '$e';

bool _isAudio(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 && audioExtensions.contains(name.substring(dot + 1).toLowerCase());
}

final _coverName = RegExp(r'^(cover|folder|front|album|albumart)\.(jpe?g|png|webp)$', caseSensitive: false);
const _skippedDirs = {'@eadir', '#recycle', r'$recycle.bin', 'system volume information', 'lost+found'};
const _skippedOnPhone = {'android', 'ringtones', 'notifications', 'alarms', 'recordings', 'call recordings', 'dcim', 'pictures'};

bool _skipDir(String name) => name.startsWith('.') || _skippedDirs.contains(name.toLowerCase());

_Listing _listLocal(SourceInfo source) {
  final out = _Listing();
  final roots = [source.root];
  if (source.auto && Platform.isAndroid) {
    // SD cards appear next to the shared storage as /storage/ABCD-1234.
    try {
      for (final e in Directory('/storage').listSync()) {
        if (RegExp(r'/[0-9A-F]{4}-[0-9A-F]{4}$').hasMatch(e.path)) roots.add(e.path);
      }
    } on FileSystemException {
      // Not listable on every device.
    }
  }
  for (final root in roots) {
    final pending = <String>[root];
    while (pending.isNotEmpty) {
      final dir = pending.removeLast();
      final List<FileSystemEntity> entries;
      try {
        entries = Directory(dir).listSync(followLinks: false);
      } on FileSystemException {
        if (dir == source.root) rethrow;
        out.unreadable.add(dir);
        continue;
      }
      if (dir != root && entries.any((e) => e.path.endsWith('.nomedia'))) continue;
      for (final e in entries) {
        final name = e.path.substring(e.path.lastIndexOf(Platform.pathSeparator) + 1);
        final stat = e is Link ? FileStat.statSync(e.path) : null;
        if (e is Directory || stat?.type == FileSystemEntityType.directory) {
          if (stat != null) continue; // linked folders can loop
          if (_skipDir(name)) continue;
          if (source.auto && dir == root && _skippedOnPhone.contains(name.toLowerCase())) continue;
          pending.add(e.path);
        } else if (_isAudio(name)) {
          final s = stat ?? FileStat.statSync(e.path);
          if (s.type == FileSystemEntityType.file && s.size > 0) {
            out.files.add(_File(e.path, s.size, s.modified.millisecondsSinceEpoch ~/ 1000));
          }
        } else if (_coverName.hasMatch(name)) {
          out.covers[dir] = e.path;
        }
      }
    }
  }
  return out;
}

Future<_Listing> _listRemote(RemoteStore store, String root) async {
  final out = _Listing();
  var level = [root];
  while (level.isNotEmpty) {
    final next = <String>[];
    // Directories are listed a few at a time to hide network latency.
    await _pooled(level, 6, (dir) async {
      final List<RemoteEntry> entries;
      try {
        entries = await store.list(dir);
      } on Object {
        if (dir == root) rethrow;
        out.unreadable.add(dir);
        return;
      }
      // Apps that lost their connection may answer with nothing at all.
      if (entries.isEmpty && store is SharedFolderStore) out.unreadable.add(dir);
      for (final e in entries) {
        if (e.isDirectory) {
          if (!_skipDir(e.name)) next.add(e.path);
        } else if (_isAudio(e.name)) {
          if (e.size > 0) out.files.add(_File(e.path, e.size, e.modified));
        } else if (_coverName.hasMatch(e.name)) {
          out.covers[dir] = e.path;
        }
      }
    });
    level = next;
  }
  return out;
}

Future<void> _pooled<T>(List<T> items, int width, Future<void> Function(T) work) async {
  var next = 0;
  Future<void> lane() async {
    while (next < items.length) {
      await work(items[next++]);
    }
  }

  await Future.wait([for (var i = 0; i < width && i < items.length; i++) lane()]);
}

Future<void> _syncSource(
  Database db,
  ScanRequest request,
  SourceInfo source,
  RemoteStore? store,
  _Listing listing,
  ScanResult result,
  void Function(ScanProgress) report,
) async {
  final known = <String, ({int id, int size, int mtime})>{
    for (final r in db.select('SELECT id, path, size, mtime FROM tracks WHERE source_id = ?', [source.id]))
      r['path'] as String: (id: r['id'] as int, size: r['size'] as int, mtime: r['mtime'] as int),
  };
  if (listing.files.isEmpty && known.isNotEmpty) {
    // An empty mount point looks exactly like this. Keep the library.
    throw FileSystemException('No music found in ${source.name}. It may be disconnected.');
  }
  final changed = <_File>[];
  for (final f in listing.files) {
    final k = known.remove(f.path);
    if (request.full || k == null || k.size != f.size || k.mtime != f.modified) changed.add(f);
  }
  changed.sort((a, b) => a.path.compareTo(b.path));

  // What is left in [known] is gone from disk, unless its folder was
  // unreadable. A moved file keeps its play count, playlists and fixes.
  known.removeWhere((path, _) => listing.unreadable.any((d) => path.startsWith('$d/') || path.startsWith('$d\\')));
  final gone = <String, List<int>>{};
  known.forEach((path, k) => gone.putIfAbsent('${k.size}:${_File(path, 0, 0).name}', () => []).add(k.id));
  if (gone.isNotEmpty) {
    db.execute('BEGIN IMMEDIATE');
    for (final f in changed) {
      final ids = gone['${f.size}:${f.name}'];
      if (ids == null || ids.length != 1) continue;
      final id = ids.removeLast();
      db.execute('UPDATE OR IGNORE tracks SET path = ? WHERE id = ?', [f.path, id]);
    }
    for (final id in gone.values.expand((e) => e)) {
      db.execute('DELETE FROM tracks WHERE id = ?', [id]);
      result.removed++;
    }
    db.execute('COMMIT');
  }
  if (changed.isEmpty) return;

  final folderArt = <String, String>{};
  var done = 0;
  var lastReport = DateTime.now();
  void save(List<_Parsed> batch) {
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final p in batch) {
        final art = p.art.isNotEmpty ? p.art : folderArt[p.file.dir] ?? '';
        if (_upsert(db, source, p, art)) {
          result.added++;
        } else {
          result.updated++;
        }
      }
      db.execute('COMMIT');
    } on Object {
      db.execute('ROLLBACK');
      rethrow;
    }
    done += batch.length;
    final now = DateTime.now();
    if (done == changed.length || now.difference(lastReport).inMilliseconds > 200) {
      lastReport = now;
      report(ScanProgress(source.name, done, changed.length));
    }
  }

  final artDir = request.artDir;
  for (final dir in {for (final f in changed) f.dir}) {
    final cover = listing.covers[dir];
    if (cover == null || store != null) continue;
    try {
      folderArt[dir] = saveArt(artDir, File(cover).readAsBytesSync());
    } on FileSystemException {
      // Android hides images from apps without photo access.
    }
  }
  if (store != null) {
    await _pooled({for (final f in changed) f.dir}.toList(), 4, (dir) async {
      final cover = listing.covers[dir];
      if (cover == null) return;
      try {
        folderArt[dir] = saveArt(artDir, await store.read(cover, 0, await store.size(cover)));
      } on Object {
        // The embedded cover or an online one will do.
      }
    });
    final batch = <_Parsed>[];
    final artSeen = <String, String>{};
    await _pooled(changed, 8, (f) async {
      final src = RangeSource(f.size, (o, n) => store.read(f.path, o, n));
      batch.add(await _parse(f, src, artDir, artSeen, 128 * 1024, skipArt: folderArt.containsKey(f.dir)));
      if (batch.length >= 40) {
        final full = List.of(batch);
        batch.clear();
        save(full);
      }
    });
    if (batch.isNotEmpty) save(batch);
    return;
  }

  // Local files: parse in a few isolates, write from this one.
  final chunks = <List<_File>>[
    for (var i = 0; i < changed.length; i += 100)
      changed.sublist(i, i + 100 > changed.length ? changed.length : i + 100),
  ];
  final width = (Platform.numberOfProcessors ~/ 2).clamp(1, 4);
  await _pooled(chunks, width, (chunk) async => save(await _parseInIsolate(chunk, artDir)));
}

Future<List<_Parsed>> _parseInIsolate(List<_File> chunk, String artDir) => Isolate.run(() async {
  final artSeen = <String, String>{};
  final out = <_Parsed>[];
  for (final f in chunk) {
    LocalFileSource? src;
    try {
      src = LocalFileSource(f.path);
      out.add(await _parse(f, src, artDir, artSeen, 64 * 1024));
    } on FileSystemException {
      out.add(_Parsed(f, Tags(), ''));
    } finally {
      src?.close();
    }
  }
  return out;
});

Future<_Parsed> _parse(
  _File f,
  ByteSource raw,
  String artDir,
  Map<String, String> artSeen,
  int window, {
  bool skipArt = false,
}) async {
  final src = BufferedSource(raw, window: window);
  final tags = await readTags(src, f.name, window: window);
  var art = '';
  final ref = tags.art;
  if (ref != null && !skipArt) {
    // Tracks of one album nearly always embed the same picture. Same folder,
    // album and byte count means it was already read.
    final key = '${f.dir}\n${tags.album}\n${ref.length}';
    art = artSeen[key] ?? '';
    if (art.isEmpty) {
      try {
        final bytes = await loadArt(src, ref);
        if (bytes != null) artSeen[key] = art = saveArt(artDir, bytes);
      } on Object {
        // Damaged picture: carry on without one.
      }
    }
  }
  return _Parsed(f, tags, art);
}

/// Stores a cover once per distinct picture and returns its name.
String saveArt(String artDir, Uint8List bytes) {
  if (!looksLikeImage(bytes)) return '';
  final name = md5.convert(bytes).toString();
  final file = File('$artDir/$name');
  if (!file.existsSync()) {
    final tmp = File('$artDir/$name.$pid.${bytes.hashCode}.tmp')..writeAsBytesSync(bytes);
    tmp.renameSync(file.path);
  }
  return name;
}

bool looksLikeImage(Uint8List b) =>
    b.length > 64 &&
    ((b[0] == 0xff && b[1] == 0xd8) || // JPEG
        (b[0] == 0x89 && b[1] == 0x50) || // PNG
        (b[0] == 0x47 && b[1] == 0x49) || // GIF
        (b[0] == 0x42 && b[1] == 0x4d) || // BMP
        (b[0] == 0x52 && b[1] == 0x49 && b[8] == 0x57)); // WebP

/// Returns true when the track is new.
bool _upsert(Database db, SourceInfo source, _Parsed p, String art) {
  final t = p.tags;
  final values = <String, Object>{
    'title': t.title ?? '',
    'artist': t.artist ?? '',
    'album': t.album ?? '',
    'album_artist': t.albumArtist ?? '',
    'genre': t.genre ?? '',
    'composer': t.composer ?? '',
    'year': t.year ?? 0,
    'track': t.track ?? 0,
    'disc': t.disc ?? 0,
    'art': art,
  };
  final raw = encodeRaw(values);
  final existing = db.select('SELECT id FROM tracks WHERE source_id = ? AND path = ?', [source.id, p.file.path]);
  final facts = <Object>[
    p.file.size, p.file.modified, t.compilation ? 1 : 0, t.durationMs, t.bitrate, t.sampleRate, t.bitDepth, //
    t.codec, t.lossless ? 1 : 0, raw,
  ];
  if (existing.isEmpty) {
    db.execute(
      'INSERT INTO tracks(size, mtime, compilation, duration, bitrate, sample_rate, bit_depth, codec, lossless, raw, '
      'source_id, path, added, ${values.keys.join(', ')}) VALUES(${List.filled(13 + values.length, '?').join(', ')})',
      [
        ...facts, source.id, p.file.path, //
        // Files copied years ago should not all count as "recently added".
        p.file.modified > 0 ? p.file.modified : DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ...values.values,
      ],
    );
    return true;
  }
  final id = existing.first['id'] as int;
  for (final o in db.select('SELECT field, value FROM overrides WHERE track_id = ?', [id])) {
    final field = o['field'] as String;
    if (values[field] == o['value']) {
      // The file itself now says so: the override did its job.
      db.execute('DELETE FROM overrides WHERE track_id = ? AND field = ?', [id, field]);
    }
    values[field] = o['value'] as Object;
  }
  db.execute(
    'UPDATE tracks SET size = ?, mtime = ?, compilation = ?, duration = ?, bitrate = ?, sample_rate = ?, '
    'bit_depth = ?, codec = ?, lossless = ?, raw = ?, ${values.keys.map((k) => '$k = ?').join(', ')} WHERE id = ?',
    [...facts, ...values.values, id],
  );
  return false;
}
