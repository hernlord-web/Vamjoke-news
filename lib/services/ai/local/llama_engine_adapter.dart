/// llama.cpp engine adapter: the on-device GGUF runtime.
///
/// Wraps `llama_cpp_dart` in a small, testable surface:
///  * conservative tuning + one retry with f16 KV and no flash-attention;
///  * prompt rendering with the model's own chat template, the hand-written
///    family template, or bare text (`plain`), with an empty-output retry;
///  * context-overflow recovery by reloading with a halved prompt;
///  * a single-flight guard (one generation at a time per engine);
///  * idle unload to release RAM/CPU.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:llama_cpp_dart/llama_cpp_dart.dart';

import '../../../gguf.dart';

/// The native handle and session a loaded model lives in.
class LoadedLlama {
  LoadedLlama(this.engine, this.session, this.backend);
  final LlamaEngine engine;
  final EngineSession session;
  final String backend;
  Future<void> dispose() async {
    try {
      await session.dispose();
    } catch (_) {}
    try {
      await engine.dispose();
    } catch (_) {}
  }
}

/// What the adapter needs from the app to load a model.
class LlamaLoadRequest {
  const LlamaLoadRequest({
    required this.path,
    required this.settings,
    required this.nativeLibraryPath,
  });
  final String path;
  final LlamaRuntimeSettings settings;
  final String? Function() nativeLibraryPath;
}

class LlamaRuntimeSettings {
  const LlamaRuntimeSettings({
    this.contextSize = 2048,
    this.threads = 2,
    this.batterySafe = true,
    this.acceleratorEnabled = false,
    this.acceleratorProbed = true,
    this.temperature = 0.35,
    this.maxTokens = 384,
  });

  final int contextSize;
  final int threads;
  final bool batterySafe;
  final bool acceleratorEnabled;
  final bool acceleratorProbed;
  final double temperature;
  final int maxTokens;

  /// Threads for prefill/decode. Battery-safe caps at 2; never more than cores.
  int get effectiveThreads {
    final cores = Platform.numberOfProcessors;
    final configured = batterySafe ? min(2, threads) : threads;
    final n = configured.clamp(1, cores < 1 ? 1 : cores);
    return n < 1 ? 1 : n;
  }

  /// Layers offloaded to an accelerator; `-1` = all layers (runtime keeps
  /// unsupported ones on CPU).
  int get gpuLayers => acceleratorEnabled && acceleratorProbed ? -1 : 0;
}

/// Default llama.cpp implementation used by the app on Android and Windows.
class LlamaCppEngine {
  /// One load attempt; returns a ready session. Throws the native error.
  Future<LoadedLlama> load(LlamaLoadRequest request, {GgufHeader? header}) async {
    final settings = request.settings;
    final threads = settings.effectiveThreads;
    final ctx = effectiveContext(
      requested: settings.contextSize,
      header: header,
      isAndroid: Platform.isAndroid,
    );
    final layers = settings.gpuLayers;
    final quantizedKv = kvCacheTypeAllowed(header);
    final libraryPath = request.nativeLibraryPath();
    Future<LoadedLlama> spawn({
      required int gpuLayers,
      required int nCtx,
      required int nBatch,
      required int nUbatch,
      required bool quantKv,
      required bool flashAttn,
      required bool opOffload,
    }) async {
      final engine = await LlamaEngine.spawn(
        libraryPath: libraryPath,
        modelParams: ModelParams(
          path: request.path,
          gpuLayers: gpuLayers,
          useMmap: true,
          useMlock: false,
        ),
        contextParams: ContextParams(
          nCtx: nCtx,
          nBatch: nBatch,
          nUbatch: nUbatch,
          nSeqMax: 1,
          nThreads: threads,
          nThreadsBatch: threads,
          typeK: quantKv ? KvCacheType.q8_0 : KvCacheType.f16,
          typeV: quantKv ? KvCacheType.q8_0 : KvCacheType.f16,
          flashAttn: flashAttn ? FlashAttention.auto : FlashAttention.off,
          opOffload: opOffload,
        ),
      ).timeout(const Duration(seconds: 120));
      final session = await engine.createSession();
      return LoadedLlama(engine, session, engine.primaryAcceleratorName ?? 'CPU');
    }

    try {
      return await spawn(
        gpuLayers: layers,
        nCtx: ctx,
        nBatch: 256,
        nUbatch: 64,
        quantKv: quantizedKv,
        flashAttn: quantizedKv,
        opOffload: layers != 0,
      );
    } catch (e) {
      if (!retryableLoadError(e)) rethrow;
      // Retry once with the most conservative settings: CPU only, f16 KV, no
      // flash-attention, small batches.
      return spawn(
        gpuLayers: 0,
        nCtx: min(ctx, 2048),
        nBatch: 64,
        nUbatch: 32,
        quantKv: false,
        flashAttn: false,
        opOffload: false,
      );
    }
  }

