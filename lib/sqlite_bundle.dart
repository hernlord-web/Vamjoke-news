import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart' as sqlite_open;

/// Makes `package:sqlite3` load the SQLite library that ships with the app.
///
/// `package:sqlite3` is only Dart FFI bindings: it expects `libsqlite3.so` to
/// be loadable by the system. Android has no public `libsqlite3.so` and the
/// app does not bundle one through Gradle, so opening the database on a phone
/// failed with "Failed to load dynamic library .../lib/libsqtile3.so". Windows
/// has no `sqlite3.dll` either.
///
/// We ship SQLite 3.50.4 compiled from the official amalgamation as Flutter
/// assets (`assets/sqlite/libsqlite3.so` for Android arm64, `sqlite3.dll` for
/// Windows). Android cannot `dlopen` a file inside the APK, so the library is
/// copied once into the app's private support folder and loaded from there.
/// On a development machine (Linux tests) the system library is used as-is.
class BundledSqlite {
  BundledSqlite._();

  static bool _installed = false;
  static String? lastError;

  /// Installs the override. Call once before the first `sqlite3.open`.
  ///
  /// [supportDir] is the writable app-private folder (the database lives
  /// there too). Returns true when the bundled library is in use.
  static Future<bool> ensureLoaded(Directory supportDir) async {
    if (_installed) return lastError == null;
    _installed = true;
    if (!Platform.isAndroid && !Platform.isWindows) {
      // Linux/macOS dev machines and tests have a system SQLite.
      return false;
    }
    try {
      final asset = Platform.isAndroid
          ? 'assets/sqlite/libsqlite3.so'
          : 'assets/sqlite/sqlite3.dll';
      final fileName = Platform.isAndroid ? 'libsqlite3.so' : 'sqlite3.dll';
      final data = await rootBundle.load(asset);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final target = File(p.join(supportDir.path, 'native', fileName));
      await target.parent.create(recursive: true);
      // Rewrite only when the file is missing or a different build was
      // shipped in an app update (compare sizes first, then bytes).
      var write = true;
      if (await target.exists()) {
        if (await target.length() == bytes.length) {
          final current = await target.readAsBytes();
          var same = true;
          for (var i = 0; i < bytes.length; i++) {
            if (current[i] != bytes[i]) {
              same = false;
              break;
            }
          }
          write = !same;
        }
      }
      if (write) await target.writeAsBytes(bytes, flush: true);
      final lib = DynamicLibrary.open(target.path);
      // Verify it really is SQLite before trusting it.
      lib.lookup<NativeFunction<Pointer<Void> Function()>>('sqlite3_libversion');
      sqlite_open.open.overrideForAll(() => lib);
      lastError = null;
      return true;
    } catch (e) {
      lastError = '$e';
      return false;
    }
  }
}
