import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../library/models.dart';
import '../library/snapshot.dart' show variousArtists;
import '../library/text.dart';
import 'cleaner.dart';

class OnlineTrack {
  const OnlineTrack(this.disc, this.position, this.title, this.artist, this.lengthMs);
  final int disc;
  final int position;
  final String title;
  final String artist;
  final int lengthMs;
}

class AlbumMatch {
  AlbumMatch({
    required this.releaseId,
    required this.groupId,
    required this.title,
    required this.artist,
    required this.year,
    required this.genre,
    required this.pairs,
    required this.score,
  });
  final String releaseId;
  final String groupId;
  final String title;
  final String artist;
  final int year;
  final String genre;
  final List<(Track, OnlineTrack)> pairs;

  /// 0..1; above [confident] the match is safe to use unattended.
  final double score;
  static const confident = 0.86;
}

/// MusicBrainz for facts, the Cover Art Archive for pictures. Only names,
/// track counts and lengths are sent, never files.
class MusicBrainz {
  MusicBrainz({http.Client? client, this.gap = const Duration(milliseconds: 1100)}) : _http = client ?? http.Client();

  final http.Client _http;

  /// MusicBrainz allows one request per second.
  final Duration gap;
  Future<void> _turn = Future.value();
  static const _headers = {'user-agent': 'Fonoteca/0.1.0', 'accept': 'application/json'};

  Future<Map<String, Object?>> _get(String path, Map<String, String> query) {
    final result = _turn.then((_) => _fetch(Uri.https('musicbrainz.org', '/ws/2/$path', {...query, 'fmt': 'json'})));
    _turn = result.then<void>((_) {}, onError: (_) {}).then((_) => Future<void>.delayed(gap));
    return result;
  }

  Future<Map<String, Object?>> _fetch(Uri uri) async {
    for (var attempt = 0; ; attempt++) {
      final r = await _http.get(uri, headers: _headers).timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, Object?>;
      if ((r.statusCode == 503 || r.statusCode == 429) && attempt < 3) {
        await Future<void>.delayed(gap * (2 << attempt));
        continue;
      }
      throw http.ClientException('MusicBrainz answered ${r.statusCode}', uri);
    }
  }

