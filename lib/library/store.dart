import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import '../lyrics/lrclib.dart';
import '../lyrics/lyrics_book.dart';
import '../meta/cleaner.dart';
import '../meta/musicbrainz.dart';
import '../player/equalizer.dart';
import '../player/player.dart';
import '../sources/source.dart';
import '../sources/stream_server.dart';
import '../tags/file_update.dart';
import '../tags/tag_writer.dart';
import 'database.dart';
import 'models.dart';
import 'passwords.dart';
import 'scanner.dart';
import 'snapshot.dart';

/// What the background workers are doing, for the thin status line.
class Activity {
  const Activity(this.label, [this.done = 0, this.total = 0]);
  final String label;
  final int done;
  final int total;
}

class HistoryBatch {
  const HistoryBatch(this.id, this.label, this.at, this.tracks, this.changes);
  final int id;
  final String label;
  final DateTime at;
  final int tracks;
  final int changes;
}

/// Loads a snapshot in the background without dragging the store along.
Future<Snapshot> _load(String path) => Isolate.run(() => loadSnapshot(path));
Future<List<Fix>> _fixes(String path) => Isolate.run(() => findFixes(loadSnapshot(path).tracks));

/// The library, its settings and its background jobs.
class Store extends ChangeNotifier {
  Store(this.dataDir, {this.passwords = const PasswordStore(), MusicBrainz? online, LrcLib? lyricsOnline}) : _online = online ?? MusicBrainz() {
    Directory(artDir).createSync(recursive: true);
    db = openDatabase(dbPath);
    for (final r in db.select('SELECT key, value FROM settings')) {
      _settings[r['key'] as String] = r['value'] as String;
    }
    sources = readSources(db);
    server = StreamServer(_loginFor);
    lyrics = LyricsBook(db, isRemote: isRemote, storeFor: server.storeFor, auto: () => autoLyrics, online: lyricsOnline);
    equalizer = Equalizer(
      saved: setting('equalizer'),
      save: (s) => set('equalizer', s, notify: false),
      setFilters: (f) => player.setEngineOption('af', f),
      command: (c) => player.engineCommand(c),
    );
    player = PlayerController(
      urlFor: _addressOf,
      onPlayed: _played,
      onError: say,
      mpv: {'replaygain': replayGain, 'af': equalizer.filters},
    );
    unawaited(player.engineOption('command-list').then((c) => equalizer.live = Equalizer.canTune(c)));
    player.current.addListener(() => equalizer.sampleRate = player.track?.sampleRate ?? 0);
  }

  final String dataDir;
  final PasswordStore passwords;
  final MusicBrainz _online;
  late final Database db;
  late final StreamServer server;
  late final PlayerController player;
  late final LyricsBook lyrics;
  late final Equalizer equalizer;
  final Map<String, String> _settings = {};
  final Map<int, String> _passwords = {};

  String get dbPath => p.join(dataDir, 'library.db');
  String get artDir => p.join(dataDir, 'art');
  String get offlineDir => p.join(dataDir, 'offline');

  List<SourceInfo> sources = const [];
  Snapshot library = Snapshot();
  bool loaded = false;

  final ValueNotifier<Activity?> scanning = ValueNotifier(null);
  final ValueNotifier<Activity?> lookingUp = ValueNotifier(null);
  final ValueNotifier<Activity?> writing = ValueNotifier(null);

  /// Problems per source from the last scan.
  final ValueNotifier<Map<int, String>> sourceErrors = ValueNotifier(const {});
  final StreamController<String> _messages = StreamController.broadcast();
  Stream<String> get messages => _messages.stream;
  void say(String message) => _messages.add(message);

  // ------------------------------------------------------------ Settings

  String setting(String key, [String fallback = '']) => _settings[key] ?? fallback;
  bool flag(String key, {bool fallback = false}) => switch (_settings[key]) { '1' => true, '0' => false, _ => fallback };

  void set(String key, Object value, {bool notify = true}) {
    final v = value is bool ? (value ? '1' : '0') : '$value';
    if (_settings[key] == v) return;
    _settings[key] = v;
    db.execute('INSERT OR REPLACE INTO settings VALUES(?, ?)', [key, v]);
    if (notify) notifyListeners();
  }

  bool get autoOnline => flag('auto_online', fallback: true);
  bool get autoLyrics => flag('auto_lyrics', fallback: autoOnline);
  bool get writeFiles => flag('write_files');
  String get replayGain => setting('replaygain', 'no');

