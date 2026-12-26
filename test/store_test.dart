import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide Tags;
import 'package:fonoteca/library/models.dart';
import 'package:fonoteca/library/store.dart';
import 'package:fonoteca/meta/cleaner.dart';
import 'package:fonoteca/meta/musicbrainz.dart';
import 'package:fonoteca/player/player.dart';
import 'package:fonoteca/tags/byte_source.dart';
import 'package:fonoteca/tags/tag_reader.dart';
import 'package:media_kit/media_kit.dart' hide Track;

bool get hasMpv {
  try {
    DynamicLibrary.open('libmpv.so.2');
    return true;
  } on Object {
    return false;
  }
}

Future<void> until(bool Function() ready, [String what = 'condition']) async {
  for (var i = 0; i < 400; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('Timed out waiting for $what');
}

/// Knows a record for every stray song, and no albums.
class _FakeOnline extends MusicBrainz {
  final songs = <String>[];
  final albums = <String>[];

  @override
  Future<List<Fix>> matchSong(Track t) async {
    songs.add(t.title);
    return [
      Fix(t.id, 'album', t.album, 'Found', FixKind.online),
      Fix(t.id, 'year', t.year, 1999, FixKind.online, sure: false),
      Fix(t.id, 'title', t.title, 'Better', FixKind.online),
    ];
  }

  @override
  Future<AlbumMatch?> matchAlbum(Album a) async {
    albums.add(a.title);
    return null;
  }
}

void main() {
  if (!hasMpv) {
    test('store and player', () {}, skip: 'libmpv is not installed');
    return;
  }
  late Directory dir;
  late Store store;
  late PlayerController player;

  Future<Store> open([MusicBrainz? online]) async {
    final s = Store('${dir.path}/data', online: online);
    s.set('auto_online', false);
    await s.player.setEngineOption('ao', 'null');
    await s.start();
    return s;
  }

  Track byTitle(String t) => store.library.tracks.firstWhere((x) => x.title == t);

  setUpAll(() => MediaKit.ensureInitialized());
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('fono_store');
    Directory('${dir.path}/music').createSync();
    for (var i = 1; i <= 4; i++) {
      final r = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=${i}00:duration=2', '-metadata', 'title=T$i', '-metadata', 'artist=A', '-metadata', 'album=LP', '-metadata', 'track=$i', '${dir.path}/music/$i.mp3']);
      expect(r.exitCode, 0);
    }
    store = await open();
    player = store.player;
    await store.addSource(SourceInfo(id: 0, kind: SourceKind.local, name: 'Music', root: '${dir.path}/music'));
    await until(() => store.library.tracks.length == 4 && store.scanning.value == null, 'the scan');
  });
  tearDown(() async {
    await store.close();
    dir.deleteSync(recursive: true);
  });

  List<Track> album() => store.library.albums.single.tracks;
  String now() => player.track?.title ?? '';

  test('plays through the queue by itself and stops at the end', () async {
    final heard = <String>[];
    player.current.addListener(() => heard.add(now()));
    await player.playAll(album(), start: 1);
    await until(() => !player.playing.value, 'the end');
    expect(heard, ['T2', 'T3', 'T4', 'T1']);
    expect(byTitle('T3').plays, 1);
    expect(byTitle('T1').plays, 0);
    // Pressing play starts over.
    await player.play();
    await until(() => player.position.value > const Duration(milliseconds: 300), 'playback');
    expect(now(), 'T1');
  });

  test('skips, repeats, queues and shuffles', () async {
    await player.playAll(album());
    unawaited(player.next());
    unawaited(player.next());
    await player.next();
    expect(now(), 'T4');
    player.setRepeat(RepeatKind.all);
    await player.next();
    expect(now(), 'T1');
    await player.previous();
    expect(now(), 'T4');

    // Changing what comes next while playing is honoured.
    player.setRepeat(RepeatKind.off);
    player.playNext([byTitle('T2')]);
    await until(() => now() == 'T2', 'the queued song');
    await until(() => player.position.value > const Duration(milliseconds: 200), 'playback');

    player.setShuffle(true);
    expect(player.queue.value.first.track.title, 'T2');
    expect(player.queue.value, hasLength(5));
    player.setShuffle(false);
    expect(player.queue.value.map((e) => e.track.title), ['T1', 'T2', 'T3', 'T4', 'T2']);

    player.setRepeat(RepeatKind.one);
    await player.seek(const Duration(milliseconds: 1700));
    await until(() => player.position.value < const Duration(milliseconds: 1000), 'the loop');
    expect(now(), 'T2');
    player.removeEntry(player.current.value!);
    expect(player.queue.value, hasLength(4));
  });

  test('skips a file that cannot be played', () async {
    File('${dir.path}/music/2.mp3').deleteSync();
    final said = <String>[];
    store.messages.listen(said.add);
    await player.playAll(album(), start: 0);
    await until(() => now() == 'T3', 'the song after the broken one');
    await until(() => player.position.value > const Duration(milliseconds: 300), 'playback');
    expect(said.single, contains('T2'));
  });

  test('resumes the queue after a restart', () async {
    await player.playAll(album(), start: 2);
    await until(() => player.position.value > const Duration(milliseconds: 600), 'playback');
    await player.pause();
    await store.close();
    store = await open();
    player = store.player;
    expect(now(), 'T3');
    expect(player.playing.value, isFalse);
    final at = player.position.value;
    expect(at.inMilliseconds, greaterThan(500));
    await until(() => store.scanning.value == null);
    await player.play();
    await until(() => player.position.value > at + const Duration(milliseconds: 300), 'playback');
    expect(now(), 'T3');
  });

  test('edits can be undone, with and without writing files', () async {
    final before = File('${dir.path}/music/1.mp3').readAsBytesSync();
    final id = byTitle('T1').id;
    await store.applyChanges('x', [(trackId: id, field: 'title', value: 'New'), (trackId: id, field: 'year', value: 1980)]);
    expect((byTitle('New').year, store.unwrittenTracks), (1980, 1));
    expect(File('${dir.path}/music/1.mp3').readAsBytesSync(), before);

    await store.setWriteFiles(true);
    store.writeAllToFiles();
    await until(() => store.unwrittenTracks == 0 && store.scanning.value == null && store.writing.value == null, 'writing');
    Future<String?> inFile() async {
      final s = LocalFileSource('${dir.path}/music/1.mp3');
      final t = await readTags(s, '1.mp3');
      s.close();
      return t.title;
    }

    expect(await inFile(), 'New');
    await store.undo(store.history().single.id);
    await until(() => store.scanning.value == null && store.writing.value == null, 'undo');
    await until(() => store.unwrittenTracks == 0, 'undo in the file');
    expect(await inFile(), 'T1');
    expect(byTitle('T1').year, 0);
    expect(store.history(), isEmpty);
  });

  test('playlists survive a restart and suggestions are applied', () async {
    final id = store.createPlaylist('Mix');
    store.addToPlaylist(id, [byTitle('T3'), byTitle('T1')]);
    File('${dir.path}/music/1.mp3').copySync('${dir.path}/music/05 - B - Extra (Official Video).mp3');
    await store.applyChanges('mess', [(trackId: byTitle('T2').id, field: 'title', value: 'T2 [HD]')]);
    final fixes = await store.suggestions();
    expect(fixes.map((f) => (f.before, f.after, f.kind)), [('T2 [HD]', 'T2', FixKind.junk)]);
    await store.applyFixes(fixes);
    expect(await store.suggestions(), isEmpty);
    await store.reload();
    expect(store.library.playlists.single.trackIds, [byTitle('T3').id, byTitle('T1').id]);
  });

  test('stray songs get their album online, then the album is looked up', () async {
    final id = byTitle('T1').id;
    await store.applyChanges('x', [(trackId: id, field: 'album', value: '')]);
    await store.close();
    final online = _FakeOnline();
    store = await open(online);
    await until(() => store.loaded && store.scanning.value == null, 'the start');
    store.set('auto_online', true);
    await store.lookUpMissing();
    expect([online.songs, online.albums], [['T1'], ['LP', 'Found']]);
    // Gaps are filled; what was already there, or is unsure, waits for a yes.
    expect((byTitle('T1').album, byTitle('T1').year), ('Found', 0));
    final waiting = (await store.suggestions()).where((f) => f.kind == FixKind.online);
    expect({for (final f in waiting) f.field: f.sure}, {'year': false, 'title': true});
    await store.lookUpMissing();
    expect(online.songs, ['T1']);
  });
}
