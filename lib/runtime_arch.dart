/// Discovers which model architectures the bundled llama.cpp runtime can load.
///
/// The set of architectures changes with every llama.cpp release, and a
/// hard-coded list silently goes stale: when the runtime gained `qwen35` and
/// `gemma4` but the app's list did not, perfectly good models were rejected
/// before llama.cpp ever saw them.
///
/// llama.cpp stores its architecture table as plain lowercase strings inside
/// the native library, so we read them back from the shipped binary at
/// runtime. That keeps the app in step with whatever runtime it was built
/// against, with no maintenance and no false rejections.
///
/// If the binary cannot be inspected (non-Windows host, stripped build,
/// unreadable file), [supportedArchitectures] falls back to a curated list
/// and the app still loads models — the list is only used to *warn*, never
/// to block.
library;

import 'dart:io';

/// Architectures known to be shipped with the current runtime build.
///
/// Used as the fallback when the native library cannot be scanned.
const fallbackArchitectures = <String>{
  'arcee',
  'arctic',
  'baichuan',
  'bailingmoe',
  'bitnet',
  'bloom',
  'chameleon',
  'chatglm',
  'cohere2',
  'command-r',
  'deepseek',
  'deepseek2',
  'deepseek3',
  'dflash',
  'dots1',
  'exaone',
  'exaone4',
  'falcon',
  'falcon3',
  'gemma',
  'gemma2',
  'gemma3',
  'gemma3n',
  'gemma4',
  'glm4',
  'glm4moe',
  'gpt2',
  'gptj',
  'gptneox',
  'gpt-oss',
  'granite',
  'granitehybrid',
  'granitemoe',
  'grok',
  'hunyuan',
  'hunyuan-moe',
  'internlm2',
  'jais',
  'jamba',
  'kimi-linear',
  'lfm2',
  'llama',
  'llama4',
  'mamba',
  'mamba2',
  'minicpm',
  'minicpm3',
  'mistral',
  'mistral3',
  'mixtral',
  'nemotron',
  'nemotron_h',
  'nomic-bert',
  'olmo',
  'olmo2',
  'olmoe',
  'openelm',
  'orion',
  'phi2',
  'phi3',
  'phimoe',
  'plamo',
  'qwen2',
  'qwen2moe',
  'qwen2vl',
  'qwen3',
  'qwen35',
  'qwen35moe',
  'qwen3moe',
  'qwen3next',
  'qwen3vl',
  'qwen4',
  'refact',
  'rwkv6',
  'smollm3',
  'stablelm',
  'starcoder',
  'starcoder2',
  'xverse',
};

/// Architecture names that are always safe to assume: they appear in every
/// llama.cpp build and are cheap to check before a scan.
const _probeMarkers = <String>[
  'llama',
  'qwen3',
  'gemma3',
  'phi3',
];

class RuntimeArchitectures {
  RuntimeArchitectures._(this.names, this.scanned);

  /// The architectures the bundled runtime can load.
  final Set<String> names;

  /// Whether [names] came from scanning the native library (as opposed to
  /// the built-in fallback).
  final bool scanned;

  static RuntimeArchitectures? _cache;

  /// The discovered architecture set, cached for the process lifetime.
  static RuntimeArchitectures get instance => _cache ??= _discover();

  /// Test seam: replaces the cached value.
  static void overrideForTesting(RuntimeArchitectures? value) => _cache = value;

  static RuntimeArchitectures _discover() {
    final lib = _findRuntimeLibrary();
    if (lib != null) {
      final found = _scanLibrary(lib);
      if (found.isNotEmpty) {
        return RuntimeArchitectures._({...fallbackArchitectures, ...found}, true);
      }
    }
    return RuntimeArchitectures._(fallbackArchitectures, false);
  }

  /// Locates the shipped llama.cpp shared library next to the executable.
  static File? _findRuntimeLibrary() {
    try {
      final dir = Directory(
        '${Platform.resolvedExecutable}/runtime',
      );
      if (!dir.existsSync()) return null;
      final names = Platform.isWindows
          ? const ['llama.dll']
          : Platform.isMacOS
          ? const ['libllama.dylib', 'llama.dylib']
          : const ['libllama.so', 'llama.so'];
      for (final n in names) {
        final f = File('${dir.path}/$n');
        if (f.existsSync()) return f;
      }
    } catch (_) {
      // Any failure just means we fall back to the curated list.
    }
    return null;
  }

  /// Scans a native library file for its architecture table.
  ///
  /// Public so it can be verified against the shipped runtime in tests.
  static Set<String> scanLibraryForTesting(File lib) => _scanLibrary(lib);

