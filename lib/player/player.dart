import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../library/models.dart';

enum RepeatKind { off, all, one }

/// A value whose contents can change without the value itself changing.
class Live<T> extends ValueNotifier<T> {
  Live(super.value);
  void touch() => notifyListeners();
}

/// One place in the queue. The same track may be queued twice.
class QueueEntry {
  QueueEntry(this.track);
  Track track;
}

/// The queue and the audio engine. mpv only ever knows the current track and
/// the one after it, which is enough for gapless playback and keeps a queue of
/// 50,000 songs instant.
class PlayerController {
  PlayerController({required this.urlFor, required this.onPlayed, required this.onError, Map<String, String> mpv = const {}}) {
    _player = mk.Player(
      configuration: const mk.PlayerConfiguration(title: 'Fonoteca', bufferSize: 16 * 1024 * 1024),
    );
    unawaited(_configure(mpv));
    _subs = [
      _player.stream.playlist.listen(_onPlaylist),
      _player.stream.position.listen(_onPosition),
      _player.stream.duration.listen((d) {
        if (d > Duration.zero && _loaded) duration.value = d;
      }),
      _player.stream.completed.listen((done) {
        if (done && _loaded) _onEnd();
      }),
      _player.stream.error.listen((e) => _onEngineError(e)),
    ];
  }

  final Future<String> Function(Track) urlFor;
  final void Function(Track) onPlayed;
  final void Function(String) onError;

  late final mk.Player _player;
  late final List<StreamSubscription<Object?>> _subs;