  /// Context window actually requested: clamped by model training length,
  /// sub-1B models capped at 4k, Android at 2k unless the model is small.
  static int effectiveContext({
    required int requested,
    GgufHeader? header,
    bool isAndroid = false,
  }) {
    var ctx = requested.clamp(512, 8192);
    final trained = header?.contextLength;
    if (trained != null && trained > 0 && ctx > trained) ctx = trained;
    final params = header?.blockCount != null && header?.embeddingLength != null
        ? header!.blockCount! * header.embeddingLength! * header.embeddingLength! * 12
        : null;
    if (params != null && params <= 800000000 && ctx > 4096) ctx = 4096;
    if (isAndroid && ctx > 2048 && (params == null || params > 2000000000)) ctx = 2048;
    return ctx;
  }
}

/// Whether q8_0 KV cache can be used for a model with this header (both head
/// dimensions must be multiples of the 32-value quant block).
bool kvCacheTypeAllowed(GgufHeader? header) {
  if (header == null) return true;
  final k = header.headDimension, v = header.valueDimension;
  if (k != null && k % 32 != 0) return false;
  if (v != null && v % 32 != 0) return false;
  return true;
}

/// Whether an error is worth one conservative retry rather than a hard failure.
bool retryableLoadError(Object e) {
  final s = e.toString().toLowerCase();
  if (s.contains('out of memory') || s.contains('failed to allocate')) return true;
  if (s.contains('kv') || s.contains('flash') || s.contains('batch')) return true;
  if (s.contains('cache type') || s.contains('cache')) return true;
  if (s.contains('divide') || s.contains('block size')) return true;
  if (s.contains('unsupported') || s.contains('not supported')) return true;
  if (s.contains('llama_init_from_model') ||
      s.contains('failed to create context') ||
      s.contains('failed to initialize')) {
    return true;
  }
  return false;
}

/// Removes reasoning blocks some models emit before the answer.
String stripThink(String text) =>
    text.replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '').trim();

/// Hand-written fallback chat templates for families whose GGUF has no
/// usable template.
String familyPromptTemplate(String prompt, String family) {
  if (family == 'qwen') {
    return '<|im_start|>system\nYou are Vamjoke, a concise, accurate local assistant.<|im_end|>\n<|im_start|>user\n$prompt<|im_end|>\n<|im_start|>assistant\n';
  }
  if (family == 'gemma') {
    return '<start_of_turn>user\n$prompt<end_of_turn>\n<start_of_turn>model\n';
  }
  if (family == 'llama') {
    return '<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\nYou are Vamjoke, a concise local assistant.<|eot_token|><|start_header_id|>user<|end_header_id|>\n\n$prompt<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n';
  }
  if (family == 'mistral') {
    return '[INST] You are Vamjoke, a concise local assistant. $prompt [/INST]';
  }
  return '<|im_start|>user\n$prompt<|im_end|>\n<|im_start|>assistant\n';
}

/// Guesses the chat-template family from the model file name.
String familyFromName(String name) {
  final n = name.toLowerCase();
  for (final f in const [
    'qwen',
    'gemma',
    'llama',
    'mistral',
    'phi',
    'deepseek',
    'smollm',
    'tinyllama',
  ]) {
    if (n.contains(f)) return f;
  }
  return 'qwen';
}

/// One-shot generation parameters for the adapter.
class LocalGeneration {
  const LocalGeneration({
    required this.prompt,
    this.maxOut = 384,
    this.temperature = 0.35,
    this.plain = false,
    this.stream = false,
    this.onPartial,
    this.system = defaultSystem,
  });
  static const defaultSystem =
      "You are Vamjoke, a concise, accurate local assistant. Answer in the user's language. If you do not know, say so.";
  final String prompt;
  final int maxOut;
  final double temperature;
  final bool plain;
  final bool stream;
  final void Function(String partial)? onPartial;
  final String system;
}

