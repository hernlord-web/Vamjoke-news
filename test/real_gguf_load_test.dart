@Tags(['real-gguf'])
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/store.dart';

/// End-to-end proof with a *real* GGUF and a *real* llama.cpp runtime:
///
///   1. a picked model (the same cached copy the file picker hands over on
///      Android) is imported through [AppStore.importModel];
///   2. it appears in `store.models` and is selected;
///   3. the bundled engine loads it and reports it ready for offline chat.
///
/// Needs a real `libllama.so` and a tiny GGUF, so it is skipped unless
/// `VAMJOKE_LLAMA_LIB` and `VAMJOKE_GGUF` point at them. Run with:
///
///   VAMJOKE_LLAMA_LIB=/path/libllama.so VAMJOKE_GGUF=/path/tiny.gguf \
///     flutter test test/real_gguf_load_test.dart --tags real-gguf
class _Picker extends FilePicker {
  _Picker(this.path);
  final String path;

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
  }) async =>
      FilePickerResult([
        PlatformFile(
          name: path.split('/').last,
          path: path,
          size: File(path).lengthSync(),
        ),
      ]);
}

void main() {
  final lib = Platform.environment['VAMJOKE_LLAMA_LIB'];
  final gguf = Platform.environment['VAMJOKE_GGUF'];
  final available =
      lib != null &&
      gguf != null &&
      File(lib).existsSync() &&
      File(gguf).existsSync();

  testWidgets(
    'a real GGUF imports, appears in the app and loads in the runtime',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('vamjoke-real-'),
      ))!;
      // Mirror Android: the picker hands over a copy in its cache folder.
      final cached = File('${dir.path}/cache/file_picker/77/tiny.gguf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(File(gguf!).readAsBytesSync());
      final support = Directory('${dir.path}/support')..createSync();
      final store = AppStore(
        support: support,
        testFilePicker: _Picker(cached.path),
        testRuntimeLibrary: lib,
      );
      await tester.runAsync(store.init);
      addTearDown(() async {
        store.disposeResources();
        dir.deleteSync(recursive: true);
      });
      expect(store.models, isEmpty);

      await tester.runAsync(store.importModel);

      // 1. Visible in the app.
      expect(
        store.models.map((m) => m.name),
        contains('tiny.gguf'),
        reason: 'status was: ${store.status}',
      );
      final model = store.models.firstWhere((m) => m.name == 'tiny.gguf');
      expect(model.usable, isTrue);
      expect(model.info?.architecture, isNotNull);
      expect(store.activeModel, model.path);
      expect(store.status, isNot(contains('Import failed')));
      // 2. The picker cache copy is gone.
      expect(cached.existsSync(), isFalse);

      // 3. The runtime loaded it.
      expect(
        store.modelState,
        contains('Local GGUF'),
        reason: 'modelState was: ${store.modelState}; status: ${store.status}',
      );
      expect(store.status, contains('ready for offline chat'));

      // 4. The app actually *uses* it: one chat turn goes through the loaded
      // model and produces text (the tiny stories model's output is nonsense,
      // but it must be non-empty and must not be the "I could not answer" path).
      await tester.runAsync(() => store.sendChat('Hello there'));
      final reply = store.chat.lastWhere((m) => m['role'] == 'assistant');
      final text = reply['content'] ?? '';
      expect(text, isNotEmpty);
      expect(text, isNot(startsWith('I could not answer')));
      expect(store.generating, isFalse);
      // ignore: avoid_print
      print('REAL GGUF reply: ${text.replaceAll('\n', ' ')}');

      // 5. The app can unload it: state resets and the model can be loaded
      // again afterwards (the next question reloads transparently).
      await tester.runAsync(store.unloadModel);
      expect(store.modelState, 'No model loaded');
      expect(store.status, contains('unloaded'));
      await tester.runAsync(store.loadModel);
      expect(
        store.modelState,
        contains('Local GGUF'),
        reason: 'reload failed: ${store.status}',
      );

      // ignore: avoid_print
      print(
        'REAL GGUF OK: ${model.info?.summary} | state: ${store.modelState}',
      );
    },
    skip: !available,
  );
}
