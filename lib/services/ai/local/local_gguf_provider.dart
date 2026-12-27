/// Local GGUF provider: the default, on-device AI engine.
///
/// Owns the llama.cpp engine lifecycle (load with retry, idle unload, safe
/// reload after a context overflow). Implements [AiProvider] so chat, RAG,
/// briefings and chess use the same contract as online providers.
library;

import 'dart:async';
import 'dart:io';

import 'package:llama_cpp_dart/llama_cpp_dart.dart' show LlamaEngine;

import '../../../gguf.dart';
import '../common/provider.dart';
import 'llama_engine_adapter.dart';

typedef EngineLoader = Future<LoadedLlama> Function(LlamaLoadRequest request, GgufHeader? header);

class LocalGgufProvider extends AiProvider {
  LocalGgufProvider({
    required this.resolvedPath,
    this.header,
    GgufHeader? Function()? headerOf,
    this.settings = const LlamaRuntimeSettings(),
    LlamaCppEngine? engine,
    String? Function()? nativeLibraryPath,
    this.idleUnload = const Duration(seconds: 150),
    this.requireNativePlatform = false,
  })  : _engine = engine ?? LlamaCppEngine(),
        _nativeLibraryPath = nativeLibraryPath ?? (() => null),
        _headerOf = headerOf;

  /// Returns the selected, usable model path (null when none is installed).
  final String? Function() resolvedPath;
  final GgufHeader? Function()? _headerOf;
  GgufHeader? header;
  GgufHeader? get _header => _headerOf?.call() ?? header;

  LlamaRuntimeSettings settings;
  final LlamaCppEngine _engine;
  final String? Function() _nativeLibraryPath;
  final Duration idleUnload;

  /// On devices without a bundled runtime (tests/desktop) a load fails fast
  /// with a clear message instead of waiting for an isolate that never starts.
  final bool requireNativePlatform;

  LoadedLlama? _loaded;
  String? _loadedPath;
  LlamaRunner? _runner;
  Future<LoadedLlama>? _loading;
  Timer? _idle;
  String _lastBackend = 'CPU';
  String? _loadError;
  int? _lastPromptTokens;
  void Function(String state)? onState;
  void Function(String support)? onSupport;

  /// Test seam: replaces the native loader.
  EngineLoader? loader;

  @override
  String get id => 'local';

  @override
  String get displayName => 'Local GGUF';

  @override
  ProviderKind get kind => ProviderKind.local;

  @override
  String get modelName {
    final p = resolvedPath();
    if (p == null) return '';
    return p.split(Platform.pathSeparator).last;
  }

  @override
  bool get ready => unavailableReasonEmpty;

  bool get unavailableReasonEmpty => resolvedPath() != null;

  @override
  String get unavailableReason =>
      resolvedPath() == null ? 'Import and select a GGUF model in Settings first.' : '';

  @override
  int? get lastPromptTokens => _lastPromptTokens;

  bool get isLoaded => _loaded != null;
  String get backend => _lastBackend;
  String? get loadError => _loadError;
  String? get loadedPath => _loadedPath;

  void updateSettings(LlamaRuntimeSettings value) {
    settings = value;
    if (_loaded != null && _loadedPath != resolvedPath()) unawaited(unload());
  }

  void cancel() {
    _runner?.stopRequested = true;
  }

  @override
  Future<void> dispose() async {
    _idle?.cancel();
    await unload();
  }

  Future<void> unload() async {
    _idle?.cancel();
    final loaded = _loaded;
    _loaded = null;
    _loadedPath = null;
    _lastBackend = 'CPU';
    _loadError = null;
    try {
      await loaded?.dispose();
    } catch (_) {}
    onState?.call('No model loaded');
  }

  /// Releases the engine when a different model is selected while idle.
  Future<void> switchModel() async {
    if (_loaded != null && _loadedPath != resolvedPath()) await unload();
  }

  /// Loads the selected model into memory without generating anything.
  Future<void> loadOnly() async {
    await _session();
  }