  Future<void> setReplayGain(String mode) {
    set('replaygain', mode);
    return player.setEngineOption('replaygain', mode);
  }

  /// Turning this on needs access to all files on Android.
  Future<bool> setWriteFiles(bool on) async {
    if (on && Platform.isAndroid) {
      var status = await Permission.manageExternalStorage.request();
      if (!status.isGranted) status = await Permission.storage.request();
      if (!status.isGranted) return false;
    }
    set('write_files', on);
    return true;
  }

  // ------------------------------------------------------------ Start

  Future<void> start() async {
    await reload();
    _restorePlayer();
    for (final s in sources.where((s) => s.hasPassword)) {
      _passwords[s.id] = await passwords.read(s.id) ?? '';
    }
    if (sources.isNotEmpty) unawaited(scan());
  }

  Future<void>? _reloading;
  bool _reloadAgain = false;

  Future<void> reload() async {
    if (_reloading != null) {
      _reloadAgain = true;
      return _reloading;
    }
    return _reloading = () async {
      try {
        do {
          _reloadAgain = false;
          library = await _load(dbPath);
        } while (_reloadAgain);
      } finally {
        _reloading = null;
      }
      loaded = true;
      player.refresh(library.byId);
      notifyListeners();
    }();
  }

  // ------------------------------------------------------------ Scanning

  bool _scanAgain = false;

  Future<bool> askAudioPermission() async {
    if (!Platform.isAndroid) return true;
    var status = await Permission.audio.request();
    if (!status.isGranted) status = await Permission.storage.request();
    unawaited(Permission.notification.request());
    return status.isGranted;
  }

  Future<void> scan({bool full = false}) async {
    if (scanning.value != null) {
      _scanAgain = true;
      return;
    }
    scanning.value = const Activity('Checking for new music');
    var lastReload = DateTime.now();
    try {
      final result = await scanLibrary(
        ScanRequest(dbPath, artDir, [for (final s in sources.where((s) => s.remote)) _loginFor(s.id)!], full: full),
        (progress) {
          scanning.value = Activity(progress.source, progress.done, progress.total);
          // Show music while a first scan is still running.
          final now = DateTime.now();
          if (progress.done > 0 && now.difference(lastReload).inSeconds >= (library.tracks.length < 5000 ? 2 : 10)) {
            lastReload = now;
            unawaited(reload());
          }
        },
      );
      sourceErrors.value = result.failed;
      if (result.changed) {
        await reload();
        _localFixes = null;
      }
    } on Object catch (e) {
      say('The scan stopped: $e');
    } finally {
      scanning.value = null;
    }
    if (_scanAgain) {
      _scanAgain = false;
      return scan();
    }
    if (autoOnline) unawaited(lookUpMissing());
  }

  // ------------------------------------------------------------ Sources

  RemoteLogin? _loginFor(int id) {
    for (final s in sources) {
      if (s.id == id) return RemoteLogin(s, _passwords[id] ?? '');
    }
    return null;
  }

  Future<void> addSource(SourceInfo s, {String password = ''}) async {
    for (final old in sources) {
      if (old.kind == s.kind && old.host == s.host && old.share == s.share && old.root == s.root && old.user == s.user) {
        return s.hasPassword ? changePassword(old, password) : unawaited(scan());
      }
    }
    db.execute('INSERT INTO sources(kind, name, root, host, share, user, auto) VALUES(?, ?, ?, ?, ?, ?, ?)', [
      s.kind.name, s.name, s.root, s.host, s.share, s.user, s.auto ? 1 : 0, //
    ]);
    final id = db.lastInsertRowId;
    sources = readSources(db);
    if (s.hasPassword) {
      await _keepPassword(id, password);
    }
    notifyListeners();
    unawaited(scan());
  }

  Future<void> _keepPassword(int id, String password) async {
    _passwords[id] = password;
    if (password.isNotEmpty && !await passwords.write(id, password)) {
      say('This computer has no password store, so the NAS password is only kept until you close the app.');
    }
  }

  Future<void> changePassword(SourceInfo s, String password) async {
    await _keepPassword(s.id, password);
    await server.reset(s.id);
    await scan();
  }

