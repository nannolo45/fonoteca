import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Database;

import '../library/models.dart';
import '../library/text.dart';
import '../sources/source.dart';
import '../tags/byte_source.dart';
import '../tags/tag_reader.dart';
import 'lrclib.dart';
import 'lyrics.dart';

/// Where lyrics came from, as stored in the database.
enum LyricsOrigin {
  /// Inside the song's own tags.
  tags,

  /// A .lrc or .txt file next to the song.
  file,
  online,

  /// Picked by hand, so it wins over everything else.
  chosen,
  instrumental,

  /// Nothing was found. Asked again after a while, as LRCLIB keeps growing.
  none,

  /// The user wants none for this song.
  hidden,
}

enum LyricsState { looking, found, instrumental, none, hidden, failed, off }

class SongLyrics {
  const SongLyrics(this.state, [this.origin, this.lyrics]);
  final LyricsState state;
  final LyricsOrigin? origin;
  final Lyrics? lyrics;
}

typedef _Found = ({LyricsOrigin origin, String text});

/// Finds lyrics and keeps them, so that a song looked up once has its lyrics
/// without a network too. The song's own lyrics come before online ones.
class LyricsBook extends ChangeNotifier {
  LyricsBook(this._db, {required this.isRemote, required this.storeFor, required this.auto, LrcLib? online}) : _online = online ?? LrcLib();

  final Database _db;
  final LrcLib _online;
  final bool Function(Track) isRemote;
  final Future<RemoteStore> Function(int sourceId) storeFor;

  /// Whether to look online without being asked.
  final bool Function() auto;

  final Map<String, SongLyrics> _seen = {};
  final Map<String, Future<SongLyrics>> _busy = {};
  bool _closed = false;

  static const _askAgain = Duration(days: 14);

  // ------------------------------------------------------------ Reading

  /// What is known right now, without starting anything.
  SongLyrics? known(Track t) => _seen[_version(t)];

  /// Changes with the file and with its names, so edits lead to a new look.
  static String _version(Track t) => '${t.id}:${t.modified}:${t.size}:${_keys(t).first}';

  /// The song's key, then those for lengths a little off: the same song in
  /// another format is often a second longer or shorter.
  static List<String> _keys(Track t) {
    final (:title, :artist) = LrcLib.namesOf(t);
    if (title.isEmpty || artist.isEmpty) return ['file:${t.sourceId}\n${t.path}'];
    final name = '${looseKey(artist)}\n${looseKey(title)}';
    final s = (t.durationMs / 1000).round();
    return [for (final d in const [0, 1, -1, 2, -2]) '$name\n${s + d}'];
  }

  ({LyricsOrigin origin, String text, DateTime at})? _saved(Track t) {
    for (final key in _keys(t)) {
      final rows = _db.select('SELECT origin, text, at FROM lyrics WHERE key = ?', [key]);
      if (rows.isEmpty) continue;
      final origin = LyricsOrigin.values.asNameMap()[rows.first['origin']];
      if (origin == null) continue;
      return (origin: origin, text: rows.first['text'] as String, at: DateTime.fromMillisecondsSinceEpoch(rows.first['at'] as int));
    }
    return null;
  }

  void _save(Track t, LyricsOrigin origin, [String text = '']) {
    if (_closed) return;
    final [key, ...near] = _keys(t);
    // Replaces what a copy of the song may have saved.
    for (final k in near) {
      _db.execute('DELETE FROM lyrics WHERE key = ?', [k]);
    }
    _db.execute('INSERT OR REPLACE INTO lyrics VALUES(?, ?, ?, ?)', [key, DateTime.now().millisecondsSinceEpoch, origin.name, text]);
  }

  static SongLyrics _open(LyricsOrigin origin, String text) {
    switch (origin) {
      case LyricsOrigin.instrumental:
        return const SongLyrics(LyricsState.instrumental, LyricsOrigin.instrumental);
      case LyricsOrigin.none:
        return const SongLyrics(LyricsState.none, LyricsOrigin.none);
      case LyricsOrigin.hidden:
        return const SongLyrics(LyricsState.hidden, LyricsOrigin.hidden);
      case LyricsOrigin.tags || LyricsOrigin.file || LyricsOrigin.online || LyricsOrigin.chosen:
        final lyrics = Lyrics.parse(text);
        return lyrics == null ? const SongLyrics(LyricsState.none, LyricsOrigin.none) : SongLyrics(LyricsState.found, origin, lyrics);
    }
  }

