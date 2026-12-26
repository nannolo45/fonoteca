import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// A named set of gains in dB, one per band of [Equalizer.bands].
class EqProfile {
  const EqProfile(this.name, this.gains);
  final String name;
  final List<double> gains;
}

/// A ten band equalizer built from mpv audio filters.
///
/// The audio engines we ship for Android and Windows contain only one usable
/// FFmpeg filter, `equalizer`, so everything here is made from it. They cannot
/// convert samples inside a filter graph either, so mpv does that first, to
/// floating point, which also keeps 16-bit songs from clipping between bands.
/// All bands sit in one graph, because mpv fails to pass converted sound from
/// one graph to the next.
class Equalizer extends ChangeNotifier {
  Equalizer({required String saved, required this.save, required this.setFilters, required this.command}) {
    try {
      final s = jsonDecode(saved) as Map<String, Object?>;
      final custom = [for (final g in s['custom'] as List? ?? const []) _tidy((g as num).toDouble())];
      if (custom.length == bands.length) _custom = custom;
      final name = s['profile'];
      if (name == customName ? _custom != null : profiles.any((p) => p.name == name)) _profile = name! as String;
      _on = s['on'] == true;
    } on Object {
      // Nothing saved yet, or not readable: off and flat.
    }
  }

  static const bands = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
  static const limit = 12.0;
  static const customName = 'Custom';
  static const profiles = [
    EqProfile('Flat', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    EqProfile('Bass boost', [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
    EqProfile('Less bass', [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
    EqProfile('Treble boost', [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
    EqProfile('Vocals', [-3, -2, -1, 0, 2, 3, 3, 2, 0, -1]),
    EqProfile('Rock', [4, 3, 2, 0, -1, -1, 0, 2, 3, 3]),
    EqProfile('Pop', [-1, 0, 1, 2, 3, 3, 2, 1, 0, -1]),
    EqProfile('Electronic', [5, 4, 1, 0, -2, 1, 0, 1, 3, 4]),
    EqProfile('Hip-hop', [5, 4, 2, 2, -1, -1, 1, 0, 1, 2]),
    EqProfile('Jazz', [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
    EqProfile('Classical', [3, 2, 1, 0, 0, 0, -1, 0, 2, 3]),
    EqProfile('Acoustic', [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]),
    EqProfile('Small speakers', [-6, -3, 3, 4, 2, 1, 0, 1, 2, 1]),
    EqProfile('Quiet listening', [6, 5, 3, 1, 0, 0, 0, 1, 3, 4]),
  ];

  final void Function(String) save;
  final Future<void> Function(String filters) setFilters;
  final Future<void> Function(List<String>) command;

  /// Whether single bands can be changed inside the running graph. Older
  /// engines, such as the one for Android, need a new graph for each change,
  /// which skips a few hundredths of a second.
  bool live = false;

  /// Reads that from mpv's `command-list`.
  static bool canTune(String commands) {
    try {
      final command = (jsonDecode(commands) as List).cast<Map<String, Object?>>().firstWhere((c) => c['name'] == 'af-command');
      return (command['args']! as List).any((a) => (a as Map)['name'] == 'target');
    } on Object {
      return false;
    }
  }

  Timer? _soon;
  bool _on = false;
  int _rate = 0;
  String _profile = 'Flat';
  List<double>? _custom;

  bool get on => _on;
  String get profile => _profile;
  List<double> get gains => _profile == customName ? _custom! : profiles.firstWhere((p) => p.name == _profile).gains;

  /// How far the whole song is turned down so that boosts cannot distort.
  double get headroom => _headroom(gains);

  /// The value for mpv's `af` option.
  String get filters {
    if (!_on) return '';
    final g = gains;
    final graph = [
      // A peak this wide moves all audible frequencies alike, so it works as a
      // volume control ahead of the bands.
      _filter('pre', 'f=1000:t=q:w=0.0001', -headroom),
      for (final (i, f) in bands.indexed)
        if (_fits(f)) _filter('b$i', 'f=$f:t=o:w=1', g[i]),
    ].join(',');
    return 'format=format=floatp,@eq:lavfi=[$graph]';
  }

  /// FFmpeg refuses the whole graph if a band lies above what a song can hold.
  bool _fits(int band) => _rate <= 0 || band * 2 < _rate;

  /// Tells the sample rate of the song that is starting, 0 if unknown.
  set sampleRate(int rate) {
    final before = filters;
    _rate = rate;
    if (filters != before) setFilters(filters);
  }

  static String _filter(String name, String shape, double gain) => 'equalizer@$name=$shape:g=${_db(gain)}:r=f32';
  void _change(String name, double gain) => command(['af-command', 'eq', 'gain', _db(gain), 'equalizer@$name']);

  static String _db(double v) => v.toStringAsFixed(2);
  static double _tidy(double v) => (v.clamp(-limit, limit) * 2).round() / 2;

  void setOn(bool on) {
    if (on == _on) return;
    _on = on;
    _commit();
  }

  /// Picking a profile also switches the equalizer on. The custom one starts
  /// as a copy of whatever was picked before.
  void pick(String name) {
    if (name == customName) {
      _custom ??= List.of(gains);
    } else if (!profiles.any((p) => p.name == name)) {
      return;
    }
    _on = true;
    _profile = name;
    _commit();
  }

  /// Moves one band, which makes the profile a custom one. While a finger is
  /// still [dragging] only the running graph changes, or a new one is made a few
  /// times a second. Call again without it at the end so that it is kept.
  void setBand(int band, double gain, {bool dragging = false}) {
    final before = gains;
    final wasOn = _on;
    final after = List.of(before)..[band] = _tidy(gain);
    final same = listEquals(before, after);
    if (dragging && same) return;
    if (!same) {
      _custom = after;
      _profile = customName;
      _on = true;
    }
    if (!dragging || !wasOn) {
      _commit();
      return;
    }
    if (live) {
      if (_fits(bands[band])) _change('b$band', after[band]);
      if (_headroom(before) != headroom) _change('pre', -headroom);
    } else {
      _soon ??= Timer(const Duration(milliseconds: 250), () {
        _soon = null;
        setFilters(filters);
      });
    }
    notifyListeners();
  }

  void _commit() {
    _soon?.cancel();
    _soon = null;
    setFilters(filters);
    save(jsonEncode({'on': _on, 'profile': _profile, 'custom': _custom}));
    notifyListeners();
  }

  @override
  void dispose() {
    _soon?.cancel();
    super.dispose();
  }

  /// The highest point of all bands together. Neighbouring bands overlap, so
  /// it can lie above the highest single gain.
  static double _headroom(List<double> gains) {
    if (gains.every((g) => g <= 0)) return 0;
    var top = 0.0;
    for (var f = 20.0; f <= 20000; f *= 1.06) {
      var sum = 0.0;
      for (final (i, centre) in bands.indexed) {
        if (gains[i] != 0) sum += _response(f, centre.toDouble(), gains[i]);
      }
      top = max(top, sum);
    }
    return (top * 10).ceil() / 10;
  }

  /// Gain in dB at [f] of one band, with the formulas FFmpeg uses.
  static double _response(double f, double centre, double gain) {
    const rate = 44100;
    final a = pow(10, gain / 40).toDouble();
    final w0 = 2 * pi * centre / rate;
    final alpha = sin(w0) * _sinh(ln2 / 2 * w0 / sin(w0));
    final w = 2 * pi * f / rate;
    // |b0 + b1 z^-1 + b2 z^-2|, with b1 the same above and below the line.
    double size(double k) {
      final re = (1 + k) - 2 * cos(w0) * cos(w) + (1 - k) * cos(2 * w);
      final im = 2 * cos(w0) * sin(w) - (1 - k) * sin(2 * w);
      return re * re + im * im;
    }

    return 10 * log(size(alpha * a) / size(alpha / a)) / ln10;
  }

  static double _sinh(double x) => (exp(x) - exp(-x)) / 2;
}
