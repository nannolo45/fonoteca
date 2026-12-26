@Tags(['live'])
library;

// Checks the matcher against the real MusicBrainz and Cover Art Archive.
// Off by default: FONOTECA_LIVE=1 flutter test test/meta/live_test.dart
// Answers are kept in the system temp folder, so reruns are quick and polite.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fonoteca/library/models.dart';
import 'package:fonoteca/library/snapshot.dart';
import 'package:fonoteca/meta/musicbrainz.dart';
import 'package:http/http.dart' as http;

class CachingClient extends http.BaseClient {
  final _inner = http.Client();
  final _dir = Directory('${Directory.systemTemp.path}/fonoteca_live')..createSync(recursive: true);
  int busy = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final f = File('${_dir.path}/${sha1.convert(utf8.encode('${request.url}'))}');
    if (!f.existsSync()) {
      final r = await http.Response.fromStream(await _inner.send(request));
      if (r.statusCode != 200 && r.statusCode != 404) {
        busy++;
        return http.StreamedResponse(Stream.value(r.bodyBytes), r.statusCode);
      }
      f.writeAsBytesSync([r.statusCode == 200 ? 1 : 0, ...r.bodyBytes]);
    }
    final bytes = f.readAsBytesSync();
    return http.StreamedResponse(Stream.value(bytes.sublist(1)), bytes[0] == 1 ? 200 : 404);
  }
}

/// An album as it might sit on a phone, made from a real release.
class Case {
  const Case(this.label, this.query, {this.tracks = 0, this.album, this.artist, this.take, this.disc = 0, this.bare = false, this.match = true});
  final String label;

  /// Lucene query that identifies the true release.
  final String query;
  final int tracks;

  /// What the files say instead of the true names.
  final String? album;
  final String? artist;
  final int? take;
  final int disc;

  /// No titles in the tags, and file names that only hold a number.
  final bool bare;
  final bool match;
}

const cases = [
  Case('plain', 'release:"Mezzanine" AND artist:"Massive Attack" AND format:CD', tracks: 11),
  Case('deluxe', 'release:"Nevermind" AND artist:"Nirvana"', tracks: 12, album: 'Nevermind (Deluxe Edition)'),
  Case('same name, blue', 'release:"Weezer" AND artist:"Weezer" AND date:[1994 TO 1995]', tracks: 10),
  Case('same name, green', 'release:"Weezer" AND artist:"Weezer" AND date:[2001 TO 2002]', tracks: 10),
  Case('two discs', 'release:"The Wall" AND artist:"Pink Floyd" AND format:CD', tracks: 26),
  Case('second disc only', 'release:"The Wall" AND artist:"Pink Floyd" AND format:CD', tracks: 26, album: 'The Wall (Disc 2)', disc: 2),
  Case('compilation', 'release:"Pulp Fiction" AND type:soundtrack AND format:CD', tracks: 16, artist: ''),
  Case('Icelandic', 'release:"Ágætis byrjun" AND artist:"Sigur Rós"', tracks: 10, album: 'Agaetis Byrjun', artist: 'Sigur Ros'),
  Case('Italian', 'release:"Il mio canto libero" AND artist:"Lucio Battisti"', tracks: 8),
  Case('Cyrillic', 'release:"Группа крови" AND artist:"Кино"', tracks: 11),
  Case('Japanese', 'release:"First Love" AND artist:"宇多田ヒカル"', tracks: 12, artist: 'Utada Hikaru'),
  Case('part of an album', 'release:"Abbey Road" AND artist:"The Beatles"', tracks: 17, take: 4),
  Case('numbers only', 'release:"OK Computer" AND artist:"Radiohead"', tracks: 12, bare: true),
  Case('live', 'release:"MTV Unplugged in New York" AND artist:"Nirvana"', tracks: 14, album: 'Unplugged in New York'),
  Case('wrong songs', 'release:"Mezzanine" AND artist:"Massive Attack" AND format:CD', tracks: 11, album: 'Parachutes', artist: 'Coldplay', match: false),
];

