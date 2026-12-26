import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fonoteca/library/store.dart';
import 'package:fonoteca/player/equalizer.dart';
import 'package:fonoteca/ui/common.dart' as ui;
import 'package:fonoteca/ui/equalizer_sheet.dart';
import 'package:fonoteca/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' hide Track;

bool get hasMpv {
  try {
    DynamicLibrary.open(Platform.environment['LIBMPV_LIBRARY_PATH'] ?? 'libmpv.so.2');
    return true;
  } on Object {
    return false;
  }
}

/// A mono 16-bit WAV file. Every second is the same, so [hertz] must be whole.
Uint8List tone(int hertz, {required int seconds}) {
  const rate = 44100;
  final second = Uint8List.sublistView(Int16List.fromList([for (var i = 0; i < rate; i++) (4000 * sin(2 * pi * hertz * i / rate)).round()]));
  final size = second.length * seconds;
  final out = BytesBuilder(copy: false)
    ..add(ascii.encode('RIFF'))
    ..add(Uint32List.fromList([36 + size]).buffer.asUint8List())
    ..add(ascii.encode('WAVEfmt '))
    ..add(Uint32List.fromList([16, 1 | 1 << 16, rate, rate * 2, 2 | 16 << 16]).buffer.asUint8List())
    ..add(ascii.encode('data'))
    ..add(Uint32List.fromList([size]).buffer.asUint8List());
  for (var i = 0; i < seconds; i++) {
    out.add(second);
  }
  return out.takeBytes();
}

