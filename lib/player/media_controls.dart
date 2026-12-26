import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:smtc_windows/smtc_windows.dart';

import '../library/models.dart';
import 'player.dart';

/// Lock screen, notification, headset and media keys on every platform.
Future<void> connectMediaControls(PlayerController player, String Function(Track) artPath) async {
  try {
    if (Platform.isWindows) {
      await _Windows.connect(player);
      return;
    }
    if (Platform.isAndroid) await _connectAudioFocus(player);
    await AudioService.init(
      builder: () => _Handler(player, artPath),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'io.github.nannolo45.fonoteca.playback',
        androidNotificationChannelName: 'Playback',
        androidNotificationIcon: 'drawable/ic_notification',
        androidStopForegroundOnPause: true,
      ),
    );
  } on Object catch (e) {
    // Playback works without them, for example on a Linux box without D-Bus.
    debugPrint('Media controls unavailable: $e');
  }
}

Future<void> _connectAudioFocus(PlayerController player) async {
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  var resume = false;
  var ducked = false;
  player.playing.addListener(() {
    if (player.playing.value) unawaited(session.setActive(true));
  });
  session.interruptionEventStream.listen((e) {
    if (e.begin) {
      if (e.type == AudioInterruptionType.duck) {
        ducked = true;
        unawaited(player.setEngineOption('volume', '${player.volume.value * 30}'));
      } else {
        resume = player.playing.value && e.type == AudioInterruptionType.pause;
        unawaited(player.pause());
      }
    } else {
      if (ducked) {
        ducked = false;
        unawaited(player.setEngineOption('volume', '${player.volume.value * 100}'));
      } else if (resume && e.type == AudioInterruptionType.pause) {
        unawaited(player.play());
      }
      resume = false;
    }
  });
  session.becomingNoisyEventStream.listen((_) => unawaited(player.pause()));
}

class _Handler extends BaseAudioHandler with SeekHandler {
  _Handler(this.player, this.artPath) {
    for (final l in <Listenable>[player.current, player.duration]) {
      l.addListener(_item);
    }
    for (final l in <Listenable>[player.playing, player.current, player.seeks, player.repeat, player.shuffle]) {
      l.addListener(_state);
    }
    _item();
    _state();
  }

  final PlayerController player;
  final String Function(Track) artPath;

  void _item() {
    final t = player.track;
    if (t == null) return;
    final art = artPath(t);
    mediaItem.add(
      MediaItem(
        id: '${t.id}',
        title: t.title,
        artist: t.displayArtist,
        album: t.album,
        duration: player.duration.value,
        artUri: art.isEmpty ? null : Uri.file(art),
      ),
    );
  }

  void _state() {
    final playing = player.playing.value;
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek, MediaAction.seekForward, MediaAction.seekBackward},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: player.current.value == null ? AudioProcessingState.idle : AudioProcessingState.ready,
        playing: playing,
        updatePosition: player.position.value,
        speed: player.speed.value,
        repeatMode: switch (player.repeat.value) {
          RepeatKind.off => AudioServiceRepeatMode.none,
          RepeatKind.all => AudioServiceRepeatMode.all,
          RepeatKind.one => AudioServiceRepeatMode.one,
        },
        shuffleMode: player.shuffle.value ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
      ),
    );
  }

  @override
  Future<void> play() => player.play();
  @override
  Future<void> pause() => player.pause();
  @override
  Future<void> skipToNext() => player.next();
  @override
  Future<void> skipToPrevious() => player.previous();
  @override
  Future<void> seek(Duration position) => player.seek(position);
  @override
  Future<void> stop() async {
    await player.pause();
    await super.stop();
  }

  @override
  Future<void> onTaskRemoved() async {
    if (!player.playing.value) await stop();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode mode) async => player.setShuffle(mode != AudioServiceShuffleMode.none);
  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode mode) async => player.setRepeat(switch (mode) {
    AudioServiceRepeatMode.none => RepeatKind.off,
    AudioServiceRepeatMode.one => RepeatKind.one,
    _ => RepeatKind.all,
  });
}

class _Windows {
  static Future<void> connect(PlayerController player) async {
    await SMTCWindows.initialize();
    final smtc = SMTCWindows(
      config: const SMTCConfig(
        fastForwardEnabled: false,
        nextEnabled: true,
        pauseEnabled: true,
        playEnabled: true,
        rewindEnabled: false,
        prevEnabled: true,
        stopEnabled: true,
      ),
    );
    smtc.buttonPressStream.listen((b) {
      switch (b) {
        case PressedButton.play:
          unawaited(player.play());
        case PressedButton.pause || PressedButton.stop:
          unawaited(player.pause());
        case PressedButton.next:
          unawaited(player.next());
        case PressedButton.previous:
          unawaited(player.previous());
        default:
          break;
      }
    });
    void item() {
      final t = player.track;
      if (t == null) return;
      unawaited(smtc.updateMetadata(MusicMetadata(title: t.title, artist: t.displayArtist, album: t.album, albumArtist: t.albumArtist)));
    }

    void state() => unawaited(smtc.setPlaybackStatus(player.playing.value ? PlaybackStatus.playing : PlaybackStatus.paused));
    player.current.addListener(item);
    player.playing.addListener(state);
  }
}
