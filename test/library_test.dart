import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide Tags;
import 'package:fonoteca/library/database.dart';
import 'package:fonoteca/library/folders.dart';
import 'package:fonoteca/library/models.dart';
import 'package:fonoteca/library/views.dart';
import 'package:fonoteca/library/scanner.dart';
import 'package:fonoteca/library/snapshot.dart';
import 'package:fonoteca/library/text.dart';
import 'package:fonoteca/meta/cleaner.dart';
import 'package:fonoteca/ui/add_source.dart';
import 'package:fonoteca/meta/musicbrainz.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

var _id = 0;
Track track(String path, {String title = '', String artist = '', String album = '', String albumArtist = '', String genre = '', int n = 0, int ms = 200000, int source = 1, int added = 0}) => Track(
  id: ++_id, sourceId: source, path: path, title: title.isEmpty ? path.split('/').last : title, artist: artist, album: album, //
  albumArtist: albumArtist, genre: genre, composer: '', year: 0, track: n, disc: 0, compilation: false, durationMs: ms, bitrate: 0,
  sampleRate: 44100, bitDepth: 0, codec: 'MP3', lossless: false, size: 1, added: added, modified: 0, art: '', offline: '',
  titleMissing: title.isEmpty, plays: 0, lastPlayed: 0, favourite: false,
);

Map<String, Object> fixesFor(Track t, [List<Track> others = const []]) => {
  for (final f in findFixes([t, ...others]))
    if (f.trackId == t.id) f.field: f.after,
};

