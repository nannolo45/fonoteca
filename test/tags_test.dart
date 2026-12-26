import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart' hide Tags;
import 'package:fonoteca/tags/byte_source.dart';
import 'package:fonoteca/tags/tag_reader.dart';
import 'package:fonoteca/tags/tag_writer.dart';
import 'package:fonoteca/tags/tags.dart';

late Directory dir;

String make(String name, List<String> codec, {bool cover = false}) {
  final out = '${dir.path}/$name';
  final r = Process.runSync('ffmpeg', [
    '-v', 'error', '-y', //
    '-f', 'lavfi', '-i', 'sine=frequency=440:duration=3:sample_rate=44100',
    if (cover) ...['-i', '${dir.path}/cover.jpg', '-map', '0:a', '-map', '1:v', '-c:v', 'copy', '-disposition:v', 'attached_pic'],
    '-ac', '2', ...codec,
    '-metadata', 'title=Città vuota', '-metadata', 'artist=Mina', '-metadata', 'album=Studio Uno',
    '-metadata', 'album_artist=Mina', '-metadata', 'genre=Pop', '-metadata', 'date=1965',
    '-metadata', 'track=3/12', '-metadata', 'disc=1/2', '-metadata', 'composer=Pomus',
    out,
  ]);
  if (r.exitCode != 0) throw StateError('${r.stderr}');
  return out;
}

String audioHash(String path) {
  final r = Process.runSync('ffmpeg', ['-v', 'error', '-i', path, '-map', '0:a', '-f', 'md5', '-']);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  expect('${r.stderr}', isEmpty);
  return '${r.stdout}';
}

Map<String, String> ffTags(String path) {
  final r = Process.runSync('ffprobe', ['-v', 'error', '-show_entries', 'format_tags:stream_tags', '-of', 'default=nw=1', path]);
  return {
    for (final l in '${r.stdout}'.split('\n').where((l) => l.startsWith('TAG:')))
      l.substring(4, l.indexOf('=')).toLowerCase(): l.substring(l.indexOf('=') + 1).trim(),
  };
}

Future<Tags> read(String path) async {
  final s = LocalFileSource(path);
  try {
    return await readTags(s, path);
  } finally {
    s.close();
  }
}

Future<void> write(String path, TagEdit edit) async {
  final s = LocalFileSource(path);
  final out = BytesBuilder();
  for (final seg in await planTagWrite(s, edit)) {
    out.add(switch (seg) { NewBytes(:final bytes) => bytes, CopyRange() => s.read(seg.start, seg.length) });
  }
  s.close();
  File(path).writeAsBytesSync(out.takeBytes());
}

void main() {
  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('fonoteca');
    Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=300x300', '-frames:v', '1', '${dir.path}/cover.jpg']);
    Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'mandelbrot=size=600x600', '-frames:v', '1', '${dir.path}/big.png']);
  });
  tearDownAll(() => dir.deleteSync(recursive: true));

  final formats = <String, (List<String>, String)>{
    'a.mp3': (['-c:a', 'libmp3lame', '-b:a', '128k'], 'MP3'),
    'vbr.mp3': (['-c:a', 'libmp3lame', '-q:a', '4', '-id3v2_version', '3', '-write_id3v1', '1'], 'MP3'),
    'a.flac': (['-c:a', 'flac'], 'FLAC'),
    'a.m4a': (['-c:a', 'aac'], 'AAC'),
    'fast.m4a': (['-c:a', 'aac', '-movflags', '+faststart'], 'AAC'),
    'alac.m4a': (['-c:a', 'alac'], 'ALAC'),
    'a.ogg': (['-c:a', 'libvorbis'], 'Vorbis'),
    'a.opus': (['-c:a', 'libopus'], 'Opus'),
    'a.wav': (['-c:a', 'pcm_s16le'], 'WAV'),
    'a.aiff': (['-c:a', 'pcm_s16be', '-write_id3v2', '1'], 'AIFF'),
    'a.wma': (['-c:a', 'wmav2'], 'WMA'),
    'a.wv': (['-c:a', 'wavpack'], 'WavPack'),
  };

  for (final MapEntry(key: name, value: (codec, label)) in formats.entries) {
    test('reads $name', () async {
      final t = await read(make(name, codec));
      expect(t.codec, label);
      expect(t.title, 'Città vuota');
      expect(t.artist, 'Mina');
      expect(t.album, 'Studio Uno');
      expect(t.genre, 'Pop');
      expect(t.year, 1965);
      expect(t.track, 3);
      expect(t.durationMs, closeTo(3000, 120));
      expect(t.channels, 2);
      expect(t.sampleRate, label == 'Opus' ? 48000 : 44100);
    });
  }

  for (final name in ['a.mp3', 'vbr.mp3', 'a.flac', 'a.m4a', 'fast.m4a', 'alac.m4a', 'a.ogg', 'a.opus']) {
    test('rewrites $name without touching the audio', () async {
      final path = make('w_$name', formats[name]!.$1, cover: !name.contains('.o'));
      final before = audioHash(path);
      final cover = File('${dir.path}/big.png').readAsBytesSync();
      await write(path, TagEdit(title: 'Perché no? 日本', artist: 'Mina Mazzini', year: 1966, track: 4, cover: cover));
      expect(audioHash(path), before);
      final t = await read(path);
      expect(t.title, 'Perché no? 日本');
      expect(t.artist, 'Mina Mazzini');
      expect(t.album, 'Studio Uno');
      expect(t.composer, 'Pomus');
      expect((t.year, t.track, t.disc), (1966, 4, 1));
      final s = LocalFileSource(path);
      expect(await loadArt(s, t.art!), cover);
      s.close();
      // An independent reader agrees.
      final ff = ffTags(path);
      expect(ff['title'], 'Perché no? 日本');
      expect(ff['album'], 'Studio Uno');
      // A second edit shrinks the tag again, and removes a field.
      await write(path, TagEdit(genre: '', cover: File('${dir.path}/cover.jpg').readAsBytesSync()));
      expect(audioHash(path), before);
      final again = await read(path);
      expect(again.genre, isNull);
      expect(again.title, 'Perché no? 日本');
    });
  }

  test('repairs UTF-8 stored in a Latin-1 frame while reading', () {
    expect(decodeId3Text(Uint8List.fromList([0, 0x43, 0x61, 0x66, 0xc3, 0xa9])), ['Café']);
    expect(decodeId3Text(Uint8List.fromList([0, 0x43, 0x61, 0x66, 0xe9])), ['Café']);
  });

  test('survives truncated files at every length', () async {
    for (final n in ['a.mp3', 'a.flac', 'a.m4a', 'a.ogg', 'a.wma', 'a.wv', 'a.aiff']) {
      final bytes = File(make('t_$n', formats[n]!.$1)).readAsBytesSync();
      for (var len = 0; len < 6000; len += 37) {
        await readTags(MemorySource(Uint8List.sublistView(bytes, 0, len)), n);
      }
    }
  });
}