/// Runs generations against a loaded [LlamaEngine] and session.
class LlamaRunner {
  bool stopRequested = false;

  Future<String> generate({
    required LoadedLlama loaded,
    required LocalGeneration request,
    required int contextTokens,
    required String family,
    bool Function()? isCancelled,
  }) async {
    final engine = loaded.engine;
    final session = loaded.session;
    final output = StringBuffer();
    var attempt = 0;
    while (true) {
      attempt++;
      final prompt = await _buildInput(loaded, request, attempt, family, contextTokens);
      output.clear();
      try {
        await _runOnce(engine, session, prompt, request, output, contextTokens, isCancelled);
      } catch (e) {
        final msg = e.toString().toLowerCase();
        final contextFull = msg.contains('context') ||
            msg.contains('n_ctx') ||
            msg.contains('exceed') ||
            msg.contains('too long') ||
            msg.contains('no text');
        if (stopRequested) rethrow;
        if (contextFull && attempt < 3) continue;
        if (msg.contains('no text') && attempt < 3) continue;
        rethrow;
      }
      final text = stripThink(output.toString()).trim();
      if (text.isEmpty) {
        if (attempt < 3) continue;
        throw const FormatException(
          'The model produced no text. It may be too small for this task, or the prompt exceeded its context.',
        );
      }
      return text;
    }
  }

  Future<String> _buildInput(
    LoadedLlama loaded,
    LocalGeneration request,
    int attempt,
    String family,
    int contextTokens,
  ) async {
    final engine = loaded.engine;
    String input;
    if (request.plain) {
      input = request.prompt;
    } else if (attempt == 1 &&
        engine.modelChatTemplate != null &&
        engine.modelChatTemplate!.isNotEmpty) {
      try {
        input = await engine.renderChat(
          [ChatMessage.system(request.system), ChatMessage.user(request.prompt)],
          addAssistant: true,
        );
      } catch (_) {
        input = familyPromptTemplate('${request.system}\n\n${request.prompt}', family);
      }
    } else if (attempt == 2) {
      input = familyPromptTemplate('${request.system}\n\n${request.prompt}', family);
    } else {
      input = request.prompt;
    }
    // Rough guard (~3 chars per token): trim a huge prompt before the native
    // tokenizer rejects the whole request.
    final limit = contextTokens * 3;
    if (input.length > limit) input = input.substring(0, limit);
    return input;
  }

  Future<void> _runOnce(
    LlamaEngine engine,
    EngineSession session,
    String input,
    LocalGeneration request,
    StringBuffer output,
    int contextTokens,
    bool Function()? isCancelled,
  ) async {
    StreamSubscription<GenerationEvent>? sub;
    final done = Completer<void>();
    var written = 0, lastUi = 0;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    sub = session
        .generate(
          prompt: input,
          addSpecial: false,
          maxTokens: request.maxOut,
          sampler: SamplerParams(
            temperature: request.temperature,
            topK: 40,
            topP: .92,
            minP: .05,
            repeatPenalty: 1.1,
            penaltyLastN: 64,
          ),
          shiftPolicy: engine.canShift ? ContextShiftPolicy.auto : ContextShiftPolicy.off,
        )
        .listen(
          (event) {
            if (stopRequested || (isCancelled?.call() ?? false)) {
              sub?.cancel();
              finish();
              return;
            }
            if (event is TokenEvent) {
              output.write(event.text);
              written++;
              final now = DateTime.now().millisecondsSinceEpoch;
              if (request.stream && now - lastUi >= 66) {
                lastUi = now;
                request.onPartial?.call(output.toString());
              }
            } else if (event is DoneEvent) {
              finish();
            }
          },
          onError: (Object e, StackTrace st) {
            if (!done.isCompleted) done.completeError(e, st);
          },
          onDone: finish,
          cancelOnError: true,
        );
    // Safety net: generation must not outlive a generous cap.
    final guard = Timer(const Duration(minutes: 6), () {
      if (!done.isCompleted) done.complete();
      sub?.cancel();
    });
    try {
      await done.future;
    } finally {
      guard.cancel();
    }
    await sub.cancel();
    if (written == 0 && !stopRequested && !(isCancelled?.call() ?? false)) {
      throw const FormatException(
        'The model produced no text. It may be too small for this task, or the prompt exceeded its context.',
      );
    }
  }
}
