import 'dart:io';

import 'package:archive/archive.dart';
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

/// Bundles SQLite (libsqlite3.so) into the Android APK's native library
/// directory (`lib/arm64-v8a/`), exactly like llama_cpp_dart bundles
/// libllama.so.
///
/// Loading the library from the APK's protected `lib/` folder is the only
/// way that works on Android 10+: DynamicLibrary.open() refuses files in a
/// writable app folder such as the support directory, so copying the .so
/// there (as earlier releases did) left the app unable to open its database.
///
/// Windows gets sqlite3.dll from the Flutter assets instead; Linux/macOS
/// tests use the system library.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets ||
        input.config.code.targetOS != OS.android) {
      return;
    }
    final abi = switch (input.config.code.targetArchitecture) {
      Architecture.arm64 => 'arm64-v8a',
      Architecture.arm => 'armeabi-v7a',
      Architecture.x64 => 'x86_64',
      Architecture.ia32 => 'x86',
      _ => null,
    };
    if (abi == null) return;

    final aar = File.fromUri(
      input.packageRoot.resolve('native/sqlite/android-$abi.aar'),
    );
    if (!await aar.exists()) {
      throw StateError('SQLite Android archive not found at ${aar.path}.');
    }
    output.dependencies.add(aar.uri);

    final archive = ZipDecoder().decodeBytes(await aar.readAsBytes());
    final entry = archive
        .where((e) => e.isFile && e.name == 'jni/$abi/libsqlite3.so')
        .firstOrNull;
    if (entry == null) {
      throw StateError('The SQLite archive has no jni/$abi/libsqlite3.so.');
    }
    final bytes = entry.readBytes();
    if (bytes == null) {
      throw StateError('Could not read libsqlite3.so from the archive.');
    }
    final out = File.fromUri(
      input.outputDirectoryShared.resolve('$abi/libsqlite3.so'),
    );
    await out.create(recursive: true);
    await out.writeAsBytes(bytes, flush: true);
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'libsqlite3.so',
        linkMode: DynamicLoadingBundled(),
        file: out.uri,
      ),
    );
  });
}
