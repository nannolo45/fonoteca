import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fonoteca/library/models.dart';
import 'package:fonoteca/sources/source.dart';

const _listing = '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">'
    '<d:response><d:href>/Volume_2/Musica/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>'
    '<d:response><d:href>/Volume_2/Musica/Caff%C3%A8/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>'
    '</d:multistatus>';

void main() {
  final servers = <HttpServer>[];
  final asked = <String>[];
  Future<HttpServer> serve(String name, void Function(HttpRequest) answer) async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    servers.add(s);
    s.listen((r) async {
      asked.add('$name ${r.method} ${r.uri.path} ${r.headers.value('authorization') != null}');
      await r.drain<void>();
      answer(r);
      await r.response.close();
    });
    return s;
  }

  setUp(asked.clear);
  tearDown(() async {
    for (final s in servers) {
      await s.close(force: true);
    }
    servers.clear();
  });
  Future<RemoteStore> open(HttpServer s) => RemoteStore.open(
    RemoteLogin(SourceInfo(id: 1, kind: SourceKind.webdav, name: 'NAS', root: '', host: 'http://127.0.0.1:${s.port}/Volume_2/Musica', user: 'tester'), 'pw'),
  );
  void redirect(HttpRequest r, String to) => r.response
    ..statusCode = 307
    ..headers.set('location', to);

  test('follows a WebDAV server that moved, once', () async {
    final real = await serve('real', (r) {
      if (r.method == 'PROPFIND') {
        r.response
          ..statusCode = 207
          ..write(_listing);
      } else {
        r.response
          ..statusCode = 206
          ..write('abc');
      }
    });
    final old = await serve('old', (r) => redirect(r, 'http://127.0.0.1:${real.port}${r.uri}'));
    final store = await open(old);
    expect((await store.list('')).map((e) => e.path), ['Caffè']);
    expect(await store.read('Caffè/a.mp3', 0, 3), 'abc'.codeUnits);
    expect(asked, ['old PROPFIND /Volume_2/Musica/ true', 'real PROPFIND /Volume_2/Musica/ true', 'real GET /Volume_2/Musica/Caff%C3%A8/a.mp3 true']);
  });

  test('recognises the web page of a NAS', () async {
    final page = await serve('page', (r) => r.uri.path == '/login' ? r.response.write('<html>') : redirect(r, '/login'));
    await expectLater((await open(page)).list(''), throwsA(isA<NotWebDav>()));
    final loop = await serve('loop', (r) => redirect(r, '${r.uri}'));
    await expectLater((await open(loop)).list(''), throwsA(isA<NotWebDav>()));
  });

  test('never takes the password to another host', () async {
    final other = await serve('other', (r) => r.response.statusCode = 207);
    final page = await serve('page', (r) => redirect(r, 'http://localhost:${other.port}/'));
    await expectLater((await open(page)).list(''), throwsA(isA<NotWebDav>()));
    expect(asked, ['page PROPFIND /Volume_2/Musica/ true']);
  });
}
