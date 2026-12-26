import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart' hide Tags;
import 'package:fonoteca/library/database.dart';
import 'package:fonoteca/library/models.dart';
import 'package:fonoteca/lyrics/lrclib.dart';
import 'package:fonoteca/lyrics/lyrics.dart';
import 'package:fonoteca/lyrics/lyrics_book.dart';
import 'package:fonoteca/sources/source.dart';
import 'package:fonoteca/tags/byte_source.dart';
import 'package:fonoteca/tags/tag_reader.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Track song({int id = 1, String title = 'Città vuota', String artist = 'Mina', String album = 'Studio Uno', int seconds = 152, String path = '/x/a.mp3', int size = 10, int modified = 1}) => Track(
  id: id, sourceId: 1, path: path, title: title, artist: artist, album: album, albumArtist: '', genre: '', composer: '', //
  year: 0, track: 0, disc: 0, compilation: false, durationMs: seconds * 1000, bitrate: 0, sampleRate: 0, bitDepth: 0,
  codec: 'MP3', lossless: false, size: size, added: 0, modified: modified, art: '', offline: '', titleMissing: false,
  plays: 0, lastPlayed: 0, favourite: false,
);

Map<String, Object?> record({String title = 'Città vuota', String artist = 'Mina', num duration = 152, String? plain = 'Le strade piene\nLa folla', String? synced = '[00:17.78] Le strade piene\n[00:21.93] La folla', bool instrumental = false}) => {
  'trackName': title, 'artistName': artist, 'albumName': 'X', 'duration': duration, 'instrumental': instrumental, 'plainLyrics': plain, 'syncedLyrics': synced, //
};

/// Answers like LRCLIB and remembers what was asked.
class FakeLrcLib {
  Object? exact;
  List<Object?> found = [];
  bool down = false;
  final asked = <Uri>[];

  late final client = LrcLib(
    gap: Duration.zero,
    client: MockClient((r) async {
      asked.add(r.url);
      if (down) throw const SocketException('offline');
      final body = r.url.path == '/api/get' ? exact : found;
      return http.Response.bytes(utf8.encode(jsonEncode(body ?? {'statusCode': 404})), body == null ? 404 : 200);
    }),
  );
}

/// A NAS with a few files in one folder.
class FakeNas implements RemoteStore {
  FakeNas(this.files);
  final Map<String, Uint8List> files;
  int reads = 0;

  @override
  Future<List<RemoteEntry>> list(String directory) async => [for (final MapEntry(:key, :value) in files.entries) RemoteEntry(key, false, value.length, 0)];
  @override
  Future<int> size(String path) async => files[path]!.length;
  @override
  Future<Uint8List> read(String path, int offset, int length) async {
    reads++;
    return Uint8List.sublistView(files[path]!, offset, offset + length);
  }

  @override
  Future<void> replace(String path, Stream<Uint8List> data, int length) => throw UnimplementedError();
  @override
  Future<void> close() async {}
}

Uint8List id3(int version, String id, List<int> data) {
  List<int> size(int n) => version == 4 ? [n >> 21 & 127, n >> 14 & 127, n >> 7 & 127, n & 127] : [n >> 24, n >> 16 & 255, n >> 8 & 255, n & 255];
  final frame = [...ascii.encode(id), ...size(data.length), 0, 0, ...data];
  final n = frame.length;
  return Uint8List.fromList([...ascii.encode('ID3'), version, 0, 0, n >> 21 & 127, n >> 14 & 127, n >> 7 & 127, n & 127, ...frame, ...List.filled(64, 0)]);
}

List<int> utf16(String s) => [0xff, 0xfe, for (final c in s.codeUnits) ...[c & 255, c >> 8]];

Future<String?> lyricsIn(Uint8List bytes) async => (await readTags(MemorySource(bytes), 'a.mp3', lyrics: true)).lyrics;