void main() {
  test('folds accents', () {
    expect(fold('Čŕśžłőğ ÀÉÎÕÜ Æther ßŒ'), 'crszlog aeiou aether ssoe');
    expect(fold('Sigur Rós – Ágætis'), 'sigur ros – agaetis');
  });

  test('sorts the way people file records', () {
    final names = ['The Beatles', 'Abba', 'Track 10', 'Track 2', 'Élan', 'eagles', '"Heroes"'];
    names.sort((a, b) => sortKey(a).compareTo(sortKey(b)));
    expect(names, ['Abba', 'The Beatles', 'eagles', 'Élan', '"Heroes"', 'Track 2', 'Track 10']);
  });

  test('splits artists only where it is safe', () {
    expect(splitArtists('Queen feat. David Bowie'), ['Queen', 'David Bowie']);
    expect(splitArtists('Earth, Wind & Fire'), ['Earth, Wind & Fire']);
    expect(splitArtists('Mina; Lucio Battisti'), ['Mina', 'Lucio Battisti']);
    expect(splitArtists('Little Feat'), ['Little Feat']);
    expect(splitArtists('Daft Punk'), ['Daft Punk']);
  });

  test('lists a song once when it is on the device and on the NAS', () {
    Track song(String path, int source, {int ms = 200000}) => track(path, title: 'Teardrop', artist: 'Massive Attack', album: 'Mezzanine', n: 3, source: source, ms: ms);
    final nas = song('Mezzanine/03.flac', 2);
    final local = song('/m/03.mp3', 1, ms: 200400);
    final twice = song('/m/copy.mp3', 1);
    final live = song('Live/03.flac', 2, ms: 260000);
    final s = buildSnapshot([nas, local, twice, live], [], remote: {2});
    expect(s.tracks, [local, twice, live]);
    expect(s.byId[nas.id], local);
    expect(s.copies[local.id], [nas]);
    expect(buildSnapshot([nas], [], remote: {2}).tracks, [nas]);
  });

  test('turns the folders Android hands out into paths', () {
    String? path(String id) => pathFromTree(Uri.parse('content://com.android.externalstorage.documents/tree/$id'));
    expect(path('primary%3AMusic%2FJazz%20%26%20Blues'), '/storage/emulated/0/Music/Jazz & Blues');
    expect(path('primary%3A'), '/storage/emulated/0');
    expect(path('1A2B-3C4D%3AMusica%2FCitt%C3%A0'), '/storage/1A2B-3C4D/Musica/Città');
    expect(path('home%3AMusic'), '/storage/emulated/0/Documents/Music');
    expect(path('downloads'), null);
    expect(pathFromTree(Uri.parse('content://dev.litefiles.places/tree/f%3A%2Fstorage%2Femulated%2F0%2FMusic')), '/storage/emulated/0/Music');
    expect(pathFromTree(Uri.parse('content://dev.litefiles.places/tree/n%3Aabc%3A%2FMusica')), null);
    expect(pathFromTree(Uri.parse('content://some.file.manager/tree/primary%3AMusic')), null);
  });

  test('sorts by several things in turn', () {
    int at(int day, int hour) => DateTime(2026, 5, day, hour).millisecondsSinceEpoch ~/ 1000;
    final s = buildSnapshot([
      track('/1', title: 'B', artist: 'X', added: at(2, 9)),
      track('/2', title: 'A', artist: 'Y', added: at(2, 8)),
      track('/3', title: 'C', artist: 'X', added: at(1, 23)),
      track('/4', title: 'A', artist: 'X', added: at(2, 23)),
    ], []);
    String order(List<SortLevel<TrackSort>> levels) => sortTracks(s.tracks, levels).map((t) => t.path.substring(1)).join();
    expect(order([(TrackSort.added, true)]), '4123');
    // One day counts as one date, or the next step would never matter.
    expect(order([(TrackSort.added, true), (TrackSort.title, false), (TrackSort.artist, true)]), '2413');
    expect(order([(TrackSort.added, false), (TrackSort.artist, false), (TrackSort.title, true)]), '3142');
  });

  test('combines filters', () {
    final songs = [
      track('/1', title: 'A', genre: 'Rock; Folk')..favourite = true,
      track('/2', title: 'B', genre: 'Folk'),
      track('/3', title: 'C', genre: 'Jazz')..favourite = true,
    ];
    String left(LibraryFilter f) => songs.where((t) => f.matches(t, (_) => false)).map((t) => t.title).join();
    expect(left(const LibraryFilter(genres: {'folk'})), 'AB');
    expect(left(const LibraryFilter(genres: {'folk', 'jazz'}, favourite: true)), 'AC');
    expect(const LibraryFilter(genres: {'folk', 'jazz'}, favourite: true).active, 2);
  });

  test('compares file names the way people count', () {
    final names = ['10 b', '2 a', 'b', 'A', '02 c', '1'];
    expect(names..sort(compareNames), ['1', '2 a', '02 c', '10 b', 'A', 'b']);
  });

  test('shows folders as they are on disk', () {
    const phone = SourceInfo(id: 1, kind: SourceKind.local, name: 'This device', root: '/storage/emulated/0', auto: true);
    const nas = SourceInfo(id: 2, kind: SourceKind.smb, name: 'Musica', root: 'Musica', host: 'nas', share: 'Volume_2');
    Track song(String path, int source, String title) => track(path, title: title, artist: 'Mina', source: source);
    final s = buildSnapshot(
      [
        song('/storage/emulated/0/Music/Mina/10.mp3', 1, 'Ten'),
        song('/storage/emulated/0/Music/Mina/9.mp3', 1, 'Nine'),
        song('/storage/1A2B-3C4D/Songs/x.mp3', 1, 'Card'),
        song('Musica/Mina/Live/9.mp3', 2, 'Nine'),
        song('Musica/loose.mp3', 2, 'Loose'),
      ],
      [],
      remote: {2},
      sources: [phone, nas],
    );
    String draw(Folder f) => '${f.name}(${[...f.folders.map(draw), ...f.songs.map((t) => t.fileName)].join(', ')})';
    expect(s.folders.map(draw), [
      'This device(Memory card 1A2B-3C4D(Songs(x.mp3)), Music(Mina(9.mp3, 10.mp3)))',
      // The same song is listed once elsewhere, but its folder still shows it.
      'Musica(Mina(Live(9.mp3)), loose.mp3)',
    ]);
    expect(s.tracks, hasLength(4));
    expect(s.folders.last.total, 2);
    expect(s.folders.last.all.map((t) => t.fileName), ['loose.mp3', '9.mp3']);
    expect(s.folders.first.find('Music/Mina').songs, hasLength(2));
    expect(s.folders.first.find('Music/Gone').name, 'Music');
  });

  test('groups albums without album artist by folder', () {
    final s = buildSnapshot([
      track('/m/x/1.mp3', artist: 'Moby', album: 'Play', n: 1),
      track('/m/x/2.mp3', artist: 'Moby feat. Gwen', album: 'Play', n: 2),
      track('/m/c/1.mp3', artist: 'A', album: 'Hits', n: 1),
      track('/m/c/2.mp3', artist: 'B', album: 'Hits', n: 2),
      track('/m/c/3.mp3', artist: 'C', album: 'Hits', n: 3),
      track('/m/d/3.mp3', artist: 'Queen', album: 'Hits', albumArtist: 'Queen', n: 1),
    ], []);
    expect({for (final a in s.albums) '${a.artist}/${a.title}': a.tracks.length}, {'Moby/Play': 2, 'Various artists/Hits': 3, 'Queen/Hits': 1});
    expect(s.artists.map((a) => a.name), contains('Gwen'));
  });

  group('cleaner', () {
    test('repairs encodings', () {
      expect(repairMojibake('CafÃ© del Mar'), 'Café del Mar');
      expect(repairMojibake('Donâ€™t Stop'), 'Don’t Stop');
      expect(repairMojibake('CafÃƒÂ©'), 'Café');
      expect(repairMojibake('Città Âme Perché'), 'Città Âme Perché');
      expect(repairCyrillic('Ìóìèé Òðîëëü'), 'Мумий Тролль');
      expect(repairCyrillic('Mötley Crüe'), 'Mötley Crüe');
    });
    test('removes clutter but not content', () {
      expect(removeClutter('Azzurro (Official Video) [HD]'), 'Azzurro');
      expect(removeClutter('Hey_Jude_320kbps.mp3'), 'Hey Jude');
      expect(removeClutter('www.site.com - Song'), 'Song');
      expect(removeClutter('Rock &amp; Roll'), 'Rock & Roll');
      expect(removeClutter('One (Live)'), 'One (Live)');
      expect(removeClutter('Video Killed the Radio Star'), 'Video Killed the Radio Star');
      expect(removeClutter('100% Pure Love'), '100% Pure Love');
      expect(removeClutter('Song (Remastered 2011)'), 'Song (Remastered 2011)');
      expect(removeClutter('Lyrics'), 'Lyrics');
      expect(removeClutter('Teardrop (feat. Elizabeth Fraser)'), 'Teardrop (feat. Elizabeth Fraser)');
    });
    test('reads file names', () {
      (int?, String?, String) p(String s) {
        final n = parseFileName(s);
        return (n.track, n.artist, n.title);
      }

      expect(p('03 - Mina - Città vuota.mp3'), (3, 'Mina', 'Città vuota'));
      expect(p('03 - Città vuota.mp3'), (3, null, 'Città vuota'));
      expect(p('07. Song.flac'), (7, null, 'Song'));
      expect(p('1-05 Song.flac'), (5, null, 'Song'));
      expect(p('05 Song.flac'), (5, null, 'Song'));
      expect(p('99 Luftballons.mp3'), (null, null, '99 Luftballons'));
      expect(p('7 rings.mp3'), (null, null, '7 rings'));
      expect(p('Nena - 99 Luftballons.mp3'), (null, 'Nena', '99 Luftballons'));
      expect(p('12_artist_-_some_song.mp3'), (12, 'artist', 'some song'));
      expect(p('1979.mp3'), (null, null, '1979'));
    });
    test('proposes fixes for a messy library', () {
      expect(fixesFor(track('/m/02 - Lucio Battisti - Ancora tu.mp3')), {'artist': 'Lucio Battisti', 'title': 'Ancora tu'});
      expect(fixesFor(track('/m/04 x.mp3', title: 'Mina - Grande grande', artist: 'Mina', album: 'Z')), {'title': 'Grande grande', 'track': 4});
      final ok = [for (var i = 0; i < 3; i++) track('/m/$i.mp3', title: 'S$i', artist: 'The Beatles')];
      expect(fixesFor(track('/m/z.mp3', title: 'Help!', artist: 'beatles'), ok), {'artist': 'The Beatles'});
      expect(fixesFor(track('/m/z.mp3', title: 'Help!', artist: 'Beatles, The'), ok), {'artist': 'The Beatles'});
      expect(fixesFor(track('/m/z.mp3', title: 'HERE COMES THE SUN', artist: 'The Beatles'), ok), {'title': 'Here Comes the Sun'});
    });
    test('leaves a tidy library alone', () {
      final clean = [
        track('/m/01 Help!.mp3', title: 'Help!', artist: 'The Beatles', album: 'Help!', n: 1),
        track('/m/a.mp3', title: '4 – Part 2', artist: 'M83', album: 'X', n: 4),
        track('/m/b.mp3', title: 'M.A.A.D City', artist: 'MGMT', album: 'OK', n: 2),
        track('/m/c.mp3', title: '1 - 2 - 3', artist: 'Len Barry', album: 'Y', n: 5),
      ];
      expect(findFixes(clean).map((f) => '${f.before}>${f.after}'), isEmpty);
    });
  });

  group('MusicBrainz', () {
    http.Response json(Object o) => http.Response.bytes(utf8.encode(jsonEncode(o)), 200);
    final credit = [{'name': 'Massive Attack', 'joinphrase': ''}];
    MusicBrainz server() => MusicBrainz(
      gap: Duration.zero,
      client: MockClient((r) async {
        if (r.url.path == '/ws/2/release') {
          return json({'releases': [
            {'id': 'karaoke', 'title': 'Mezzanine Karaoke Hits', 'artist-credit': [{'name': 'Various'}], 'track-count': 3},
            {'id': 'good', 'title': 'Mezzanine', 'artist-credit': credit, 'track-count': 3, 'status': 'Official'},
          ]});
        }
        if (r.url.path == '/ws/2/release/good') {
          return json({
            'title': 'Mezzanine', 'date': '2010', 'artist-credit': credit,
            'release-group': {'id': 'grp', 'first-release-date': '1998-04-17', 'genres': [{'name': 'trip hop', 'count': 9}]},
            'media': [{'position': 1, 'tracks': [
              for (final (i, (t, ms)) in [('Angel', 379000), ('Risingson', 298000), ('Teardrop', 330000)].indexed)
                {'position': i + 1, 'title': t, 'length': ms, 'artist-credit': credit},
            ]}],
          });
        }
        return http.Response('', 404);
      }),
    );
    test('fills gaps and asks about differences', () async {
      final s = buildSnapshot([
        track('/m/1.mp3', title: 'Angel', artist: 'Massive Attack', album: 'Mezzanine', n: 1, ms: 379500),
        track('/m/2.mp3', title: 'Rising Son', artist: 'Massive Attack', album: 'Mezzanine', ms: 298500),
        track('/m/03.mp3', artist: 'Massive Attack', album: 'Mezzanine', n: 3, ms: 330500),
      ], []);
      final m = (await server().matchAlbum(s.albums.single))!;
      expect(m.releaseId, 'good');
      expect(m.score, greaterThan(AlbumMatch.confident));
      final f = fixesFrom(m);
      final byTrack = {for (final x in f.fill) '${x.trackId - s.tracks.first.id}.${x.field}': x.after};
      expect(byTrack, {'0.year': 1998, '0.genre': 'Trip hop', '1.track': 2, '1.year': 1998, '1.genre': 'Trip hop', '2.title': 'Teardrop', '2.year': 1998, '2.genre': 'Trip hop'});
      expect(f.review.map((x) => (x.before, x.after)), [('Rising Son', 'Risingson')]);
    });
    test('does not trust a different album', () async {
      final s = buildSnapshot([for (var i = 1; i < 9; i++) track('/m/$i.mp3', title: 'Other $i', artist: 'Massive Attack', album: 'Mezzanine', n: i)], []);
      final m = await server().matchAlbum(s.albums.single);
      expect(m!.score, lessThan(AlbumMatch.confident));
    });
  });

  group('scanner', () {
    late Directory dir;
    late String db;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('fono_scan');
      db = '${dir.path}/lib.db';
      Directory('${dir.path}/music/A').createSync(recursive: true);
      for (var i = 1; i <= 3; i++) {
        Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=${i}00:duration=1', '-metadata', 'title=T$i', '-metadata', 'artist=Zoë', '-metadata', 'album=LP', '${dir.path}/music/A/$i.mp3']);
      }
      final d = openDatabase(db);
      d.execute("INSERT INTO sources(kind, name, root) VALUES('local', 'Music', ?)", ['${dir.path}/music']);
      d.close();
    });
    tearDown(() => dir.deleteSync(recursive: true));
    Future<ScanResult> scan() => scanLibrary(ScanRequest(db, '${dir.path}/art', const []), (_) {});

    test('adds, updates, moves and removes', () async {
      var r = await scan();
      expect((r.added, r.updated, r.removed, r.failed.length), (3, 0, 0, 0));
      r = await scan();
      expect(r.changed, isFalse);

      final d = openDatabase(db);
      final id = d.select("SELECT id FROM tracks WHERE title = 'T1'").first['id'] as int;
      overrideField(d, id, 'title', 'Mine');
      d.execute('UPDATE tracks SET plays = 7 WHERE id = ?', [id]);

      Directory('${dir.path}/music/B').createSync();
      File('${dir.path}/music/A/1.mp3').renameSync('${dir.path}/music/B/1.mp3');
      File('${dir.path}/music/A/2.mp3').deleteSync();
      r = await scan();
      expect((r.added, r.updated, r.removed), (0, 1, 1));
      final moved = d.select('SELECT * FROM tracks WHERE id = ?', [id]).first;
      expect((moved['title'], moved['plays'], (moved['path'] as String).endsWith('B/1.mp3')), ('Mine', 7, true));

      // An unplugged drive must not empty the library.
      Directory('${dir.path}/music').renameSync('${dir.path}/gone');
      r = await scan();
      expect(r.failed.keys, [1]);
      Directory('${dir.path}/music').createSync();
      r = await scan();
      expect(r.failed.keys, [1]);
      expect(d.select('SELECT count(*) c FROM tracks').first['c'], 2);
      d.close();
      expect(loadSnapshot(db).albums.single.tracks, hasLength(2));
    });
  });

  test('50,000 tracks load quickly', () {
    final dir = Directory.systemTemp.createTempSync('fono_big');
    final db = openDatabase('${dir.path}/l.db');
    db.execute("INSERT INTO sources(id, kind, name, root) VALUES(1, 'local', 'M', '/m')");
    db.execute('BEGIN');
    final st = db.prepare(
      'INSERT INTO tracks(source_id, path, size, mtime, added, title, artist, album, album_artist, genre, composer, year, track, disc, '
      "compilation, art, duration, bitrate, sample_rate, bit_depth, codec, lossless, raw) VALUES(1,?,1,1,1,?,?,?,?,'Rock','',1990,?,1,0,'',200000,320,44100,16,'FLAC',1,'{}')",
    );
    for (var i = 0; i < 50000; i++) {
      final al = i ~/ 12;
      final ar = al ~/ 5;
      st.execute(['/m/a$ar/b$al/$i.flac', 'Song number $i of many', 'Ärtist $ar', 'Album $al', 'Ärtist $ar', i % 12 + 1]);
    }
    db.execute('COMMIT');
    db.close();
    final w = Stopwatch()..start();
    final s = loadSnapshot('${dir.path}/l.db');
    final load = w.elapsedMilliseconds;
    w.reset();
    final list = List.of(s.tracks)..sort((a, b) => a.artistRank != b.artistRank ? a.artistRank - b.artistRank : a.titleRank - b.titleRank);
    final sort = w.elapsedMilliseconds;
    w.reset();
    final hits = s.tracks.where((t) => t.search.contains('artist 77')).length;
    // ignore: avoid_print
    print('load ${load}ms, sort ${sort}ms, search ${w.elapsedMilliseconds}ms, $hits hits, ${list.length} tracks');
    expect(load, lessThan(8000));
    dir.deleteSync(recursive: true);
  });
}
