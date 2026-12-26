import 'dart:convert';
import 'dart:typed_data';

import 'byte_source.dart';
import 'tag_reader.dart';
import 'tags.dart';

/// A rewritten file, described as fresh bytes and untouched ranges of the
/// original. The audio itself is always copied verbatim.
sealed class Segment {
  int get length;
}

class NewBytes extends Segment {
  NewBytes(this.bytes);
  final Uint8List bytes;
  @override
  int get length => bytes.length;
}

class CopyRange extends Segment {
  CopyRange(this.start, this.end);
  final int start;
  final int end;
  @override
  int get length => end - start;
}

class UnsupportedTagWrite implements Exception {
  const UnsupportedTagWrite(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

const writableExtensions = {'mp3', 'flac', 'm4a', 'm4b', 'mp4', 'ogg', 'oga', 'opus'};

Future<List<Segment>> planTagWrite(ByteSource raw, TagEdit edit) async {
  final src = BufferedSource(raw);
  final head = await src.read(0, 12);
  if (head.length < 12) throw const UnsupportedTagWrite('The file is empty or damaged');
  var start = 0;
  if (head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) {
    start = 10 + syncsafe(head, 6) + (head[3] == 4 && head[5] & 0x10 != 0 ? 10 : 0);
  }
  final at = await src.read(start, 12);
  if (at.length < 12) throw const UnsupportedTagWrite('The file is damaged');
  if (ascii4(at, 0) == 'fLaC') return _flac(src, start, edit);
  if (ascii4(at, 0) == 'OggS') return _ogg(src, edit);
  if (ascii4(at, 4) == 'ftyp') return _mp4(src, edit);
  if (at[0] == 0xff && at[1] & 0xe0 == 0xe0) return _mp3(src, start, edit);
  if (start > 0 && !const {'RIFF', 'FORM', 'MAC ', 'wvpk'}.contains(ascii4(at, 0))) {
    // Some files carry padding between the tag and the first frame.
    final probe = await src.read(start, 4096);
    for (var i = 0; i + 1 < probe.length; i++) {
      if (probe[i] == 0xff && probe[i + 1] & 0xe0 == 0xe0) return _mp3(src, start, edit);
      if (probe[i] != 0) break;
    }
  }
  throw const UnsupportedTagWrite('Tags in this format can only be fixed in the library');
}

Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);
Uint8List _u32le(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

// ---------------------------------------------------------------- ID3v2

const _v22to23 = {
  'TT2': 'TIT2', 'TP1': 'TPE1', 'TP2': 'TPE2', 'TAL': 'TALB', 'TCM': 'TCOM', 'TCO': 'TCON', //
  'TYE': 'TYER', 'TRK': 'TRCK', 'TPA': 'TPOS', 'TCP': 'TCMP', 'TEN': 'TENC', 'TSS': 'TSSE',
  'TBP': 'TBPM', 'COM': 'COMM', 'ULT': 'USLT', 'TXX': 'TXXX', 'TT1': 'TIT1', 'TT3': 'TIT3',
  'TP3': 'TPE3', 'TP4': 'TPE4', 'TXT': 'TEXT', 'TCR': 'TCOP', 'TPB': 'TPUB', 'TRC': 'TSRC',
};

Future<List<Segment>> _mp3(ByteSource src, int audioStart, TagEdit e) async {
  var version = 3;
  final frames = <Id3Frame>[];
  if (audioStart > 0) {
    final h = await src.read(0, 10);
    final old = h[3];
    final flags = h[5];
    if (old < 2 || old > 4) throw const UnsupportedTagWrite('Unknown ID3 version');
    if (old == 4) version = 4;
    var body = Uint8List.fromList(await src.read(10, syncsafe(h, 6)));
    if (flags & 0x80 != 0 && old < 4) body = undoUnsync(body);
    var o = 0;
    if (flags & 0x40 != 0 && old > 2) o = old == 4 ? syncsafe(body, 0) : be32(body, 0) + 4;
    final hl = old == 2 ? 6 : 10;
    while (o + hl <= body.length && body[o] != 0) {
      final id = String.fromCharCodes(body, o, o + (old == 2 ? 3 : 4));
      var len = old == 2 ? be24(body, o + 3) : (old == 4 ? syncsafe(body, o + 4) : be32(body, o + 4));
      if (old == 4 && be32(body, o + 4) != len) {
        final plain = be32(body, o + 4);
        bool frameAt(int p) =>
            p == body.length || (p + 4 <= body.length && (body[p] == 0 || RegExp(r'^[A-Z0-9]{4}$').hasMatch(ascii4(body, p))));
        if (!frameAt(o + 10 + len) && frameAt(o + 10 + plain)) len = plain;
      }
      final ff = old == 2 ? 0 : be16(body, o + 8);
      if (len <= 0 || o + hl + len > body.length) break;
      final data = Uint8List.sublistView(body, o + hl, o + hl + len);
      if (old == 2) {
        final mapped = _v22to23[id];
        if (mapped != null) {
          frames.add(Id3Frame(mapped, 0, data));
        } else if (id == 'PIC' && len > 6) {
          final fmt = String.fromCharCodes(data, 1, 4).toUpperCase();
          final mime = fmt == 'PNG' ? 'image/png' : 'image/jpeg';
          final b = BytesBuilder()
            ..addByte(data[0])
            ..add(latin1.encode(mime))
            ..addByte(0)
            ..add(Uint8List.sublistView(data, 4));
          frames.add(Id3Frame('APIC', 0, b.takeBytes()));
        }
      } else {
        frames.add(Id3Frame(id, ff, data));
      }
      o += hl + len;
    }
  }

  void set(String id, String? value, {List<String> alsoDrop = const []}) {
    if (value == null) return;
    frames.removeWhere((f) => f.id == id || alsoDrop.contains(f.id));
    if (value.isEmpty) return;
    frames.add(Id3Frame(id, 0, _id3TextFrame(value, version)));
  }

  String? number(int? n, String id) {
    if (n == null) return null;
    if (n == 0) return '';
    // Keep the "/12" of "3/12".
    for (final f in frames.where((f) => f.id == id)) {
      final text = decodeId3Text(f.data);
      final total = text.isEmpty ? null : parsePair(text.first).$2;
      if (total != null && total >= n) return '$n/$total';
    }
    return '$n';
  }

  set('TIT2', e.title);
  set('TPE1', e.artist);
  set('TALB', e.album);
  set('TPE2', e.albumArtist);
  set('TCON', e.genre);
  set('TCOM', e.composer);
  set('TRCK', number(e.track, 'TRCK'));
  set('TPOS', number(e.disc, 'TPOS'));
  if (e.year != null) {
    set(version == 4 ? 'TDRC' : 'TYER', e.year == 0 ? '' : '${e.year}', alsoDrop: ['TYER', 'TDRC', 'TDAT', 'TIME']);
  }
  if (e.cover != null) {
    frames.removeWhere((f) => f.id == 'APIC');
    if (e.cover!.isNotEmpty) {
      final b = BytesBuilder()
        ..addByte(0)
        ..add(latin1.encode(imageMime(e.cover!)))
        ..add(const [0, 3, 0])
        ..add(e.cover!);
      frames.add(Id3Frame('APIC', 0, b.takeBytes()));
    }
  }

  final body = BytesBuilder();
  for (final f in frames) {
    body.add(latin1.encode(f.id));
    body.add(version == 4 ? _syncsafe(f.data.length) : _u32(f.data.length));
    body.add([f.flags >> 8, f.flags & 0xff]);
    body.add(f.data);
  }
  body.add(Uint8List(2048)); // room for the next edit
  final content = body.takeBytes();
  final out = BytesBuilder()
    ..add([0x49, 0x44, 0x33, version, 0, 0])
    ..add(_syncsafe(content.length))
    ..add(content);

  // The old 30-character ID3v1 tag would contradict the new values.
  var end = src.length;
  if (end - audioStart > 128) {
    final tail = await src.read(end - 128, 3);
    if (tail[0] == 0x54 && tail[1] == 0x41 && tail[2] == 0x47) end -= 128;
  }
  return [NewBytes(out.takeBytes()), CopyRange(audioStart, end)];
}

Uint8List _syncsafe(int v) =>
    Uint8List.fromList([v >> 21 & 0x7f, v >> 14 & 0x7f, v >> 7 & 0x7f, v & 0x7f]);

Uint8List _id3TextFrame(String v, int version) {
  if (v.codeUnits.every((c) => c < 0x80)) return Uint8List.fromList([0, ...v.codeUnits]);
  if (version == 4) return Uint8List.fromList([3, ...utf8.encode(v)]);
  final b = BytesBuilder()..add([1, 0xff, 0xfe]);
  for (final u in v.codeUnits) {
    b.add([u & 0xff, u >> 8]);
  }
  return b.takeBytes();
}

// ---------------------------------------------------------------- Vorbis comments

Uint8List _editComments(Uint8List old, int offset, TagEdit e, {Uint8List? pictureBlock, bool dropPicture = false}) {
  var o = offset;
  final vendorLen = le32(old, o);
  final vendor = Uint8List.sublistView(old, o + 4, o + 4 + vendorLen);
  o += 4 + vendorLen;
  final entries = <(String, Uint8List)>[];
  var n = le32(old, o);
  o += 4;
  for (; n > 0 && o + 4 <= old.length; n--) {
    final len = le32(old, o);
    o += 4;
    if (o + len > old.length) break;
    final raw = Uint8List.sublistView(old, o, o + len);
    o += len;
    final eq = raw.indexOf(0x3d);
    entries.add((eq < 0 ? '' : String.fromCharCodes(raw, 0, eq).toUpperCase(), raw));
  }
  void set(List<String> keys, Object? value) {
    if (value == null) return;
    entries.removeWhere((x) => keys.contains(x.$1));
    if (value == '' || value == 0) return;
    entries.add((keys.first, utf8.encode('${keys.first}=$value')));
  }

  set(['TITLE'], e.title);
  set(['ARTIST'], e.artist);
  set(['ALBUM'], e.album);
  set(['ALBUMARTIST', 'ALBUM ARTIST'], e.albumArtist);
  set(['GENRE'], e.genre);
  set(['COMPOSER'], e.composer);
  set(['DATE', 'YEAR'], e.year);
  set(['TRACKNUMBER'], e.track);
  set(['DISCNUMBER'], e.disc);
  if (pictureBlock != null || dropPicture) {
    entries.removeWhere((x) => x.$1 == 'METADATA_BLOCK_PICTURE' || x.$1 == 'COVERART');
  }
  if (pictureBlock != null) {
    entries.add(('', latin1.encode('METADATA_BLOCK_PICTURE=${base64.encode(pictureBlock)}')));
  }
  final b = BytesBuilder()
    ..add(_u32le(vendor.length))
    ..add(vendor)
    ..add(_u32le(entries.length));
  for (final (_, raw) in entries) {
    b
      ..add(_u32le(raw.length))
      ..add(raw);
  }
  return b.takeBytes();
}

Uint8List _pictureBlock(Uint8List image) {
  final mime = latin1.encode(imageMime(image));
  return (BytesBuilder()
        ..add(_u32(3))
        ..add(_u32(mime.length))
        ..add(mime)
        ..add(Uint8List(4 + 16))
        ..add(_u32(image.length))
        ..add(image))
      .takeBytes();
}

Future<List<Segment>> _flac(ByteSource src, int start, TagEdit e) async {
  final blocks = <(int, Uint8List)>[];
  var pos = start + 4;
  Uint8List? comments;
  while (true) {
    final h = await src.read(pos, 4);
    if (h.length < 4) throw const UnsupportedTagWrite('The file is damaged');
    final type = h[0] & 0x7f;
    final len = be24(h, 1);
    final last = h[0] & 0x80 != 0;
    final data = Uint8List.fromList(await src.read(pos + 4, len));
    if (data.length != len) throw const UnsupportedTagWrite('The file is damaged');
    pos += 4 + len;
    if (type == 4) {
      comments = data;
    } else if (type == 6 && e.cover != null) {
      // Replaced below.
    } else if (type != 1) {
      blocks.add((type, data));
    }
    if (last) break;
  }
  if (blocks.isEmpty || blocks.first.$1 != 0) throw const UnsupportedTagWrite('The file is damaged');
  final fresh = _editComments(comments ?? Uint8List(8), 0, e);
  blocks.insert(1, (4, fresh));
  if (e.cover != null && e.cover!.isNotEmpty) blocks.add((6, _pictureBlock(e.cover!)));
  blocks.add((1, Uint8List(4096)));
  final b = BytesBuilder()..add(latin1.encode('fLaC'));
  for (var i = 0; i < blocks.length; i++) {
    final (type, data) = blocks[i];
    if (data.length > 0xffffff) throw const UnsupportedTagWrite('The cover is too large for a FLAC file');
    b
      ..add([type | (i == blocks.length - 1 ? 0x80 : 0), data.length >> 16, data.length >> 8 & 0xff, data.length & 0xff])
      ..add(data);
  }
  // A stray ID3 tag in front of the FLAC stream is dropped: the player reads
  // the native tag first, and other players choke on it.
  return [NewBytes(b.takeBytes()), CopyRange(pos, src.length)];
}

// ---------------------------------------------------------------- Ogg

final _crcTable = List<int>.generate(256, (i) {
  var r = i << 24;
  for (var k = 0; k < 8; k++) {
    r = r & 0x80000000 != 0 ? (r << 1 ^ 0x04c11db7) & 0xffffffff : r << 1 & 0xffffffff;
  }
  return r;
});

int _oggCrc(Uint8List b, int start, int end) {
  var crc = 0;
  for (var i = start; i < end; i++) {
    crc = (crc << 8 & 0xffffffff) ^ _crcTable[(crc >> 24 ^ b[i]) & 0xff];
  }
  return crc;
}

Future<List<Segment>> _ogg(ByteSource src, TagEdit e) async {
  if (src.length > 300 << 20) throw const UnsupportedTagWrite('The file is too large to rewrite');
  final all = Uint8List.fromList(await src.read(0, src.length));
  final pages = <(int, int)>[]; // start, end
  var pos = 0;
  int? serial;
  while (pos + 27 <= all.length) {
    if (ascii4(all, pos) != 'OggS') throw const UnsupportedTagWrite('The file is damaged');
    final segs = all[pos + 26];
    var body = 0;
    for (var i = 0; i < segs; i++) {
      body += all[pos + 27 + i];
    }
    final end = pos + 27 + segs + body;
    if (end > all.length) break; // truncated last page, copied as is
    serial ??= le32(all, pos + 14);
    if (le32(all, pos + 14) != serial) {
      throw const UnsupportedTagWrite('Files with several streams can only be fixed in the library');
    }
    pages.add((pos, end));
    pos = end;
  }
  final trailing = pos;
  if (pages.isEmpty) throw const UnsupportedTagWrite('The file is damaged');

  // Collect header packets until they end on a page boundary.
  final first = pages.first;
  final idAt = first.$1 + 27 + all[first.$1 + 26];
  final opus = ascii4(all, idAt) == 'Opus';
  final vorbis = String.fromCharCodes(all, idAt + 1, idAt + 7) == 'vorbis';
  if (!opus && !vorbis) throw const UnsupportedTagWrite('Tags in this format can only be fixed in the library');
  final need = opus ? 1 : 2;
  final packets = <Uint8List>[];
  final cur = BytesBuilder();
  var p = 1;
  while (packets.length < need && p < pages.length) {
    final (ps, _) = pages[p];
    final segs = all[ps + 26];
    var o = ps + 27 + segs;
    for (var i = 0; i < segs; i++) {
      final s = all[ps + 27 + i];
      cur.add(Uint8List.sublistView(all, o, o + s));
      o += s;
      if (s < 255) {
        packets.add(cur.takeBytes());
        if (packets.length == need && i != segs - 1) {
          throw const UnsupportedTagWrite('Unusual Ogg layout, fixed in the library only');
        }
      }
    }
    p++;
  }
  if (packets.length < need) throw const UnsupportedTagWrite('The file is damaged');
  final headerPages = p - 1;

  final skip = opus ? 8 : 7;
  final hasCover = e.cover != null && e.cover!.isNotEmpty;
  final comments = _editComments(
    packets[0],
    skip,
    e,
    pictureBlock: hasCover ? _pictureBlock(e.cover!) : null,
    dropPicture: e.cover != null,
  );
  final packet = BytesBuilder()
    ..add(Uint8List.sublistView(packets[0], 0, skip))
    ..add(comments);
  if (vorbis) packet.addByte(1); // framing bit
  packets[0] = packet.takeBytes();

  final fresh = _paginate(packets, serial!, 1);
  final delta = fresh.count - headerPages;
  final out = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(all, 0, first.$2))
    ..add(fresh.bytes);
  final view = ByteData.sublistView(all);
  for (; p < pages.length; p++) {
    final (ps, pe) = pages[p];
    if (delta != 0) {
      view.setUint32(ps + 18, le32(all, ps + 18) + delta, Endian.little);
      view.setUint32(ps + 22, 0);
      view.setUint32(ps + 22, _oggCrc(all, ps, pe), Endian.little);
    }
  }
  out.add(Uint8List.sublistView(all, pages.length > headerPages + 1 ? pages[headerPages + 1].$1 : trailing));
  return [NewBytes(out.takeBytes())];
}

({Uint8List bytes, int count}) _paginate(List<Uint8List> packets, int serial, int sequence) {
  final lacing = <int>[];
  final body = BytesBuilder();
  for (final p in packets) {
    var left = p.length;
    while (left >= 255) {
      lacing.add(255);
      left -= 255;
    }
    lacing.add(left);
    body.add(p);
  }
  final data = body.takeBytes();
  final out = BytesBuilder();
  var seg = 0;
  var at = 0;
  var count = 0;
  var continued = false;
  while (seg < lacing.length) {
    final n = lacing.length - seg > 255 ? 255 : lacing.length - seg;
    final table = lacing.sublist(seg, seg + n);
    final len = table.fold(0, (a, b) => a + b);
    final ends = table.any((s) => s < 255);
    final page = Uint8List(27 + n + len);
    final v = ByteData.sublistView(page);
    page.setAll(0, latin1.encode('OggS'));
    page[5] = continued ? 1 : 0;
    // Pages on which no packet finishes carry granule position -1.
    if (!ends) page.fillRange(6, 14, 0xff);
    v.setUint32(14, serial, Endian.little);
    v.setUint32(18, sequence + count, Endian.little);
    page[26] = n;
    page.setAll(27, table);
    page.setRange(27 + n, 27 + n + len, data, at);
    v.setUint32(22, _oggCrc(page, 0, page.length), Endian.little);
    out.add(page);
    continued = table.last == 255;
    seg += n;
    at += len;
    count++;
  }
  return (bytes: out.takeBytes(), count: count);
}

// ---------------------------------------------------------------- MP4

Uint8List _atom(String type, List<Uint8List> parts) {
  final size = parts.fold(8, (a, p) => a + p.length);
  final b = BytesBuilder()
    ..add(_u32(size))
    ..add(latin1.encode(type));
  parts.forEach(b.add);
  return b.takeBytes();
}

Uint8List _dataAtom(int kind, Uint8List value) => _atom('data', [_u32(kind), Uint8List(4), value]);

Future<List<Segment>> _mp4(ByteSource src, TagEdit e) async {
  final top = await mp4Atoms(src, 0, src.length);
  if (top.any((a) => a.type == 'moof')) {
    throw const UnsupportedTagWrite('Fragmented MP4 files can only be fixed in the library');
  }
  final moov = top.where((a) => a.type == 'moov').firstOrNull;
  final covered = top.isEmpty ? 0 : top.last.end;
  if (moov == null || covered != src.length || moov.size > 64 << 20) {
    throw const UnsupportedTagWrite('The file is damaged');
  }
  Future<Uint8List> bytes(Mp4Atom a) async => Uint8List.fromList(await src.read(a.offset, a.size));

  final items = <(String, Uint8List)>[];
  final moovParts = <(String, Uint8List)>[];
  final udtaParts = <Uint8List>[];
  final metaParts = <Uint8List>[];
  for (final a in await mp4Atoms(src, moov.body, moov.end)) {
    if (a.type != 'udta') {
      moovParts.add((a.type, await bytes(a)));
      continue;
    }
    for (final u in await mp4Atoms(src, a.body, a.end)) {
      if (u.type != 'meta') {
        udtaParts.add(await bytes(u));
        continue;
      }
      for (final m in await mp4Atoms(src, u.body + 4, u.end)) {
        if (m.type == 'ilst') {
          for (final i in await mp4Atoms(src, m.body, m.end)) {
            items.add((i.type, await bytes(i)));
          }
        } else if (m.type != 'free') {
          metaParts.add(await bytes(m));
        }
      }
    }
  }

  void put(String type, Uint8List? data) {
    final at = items.indexWhere((i) => i.$1 == type);
    items.removeWhere((i) => i.$1 == type);
    if (data != null) items.insert(at < 0 ? items.length : at, (type, _atom(type, [data])));
  }

  void text(String type, String? v) {
    if (v == null) return;
    put(type, v.isEmpty ? null : _dataAtom(1, utf8.encode(v)));
  }

  void number(String type, int? n, int size) {
    if (n == null) return;
    var total = 0;
    final old = items.where((i) => i.$1 == type).firstOrNull;
    if (old != null && old.$2.length >= 30) total = be16(old.$2, 28);
    final d = Uint8List(size);
    d.buffer.asByteData()
      ..setUint16(2, n)
      ..setUint16(4, total);
    put(type, n == 0 ? null : _dataAtom(0, d));
  }

  text('\u00a9nam', e.title);
  text('\u00a9ART', e.artist);
  text('\u00a9alb', e.album);
  text('aART', e.albumArtist);
  if (e.genre != null) put('gnre', null);
  text('\u00a9gen', e.genre);
  text('\u00a9wrt', e.composer);
  text('\u00a9day', e.year == null ? null : (e.year == 0 ? '' : '${e.year}'));
  number('trkn', e.track, 8);
  number('disk', e.disc, 6);
  if (e.cover != null) {
    put('covr', e.cover!.isEmpty ? null : _dataAtom(imageMime(e.cover!) == 'image/png' ? 14 : 13, e.cover!));
  }

  if (metaParts.isEmpty) {
    metaParts.add(_atom('hdlr', [
      Uint8List(8),
      latin1.encode('mdirappl'),
      Uint8List(9),
    ]));
  }
  final ilst = _atom('ilst', [for (final i in items) i.$2]);
  final meta = _atom('meta', [Uint8List(4), ...metaParts, ilst]);
  final udta = _atom('udta', [...udtaParts, meta]);
  final newSize = 8 + moovParts.fold<int>(0, (a, p) => a + p.$2.length) + udta.length;
  final delta = newSize - moov.size;
  if (delta != 0) {
    for (final (type, b) in moovParts) {
      if (type == 'trak') _shiftChunks(b, 8, b.length, moov.offset, delta);
    }
  }
  final fresh = _atom('moov', [for (final p in moovParts) p.$2, udta]);
  return [
    if (moov.offset > 0) CopyRange(0, moov.offset),
    NewBytes(fresh),
    if (moov.end < src.length) CopyRange(moov.end, src.length),
  ];
}

/// Chunk offsets are absolute, so everything after `moov` moves with it.
void _shiftChunks(Uint8List b, int from, int to, int moovAt, int delta) {
  final v = ByteData.sublistView(b);
  var o = from;
  while (o + 8 <= to) {
    final size = be32(b, o);
    if (size < 8 || o + size > to) throw const UnsupportedTagWrite('The file is damaged');
    final type = ascii4(b, o + 4);
    if (const {'mdia', 'minf', 'stbl'}.contains(type)) {
      _shiftChunks(b, o + 8, o + size, moovAt, delta);
    } else if (type == 'stco') {
      final n = be32(b, o + 12);
      for (var i = 0; i < n; i++) {
        final at = o + 16 + i * 4;
        final value = be32(b, at);
        if (value > moovAt) v.setUint32(at, value + delta);
      }
    } else if (type == 'co64') {
      final n = be32(b, o + 12);
      for (var i = 0; i < n; i++) {
        final at = o + 16 + i * 8;
        final value = be64(b, at);
        if (value > moovAt) v.setInt64(at, value + delta);
      }
    }
    o += size;
  }
}
