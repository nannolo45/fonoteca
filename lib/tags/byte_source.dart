import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Random access to a file, wherever it lives. Tag parsing only needs small
/// windows of a file, which is what makes scanning a NAS over Wi-Fi quick.
abstract class ByteSource {
  int get length;

  /// Reads up to [count] bytes at [offset]; short only at the end of the file.
  FutureOr<Uint8List> read(int offset, int count);
}

class MemorySource implements ByteSource {
  MemorySource(this.bytes);
  final Uint8List bytes;

  @override
  int get length => bytes.length;

  @override
  Uint8List read(int offset, int count) {
    if (offset >= bytes.length || count <= 0) return Uint8List(0);
    final end = offset + count > bytes.length ? bytes.length : offset + count;
    return Uint8List.sublistView(bytes, offset, end);
  }
}

/// Synchronous local file access. Only use it off the UI isolate.
class LocalFileSource implements ByteSource {
  LocalFileSource(String path) : _file = File(path).openSync() {
    length = _file.lengthSync();
  }

  final RandomAccessFile _file;

  @override
  late final int length;

  @override
  Uint8List read(int offset, int count) {
    if (offset >= length || count <= 0) return Uint8List(0);
    _file.setPositionSync(offset);
    return _file.readSync(count);
  }

  void close() => _file.closeSync();
}

typedef RangeReader = Future<Uint8List> Function(int offset, int count);

class RangeSource implements ByteSource {
  RangeSource(this.length, this._read);

  @override
  final int length;
  final RangeReader _read;

  @override
  Future<Uint8List> read(int offset, int count) async {
    if (offset >= length || count <= 0) return Uint8List(0);
    final wanted = offset + count > length ? length - offset : count;
    return _read(offset, wanted);
  }
}

/// Keeps the most recent windows of [inner] so that the many tiny reads of a
/// parser become one or two real ones.
class BufferedSource implements ByteSource {
  BufferedSource(this.inner, {this.window = 64 * 1024});

  final ByteSource inner;
  final int window;
  final List<(int, Uint8List)> _windows = [];

  @override
  int get length => inner.length;

  @override
  FutureOr<Uint8List> read(int offset, int count) {
    if (offset < 0) throw const FormatException('Negative offset');
    if (offset >= length || count <= 0) return Uint8List(0);
    if (offset + count > length) count = length - offset;
    for (final (start, data) in _windows) {
      if (offset >= start && offset + count <= start + data.length) {
        return Uint8List.sublistView(data, offset - start, offset - start + count);
      }
    }
    if (count > window) return inner.read(offset, count);
    final loaded = inner.read(offset, window);
    if (loaded is Uint8List) return _store(offset, count, loaded);
    return loaded.then((data) => _store(offset, count, data));
  }

  Uint8List _store(int offset, int count, Uint8List data) {
    if (_windows.length >= 4) _windows.removeAt(0);
    _windows.add((offset, data));
    return Uint8List.sublistView(data, 0, count > data.length ? data.length : count);
  }
}
