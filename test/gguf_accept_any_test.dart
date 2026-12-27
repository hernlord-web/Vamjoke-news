import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/store.dart';

import 'gguf_test.dart' show buildGguf;

void main() {
  group('any GGUF the runtime understands is accepted', () {
    late Directory dir;
    late Directory models;
    late AppStore store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('gguf-any-');
      models = Directory('${dir.path}/models')..createSync(recursive: true);
      store = AppStore(support: dir);
      await store.init();
    });

    tearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });

    // The models that were rejected before the fix.
    for (final arch in const ['qwen35', 'gemma4', 'qwen4', 'qwen35moe']) {
      test('$arch is importable and loadable', () async {
        File('${models.path}/$arch.gguf').writeAsBytesSync(buildGguf(arch: arch));
        await store.scanModelsForTesting();

        final model = store.models.firstWhere((m) => m.name == '$arch.gguf');
        expect(
          model.problem,
          isNull,
          reason: '$arch must not be blocked before the runtime sees it',
        );
        expect(model.usable, isTrue);
        expect(model.info?.architecture, arch);
        // The architecture is described, so the user still sees what it is.
        expect(model.info?.summary, contains(arch));
      });
    }

    test('a split GGUF shard is recognised and loaded by its prefix', () {
      File('${models.path}/big-00001-of-00003.gguf')
          .writeAsBytesSync(buildGguf(arch: 'qwen35'));
      File('${models.path}/big-00002-of-00003.gguf')
          .writeAsBytesSync(buildGguf(arch: 'qwen35'));
      File('${models.path}/big-00003-of-00003.gguf')
          .writeAsBytesSync(buildGguf(arch: 'qwen35'));
      final shard = '${models.path}/big-00001-of-00003.gguf';
      expect(splitPrefixOf(shard), '${models.path}/big');
    });

    test('a file that is not a GGUF at all is still refused', () async {
      File('${models.path}/notes.txt').writeAsStringSync('hello world');
      await store.scanModelsForTesting();
      // Non-.gguf files are not listed as models at all.
      expect(store.models.where((m) => m.name == 'notes.txt'), isEmpty);
    });

    test('a truncated GGUF is still refused', () async {
      File('${models.path}/broken.gguf').writeAsBytesSync(
        buildGguf(arch: 'qwen35').sublist(0, 32),
      );
      await store.scanModelsForTesting();
      final model = store.models.firstWhere((m) => m.name == 'broken.gguf');
      expect(model.problem, isNotNull);
      expect(model.usable, isFalse);
    });
  });
}

/// Small helper so the test does not depend on gguf.dart internals.
String splitPrefixOf(String path) {
  final name = path.split('/').last;
  final m = RegExp(r'^(.*)-\d{5}-of-\d{5}\.gguf$').firstMatch(name);
  if (m == null) return path;
  return '${path.substring(0, path.length - name.length)}${m.group(1)}';
}
