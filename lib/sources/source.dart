import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import '../library/models.dart';
import 'shared_folder.dart';

class RemoteEntry {
  const RemoteEntry(this.path, this.isDirectory, this.size, this.modified);
  final String path;
  final bool isDirectory;
  final int size;

  /// Seconds since the epoch.
  final int modified;
  String get name => path.substring(path.lastIndexOf('/') + 1);
}

/// Everything needed to reach a NAS, sendable to another isolate.
class RemoteLogin {
  RemoteLogin(this.source, this.password) : isolate = RootIsolateToken.instance;
  final SourceInfo source;
  final String password;

  /// Lets a background isolate talk to Android.
  final RootIsolateToken? isolate;
}

/// Something went wrong that is already worded for the user.
class SourceProblem implements Exception {
  const SourceProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A share on the network, read by range so nothing has to be downloaded to be
/// catalogued or played.
abstract class RemoteStore {
  static Future<RemoteStore> open(RemoteLogin login) => switch (login.source.kind) {
    SourceKind.smb => SmbStore.connect(login),
    SourceKind.webdav => WebDavStore.connect(login),
    SourceKind.shared => SharedFolderStore.connect(login),
    SourceKind.local => throw ArgumentError('Local sources need no connection'),
  };

  Future<List<RemoteEntry>> list(String directory);
  Future<int> size(String path);
  Future<Uint8List> read(String path, int offset, int length);

  /// Replaces [path] in one step: a broken connection leaves the old file.
  Future<void> replace(String path, Stream<Uint8List> data, int length);
  Future<void> close();
}

String friendlyNetworkError(Object e) {
  if (e is Smb2Exception) {
    return switch (e.type) {
      Smb2ErrorType.auth || Smb2ErrorType.accessDenied =>
        'The NAS refused the user name or password, or this user may not open the share.',
      Smb2ErrorType.notFound => 'That share or folder does not exist on the NAS.',
      Smb2ErrorType.diskFull => 'The NAS is out of space.',
      Smb2ErrorType.inUse => 'The file is in use by another program.',
      _ => 'Could not reach the NAS. Check the address, and that this device is on the same network or connected through your VPN.',
    };
  }
  if (e is HttpException) return e.message;
  if (e is SocketException || e is TimeoutException || e is http.ClientException) {
    return 'Could not reach the server. Check the address, your network and, if you use one, your VPN.';
  }
  if (e is HandshakeException) return 'The server\'s security certificate is not trusted by this device.';
  return '$e';
}

class SmbStore implements RemoteStore {
  SmbStore._(this._pool);
  final Smb2Pool _pool;

  static Future<SmbStore> connect(RemoteLogin login) async {
    final s = login.source;
    return SmbStore._(
      await Smb2Pool.connect(
        host: s.host,
        share: s.share,
        user: s.user.isEmpty ? null : s.user,
        password: login.password.isEmpty ? null : login.password,
        // Reading many small pieces is slow from afar, such as over a VPN.
        workers: 4,
        timeout: const Duration(seconds: 20),
        connectTimeout: const Duration(seconds: 8),
      ),
    );
  }

  static Future<List<String>> shares(String host, String user, String password) async {
    final list = await Smb2Pool.listSharesOn(
      host: host,
      user: user.isEmpty ? null : user,
      password: password.isEmpty ? null : password,
      timeout: const Duration(seconds: 8),
    );
    return [
      for (final s in list)
        if (s.isDisk && !s.isHidden) s.name,
    ];
  }

  @override
  Future<List<RemoteEntry>> list(String directory) async => [
    for (final e in await _pool.listDirectory(directory))
      if (e.name != '.' && e.name != '..')
        RemoteEntry(
          directory.isEmpty ? e.name : '$directory/${e.name}',
          e.isDirectory,
          e.size,
          e.stat.modified.millisecondsSinceEpoch ~/ 1000,
        ),
  ];