  void _show(String version, SongLyrics s) {
    if (_closed) return;
    // Plenty for a queue, and nothing next to the covers.
    if (_seen.length > 300) _seen.clear();
    _seen[version] = s;
    notifyListeners();
  }

  /// Finds the lyrics of [t]. [ask] looks online even when that is off, and
  /// even when nothing was found there lately.
  Future<SongLyrics> find(Track t, {bool ask = false}) {
    final version = _version(t);
    final seen = _seen[version];
    if (seen != null && seen.state != LyricsState.failed && seen.state != LyricsState.looking) {
      final settled = seen.state != LyricsState.off && seen.state != LyricsState.none;
      if (settled || (!ask && !(seen.state == LyricsState.off && auto()))) return Future.value(seen);
    }
    return _busy[version] ??= () async {
      _show(version, const SongLyrics(LyricsState.looking));
      SongLyrics result;
      try {
        result = await _look(t, ask);
      } on Object catch (e) {
        debugPrint('No lyrics for ${t.title}: $e');
        result = const SongLyrics(LyricsState.failed);
      }
      unawaited(_busy.remove(version));
      _show(version, result);
      return result;
    }();
  }

  Future<SongLyrics> _look(Track t, bool ask) async {
    final saved = _saved(t);
    if (saved != null && (saved.origin == LyricsOrigin.chosen || saved.origin == LyricsOrigin.hidden)) return _open(saved.origin, saved.text);
    // Files on this device are read each time, which takes a moment and picks
    // up changes. Those on a NAS are read once and then remembered.
    final remote = isRemote(t);
    final fresh = saved != null && (saved.origin != LyricsOrigin.none || (!ask && DateTime.now().difference(saved.at) < _askAgain));
    if (remote && fresh) return _open(saved.origin, saved.text);
    Object? problem;
    try {
      final own = await _fromFiles(t, remote);
      if (own != null) {
        if (remote) _save(t, own.origin, own.text);
        return _open(own.origin, own.text);
      }
    } on Object catch (e) {
      problem = e;
    }
    if (fresh) return _open(saved.origin, saved.text);
    if (!ask && !auto()) return const SongLyrics(LyricsState.off);
    final match = await _online.match(t);
    if (match == null) {
      // The NAS may hold lyrics that could not be read just now.
      if (problem == null) _save(t, LyricsOrigin.none);
      return const SongLyrics(LyricsState.none, LyricsOrigin.none);
    }
    final origin = match.hasWords ? LyricsOrigin.online : LyricsOrigin.instrumental;
    final text = match.textFor((t.durationMs / 1000).round());
    _save(t, origin, text);
    return _open(origin, text);
  }

  // ------------------------------------------------------------ The song's own lyrics

  Future<_Found?> _fromFiles(Track t, bool remote) async {
    final kept = t.offline.isNotEmpty && File(t.offline).existsSync() ? t.offline : null;
    if (!remote) return _readLocal(t.path, beside: true);
    final inside = kept != null ? await _readLocal(kept, beside: false) : null;
    if (inside != null && Lyrics.parse(inside.text)!.timed) return inside;
    try {
      return await _readRemote(t, tags: kept == null) ?? inside;
    } on Object {
      if (inside != null) return inside;
      rethrow;
    }
  }

  static const _maxFile = 512 * 1024;

  static Future<_Found?> _readLocal(String path, {required bool beside}) => Isolate.run(() async {
    final texts = <_Found>[];
    if (beside) {
      final stem = p.withoutExtension(path);
      for (final ext in const ['.lrc', '.LRC', '.txt', '.TXT']) {
        try {
          final f = File('$stem$ext');
          if (f.existsSync() && f.lengthSync() <= _maxFile) texts.add((origin: LyricsOrigin.file, text: decodeLyricsFile(f.readAsBytesSync())));
        } on FileSystemException {
          // Android shows apps only audio files unless they may see all.
        }
      }
    }
    LocalFileSource? src;
    try {
      src = LocalFileSource(path);
      final text = (await readTags(src, path, lyrics: true)).lyrics;
      if (text != null) texts.add((origin: LyricsOrigin.tags, text: text));
    } finally {
      src?.close();
    }
    return _pick(texts);
  });