  Future<void> removeSource(SourceInfo s) async {
    for (final r in db.select("SELECT offline FROM tracks WHERE source_id = ? AND offline != ''", [s.id])) {
      _deleteQuietly(r['offline'] as String);
    }
    db.execute('DELETE FROM sources WHERE id = ?', [s.id]);
    sources = readSources(db);
    sourceErrors.value = {...sourceErrors.value}..remove(s.id);
    await server.reset(s.id);
    if (s.hasPassword) await passwords.delete(s.id);
    await reload();
  }

  SourceInfo? sourceOf(Track t) {
    for (final s in sources) {
      if (s.id == t.sourceId) return s;
    }
    return null;
  }

  bool isRemote(Track t) => sourceOf(t)?.remote ?? false;
  Future<String> _addressOf(Track t) async => isRemote(t) ? server.urlFor(t) : t.path;
  String artPath(String art) => art.isEmpty ? '' : p.join(artDir, art);

  // ------------------------------------------------------------ Plays, favourites, playlists

  void _played(Track t) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    db.execute('UPDATE tracks SET plays = plays + 1, last_played = ? WHERE id = ?', [now, t.id]);
    t.plays++;
    t.lastPlayed = now;
  }

  void setFavourite(Iterable<Track> tracks, bool on) {
    for (final t in tracks) {
      t.favourite = on;
      for (final id in [t.id, ...?library.copies[t.id]?.map((c) => c.id)]) {
        db.execute('UPDATE tracks SET favourite = ? WHERE id = ?', [on ? 1 : 0, id]);
      }
    }
    notifyListeners();
  }

  void _playlistsChanged() {
    final lists = <int, Playlist>{
      for (final r in db.select('SELECT id, name FROM playlists ORDER BY name COLLATE NOCASE'))
        r['id'] as int: Playlist(r['id'] as int, r['name'] as String, []),
    };
    for (final r in db.select('SELECT playlist_id, track_id FROM playlist_items ORDER BY playlist_id, position')) {
      lists[r['playlist_id']]!.trackIds.add(r['track_id'] as int);
    }
    library = Snapshot(
      tracks: library.tracks,
      albums: library.albums,
      artists: library.artists,
      genres: library.genres,
      composers: library.composers,
      years: library.years,
      folders: library.folders,
      byId: library.byId,
      copies: library.copies,
      playlists: lists.values.toList(),
    );
    notifyListeners();
  }

  int createPlaylist(String name) {
    db.execute('INSERT INTO playlists(name, created) VALUES(?, ?)', [name, DateTime.now().millisecondsSinceEpoch ~/ 1000]);
    final id = db.lastInsertRowId;
    _playlistsChanged();
    return id;
  }

  void renamePlaylist(int id, String name) {
    db.execute('UPDATE playlists SET name = ? WHERE id = ?', [name, id]);
    _playlistsChanged();
  }

  void deletePlaylist(int id) {
    db.execute('DELETE FROM playlists WHERE id = ?', [id]);
    _playlistsChanged();
  }

  void setPlaylistTracks(int id, List<int> trackIds) {
    db.execute('BEGIN');
    db.execute('DELETE FROM playlist_items WHERE playlist_id = ?', [id]);
    final st = db.prepare('INSERT INTO playlist_items VALUES(?, ?, ?)');
    for (final (i, t) in trackIds.indexed) {
      st.execute([id, i, t]);
    }
    st.close();
    db.execute('COMMIT');
    _playlistsChanged();
  }

  void addToPlaylist(int id, Iterable<Track> tracks) {
    final list = library.playlists.firstWhere((l) => l.id == id);
    setPlaylistTracks(id, [...list.trackIds, ...tracks.map((t) => t.id)]);
  }

  // ------------------------------------------------------------ Lyrics

  Timer? _lyricsTimer;

  /// Gets the lyrics of the current song and the next one, so that they are
  /// there when wanted. Waits a moment, as songs may just be skipped through.
  void _lyricsSoon() {
    _lyricsTimer?.cancel();
    _lyricsTimer = Timer(const Duration(seconds: 2), () async {
      final now = player.current.value;
      if (now == null || !player.playing.value) return;
      await lyrics.find(now.track);
      if (_closed || !identical(player.current.value, now)) return;
      final next = player.index + 1;
      if (next < player.queue.value.length) await lyrics.find(player.queue.value[next].track);
    });
  }

  Future<void> gatherLyrics() async {
    final (:found, :failed) = await lyrics.gather(library.tracks);
    if (_closed) return;
    final songs = '$found of ${library.tracks.length} songs have lyrics';
    say(failed ? 'The lyrics service cannot be reached. $songs so far.' : '$songs.');
  }

  // ------------------------------------------------------------ Editing

  /// Applies field changes as one undoable step.
  Future<void> applyChanges(String label, List<({int trackId, String field, Object value})> changes, {bool reloadNow = true}) async {
    if (changes.isEmpty) return;
    final at = DateTime.now().millisecondsSinceEpoch;
    final touched = <int, Map<String, Object>>{};
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final c in [
        for (final c in changes) ...[
          c,
          // Copies in other places change along, or they would show up again.
          for (final t in library.copies[c.trackId] ?? const <Track>[]) (trackId: t.id, field: c.field, value: c.value),
        ],
      ]) {
        if (!editableFields.contains(c.field)) throw ArgumentError.value(c.field, 'field');
        final row = db.select('SELECT ${c.field} AS v FROM tracks WHERE id = ?', [c.trackId]);
        if (row.isEmpty || row.first['v'] == c.value) continue;
        db.execute('INSERT INTO history VALUES(?, ?, ?, ?, ?, ?, ?)', [at, label, at, c.trackId, c.field, row.first['v'], c.value]);
        overrideField(db, c.trackId, c.field, c.value);
        db.execute('DELETE FROM suggestions WHERE track_id = ? AND field = ?', [c.trackId, c.field]);
        touched.putIfAbsent(c.trackId, () => {})[c.field] = c.value;
      }
      db.execute('COMMIT');
    } on Object {
      db.execute('ROLLBACK');
      rethrow;
    }
    _localFixes = null;
    if (writeFiles && touched.isNotEmpty) _queueWrites(touched);
    if (reloadNow) await reload();
  }

  List<HistoryBatch> history() => [
    for (final r in db.select(
      'SELECT batch, label, at, count(DISTINCT track_id) t, count(*) c FROM history GROUP BY batch ORDER BY batch DESC LIMIT 100',
    ))
      HistoryBatch(r['batch'] as int, r['label'] as String, DateTime.fromMillisecondsSinceEpoch(r['at'] as int), r['t'] as int, r['c'] as int),
  ];

  Future<void> undo(int batch) async {
    final rows = db.select('SELECT track_id, field, before, after FROM history WHERE batch = ? ORDER BY rowid DESC', [batch]);
    final touched = <int, Map<String, Object>>{};
    db.execute('BEGIN IMMEDIATE');
    for (final r in rows) {
      final id = r['track_id'] as int;
      final field = r['field'] as String;
      final now = db.select('SELECT $field AS v FROM tracks WHERE id = ?', [id]);
      // Something newer changed this field: leave that alone.
      if (now.isEmpty || now.first['v'] != r['after']) continue;
      overrideField(db, id, field, r['before'] as Object);
      touched.putIfAbsent(id, () => {})[field] = r['before'] as Object;
    }
    db.execute('DELETE FROM history WHERE batch = ?', [batch]);
    db.execute('COMMIT');
    _localFixes = null;
    if (writeFiles && touched.isNotEmpty) _queueWrites(touched);
    await reload();
  }

  final Map<int, Map<String, Object>> _pendingWrites = {};

  void _queueWrites(Map<int, Map<String, Object>> changes) {
    changes.forEach((id, v) => _pendingWrites.putIfAbsent(id, () => {}).addAll(v));
    if (writing.value == null) unawaited(_drainWrites());
  }

  /// How many tracks have fixes that so far live only in the library.
  int get unwrittenTracks => db.select('SELECT count(DISTINCT track_id) c FROM overrides').first['c'] as int;

  void writeAllToFiles() {
    final all = <int, Map<String, Object>>{};
    for (final r in db.select('SELECT track_id, field, value FROM overrides')) {
      all.putIfAbsent(r['track_id'] as int, () => {})[r['field'] as String] = r['value'] as Object;
    }
    if (all.isNotEmpty) _queueWrites(all);
  }

  Future<void> _drainWrites() async {
    var done = 0;
    final errors = <String, String>{};
    writing.value = Activity('Writing tags into files', 0, _pendingWrites.length);
    try {
      while (_pendingWrites.isNotEmpty) {
        final ids = _pendingWrites.keys.take(10).toList();
        final updates = <FileUpdate>[];
        for (final id in ids) {
          final values = _pendingWrites.remove(id)!;
          final rows = db.select('SELECT path, size, source_id FROM tracks WHERE id = ?', [id]);
          if (rows.isEmpty) continue;
          final path = rows.first['path'] as String;
          if (!writableExtensions.contains(p.extension(path).replaceFirst('.', '').toLowerCase())) continue;
          final login = _loginFor(rows.first['source_id'] as int);
          if (login?.source.kind == SourceKind.shared) {
            errors[path] = 'Files in folders shared by another app are never changed.';
            continue;
          }
          updates.add(FileUpdate(path, rows.first['size'] as int, login != null && login.source.remote ? login : null, values, artDir));
        }
        errors.addAll(await updateFiles(updates));
        done += ids.length;
        writing.value = Activity('Writing tags into files', done, done + _pendingWrites.length);
      }
    } on Object catch (e) {
      say('Writing tags stopped: $e');
    } finally {
      writing.value = null;
    }
    if (errors.isNotEmpty) {
      say('${errors.length} ${errors.length == 1 ? 'file' : 'files'} could not be changed. The fixes are kept in the library. ${errors.values.first}');
    }
    // The scan picks up new sizes and dates, and drops fixes that the files now contain.
    await scan();
  }

  /// Stores [bytes] as a cover and puts it on [tracks].
  Future<void> setCover(Iterable<Track> tracks, Uint8List bytes) async {
    final art = saveArt(artDir, bytes);
    if (art.isEmpty) {
      say('That file is not a picture this app can read.');
      return;
    }
    await applyChanges('New cover', [for (final t in tracks) (trackId: t.id, field: 'art', value: art)]);
  }

  // ------------------------------------------------------------ Clean-up suggestions

  Future<List<Fix>>? _localFixes;

  Future<List<Fix>> suggestions() async {
    final local = await (_localFixes ??= _fixes(dbPath));
    final online = <Fix>[
      for (final r in db.select('SELECT * FROM suggestions'))
        if (library.byId[r['track_id']] case final t?)
          Fix(t.id, r['field'] as String, _value(t, r['field'] as String), r['value'] as Object, FixKind.online, sure: r['reason'] == 'sure'),
    ];
    final taken = {for (final f in online) '${f.trackId}.${f.field}'};
    return [...online.where((f) => f.before != f.after), ...local.where((f) => !taken.contains('${f.trackId}.${f.field}'))];
  }

  Object _value(Track t, String field) => switch (field) {
    'title' => t.titleMissing ? '' : t.title,
    'artist' => t.artist,
    'album' => t.album,
    'album_artist' => t.albumArtist,
    'genre' => t.genre,
    'composer' => t.composer,
    'year' => t.year,
    'track' => t.track,
    'disc' => t.disc,
    _ => t.art,
  };

  Future<void> applyFixes(List<Fix> fixes, {String label = 'Clean-up'}) =>
      applyChanges(label, [for (final f in fixes) (trackId: f.trackId, field: f.field, value: f.after)]);

  void dismiss(Iterable<Fix> fixes) {
    for (final f in fixes.where((f) => f.kind == FixKind.online)) {
      db.execute('DELETE FROM suggestions WHERE track_id = ? AND field = ?', [f.trackId, f.field]);
    }
  }

  // ------------------------------------------------------------ Online lookup

  bool _stopLookup = false;
  void stopLookup() => _stopLookup = true;

  static String _albumKey(Album a) => 'album:${a.artist}\n${a.title}\n${a.tracks.length}';

  static bool needsLookup(Album a) =>
      a.art.isEmpty || a.tracks.any((t) => t.year == 0 || t.track == 0 || t.genre.isEmpty || t.titleMissing || isPlaceholder(t.title));

  /// Fills gaps from MusicBrainz, one album at a time, least known first.
  Future<void> lookUpMissing() async {
    if (lookingUp.value != null) return;
    final month = DateTime.now().subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    final recent = {for (final r in db.select('SELECT key FROM lookups WHERE at > ?', [month])) r['key'] as String};
    final todo = library.albums.where((a) => needsLookup(a) && !recent.contains(_albumKey(a))).toList()
      ..sort((a, b) => (a.art.isEmpty ? 0 : 1).compareTo(b.art.isEmpty ? 0 : 1));
    final songs = library.tracks.where((t) => t.album.isEmpty && !recent.contains(_songKey(t))).toList();
    if (todo.isEmpty && songs.isEmpty) return;
    _stopLookup = false;
    var lastReload = DateTime.now();
    var dirty = false;
    var placed = false;
    var finished = false;
    var done = 0;
    try {
      for (final a in todo) {
        if (_stopLookup || !autoOnline) break;
        lookingUp.value = Activity('Looking up ${a.title}', done++, todo.length + songs.length);
        dirty |= await lookUpAlbum(a, reloadNow: false) != null;
        if (dirty && DateTime.now().difference(lastReload).inSeconds > 8) {
          lastReload = DateTime.now();
          dirty = false;
          await reload();
        }
      }
      for (final t in songs) {
        if (_stopLookup || !autoOnline) break;
        lookingUp.value = Activity('Looking up ${t.title}', done++, todo.length + songs.length);
        placed |= await _lookUpSong(t);
        if (placed && DateTime.now().difference(lastReload).inSeconds > 8) {
          lastReload = DateTime.now();
          await reload();
        }
      }
      finished = !_stopLookup && autoOnline;
    } on Object catch (e) {
      // Offline, or the service is down. The next start picks up here.
      debugPrint('Lookup paused: $e');
    } finally {
      lookingUp.value = null;
    }
    if (dirty || placed) await reload();
    // Songs that now have an album can get its cover.
    if (placed && finished) await lookUpMissing();
  }

  static String _songKey(Track t) => 'song:${t.artist}\n${t.title}\n${t.durationMs}';

  /// Finds out which record a stray song belongs to.
  Future<bool> _lookUpSong(Track t) async {
    final fixes = await _online.matchSong(t);
    bool gap(Fix f) => f.before == '' || f.before == 0;
    final fill = fixes.where((f) => f.sure && gap(f)).toList();
    await applyChanges('Filled in online: ${t.title}', [for (final f in fill) (trackId: f.trackId, field: f.field, value: f.after)], reloadNow: false);
    db.execute('BEGIN');
    _suggest(fixes.where((f) => !(f.sure && gap(f))));
    _remember(_songKey(t), fixes.isEmpty ? 'none' : 'song');
    db.execute('COMMIT');
    return fill.isNotEmpty;
  }

  void _suggest(Iterable<Fix> fixes) {
    for (final f in fixes) {
      db.execute('INSERT OR REPLACE INTO suggestions SELECT id, ?, ?, ? FROM tracks WHERE id = ?', [f.field, f.after, f.sure ? 'sure' : 'check', f.trackId]);
    }
  }

  void _remember(String key, String result) =>
      db.execute('INSERT OR REPLACE INTO lookups VALUES(?, ?, ?)', [key, DateTime.now().millisecondsSinceEpoch, result]);

  /// Looks one album up. Confident matches fill what is missing, everything
  /// else becomes a suggestion. Returns the match, if there was one.
  Future<AlbumMatch?> lookUpAlbum(Album a, {bool reloadNow = true}) async {
    final m = await _online.matchAlbum(a);
    if (m == null || m.pairs.isEmpty) {
      _remember(_albumKey(a), 'none');
      return null;
    }
    final (:fill, :review) = fixesFrom(m);
    final changes = [for (final f in fill) (trackId: f.trackId, field: f.field, value: f.after)];
    if (m.score >= AlbumMatch.confident && a.art.isEmpty) {
      final bytes = await _online.cover(m);
      if (bytes != null) {
        final art = saveArt(artDir, bytes);
        if (art.isNotEmpty) changes.addAll([for (final t in a.tracks) (trackId: t.id, field: 'art', value: art)]);
      }
    }
    await applyChanges('Filled in online: ${a.title}', changes, reloadNow: false);
    db.execute('BEGIN');
    _suggest(review);
    _remember(_albumKey(a), m.releaseId);
    db.execute('COMMIT');
    if (reloadNow) await reload();
    return m;
  }

  // ------------------------------------------------------------ Offline copies

  final ValueNotifier<Activity?> downloading = ValueNotifier(null);
  final List<Track> _downloads = [];

  void keepOffline(Iterable<Track> tracks) {
    _downloads.addAll(tracks.where((t) => isRemote(t) && t.offline.isEmpty && !_downloads.any((d) => d.id == t.id)));
    if (downloading.value == null && _downloads.isNotEmpty) unawaited(_download());
  }

  Future<void> removeOffline(Iterable<Track> tracks) async {
    for (final t in tracks.where((t) => t.offline.isNotEmpty)) {
      db.execute("UPDATE tracks SET offline = '' WHERE id = ?", [t.id]);
      _deleteQuietly(t.offline);
    }
    await reload();
  }

  Future<void> _download() async {
    var done = 0;
    try {
      Directory(offlineDir).createSync(recursive: true);
      while (_downloads.isNotEmpty) {
        final t = _downloads.first;
        downloading.value = Activity('Saving ${t.title}', done, done + _downloads.length);
        final file = File(p.join(offlineDir, '${t.id}${p.extension(t.path)}'));
        final part = File('${file.path}.part');
        final store = await server.storeFor(t.sourceId);
        final out = await part.open(mode: FileMode.writeOnly);
        try {
          for (var at = 0; at < t.size;) {
            final bytes = await store.read(t.path, at, t.size - at < 1 << 20 ? t.size - at : 1 << 20);
            if (bytes.isEmpty) throw const FileSystemException('The connection was lost');
            await out.writeFrom(bytes);
            at += bytes.length;
          }
        } finally {
          await out.close();
        }
        await part.rename(file.path);
        db.execute('UPDATE tracks SET offline = ? WHERE id = ?', [file.path, t.id]);
        _downloads.removeAt(0);
        done++;
        unawaited(lyrics.find(t));
      }
    } on Object catch (e) {
      _downloads.clear();
      say('Saving for offline stopped. ${friendlyNetworkError(e)}');
    } finally {
      downloading.value = null;
    }
    await reload();
  }

  void _deleteQuietly(String path) {
    try {
      File(path).deleteSync();
    } on FileSystemException {
      // Already gone.
    }
  }

  // ------------------------------------------------------------ Resume where you left off

  Timer? _saveTimer;
  Timer? _saveClock;
  bool _closed = false;

  /// Saves the queue and lets go of the engine, the servers and the database.
  Future<void> close() async {
    if (_closed) return;
    savePlayer();
    _closed = true;
    _saveTimer?.cancel();
    _saveClock?.cancel();
    _lyricsTimer?.cancel();
    _stopLookup = true;
    equalizer.dispose();
    await player.dispose();
    await server.close();
    _online.close();
    lyrics.close();
    db.close();
  }

  void _restorePlayer() {
    try {
      final s = jsonDecode(setting('player', '{}')) as Map<String, Object?>;
      final ids = ((s['queue'] as List?) ?? const []).cast<int>();
      final now = s['index'] as int? ?? 0;
      final tracks = <Track>[];
      var at = 0;
      for (final (i, id) in ids.indexed) {
        final t = library.byId[id];
        if (t == null) continue;
        if (i == now) at = tracks.length;
        tracks.add(t);
      }
      player.restore(
        tracks,
        at,
        Duration(milliseconds: s['position'] as int? ?? 0),
        shuffled: s['shuffle'] == true,
        repeating: RepeatKind.values[s['repeat'] as int? ?? 0],
      );
      final volume = double.tryParse(setting('volume'));
      if (volume != null) unawaited(player.setVolume(volume));
    } on Object {
      // Start with an empty queue.
    }
    for (final l in <Listenable>[player.current, player.playing, player.queue, player.shuffle, player.repeat]) {
      l.addListener(_savePlayerSoon);
    }
    for (final l in <Listenable>[player.current, player.playing]) {
      l.addListener(_lyricsSoon);
    }
    player.volume.addListener(() => set('volume', player.volume.value, notify: false));
    _saveClock = Timer.periodic(const Duration(seconds: 20), (_) {
      if (player.playing.value) savePlayer();
    });
  }

  void _savePlayerSoon() {
    if (_closed) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), savePlayer);
  }

  void savePlayer() {
    // A huge queue is cut to a window around the current song.
    final queue = player.queue.value;
    final at = player.index;
    final from = at > 500 ? at - 500 : 0;
    final to = from + 3000 < queue.length ? from + 3000 : queue.length;
    set(
      'player',
      jsonEncode({
        'queue': [for (final e in queue.sublist(from, to)) e.track.id],
        'index': at - from,
        'position': player.position.value.inMilliseconds,
        'shuffle': player.shuffle.value,
        'repeat': player.repeat.value.index,
      }),
      notify: false,
    );
  }
}
