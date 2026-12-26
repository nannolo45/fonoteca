// Runs against real servers on this machine; see test/nas/README.md.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart' hide Tags;
import 'package:fonoteca/library/database.dart';
import 'package:fonoteca/library/models.dart';
import 'package:fonoteca/library/scanner.dart';
import 'package:fonoteca/sources/source.dart';
import 'package:fonoteca/sources/stream_server.dart';
import 'package:fonoteca/tags/file_update.dart';

void main() {
  final env = Platform.environment;
  final logins = <String, RemoteLogin>{
    if (env['TEST_SMB_HOST'] case final h?)
      'SMB': RemoteLogin(
        SourceInfo(id: 1, kind: SourceKind.smb, name: 'NAS', root: 'Àlbum & Co', host: h, share: env['TEST_SMB_SHARE'] ?? 'music', user: env['TEST_USER'] ?? ''),
        env['TEST_PASSWORD'] ?? '',
      ),
    if (env['TEST_DAV_URL'] case final u?)
      'WebDAV': RemoteLogin(
        SourceInfo(id: 1, kind: SourceKind.webdav, name: 'NAS', root: 'Àlbum & Co', host: u, user: env['TEST_USER'] ?? ''),
        env['TEST_PASSWORD'] ?? '',
      ),
  };
  if (logins.isEmpty) {
    test('NAS tests', () {}, skip: 'Set TEST_SMB_HOST or TEST_DAV_URL');
    return;
  }
  // The folder both servers share.
  final shared = Directory(env['TEST_SHARED_DIR']!);

  for (final MapEntry(key: name, value: login) in logins.entries) {
    group(name, () {
      late Directory dir;
      late String db;
      setUp(() {
        dir = Directory.systemTemp.createTempSync('fono_nas');
        db = '${dir.path}/l.db';
        final music = Directory('${shared.path}/Àlbum & Co/CD 1')..createSync(recursive: true);
        Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=700x700', '-frames:v', '1', '-y', '${dir.path}/c.png']);
        for (final (i, ext) in ['mp3', 'flac', 'm4a'].indexed) {
          final r = Process.runSync('ffmpeg', [
            '-v', 'error', '-y', '-f', 'lavfi', '-i', 'anoisesrc=duration=8', '-i', '${dir.path}/c.png', '-map', '0', '-map', '1', //
            '-c:v', 'copy', '-disposition:v', 'attached_pic', '-metadata', 'title=Sòng #${i + 1} 100%', '-metadata', 'artist=Björk',
            '-metadata', 'album=LP', '-metadata', 'track=${i + 1}', '${music.path}/${i + 1} Sòng #100% a+b.$ext',
          ]);
          expect(r.exitCode, 0, reason: '${r.stderr}');
        }
        final d = openDatabase(db);
        final s = login.source;
        d.execute('INSERT INTO sources(id, kind, name, root, host, share, user) VALUES(1, ?, ?, ?, ?, ?, ?)', [s.kind.name, s.name, s.root, s.host, s.share, s.user]);
        d.close();
      });
      tearDown(() {
        dir.deleteSync(recursive: true);
        Directory('${shared.path}/Àlbum & Co').deleteSync(recursive: true);
      });
      Future<ScanResult> scan() => scanLibrary(ScanRequest(db, '${dir.path}/art', [login]), (_) {});

      test('scans, streams and rewrites', () async {
        var r = await scan();
        expect(r.failed, isEmpty);
        expect(r.added, 3);
        final d = openDatabase(db);
        final rows = d.select('SELECT * FROM tracks ORDER BY path');
        expect(rows.map((r) => r['title']), ['Sòng #1 100%', 'Sòng #2 100%', 'Sòng #3 100%']);
        expect(rows.every((r) => (r['art'] as String).isNotEmpty && (r['duration'] as int) > 7900), isTrue);
        expect((await scan()).changed, isFalse);

        // Streaming returns exactly the bytes of the file, from any position.
        final row = rows[1];
        final original = File('${shared.path}/${row['path']}').readAsBytesSync();
        final server = StreamServer((_) => login);
        final t = Track(
          id: 1, sourceId: 1, path: row['path'] as String, title: '', artist: '', album: '', albumArtist: '', genre: '', composer: '', //
          year: 0, track: 0, disc: 0, compilation: false, durationMs: 0, bitrate: 0, sampleRate: 0, bitDepth: 0, codec: '', lossless: true,
          size: row['size'] as int, added: 0, modified: 0, art: '', offline: '', titleMissing: false, plays: 0, lastPlayed: 0, favourite: false,
        );
        final url = Uri.parse(await server.urlFor(t));
        final client = HttpClient();
        Future<(int, Uint8List)> get(String? range) async {
          final q = await client.getUrl(url);
          if (range != null) q.headers.set('range', range);
          final a = await q.close();
          final b = BytesBuilder();
          await a.forEach(b.add);
          return (a.statusCode, b.takeBytes());
        }

        expect((await get(null)).$2, original);
        final (status, part) = await get('bytes=100000-');
        expect(status, 206);
        expect(part, original.sublist(100000));
        expect((await get('bytes=5-9')).$2, original.sublist(5, 10));
        final wrong = await (await client.getUrl(url.replace(path: '/nope/1/x'))).close();
        expect(wrong.statusCode, 404);
        client.close(force: true);
        await server.close();

        // Tags written to the NAS survive a rescan, and no temporary files stay behind.
        final errors = await updateFiles([
          for (final r in rows) FileUpdate(r['path'] as String, r['size'] as int, login, {'title': 'Néw ${r['track']}', 'year': 1997}, '${dir.path}/art'),
        ]);
        expect(errors, isEmpty);
        r = await scan();
        expect(r.updated, 3);
        expect(d.select('SELECT title, year FROM tracks ORDER BY path').map((r) => '${r['title']} ${r['year']}'), ['Néw 1 1997', 'Néw 2 1997', 'Néw 3 1997']);
        expect(Directory('${shared.path}/Àlbum & Co/CD 1').listSync(), hasLength(3));
        d.close();
      });

      test('explains a wrong password', () async {
        try {
          final s = await RemoteStore.open(RemoteLogin(login.source, 'wrong'));
          await s.list('');
          fail('connected with a wrong password');
        } on Object catch (e) {
          expect(friendlyNetworkError(e), contains('password'));
        }
      });
    });
  }
}
