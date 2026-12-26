import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fonoteca/library/database.dart';
import 'package:fonoteca/library/scanner.dart';
import 'package:fonoteca/library/snapshot.dart';
import 'package:fonoteca/sources/shared_folder.dart';
import 'package:fonoteca/sources/source.dart';

/// Stands in for the Android side: ids say nothing about names or folders.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('fonoteca/shared_folders');
  late Directory dir;
  late Uint8List song;
  final calls = <String>[];
  String? broken;
  var silent = false;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('fono_shared');
    final r = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=duration=1', '-metadata', 'title=Teardrop', '-metadata', 'artist=Massive Attack', '-metadata', 'album=Mezzanine', '${dir.path}/a.mp3']);
    expect(r.exitCode, 0);
    song = File('${dir.path}/a.mp3').readAsBytesSync();
  });
  tearDownAll(() => dir.deleteSync(recursive: true));
  setUp(() {
    calls.clear();
    broken = null;
    silent = false;
    Map<String, List<List<Object>>> children() => {
      'r7': [
        ['x1', 'Mezzanine', true, 0, 0],
        ['x2', 'notes.txt', false, 5, 0],
        if (silent) ['x3', 'Other.mp3', false, song.length, 1700000000000],
      ],
      'x1': [
        ['q9', '03 Teardrop.mp3', false, song.length, 1700000000000],
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      final a = call.arguments as Map<Object?, Object?>;
      calls.add('${call.method} ${a['id'] ?? ''}'.trim());
      if (broken != null) throw PlatformException(code: broken!);
      return switch (call.method) {
        'root' => {'id': 'r7', 'name': 'NAS music'},
        'list' => silent && a['id'] == 'x1' ? const <Object>[] : children()[a['id']],
        'read' => Uint8List.sublistView(song, a['offset']! as int, ((a['offset']! as int) + (a['length']! as int)).clamp(0, song.length)),
        _ => null,
      };
    });
  });

  test('a folder from another app is scanned and read', () async {
    final picked = await SharedFolderStore.keep(Uri.parse('content://files.example/tree/r7'));
    expect((picked.name, picked.share, picked.remote, picked.hasPassword), ('NAS music', 'r7', true, false));

    final path = '${dir.path}/library.db';
    final db = openDatabase(path)
      ..execute('INSERT INTO sources(kind, name, root, host, share) VALUES(?, ?, ?, ?, ?)', [picked.kind.name, picked.name, picked.root, picked.host, picked.share]);
    final source = readSources(db).single;
    db.close();
    final login = RemoteLogin(source, '');
    final result = await runScan(ScanRequest(path, '${dir.path}/art', [login]), (_) {});
    expect(result.failed, isEmpty);
    expect(result.added, 1);
    final track = loadSnapshot(path).tracks.single;
    expect((track.title, track.album, track.path), ('Teardrop', 'Mezzanine', 'Mezzanine/03 Teardrop.mp3'));

    // After a restart nothing is known but the path.
    calls.clear();
    final fresh = await RemoteStore.open(login);
    expect(await fresh.read(track.path, 10, 20), song.sublist(10, 30));
    expect(await fresh.read(track.path, 30, 20), song.sublist(30, 50));
    expect(calls, ['list r7', 'list x1', 'read q9', 'read q9']);
    expect(await fresh.size(track.path), song.length);
    expect(() => fresh.replace(track.path, const Stream.empty(), 0), throwsA(isA<SourceProblem>()));
  });

  test('a folder that is gone says so and keeps the library', () async {
    final path = '${dir.path}/library.db';
    final db = openDatabase(path);
    final login = RemoteLogin(readSources(db).single, '');
    db.close();
    broken = 'denied';
    final result = await runScan(ScanRequest(path, '${dir.path}/art', [login]), (_) {});
    expect(result.failed.values.single, contains('add it again'));
    expect(loadSnapshot(path).tracks, hasLength(1));
  });

  test('a folder that suddenly looks empty keeps its songs', () async {
    final path = '${dir.path}/library.db';
    final db = openDatabase(path);
    final login = RemoteLogin(readSources(db).single, '');
    db.close();
    silent = true;
    final result = await runScan(ScanRequest(path, '${dir.path}/art', [login]), (_) {});
    expect(result.removed, 0);
    expect(loadSnapshot(path).tracks, hasLength(2));
  });
}
