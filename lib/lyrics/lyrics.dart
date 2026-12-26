import 'dart:convert';
import 'dart:typed_data';

import '../tags/tag_reader.dart' show decodeLatin1OrUtf8, decodeUtf16;

class LyricLine {
  const LyricLine(this.text, [this.at = Duration.zero]);
  final String text;

  /// When it is sung. Zero throughout when the lyrics are not timed.
  final Duration at;
}

/// The words of a song, with or without a time for each line.
class Lyrics {
  const Lyrics(this.lines, {required this.timed});

  final List<LyricLine> lines;
  final bool timed;

  static final _stamp = RegExp(r'^\s*\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
  static final _wordStamp = RegExp(r'<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>');
  static final _header = RegExp(r'^\s*\[(ar|ti|al|au|by|re|ve|length|offset|la|id|tool|#)\s*:(.*)\]\s*$', caseSensitive: false);

  /// Reads LRC as well as plain text. Null when there are no words in it.
  static Lyrics? parse(String text) {
    final timed = <LyricLine>[];
    final plain = <LyricLine>[];
    var offset = 0;
    for (final raw in const LineSplitter().convert(text)) {
      final header = _header.firstMatch(raw);
      if (header != null) {
        if (header[1]!.toLowerCase() == 'offset') offset = int.tryParse(header[2]!.trim()) ?? 0;
        continue;
      }
      // A repeated line may carry several times.
      final times = <int>[];
      var rest = raw;
      for (var m = _stamp.firstMatch(rest); m != null; m = _stamp.firstMatch(rest)) {
        times.add(int.parse(m[1]!) * 60000 + int.parse(m[2]!) * 1000 + int.parse((m[3] ?? '0').padRight(3, '0')));
        rest = rest.substring(m.end);
      }
      final words = rest.replaceAll(_wordStamp, '').replaceAll(RegExp(r'\s+'), ' ').trim();
      for (final t in times) {
        timed.add(LyricLine(words, Duration(milliseconds: t)));
      }
      plain.add(LyricLine(words));
    }
    if (plain.every((l) => l.text.isEmpty)) return null;
    // One stamp says nothing about the other lines, and some files have every
    // line at zero.
    if (timed.length < 2 || timed.every((l) => l.at == timed.first.at)) return Lyrics(_tidy(plain), timed: false);
    // A positive offset means that the words should come sooner.
    final lines = [
      for (final l in timed) LyricLine(l.text, Duration(milliseconds: (l.at.inMilliseconds - offset).clamp(0, 1 << 31))),
    ];
    // Lines with the same time, such as translations, keep their order.
    final order = List.generate(lines.length, (i) => i)
      ..sort((a, b) {
        final c = lines[a].at.compareTo(lines[b].at);
        return c != 0 ? c : a - b;
      });
    return Lyrics([for (final i in order) lines[i]], timed: true);
  }

  /// Drops empty lines at the ends and doubled ones in between.
  static List<LyricLine> _tidy(List<LyricLine> lines) {
    final out = <LyricLine>[];
    for (final l in lines) {
      if (l.text.isEmpty && (out.isEmpty || out.last.text.isEmpty)) continue;
      out.add(l);
    }
    while (out.last.text.isEmpty) {
      out.removeLast();
    }
    return out;
  }

  String get plainText => _tidy([for (final l in lines) LyricLine(l.text)]).map((l) => l.text).join('\n');

  /// The line being sung at [position], or -1 before the first one.
  int lineAt(Duration position) {
    var low = 0;
    var high = lines.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      lines[mid].at <= position ? low = mid + 1 : high = mid;
    }
    return low - 1;
  }
}

/// Text of a lyrics file, which may be in any of the usual encodings.
String decodeLyricsFile(Uint8List b) {
  if (b.length >= 2 && ((b[0] == 0xff && b[1] == 0xfe) || (b[0] == 0xfe && b[1] == 0xff))) return decodeUtf16(b);
  if (b.length >= 3 && b[0] == 0xef && b[1] == 0xbb && b[2] == 0xbf) return utf8.decode(Uint8List.sublistView(b, 3), allowMalformed: true);
  return decodeLatin1OrUtf8(b);
}