  Future<LoadedLlama> _session() async {
    final path = resolvedPath();
    if (path == null || !File(path).existsSync()) {
      throw ProviderException('Import and select a GGUF model in Settings first.');
    }
    if (requireNativePlatform && loader == null && _nativeLibraryPath() == null) {
      throw ProviderException('On-device GGUF runs on Android and Windows builds only.');
    }
    final existing = _loaded;
    if (existing != null && _loadedPath == path) return existing;
    if (_loading != null) return _loading!;
    final fut = _load(path);
    _loading = fut;
    fut.then<void>((_) {
      if (identical(_loading, fut)) _loading = null;
    }, onError: (Object _) {
      if (identical(_loading, fut)) _loading = null;
    });
    return fut;
  }

  Future<LoadedLlama> _load(String path) async {
    await unload();
    final ctx = LlamaCppEngine.effectiveContext(
      requested: settings.contextSize,
      header: _header,
      isAndroid: Platform.isAndroid,
    );
    final where = settings.gpuLayers != 0 ? 'accelerator' : 'CPU';
    final threads = settings.effectiveThreads;
    onState?.call('Loading GGUF with $where · $threads threads · $ctx ctx…');
    final request = LlamaLoadRequest(
      path: path,
      settings: settings,
      nativeLibraryPath: _nativeLibraryPath,
    );
    try {
      final loaded = loader != null ? await loader!(request, header) : await _engine.load(request, header: _header);
      _loaded = loaded;
      _loadedPath = path;
      _lastBackend = loaded.backend;
      _loadError = null;
      _runner = LlamaRunner();
      onState?.call('Local GGUF · ${path.split(Platform.pathSeparator).last} · ${loaded.backend} · $ctx ctx');
      _probe(loaded.engine);
      return loaded;
    } catch (e) {
      await unload();
      _loadError = humanizeEngineError(e);
      onState?.call('Could not load this GGUF');
      throw ProviderException('This GGUF could not be loaded on this device: $_loadError');
    }
  }

  void _probe(LlamaEngine engine) {
    try {
      final devices = engine.devices.map((d) => '${d.name} (${d.type.name})').toList();
      final lower = devices.map((d) => d.toLowerCase()).toList();
      final hexagon = lower.any((d) => d.contains('htp') || d.contains('hexagon'));
      final gpu = lower.any((d) => d.contains('opencl') || d.contains('gpu'));
      final backend = engine.primaryAcceleratorName ?? 'CPU';
      onSupport?.call([
        'Backend: $backend',
        if (hexagon) 'Hexagon NPU: available',
        if (gpu) 'OpenCL GPU: available',
        if (!hexagon && !gpu) 'Accelerators: none (CPU only on this build)',
        if (devices.isNotEmpty) 'Devices: ${devices.join(', ')}',
      ].join('\n'));
    } catch (_) {
      // Diagnostic only.
    }
  }

  @override
  Future<String> generate({
    required String prompt,
    required GenerationOptions options,
    bool stream = false,
    void Function(String partial)? onUpdate,
    String? system,
    List<ChatTurn>? turns,
  }) async {
    final path = resolvedPath();
    if (path == null) throw ProviderException('Import and select a GGUF model in Settings first.');
    final structured = (system != null && system.trim().isNotEmpty) || (turns != null && turns.isNotEmpty);
    final effectivePrompt = structured ? flattenPrompt(prompt: prompt, system: system, turns: turns) : prompt;
    var attempt = 0;
    while (true) {
      attempt++;
      final loaded = await _session();
      final runner = _runner ??= LlamaRunner();
      runner.stopRequested = false;
      final ctx = LlamaCppEngine.effectiveContext(
        requested: settings.contextSize,
        header: _header,
        isAndroid: Platform.isAndroid,
      );
      try {
        final text = await runner.generate(
          loaded: loaded,
          request: LocalGeneration(
            prompt: effectivePrompt,
            maxOut: options.maxTokens,
            temperature: options.temperature,
            plain: options.plain,
            stream: stream,
            onPartial: onUpdate,
          ),
          contextTokens: ctx,
          family: familyFromName(path),
          isCancelled: () => runner.stopRequested,
        );
        _lastPromptTokens = estimatePromptTokens(effectivePrompt);
        _scheduleIdle();
        return text;
      } catch (e) {
        if (runner.stopRequested) return '';
        final msg = e.toString().toLowerCase();
        final contextFull = msg.contains('context') || msg.contains('n_ctx') || msg.contains('exceed');
        if (contextFull && attempt < 2) {
          // Context overflow: drop the engine so a fresh context is created,
          // then retry with the same (already bounded) prompt.
          await unload();
          continue;
        }
        throw ProviderException(e.toString());
      }
    }
  }

