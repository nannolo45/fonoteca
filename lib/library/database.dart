import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

Database openDatabase(String path) {
  final db = sqlite3.open(path);
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA synchronous = NORMAL');
  db.execute('PRAGMA busy_timeout = 10000');
  db.execute('PRAGMA foreign_keys = ON');
  if (db.userVersion < 1) {
    db.execute('''
      BEGIN;
      CREATE TABLE IF NOT EXISTS sources(
        id INTEGER PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, root TEXT NOT NULL,
        host TEXT NOT NULL DEFAULT '', share TEXT NOT NULL DEFAULT '',
        user TEXT NOT NULL DEFAULT '', auto INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS tracks(
        id INTEGER PRIMARY KEY,
        source_id INTEGER NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
        path TEXT NOT NULL, size INTEGER NOT NULL, mtime INTEGER NOT NULL, added INTEGER NOT NULL,
        title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, album_artist TEXT NOT NULL,
        genre TEXT NOT NULL, composer TEXT NOT NULL,
        year INTEGER NOT NULL, track INTEGER NOT NULL, disc INTEGER NOT NULL,
        compilation INTEGER NOT NULL, art TEXT NOT NULL,
        duration INTEGER NOT NULL, bitrate INTEGER NOT NULL, sample_rate INTEGER NOT NULL,
        bit_depth INTEGER NOT NULL, codec TEXT NOT NULL, lossless INTEGER NOT NULL,
        raw TEXT NOT NULL,
        offline TEXT NOT NULL DEFAULT '',
        plays INTEGER NOT NULL DEFAULT 0, last_played INTEGER NOT NULL DEFAULT 0,
        favourite INTEGER NOT NULL DEFAULT 0,
        UNIQUE(source_id, path));
      CREATE TABLE IF NOT EXISTS overrides(
        track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
        field TEXT NOT NULL, value NOT NULL, PRIMARY KEY(track_id, field)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS history(
        batch INTEGER NOT NULL, label TEXT NOT NULL, at INTEGER NOT NULL,
        track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
        field TEXT NOT NULL, before NOT NULL, after NOT NULL);
      CREATE INDEX IF NOT EXISTS history_batch ON history(batch);
      CREATE TABLE IF NOT EXISTS suggestions(
        track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
        field TEXT NOT NULL, value NOT NULL, reason TEXT NOT NULL,
        PRIMARY KEY(track_id, field)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS lookups(
        key TEXT PRIMARY KEY, at INTEGER NOT NULL, result TEXT NOT NULL) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS playlists(
        id INTEGER PRIMARY KEY, name TEXT NOT NULL, created INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS playlist_items(
        playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
        PRIMARY KEY(playlist_id, position)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
      PRAGMA user_version = 1;
      COMMIT;
    ''');
  }
  if (db.userVersion < 2) {
    // Lyrics belong to a song, not to a file, so copies share them and they
    // survive a rescan. See lib/lyrics/lyrics_book.dart.
    db.execute('''
      BEGIN;
      CREATE TABLE IF NOT EXISTS lyrics(
        key TEXT PRIMARY KEY, at INTEGER NOT NULL, origin TEXT NOT NULL, text TEXT NOT NULL) WITHOUT ROWID;
      PRAGMA user_version = 2;
      COMMIT;
    ''');
  }
  return db;
}

List<SourceInfo> readSources(Database db) => [
  for (final r in db.select('SELECT * FROM sources ORDER BY id'))
    SourceInfo(
      id: r['id'] as int,
      kind: SourceKind.values.byName(r['kind'] as String),
      name: r['name'] as String,
      root: r['root'] as String,
      host: r['host'] as String,
      share: r['share'] as String,
      user: r['user'] as String,
      auto: r['auto'] == 1,
    ),
];

/// What the file itself says, kept so that every fix can be undone.
String encodeRaw(Map<String, Object> values) => jsonEncode(values);
Map<String, Object?> decodeRaw(String raw) => jsonDecode(raw) as Map<String, Object?>;

/// Sets [field] of a track, recording it as an override of the file's value.
void overrideField(Database db, int trackId, String field, Object value) {
  if (!editableFields.contains(field)) throw ArgumentError.value(field, 'field');
  final raw = db.select('SELECT raw FROM tracks WHERE id = ?', [trackId]);
  if (raw.isEmpty) return;
  if (decodeRaw(raw.first['raw'] as String)[field] == value) {
    db.execute('DELETE FROM overrides WHERE track_id = ? AND field = ?', [trackId, field]);
  } else {
    db.execute('INSERT OR REPLACE INTO overrides VALUES(?, ?, ?)', [trackId, field, value]);
  }
  db.execute('UPDATE tracks SET $field = ? WHERE id = ?', [value, trackId]);
}
