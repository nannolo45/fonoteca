import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'byte_source.dart';
import 'tags.dart';

int be16(Uint8List b, int o) => b[o] << 8 | b[o + 1];
int be24(Uint8List b, int o) => b[o] << 16 | b[o + 1] << 8 | b[o + 2];
int be32(Uint8List b, int o) => b[o] << 24 | b[o + 1] << 16 | b[o + 2] << 8 | b[o + 3];
int be64(Uint8List b, int o) => be32(b, o) << 32 | be32(b, o + 4);
int le16(Uint8List b, int o) => b[o] | b[o + 1] << 8;
int le32(Uint8List b, int o) => b[o] | b[o + 1] << 8 | b[o + 2] << 16 | b[o + 3] << 24;
int le64(Uint8List b, int o) => le32(b, o) | le32(b, o + 4) << 32;
int syncsafe(Uint8List b, int o) =>
    (b[o] & 0x7f) << 21 | (b[o + 1] & 0x7f) << 14 | (b[o + 2] & 0x7f) << 7 | (b[o + 3] & 0x7f);

String ascii4(Uint8List b, int o) => String.fromCharCodes(b, o, o + 4);

/// Reads tags and stream facts. Never throws on a damaged file: whatever could
/// be read before the damage is returned.
Future<Tags> readTags(ByteSource raw, String fileName, {int window = 64 * 1024, bool lyrics = false}) async {
  final src = raw is BufferedSource ? raw : BufferedSource(raw, window: window);
  final tags = Tags(wantLyrics: lyrics);
  try {
    await _dispatch(src, tags, fileName);
  } on Object {
    // Truncated or corrupt: keep what we have.
  }
  if (tags.bitrate == 0 && tags.durationMs > 0) {
    tags.bitrate = src.length * 8 ~/ tags.durationMs;
  }
  return tags;
}

Future<void> _dispatch(BufferedSource src, Tags tags, String fileName) async {
  var start = 0;
  var head = await src.read(0, 16);
  if (head.length < 12) return;
  if (head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) {
    final id3 = await readId3v2(src, 0, lyrics: tags.wantLyrics);
    if (id3 != null) {
      tags.fillFrom(id3.tags);
      start = id3.end;
      head = await src.read(start, 16);
      if (head.length < 12) return;
    }
  }
  final magic = ascii4(head, 0);
  if (magic == 'fLaC') return _readFlac(src, start, tags);
  if (magic == 'OggS') return _readOgg(src, start, tags);
  if (ascii4(head, 4) == 'ftyp') return _readMp4(src, tags);
  if (magic == 'RIFF' || magic == 'RF64') return _readWav(src, tags);
  if (magic == 'FORM') return _readAiff(src, tags);
  if (magic == 'MAC ') return _readMonkey(src, start, tags);
  if (magic == 'wvpk') return _readWavPack(src, start, tags);
  if (magic == 'DSD ') return _readDsf(src, tags);
  if (be32(head, 0) == 0x3026B275) return _readAsf(src, tags);
  final ext = fileName.substring(fileName.lastIndexOf('.') + 1).toLowerCase();
  if (ext == 'aac') {
    tags.codec = 'AAC';
    await _readAdts(src, start, tags);
    return;
  }
  if (const {'mp3', 'mp2', 'mpga'}.contains(ext) || (head[0] == 0xff && head[1] & 0xe0 == 0xe0)) {
    await _readMpeg(src, start, tags);
    tags.fillFrom(await _readApe(src, lyrics: tags.wantLyrics));
    tags.fillFrom(await _readId3v1(src));
    return;
  }
  tags.codec = ext.toUpperCase();
  tags.fillFrom(await _readApe(src, lyrics: tags.wantLyrics));
}

// ---------------------------------------------------------------- ID3v2

class Id3Frame {
  Id3Frame(this.id, this.flags, this.data);
  final String id;
  final int flags;
  final Uint8List data;
}

class Id3Tag {
  Id3Tag(this.version, this.end, this.tags);
  final int version;

  /// Offset of the first byte after the tag.
  final int end;
  final Tags tags;
}

Uint8List undoUnsync(Uint8List b) {
  final out = Uint8List(b.length);
  var n = 0;
  for (var i = 0; i < b.length; i++) {
    out[n++] = b[i];
    if (b[i] == 0xff && i + 1 < b.length && b[i + 1] == 0) i++;
  }
  return Uint8List.sublistView(out, 0, n);
}

