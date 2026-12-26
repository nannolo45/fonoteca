import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// NAS passwords, kept in the system's own password store.
class PasswordStore {
  const PasswordStore();
  static const _store = FlutterSecureStorage();

  /// Without a keyring service the Linux plugin takes the whole app down
  /// instead of reporting an error, so look before calling it.
  static final Future<bool> _available = () async {
    if (!Platform.isLinux) return true;
    final bus = DBusClient.session();
    try {
      const name = 'org.freedesktop.secrets';
      return await bus.nameHasOwner(name) || (await bus.listActivatableNames()).contains(name);
    } on Object {
      return false;
    } finally {
      await bus.close();
    }
  }();

  Future<String?> read(int source) async {
    if (!await _available) return null;
    try {
      return await _store.read(key: 'source_$source');
    } on Object {
      return null;
    }
  }

  /// False when the password could not be stored.
  Future<bool> write(int source, String password) async {
    if (!await _available) return false;
    try {
      await _store.write(key: 'source_$source', value: password);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> delete(int source) async {
    if (!await _available) return;
    try {
      await _store.delete(key: 'source_$source');
    } on Object {
      // Nothing was stored.
    }
  }
}
