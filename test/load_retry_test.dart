import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/store.dart';

GgufHeader _header({int? embedding, int? heads, int? key, int? value}) =>
    GgufHeader(
      magic: 'GGUF',
      version: 3,
      tensorCount: 1,
      metadataCount: 1,
      embeddingLength: embedding,
      attentionHeadCount: heads,
      keyLength: key,
      valueLength: value,
    );

/// llama.cpp rejects a quantized KV cache with messages that do not always
/// contain the word "kv", so the retry predicate must catch the block-size
/// rejection too. Without this the load gives up on the first attempt and the
/// user sees "This GGUF could not be loaded on this device" for models that
/// load fine with an f16 cache.
void main() {
  test('retryable load errors cover KV block-size rejections', () {
    expect(
      AppStore.retryableLoadError(
        'LlamaLibraryException: LlamaContextException: llama_init_from_model '
        'returned null\nllama_init_from_model: K cache type q8_0 with block '
        'size 32 does not divide n_embd_head_k=8',
      ),
      isTrue,
    );
    expect(
      AppStore.retryableLoadError(
        'llama_init_from_model: V cache type q4_0 with block size 32 does not '
        'divide n_embd_head_v=8',
      ),
      isTrue,
    );
    expect(
      AppStore.retryableLoadError(
        'llama_init_from_model: quantized V cache requires flash_attn to be enabled',
      ),
      isTrue,
    );
    expect(
      AppStore.retryableLoadError('failed to allocate KV cache'),
      isTrue,
    );
    expect(
      AppStore.retryableLoadError('llama_init_from_model: n_batch is too small'),
      isTrue,
    );
    // The library strips the native log line, leaving only this text.
    expect(
      AppStore.retryableLoadError(
        'LlamaLibraryException: LlamaContextException: llama_init_from_model '
        'returned null',
      ),
      isTrue,
    );
  });

  test('retryable load errors ignore hard failures', () {
    expect(
      AppStore.retryableLoadError('unsupported model architecture: wizardry'),
      isTrue,
    );
    expect(
      AppStore.retryableLoadError('gguf_init_from_file: bad magic'),
      isFalse,
    );
    expect(
      AppStore.retryableLoadError('file not found'),
      isFalse,
    );
  });

  test('q8_0 KV cache is only used when head dims fit the 32-value block', () {
    // Typical 7B: 4096 embd, 32 heads -> 128-wide heads.
    expect(AppStore.kvCacheTypeAllowed(_header(embedding: 4096, heads: 32)),
        isTrue);
    // Tiny stories model: 64 embd, 8 heads -> 8-wide heads.
    expect(AppStore.kvCacheTypeAllowed(_header(embedding: 64, heads: 8)),
        isFalse);
    // Explicit key/value lengths win over embedding / heads.
    expect(
      AppStore.kvCacheTypeAllowed(
        _header(embedding: 4096, heads: 32, key: 64, value: 64),
      ),
      isTrue,
    );
    expect(
      AppStore.kvCacheTypeAllowed(
        _header(embedding: 4096, heads: 32, key: 48, value: 48),
      ),
      isFalse,
    );
    // Unknown geometry: optimistic, the runtime check and retry decide.
    expect(AppStore.kvCacheTypeAllowed(null), isTrue);
    expect(AppStore.kvCacheTypeAllowed(_header()), isTrue);
  });
}