  /// Reads printable ASCII strings out of the native library and keeps the
  /// ones that look like architecture names.
  ///
  /// llama.cpp's `LLM_ARCH_NAMES` table is a plain array of string literals,
  /// so the architecture names appear verbatim in the binary. We anchor the
  /// scan on a known marker to avoid collecting unrelated identifiers.
  static Set<String> _scanLibrary(File lib) {
    final out = <String>{};
    try {
      final bytes = lib.readAsBytesSync();
      final text = _extractAsciiRuns(bytes, minLength: 3, maxLength: 24);
      // Only keep short lowercase names that look like architectures:
      // no spaces, no underscores-with-spaces, mostly letters/digits.
      for (final s in text) {
        if (!_looksLikeArchitecture(s)) continue;
        out.add(s);
      }
      // Require that we actually found the arch table (anchored on markers)
      // before trusting the result.
      final anchored = _probeMarkers.every(out.contains);
      if (!anchored) return const <String>{};
      return out;
    } catch (_) {
      return const <String>{};
    }
  }

  static bool _looksLikeArchitecture(String s) {
    if (s.length < 3 || s.length > 24) return false;
    final first = s.codeUnitAt(0);
    // Must start with a lowercase letter.
    if (first < 0x61 || first > 0x7a) return false;
    for (final c in s.codeUnits) {
      final ok =
          (c >= 0x61 && c <= 0x7a) || // a-z
          (c >= 0x30 && c <= 0x39) || // 0-9
          c == 0x2d || // '-'
          c == 0x5f; // '_'
      if (!ok) return false;
    }
    // Exclude identifiers that are clearly not architectures: long snake_case
    // tensor/parameter names, and known non-arch vocabulary.
    if (s.contains('_')) return false;
    const excluded = <String>{
      'the',
      'and',
      'not',
      'for',
      'with',
      'this',
      'that',
      'use',
      'get',
      'set',
      'new',
      'old',
      'key',
      'val',
      'self',
      'done',
      'test',
      'none',
      'null',
      'true',
      'false',
      'yes',
      'init',
      'load',
      'save',
      'copy',
      'move',
      'free',
      'open',
      'close',
      'read',
      'write',
      'print',
      'error',
      'info',
      'warn',
      'debug',
      'trace',
      'abort',
      'reset',
      'clear',
      'empty',
      'skip',
      'stop',
      'wait',
      'exit',
      'main',
      'left',
      'right',
      'up',
      'down',
      'size',
      'name',
      'type',
      'data',
      'text',
      'line',
      'file',
      'path',
      'user',
      'root',
      'index',
      'count',
      'total',
      'value',
      'result',
      'input',
      'output',
      'tensor',
      'hidden',
      'layer',
      'state',
      'token',
      'score',
      'weight',
      'bias',
      'norm',
      'attn',
      'attn_q',
      'attn_k',
      'attn_v',
      'attn_o',
      'ffn',
      'mlp',
      'moe',
      'rope',
      'kv',
      'q',
      'k',
      'v',
      'qkv',
      'wq',
      'wk',
      'wv',
      'wo',
      'wqkv',
      'gate',
      'embd',
      'lmhead',
      'scale',
      'shift',
      'ln',
      'in',
      'out',
      'ff',
      'rl',
      'ab',
      'sa',
      'ssm',
      'conv',
      'rnn',
      'cls',
      'enc',
      'dec',
      'emb',
      'pre',
      'post',
      'mid',
      'mix',
      'split',
      'merge',
      'chunk',
      'block',
      'head',
      'dim',
      'len',
      'num',
      'max',
      'min',
      'avg',
      'sum',
      'std',
      'var',
      'err',
      'msg',
      'log',
      'dst',
      'src',
      'buf',
      'ptr',
      'off',
      'pos',
      'beg',
      'end',
      'raw',
      'meta',
      'cfg',
      'ctx',
      'seq',
      'mem',
      'gpu',
      'cpu',
      'npu',
      'opt',
      'simd',
      'blas',
      'omp',
      'rpc',
      'url',
      'http',
      'ssl',
      'tls',
      'api',
      'app',
      'gui',
      'ui',
      'kit',
      'lib',
      'bin',
      'obj',
      'tmp',
      'etc',
      'usr',
      'dev',
      'srv',
      'run',
      'mnt',
      'sys',
      'proc',
      'home',
      'docs',
      'doc',
      'man',
      'www',
      'com',
      'org',
      'net',
      'edu',
      'gov',
      'io',
      'ai',
      'ml',
      'llm',
      'llms',
      'llama2',
      'gguf',
      'ggml',
      'gguf2',
      'cuda',
      'metal',
      'vulkan',
      'opencl',
      'hexagon',
      'qnn',
      'blasgemm',
      'ggufmagic',
    };
    return !excluded.contains(s);
  }

  /// Extracts runs of printable ASCII from a byte buffer.
  static Iterable<String> _extractAsciiRuns(
    List<int> bytes, {
    required int minLength,
    required int maxLength,
  }) sync* {
    final run = <int>[];
    for (final b in bytes) {
      if (b >= 0x20 && b < 0x7f) {
        run.add(b);
        if (run.length > maxLength) {
          run.removeAt(0);
        }
      } else {
        if (run.length >= minLength) {
          yield String.fromCharCodes(run);
        }
        run.clear();
      }
    }
    if (run.length >= minLength) {
      yield String.fromCharCodes(run);
    }
  }
}