void main() {
  late List<String> filters;
  late List<List<String>> commands;
  var saved = '';
  Equalizer open([String from = '']) {
    filters = [];
    commands = [];
    return Equalizer(saved: from, save: (s) => saved = s, setFilters: (f) async => filters.add(f), command: (c) async => commands.add(c))..live = true;
  }

  test('is off until asked, and picking a profile turns it on', () {
    final eq = open();
    expect((eq.on, eq.profile, eq.filters), (false, 'Flat', ''));
    eq.pick('Rock');
    expect((eq.on, eq.profile), (true, 'Rock'));
    expect(filters.single, contains('equalizer@b0=f=31:t=o:w=1:g=4.00:r=f32,'));
    eq.setOn(false);
    expect(filters.last, '');
  });

  test('every profile fits the bands', () {
    for (final p in Equalizer.profiles) {
      expect(p.gains, hasLength(Equalizer.bands.length), reason: p.name);
      expect(p.gains.every((g) => g.abs() <= Equalizer.limit), isTrue, reason: p.name);
    }
    expect({for (final p in Equalizer.profiles) p.name}, hasLength(Equalizer.profiles.length));
  });

  test('moving a band keeps the rest of the profile and survives a restart', () {
    var eq = open()..pick('Rock');
    filters.clear();
    eq.setBand(9, 5.26, dragging: true);
    expect(filters, isEmpty, reason: 'dragging must not rebuild the filters');
    expect(commands.first, ['af-command', 'eq', 'gain', '5.50', 'equalizer@b9']);
    eq.setBand(9, 5.26);
    expect(filters.single, contains('g=5.50'));
    expect(eq.profile, 'Custom');
    expect(eq.gains, [4, 3, 2, 0, -1, -1, 0, 2, 3, 5.5]);
    eq.pick('Jazz');
    eq = open(saved);
    expect((eq.on, eq.profile), (true, 'Jazz'));
    eq.pick('Custom');
    expect(eq.gains.last, 5.5);
  });

  test('makes a new graph a few times a second where the engine is too old to tune', () async {
    final eq = open()..live = false;
    eq.pick('Rock');
    filters.clear();
    for (var g = 1; g < 9; g++) {
      eq.setBand(9, g.toDouble(), dragging: true);
    }
    expect(filters.length + commands.length, 0);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(filters.single, contains('@b9=f=16000:t=o:w=1:g=8.00'));
    eq.setBand(9, 7, dragging: true);
    eq.setBand(9, 7);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(filters, hasLength(2), reason: 'letting go replaces the waiting change');
  });

  test('leaves out bands that a low sample rate cannot hold', () {
    final eq = open()..pick('Rock');
    filters.clear();
    eq.sampleRate = 44100;
    expect(filters, isEmpty, reason: 'no gap between ordinary songs');
    eq.sampleRate = 22050;
    expect(filters.single, allOf(contains('@b8='), isNot(contains('@b9='))));
    eq.setBand(9, 6, dragging: true);
    expect(commands.where((c) => c.last == 'equalizer@b9'), isEmpty);
    eq.sampleRate = 0;
    expect(filters.last, contains('@b9='));
  });

  test('ignores damaged settings', () {
    for (final s in ['', '[]', '{"on":true,"profile":"Gone"}', '{"on":true,"profile":"Custom","custom":[1,2]}']) {
      expect(open(s).profile, 'Flat', reason: s);
    }
  });

  test('turns the song down by as much as the bands add up to', () {
    final eq = open();
    expect(eq.headroom, 0);
    eq.pick('Less bass');
    expect(eq.headroom, 0);
    eq.setBand(0, 0);
    for (var i = 0; i < 10; i++) {
      eq.setBand(i, i == 5 ? 6 : 0);
    }
    expect(eq.headroom, closeTo(6, 0.15));
    eq.setBand(6, 6);
    expect(eq.headroom, inInclusiveRange(6.5, 12));
  });

  if (!hasMpv) return;

  group('in the player', () {
    late Directory dir;
    late Store store;
    setUp(() {
      MediaKit.ensureInitialized();
      dir = Directory.systemTemp.createTempSync('fono_eq');
      ui.store = store = Store('${dir.path}/data');
    });
    tearDown(() async {
      await store.close();
      dir.deleteSync(recursive: true);
    });

    test('changes what is heard, also while playing', () async {
      final song = '${dir.path}/tone.wav';
      final out = File('${dir.path}/out.wav');
      File(song).writeAsBytesSync(tone(62, seconds: 1200));
      final player = Player();
      final native = player.platform! as NativePlayer;
      await native.setProperty('ao', 'pcm');
      await native.setProperty('ao-pcm-file', out.path);
      final eq = Equalizer(saved: jsonEncode({'on': true, 'profile': 'Flat'}), save: (_) {}, setFilters: (f) => native.setProperty('af', f), command: native.command)..live = Equalizer.canTune(await native.getProperty('command-list'));
      await native.setProperty('af', eq.filters);
      // The file output runs far faster than real time, so changes are made in
      // short pauses instead of at a position.
      Future<void> between(void Function() change) async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await player.pause();
        change();
        await player.play();
      }

      await player.open(Media(song));
      await between(() => eq.setBand(1, -12, dragging: true)); // the tone's own band
      await between(() {
        eq.setBand(1, 0, dragging: true);
        eq.setBand(8, 6); // far away, so only the lowered volume is left
      });
      expect(player.state.completed, isFalse);
      while (!player.state.completed) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await player.dispose();
      final s = out.readAsBytesSync();
      final samples = Float32List.sublistView(s, 68, s.length - (s.length - 68) % 4);
      double level(int from) {
        var sum = 0.0;
        for (var i = from; i < from + 44100; i++) {
          sum += samples[i] * samples[i];
        }
        return 10 * log(sum / 44100) / ln10;
      }

      final levels = [for (var i = 44100; i + 88200 < samples.length; i += 44100) level(i) - level(44100)];
      expect(levels.reduce(min), closeTo(-12, 0.3));
      expect(levels.last, closeTo(-6, 0.3));
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('fits a small phone, and dragging a band does not scroll or close it', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.dark), home: const Scaffold(body: EqualizerButton())));
      await tester.tap(find.byType(EqualizerButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rock'));
      await tester.pumpAndSettle();
      expect((store.equalizer.on, store.equalizer.profile), (true, 'Rock'));
      final band = find.byType(Slider).at(3);
      await tester.ensureVisible(band);
      await tester.pumpAndSettle();
      final before = tester.getCenter(band);
      await tester.timedDragFrom(before, const Offset(0, 50), const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(store.equalizer.gains[3], lessThan(-3));
      expect(tester.getCenter(band), before);
      await tester.timedDragFrom(tester.getCenter(band) + const Offset(0, 50), const Offset(0, -110), const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(store.equalizer.gains[3], greaterThan(3));
      expect(find.text('Custom'), findsOne);
      expect(tester.getSemantics(band).rect.isEmpty, isFalse);
    });
  });
}
