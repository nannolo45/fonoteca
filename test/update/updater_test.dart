import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fonoteca/update/updater.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Map<String, Object?> release(String tag, {String body = '', bool draft = false, bool apk = true}) => {
    'tag_name': tag, 'name': 'Fonoteca 0.2.0', 'body': body, 'draft': draft, 'prerelease': false, //
    'assets': [
      if (apk) {'name': 'fonoteca.apk', 'size': 3, 'digest': 'sha256:AB', 'browser_download_url': 'https://github.com/x/$tag.apk'},
    ],
  };

  test('picks the newest release and collects the news since the installed one', () {
    final u = Updater.newest([
      release('v0.2.0'),
      release('android-20', body: 'Hello\n- Newest\n- Same'),
      release('android-22', body: '- Not out yet', draft: true),
      release('android-23', apk: false),
      release('android-9', body: '- Old'),
      release('android-18', body: '- Same\r\n- Older\r\n'),
    ], 9)!;
    expect((u.build, u.version, '${u.url}', u.sha256), (20, '0.2.0', 'https://github.com/x/android-20.apk', 'ab'));
    expect(u.news, ['Newest', 'Same', 'Older']);
    expect(Updater.newest([release('android-20')], 20), isNull);
    expect(Updater.newest(const [], 1), isNull);
  });

  test('keeps only an undamaged download', () async {
    final dir = Directory.systemTemp.createTempSync('fono_update');
    addTearDown(() => dir.deleteSync(recursive: true));
    final bytes = List.generate(5000, (i) => i % 251);
    final u = Updater(installed: 1, client: MockClient((_) async => http.Response.bytes(bytes, 200)), folder: () async => dir);
    Update of(int size, String hash) => Update(build: 2, version: '2', news: const [], url: Uri.parse('https://x/y'), size: size, sha256: hash);
    final file = (await u.download(of(5000, '${sha256.convert(bytes)}')))!;
    expect(file.readAsBytesSync(), bytes);
    await expectLater(u.download(of(5000, '${sha256.convert([1])}')), throwsA(anything));
    await expectLater(u.download(of(4000, '${sha256.convert(bytes)}')), throwsA(anything));
    await expectLater(u.download(of(6000, '${sha256.convert(bytes)}')), throwsA(anything));
  });
}
