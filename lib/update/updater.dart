import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// The number of this official build, or 0 for one that anybody else made.
const _build = int.fromEnvironment('FONOTECA_BUILD');

/// What to call this version on screen.
const appVersion = _build > 0 ? '0.1.$_build' : '0.1.0';

/// A newer version waiting on GitHub.
class Update {
  const Update({required this.build, required this.version, required this.news, required this.url, required this.size, required this.sha256});
  final int build;
  final String version;

  /// What changed since the installed version, newest first.
  final List<String> news;
  final Uri url;
  final int size;
  final String sha256;
}

enum UpdateStage { idle, checking, upToDate, available, downloading, installing, needsPermission, failed }

/// Updates the Android app from the releases of this project on GitHub.
///
/// Each release is tagged `android-<build>` and carries one APK, signed with
/// the same key as the installed app; Android refuses anything else. Only
/// official builds carry a build number, so others never offer an update.
class Updater extends ChangeNotifier {
  Updater({http.Client? client, this.installed = _build, Future<Directory> Function()? folder})
    : _http = client ?? http.Client(),
      _folder = folder ?? getApplicationCacheDirectory;

  static const _channel = MethodChannel('fonoteca/update');
  static final _releases = Uri.https('api.github.com', '/repos/nannolo45/fonoteca/releases', {'per_page': '30'});

  final http.Client _http;
  final int installed;
  final Future<Directory> Function() _folder;

  bool get supported => installed > 0 && defaultTargetPlatform == TargetPlatform.android;

  UpdateStage stage = UpdateStage.idle;
  Update? update;

  /// 0..1 while downloading.
  double progress = 0;
  String error = '';
  bool _cancelled = false;

  void _go(UpdateStage s, {String error = ''}) {
    stage = s;
    this.error = error;
    notifyListeners();
  }

  bool get busy => const {UpdateStage.checking, UpdateStage.downloading, UpdateStage.installing}.contains(stage);

  /// Looks for a newer version. Failures are kept quiet unless [loud].
  Future<Update?> check({bool loud = false}) async {
    if (!supported || busy) return null;
    _go(UpdateStage.checking);
    try {
      final r = await _http.get(_releases, headers: const {'accept': 'application/vnd.github+json', 'user-agent': 'Fonoteca'}).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw http.ClientException('GitHub answered ${r.statusCode}');
      update = newest(jsonDecode(utf8.decode(r.bodyBytes)) as List, installed);
      _go(update == null ? UpdateStage.upToDate : UpdateStage.available);
    } on Object {
      update = null;
      loud ? _go(UpdateStage.failed, error: 'Could not reach GitHub. Check your connection and try again.') : _go(UpdateStage.idle);
    }
    return update;
  }

  /// Picks the newest usable release out of GitHub's answer.
  static Update? newest(List<Object?> releases, int installed) {
    final found = <(int, Map<String, Object?>, Map<String, Object?>)>[];
    for (final r in releases.cast<Map<String, Object?>>()) {
      final build = int.tryParse(RegExp(r'^android-(\d+)$').firstMatch('${r['tag_name']}')?[1] ?? '');
      if (build == null || build <= installed || r['draft'] == true || r['prerelease'] == true) continue;
      final apk = ((r['assets'] as List?) ?? const []).cast<Map<String, Object?>>().where((a) => '${a['name']}'.endsWith('.apk') && '${a['digest']}'.startsWith('sha256:')).firstOrNull;
      if (apk != null) found.add((build, r, apk));
    }
    if (found.isEmpty) return null;
    found.sort((a, b) => b.$1 - a.$1);
    final (build, release, apk) = found.first;
    return Update(
      build: build,
      version: '${release['name'] ?? ''}'.replaceFirst('Fonoteca ', ''),
      news: {
        for (final (_, r, _) in found)
          for (final line in const LineSplitter().convert('${r['body'] ?? ''}'))
            if (line.trimLeft().startsWith('- ')) line.trimLeft().substring(2).trim(),
      }.take(12).toList(),
      url: Uri.parse('${apk['browser_download_url']}'),
      size: apk['size']! as int,
      sha256: '${apk['digest']}'.substring(7).toLowerCase(),
    );
  }