Future<Id3Tag?> readId3v2(ByteSource src, int start, {bool lyrics = false}) async {
  final h = await src.read(start, 10);
  if (h.length < 10 || h[0] != 0x49 || h[1] != 0x44 || h[2] != 0x33) return null;
  final version = h[3];
  final flags = h[5];
  final size = syncsafe(h, 6);
  var end = start + 10 + size;
  if (version == 4 && flags & 0x10 != 0) end += 10;
  final tags = Tags(wantLyrics: lyrics);
  final result = Id3Tag(version, end, tags);
  if (version < 2 || version > 4) return result;
  final unsync = flags & 0x80 != 0;
  final stop = start + 10 + size;

  // An unsynchronised v2.2/2.3 tag has shifted offsets, so it is read whole.
  ByteSource body = src;
  var pos = start + 10;
  var limit = stop;
  var whole = false;
  if (unsync && version < 4) {
    body = MemorySource(undoUnsync(await src.read(pos, size)));
    pos = 0;
    limit = body.length;
    whole = true;
  }
  if (flags & 0x40 != 0 && version > 2) {
    final x = await body.read(pos, 4);
    pos += version == 4 ? syncsafe(x, 0) : be32(x, 0) + 4;
  }
  final headLen = version == 2 ? 6 : 10;
  while (pos + headLen <= limit) {
    final fh = await body.read(pos, headLen);
    if (fh.length < headLen || fh[0] == 0) break;
    final id = String.fromCharCodes(fh, 0, version == 2 ? 3 : 4);
    var len = version == 2 ? be24(fh, 3) : (version == 4 ? syncsafe(fh, 4) : be32(fh, 4));
    // Old iTunes wrote plain sizes in v2.4 tags.
    if (version == 4 && be32(fh, 4) != len && len > 127) {
      final plain = be32(fh, 4);
      final after = await body.read(pos + 10 + len, 4);
      final afterPlain = await body.read(pos + 10 + plain, 4);
      if (!_looksLikeFrameId(after) && _looksLikeFrameId(afterPlain)) len = plain;
    }
    final fflags = version == 2 ? 0 : be16(fh, 8);
    pos += headLen;
    if (len <= 0 || pos + len > limit) break;
    final frameUnsync = version == 4 && (fflags & 0x02 != 0 || unsync);
    final compressed = version == 4 ? fflags & 0x0c != 0 : fflags & 0xc0 != 0;
    if (!compressed) {
      final skip = version == 4 && fflags & 0x01 != 0 ? 4 : 0;
      if (id == 'APIC' || id == 'PIC') {
        if (tags.art == null) {
          await _id3Picture(body, pos + skip, len - skip, version, frameUnsync, whole, tags);
        }
      } else if (id.startsWith('T') && len < 65536) {
        var data = await body.read(pos + skip, len - skip);
        if (frameUnsync) data = undoUnsync(data);
        _id3Text(id, data, tags);
      } else if (lyrics && len < 1 << 20 && const {'USLT', 'ULT', 'SYLT', 'SLT'}.contains(id)) {
        var data = await body.read(pos + skip, len - skip);
        if (frameUnsync) data = undoUnsync(data);
        final timed = id.startsWith('S');
        final text = timed ? _id3TimedLyrics(data) : _id3Lyrics(data);
        // Timed lyrics are worth more than plain ones, whatever comes first.
        if (text != null && (timed || tags.lyrics == null)) tags.lyrics = text;
      }
    }
    pos += len;
  }
  return result;
}

bool _looksLikeFrameId(Uint8List b) {
  if (b.length < 4) return false;
  if (b[0] == 0) return true; // padding
  for (var i = 0; i < 4; i++) {
    final c = b[i];
    if (!(c >= 0x41 && c <= 0x5a) && !(c >= 0x30 && c <= 0x39)) return false;
  }
  return true;
}

Future<void> _id3Picture(
  ByteSource body,
  int pos,
  int len,
  int version,
  bool unsync,
  bool whole,
  Tags tags,
) async {
  final head = await body.read(pos, len < 512 ? len : 512);
  final enc = head[0];
  var i = 1;
  if (version == 2) {
    i += 3;
  } else {
    while (i < head.length && head[i] != 0) {
      i++;
    }
    i++;
  }
  i++; // picture type
  if (enc == 1 || enc == 2) {
    while (i + 1 < head.length && (head[i] != 0 || head[i + 1] != 0)) {
      i += 2;
    }
    i += 2;
  } else {
    while (i < head.length && head[i] != 0) {
      i++;
    }
    i++;
  }
  if (i >= len) return;
  tags.art = whole
      ? ArtRef(0, len - i, inline: Uint8List.fromList(await body.read(pos + i, len - i)))
      : ArtRef(pos + i, len - i, unsync: unsync);
}

String decodeLatin1OrUtf8(List<int> b) {
  // Plenty of taggers store UTF-8 but declare Latin-1. Valid multi-byte UTF-8
  // is essentially never an accident.
  if (b.any((c) => c >= 0x80)) {
    try {
      return utf8.decode(b);
    } on FormatException {
      return _cp1252(b);
    }
  }
  return String.fromCharCodes(b);
}

const _cp1252High = [
  0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021, 0x2c6, 0x2030, 0x160, 0x2039, //
  0x152, 0x8d, 0x17d, 0x8f, 0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014,
  0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178,
];

String _cp1252(List<int> b) =>
    String.fromCharCodes(b.map((c) => c >= 0x80 && c < 0xa0 ? _cp1252High[c - 0x80] : c));

List<String> decodeId3Text(Uint8List data) {
  if (data.isEmpty) return const [];
  final enc = data[0];
  final b = Uint8List.sublistView(data, 1);
  String s;
  if (enc == 1 || enc == 2) {
    s = decodeUtf16(b, bigEndian: enc == 2);
  } else if (enc == 3) {
    s = utf8.decode(b, allowMalformed: true);
  } else {
    s = decodeLatin1OrUtf8(b);
  }
  return s.split('\u0000').map((e) => e.replaceAll('\ufeff', '').trim()).where((e) => e.isNotEmpty).toList();
}

/// End of the zero-terminated string at [from], and where the next one starts.
(int, int) _id3StringEnd(Uint8List b, int from, bool wide) {
  var i = from;
  if (wide) {
    while (i + 1 < b.length && (b[i] != 0 || b[i + 1] != 0)) {
      i += 2;
    }
    return i + 1 < b.length ? (i, i + 2) : (b.length, b.length);
  }
  while (i < b.length && b[i] != 0) {
    i++;
  }
  return (i, i < b.length ? i + 1 : i);
}

String _id3String(int encoding, Uint8List b, int from, int to) {
  final s = Uint8List.sublistView(b, from, to);
  return switch (encoding) {
    1 || 2 => decodeUtf16(s, bigEndian: encoding == 2),
    3 => utf8.decode(s, allowMalformed: true),
    _ => decodeLatin1OrUtf8(s),
  }.replaceAll('\ufeff', '');
}