  void _scheduleIdle() {
    _idle?.cancel();
    if (!settings.batterySafe || idleUnload == Duration.zero) return;
    _idle = Timer(idleUnload, () {
      if (_loaded != null) unawaited(unload());
    });
  }

  static int estimatePromptTokens(String prompt) => (prompt.length / 4).ceil();
}

/// Maps llama.cpp / platform errors to short, actionable messages.
String humanizeEngineError(Object e) {
  final s = e
      .toString()
      .replaceFirst(RegExp(r'^(FormatException|Exception|StateError|ProviderException): '), '');
  final lower = s.toLowerCase();
  if (lower.contains('out of memory') ||
      lower.contains('failed to allocate') ||
      lower.contains('bad_alloc') ||
      lower.contains('cannot allocate')) {
    return 'Not enough memory for this model and context. Close other apps or reduce context.';
  }
  if (lower.contains('unknown model architecture') ||
      lower.contains('unsupported model architecture') ||
      lower.contains('unsupported architecture') ||
      lower.contains('please specify the architecture')) {
    final arch = RegExp("architecture\\s*[=:]?\\s*str?['\"]?([a-z0-9_-]+)").firstMatch(lower)?.group(1);
    return arch == null
        ? 'This GGUF uses a model architecture the bundled runtime does not know. The runtime in this build cannot run it.'
        : 'The bundled runtime has no model graph for architecture “$arch”. This build of Vamjoke News cannot run that architecture.';
  }
  if (lower.contains('ggufv1 is no longer supported')) {
    return 'This file uses the old GGUF v1 format, which llama.cpp no longer reads. Re-convert it with llama.cpp convert_hf_to_gguf.py.';
  }
  if (lower.contains('bad gguf version') ||
      lower.contains('gguf version') ||
      lower.contains('only supports up to version')) {
    final v = RegExp(r'version\s+(\d+)').firstMatch(lower)?.group(1);
    return 'This file uses a GGUF version the bundled runtime does not read${v == null ? '' : ' (v$v)'}. Re-export it with a current llama.cpp.';
  }
  if (lower.contains('invalid magic characters')) {
    return 'This file does not start with the GGUF header. It is not a llama.cpp model — re-download or re-convert it.';
  }
  if (lower.contains('unsupported gguf') ||
      lower.contains('invalid magic') ||
      lower.contains('not a gguf') ||
      lower.contains('bad magic')) {
    return 'This file is not a valid GGUF model. Re-download or re-convert it (for example with llama.cpp convert_hf_to_gguf.py).';
  }
  if (lower.contains('failed to open gguf')) {
    return 'The GGUF file could not be opened by the runtime. If this is a split model, import every shard into app storage.';
  }
  if (lower.contains('failed to load model') || lower.contains('load model failed')) {
    return 'llama.cpp could not load this GGUF. The file may be corrupt, an unsupported architecture, or this device is low on memory.';
  }
  if (lower.contains('failed to open')) {
    if (RegExp(r'lib(llama|ggml)[^\s]*\.(so|dll|dylib)').hasMatch(lower)) {
      return 'The llama.cpp runtime library could not be loaded on this device. If you built with a GPU/DSP AAR, try the CPU-only build.';
    }
    return 'The GGUF file could not be opened. Import it again from the Local models page.';
  }
  if (lower.contains('no such file')) {
    return 'The GGUF file could not be opened. Import it again from the Local models page.';
  }
  if (lower.contains('failed to create context') ||
      lower.contains('failed to initialize') ||
      lower.contains('n_ctx')) {
    return 'The model loaded, but its context could not be created. Lower the context window in Settings.';
  }
  if (lower.contains('cpu op') || lower.contains('unsupported cpu')) {
    return 'This device’s CPU lacks an instruction this runtime needs.';
  }
  return s.length > 220 ? '${s.substring(0, 220)}…' : s;
}
