import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart' as sqlite_open;

/// Makes `package:sqlite3` load the SQLite library that ships with the app.
///
/// `package:sqlite3` is only Dart FFI bindings: it expects `libsqlite3.so` to
/// be loadable by the system. Android has no public `libsqlite3.so`, so the
/// app ships SQLite 3.50.4 compiled from the official amalgamation:
///
/// * Android: `libsqlite3.so` is bundled into the APK's native library folder
///   (`lib/arm64-v8a/`) by `hook/build.dart`, the same protected place as
///   `libllama.so`. It is opened by plain name. Copying it to a writable app
///   folder and opening it from there does NOT work on Android 10+ (the
///   loader refuses libraries outside the APK), which silently broke the
///   database, feeds and saved settings.
/// * Windows: `sqlite3.dll` is a Flutter asset copied next to the database.
/// * Linux/macOS dev machines and tests use the system SQLite as-is.
class BundledSqlite {
  BundledSqlite._();

  static bool _installed = false;
  static String? lastError;

  /// Installs the override. Call once before the first `sqlite3.open`.
  ///
  /// [supportDir] is the writable app-private folder used on Windows for the
  /// copied DLL. Returns true when the bundled library is in use.
  static Future<bool> ensureLoaded(Directory supportDir) async {
    if (_installed) return lastError == null;
    _installed = true;
    if (!Platform.isAndroid && !Platform.isWindows) {
      // Linux/macOS dev machines and tests have a system SQLite.
      return false;
    }
    try {
      final DynamicLibrary lib;
      if (Platform.isAndroid) {
        // Resolved from the APK's lib/<abi>/ folder like libllama.so.
        lib = DynamicLibrary.open('libsqlite3.so');
      } else {
        final data = await rootBundle.load('assets/sqlite/sqlite3.dll');
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        final target = File(p.join(supportDir.path, 'native', 'sqlite3.dll'));
        await target.parent.create(recursive: true);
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
        lib = DynamicLibrary.open(target.path);
      }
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