/// Encoding, language, description, then the text.
String? _id3Lyrics(Uint8List b) {
  if (b.length < 5) return null;
  final (_, start) = _id3StringEnd(b, 4, b[0] == 1 || b[0] == 2);
  final text = _id3String(b[0], b, start, b.length).replaceAll('\u0000', '').trim();
  return text.isEmpty ? null : text;
}

/// Pieces of text with a time each, turned into LRC. A piece may be a single
/// syllable; a line break in front marks a new line.
String? _id3TimedLyrics(Uint8List b) {
  // Format 2 counts milliseconds, the other one MPEG frames; type 1 is lyrics.
  if (b.length < 8 || b[4] != 2 || b[5] > 2) return null;
  final wide = b[0] == 1 || b[0] == 2;
  var (_, at) = _id3StringEnd(b, 6, wide);
  final pieces = <(int, String)>[];
  while (at < b.length) {
    final (end, next) = _id3StringEnd(b, at, wide);
    if (next + 4 > b.length) break;
    pieces.add((be32(b, next), _id3String(b[0], b, at, end)));
    at = next + 4;
  }
  final syllables = pieces.skip(1).any((p) => p.$2.startsWith(RegExp(r'[\r\n]')));
  final out = StringBuffer();
  for (final (i, (ms, text)) in pieces.indexed) {
    if (!syllables || i == 0 || text.startsWith(RegExp(r'[\r\n]'))) {
      if (i > 0) out.write('\n');
      out.write('[${'${ms ~/ 60000}'.padLeft(2, '0')}:${(ms % 60000 / 1000).toStringAsFixed(2).padLeft(5, '0')}]');
    }
    out.write(text.replaceAll(RegExp(r'[\r\n]+'), ''));
  }
  return out.isEmpty ? null : '$out';
}

String decodeUtf16(Uint8List b, {bool bigEndian = false}) {
  var big = bigEndian;
  var i = 0;
  if (b.length >= 2) {
    if (b[0] == 0xff && b[1] == 0xfe) {
      big = false;
      i = 2;
    } else if (b[0] == 0xfe && b[1] == 0xff) {
      big = true;
      i = 2;
    }
  }
  final units = <int>[];
  for (; i + 1 < b.length; i += 2) {
    units.add(big ? b[i] << 8 | b[i + 1] : b[i] | b[i + 1] << 8);
  }
  return String.fromCharCodes(units);
}

void _id3Text(String id, Uint8List data, Tags t) {
  final values = decodeId3Text(data);
  if (values.isEmpty) return;
  final v = id == 'TXXX' || id == 'TXX' ? '' : values.join('; ');
  switch (id) {
    case 'TIT2' || 'TT2':
      t.title ??= v;
    case 'TPE1' || 'TP1':
      t.artist ??= v;
    case 'TPE2' || 'TP2':
      t.albumArtist ??= v;
    case 'TALB' || 'TAL':
      t.album ??= v;
    case 'TCOM' || 'TCM':
      t.composer ??= v;
    case 'TCON' || 'TCO':
      t.genre ??= parseId3Genre(values);
    case 'TDRC' || 'TYER' || 'TYE' || 'TDRL' || 'TDOR':
      t.year ??= parseYear(v);
    case 'TRCK' || 'TRK':
      final (n, total) = parsePair(v);
      t.track ??= n;
      t.trackTotal ??= total;
    case 'TPOS' || 'TPA':
      final (n, total) = parsePair(v);
      t.disc ??= n;
      t.discTotal ??= total;
    case 'TCMP' || 'TCP':
      t.compilation = v == '1';
  }
}

String? parseId3Genre(List<String> values) {
  final out = <String>[];
  for (var v in values) {
    final m = RegExp(r'^\((\d+)\)(.*)$').firstMatch(v);
    if (m != null && m[2]!.isNotEmpty) {
      v = m[2]!;
    } else {
      final n = int.tryParse(m?[1] ?? v);
      if (n != null) {
        if (n >= id3Genres.length) continue;
        v = id3Genres[n];
      }
    }
    if (!out.contains(v)) out.add(v);
  }
  return out.isEmpty ? null : out.join('; ');
}

int? parseYear(String s) {
  final m = RegExp(r'(1[89]\d\d|20\d\d|2100)').firstMatch(s);
  return m == null ? null : int.parse(m[1]!);
}

(int?, int?) parsePair(String s) {
  final m = RegExp(r'^\s*(\d+)?\s*(?:/\s*(\d+))?').firstMatch(s);
  int? positive(String? v) {
    final n = v == null ? null : int.tryParse(v);
    return n == null || n <= 0 || n > 9999 ? null : n;
  }

  return (positive(m?[1]), positive(m?[2]));
}

Future<Tags> _readId3v1(ByteSource src) async {
  final t = Tags();
  if (src.length < 128) return t;
  final b = await src.read(src.length - 128, 128);
  if (b.length < 128 || b[0] != 0x54 || b[1] != 0x41 || b[2] != 0x47) return t;
  String? field(int o, int n) {
    var end = o;
    while (end < o + n && b[end] != 0) {
      end++;
    }
    final s = decodeLatin1OrUtf8(b.sublist(o, end)).trim();
    return s.isEmpty ? null : s;
  }

  t.title = field(3, 30);
  t.artist = field(33, 30);
  t.album = field(63, 30);
  t.year = parseYear(field(93, 4) ?? '');
  if (b[125] == 0 && b[126] != 0) t.track = b[126];
  if (b[127] < id3Genres.length) t.genre = id3Genres[b[127]];
  return t;
}