  /// Downloads the update and hands it to Android, which asks before installing.
  Future<void> install() async {
    final u = update;
    if (u == null || busy) return;
    _cancelled = false;
    progress = 0;
    _go(UpdateStage.downloading);
    _channel.setMethodCallHandler(_onStatus);
    try {
      if (await _channel.invokeMethod<bool>('allowed') != true) return _go(UpdateStage.needsPermission);
      final file = await download(u);
      if (file == null) return _go(UpdateStage.available);
      _go(UpdateStage.installing);
      await _channel.invokeMethod<void>('install', {'path': file.path});
    } on PlatformException catch (e) {
      _go(UpdateStage.failed, error: 'Android could not install the update. ${e.message ?? ''}'.trim());
    } on _Damaged {
      _go(UpdateStage.failed, error: 'The download was damaged. Try again.');
    } on Object {
      _go(UpdateStage.failed, error: 'The download stopped. Check your connection and try again.');
    }
  }

  void cancel() {
    _cancelled = true;
    if (stage != UpdateStage.downloading && stage != UpdateStage.installing) _go(update == null ? UpdateStage.idle : UpdateStage.available);
  }

  /// Opens Android's "Install unknown apps" page for this app.
  Future<void> openPermission() async {
    await _channel.invokeMethod<void>('openPermission');
    _go(UpdateStage.available);
  }

  @visibleForTesting
  Future<File?> download(Update u) async {
    final dir = Directory('${(await _folder()).path}/updates');
    if (dir.existsSync()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final file = File('${dir.path}/fonoteca-${u.build}.apk');
    final answer = await _http.send(http.Request('GET', u.url)..headers['user-agent'] = 'Fonoteca').timeout(const Duration(seconds: 30));
    if (answer.statusCode != 200) throw http.ClientException('GitHub answered ${answer.statusCode}');
    final out = file.openWrite();
    late Digest digest;
    final hash = sha256.startChunkedConversion(ChunkedConversionSink.withCallback((d) => digest = d.single));
    var done = 0;
    try {
      await for (final chunk in answer.stream.timeout(const Duration(seconds: 30))) {
        if (_cancelled) return null;
        done += chunk.length;
        if (done > u.size) throw _Damaged();
        out.add(chunk);
        hash.add(chunk);
        final now = done / u.size;
        if (now - progress >= 0.01) {
          progress = now;
          notifyListeners();
        }
      }
    } finally {
      await out.close();
      hash.close();
    }
    if (done != u.size || '$digest' != u.sha256) throw _Damaged();
    return file;
  }

  Future<void> _onStatus(MethodCall call) async {
    if (call.method != 'status') return;
    final message = call.arguments as String?;
    // Success needs no answer: Android stops the app and puts the new one in place.
    message == null ? _go(UpdateStage.available) : _go(UpdateStage.failed, error: 'Android could not install the update. $message'.trim());
  }
}

class _Damaged implements Exception {}

final updater = Updater();

/// For when the app starts: asks GitHub at most once a day and returns an
/// update that has not been offered before, or null.
Future<Update?> checkForUpdate() async {
  if (!updater.supported) return null;
  try {
    final note = File('${(await getApplicationSupportDirectory()).path}/update_check.json');
    var last = 0;
    var offered = 0;
    try {
      final j = jsonDecode(await note.readAsString()) as Map<String, Object?>;
      last = j['last']! as int;
      offered = j['offered']! as int;
    } on Object {
      // First run.
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if ((now - last).abs() < const Duration(days: 1).inMilliseconds) return null;
    final u = await updater.check();
    if (u == null && updater.stage != UpdateStage.upToDate) return null;
    await note.writeAsString(jsonEncode({'last': now, 'offered': u?.build ?? offered}));
    return u == null || u.build <= offered ? null : u;
  } on Object {
    return null;
  }
}
