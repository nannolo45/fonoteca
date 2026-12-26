/// Text folding shared by sorting, searching and matching.
library;

const _plain = 'aaaaaaaceeeeiiiidnooooo/ouuuuytsaaaaaaaceeeeiiiidnooooo/ouuuuyty';

String _latinExt(int c) {
  // Latin Extended-A, U+0100..U+017F, as base letters.
  const map =
      'aaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiiiiijjkkklllllllllln' //
      'nnnnnnnnooooooooorrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzs';
  final i = c - 0x100;
  return i < map.length ? map[i] : String.fromCharCode(c);
}

/// Lower case without diacritics.
String fold(String s) {
  var ascii = true;
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) >= 0x80) {
      ascii = false;
      break;
    }
  }
  final low = s.toLowerCase();
  if (ascii) return low;
  final b = StringBuffer();
  for (final c in low.codeUnits) {
    if (c >= 0xc0 && c <= 0xff && c != 0xf7 && c != 0xd7) {
      if (c == 0xe6) {
        b.write('ae');
      } else if (c == 0xdf) {
        b.write('ss');
      } else if (c == 0xf8) {
        b.write('o');
      } else {
        b.write(_plain[c - 0xc0]);
      }
    } else if (c >= 0x100 && c < 0x180) {
      b.write(c == 0x153 ? 'oe' : _latinExt(c));
    } else if (c >= 0x300 && c < 0x370) {
      // Combining accent.
    } else if (c == 0x2018 || c == 0x2019) {
      b.write("'");
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}

final _digits = RegExp(r'\d+');
final _article = RegExp(r'^(the|a|an)\s+(?=\S)');
final _leadingPunctuation = RegExp(r'''^[\s"'(\[.,¡¿!?#*_-]+(?=[^\s])''');

/// Key that sorts "The Beatles" under B and "Track 2" before "Track 10".
String sortKey(String s) {
  var k = fold(s).replaceFirst(_leadingPunctuation, '');
  k = k.replaceFirst(_article, '');
  if (_digits.hasMatch(k)) {
    k = k.replaceAllMapped(_digits, (m) => m[0]!.length >= 8 ? m[0]! : m[0]!.padLeft(8, '0'));
  }
  return k;
}

final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Key under which spelling variants of the same name collide.
String looseKey(String s) {
  var k = fold(s).replaceAll('&', ' and ').replaceFirst(RegExp(r',\s*the$'), '');
  k = k.replaceFirst(RegExp(r'^the\s+'), '');
  final stripped = k.replaceAll(_nonWord, '');
  return stripped.isEmpty ? k : stripped;
}

final _feat = RegExp(r'\s*[(\[]?\s*\b(?:feat\.?|ft\.?|featuring)\s+', caseSensitive: false);
final _artistSplit = RegExp(r'\s*;\s*|\s*\u0000\s*');

String withoutFeat(String artist) {
  final m = _feat.firstMatch(artist);
  return m == null || m.start == 0 ? artist : artist.substring(0, m.start).trim();
}

/// The people on a track. Only unambiguous separators split: "Simon &
/// Garfunkel" and "Earth, Wind & Fire" stay whole.
List<String> splitArtists(String artist) {
  final out = <String>[];
  for (final part in artist.split(_artistSplit)) {
    for (final p in part.split(_feat)) {
      final v = p.replaceAll(RegExp(r'[)\]]+$'), '').trim();
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }
  }
  return out.isEmpty ? [artist] : out;
}

/// 0..1 similarity on folded text (Dice coefficient over letter pairs).
double similarity(String a, String b) {
  final x = looseKey(a);
  final y = looseKey(b);
  if (x == y) return 1;
  if (x.length < 2 || y.length < 2) return 0;
  final pairs = <String, int>{};
  for (var i = 0; i < x.length - 1; i++) {
    pairs.update(x.substring(i, i + 2), (n) => n + 1, ifAbsent: () => 1);
  }
  var hits = 0;
  for (var i = 0; i < y.length - 1; i++) {
    final p = y.substring(i, i + 2);
    final n = pairs[p] ?? 0;
    if (n > 0) {
      pairs[p] = n - 1;
      hits++;
    }
  }
  return 2 * hits / (x.length + y.length - 2);
}