// ---------------------------------------------------------------- MPEG audio

const _mp3Rates = [
  [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0], // V1 L3
  [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0], // V2 L3
  [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0], // V1 L2
];
const _mp3Freq = [44100, 48000, 32000];

Future<void> _readMpeg(ByteSource src, int start, Tags t) async {
  t.codec = 'MP3';
  final b = await src.read(start, 32 * 1024);
  for (var i = 0; i + 200 < b.length; i++) {
    if (b[i] != 0xff || b[i + 1] & 0xe0 != 0xe0) continue;
    final ver = b[i + 1] >> 3 & 3; // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5
    final layer = b[i + 1] >> 1 & 3; // 1 = III, 2 = II
    final ri = b[i + 2] >> 4;
    final fi = b[i + 2] >> 2 & 3;
    if (ver == 1 || (layer != 1 && layer != 2) || ri == 0 || ri == 15 || fi == 3) continue;
    final rate = _mp3Rates[layer == 2 ? (ver == 3 ? 2 : 1) : (ver == 3 ? 0 : 1)][ri];
    final freq = _mp3Freq[fi] ~/ (ver == 3 ? 1 : (ver == 2 ? 2 : 4));
    final samples = layer == 1 && ver != 3 ? 576 : 1152;
    final frameLen = samples ~/ 8 * rate * 1000 ~/ freq + (b[i + 2] >> 1 & 1);
    final next = i + frameLen;
    // A real frame is followed by another one.
    if (next + 1 < b.length && (b[next] != 0xff || b[next + 1] & 0xe0 != 0xe0)) continue;
    if (layer == 2) t.codec = 'MP2';
    t.sampleRate = freq;
    t.channels = b[i + 3] >> 6 == 3 ? 1 : 2;
    final side = ver == 3 ? (t.channels == 1 ? 17 : 32) : (t.channels == 1 ? 9 : 17);
    final x = i + 4 + side;
    var frames = 0;
    if (x + 12 <= b.length) {
      final tag = ascii4(b, x);
      if ((tag == 'Xing' || tag == 'Info') && be32(b, x + 4) & 1 != 0) {
        frames = be32(b, x + 8);
      } else if (i + 54 < b.length && ascii4(b, i + 36) == 'VBRI') {
        frames = be32(b, i + 50);
      }
    }
    final audioBytes = src.length - start - i;
    if (frames > 0) {
      t.durationMs = frames * samples * 1000 ~/ freq;
      t.bitrate = t.durationMs > 0 ? audioBytes * 8 ~/ t.durationMs : rate;
    } else {
      t.bitrate = rate;
      t.durationMs = audioBytes * 8 ~/ rate;
    }
    return;
  }
}

Future<void> _readAdts(ByteSource src, int start, Tags t) async {
  const freqs = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000];
  final b = await src.read(start, 32 * 1024);
  var i = 0;
  var frames = 0;
  while (i + 7 < b.length && b[i] == 0xff && b[i + 1] & 0xf6 == 0xf0) {
    final f = b[i + 2] >> 2 & 15;
    if (f >= freqs.length) return;
    t.sampleRate = freqs[f];
    t.channels = (b[i + 2] & 1) << 2 | b[i + 3] >> 6;
    final len = (b[i + 3] & 3) << 11 | b[i + 4] << 3 | b[i + 5] >> 5;
    if (len < 7) return;
    i += len;
    frames++;
  }
  if (frames == 0 || i == 0) return;
  t.durationMs = ((src.length - start) / (i / frames) * 1024 * 1000 / t.sampleRate).round();
}

// ---------------------------------------------------------------- Vorbis comments, FLAC, Ogg

void parseVorbisComments(Uint8List b, int o, Tags t) {
  final multi = <String, List<String>>{};
  o += 4 + le32(b, o);
  final n = le32(b, o);
  o += 4;
  for (var i = 0; i < n && o + 4 <= b.length; i++) {
    final len = le32(b, o);
    o += 4;
    if (o + len > b.length) break;
    final raw = Uint8List.sublistView(b, o, o + len);
    o += len;
    final eq = raw.indexOf(0x3d);
    if (eq <= 0) continue;
    final key = String.fromCharCodes(raw, 0, eq).toUpperCase();
    if (key == 'METADATA_BLOCK_PICTURE') {
      if (t.art == null) {
        try {
          final pic = base64.decode(String.fromCharCodes(raw, eq + 1).replaceAll(RegExp(r'\s'), ''));
          final (off, plen) = _flacPicture(pic);
          t.art = ArtRef(0, plen, inline: Uint8List.sublistView(pic, off, off + plen));
        } on Object {
          // Unreadable embedded picture.
        }
      }
      continue;
    }
    final v = utf8.decode(Uint8List.sublistView(raw, eq + 1), allowMalformed: true).trim();
    if (v.isNotEmpty) multi.putIfAbsent(key, () => []).add(v);
  }
  String? get(String k) => multi[k]?.toSet().join('; ');
  if (t.wantLyrics) {
    // Some programs keep a timed and a plain version side by side.
    for (final k in const ['SYNCEDLYRICS', 'LYRICS', 'UNSYNCEDLYRICS', 'UNSYNCED LYRICS']) {
      t.lyrics ??= multi[k]?.first;
    }
  }
  t.title ??= get('TITLE');
  t.artist ??= get('ARTIST');
  t.album ??= get('ALBUM');
  t.albumArtist ??= get('ALBUMARTIST') ?? get('ALBUM ARTIST');
  t.genre ??= get('GENRE');
  t.composer ??= get('COMPOSER');
  t.year ??= parseYear(get('DATE') ?? get('YEAR') ?? get('ORIGINALDATE') ?? '');
  final (tn, tt) = parsePair(get('TRACKNUMBER') ?? '');
  t.track ??= tn;
  t.trackTotal ??= tt ?? int.tryParse(get('TRACKTOTAL') ?? get('TOTALTRACKS') ?? '');
  final (dn, dt) = parsePair(get('DISCNUMBER') ?? '');
  t.disc ??= dn;
  t.discTotal ??= dt ?? int.tryParse(get('DISCTOTAL') ?? get('TOTALDISCS') ?? '');
  t.compilation |= get('COMPILATION') == '1';
}