  final ValueNotifier<List<QueueEntry>> queue = ValueNotifier(const []);
  final Live<QueueEntry?> current = Live(null);
  final ValueNotifier<bool> playing = ValueNotifier(false);
  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);
  final ValueNotifier<Duration> duration = ValueNotifier(Duration.zero);
  final ValueNotifier<bool> shuffle = ValueNotifier(false);
  final ValueNotifier<RepeatKind> repeat = ValueNotifier(RepeatKind.off);
  final ValueNotifier<double> volume = ValueNotifier(1);
  final ValueNotifier<double> speed = ValueNotifier(1);
  final ValueNotifier<DateTime?> sleepAt = ValueNotifier(null);

  /// Fires after a jump, so media controls can resync their clock.
  final ValueNotifier<int> seeks = ValueNotifier(0);

  List<QueueEntry> _unshuffled = const [];
  bool _loaded = false;
  bool _counted = false;
  Duration _resumeAt = Duration.zero;
  QueueEntry? _next;
  String _nextAddress = '';
  int _slot = 0;
  int _slots = 0;
  int _epoch = 0;
  Future<void> _work = Future.value();
  Timer? _sleep;
  final _random = Random();

  int get index => current.value == null ? -1 : queue.value.indexOf(current.value!);
  Track? get track => current.value?.track;

  Future<void> _configure(Map<String, String> extra) async {
    final native = _player.platform;
    if (native is! mk.NativePlayer) return;
    // media_kit gives up after 5 seconds, less than a sleeping NAS or a distant
    // one behind a VPN may need to answer.
    for (final MapEntry(:key, :value) in {'network-timeout': '45', 'prefetch-playlist': 'yes', 'gapless-audio': 'yes', 'audio-display': 'no', 'replaygain-clip': 'no', ...extra}.entries) {
      await setEngineOption(key, value);
    }
  }

  Future<void> setEngineOption(String key, String value) async {
    final native = _player.platform;
    if (native is mk.NativePlayer) await native.setProperty(key, value);
  }

  Future<String> engineOption(String key) async {
    final native = _player.platform;
    return native is mk.NativePlayer ? native.getProperty(key) : '';
  }

  Future<void> engineCommand(List<String> command) async {
    final native = _player.platform;
    if (native is mk.NativePlayer) await native.command(command);
  }

  /// Runs engine calls one after another; a newer jump cancels older ones.
  Future<void> _enqueue(Future<void> Function() job) => _work = _work.then((_) => job()).catchError((Object e) => onError('$e'));

  Future<String> _address(Track t) async {
    if (t.offline.isNotEmpty && File(t.offline).existsSync()) return t.offline;
    return urlFor(t);
  }

  Future<mk.Media> _media(QueueEntry e, int slot) async => mk.Media(await _address(e.track), extras: {'entry': e, 'slot': slot});

  // ------------------------------------------------------------ Transport

  /// Replaces the queue and starts at [start].
  Future<void> playAll(List<Track> tracks, {int start = 0, bool? shuffled}) {
    if (tracks.isEmpty) return Future.value();
    if (shuffled != null) shuffle.value = shuffled;
    final entries = [for (final t in tracks) QueueEntry(t)];
    _unshuffled = entries;
    QueueEntry first;
    if (shuffle.value) {
      first = shuffled == true ? entries[_random.nextInt(entries.length)] : entries[start];
      queue.value = _shuffledFrom(first, entries);
    } else {
      first = entries[start];
      queue.value = entries;
    }
    return _start(first);
  }

  List<QueueEntry> _shuffledFrom(QueueEntry first, List<QueueEntry> entries) =>
      [first, ...entries.where((e) => !identical(e, first)).toList()..shuffle(_random)];

  Future<void> jumpTo(QueueEntry entry) => _start(entry);

  Future<void> _start(QueueEntry entry, {Duration at = Duration.zero, bool play = true}) {
    final epoch = ++_epoch;
    _show(entry, at);
    playing.value = play;
    _loaded = false;
    _next = null;
    _nextAddress = '';
    return _enqueue(() async {
      if (epoch != _epoch) return;
      final slot = _slots = _slot = _slots + 1;
      final media = await _media(entry, slot);
      if (epoch != _epoch) return;
      await _player.open(mk.Playlist([mk.Media(media.uri, extras: media.extras, start: at > Duration.zero ? at : null)]), play: play && playing.value);
      if (epoch != _epoch) return;
      _loaded = true;
      await _player.setPlaylistMode(repeat.value == RepeatKind.one ? mk.PlaylistMode.single : mk.PlaylistMode.none);
      await _lineUpNext();
    });
  }

  void _show(QueueEntry entry, [Duration at = Duration.zero]) {
    _counted = false;
    position.value = at;
    duration.value = Duration(milliseconds: entry.track.durationMs);
    current.value = entry;
    seeks.value++;
  }

  QueueEntry? _following() {
    final list = queue.value;
    if (list.isEmpty) return null;
    final i = index + 1;
    if (i < list.length) return list[i];
    return repeat.value == RepeatKind.all ? list.first : null;
  }

  /// Keeps exactly one upcoming track behind the current one in mpv.
  Future<void> _lineUpNext() async {
    if (!_loaded) return;
    final wanted = _following();
    if (identical(wanted, _next) && wanted != null) return;
    final medias = _player.state.playlist.medias;
    final at = _player.state.playlist.index;
    for (var i = medias.length - 1; i > at; i--) {
      await _player.remove(i);
    }
    _next = wanted;
    _nextAddress = '';
    if (wanted == null) return;
    final epoch = _epoch;
    final media = await _media(wanted, ++_slots);
    if (epoch != _epoch) return;
    _nextAddress = media.uri;
    await _player.add(media);
  }

  void _queueChanged() => _enqueue(_lineUpNext);

  void _onPlaylist(mk.Playlist p) {
    if (!_loaded || p.index < 0 || p.index >= p.medias.length) return;
    final extras = p.medias[p.index].extras;
    final slot = extras?['slot'];
    if (slot is! int || slot <= _slot) return;
    // mpv moved on by itself.
    _slot = slot;
    _next = null;
    _nextAddress = '';
    _show(extras!['entry'] as QueueEntry);
    _queueChanged();
  }

  void _onPosition(Duration p) {
    if (!_loaded) return;
    final shown = position.value;
    if ((p - shown).inMilliseconds.abs() < 200) return;
    position.value = p;
    if (p.inSeconds >= 1) _failures = 0;
    final t = track;
    if (t == null || _counted) return;
    final total = duration.value.inSeconds;
    if (p.inSeconds >= 240 || (total > 0 && p.inSeconds * 2 >= total)) {
      _counted = true;
      onPlayed(t);
    }
  }

  void _onEnd() {
    // Only the last track of the queue ends without a successor.
    if (_next != null || repeat.value == RepeatKind.one) return;
    playing.value = false;
    final list = queue.value;
    if (list.isNotEmpty) unawaited(_start(list.first, play: false));
  }

  int _failures = 0;
  int _failedSlot = -1;

  void _onEngineError(String message) {
    final t = track;
    if (t == null || !_loaded || !message.toLowerCase().contains(RegExp('failed to (open|recognize)|cannot open'))) return;
    // The upcoming track is opened early. If that fails it is reported when
    // its turn comes, not while another song is playing.
    if (_nextAddress.isNotEmpty && message.contains(_nextAddress)) return;
    if (_failedSlot == _slot) return;
    _failedSlot = _slot;
    onError('Could not play "${t.title}".');
    final n = _following();
    // Move on, but do not race through a whole unplugged drive.
    if (++_failures >= 3 || n == null) {
      _failures = 0;
      unawaited(pause());
    } else {
      unawaited(_start(n, play: playing.value));
    }
  }

  Future<void> play() async {
    final entry = current.value;
    if (entry == null) return;
    playing.value = true;
    if (!_loaded && _epoch == _restoredEpoch) return _start(entry, at: _resumeAt);
    return _enqueue(_player.play);
  }

  Future<void> pause() {
    playing.value = false;
    return _enqueue(_player.pause);
  }

  Future<void> toggle() => playing.value ? pause() : play();

  Future<void> next() async {
    final n = _following() ?? (queue.value.isEmpty ? null : queue.value.first);
    if (n != null) await _start(n, play: playing.value);
  }

  Future<void> previous() async {
    final i = index;
    if (position.value.inSeconds >= 4 || i < 0) return seek(Duration.zero);
    if (i == 0 && repeat.value != RepeatKind.all) return seek(Duration.zero);
    await _start(queue.value[i == 0 ? queue.value.length - 1 : i - 1], play: playing.value);
  }

  Future<void> seek(Duration to) async {
    final max = duration.value;
    final at = to < Duration.zero ? Duration.zero : (max > Duration.zero && to > max ? max : to);
    position.value = at;
    seeks.value++;
    if (!_loaded && _epoch == _restoredEpoch) {
      _resumeAt = at;
      return;
    }
    await _enqueue(() => _player.seek(at));
  }

  // ------------------------------------------------------------ Queue

  void setShuffle(bool on) {
    if (on == shuffle.value) return;
    shuffle.value = on;
    final now = current.value;
    if (now == null) return;
    if (on) {
      _unshuffled = queue.value;
      queue.value = _shuffledFrom(now, queue.value);
    } else {
      final present = queue.value.toSet();
      final known = _unshuffled.toSet();
      queue.value = [
        ..._unshuffled.where(present.contains),
        ...queue.value.where((e) => !known.contains(e)),
      ];
    }
    _queueChanged();
  }

  void cycleRepeat() => setRepeat(RepeatKind.values[(repeat.value.index + 1) % 3]);

  void setRepeat(RepeatKind r) {
    repeat.value = r;
    _enqueue(() async {
      await _player.setPlaylistMode(r == RepeatKind.one ? mk.PlaylistMode.single : mk.PlaylistMode.none);
      await _lineUpNext();
    });
  }

  void playNext(List<Track> tracks) => _insert(tracks, index + 1);
  void addToQueue(List<Track> tracks) => _insert(tracks, queue.value.length);

  void _insert(List<Track> tracks, int at) {
    if (tracks.isEmpty) return;
    if (queue.value.isEmpty) {
      unawaited(playAll(tracks, shuffled: false));
      return;
    }
    queue.value = List.of(queue.value)..insertAll(at, [for (final t in tracks) QueueEntry(t)]);
    _queueChanged();
  }

  void removeEntry(QueueEntry e) {
    if (identical(e, current.value)) {
      if (queue.value.length == 1) {
        clear();
        return;
      }
      final n = _following();
      final onward = n != null && !identical(n, e);
      unawaited(_start(onward ? n : queue.value.firstWhere((x) => !identical(x, e)), play: onward && playing.value));
    }
    queue.value = queue.value.where((x) => !identical(x, e)).toList();
    _queueChanged();
  }

  void moveEntry(int from, int to) {
    final list = List.of(queue.value);
    final e = list.removeAt(from);
    list.insert(to, e);
    queue.value = list;
    _queueChanged();
  }

  void clear() {
    _epoch++;
    _loaded = false;
    _next = null;
    playing.value = false;
    queue.value = const [];
    _unshuffled = const [];
    current.value = null;
    unawaited(_enqueue(_player.stop));
  }

  /// Swaps in fresh track objects after the library changed.
  void refresh(Map<int, Track> byId) {
    if (queue.value.isEmpty) return;
    var changed = false;
    for (final e in {...queue.value, ..._unshuffled}) {
      final t = byId[e.track.id];
      if (t != null && !identical(t, e.track)) {
        e.track = t;
        changed = true;
      }
    }
    if (changed) {
      queue.value = List.of(queue.value);
      // Same entry, new details: notify by hand.
      current.touch();
    }
  }

  // ------------------------------------------------------------ Extras

  Future<void> setVolume(double v) {
    volume.value = v.clamp(0, 1);
    return _player.setVolume(volume.value * 100);
  }

  Future<void> setSpeed(double v) {
    speed.value = v;
    seeks.value++;
    return _player.setRate(v);
  }

  void sleepIn(Duration? d) {
    _sleep?.cancel();
    sleepAt.value = d == null ? null : DateTime.now().add(d);
    if (d != null) {
      _sleep = Timer(d, () {
        sleepAt.value = null;
        unawaited(pause());
      });
    }
  }

  // ------------------------------------------------------------ Resume

  int _restoredEpoch = -1;

  void restore(List<Track> tracks, int at, Duration resume, {bool shuffled = false, RepeatKind repeating = RepeatKind.off}) {
    shuffle.value = shuffled;
    repeat.value = repeating;
    if (tracks.isEmpty || at < 0 || at >= tracks.length) return;
    queue.value = _unshuffled = [for (final t in tracks) QueueEntry(t)];
    _resumeAt = resume;
    _restoredEpoch = _epoch;
    _show(queue.value[at], resume);
  }

  Future<void> dispose() async {
    _sleep?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    await _player.dispose();
  }
}
