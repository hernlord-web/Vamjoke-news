import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/store.dart';

/// Builds a minimal GGUF v3 header with the metadata keys llama.cpp needs to
/// pick a model graph.
Uint8List buildGguf({
  String magic = 'GGUF',
  int version = 3,
  String arch = 'qwen2',
  String? name = 'tiny-test',
  int contextLength = 32768,
  int blocks = 24,
  int embedding = 896,
  int fileType = 15,
  int tensors = 290,
}) {
  final b = BytesBuilder();
  void u32(int v) {
    final d = ByteData(4)..setUint32(0, v, Endian.little);
    b.add(d.buffer.asUint8List());
  }

  void u64(int v) {
    final d = ByteData(8)..setUint64(0, v, Endian.little);
    b.add(d.buffer.asUint8List());
  }

  void str(String s) {
    final bytes = Uint8List.fromList(s.codeUnits);
    u64(bytes.length);
    b.add(bytes);
  }

  b.add(magic.codeUnits);
  u32(version);
  u64(tensors);
  // metadata entries: arch, name, ctx, blocks, embd, file_type
  u64(6);
  str('general.architecture');
  u32(8);
  str(arch);
  str('general.name');
  u32(8);
  str(name ?? '');
  str('$arch.context_length');
  u32(4);
  u32(contextLength);
  str('$arch.block_count');
  u32(4);
  u32(blocks);
  str('$arch.embedding_length');
  u32(4);
  u32(embedding);
  str('general.file_type');
  u32(4);
  u32(fileType);
  // Pad so the file clears the "too small to be a model" threshold.
  b.add(Uint8List(2048));
  return b.takeBytes();
}

void main() {
  test('parses a GGUF header into a readable summary', () {
    final info = GgufHeader.parse(buildGguf())!;
    expect(info.isGguf, isTrue);
    expect(info.version, 3);
    expect(info.architecture, 'qwen2');
    expect(info.contextLength, 32768);
    expect(info.blockCount, 24);
    expect(info.embeddingLength, 896);
    expect(info.fileType, 15);
    expect(info.summary, contains('qwen2'));
    expect(info.summary, contains('IQ2_XS'));
    expect(info.summary, contains('32k ctx'));
    expect(GgufHeader.parametersName(24, 896), '231M');
  });

  test('rejects non-GGUF and truncated files', () async {
    expect(GgufHeader.parse(Uint8List.fromList('hello world'.codeUnits)), isNull);
    final dir = await Directory.systemTemp.createTemp('gguf-test-');
    addTearDown(() => dir.delete(recursive: true));
    final tiny = File('${dir.path}/tiny.gguf')..writeAsBytesSync('GGUF'.codeUnits);
    expect(await GgufHeader.read(tiny.path), isNull);
    final junk = File('${dir.path}/junk.gguf')
      ..writeAsStringSync('this is definitely not a model file');
    final parsed = await GgufHeader.read(junk.path);
    expect(parsed?.isGguf, isFalse);
  });

  test('decodes arrays without losing the metadata that follows', () {
    final b = BytesBuilder();
    void u32(int v) {
      final d = ByteData(4)..setUint32(0, v, Endian.little);
      b.add(d.buffer.asUint8List());
    }

    void u64(int v) {
      final d = ByteData(8)..setUint64(0, v, Endian.little);
      b.add(d.buffer.asUint8List());
    }
    void str(String s) {
      final bytes = Uint8List.fromList(s.codeUnits);
      u64(bytes.length);
      b.add(bytes);
    }

    b.add('GGUF'.codeUnits);
    u32(3);
    u64(1);
    u64(3);
    str('tokenizer.ggml.tokens');
    u32(9); // ARRAY
    u32(8); // of STRING
    u64(2);
    str('a');
    str('bb');
    str('general.architecture');
    u32(8);
    str('llama');
    str('llama.block_count');
    u32(4);
    u32(32);
    b.add(Uint8List(2048));
    final info = GgufHeader.parse(b.takeBytes())!;
    expect(info.architecture, 'llama');
    expect(info.blockCount, 32);
  });

  test('store flags unusable GGUF files and describes usable ones', () async {
    final dir = await Directory.systemTemp.createTemp('gguf-store-');
    addTearDown(() => dir.delete(recursive: true));
    final models = Directory('${dir.path}/models')..createSync(recursive: true);
    File('${models.path}/good.gguf').writeAsBytesSync(buildGguf());
    File('${models.path}/tiny.gguf').writeAsStringSync('GGUF');
    File('${models.path}/wrong.gguf').writeAsBytesSync(buildGguf(arch: 'madeuparch'));
    File('${models.path}/future.gguf').writeAsBytesSync(buildGguf(version: 9));
    File('${models.path}/partial.gguf.part').writeAsBytesSync(buildGguf());
    final store = AppStore(support: dir);
    await store.init();
    addTearDown(store.disposeResources);
    final byName = {for (final m in store.models) m.name: m};
    expect(byName.keys, isNot(contains('partial.gguf.part')));
    // Tiny .gguf files are listed and flagged (so interrupted downloads stay
    // visible) instead of being silently hidden.
    expect(byName['tiny.gguf']!.usable, isFalse);
    expect(byName['tiny.gguf']!.problem!.title, isNotEmpty);
    expect(byName['good.gguf']!.usable, isTrue);
    expect(byName['good.gguf']!.info!.architecture, 'qwen2');
    // An architecture the runtime does not know is NOT a hard failure any
    // more: llama.cpp has the final say, so the file stays loadable and the
    // app only reports an advisory note. This is what used to wrongly block
    // valid `qwen35` and `gemma4` models.
    expect(byName['wrong.gguf']!.usable, isTrue);
    expect(byName['wrong.gguf']!.problem, isNull);
    expect(byName['wrong.gguf']!.note, contains('madeuparch'));
    // A GGUF version the runtime cannot read is still worth flagging, but
    // it is reported without blocking the import.
    expect(byName['future.gguf']!.problem!.title, contains('GGUF version'));
    store.disposeResources();
  });
}