void main() {
  group('LRC', () {
    test('reads times, repeats, word times and headers', () {
      final l = Lyrics.parse('\ufeff[ar:Mina]\r\n[offset:+500]\r\n[00:10.50][01:02.5]Ciao <00:11.00>bella\r\n[00:20]\r\n[00:15:25]Uno\r\n')!;
      expect(l.timed, isTrue);
      expect([for (final x in l.lines) (x.at.inMilliseconds, x.text)], [(10000, 'Ciao bella'), (14750, 'Uno'), (19500, ''), (62000, 'Ciao bella')]);
      expect(l.lineAt(Duration.zero), -1);
      expect(l.lineAt(const Duration(milliseconds: 10000)), 0);
      expect(l.lineAt(const Duration(minutes: 9)), 3);
    });

    test('takes plain text as it is', () {
      final l = Lyrics.parse('\n[Chorus]\nLa la\n\n\nLa\n')!;
      expect(l.timed, isFalse);
      expect(l.lines.map((x) => x.text), ['[Chorus]', 'La la', '', 'La']);
      expect(Lyrics.parse('[ar:x]\n \n'), isNull);
      expect(Lyrics.parse('[00:00.00]a\n[00:00.00]b')!.timed, isFalse);
    });

    test('decodes files in the usual encodings', () {
      expect(decodeLyricsFile(Uint8List.fromList(utf16('è'))), contains('è'));
      expect(decodeLyricsFile(Uint8List.fromList([0xef, 0xbb, 0xbf, ...utf8.encode('è')])), 'è');
      expect(decodeLyricsFile(Uint8List.fromList([0xe8])), 'è');
    });
  });

  group('tags', () {
    test('ID3, plain and timed', () async {
      expect(await lyricsIn(id3(3, 'USLT', [1, ...ascii.encode('ita'), ...utf16('note'), 0, 0, ...utf16('È\nsera')])), 'È\nsera');
      expect(await lyricsIn(id3(4, 'USLT', [3, ...ascii.encode('ita'), 0, ...utf8.encode('È\nsera')])), 'È\nsera');
      final lines = [...ascii.encode('Uno'), 0, 0, 0, 0x27, 0x10, ...ascii.encode('Due'), 0, 0, 1, 0, 0];
      expect(await lyricsIn(id3(3, 'SYLT', [0, ...ascii.encode('ita'), 2, 1, 0, ...lines])), '[00:10.00]Uno\n[01:05.54]Due');
      final syllables = [...ascii.encode('U'), 0, 0, 0, 0, 1, ...ascii.encode('no'), 0, 0, 0, 0, 9, ...ascii.encode('\nDue'), 0, 0, 0, 0x27, 0x10];
      expect(await lyricsIn(id3(3, 'SYLT', [0, ...ascii.encode('ita'), 2, 1, 0, ...syllables])), '[00:00.00]Uno\n[00:10.00]Due');
      // Broken frames are no reason to fail.
      expect(await lyricsIn(id3(3, 'SYLT', [1, 0, 0, 0, 2, 1, 5])), isNull);
      expect(await lyricsIn(id3(3, 'USLT', [1, 0, 0])), isNull);
    });

    test('FLAC, Ogg, Opus and M4A, only when asked', () async {
      final dir = Directory.systemTemp.createTempSync('fono_lyr');
      addTearDown(() => dir.deleteSync(recursive: true));
      for (final (name, key) in [('a.flac', 'LYRICS'), ('a.ogg', 'UNSYNCEDLYRICS'), ('a.opus', 'LYRICS'), ('a.m4a', 'lyrics')]) {
        final path = '${dir.path}/$name';
        final r = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=duration=1', if (name == 'a.ogg') ...['-c:a', 'libvorbis'], '-metadata', '$key=Sera\nNotte', path]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final bytes = MemorySource(File(path).readAsBytesSync());
        expect((await readTags(bytes, name, lyrics: true)).lyrics, 'Sera\nNotte', reason: name);
        expect((await readTags(bytes, name)).lyrics, isNull, reason: name);
      }
    });
  });

  group('LRCLIB', () {
    test('asks with clean names and nothing else', () async {
      final web = FakeLrcLib()..exact = record();
      final l = await web.client.match(song(title: 'Città vuota (Official Video)', artist: 'Mina feat. Celentano'));
      expect(l!.synced, isNotEmpty);
      expect(web.asked.single.queryParameters, {'track_name': 'Città vuota', 'artist_name': 'Mina', 'album_name': 'Studio Uno', 'duration': '152'});
    });

    test('falls back to a search and refuses other songs', () async {
      final web = FakeLrcLib()..found = [record(title: 'Città piena', duration: 152), record(artist: 'Tutti Frutti'), record(duration: 153)];
      expect((await web.client.match(song()))!.seconds, 153);
      web.found = [record(title: 'Città piena'), record(artist: 'Tutti Frutti')];
      expect(await web.client.match(song()), isNull);
    });

    test('drops times that belong to another recording', () async {
      final web = FakeLrcLib()..found = [record(duration: 200)];
      expect((await web.client.match(song()))!.textFor(152), 'Le strade piene\nLa folla');
      expect(OnlineLyrics.fromJson(record(plain: null)).textFor(200), 'Le strade piene\nLa folla');
      expect(OnlineLyrics.fromJson(record()).textFor(150), startsWith('[00:17'));
    });

    test('does not ask about songs without names', () async {
      final web = FakeLrcLib();
      expect(await web.client.match(song(artist: '')), isNull);
      expect(await web.client.match(song(title: 'Track 03')), isNull);
      expect(web.asked, isEmpty);
    });

    test('waits as long as it is told to', () async {
      var n = 0;
      final web = LrcLib(gap: Duration.zero, client: MockClient((_) async => n++ == 0 ? http.Response('', 429, headers: {'retry-after': '1'}) : http.Response(jsonEncode(record(title: 'a')), 200)));
      final clock = Stopwatch()..start();
      expect(await web.match(song()), isNotNull);
      expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(1000));
    });
  });

  group('book', () {
    late Directory dir;
    late FakeLrcLib web;
    late LyricsBook book;
    var auto = true;
    FakeNas? nas;

    LyricsBook open() => LyricsBook(openDatabase('${dir.path}/l.db'), isRemote: (_) => nas != null, storeFor: (_) async => nas!, auto: () => auto, online: web.client);
    Track local(String name, {String title = 'Città vuota'}) => song(path: '${dir.path}/$name', title: title);

    setUp(() {
      dir = Directory.systemTemp.createTempSync('fono_book');
      web = FakeLrcLib()..exact = record();
      auto = true;
      nas = null;
      File('${dir.path}/a.mp3').writeAsBytesSync(List.filled(200, 0));
      File('${dir.path}/b.mp3').writeAsBytesSync(id3(4, 'USLT', [3, ...ascii.encode('ita'), 0, ...utf8.encode('Dal tag')]));
      book = open();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('keeps what it fetched for when there is no network', () async {
      expect((await book.find(local('a.mp3'))).lyrics!.timed, isTrue);
      web.down = true;
      book = open();
      final again = await book.find(local('a.mp3'));
      expect((again.state, again.origin), (LyricsState.found, LyricsOrigin.online));
      // The same song in another place, a second longer.
      expect((await book.find(song(id: 2, path: '${dir.path}/a.mp3', seconds: 153))).state, LyricsState.found);
      expect(web.asked, hasLength(1));
    });

    test('prefers the song\'s own lyrics', () async {
      final tagged = await book.find(local('b.mp3'));
      expect((tagged.origin, tagged.lyrics!.lines.single.text), (LyricsOrigin.tags, 'Dal tag'));
      File('${dir.path}/b.lrc').writeAsStringSync('[00:01.00]Dal\n[00:02.00]file');
      book = open();
      final beside = await book.find(local('b.mp3'));
      expect((beside.origin, beside.lyrics!.timed), (LyricsOrigin.file, true));
      expect(web.asked, isEmpty);
    });

    test('reads a NAS once', () async {
      nas = FakeNas({'m/a.mp3': Uint8List(200), 'm/A.LRC': utf8.encode('[00:01.00]Dal\n[00:02.00]NAS'), 'm/other.lrc': utf8.encode('no')});
      final t = song(path: 'm/a.mp3', size: 200);
      expect((await book.find(t)).lyrics!.lines.last.text, 'NAS');
      final reads = nas!.reads;
      book = open();
      expect((await book.find(t)).origin, LyricsOrigin.file);
      expect(nas!.reads, reads);
      expect(web.asked, isEmpty);
    });

    test('is not sure of "none" while offline', () async {
      web.down = true;
      expect((await book.find(local('a.mp3'))).state, LyricsState.failed);
      web.down = false;
      expect((await book.find(local('a.mp3'))).state, LyricsState.found);
    });

    test('remembers that there are none, until asked', () async {
      web.exact = null;
      expect((await book.find(local('a.mp3'))).state, LyricsState.none);
      final n = web.asked.length;
      book = open();
      expect((await book.find(local('a.mp3'))).state, LyricsState.none);
      expect(web.asked, hasLength(n));
      web.exact = record();
      expect((await book.find(local('a.mp3'), ask: true)).state, LyricsState.found);
    });

    test('stays off the network when told to', () async {
      auto = false;
      expect((await book.find(local('a.mp3'))).state, LyricsState.off);
      expect(web.asked, isEmpty);
      expect((await book.find(local('a.mp3'), ask: true)).state, LyricsState.found);
    });

    test('a choice by hand wins and can be undone', () async {
      final t = local('b.mp3');
      book.choose(t, OnlineLyrics.fromJson(record(plain: 'Scelta', synced: null)));
      book = open();
      expect((await book.find(t)).lyrics!.lines.single.text, 'Scelta');
      book.hide(t);
      book = open();
      expect((await book.find(t)).state, LyricsState.hidden);
      expect((await book.reset(t)).origin, LyricsOrigin.tags);
    });

    test('goes through the library and gives up when offline', () async {
      final songs = [for (var i = 0; i < 6; i++) local('a.mp3', title: 'Canzone numero $i')];
      final r = await book.gather(songs);
      expect((r.found, r.failed), (6, false));
      expect((await book.gather(songs)).found, 6);
      web.down = true;
      final more = await book.gather([for (var i = 0; i < 6; i++) local('a.mp3', title: 'Altra $i')]);
      expect((more.found, more.failed), (0, true));
      expect(web.asked, hasLength(9));
      expect(book.gathering.value, isNull);
    });
  });
}