/// Offset and length of the image inside a FLAC picture block.
(int, int) _flacPicture(Uint8List b) {
  var o = 4;
  o += 4 + be32(b, o); // mime
  o += 4 + be32(b, o); // description
  o += 16;
  return (o + 4, be32(b, o));
}

void _streamInfo(Uint8List b, int o, Tags t) {
  t.sampleRate = be24(b, o + 10) >> 4;
  t.channels = (b[o + 12] >> 1 & 7) + 1;
  t.bitDepth = ((b[o + 12] & 1) << 4 | b[o + 13] >> 4) + 1;
  final samples = (b[o + 13] & 15) << 32 | be32(b, o + 14);
  if (t.sampleRate > 0) t.durationMs = samples * 1000 ~/ t.sampleRate;
}

Future<void> _readFlac(ByteSource src, int start, Tags id3) async {
  // Vorbis comments are the native tag of a FLAC file, a stray ID3 tag only
  // fills the gaps.
  final t = Tags(wantLyrics: id3.wantLyrics);
  var pos = start + 4;
  while (true) {
    final h = await src.read(pos, 4);
    if (h.length < 4) break;
    final type = h[0] & 0x7f;
    final len = be24(h, 1);
    pos += 4;
    if (type == 0) {
      _streamInfo(await src.read(pos, 34), 0, id3);
    } else if (type == 4) {
      parseVorbisComments(await src.read(pos, len), 0, t);
    } else if (type == 6) {
      final head = await src.read(pos, len < 1024 ? len : 1024);
      final kind = be32(head, 0);
      if (t.art == null || kind == 3) {
        final (off, plen) = _flacPicture(head);
        t.art = ArtRef(pos + off, plen);
      }
    }
    pos += len;
    if (h[0] & 0x80 != 0) break;
  }
  final gaps = Tags()..fillFrom(id3);
  _replaceText(id3, t, gaps);
  id3.codec = 'FLAC';
  if (id3.durationMs > 0) id3.bitrate = (src.length - pos) * 8 ~/ id3.durationMs;
}

void _replaceText(Tags target, Tags first, Tags second) {
  final merged = Tags()
    ..fillFrom(first)
    ..fillFrom(second);
  target
    ..title = merged.title
    ..artist = merged.artist
    ..album = merged.album
    ..albumArtist = merged.albumArtist
    ..genre = merged.genre
    ..composer = merged.composer
    ..year = merged.year
    ..track = merged.track
    ..trackTotal = merged.trackTotal
    ..disc = merged.disc
    ..discTotal = merged.discTotal
    ..art = merged.art
    ..lyrics = merged.lyrics
    ..compilation = first.compilation || second.compilation;
}

Future<void> _readOgg(ByteSource src, int start, Tags t) async {
  final packets = <Uint8List>[];
  final current = BytesBuilder();
  var pos = start;
  var serial = -1;
  // Header packets: identification and comments.
  while (packets.length < 2 && pos < src.length) {
    final h = await src.read(pos, 27);
    if (h.length < 27 || ascii4(h, 0) != 'OggS') break;
    final segs = h[26];
    final table = Uint8List.fromList(await src.read(pos + 27, segs));
    final bodyLen = table.fold(0, (a, b) => a + b);
    final sn = le32(h, 14);
    if (serial == -1) serial = sn;
    if (sn == serial) {
      final body = await src.read(pos + 27 + segs, bodyLen);
      var o = 0;
      for (final s in table) {
        current.add(Uint8List.sublistView(body, o, o + s));
        o += s;
        if (s < 255) {
          packets.add(current.takeBytes());
          if (packets.length == 2) break;
        }
      }
    }
    pos += 27 + segs + bodyLen;
  }
  if (packets.isEmpty) return;
  final id = packets[0];
  var preSkip = 0;
  var granuleRate = 0;
  if (ascii4(id, 0) == 'Opus') {
    t.codec = 'Opus';
    t.channels = id[9];
    preSkip = le16(id, 10);
    granuleRate = 48000;
    t.sampleRate = 48000;
    if (packets.length > 1) parseVorbisComments(packets[1], 8, t);
  } else if (id[0] == 1 && String.fromCharCodes(id, 1, 7) == 'vorbis') {
    t.codec = 'Vorbis';
    t.channels = id[11];
    t.sampleRate = granuleRate = le32(id, 12);
    if (packets.length > 1) parseVorbisComments(packets[1], 7, t);
  } else if (id[0] == 0x7f && String.fromCharCodes(id, 1, 5) == 'FLAC') {
    _streamInfo(id, 17, t);
    t.codec = 'FLAC';
    granuleRate = t.sampleRate;
    if (packets.length > 1) parseVorbisComments(packets[1], 4, t);
  } else {
    t.codec = 'Ogg';
  }
  if (granuleRate == 0) return;
  // The last page knows the total number of samples.
  final tailLen = src.length < 65536 ? src.length : 65536;
  final tail = await src.read(src.length - tailLen, tailLen);
  for (var i = tail.length - 27; i >= 0; i--) {
    if (tail[i] == 0x4f && tail[i + 1] == 0x67 && tail[i + 2] == 0x67 && tail[i + 3] == 0x53) {
      final g = le64(tail, i + 6);
      if (g > 0) {
        t.durationMs = (g - preSkip) * 1000 ~/ granuleRate;
        break;
      }
    }
  }
}

