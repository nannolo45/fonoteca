import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../sources/source.dart';
import 'byte_source.dart';
import 'tag_reader.dart';
import 'tag_writer.dart';
import 'tags.dart';

class FileUpdate {
  const FileUpdate(this.path, this.size, this.login, this.values, this.artDir);
  final String path;
  final int size;

  /// Null for a file on this device.
  final RemoteLogin? login;
  final Map<String, Object> values;
  final String artDir;

  TagEdit edit() {
    String? text(String k) => values[k] as String?;
    final art = text('art');
    return TagEdit(
      title: text('title'),
      artist: text('artist'),
      album: text('album'),
      albumArtist: text('album_artist'),
      genre: text('genre'),
      composer: text('composer'),
      year: values['year'] as int?,
      track: values['track'] as int?,
      disc: values['disc'] as int?,
      cover: art == null || art.isEmpty ? null : File('$artDir/$art').readAsBytesSync(),
    );
  }
}

/// Writes tags into the files themselves. Each file is rebuilt next to the
/// original, checked, and only then swapped in. Returns path to error.
Future<Map<String, String>> updateFiles(List<FileUpdate> updates) => Isolate.run(() async {
  final errors = <String, String>{};
  final stores = <int, RemoteStore>{};
  try {
    for (final u in updates) {
      try {
        if (u.login case final login?) {
          final store = stores[login.source.id] ??= await RemoteStore.open(login);
          await _updateRemote(store, u);
        } else {
          await updateLocalFile(u.path, u.edit());
        }
      } on UnsupportedTagWrite catch (e) {
        errors[u.path] = e.reason;
      } on FileSystemException catch (e) {
        errors[u.path] = u.login == null ? 'This file cannot be changed (${e.osError?.message ?? e.message}).' : friendlyNetworkError(e);
      } on Object catch (e) {
        errors[u.path] = u.login == null ? '$e' : friendlyNetworkError(e);
      }
    }
  } finally {
    for (final s in stores.values) {
      await s.close();
    }
  }
  return errors;
});

Future<void> updateLocalFile(String path, TagEdit edit) async {
  final src = LocalFileSource(path);
  final temp = File('$path.fonoteca-tmp');
  try {
    final plan = await planTagWrite(src, edit);
    final before = await readTags(src, path);
    final out = temp.openSync(mode: FileMode.writeOnly);
    try {
      for (final segment in plan) {
        switch (segment) {
          case NewBytes(:final bytes):
            out.writeFromSync(bytes);
          case CopyRange(:final start, :final end):
            for (var at = start; at < end;) {
              final chunk = src.read(at, end - at < 1 << 20 ? end - at : 1 << 20);
              if (chunk.isEmpty) throw const FileSystemException('The file changed while it was being read');
              out.writeFromSync(chunk);
              at += chunk.length;
            }
        }
      }
      out.flushSync();
    } finally {
      out.closeSync();
    }
    await _verify(LocalFileSource(temp.path), path, before, edit, plan);
    src.close();
    temp.renameSync(path);
  } on Object {
    if (temp.existsSync()) temp.deleteSync();
    rethrow;
  }
}

Future<void> _verify(LocalFileSource s, String path, Tags before, TagEdit edit, List<Segment> plan) async {
  try {
    final size = plan.fold(0, (a, p) => a + p.length);
    final after = await readTags(s, path);
    final same =
        s.length == size &&
        after.codec == before.codec &&
        (after.durationMs - before.durationMs).abs() < 250 &&
        (edit.title == null || (after.title ?? '') == edit.title!.trim());
    if (!same) throw const FileSystemException('The rewritten file did not pass the check; the original was kept');
  } finally {
    s.close();
  }
}

Future<void> _updateRemote(RemoteStore store, FileUpdate u) async {
  final src = RangeSource(u.size, (o, n) => store.read(u.path, o, n));
  final plan = await planTagWrite(src, u.edit());
  Stream<Uint8List> data() async* {
    for (final segment in plan) {
      switch (segment) {
        case NewBytes(:final bytes):
          for (var at = 0; at < bytes.length; at += 256 * 1024) {
            yield Uint8List.sublistView(bytes, at, at + 256 * 1024 > bytes.length ? bytes.length : at + 256 * 1024);
          }
        case CopyRange(:final start, :final end):
          for (var at = start; at < end;) {
            final chunk = await store.read(u.path, at, end - at < 256 * 1024 ? end - at : 256 * 1024);
            if (chunk.isEmpty) throw const FileSystemException('The file changed while it was being read');
            yield chunk;
            at += chunk.length;
          }
      }
    }
  }

  await store.replace(u.path, data(), plan.fold(0, (a, p) => a + p.length));
}
