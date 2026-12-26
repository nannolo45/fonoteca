import 'dart:convert';

import '../library/models.dart';
import '../library/text.dart';

/// Why a change is proposed. Order is the order on screen.
enum FixKind {
  online('Matched online'),
  encoding('Garbled characters'),
  junk('Clutter in names'),
  missing('Missing tags, from file names'),
  trackNumber('Track numbers'),
  spelling('Same name, different spelling'),
  capitals('All capitals');

  const FixKind(this.label);
  final String label;
}

class Fix {
  const Fix(this.trackId, this.field, this.before, this.after, this.kind, {this.sure = true});
  final int trackId;
  final String field;
  final Object before;
  final Object after;
  final FixKind kind;

  /// Sure fixes start ticked, the rest need a look.
  final bool sure;
}

// ---------------------------------------------------------------- Encoding

const _cp1252 = {
  0x20ac: 0x80, 0x201a: 0x82, 0x192: 0x83, 0x201e: 0x84, 0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87, //
  0x2c6: 0x88, 0x2030: 0x89, 0x160: 0x8a, 0x2039: 0x8b, 0x152: 0x8c, 0x17d: 0x8e, 0x2018: 0x91,
  0x2019: 0x92, 0x201c: 0x93, 0x201d: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x2dc: 0x98,
  0x2122: 0x99, 0x161: 0x9a, 0x203a: 0x9b, 0x153: 0x9c, 0x17e: 0x9e, 0x178: 0x9f,
};

/// Undoes UTF-8 that was read as Windows-1252 ("CafÃ©"), possibly twice.
String repairMojibake(String s) {
  var current = s;
  for (var round = 0; round < 3; round++) {
    final bytes = <int>[];
    var high = false;
    for (final c in current.runes) {
      final b = c < 0x100 ? c : _cp1252[c];
      if (b == null) return current;
      if (b >= 0x80) high = true;
      bytes.add(b);
    }
    if (!high) return current;
    try {
      current = utf8.decode(bytes);
    } on FormatException {
      return current;
    }
  }
  return current;
}

/// Undoes Cyrillic that was read as Latin-1 ("Ìóìèé Òðîëëü").
String repairCyrillic(String s) {
  var high = 0;
  var letters = 0;
  for (final c in s.codeUnits) {
    if (c >= 0x100) return s;
    if (c >= 0xc0 || c == 0xa8 || c == 0xb8) high++;
    if (c >= 0xc0 || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)) letters++;
  }
  if (high < 4 || high < letters * 0.8) return s;
  return String.fromCharCodes(
    s.codeUnits.map((c) => c >= 0xc0 ? c - 0xc0 + 0x410 : (c == 0xa8 ? 0x401 : (c == 0xb8 ? 0x451 : c))),
  );
}

const _entities = {'&amp;': '&', '&quot;': '"', '&#39;': "'", '&#039;': "'", '&apos;': "'", '&lt;': '<', '&gt;': '>', '&nbsp;': ' '};

// ---------------------------------------------------------------- Clutter

final _junkBracket = RegExp(
  r'\s*[\[(](?:'
  r'(?:the\s+)?(?:official|offizielles?|oficial|ufficiale)\b[^\])]*'
  r'|(?:official\s+)?(?:music\s+|lyrics?\s+)?(?:video|audio|visuali[sz]er)(?:\s+(?:hd|hq|4k|officiel|ufficiale))?'
  r'|(?:with\s+)?lyrics?|testo|letra|hd|hq|4k|1080p|720p|full\s+hd'
  r'|(?:cbr\s*|vbr\s*)?\d{3}\s*kbps|free\s+download|explicit|m/?v'
  r'|(?:www\.)?[\w-]+\.(?:com|net|org|ru|info|me|cc|biz|to)'
  r')[\])]',
  caseSensitive: false,
);
final _junkTail = RegExp(
  r'(?:\s+[-|]\s*youtube|\s*[-_|]?\s*\(?(?:https?://)?www\.[\w.-]+\.\w{2,4}\)?|\s*[-_]?\s*\d{3}\s*kbps|\.(?:mp3|flac|m4a|wav|ogg|wma|opus))\s*$',
  caseSensitive: false,
);
final _junkHead = RegExp(r'^\s*[\[(]?(?:https?://)?www\.[\w.-]+\.\w{2,4}[\])]?\s*[-_|]?\s*', caseSensitive: false);