// ---------------------------------------------------------------- MP4

class Mp4Atom {
  Mp4Atom(this.type, this.offset, this.headLen, this.size);
  final String type;
  final int offset;
  final int headLen;
  final int size;
  int get body => offset + headLen;
  int get end => offset + size;
}

Future<List<Mp4Atom>> mp4Atoms(ByteSource src, int from, int to) async {
  final out = <Mp4Atom>[];
  var pos = from;
  while (pos + 8 <= to) {
    final h = await src.read(pos, 16);
    if (h.length < 8) break;
    var size = be32(h, 0);
    var headLen = 8;
    if (size == 1 && h.length == 16) {
      size = be64(h, 8);
      headLen = 16;
    } else if (size == 0) {
      size = to - pos;
    }
    if (size < headLen || pos + size > to) break;
    out.add(Mp4Atom(ascii4(h, 4), pos, headLen, size));
    pos += size;
  }
  return out;
}

Mp4Atom? _find(List<Mp4Atom> atoms, String type) {
  for (final a in atoms) {
    if (a.type == type) return a;
  }
  return null;
}

Future<void> _readMp4(ByteSource src, Tags t) async {
  t.codec = 'AAC';
  final moov = _find(await mp4Atoms(src, 0, src.length), 'moov');
  if (moov == null) return;
  final inMoov = await mp4Atoms(src, moov.body, moov.end);
  final mvhd = _find(inMoov, 'mvhd');
  if (mvhd != null) {
    final b = await src.read(mvhd.body, 32);
    final (scale, dur) = b[0] == 1 ? (be32(b, 20), be64(b, 24)) : (be32(b, 12), be32(b, 16));
    if (scale > 0) t.durationMs = dur * 1000 ~/ scale;
  }
  final udta = _find(inMoov, 'udta');
  if (udta != null) {
    final meta = _find(await mp4Atoms(src, udta.body, udta.end), 'meta');
    if (meta != null) {
      final ilst = _find(await mp4Atoms(src, meta.body + 4, meta.end), 'ilst');
      if (ilst != null) await _readIlst(src, ilst, t);
    }
  }
  for (final trak in inMoov.where((a) => a.type == 'trak')) {
    final mdia = _find(await mp4Atoms(src, trak.body, trak.end), 'mdia');
    if (mdia == null) continue;
    final minf = _find(await mp4Atoms(src, mdia.body, mdia.end), 'minf');
    if (minf == null) continue;
    final inMinf = await mp4Atoms(src, minf.body, minf.end);
    if (_find(inMinf, 'smhd') == null) continue;
    final stbl = _find(inMinf, 'stbl');
    if (stbl == null) continue;
    final stsd = _find(await mp4Atoms(src, stbl.body, stbl.end), 'stsd');
    if (stsd == null) continue;
    final b = await src.read(stsd.body, 44);
    final fmt = ascii4(b, 12);
    t.codec = switch (fmt) { 'alac' => 'ALAC', 'fLaC' => 'FLAC', 'Opus' => 'Opus', '.mp3' => 'MP3', _ => 'AAC' };
    t.channels = be16(b, 32);
    t.sampleRate = be16(b, 40);
    if (t.lossless) t.bitDepth = be16(b, 34);
    if (fmt == 'alac') {
      final a = await src.read(stsd.body + 44, 36);
      if (a.length >= 36 && ascii4(a, 4) == 'alac') {
        t.bitDepth = a[17];
        t.sampleRate = be32(a, 32);
      }
    }
    break;
  }
}

Future<void> _readIlst(ByteSource src, Mp4Atom ilst, Tags t) async {
  for (final item in await mp4Atoms(src, ilst.body, ilst.end)) {
    final data = _find(await mp4Atoms(src, item.body, item.end), 'data');
    if (data == null) continue;
    final len = data.size - data.headLen - 8;
    if (len <= 0) continue;
    if (item.type == 'covr') {
      t.art ??= ArtRef(data.body + 8, len);
      continue;
    }
    if (len > 65536) continue;
    final b = await src.read(data.body + 8, len);
    String text() => utf8.decode(b, allowMalformed: true).trim();
    String? some() => text().isEmpty ? null : text();
    switch (item.type) {
      case '\u00a9nam':
        t.title ??= some();
      case '\u00a9ART':
        t.artist ??= some();
      case '\u00a9alb':
        t.album ??= some();
      case 'aART':
        t.albumArtist ??= some();
      case '\u00a9gen':
        t.genre ??= some();
      case 'gnre':
        final g = be16(b, 0) - 1;
        if (g >= 0 && g < id3Genres.length) t.genre ??= id3Genres[g];
      case '\u00a9wrt':
        t.composer ??= some();
      case '\u00a9day':
        t.year ??= parseYear(text());
      case '\u00a9lyr' when t.wantLyrics:
        t.lyrics ??= some();
      case 'trkn':
        if (be16(b, 2) > 0) t.track ??= be16(b, 2);
        if (b.length >= 6 && be16(b, 4) > 0) t.trackTotal ??= be16(b, 4);
      case 'disk':
        if (be16(b, 2) > 0) t.disc ??= be16(b, 2);
        if (b.length >= 6 && be16(b, 4) > 0) t.discTotal ??= be16(b, 4);
      case 'cpil':
        t.compilation = b[0] == 1;
    }
  }
}