void main() {
  final live = Platform.environment['FONOTECA_LIVE'] == '1';
  final client = CachingClient();
  final mb = MusicBrainz(client: client);

  Future<Map<String, Object?>> raw(String path, Map<String, String> q) async {
    for (var i = 0; ; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      try {
        final r = await client.get(Uri.https('musicbrainz.org', '/ws/2/$path', {...q, 'fmt': 'json'}), headers: {'user-agent': 'Fonoteca/0.1.0'});
        if (r.statusCode == 200) return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, Object?>;
      } on http.ClientException {
        // Try again.
      }
      if (i > 12) throw StateError('MusicBrainz stays busy');
    }
  }

  for (final c in cases) {
    test(c.label, () async {
      final found = await raw('release', {'query': c.query, 'limit': '50'});
      final hit = (found['releases'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['track-count'] == c.tracks && r['status'] == 'Official');
      final r = await raw('release/${hit['id']}', {'inc': 'recordings+artist-credits+release-groups'});
      String credit(Object? v) => [for (final a in v as List) '${(a as Map)['name']}${a['joinphrase'] ?? ''}'].join();
      final truth = <int, String>{};
      final mine = <Track>[];
      for (final m in (r['media'] as List).cast<Map<String, dynamic>>()) {
        for (final t in (m['tracks'] as List).cast<Map<String, dynamic>>()) {
          if (c.disc > 0 && m['position'] != c.disc) continue;
          if (c.take != null && mine.length >= c.take!) continue;
          final id = mine.length + 1;
          final title = '${t['title']}';
          truth[id] = title;
          final position = t['position'] as int;
          final file = '${'$position'.padLeft(2, '0')}${c.bare ? '' : ' ${title.replaceAll('/', '_')}'}.mp3';
          mine.add(Track(
            id: id, sourceId: 1, path: '/m/$file', title: c.bare ? '$position' : title, titleMissing: c.bare, //
            artist: c.artist == '' ? credit(t['artist-credit']) : c.artist ?? credit(r['artist-credit']),
            album: c.album ?? '${r['title']}', albumArtist: '', genre: '', composer: '', year: 0, track: position, disc: 0, compilation: c.artist == '',
            durationMs: ((t['length'] as int?) ?? 0) + (id.isEven ? 700 : -400), bitrate: 0, sampleRate: 44100, bitDepth: 0, codec: 'MP3', lossless: false,
            size: 1, added: 0, modified: 0, art: '', offline: '', plays: 0, lastPlayed: 0, favourite: false,
          ));
        }
      }
      final watch = Stopwatch()..start();
      final m = await mb.matchAlbum(buildSnapshot(mine, []).albums.first);
      final right = m == null ? 0 : m.pairs.where((p) => sameWords(truth[p.$1.id]!, p.$2.title)).length;
      // ignore: avoid_print
      print('${c.label.padRight(18)} ${m == null ? 'none' : '${m.score.toStringAsFixed(3)} ${m.artist} / ${m.title} ${m.year} ${m.genre}, right $right of ${mine.length}'}, ${watch.elapsedMilliseconds} ms, busy ${client.busy}');
      if (!c.match) {
        expect(m == null || m.score < AlbumMatch.confident, isTrue);
        return;
      }
      expect(m, isNotNull);
      expect(m!.score, greaterThanOrEqualTo(AlbumMatch.confident));
      expect(m.groupId, (r['release-group'] as Map)['id']);
      expect(right, mine.length);
    }, timeout: const Timeout(Duration(minutes: 3)), skip: !live);
  }

  // title, artist, seconds, then the album expected (null for no answer)
  const songs = [
    ('Teardrop', 'Massive Attack', 330, 'Mezzanine'),
    ('Smells like teen spirit', 'nirvana', 301, 'Nevermind'),
    ('Azzurro', 'Adriano Celentano', 219, 'Azzurro / Una carezza in un pugno'),
    ('Hoppípolla', 'Sigur Ros', 268, 'Takk…'),
    ('Wonderwall', 'Oasis', 258, "(What’s the Story) Morning Glory?"),
    ('Mezzanine Of Nowhere', 'Massive Attack', 200, null),
    ('Teardrop', 'Massive Attack', 90, null),
    ('Blue Monday', 'New Order', 450, 'Power, Corruption & Lies'),
    ('First Love', 'Utada Hikaru', 258, 'First Love'),
  ];
  for (final (title, artist, seconds, album) in songs) {
    test('song: $title, $artist, $seconds s', () async {
      final fixes = await mb.matchSong(Track(
        id: 1, sourceId: 1, path: '/m/$artist - $title.mp3', title: title, titleMissing: false, artist: artist, album: '', albumArtist: '', genre: '', //
        composer: '', year: 0, track: 0, disc: 0, compilation: false, durationMs: seconds * 1000, bitrate: 0, sampleRate: 44100, bitDepth: 0,
        codec: 'MP3', lossless: false, size: 1, added: 0, modified: 0, art: '', offline: '', plays: 0, lastPlayed: 0, favourite: false,
      ));
      // ignore: avoid_print
      print('song $title: ${[for (final f in fixes) '${f.field}=${f.after}${f.sure ? '' : '?'}']}');
      expect(fixes.where((f) => f.field == 'album').firstOrNull?.after, album);
    }, timeout: const Timeout(Duration(minutes: 3)), skip: !live);
  }

  test('cover', () async {
    final found = await raw('release', {'query': 'release:"Mezzanine" AND artist:"Massive Attack"', 'limit': '5'});
    final r = (found['releases'] as List).first as Map;
    AlbumMatch match(String release, String group) => AlbumMatch(releaseId: release, groupId: group, title: '', artist: '', year: 0, genre: '', pairs: const [], score: 1);
    final group = '${(r['release-group'] as Map)['id']}';
    // An edition nobody photographed falls back to the album's own cover.
    for (final m in [match('${r['id']}', group), match('00000000-0000-4000-8000-000000000000', group)]) {
      final bytes = (await mb.cover(m))!;
      // ignore: avoid_print
      print('cover ${bytes.length} bytes');
      expect(bytes.length, greaterThan(20000));
      expect(bytes[0] == 0xff && bytes[1] == 0xd8 || bytes[0] == 0x89, isTrue);
    }
  }, timeout: const Timeout(Duration(minutes: 3)), skip: !live);
}

bool sameWords(String a, String b) => a.toLowerCase().replaceAll(RegExp(r"[^\p{L}\p{N}]", unicode: true), '') == b.toLowerCase().replaceAll(RegExp(r"[^\p{L}\p{N}]", unicode: true), '');
