import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/store.dart';

import 'gguf_test.dart' show buildGguf;

/// Mimics the Android file picker: it hands back a path to a *copy* of the
/// picked file in the app cache (`cacheDir/file_picker/<ts>/<name>`), never
/// the user's real file.
class _FakePicker extends FilePicker {
  _FakePicker(this.paths);
  final List<String> paths;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    return FilePickerResult([
      for (final path in paths)
        PlatformFile(
          name: path.split('/').last,
          path: path,
          size: File(path).existsSync() ? File(path).lengthSync() : 0,
        ),
    ]);
  }
}

void main() {
  testWidgets('importModel copies a picked GGUF into private storage', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('vamjoke-import-'),
    ))!;
    // Simulate the picker's cache copy on Android.
    final cacheCopy = File('${dir.path}/cache/file_picker/123/model.gguf')
      ..createSync(recursive: true)
      ..writeAsBytesSync(buildGguf());
    final support = Directory('${dir.path}/support')..createSync();
    final store = AppStore(
      support: support,
      testFilePicker: _FakePicker([cacheCopy.path]),
    );
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });
    expect(store.models, isEmpty);

    await tester.runAsync(store.importModel);

    // The picked model must be visible in the app and selected.
    expect(
      store.models.map((m) => m.name),
      contains('model.gguf'),
      reason: 'status was: ${store.status}',
    );
    expect(store.activeModel, endsWith('model.gguf'));
    expect(File('${support.path}/models/model.gguf').existsSync(), isTrue);
    expect(store.status, isNot(contains('Import failed')));
    // The picker's cache copy is removed so the system cache does not grow.
    expect(cacheCopy.existsSync(), isFalse);
  });

  testWidgets('importModel works even when the models folder is missing', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('vamjoke-import2-'),
    ))!;
    final cacheCopy = File('${dir.path}/cache/model.gguf')
      ..createSync(recursive: true)
      ..writeAsBytesSync(buildGguf());
    final support = Directory('${dir.path}/support')..createSync();
    final store = AppStore(
      support: support,
      testFilePicker: _FakePicker([cacheCopy.path]),
    );
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });
    // Remove the models folder to mimic a device where the initial scan has
    // not created it (or it was cleared by the OS).
    Directory('${support.path}/models').deleteSync(recursive: true);

    await tester.runAsync(store.importModel);

    expect(
      store.models.map((m) => m.name),
      contains('model.gguf'),
      reason: 'status was: ${store.status}',
    );
    expect(store.status, isNot(contains('Import failed')));
  });

  testWidgets('every picked shard is imported and the first shard is used', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('vamjoke-shards-'),
    ))!;
    final cache = Directory('${dir.path}/cache/file_picker/999')
      ..createSync(recursive: true);
    final a = File('${cache.path}/big-00001-of-00002.gguf')
      ..writeAsBytesSync(buildGguf(arch: 'qwen2'));
    final b = File('${cache.path}/big-00002-of-00002.gguf')
      ..writeAsBytesSync(buildGguf(arch: 'qwen2'));
    final support = Directory('${dir.path}/support')..createSync();
    final store = AppStore(
      support: support,
      testFilePicker: _FakePicker([a.path, b.path]),
    );
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });

    await tester.runAsync(store.importModel);

    final names = store.models.map((m) => m.name).toList();
    expect(
      names,
      containsAll(['big-00001-of-00002.gguf', 'big-00002-of-00002.gguf']),
      reason: 'status was: ${store.status}',
    );
    expect(store.activeModel, endsWith('big-00001-of-00002.gguf'));
    expect(a.existsSync(), isFalse, reason: 'picker cache copy cleaned');
    expect(b.existsSync(), isFalse, reason: 'picker cache copy cleaned');
  });

  testWidgets('a picker copy that vanished gives a clear, retryable error', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('vamjoke-gone-'),
    ))!;
    final support = Directory('${dir.path}/support')..createSync();
    final store = AppStore(
      support: support,
      testFilePicker: _FakePicker([
        '${dir.path}/cache/file_picker/1/gone.gguf',
      ]),
    );
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });

    await tester.runAsync(store.importModel);

    expect(store.models, isEmpty);
    expect(store.status, contains('no longer there'));
    expect(store.status, isNot(contains('could not be opened')));
  });
}