// ---------------------------------------------------------------- WAV, AIFF

Future<void> _readWav(ByteSource src, Tags t) async {
  t.codec = 'WAV';
  var pos = 12;
  var byteRate = 0;
  final info = Tags();
  while (pos + 8 <= src.length) {
    final h = await src.read(pos, 8);
    if (h.length < 8) break;
    final id = ascii4(h, 0);
    final len = le32(h, 4);
    final body = pos + 8;
    if (id == 'fmt ') {
      final b = await src.read(body, 16);
      t.channels = le16(b, 2);
      t.sampleRate = le32(b, 4);
      byteRate = le32(b, 8);
      t.bitDepth = le16(b, 14);
    } else if (id == 'data') {
      if (byteRate > 0) {
        t.durationMs = len * 1000 ~/ byteRate;
        t.bitrate = byteRate * 8 ~/ 1000;
      }
    } else if (id.toLowerCase() == 'id3 ') {
      final id3 = await readId3v2(src, body, lyrics: t.wantLyrics);
      if (id3 != null) t.fillFrom(id3.tags);
    } else if (id == 'LIST' && len < 1 << 20) {
      final b = await src.read(body, len);
      if (ascii4(b, 0) == 'INFO') {
        var o = 4;
        while (o + 8 <= b.length) {
          final n = le32(b, o + 4);
          if (o + 8 + n > b.length) break;
          var end = o + 8 + n;
          while (end > o + 8 && b[end - 1] == 0) {
            end--;
          }
          final v = decodeLatin1OrUtf8(b.sublist(o + 8, end)).trim();
          if (v.isNotEmpty) {
            switch (ascii4(b, o)) {
              case 'INAM':
                info.title = v;
              case 'IART':
                info.artist = v;
              case 'IPRD':
                info.album = v;
              case 'IGNR':
                info.genre = v;
              case 'ICRD':
                info.year = parseYear(v);
              case 'IPRT' || 'ITRK':
                info.track = parsePair(v).$1;
            }
          }
          o += 8 + n + (n & 1);
        }
      }
    }
    pos = body + len + (len & 1);
  }
  t.fillFrom(info);
}

Future<void> _readAiff(ByteSource src, Tags t) async {
  t.codec = 'AIFF';
  var pos = 12;
  final text = Tags();
  while (pos + 8 <= src.length) {
    final h = await src.read(pos, 8);
    if (h.length < 8) break;
    final id = ascii4(h, 0);
    final len = be32(h, 4);
    final body = pos + 8;
    if (id == 'COMM') {
      final b = await src.read(body, 18);
      t.channels = be16(b, 0);
      final frames = be32(b, 2);
      t.bitDepth = be16(b, 6);
      final exp = (be16(b, 8) & 0x7fff) - 16383;
      t.sampleRate = exp >= 0 && exp < 32 ? be32(b, 10) >> (31 - exp) : 0;
      if (t.sampleRate > 0) t.durationMs = frames * 1000 ~/ t.sampleRate;
    } else if (id == 'ID3 ') {
      final id3 = await readId3v2(src, body, lyrics: t.wantLyrics);
      if (id3 != null) t.fillFrom(id3.tags);
    } else if ((id == 'NAME' || id == 'AUTH') && len < 4096) {
      final v = decodeLatin1OrUtf8(await src.read(body, len)).replaceAll('\u0000', '').trim();
      if (v.isNotEmpty) id == 'NAME' ? text.title = v : text.artist = v;
    }
    pos = body + len + (len & 1);
  }
  t.fillFrom(text);
}

// ---------------------------------------------------------------- APEv2 family

Future<Tags> _readApe(ByteSource src, {bool lyrics = false}) async {
  final t = Tags(wantLyrics: lyrics);
  for (final back in const [32, 160]) {
    if (src.length < back) continue;
    final f = await src.read(src.length - back, 32);
    if (f.length < 32 || String.fromCharCodes(f, 0, 8) != 'APETAGEX') continue;
    final size = le32(f, 12);
    final count = le32(f, 16);
    final start = src.length - back + 32 - size;
    if (start < 0 || size > 32 << 20) return t;
    var pos = start;
    final end = src.length - back;
    for (var i = 0; i < count && pos + 9 < end; i++) {
      final h = await src.read(pos, 8 + 256);
      final len = le32(h, 0);
      final flags = le32(h, 4);
      var k = 8;
      while (k < h.length && h[k] != 0) {
        k++;
      }
      final key = String.fromCharCodes(h, 8, k).toLowerCase();
      final body = pos + k + 1;
      pos = body + len;
      if (key == 'cover art (front)') {
        final head = await src.read(body, len < 512 ? len : 512);
        final z = head.indexOf(0);
        if (z >= 0) t.art ??= ArtRef(body + z + 1, len - z - 1);
        continue;
      }
      if (flags >> 1 & 3 != 0 || len > 65536) continue;
      final v = utf8.decode(await src.read(body, len), allowMalformed: true).split('\u0000').join('; ').trim();
      if (v.isEmpty) continue;
      switch (key) {
        case 'lyrics' || 'unsyncedlyrics' || 'unsynced lyrics' when lyrics:
          t.lyrics ??= v;
        case 'title':
          t.title = v;
        case 'artist':
          t.artist = v;
        case 'album':
          t.album = v;
        case 'album artist' || 'albumartist':
          t.albumArtist = v;
        case 'genre':
          t.genre = v;
        case 'composer':
          t.composer = v;
        case 'year' || 'date':
          t.year = parseYear(v);
        case 'track':
          final (n, total) = parsePair(v);
          t.track = n;
          t.trackTotal = total;
        case 'disc':
          final (n, total) = parsePair(v);
          t.disc = n;
          t.discTotal = total;
      }
    }
    return t;
  }
  return t;
}