String removeClutter(String s, {bool title = true}) {
  var v = s;
  _entities.forEach((k, r) => v = v.replaceAll(k, r));
  if (RegExp(r'%[0-9a-fA-F]{2}').hasMatch(v)) {
    try {
      v = Uri.decodeComponent(v);
    } on Object {
      // A literal percent sign.
    }
  }
  if (title) v = v.replaceAll(_junkBracket, '');
  String before;
  do {
    before = v;
    v = v.replaceFirst(_junkTail, '').replaceFirst(_junkHead, '');
  } while (v != before);
  if (!v.contains(' ') && v.contains('_')) v = v.replaceAll('_', ' ');
  v = v.replaceAll(RegExp(r'[\s\u00a0\u200b]+'), ' ').trim();
  return v.isEmpty ? s.trim() : v;
}

// ---------------------------------------------------------------- File names

class NameParts {
  const NameParts({this.track, this.artist, this.title = ''});
  final int? track;
  final String? artist;
  final String title;
}

final _leadingNumber = RegExp(r'^(?:cd\s?\d+[\s._-]+)?(?:(\d)-)?(\d{1,3})(?:\s*[.)\]_-]+\s*|\s+)(?=\D|\d{2,}\D)', caseSensitive: false);

/// Reads "03 - Artist - Title", "1-03 Title", "Artist - Title" and friends.
NameParts parseFileName(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final stem = (dot > 0 ? fileName.substring(0, dot) : fileName).replaceFirstMapped(RegExp(r'^(\d{1,3})_+(?=\D)'), (m) => '${m[1]}. ');
  var s = removeClutter(repairMojibake(stem));
  if (s.contains('_')) s = s.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').replaceFirst(RegExp(r'\.\s*-\s*'), '. ').trim();
  int? track;
  final m = _leadingNumber.firstMatch(s);
  // "99 Luftballons" and "7 rings" are titles: a bare space needs a zero-padded
  // or two-digit number followed by another separator later on.
  if (m != null && (m[0]!.contains(RegExp(r'[.)\]_-]')) || m[2]!.startsWith('0'))) {
    final n = int.parse(m[2]!);
    if (n > 0) {
      track = n;
      s = s.substring(m.end).trim();
    }
  }
  final parts = s.split(RegExp(r'\s+[-–—]\s+'));
  if (parts.length >= 2) {
    if (track == null && RegExp(r'^\d{1,3}$').hasMatch(parts[0])) {
      return NameParts(track: int.parse(parts[0]), title: parts.sublist(1).join(' - '));
    }
    return NameParts(track: track, artist: parts[0], title: parts.sublist(1).join(' - '));
  }
  return NameParts(track: track, title: s);
}

final _placeholder = RegExp(
  r'^(?:<?unknown>?(?:\s+(?:artist|album|title))?|untitled|track\s*\d+|traccia\s*\d+|piste\s*\d+|audiotrack\s*\d+|no\s+(?:artist|title|album)|artista sconosciuto|sconosciuto|new artist|n/?a|\W*)$',
  caseSensitive: false,
);
bool isPlaceholder(String s) => _placeholder.hasMatch(s.trim());

const _smallWords = {'a', 'an', 'and', 'as', 'at', 'but', 'by', 'for', 'in', 'of', 'on', 'or', 'the', 'to', 'vs', 'with', 'di', 'e', 'la', 'il', 'da', 'de', 'del', 'y'};

String titleCase(String s) {
  final words = s.toLowerCase().split(' ');
  for (var i = 0; i < words.length; i++) {
    final w = words[i];
    if (w.isEmpty || (i > 0 && i < words.length - 1 && _smallWords.contains(w))) continue;
    final at = w.indexOf(RegExp(r'[\p{L}]', unicode: true));
    if (at >= 0) words[i] = w.substring(0, at) + w[at].toUpperCase() + w.substring(at + 1);
  }
  return words.join(' ');
}

bool _shouting(String s) {
  final letters = s.replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
  return letters.length > 5 && s.trim().contains(' ') && letters == letters.toUpperCase() && letters != letters.toLowerCase();
}

// ---------------------------------------------------------------- Whole library