  Future<_Found?> _readRemote(Track t, {required bool tags}) async {
    final store = await storeFor(t.sourceId);
    final texts = <_Found>[];
    final stem = p.posix.withoutExtension(t.path).toLowerCase();
    final beside = (await store.list(t.folder))
        .where((e) => !e.isDirectory && e.size > 0 && e.size <= _maxFile)
        .where((e) => const {'.lrc', '.txt'}.contains(p.posix.extension(e.path).toLowerCase()) && p.posix.withoutExtension(e.path).toLowerCase() == stem)
        .toList()
      ..sort((a, b) => p.posix.extension(a.path).toLowerCase().compareTo(p.posix.extension(b.path).toLowerCase()));
    for (final e in beside) {
      final Uint8List bytes = await store.read(e.path, 0, e.size);
      texts.add((origin: LyricsOrigin.file, text: decodeLyricsFile(bytes)));
    }
    if (tags && !texts.any((f) => Lyrics.parse(f.text)?.timed ?? false)) {
      final src = RangeSource(t.size, (o, n) => store.read(t.path, o, n));
      final text = (await readTags(src, t.fileName, window: 128 * 1024, lyrics: true)).lyrics;
      if (text != null) texts.add((origin: LyricsOrigin.tags, text: text));
    }
    return _pick(texts);
  }

  /// The first one with times, or else the first one with words.
  static _Found? _pick(List<_Found> texts) {
    _Found? plain;
    for (final f in texts) {
      final lyrics = Lyrics.parse(f.text);
      if (lyrics == null) continue;
      if (lyrics.timed) return f;
      plain ??= f;
    }
    return plain;
  }

  // ------------------------------------------------------------ By hand

  Future<List<OnlineLyrics>> search(String words) => _online.search(words: words);

  void choose(Track t, OnlineLyrics l) {
    final text = l.textFor((t.durationMs / 1000).round());
    _save(t, LyricsOrigin.chosen, text);
    _show(_version(t), _open(LyricsOrigin.chosen, text));
  }

  void hide(Track t) {
    _save(t, LyricsOrigin.hidden);
    _show(_version(t), _open(LyricsOrigin.hidden, ''));
  }

  /// Forgets what was chosen or hidden and starts over.
  Future<SongLyrics> reset(Track t) {
    for (final k in _keys(t)) {
      _db.execute('DELETE FROM lyrics WHERE key = ?', [k]);
    }
    _seen.remove(_version(t));
    return find(t, ask: true);
  }

  // ------------------------------------------------------------ The whole library

  /// Songs done and in total while [gather] runs.
  final ValueNotifier<({int done, int total})?> gathering = ValueNotifier(null);
  bool _stop = false;
  void stopGathering() => _stop = true;

  /// Finds lyrics for all [tracks] that have none yet, one at a time. Returns
  /// how many have lyrics now, and whether it ended early for want of a network.
  Future<({int found, bool failed})> gather(List<Track> tracks) async {
    if (gathering.value != null) return (found: 0, failed: false);
    _stop = false;
    var found = 0;
    var failures = 0;
    gathering.value = (done: 0, total: tracks.length);
    try {
      for (final (i, t) in tracks.indexed) {
        if (_stop || _closed) break;
        gathering.value = (done: i, total: tracks.length);
        final saved = _saved(t);
        if (saved != null && saved.origin != LyricsOrigin.none) {
          if (saved.text.isNotEmpty) found++;
          continue;
        }
        final s = await find(t, ask: saved == null || DateTime.now().difference(saved.at) >= _askAgain);
        if (s.state == LyricsState.found) found++;
        if (s.state != LyricsState.failed) {
          failures = 0;
        } else if (++failures == 3) {
          return (found: found, failed: true);
        }
      }
      return (found: found, failed: false);
    } finally {
      if (!_closed) gathering.value = null;
    }
  }

  void close() {
    _closed = true;
    _stop = true;
    _online.close();
  }
}
