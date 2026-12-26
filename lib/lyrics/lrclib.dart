import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:math';

import 'package:http/http.dart' as http;

import '../library/models.dart';
import '../library/text.dart';
import '../meta/cleaner.dart';
import '../update/updater.dart' show appVersion;
import 'lyrics.dart';

/// One set of lyrics that LRCLIB knows.
class OnlineLyrics {
  const OnlineLyrics({required this.title, required this.artist, this.album = '', this.seconds = 0, this.instrumental = false, this.plain = '', this.synced = ''});

  factory OnlineLyrics.fromJson(Map<String, Object?> j) => OnlineLyrics(
    title: j['trackName'] as String? ?? '',
    artist: j['artistName'] as String? ?? '',
    album: j['albumName'] as String? ?? '',
    seconds: (j['duration'] as num?)?.round() ?? 0,
    instrumental: j['instrumental'] == true,
    plain: (j['plainLyrics'] as String? ?? '').trim(),
    synced: (j['syncedLyrics'] as String? ?? '').trim(),
  );

  final String title;
  final String artist;
  final String album;
  final int seconds;
  final bool instrumental;
  final String plain;
  final String synced;

  bool get hasWords => synced.isNotEmpty || plain.isNotEmpty;

  /// Times only fit a recording of the same length; the words fit any.
  String textFor(int trackSeconds) {
    if (synced.isEmpty) return plain;
    if (trackSeconds == 0 || (seconds - trackSeconds).abs() <= 3) return synced;
    return plain.isNotEmpty ? plain : Lyrics.parse(synced)?.plainText ?? '';
  }
}

/// lrclib.net, a free and open lyrics database. Only the artist, title, album
/// and length of a song are sent.
class LrcLib {
  LrcLib({http.Client? client, this.gap = const Duration(milliseconds: 300)}) : _http = client ?? http.Client();

  final http.Client _http;

  /// LRCLIB asks for a pause between requests, and for one at a time.
  final Duration gap;
  Future<void> _turn = Future.value();
  final _random = Random();
  static const _headers = {'user-agent': 'Fonoteca/$appVersion', 'accept': 'application/json'};

  /// Null when there is no such record.
  Future<Object?> _get(String path, Map<String, String> query) {
    final result = _turn.then((_) => _fetch(Uri.https('lrclib.net', '/api/$path', query)));
    _turn = result.then<void>((_) {}, onError: (_) {}).then((_) => Future<void>.delayed(gap));
    return result;
  }

  Future<Object?> _fetch(Uri uri) async {
    for (var attempt = 0; ; attempt++) {
      final r = await _http.get(uri, headers: _headers).timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) return jsonDecode(utf8.decode(r.bodyBytes));
      // 400 is a title or length that it cannot search for.
      if (r.statusCode == 404 || r.statusCode == 400) return null;
      final wait = _retryAfter(r.headers['retry-after']);
      if (attempt == 2 || (r.statusCode != 429 && r.statusCode != 503) || wait > const Duration(minutes: 2)) {
        throw http.ClientException('LRCLIB answered ${r.statusCode}', uri);
      }
      // The extra keeps many waiting players from returning all at once.
      await Future<void>.delayed(wait * (1 + _random.nextDouble() * 0.3));
    }
  }

  static Duration _retryAfter(String? value) {
    if (value == null) return const Duration(seconds: 2);
    final seconds = int.tryParse(value.trim());
    if (seconds != null) return Duration(seconds: max(1, seconds));
    try {
      final wait = HttpDate.parse(value).difference(DateTime.now());
      return wait > const Duration(seconds: 1) ? wait : const Duration(seconds: 1);
    } on Object {
      return const Duration(seconds: 5);
    }
  }

  /// The names to look for, free of clutter such as "(Official Video)".
  static ({String title, String artist}) namesOf(Track t) => (
    title: t.titleMissing || isPlaceholder(t.title) ? '' : removeClutter(repairMojibake(t.title)),
    artist: isPlaceholder(t.artist) ? '' : withoutFeat(splitArtists(repairMojibake(t.artist)).first),
  );

  /// The lyrics that belong to [t], or null.
  Future<OnlineLyrics?> match(Track t) async {
    final (:title, :artist) = namesOf(t);
    if (title.isEmpty || artist.isEmpty) return null;
    final seconds = (t.durationMs / 1000).round();
    final exact = await _get('get', {
      'track_name': title,
      'artist_name': artist,
      if (t.album.isNotEmpty) 'album_name': t.album,
      if (seconds > 0 && seconds <= 3600) 'duration': '$seconds',
    });
    if (exact is Map<String, Object?>) {
      final found = OnlineLyrics.fromJson(exact);
      if (found.synced.isNotEmpty || found.instrumental) return found;
      // Only plain words: another edition may well have times.
      return _best(await search(title: title, artist: artist), title, artist, seconds, timedOnly: true) ?? (found.hasWords ? found : null);
    }
    return _best(await search(title: title, artist: artist), title, artist, seconds);
  }

  static OnlineLyrics? _best(List<OnlineLyrics> found, String title, String artist, int seconds, {bool timedOnly = false}) {
    OnlineLyrics? best;
    var top = 0.0;
    for (final l in found) {
      final gap = seconds == 0 || l.seconds == 0 ? 4 : (l.seconds - seconds).abs();
      final fits = gap <= 3;
      if (timedOnly && !(fits && l.synced.isNotEmpty)) continue;
      if (!l.hasWords && !(l.instrumental && fits)) continue;
      final names = similarity(title, removeClutter(l.title));
      final who = max(similarity(artist, l.artist), splitArtists(l.artist).map((a) => similarity(artist, a)).reduce(max));
      // Another length can mean another song of the same name, so be stricter.
      if (names < (fits ? 0.8 : 0.92) || who < (fits ? 0.75 : 0.9)) continue;
      final score = names + who + (fits ? 1 - gap * 0.1 : 0) + (l.synced.isNotEmpty ? 0.5 : 0) - (l.instrumental ? 1 : 0);
      if (score > top) {
        top = score;
        best = l;
      }
    }
    return best;
  }

  /// Up to 20 candidates, by names or by [words] from any field.
  Future<List<OnlineLyrics>> search({String title = '', String artist = '', String words = ''}) async {
    final found = await _get('search', words.isNotEmpty ? {'q': words} : {'track_name': title, 'artist_name': artist});
    return [
      for (final j in found is List ? found : const <Object?>[])
        if (j is Map<String, Object?>) OnlineLyrics.fromJson(j),
    ];
  }

  void close() => _http.close();
}
