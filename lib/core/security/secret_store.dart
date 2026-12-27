import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Stores optional API credentials outside ordinary preferences.
///
/// On Android and Windows the OS keystore is used. Tests and Linux dev
/// machines keep credentials in memory only. Keys are never written to logs or
/// to `settings.sqlite`.
class SecretStore {
  SecretStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final Map<String, String> _memory = {};

  static String _key(String name) => 'vamjoke.apiKey.$name';

  bool get _useKeystore => Platform.isAndroid || Platform.isWindows;

  Future<String> read(String name) async {
    if (!_useKeystore) return _memory[name] ?? '';
    try {
      return await _storage.read(key: _key(name)) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> write(String name, String value) async {
    if (!_useKeystore) {
      _memory[name] = value;
      return;
    }
    try {
      if (value.isEmpty) {
        await _storage.delete(key: _key(name));
      } else {
        await _storage.write(key: _key(name), value: value);
      }
    } catch (_) {
      // Keystore unavailable: keep the value for this session only.
      _memory[name] = value;
    }
  }

  /// Removes every credential managed by the app.
  Future<void> clearAll() async {
    _memory.clear();
    if (!_useKeystore) return;
    try {
      for (final name in const ['online', 'search']) {
        await _storage.delete(key: _key(name));
      }
    } catch (_) {}
  }

  /// Masks a credential for display in diagnostics.
  static String mask(String value) {
    if (value.isEmpty) return 'not set';
    if (value.length <= 6) return '••••';
    return '${value.substring(0, 3)}…${value.substring(value.length - 2)}';
  }
}
