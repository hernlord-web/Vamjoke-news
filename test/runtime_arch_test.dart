import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/gguf.dart';
import 'package:vamjoke_news/runtime_arch.dart';

void main() {
  group('runtime architecture discovery', () {
    test('falls back to a usable list when no runtime library is present', () {
      final arch = RuntimeArchitectures.instance;
      expect(arch.names, isNotEmpty);
      expect(arch.names, contains('llama'));
      expect(arch.names, contains('qwen3'));
    });

    test('the shipped runtime library lists the architectures it can load', () {
      final lib = File('windows/runtime/llama.dll');
      // The Windows runtime is not present in every checkout (e.g. the
      // Android-only CI job), so skip when it is absent.
      if (!lib.existsSync()) {
        markTestSkipped('windows/runtime/llama.dll not present');
        return;
      }
      final found = RuntimeArchitectures.scanLibraryForTesting(lib);
      expect(found, isNotEmpty);
      // The two families that were wrongly rejected before.
      expect(found, contains('qwen35'));
      expect(found, contains('gemma4'));
      expect(found, contains('qwen3'));
      expect(found, contains('gemma3'));
      expect(found, contains('llama'));
    });
  });

  group('split gguf detection', () {
    test('recognises llama.cpp shard names', () {
      const shard = '/models/qwen-00001-of-00003.gguf';
      expect(splitGgufPrefix(shard), '/models/qwen');
      expect(splitGgufShardIndex(shard), 1);
      expect(splitGgufShardCount(shard), 3);
    });

    test('leaves ordinary model files alone', () {
      const single = '/models/qwen3-0.8b-q4_k_m.gguf';
      expect(splitGgufPrefix(single), isNull);
      expect(splitGgufShardIndex(single), isNull);
    });
  });
}
