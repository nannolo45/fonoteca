import 'models.dart';
import 'database.dart';
import 'text.dart';

/// Reads the whole library and works out albums, artists and sort orders.
/// Runs in a background isolate; the result is handed over without copying.
Snapshot loadSnapshot(String dbPath) {
  final db = openDatabase(dbPath);
  try {
    final tracks = <Track>[];
    for (final r in db.select('SELECT * FROM tracks')) {
      final path = r['path'] as String;
      final title = r['title'] as String;
      tracks.add(
        Track(
          id: r['id'] as int,
          sourceId: r['source_id'] as int,
          path: path,
          title: title.isEmpty ? _stem(path) : title,
          titleMissing: title.isEmpty,
          artist: r['artist'] as String,
          album: r['album'] as String,
          albumArtist: r['album_artist'] as String,
          genre: r['genre'] as String,
          composer: r['composer'] as String,
          year: r['year'] as int,
          track: r['track'] as int,
          disc: r['disc'] as int,
          compilation: r['compilation'] == 1,
          durationMs: r['duration'] as int,
          bitrate: r['bitrate'] as int,
          sampleRate: r['sample_rate'] as int,
          bitDepth: r['bit_depth'] as int,
          codec: r['codec'] as String,
          lossless: r['lossless'] == 1,
          size: r['size'] as int,
          added: r['added'] as int,
          modified: r['mtime'] as int,
          art: r['art'] as String,
          offline: r['offline'] as String,
          plays: r['plays'] as int,
          lastPlayed: r['last_played'] as int,
          favourite: r['favourite'] == 1,
        ),
      );
    }
    final playlists = <int, Playlist>{
      for (final r in db.select('SELECT id, name FROM playlists ORDER BY name COLLATE NOCASE'))
        r['id'] as int: Playlist(r['id'] as int, r['name'] as String, []),
    };
    for (final r in db.select('SELECT playlist_id, track_id FROM playlist_items ORDER BY playlist_id, position')) {
      playlists[r['playlist_id']]!.trackIds.add(r['track_id'] as int);
    }
    return buildSnapshot(tracks, playlists.values.toList(), remote: {
      for (final s in readSources(db))
        if (s.remote) s.id,
    });
  } finally {
    db.close();
  }
}