/// Everything that can be repaired without the internet. Pure, so it can run
/// in a background isolate.
List<Fix> findFixes(List<Track> tracks) {
  final fixes = <Fix>[];

  // Most common spelling of each name across the library.
  final names = <String, Map<String, int>>{};
  final genres = <String, Map<String, int>>{};
  void count(Map<String, Map<String, int>> into, String v) {
    if (v.isEmpty) return;
    into.putIfAbsent(looseKey(v), () => {}).update(v, (n) => n + 1, ifAbsent: () => 1);
  }

  String tidy(String s, {bool title = false}) =>
      removeClutter(repairCyrillic(repairMojibake(s)), title: title);
  for (final t in tracks) {
    count(names, tidy(t.artist));
    count(names, tidy(t.albumArtist));
    count(genres, tidy(t.genre));
  }
  String common(Map<String, Map<String, int>> from, String v) {
    final options = from[looseKey(v)];
    if (options == null || options.length < 2) return v;
    var best = v;
    options.forEach((name, n) {
      final b = options[best] ?? 0;
      if (n > b || (n == b && !_shouting(name) && name.compareTo(best) < 0 && name != name.toLowerCase())) best = name;
    });
    return best;
  }

  for (final t in tracks) {
    final parts = parseFileName(t.fileName);
    var artistNow = t.artist;
    void text(String field, String value) {
      if (value.isEmpty) return;
      final isTitle = field == 'title';
      var v = repairCyrillic(repairMojibake(value));
      final encoded = v != value;
      final decluttered = removeClutter(v, title: isTitle || field == 'album');
      final cluttered = decluttered != v;
      v = decluttered;
      var kind = encoded ? FixKind.encoding : (cluttered ? FixKind.junk : null);
      var sure = true;
      if (field == 'artist' || field == 'album_artist' || field == 'genre') {
        final c = common(field == 'genre' ? genres : names, v);
        if (c != v) {
          v = c;
          kind ??= FixKind.spelling;
        }
      }
      if (isTitle) {
        // "Artist - Title" and "03 - Title" squeezed into the title field.
        final dash = v.indexOf(RegExp(r'\s[-–—]\s'));
        if (dash > 0 && artistNow.isNotEmpty && looseKey(v.substring(0, dash)) == looseKey(artistNow)) {
          v = v.substring(dash + 3).trim();
          kind ??= FixKind.junk;
        }
        final n = RegExp(r'^(\d{1,3})\s*[-._)]\s*(?=\S*\p{L})', unicode: true).firstMatch(v);
        if (n != null && t.track > 0 && int.parse(n[1]!) == t.track) {
          v = v.substring(n.end).trim();
          kind ??= FixKind.junk;
        }
      }
      if (kind == null && _shouting(v)) {
        v = titleCase(v);
        kind = FixKind.capitals;
        sure = false;
      }
      if (kind != null && v != value && v.isNotEmpty) {
        fixes.add(Fix(t.id, field, value, v, kind, sure: sure));
        if (field == 'artist') artistNow = v;
      }
    }

    final titleBad = t.titleMissing || isPlaceholder(t.title);
    final artistBad = t.artist.isEmpty || isPlaceholder(t.artist);
    if (artistBad) {
      final fromTitle = titleBad ? null : splitTitle(t.title);
      final found = parts.artist ?? fromTitle?.$1;
      if (found != null && !isPlaceholder(found) && found.length > 1) {
        final name = common(names, found);
        fixes.add(Fix(t.id, 'artist', t.artist, name, FixKind.missing, sure: names.containsKey(looseKey(found))));
        if (parts.artist == null && fromTitle != null) {
          fixes.add(Fix(t.id, 'title', t.title, fromTitle.$2, FixKind.missing, sure: false));
        }
        artistNow = name;
      }
    } else {
      text('artist', t.artist);
    }
    if (titleBad) {
      final v = parts.title;
      if (v.isNotEmpty && !isPlaceholder(v) && (v != t.title || t.titleMissing)) {
        fixes.add(Fix(t.id, 'title', t.titleMissing ? '' : t.title, v, FixKind.missing));
      }
    } else {
      text('title', t.title);
    }
    if (!isPlaceholder(t.album)) text('album', t.album);
    text('album_artist', t.albumArtist);
    text('genre', t.genre);
    text('composer', t.composer);
    if (t.track == 0 && parts.track != null && t.album.isNotEmpty) {
      fixes.add(Fix(t.id, 'track', 0, parts.track!, FixKind.trackNumber));
    }
  }
  return fixes;
}

/// "Artist - Title" as its two halves.
(String, String)? splitTitle(String title) {
  final m = RegExp(r'^(.{2,60}?)\s[-–—]\s(.+)$').firstMatch(title);
  return m == null ? null : (m[1]!.trim(), m[2]!.trim());
}