  static String _quote(String s) => '"${s.replaceAll(RegExp(r'["\\]'), ' ')}"';
  static String _searchable(String album) =>
      removeClutter(album).replaceAll(RegExp(r'\s*[\[(][^\])]*(?:deluxe|remaster|edition|version|bonus|disc|cd)[^\])]*[\])]', caseSensitive: false), '').replaceAll(RegExp(r'\s*[-,:]?\s*(?:cd|disc|disk)\s*\d+$', caseSensitive: false), '').trim();

  /// Finds the release that best explains [album], or null.
  Future<AlbumMatch?> matchAlbum(Album album) async {
    final title = _searchable(repairMojibake(album.title));
    if (title.isEmpty) return null;
    final various = album.artist.isEmpty || album.artist == variousArtists;
    final artist = repairMojibake(withoutFeat(album.artist));
    final found = await _get('release', {
      'query': 'release:${_quote(title)}${various ? '' : ' AND artist:${_quote(artist)}'}',
      'limit': '15',
    });
    final candidates = <(double, String)>[];
    for (final r in _list(found['releases'])) {
      final names = similarity(title, _searchable('${r['title']}'));
      final who = various ? 0.8 : similarity(artist, _credit(r['artist-credit']));
      final count = (r['track-count'] as int?) ?? 0;
      final gapInCount = (count - album.tracks.length).abs();
      // Prefer the edition with the right number of tracks. Owning part of an
      // album is common, owning more than exists is not.
      final fit = gapInCount == 0 ? 1.0 : (count > album.tracks.length ? 0.85 : 0.6);
      final official = r['status'] == 'Official' || r['status'] == null ? 1.0 : 0.9;
      final score = (names * 0.45 + who * 0.4 + fit * 0.15) * official;
      if (names > 0.6 && who > 0.6) candidates.add((score, '${r['id']}'));
    }
    candidates.sort((a, b) => b.$1.compareTo(a.$1));
    AlbumMatch? best;
    for (final (score, id) in candidates.take(3)) {
      final m = await _compare(album, id, score, artist, title);
      if (best == null || m.score > best.score) best = m;
      if (best.score > 0.95) break;
    }
    return best;
  }

  Future<AlbumMatch> _compare(Album album, String id, double nameScore, String artist, String title) async {
    final r = await _get('release/$id', {'inc': 'recordings+artist-credits+release-groups+genres'});
    final online = <OnlineTrack>[];
    for (final m in _list(r['media'])) {
      for (final t in _list(m['tracks'])) {
        final rec = t['recording'] as Map<String, Object?>?;
        online.add(OnlineTrack(
          (m['position'] as int?) ?? 1,
          (t['position'] as int?) ?? 0,
          '${t['title']}',
          _credit(t['artist-credit'] ?? rec?['artist-credit']),
          (t['length'] as int?) ?? (rec?['length'] as int?) ?? 0,
        ));
      }
    }
    final (pairs, quality) = pairTracks(album.tracks, online);
    final group = r['release-group'] as Map<String, Object?>?;
    final genres = [..._list(group?['genres']), ..._list(r['genres'])]
      ..sort((a, b) => ((b['count'] as int?) ?? 0).compareTo((a['count'] as int?) ?? 0));
    return AlbumMatch(
      releaseId: id,
      groupId: '${group?['id'] ?? ''}',
      title: '${r['title']}',
      artist: _credit(r['artist-credit']),
      year: _year('${group?['first-release-date'] ?? ''}') ?? _year('${r['date'] ?? ''}') ?? 0,
      genre: genres.isEmpty ? '' : _capitalise('${genres.first['name']}'),
      pairs: pairs,
      score: nameScore * 0.5 + quality * 0.5,
    );
  }

  /// Front cover, 1200 px at most, or null when nobody has uploaded one.
  Future<Uint8List?> cover(AlbumMatch m) async {
    for (final (kind, id) in [('release', m.releaseId), ('release-group', m.groupId)]) {
      if (id.isEmpty) continue;
      for (final size in const ['front-1200', 'front']) {
        final r = await _http
            .get(Uri.https('coverartarchive.org', '/$kind/$id/$size'), headers: {'user-agent': _headers['user-agent']!})
            .timeout(const Duration(seconds: 40));
        if (r.statusCode == 200) return r.bodyBytes;
        if (r.statusCode != 404) throw http.ClientException('Cover Art Archive answered ${r.statusCode}');
      }
    }
    return null;
  }

  void close() => _http.close();
}

List<Map<String, Object?>> _list(Object? v) => [for (final e in (v as List?) ?? const []) e as Map<String, Object?>];

String _credit(Object? v) => _list(v).map((c) => '${c['name'] ?? (c['artist'] as Map?)?['name'] ?? ''}${c['joinphrase'] ?? ''}').join();

int? _year(String date) => date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null;
String _capitalise(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// Lines local files up with an online track list. Returns the pairs and how
/// well they fit on average (0..1); files without a partner count as misses.
(List<(Track, OnlineTrack)>, double) pairTracks(List<Track> mine, List<OnlineTrack> online) {
  if (mine.isEmpty || online.isEmpty) return (const [], 0);
  final scored = <(double, int, int)>[];
  for (var i = 0; i < mine.length; i++) {
    final t = mine[i];
    final name = parseFileName(t.fileName).title;
    for (var j = 0; j < online.length; j++) {
      final o = online[j];
      var title = t.titleMissing || isPlaceholder(t.title) ? 0.0 : similarity(removeClutter(repairMojibake(t.title)), o.title);
      final viaName = similarity(name, o.title);
      if (viaName > title) title = viaName;
      final known = t.durationMs > 0 && o.lengthMs > 0;
      final off = (t.durationMs - o.lengthMs).abs();
      final length = !known ? 0.6 : (off < 2500 ? 1.0 : (off < 6000 ? 0.7 : (off < 15000 ? 0.3 : 0.0)));
      final place = t.track == o.position && (t.disc == 0 || t.disc == o.disc) ? 1.0 : (t.track == 0 ? 0.5 : 0.0);
      // A track is recognised by its title, or by sitting in the right place
      // with the right length when the title is useless.
      final s = title * 0.6 + length * 0.25 + place * 0.15;
      final blind = place == 1 && known && off < 2500 ? 0.75 : 0.0;
      final v = s > blind ? s : blind;
      if (v > 0.55) scored.add((v, i, j));
    }
  }
  scored.sort((a, b) => b.$1.compareTo(a.$1));
  final usedI = <int>{};
  final usedJ = <int>{};
  final pairs = <(Track, OnlineTrack)>[];
  var total = 0.0;
  for (final (s, i, j) in scored) {
    if (usedI.contains(i) || usedJ.contains(j)) continue;
    usedI.add(i);
    usedJ.add(j);
    pairs.add((mine[i], online[j]));
    total += s;
  }
  return (pairs, total / mine.length);
}

/// Splits a match into gaps that are safe to fill and differences that the
/// user should see first.
({List<Fix> fill, List<Fix> review}) fixesFrom(AlbumMatch m) {
  final fill = <Fix>[];
  final review = <Fix>[];
  final sure = m.score >= AlbumMatch.confident;
  void propose(Track t, String field, Object before, Object after) {
    if (after == '' || after == 0 || before == after) return;
    final empty = before == '' || before == 0 || (before is String && isPlaceholder(before));
    final fix = Fix(t.id, field, before, after, FixKind.online, sure: sure);
    if (empty) {
      (sure ? fill : review).add(fix);
    } else if (after is! String || _worthChanging('$before', after)) {
      review.add(fix);
    }
  }

  final multiDisc = m.pairs.any((p) => p.$2.disc > 1);
  for (final (t, o) in m.pairs) {
    propose(t, 'title', t.titleMissing ? '' : t.title, o.title);
    propose(t, 'artist', t.artist, o.artist);
    propose(t, 'album', t.album, m.title);
    if (m.artist != t.artist || t.albumArtist.isNotEmpty) propose(t, 'album_artist', t.albumArtist, m.artist);
    propose(t, 'track', t.track, o.position);
    if (multiDisc) propose(t, 'disc', t.disc, o.disc);
    if (t.year == 0) propose(t, 'year', 0, m.year);
    if (t.genre.isEmpty) propose(t, 'genre', '', m.genre);
  }
  return (fill: fill, review: review);
}

/// Curly quotes and dashes alone are not worth a question.
bool _worthChanging(String before, String after) {
  String flat(String s) => s.replaceAll(RegExp('[\u2018\u2019\u02bc]'), "'").replaceAll(RegExp('[\u201c\u201d]'), '"').replaceAll(RegExp('[\u2010-\u2015]'), '-').replaceAll('\u2026', '...').trim();
  return flat(before) != flat(after);
}