String _stem(String path) {
  final name = path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

const variousArtists = 'Various artists';

/// Finds songs that are in more than one music place, such as on this device
/// and on the NAS. Returns the tracks to list, copies on this device first,
/// and the others by the id of the track that stands for them.
(List<Track>, Map<int, List<Track>>) _withoutCopies(List<Track> tracks, Set<int> remote) {
  if (tracks.every((t) => t.sourceId == tracks.first.sourceId)) return (tracks, const {});
  int rank(Track t) => !remote.contains(t.sourceId) ? 0 : (t.offline.isNotEmpty ? 1 : 2);
  final bySong = <String, List<Track>>{};
  final copies = <int, List<Track>>{};
  final hidden = <int>{};
  final ordered = [
    for (var r = 0; r < 3; r++) ...tracks.where((t) => rank(t) == r),
  ];
  for (final t in ordered) {
    // Without these two, equal names say little about the song.
    if (t.titleMissing || t.artist.isEmpty) continue;
    final same = bySong.putIfAbsent([looseKey(t.title), looseKey(t.artist), looseKey(t.album), t.disc, t.track].join('\n'), () => []);
    var found = false;
    for (final s in same) {
      if ((s.durationMs - t.durationMs).abs() > 1500) continue;
      final others = copies[s.id] ?? const [];
      // Twice in one place is for the owner to see and sort out.
      if (s.sourceId == t.sourceId || others.any((o) => o.sourceId == t.sourceId)) continue;
      copies[s.id] = [...others, t];
      hidden.add(t.id);
      if (t.favourite) s.favourite = true;
      found = true;
      break;
    }
    if (!found) same.add(t);
  }
  return (hidden.isEmpty ? tracks : tracks.where((t) => !hidden.contains(t.id)).toList(), copies);
}

Snapshot buildSnapshot(List<Track> all, List<Playlist> playlists, {Set<int> remote = const {}}) {
  final (tracks, copies) = _withoutCopies(all, remote);
  final keys = <String, String>{};
  String key(String s) => keys[s] ??= sortKey(s);

  final albums = _albums(tracks);
  _rank(albums, (a) => key(a.title), (a, r) => a.titleRank = r);
  _rank(albums, (a) => key(a.artist), (a, r) => a.artistRank = r);
  for (final a in albums) {
    a.search = '${fold(a.title)}\n${fold(a.artist)}';
  }

  _rank(tracks, (t) => key(t.title), (t, r) => t.titleRank = r);
  _rank(tracks, (t) => t.artist.isEmpty ? '\uffff' : key(t.artist), (t, r) => t.artistRank = r);
  _rank(tracks, (t) => t.album.isEmpty ? '\uffff' : key(t.album), (t, r) => t.albumRank = r);
  for (final t in tracks) {
    t.search = '${fold(t.title)}\n${fold(t.artist)}\n${fold(t.album)}\n${fold(t.albumArtist)}';
  }

  final artists = <String, Group>{};
  final spelling = <String, Map<String, int>>{};
  Group artist(String name) {
    final k = looseKey(name);
    spelling.putIfAbsent(k, () => {}).update(name, (n) => n + 1, ifAbsent: () => 1);
    return artists[k] ??= Group(name);
  }

  for (final t in tracks) {
    final seen = <Group>{};
    if (t.artist.isNotEmpty) {
      for (final a in splitArtists(t.artist)) {
        if (seen.add(artist(a))) artists[looseKey(a)]!.tracks.add(t);
      }
    }
    final aa = t.albumArtist;
    if (aa.isNotEmpty && !_isVarious(aa)) {
      final g = artist(aa);
      if (seen.add(g)) g.tracks.add(t);
    }
  }
  for (final a in albums) {
    if (_isVarious(a.artist) || a.artist.isEmpty) continue;
    artists[looseKey(a.artist)]?.albums.add(a);
  }
  // Show each artist under its most common spelling.
  final named = <Group>[];
  for (final MapEntry(key: k, value: g) in artists.entries) {
    final names = spelling[k]!;
    var best = g.name;
    names.forEach((n, c) => best = c > names[best]! ? n : best);
    named.add(best == g.name ? g : (Group(best)..tracks.addAll(g.tracks)..albums.addAll(g.albums)));
  }

  final genres = <String, Group>{};
  final composers = <String, Group>{};
  final years = <int, Group>{};
  final folders = <String, Group>{};
  for (final t in tracks) {
    for (final g in t.genre.split(RegExp(r'\s*[;/]\s*'))) {
      if (g.isNotEmpty) genres.putIfAbsent(looseKey(g), () => Group(g)).tracks.add(t);
    }
    for (final c in t.composer.split(RegExp(r'\s*;\s*'))) {
      if (c.isNotEmpty) composers.putIfAbsent(looseKey(c), () => Group(c)).tracks.add(t);
    }
    if (t.year > 0) years.putIfAbsent(t.year, () => Group('${t.year}')).tracks.add(t);
    folders.putIfAbsent('${t.sourceId}:${t.folder}', () => Group(t.folder)).tracks.add(t);
  }
  for (final a in albums) {
    for (final g in {for (final t in a.tracks) ...t.genre.split(RegExp(r'\s*[;/]\s*'))}) {
      if (g.isNotEmpty) genres[looseKey(g)]!.albums.add(a);
    }
    if (a.year > 0) years[a.year]?.albums.add(a);
  }

  List<Group> finish(Iterable<Group> groups) {
    final list = groups.toList();
    _rank(list, (g) => key(g.name), (g, r) => g.rank = r);
    list.sort((a, b) => a.rank.compareTo(b.rank));
    for (final g in list) {
      g.search = fold(g.name);
      g.albums.sort((a, b) => a.year != b.year ? a.year.compareTo(b.year) : a.titleRank.compareTo(b.titleRank));
    }
    return list;
  }

  final yearList = years.values.toList()..sort((a, b) => b.name.compareTo(a.name));
  for (final y in yearList) {
    y.search = y.name;
  }
  return Snapshot(
    tracks: tracks,
    albums: albums,
    artists: finish(named),
    genres: finish(genres.values),
    composers: finish(composers.values),
    years: yearList,
    folders: finish(folders.values),
    playlists: playlists,
    byId: {
      for (final t in tracks) ...{
        t.id: t,
        for (final c in copies[t.id] ?? const <Track>[]) c.id: t,
      },
    },
    copies: copies,
  );
}

void _rank<T>(List<T> items, String Function(T) key, void Function(T, int) set) {
  final distinct = {for (final i in items) key(i)}.toList()..sort();
  final rank = {for (var i = 0; i < distinct.length; i++) distinct[i]: i};
  for (final i in items) {
    set(i, rank[key(i)]!);
  }
}

bool _isVarious(String s) => const {'variousartists', 'various', 'va', 'variartisti', 'artistivari', 'vvaa'}.contains(looseKey(s));

/// Albums are tracks that share an album title and album artist. Many files
/// have no album artist, so for those the folder decides what belongs together
/// and the artist is worked out from the tracks.
List<Album> _albums(List<Track> tracks) {
  final loose = <String, List<Track>>{};
  final byKey = <String, Album>{};
  void put(Track t, String artist) {
    final album = byKey.putIfAbsent('${looseKey(artist)}\n${looseKey(t.album)}', () => Album(t.album, artist));
    album.tracks.add(t);
    t.albumRef = album;
  }

  for (final t in tracks) {
    if (t.album.isEmpty) continue;
    if (t.albumArtist.isNotEmpty) {
      put(t, _isVarious(t.albumArtist) ? variousArtists : t.albumArtist);
    } else if (t.compilation) {
      put(t, variousArtists);
    } else {
      loose.putIfAbsent('${t.sourceId}:${t.folder}\n${looseKey(t.album)}', () => []).add(t);
    }
  }
  for (final group in loose.values) {
    final counts = <String, int>{};
    final names = <String, String>{};
    for (final t in group) {
      if (t.artist.isEmpty) continue;
      final name = withoutFeat(splitArtists(t.artist).first);
      counts.update(looseKey(name), (n) => n + 1, ifAbsent: () => 1);
      names.putIfAbsent(looseKey(name), () => name);
    }
    var artist = '';
    if (counts.isNotEmpty) {
      final top = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
      artist = counts.length == 1 || top.value * 2 > group.length ? names[top.key]! : variousArtists;
    }
    for (final t in group) {
      put(t, artist);
    }
  }
  final albums = byKey.values.toList();
  for (final a in albums) {
    a.tracks.sort((x, y) {
      final dx = x.disc == 0 ? 1 : x.disc;
      final dy = y.disc == 0 ? 1 : y.disc;
      if (dx != dy) return dx.compareTo(dy);
      if (x.track != y.track) {
        if (x.track == 0) return 1;
        if (y.track == 0) return -1;
        return x.track.compareTo(y.track);
      }
      return x.path.compareTo(y.path);
    });
    final years = <int, int>{};
    for (final t in a.tracks) {
      if (t.year > 0) years.update(t.year, (n) => n + 1, ifAbsent: () => 1);
      if (a.art.isEmpty) a.art = t.art;
      if (t.added > a.added) a.added = t.added;
      a.durationMs += t.durationMs;
      a.plays += t.plays;
    }
    if (years.isNotEmpty) a.year = years.entries.reduce((x, y) => y.value > x.value ? y : x).key;
  }
  return albums;
}