Future<void> _readMonkey(ByteSource src, int start, Tags t) async {
  t.codec = 'APE';
  final b = await src.read(start, 128);
  if (le16(b, 4) >= 3980) {
    final d = le32(b, 8);
    final blocks = le32(b, d + 4);
    final last = le32(b, d + 8);
    final total = le32(b, d + 12);
    t.bitDepth = le16(b, d + 16);
    t.channels = le16(b, d + 18);
    t.sampleRate = le32(b, d + 20);
    if (t.sampleRate > 0 && total > 0) {
      t.durationMs = ((total - 1) * blocks + last) * 1000 ~/ t.sampleRate;
    }
  }
  t.fillFrom(await _readApe(src, lyrics: t.wantLyrics));
}

Future<void> _readWavPack(ByteSource src, int start, Tags t) async {
  const rates = [6000, 8000, 9600, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 64000, 88200, 96000, 192000];
  t.codec = 'WavPack';
  final b = await src.read(start, 32);
  final samples = le32(b, 12);
  final flags = le32(b, 24);
  final ri = flags >> 23 & 15;
  t.bitDepth = ((flags & 3) + 1) * 8;
  t.channels = flags & 4 != 0 ? 1 : 2;
  if (ri < rates.length) {
    t.sampleRate = rates[ri];
    if (samples != 0xffffffff) t.durationMs = samples * 1000 ~/ t.sampleRate;
  }
  t.fillFrom(await _readApe(src, lyrics: t.wantLyrics));
}

Future<void> _readDsf(ByteSource src, Tags t) async {
  t.codec = 'DSD';
  final b = await src.read(0, 80);
  final metaAt = le64(b, 20);
  t.channels = le32(b, 52);
  t.sampleRate = le32(b, 56);
  t.bitDepth = 1;
  if (t.sampleRate > 0) t.durationMs = le64(b, 64) * 1000 ~/ t.sampleRate;
  if (metaAt > 0) {
    final id3 = await readId3v2(src, metaAt, lyrics: t.wantLyrics);
    if (id3 != null) t.fillFrom(id3.tags);
  }
}

// ---------------------------------------------------------------- WMA

Future<void> _readAsf(ByteSource src, Tags t) async {
  t.codec = 'WMA';
  final head = await src.read(0, 30);
  final end = le64(head, 16);
  final count = le32(head, 24);
  var pos = 30;
  for (var i = 0; i < count && pos + 24 <= end; i++) {
    final h = await src.read(pos, 24);
    final guid = be32(h, 0);
    final size = le64(h, 16);
    if (size < 24) break;
    final body = pos + 24;
    final len = size - 24;
    if (guid == 0xA1DCAB8C) {
      final b = await src.read(body, 80);
      final preroll = le64(b, 56);
      t.durationMs = le64(b, 40) ~/ 10000 - preroll;
    } else if (guid == 0x9107DCB7) {
      final b = await src.read(body, 78);
      if (be32(b, 0) == 0x409E69F8) {
        t.channels = le16(b, 56);
        t.sampleRate = le32(b, 58);
      }
    } else if (guid == 0x3326B275) {
      final b = await src.read(body, len);
      final a = le16(b, 0);
      final c = le16(b, 2);
      t.title ??= _asfText(b, 10, a);
      t.artist ??= _asfText(b, 10 + a, c);
    } else if (guid == 0x40A4D0D2) {
      final b = await src.read(body, len);
      var o = 2;
      for (var k = le16(b, 0); k > 0; k--) {
        final nameLen = le16(b, o);
        final name = _asfText(b, o + 2, nameLen) ?? '';
        o += 2 + nameLen;
        final type = le16(b, o);
        final vlen = le16(b, o + 2);
        final v = o + 4;
        o = v + vlen;
        final text = type == 0 ? _asfText(b, v, vlen) : (type == 3 || type == 2 ? '${le32(b, v)}' : null);
        if (name == 'WM/Picture' && type == 1) {
          var p = v + 5;
          for (var z = 0; z < 2; z++) {
            while (b[p] != 0 || b[p + 1] != 0) {
              p += 2;
            }
            p += 2;
          }
          t.art ??= ArtRef(body + p, le32(b, v + 1));
        }
        if (text == null) continue;
        switch (name) {
          case 'WM/Lyrics' when t.wantLyrics:
            t.lyrics = text;
          case 'WM/AlbumTitle':
            t.album = text;
          case 'WM/AlbumArtist':
            t.albumArtist = text;
          case 'WM/Genre':
            t.genre = text;
          case 'WM/Composer':
            t.composer = text;
          case 'WM/Year' || 'date':
            t.year = parseYear(text);
          case 'WM/TrackNumber':
            t.track = parsePair(text).$1;
          case 'WM/PartOfSet':
            t.disc = parsePair(text).$1;
        }
      }
    }
    pos += size;
  }
}

String? _asfText(Uint8List b, int o, int len) {
  final s = decodeUtf16(Uint8List.sublistView(b, o, o + len)).replaceAll('\u0000', '').trim();
  return s.isEmpty ? null : s;
}

/// Loads the picture an [ArtRef] points at.
Future<Uint8List?> loadArt(ByteSource src, ArtRef ref) async {
  if (ref.inline != null) return ref.inline;
  if (ref.length < 64 || ref.length > 32 << 20) return null;
  final b = await src.read(ref.offset, ref.length);
  if (b.length < ref.length) return null;
  return ref.unsync ? undoUnsync(b) : Uint8List.fromList(b);
}
