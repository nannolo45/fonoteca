import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../library/models.dart';
import 'source.dart';

/// Hands NAS files to the audio engine as if they were local web files. Only
/// this device can connect, and only with the random token in the address.
class StreamServer {
  StreamServer(this._login);

  final RemoteLogin? Function(int sourceId) _login;
  final Map<int, Future<RemoteStore>> _stores = {};
  final Map<int, Track> _served = {};
  final String _token = List.generate(24, (_) => Random.secure().nextInt(36).toRadixString(36)).join();
  Future<HttpServer>? _server;

  static const _chunk = 256 * 1024;

  /// Starts the server if needed and returns the address of [track].
  Future<String> urlFor(Track track) async {
    final server = await (_server ??= _start());
    _served[track.id] = track;
    return 'http://127.0.0.1:${server.port}/$_token/${track.id}/${Uri.encodeComponent(track.fileName)}';
  }

  Future<HttpServer> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) => unawaited(_handle(r)));
    return server;
  }

  Future<RemoteStore> storeFor(int sourceId) {
    final login = _login(sourceId);
    if (login == null) return Future.error(StateError('Unknown source'));
    return _stores[sourceId] ??= RemoteStore.open(login)
      ..catchError((Object e) {
        unawaited(_stores.remove(sourceId));
        throw e;
      }).ignore();
  }

  /// Drops the connection, for example after the password changed.
  Future<void> reset(int sourceId) async {
    try {
      await (await _stores.remove(sourceId))?.close();
    } on Object {
      // It never connected.
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final parts = request.uri.pathSegments;
      final track = parts.length == 3 && parts[0] == _token ? _served[int.tryParse(parts[1])] : null;
      if (track == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final total = track.size;
      var start = 0;
      var end = total - 1;
      final range = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(request.headers.value('range') ?? '');
      if (range != null) {
        if (range[1]!.isEmpty) {
          start = max(0, total - (int.tryParse(range[2]!) ?? 0));
        } else {
          start = int.parse(range[1]!);
          if (range[2]!.isNotEmpty) end = min(end, int.parse(range[2]!));
        }
      }
      if (start > end) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set('content-range', 'bytes */$total');
        await response.close();
        return;
      }
      response
        ..statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent
        ..bufferOutput = false
        ..contentLength = end - start + 1
        ..headers.set('accept-ranges', 'bytes')
        ..headers.set('content-type', 'application/octet-stream');
      if (range != null) response.headers.set('content-range', 'bytes $start-$end/$total');
      if (request.method == 'HEAD') {
        await response.close();
        return;
      }
      await response.addStream(_read(track, start, end + 1));
      await response.close();
    } on Object {
      // The player hung up after a seek or skip, or the NAS went away.
      try {
        await response.close();
      } on Object {
        // Already closed.
      }
    }
  }

  Stream<List<int>> _read(Track track, int start, int end) async* {
    var at = start;
    // Small first reads: playback starts sooner.
    var size = 64 * 1024;
    Future<List<int>>? ahead;
    var retried = false;
    while (at < end) {
      final want = min(size, end - at);
      final List<int> bytes;
      try {
        bytes = await (ahead ?? _fetch(track, at, want));
      } on Object {
        ahead = null;
        if (retried) rethrow;
        // Wi-Fi roamed or the NAS woke from sleep: reconnect once.
        retried = true;
        await reset(track.sourceId);
        continue;
      }
      if (bytes.isEmpty) return;
      retried = false;
      at += bytes.length;
      size = _chunk;
      ahead = at < end ? (_fetch(track, at, min(size, end - at))..ignore()) : null;
      yield bytes;
    }
  }

  Future<List<int>> _fetch(Track track, int offset, int length) async =>
      (await storeFor(track.sourceId)).read(track.path, offset, length);

  Future<void> close() async {
    await (await _server)?.close(force: true);
    for (final id in _stores.keys.toList()) {
      await reset(id);
    }
  }
}