  @override
  Future<int> size(String path) => _pool.fileSize(path);

  @override
  Future<Uint8List> read(String path, int offset, int length) =>
      _pool.readFileRange(path, offset: offset, length: length);

  @override
  Future<void> replace(String path, Stream<Uint8List> data, int length) async {
    final part = '$path.fonoteca-tmp';
    try {
      final written = await _pool.streamWrite(part, data);
      if (written != length) throw const FileSystemException('The upload was cut short');
      await _pool.rename(part, path, overwrite: true);
    } on Object {
      try {
        await _pool.deleteFile(part);
      } on Object {
        // Nothing was written, or the connection is gone.
      }
      rethrow;
    }
  }

  @override
  Future<void> close() => _pool.disconnect();
}

/// The address belongs to something else, usually the NAS's own web page.
class NotWebDav extends SourceProblem {
  const NotWebDav() : super('This address leads to a web page, not to WebDAV. The NAS may offer WebDAV on another port, such as 5005 or 5006, or not at all.');
}

class WebDavStore implements RemoteStore {
  WebDavStore._(this._client, this._base, this._headers);
  final http.Client _client;
  Uri _base;
  final Map<String, String> _headers;

  static Future<WebDavStore> connect(RemoteLogin login) async {
    final s = login.source;
    var url = s.host.contains('://') ? s.host : 'https://${s.host}';
    if (!url.endsWith('/')) url = '$url/';
    final store = WebDavStore._(
      IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 8)),
      Uri.parse(url),
      {
        if (s.user.isNotEmpty) 'authorization': 'Basic ${base64.encode(utf8.encode('${s.user}:${login.password}'))}',
      },
    );
    return store;
  }

  Uri _uri(String path, {bool directory = false}) {
    final encoded = path.split('/').where((p) => p.isNotEmpty).map(Uri.encodeComponent).join('/');
    return _base.replace(path: '${_base.path}$encoded${directory && encoded.isNotEmpty ? '/' : ''}');
  }

  /// Sends a request, following redirects by hand: the HTTP client follows them
  /// only for plain downloads, and would take the password along to any host.
  Future<http.StreamedResponse> _send(http.BaseRequest Function(Uri) build, Uri uri) async {
    var at = uri;
    for (var hop = 0; hop < 5; hop++) {
      final request = build(at)
        ..followRedirects = false
        ..headers.addAll(_headers);
      final response = await _client.send(request).timeout(const Duration(seconds: 30));
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        // The whole server moved, say from http to https: go there directly.
        if (hop > 0 && response.statusCode < 300 && at.path == uri.path) {
          _base = _base.replace(scheme: at.scheme, port: at.port);
        }
        if (hop > 0 && response.statusCode >= 400 && response.statusCode != 401 && response.statusCode != 403) {
          await response.stream.drain<void>();
          throw const NotWebDav();
        }
        return response;
      }
      await response.stream.drain<void>();
      final to = Uri.tryParse(response.headers['location'] ?? '');
      if (to == null) throw const NotWebDav();
      final next = at.resolveUri(to);
      if (next.host != at.host || !next.isScheme('http') && !next.isScheme('https') || at.isScheme('https') && !next.isScheme('https')) {
        throw const NotWebDav();
      }
      at = next;
    }
    throw const NotWebDav();
  }

  Never _fail(int status) => throw HttpException(switch (status) {
    401 || 403 => 'The server refused the user name or password.',
    404 => 'That folder or file does not exist on the server.',
    405 => 'The server does not allow this.',
    507 => 'The server is out of space.',
    _ => 'The server answered with error $status.',
  });

  Future<List<RemoteEntry>> _propfind(String path, int depth, {bool directory = false}) async {
    final uri = _uri(path, directory: directory);
    final response = await http.Response.fromStream(
      await _send(
        (uri) => http.Request('PROPFIND', uri)
          ..headers.addAll({'depth': '$depth', 'content-type': 'application/xml'})
          ..body =
              '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop>'
              '<d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>',
        uri,
      ),
    );
    // A plain web server answers with a page, or knows no such request.
    if (const {200, 400, 405, 501}.contains(response.statusCode)) throw const NotWebDav();
    if (response.statusCode != 207) _fail(response.statusCode);
    final doc = XmlDocument.parse(utf8.decode(response.bodyBytes, allowMalformed: true));
    final basePath = Uri.decodeComponent(_base.path);
    final out = <RemoteEntry>[];
    for (final r in doc.findAllElements('response', namespaceUri: 'DAV:')) {
      final href = r.findElements('href', namespaceUri: 'DAV:').first.innerText.trim();
      var p = Uri.decodeComponent(Uri.parse(href).path);
      if (p.startsWith(basePath)) p = p.substring(basePath.length);
      p = p.split('/').where((e) => e.isNotEmpty).join('/');
      final dir = r.findAllElements('collection', namespaceUri: 'DAV:').isNotEmpty;
      final size = r.findAllElements('getcontentlength', namespaceUri: 'DAV:').firstOrNull?.innerText;
      final date = r.findAllElements('getlastmodified', namespaceUri: 'DAV:').firstOrNull?.innerText;
      var modified = 0;
      if (date != null && date.isNotEmpty) {
        try {
          modified = HttpDate.parse(date).millisecondsSinceEpoch ~/ 1000;
        } on Object {
          // Some servers send local formats; size still detects most changes.
        }
      }
      out.add(RemoteEntry(p, dir, int.tryParse(size ?? '') ?? 0, modified));
    }
    return out;
  }

  @override
  Future<List<RemoteEntry>> list(String directory) async {
    final self = directory.split('/').where((e) => e.isNotEmpty).join('/');
    return (await _propfind(directory, 1, directory: true)).where((e) => e.path != self).toList();
  }

  @override
  Future<int> size(String path) async => (await _propfind(path, 0)).first.size;

  @override
  Future<Uint8List> read(String path, int offset, int length) async {
    final response = await _send(
      (uri) => http.Request('GET', uri)..headers['range'] = 'bytes=$offset-${offset + length - 1}',
      _uri(path),
    );
    if (response.statusCode != 206 && response.statusCode != 200) {
      await response.stream.drain<void>();
      _fail(response.statusCode);
    }
    // A server that ignores ranges sends the file from the start.
    var skip = response.statusCode == 200 ? offset : 0;
    final out = BytesBuilder(copy: false);
    await for (var chunk in response.stream.timeout(const Duration(seconds: 30))) {
      if (skip > 0) {
        if (chunk.length <= skip) {
          skip -= chunk.length;
          continue;
        }
        chunk = chunk.sublist(skip);
        skip = 0;
      }
      out.add(chunk);
      if (out.length >= length) break;
    }
    final bytes = out.takeBytes();
    return bytes.length > length ? Uint8List.sublistView(bytes, 0, length) : bytes;
  }

  @override
  Future<void> replace(String path, Stream<Uint8List> data, int length) async {
    final part = '$path.fonoteca-tmp';
    final put = http.StreamedRequest('PUT', _uri(part))
      ..headers.addAll(_headers)
      ..contentLength = length;
    final sent = _client.send(put);
    await put.sink.addStream(data);
    await put.sink.close();
    final response = await sent;
    await response.stream.drain<void>();
    if (response.statusCode >= 300) _fail(response.statusCode);
    final move = http.Request('MOVE', _uri(part))
      ..headers.addAll({..._headers, 'destination': '${_uri(path)}', 'overwrite': 'T'});
    final moved = await _client.send(move);
    await moved.stream.drain<void>();
    if (moved.statusCode >= 300) {
      await (await _client.send(http.Request('DELETE', _uri(part))..headers.addAll(_headers))).stream.drain<void>();
      _fail(moved.statusCode);
    }
  }

  @override
  Future<void> close() async => _client.close();
}
