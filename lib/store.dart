import 'dart:isolate';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:llama_cpp_dart/llama_cpp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'chess.dart';
import 'domain.dart';
import 'gguf.dart';
import 'runtime_arch.dart';
import 'sqlite_bundle.dart';
export 'gguf.dart';

class ModelProblem {
  const ModelProblem(this.title, this.reason);
  final String title, reason;
}

class LocalModel {
  LocalModel(this.path, this.name, this.bytes);
  final String path, name;
  final int bytes;

  /// Parsed GGUF header (architecture, quant, context length), when readable.
  GgufHeader? info;

  /// Non-null when the file cannot be loaded by the bundled runtime.
  ModelProblem? problem;

  /// Advisory, non-blocking note about this model (unknown architecture,
  /// unusual quantization). Never prevents loading.
  String? note;

  bool get usable => problem == null;
}

/// Architectures the bundled llama.cpp runtime can load.
///
/// The list is discovered from the shipped native library at runtime (see
/// `RuntimeArchitectures`) so it can never go stale the way a hard-coded
/// table did: when llama.cpp gained `qwen35` and `gemma4` but this list did
/// not, valid models were rejected before llama.cpp ever saw them.
///
/// Anything outside the set is still *loadable* — llama.cpp has the final
/// say — so this is used for reporting only, never to block an import.
final Set<String> supportedArchitectures = RuntimeArchitectures.instance.names;

/// Indicates a download stream ended before the advertised length; the
/// partial file is kept so the next attempt resumes with an HTTP Range.
class _InterruptedDownload implements Exception {
  const _InterruptedDownload();
}

/// Result of probing the native runtime for accelerators (Hexagon / OpenCL).
class AcceleratorInfo {
  const AcceleratorInfo({
    required this.available,
    required this.hexagon,
    required this.opencl,
    this.selected = 'CPU',
  });
  final bool available, hexagon, opencl;
  final String selected;

  String get summary => hexagon
      ? 'Hexagon NPU available'
      : opencl
      ? 'OpenCL GPU available'
      : 'CPU only';
}

/// A ready-made OpenAI-compatible endpoint the user can pick in Settings.
class OnlinePreset {
  const OnlinePreset(this.name, this.url, this.model, this.note);
  final String name, url, model, note;
}

const onlinePresets = <OnlinePreset>[
  OnlinePreset(
    'OpenAI',
    'https://api.openai.com/v1/chat/completions',
    'gpt-4o-mini',
    'Official OpenAI API',
  ),
  OnlinePreset(
    'Groq',
    'https://api.groq.com/openai/v1/chat/completions',
    'llama-3.1-8b-instant',
    'Very fast, free tier',
  ),
  OnlinePreset(
    'OpenRouter',
    'https://openrouter.ai/api/v1/chat/completions',
    'qwen/qwen-2.5-7b-instruct',
    'Many models, free options',
  ),
  OnlinePreset(
    'Together AI',
    'https://api.together.xyz/v1/chat/completions',
    'meta-llama/Llama-3.1-8B-Instruct-Turbo',
    'Hosted open models',
  ),
  OnlinePreset(
    'Ollama (localhost)',
    'http://localhost:11434/v1/chat/completions',
    'qwen2.5:3b',
    'Local server, no key needed',
  ),
];

class AppStore extends ChangeNotifier {
  AppStore({
    Directory? support,
    Directory? documents,
    this.testHttp,
    this.testFilePicker,
    this.testRuntimeLibrary,
  }) : supportOverride = support,
       documentsOverride = documents;
  final Directory? supportOverride, documentsOverride;
  final http.Client? testHttp;
  final FilePicker? testFilePicker;

  /// Test seam: path to a real `libllama.so` (or `llama.dll`) to load instead
  /// of the bundled runtime. Only used by tests, e.g. to prove a real GGUF
  /// imports and runs through [LlamaEngine] on a development machine.
  final String? testRuntimeLibrary;
  Database? _db;
  String _bootError = '';
  Directory? _support, _cache;
  http.Client? _httpClient;
  bool _httpReady = false;
  http.Client get _http => _httpClient!;
  bool ready = false, busy = false, generating = false, demo = false;

  /// Opt-in hardware acceleration (Hexagon NPU / OpenCL) for local GGUF
  /// models. Off by default: the app stays CPU-only on phones where the
  /// Hexagon AAR is not validated, and can be switched on per device.
  bool useAccelerator = false;

  /// Human-readable summary of the last engine probe (backends/devices).
  String engineSupport = '';

  /// Whether the bundled runtime can offer an accelerator at all. The
  /// Android arm64 build ships the Hexagon/OpenCL AAR; Windows ships CPU
  /// backends (ggml-cpu, with no GPU offload).
  bool get acceleratorAvailable => Platform.isAndroid;
  bool _hexagonSeen = false;
  bool _openClSeen = false;
  String status = 'Preparing your private newsroom…';
  String lastSync = 'Not synced yet',
      cloudState = 'Not connected',
      modelState = 'No model loaded';
  List<Article> articles = [], filtered = [], saved = [];
  List<Topic> topics = [];
  List<Feed> feeds = [];
  List<LocalModel> models = [];
  String? activeModel;
  String topic = 'All',
      search = '',
      provider = 'local',
      apiUrl = 'https://api.openai.com/v1/chat/completions',
      apiModel = '',
      apiKey = '';
  bool autoCollect = false,
      notifications = false,
      wifiOnly = true,
      batterySafe = true;
  int interval = 3,
      retention = 3,
      contextSize = 2048,
      threads = 2,
      maxTokens = 384;
  double temperature = .35;
  Timer? _timer, _debounce;
  int syncCounter = 0;
  final chat = <Map<String, String>>[];
  final aiBriefs = <String, String>{};
  final StringBuffer _pending = StringBuffer();
  bool stopRequested = false;
  String? streamStatus;
  ChessGame game = ChessGame();
  String chessReply = '';
  Future<void>? _booting;
  Future<void> init() => _booting ??= _init();
  Future<void> _init() async {
    try {
      _support = supportOverride ?? await getApplicationSupportDirectory();
      await _support!.create(recursive: true);
      Directory docs;
      try {
        docs = documentsOverride ?? await getTemporaryDirectory();
      } catch (_) {
        // Cache is optional; keep the app usable if the temp dir is unavailable.
        docs = _support!;
      }
      _cache = Directory(p.join(docs.path, 'vamjoke-cache'));
      try {
        await _cache!.create(recursive: true);
      } catch (_) {
        _cache = _support;
      }
      // Android/Windows have no system SQLite: load the copy bundled as an
      // asset first (without it every launch failed with "Failed to load
      // dynamic library libsqlite3.so" and no feed could ever load).
      final bundled = await BundledSqlite.ensureLoaded(_support!);
      if (Platform.isAndroid || Platform.isWindows) {
        if (!bundled) {
          throw StateError(
            'The SQLite database library could not be loaded'
            '${BundledSqlite.lastError == null ? '' : ': ${BundledSqlite.lastError}'}',
          );
        }
      }
      _db = sqlite3.open(p.join(_support!.path, 'vamjoke.db'));
      _db!.execute(
        'PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=5000;',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS settings (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS articles (id TEXT PRIMARY KEY, url TEXT UNIQUE NOT NULL, title TEXT NOT NULL, source TEXT, published INTEGER, created INTEGER, topic TEXT, summary TEXT, saved INTEGER DEFAULT 0)',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS topics (name TEXT PRIMARY KEY, query TEXT, icon TEXT, enabled INTEGER)',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS feeds (url TEXT PRIMARY KEY, name TEXT, topic TEXT, enabled INTEGER)',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, role TEXT, content TEXT, created INTEGER)',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS briefs (id TEXT PRIMARY KEY, text TEXT NOT NULL, created INTEGER)',
      );
      _db!.execute(
        'CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, body TEXT, expires INTEGER, used INTEGER)',
      );
      _db!.execute(
        'CREATE INDEX IF NOT EXISTS article_expiry ON articles(created)',
      );
      _httpClient = testHttp ?? http.Client();
      _httpReady = true;
      final raw = _setting('config');
      if (raw != null) _decodeConfig(jsonDecode(raw));
      horizonBrief = _setting('horizonBrief') ?? '';
      horizonBriefAt = _setting('horizonBriefAt') ?? '';
      topics = _db!
          .select('SELECT * FROM topics ORDER BY rowid')
          .map(
            (r) => Topic(
              r['name'] as String,
              r['query'] as String,
              r['icon'] as String,
              enabled: r['enabled'] == 1,
            ),
          )
          .toList();
      if (topics.isEmpty) {
        topics = List.of(suggestions);
        _saveTopics();
      }
      feeds = _db!
          .select('SELECT * FROM feeds ORDER BY rowid')
          .map(
            (r) => Feed(
              name: r['name'] as String,
              url: r['url'] as String,
              enabled: r['enabled'] == 1,
              topic: r['topic'] as String,
            ),
          )
          .toList();
      if (feeds.isEmpty) {
        feeds = List.of(suggestedFeeds);
        _saveFeeds();
      }
      chat.addAll(
        _db!
            .select(
              'SELECT role,content FROM messages ORDER BY id DESC LIMIT 32',
            )
            .toList()
            .reversed
            .map(
              (r) => {
                'role': r['role'] as String,
                'content': r['content'] as String,
              },
            ),
      );
      game = ChessGame();
      await _scanModels();
      _readArticles();
      await _prune(force: true);
      _schedule();
      await detectAccelerators();
      if (Platform.isAndroid) {
        try {
          apiKey =
              await const FlutterSecureStorage().read(key: 'vamjoke.apiKey') ??
              '';
        } catch (_) {
          /* OS keystore unavailable */
        }
      }
      if (!Platform.isAndroid && !Platform.isWindows) {
        apiKey = _setting('apiKey') ?? '';
      }
      ready = true;
      status = articles.isEmpty
          ? 'Your feed is quiet. Add a source or sync now.'
          : '${articles.length} stories, kept private on this device.';
    } catch (e) {
      _bootError = 'Setup error: ${_human(e)}';
      ready = true;
      status = _bootError;
    }
    notifyListeners();
  }

  static String _errText(Object e) {
    final s = e
        .toString()
        .replaceFirst(RegExp(r'^(FormatException|Exception|StateError): '), '');
    return s.length > 600 ? '${s.substring(0, 600)}…' : s;
  }

  String _human(Object e) {
    final s = _errText(e);
    final lower = s.toLowerCase();
    if (lower.contains('socketexception') || lower.contains('clientexception'))
      return 'You appear to be offline. Saved stories and local models still work.';
    if (lower.contains('timeout')) return 'The request timed out. Try again.';
    if (s.contains('401') || s.contains('403'))
      return 'The provider rejected the API key or request permissions.';
    if (s.contains('429'))
      return 'The provider is rate limiting requests. Try again later.';
    if (lower.contains('out of memory') ||
        lower.contains('failed to allocate') ||
        lower.contains('bad_alloc') ||
        lower.contains('cannot allocate'))
      return 'Not enough memory for this model and context. Close other apps or reduce context.';
    // llama.cpp messages that mean "this file, not this device".
    if (lower.contains('unknown model architecture') ||
        lower.contains('unsupported model architecture') ||
        lower.contains('unsupported architecture') ||
        lower.contains('please specify the architecture')) {
      final arch = RegExp(
        "architecture\\s*[=:]?\\s*str?['\"]?([a-z0-9_-]+)",
      ).firstMatch(lower)?.group(1);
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
      return 'This file uses a GGUF version the bundled runtime does not read'
          '${v == null ? '' : ' (v$v)'}. Re-export it with a current llama.cpp.';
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
    if (lower.contains('failed to load model') ||
        lower.contains('load model failed')) {
      return 'llama.cpp could not load this GGUF. The file may be corrupt, an unsupported architecture, or this device is low on memory.';
    }
    if (lower.contains('failed to open')) {
      // The library loader reports "failed to open <path>" when libllama.so
      // or one of its ggml backends cannot be loaded. A missing GGUF file
      // surfaces as "no such file" (handled below) or "failed to open gguf".
      if (RegExp(r'lib(llama|ggml)[^\\s]*\.(so|dll|dylib)').hasMatch(lower)) {
        return 'The llama.cpp runtime library could not be loaded on this device. '
            'If you built with a GPU/DSP AAR, try the CPU-only build.';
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

  String? _setting(String key) =>
      _db?.select('SELECT v FROM settings WHERE k=?', [key]).firstOrNull?['v']
          as String?;
  /// Older builds stored header values JSON-quoted; tolerate both forms.
  String _unquote(String value) =>
      value.length >= 2 && value.startsWith('"') && value.endsWith('"')
      ? value.substring(1, value.length - 1)
      : value;
  void _setSetting(String key, Object? value) => _db?.execute(
    'INSERT OR REPLACE INTO settings(k,v) VALUES(?,?)',
    [key, value is String ? value : jsonEncode(value)],
  );
  void _persist() {
    if (_db == null) return;
    _setSetting('config', {
      'provider': provider,
      'apiUrl': apiUrl,
      'apiModel': apiModel,
      'autoCollect': autoCollect,
      'notifications': notifications,
      'wifiOnly': wifiOnly,
      'batterySafe': batterySafe,
      'interval': interval,
      'retention': retention,
      'contextSize': contextSize,
      'threads': threads,
      'maxTokens': maxTokens,
      'temperature': temperature,
      'useAccelerator': useAccelerator,
    });
    if (!Platform.isAndroid && !Platform.isWindows)
      _setSetting('apiKey', apiKey);
    notifyListeners();
  }

  void _decodeConfig(dynamic d) {
    if (d is! Map) return;
    T pick<T>(String k, T fallback) => d[k] is T ? d[k] as T : fallback;
    provider = pick('provider', provider);
    apiUrl = pick('apiUrl', apiUrl);
    apiModel = pick('apiModel', apiModel);
    autoCollect = pick('autoCollect', autoCollect);
    notifications = pick('notifications', notifications);
    wifiOnly = pick('wifiOnly', wifiOnly);
    batterySafe = pick('batterySafe', batterySafe);
    interval = pick('interval', interval).clamp(1, 30);
    retention = pick('retention', retention).clamp(1, 7);
    contextSize = pick('contextSize', contextSize).clamp(512, 8192);
    threads = pick('threads', threads).clamp(1, 8);
    maxTokens = pick('maxTokens', maxTokens).clamp(32, 1024);
    temperature = pick('temperature', temperature).clamp(0, 1.5);
    useAccelerator = pick('useAccelerator', useAccelerator);
  }

  void updateConfig({
    String? provider,
    String? apiUrl,
    String? apiModel,
    String? apiKey,
    bool? autoCollect,
    bool? notifications,
    bool? wifiOnly,
    bool? batterySafe,
    int? interval,
    int? retention,
    int? contextSize,
    int? threads,
    int? maxTokens,
    double? temperature,
    bool? useAccelerator,
  }) {
    if (provider != null) this.provider = provider;
    if (apiUrl != null) this.apiUrl = apiUrl.trim();
    if (apiModel != null) this.apiModel = apiModel.trim();
    if (apiKey != null) {
      this.apiKey = apiKey.trim();
      if (Platform.isAndroid)
        const FlutterSecureStorage()
            .write(key: 'vamjoke.apiKey', value: this.apiKey)
            .catchError((_) => null);
    }
    if (autoCollect != null) this.autoCollect = autoCollect;
    if (notifications != null) this.notifications = notifications;
    if (wifiOnly != null) this.wifiOnly = wifiOnly;
    if (batterySafe != null) this.batterySafe = batterySafe;
    if (interval != null) this.interval = interval;
    if (retention != null) this.retention = retention;
    if (contextSize != null) this.contextSize = contextSize;
    if (threads != null) this.threads = threads;
    if (maxTokens != null) this.maxTokens = maxTokens;
    if (temperature != null) this.temperature = temperature;
    if (useAccelerator != null) {
      this.useAccelerator = useAccelerator;
      // Backend switch needs a fresh engine on the next load.
      if (activeModel != null && !generating) unawaited(_disposeLocal());
    }
    _persist();
    _schedule();
    unawaited(detectAccelerators());
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 15), (_) async {
      final before = articles.length;
      await _prune();
      if (ready) {
        _readArticles();
        if (articles.length != before || autoCollect) notifyListeners();
      }
      if (autoCollect &&
          DateTime.now().difference(
                DateTime.tryParse(lastSync) ??
                    DateTime.fromMillisecondsSinceEpoch(0),
              ) >=
              Duration(days: interval)) {
        await sync();
      }
    });
  }

  bool _disposed = false;
  void disposeResources() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _debounce?.cancel();
    _idleTimer?.cancel();
    _idleTimer = null;
    _disposeLocal();
    if (_httpReady) _http.close();
    _db?.dispose();
    _db = null;
    super.dispose();
  }

  Article _rowArticle(Row r) => Article(
    id: r['id'] as String,
    title: r['title'] as String,
    url: r['url'] as String,
    source: r['source'] as String? ?? 'RSS',
    published: DateTime.fromMillisecondsSinceEpoch(r['published'] as int? ?? 0),
    created: DateTime.fromMillisecondsSinceEpoch(r['created'] as int),
    topic: r['topic'] as String? ?? 'Technology',
    summary: r['summary'] as String? ?? '',
  );
  void _readArticles() {
    articles = _db!
        .select(
          'SELECT * FROM articles ORDER BY COALESCE(published,created) DESC LIMIT 250',
        )
        .map(_rowArticle)
        .toList();
    saved = _db!
        .select('SELECT * FROM articles WHERE saved=1 ORDER BY created DESC')
        .map(_rowArticle)
        .toList();
    aiBriefs
      ..clear()
      ..addEntries(
        _db!
            .select('SELECT id, text FROM briefs')
            .map((r) => MapEntry(r['id'] as String, r['text'] as String)),
      );
    _applyFilters();
  }

  void _applyFilters() {
    final words = search.trim().toLowerCase();
    filtered = articles
        .where(
          (a) =>
              (topic == 'All' || a.topic == topic) &&
              (words.isEmpty ||
                  '${a.title} ${a.summary} ${a.source} ${a.topic}'
                      .toLowerCase()
                      .contains(words)),
        )
        .toList();
    notifyListeners();
  }

  void selectTopic(String value) {
    topic = value;
    _applyFilters();
  }

  void setSearch(String value) {
    search = value;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), _applyFilters);
  }

  Future<void> _saveTopics() async {
    _db!.execute('DELETE FROM topics');
    for (final t in topics) {
      _db!.execute('INSERT INTO topics VALUES(?,?,?,?)', [
        t.name,
        t.query,
        t.icon,
        t.enabled ? 1 : 0,
      ]);
    }
  }

  Future<void> _saveFeeds() async {
    _db!.execute('DELETE FROM feeds');
    for (final f in feeds) {
      _db!.execute('INSERT OR REPLACE INTO feeds VALUES(?,?,?,?)', [
        f.url,
        f.name,
        f.topic,
        f.enabled ? 1 : 0,
      ]);
    }
  }

  void toggleTopic(String name) {
    final i = topics.indexWhere((t) => t.name == name);
    if (i < 0) return;
    final t = topics[i];
    topics[i] = Topic(t.name, t.query, t.icon, enabled: !t.enabled);
    _saveTopics();
    notifyListeners();
  }

  void addTopic(String name, String query, {String icon = '#'}) {
    if (name.trim().isEmpty || query.trim().isEmpty) return;
    topics.removeWhere(
      (t) => t.name.toLowerCase() == name.trim().toLowerCase(),
    );
    topics.insert(0, Topic(name.trim(), query.trim(), icon, enabled: true));
    _saveTopics();
    notifyListeners();
  }

  void removeTopic(String name) {
    topics.removeWhere((t) => t.name == name);
    _saveTopics();
    notifyListeners();
  }

  void addFeed(String name, String url, String topic) {
    final parsed = Uri.tryParse(url.trim());
    if (name.trim().isEmpty ||
        !validUrl(url) ||
        parsed == null ||
        parsed.userInfo.isNotEmpty ||
        parsed.host.toLowerCase() == 'localhost' ||
        parsed.host.startsWith('127.') ||
        parsed.host.startsWith('192.168.') ||
        parsed.host.startsWith('10.') ||
        parsed.host.endsWith('.local') ||
        feeds.any((f) => f.url == url.trim())) {
      status = 'Enter a source name and a valid RSS/Atom HTTP(S) URL.';
      notifyListeners();
      return;
    }
    feeds.add(Feed(name: name.trim(), url: url.trim(), topic: topic));
    _saveFeeds();
    notifyListeners();
  }

  void toggleFeed(String url) {
    final i = feeds.indexWhere((f) => f.url == url);
    if (i < 0) return;
    final f = feeds[i];
    feeds[i] = Feed(
      name: f.name,
      url: f.url,
      enabled: !f.enabled,
      topic: f.topic,
    );
    _saveFeeds();
    notifyListeners();
  }

  void removeFeed(String url) {
    feeds.removeWhere((f) => f.url == url);
    _saveFeeds();
    notifyListeners();
  }

  Future<String?> _cachedGet(String url, {bool bypass = false}) async {
    if (_db == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch, key = url;
    final row = _db!.select('SELECT body,expires FROM cache WHERE key=?', [
      key,
    ]).firstOrNull;
    if (row != null && !bypass && (row['expires'] as int) > now) {
      _db!.execute('UPDATE cache SET used=? WHERE key=?', [now, key]);
      return row['body'] as String;
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null || (parsed.scheme != 'https' && parsed.scheme != 'http'))
      throw const FormatException('Invalid feed URL');
    if (parsed.userInfo.isNotEmpty ||
        parsed.host.toLowerCase() == 'localhost' ||
        parsed.host.startsWith('127.') ||
        parsed.host == '0.0.0.0' ||
        parsed.host.endsWith('.local') ||
        parsed.host.startsWith('10.') ||
        parsed.host.startsWith('192.168.') ||
        parsed.host == '169.254.169.254')
      throw const FormatException('Feed URL must be a public HTTP(S) address');
    final headers = {
      'User-Agent': 'VamjokeNews/1.0 (RSS reader; respectful caching)',
      'Accept':
          'application/rss+xml, application/atom+xml, application/xml, text/xml, */*',
      'If-Modified-Since': _setting('http-date:$key') ?? '',
      'If-None-Match': _unquote(_setting('http-etag:$key') ?? ''),
    }..removeWhere((_, value) => value.isEmpty);
    final response = await _http
        .get(parsed, headers: headers)
        .timeout(const Duration(seconds: 18));
    if (response.statusCode == 304 &&
        row != null &&
        (row['expires'] as int) >
            now - const Duration(days: 2).inMilliseconds) {
      _db!.execute('UPDATE cache SET expires=?,used=? WHERE key=?', [
        now + const Duration(hours: 8).inMilliseconds,
        now,
        key,
      ]);
      return row['body'] as String;
    }
    if (response.statusCode < 200 || response.statusCode >= 300)
      throw http.ClientException('Feed returned HTTP ${response.statusCode}');
    if (response.headers['last-modified'] != null)
      _setSetting('http-date:$key', response.headers['last-modified']);
    if (response.headers['etag'] != null)
      _setSetting('http-etag:$key', response.headers['etag']);
    if (response.bodyBytes.length > 6000000)
      throw const FormatException('Feed exceeds the 6 MB safety limit');
    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    // Avoid pinning an error page or HTML challenge in the cache.
    if (!text.contains('<rss') &&
        !text.contains('<feed') &&
        !text.contains('<rdf:RDF'))
      throw const FormatException('This URL did not return RSS or Atom');
    _db!.execute(
      'INSERT OR REPLACE INTO cache(key,body,expires,used) VALUES(?,?,?,?)',
      [key, text, now + const Duration(hours: 8).inMilliseconds, now],
    );
    return text;
  }

  List<Map<String, String>> _parseFeed(String body, Feed feed) {
    try {
      return _rssXml(body, feed);
    } catch (_) {
      return [];
    }
  }

  List<Map<String, String>> _rssXml(String raw, Feed feed) {
    String decode(String s) => s
        .replaceAll(RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>'), r'$1')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
          try {
            return String.fromCharCode(int.parse(m[1]!, radix: 16));
          } catch (_) {
            return '';
          }
        })
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
          try {
            return String.fromCharCode(int.parse(m[1]!));
          } catch (_) {
            return '';
          }
        });
    String tag(String s, String name) {
      final m = RegExp(
        '<$name(?:\\s[^>]*)?>([\\s\\S]*?)</$name>',
        caseSensitive: false,
      ).firstMatch(s);
      return m == null
          ? ''
          : decode(
              m[1]!
                  .replaceAll(RegExp(r'<[^>]+>'), ' ')
                  .replaceAll(RegExp(r'\s+'), ' ')
                  .trim(),
            );
    }

    String link(String s) {
      final m = RegExp(
        r'<link[^>]*href\s*=\s*["'
        ']([^"'
        ']+)',
        caseSensitive: false,
      ).firstMatch(s);
      return m?[1] ?? tag(s, 'link');
    }

    final chunks = raw
        .split(
          RegExp(
            r'<item(?:\s[^>]*)?>|<entry(?:\s[^>]*)?>',
            caseSensitive: false,
          ),
        )
        .skip(1);
    final out = <Map<String, String>>[];
    for (final s in chunks) {
      final title = tag(s, 'title'), url = link(s).trim();
      if (title.isEmpty || !validUrl(url)) continue;
      out.add({
        'title': title,
        'url': url,
        'summary': tag(s, 'description').isEmpty
            ? tag(s, 'summary').isEmpty
                  ? tag(s, 'content')
                  : tag(s, 'summary')
            : tag(s, 'description'),
        'published': tag(s, 'pubDate').isEmpty
            ? tag(s, 'published').isEmpty
                  ? tag(s, 'updated')
                  : tag(s, 'published')
            : tag(s, 'pubDate'),
        'source': tag(s, 'source'),
      });
      if (out.length >= 35) break;
    }
    return out;
  }

  /// The publisher name for a parsed item: its `<source>` tag when present,
  /// otherwise the feed name (or the publisher's domain for search results).
  String _itemSource(Map<String, String> item, String fallback) {
    final s = (item['source'] ?? '').trim();
    return s.isNotEmpty ? s : fallback;
  }

  /// A readable publisher name derived from an article URL, e.g. theverge.com.
  String _publisherFromUrl(Uri uri) {
    var host = uri.host.toLowerCase();
    if (host.startsWith('www.')) host = host.substring(4);
    if (host.isEmpty) return 'Web';
    final parts = host.split('.');
    if (parts.length >= 3 && (parts[0] == 'm' || parts[0] == 'amp')) {
      host = parts.sublist(1).join('.');
    }
    return host;
  }

  /// Guard against a sync that never settles (e.g. a platform HTTP call that
  /// hangs on a flaky mobile network). Without it [busy] stays true forever
  /// and every Sync tap is a silent no-op until the app is restarted.
  DateTime? _syncStarted;
  Future<void> sync({bool bypass = false, String? specificUrl}) async {
    // A previous sync that overran its hard limit is treated as dead so the
    // button can never be locked out for the rest of the session.
    if (busy &&
        _syncStarted != null &&
        DateTime.now().difference(_syncStarted!) > const Duration(minutes: 3)) {
      busy = false;
    }
    if (busy || !ready || _db == null) {
      if (!ready) status = 'Still starting up — try again in a moment.';
      notifyListeners();
      return;
    }
    busy = true;
    _syncStarted = DateTime.now();
    status = 'Collecting your topics · cached feeds refresh every 8 hours…';
    notifyListeners();
    var added = 0, failed = 0, found = 0, fromCache = 0;
    try {
      final selected = feeds
          .where(
            (f) => f.enabled && (specificUrl == null || f.url == specificUrl),
          )
          .toList();
      final enabledTopics = topics.where((t) => t.enabled).toList();
      if (selected.isEmpty && enabledTopics.isEmpty) {
        status = 'Enable a topic or a feed first.';
        return;
      }
      for (final f in selected) {
        try {
          final before = _db!.select('SELECT expires FROM cache WHERE key=?', [
            f.url,
          ]).firstOrNull;
          final text = await _cachedGet(f.url, bypass: bypass);
          if (text == null) continue;
          final cached =
              before != null &&
              (before['expires'] as int) >
                  DateTime.now().millisecondsSinceEpoch;
          if (cached) fromCache++;
          for (final item in _parseFeed(text, f)) {
            found++;
            final uri = Uri.tryParse(item['url']!) ?? Uri();
            if (!validUrl(uri.toString())) continue;
            final id = _id(storyKey(uri));
            final pub =
                DateTime.tryParse(item['published'] ?? '') ?? DateTime.now();
            _db!.execute(
              'INSERT OR IGNORE INTO articles(id,url,title,source,published,created,topic,summary) VALUES(?,?,?,?,?,?,?,?)',
              [
                id,
                cleanArticleUrl(uri.toString()),
                item['title']!,
                _itemSource(item, f.name),
                pub.millisecondsSinceEpoch,
                DateTime.now().millisecondsSinceEpoch,
                feedTopicFor(f, topics),
                item['summary']!,
              ],
            );
            if (_db!.updatedRows > 0) added++;
          }
        } catch (_) {
          failed++;
        }
      }
      // Google News RSS is a free, keyless search API; no model or API key needed.
      for (final t in enabledTopics) {
        final url =
            'https://news.google.com/rss/search?q=${Uri.encodeQueryComponent('${t.query} when:${retention}d')}&hl=en-US&gl=US&ceid=US:en';
        try {
          final text = await _cachedGet(url, bypass: bypass);
          if (text == null) continue;
          for (final item in _parseFeed(
            text,
            Feed(name: 'Google News', url: url, topic: t.name),
          )) {
            found++;
            final uri = Uri.tryParse(item['url']!);
            if (uri == null) continue;
            final title = item['title']!.replaceFirst(
              RegExp(r' - [^-]{2,40}$'),
              '',
            );
            final id = _id(storyKey(uri));
            final pub =
                DateTime.tryParse(item['published'] ?? '') ?? DateTime.now();
            _db!.execute(
              'INSERT OR IGNORE INTO articles(id,url,title,source,published,created,topic,summary) VALUES(?,?,?,?,?,?,?,?)',
              [
                id,
                uri.toString(),
                title,
                _itemSource(item, _publisherFromUrl(uri)),
                pub.millisecondsSinceEpoch,
                DateTime.now().millisecondsSinceEpoch,
                t.name,
                '',
              ],
            );
            if (_db!.updatedRows > 0) added++;
          }
        } catch (_) {
          failed++;
        }
      }
      final now = DateTime.now();
      _db!.execute('DELETE FROM cache WHERE expires < ?', [
        now.millisecondsSinceEpoch - const Duration(days: 2).inMilliseconds,
      ]);
      _db!.execute(
        'DELETE FROM cache WHERE key IN (SELECT key FROM cache ORDER BY used DESC LIMIT -1 OFFSET 48)',
      );
      await _prune();
      _readArticles();
      lastSync = now.toIso8601String();
      _setSetting('lastSync', lastSync);
      status = failed == 0
          ? 'Synced $added new of $found stories${fromCache > 0 ? ' · $fromCache cached feed${fromCache == 1 ? '' : 's'}' : ''}.'
          : 'Synced $added new stories. $failed source${failed == 1 ? '' : 's'} could not be reached; cached stories are still available.';
      if (notifications && added > 0) _notify(added);
    } catch (e) {
      status = 'Sync stopped safely: ${_human(e)}';
    } finally {
      busy = false;
      _syncStarted = null;
      notifyListeners();
    }
  }

  void _notify(int count) {
    if (syncCounter == 0) {
      syncCounter = DateTime.now().millisecondsSinceEpoch ~/ 1000 % 100000;
    }
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      plugin.show(
        ++syncCounter,
        'Vamjoke News',
        '$count new ${count == 1 ? 'story is' : 'stories are'} waiting in your digest.',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'vamjoke_digest',
            'Digest ready',
            channelDescription: 'Local notifications after a news sync',
            importance: Importance.defaultImportance,
          ),
        ),
      );
    } catch (_) {
      /* Optional notification channel. */
    }
  }

  String _id(String input) {
    var hash = 0xcbf29ce484222325;
    for (final c in utf8.encode(input)) {
      hash = (hash ^ c) * 0x100000001b3;
    }
    return hash.toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }

  Future<void> _prune({bool force = false}) async {
    if (_db == null) return;
    final last = int.tryParse(_setting('pruned') ?? '0') ?? 0,
        now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - last < const Duration(hours: 3).inMilliseconds) return;
    final cutoff = now - Duration(days: retention).inMilliseconds;
    _db!.execute('DELETE FROM articles WHERE saved=0 AND created < ?', [
      cutoff,
    ]);

    _setSetting('pruned', now);
  }

  void toggleSaved(Article a) {
    final exists =
        _db!.select('SELECT saved FROM articles WHERE id=?', [
          a.id,
        ]).firstOrNull !=
        null;
    if (!exists) {
      _db!.execute(
        'INSERT OR IGNORE INTO articles(id,url,title,source,published,created,topic,summary,saved) VALUES(?,?,?,?,?,?,?,?,1)',
        [
          a.id,
          a.url,
          a.title,
          a.source,
          a.published.millisecondsSinceEpoch,
          a.created.millisecondsSinceEpoch,
          a.topic,
          a.summary,
        ],
      );
    } else {
      _db!.execute('UPDATE articles SET saved=1-saved WHERE id=?', [a.id]);
    }
    _readArticles();
    notifyListeners();
  }

  bool isSaved(Article a) => saved.any((s) => s.id == a.id);
  void removeArticle(Article a) {
    _db!.execute('DELETE FROM articles WHERE id=?', [a.id]);
    _readArticles();
    notifyListeners();
  }

  /// The AI-written brief for a story, if one has been generated.
  String aiBriefFor(Article a) => aiBriefs[a.id] ?? '';

  void setAiBrief(Article a, String value) {
    final text = value.trim();
    if (text.isEmpty) return;
    aiBriefs[a.id] = text;
    _db!.execute(
      'INSERT OR REPLACE INTO briefs(id, text, created) VALUES(?,?,?)',
      [a.id, text, DateTime.now().millisecondsSinceEpoch],
    );
    notifyListeners();
  }

  Future<void> clearOld({bool includingSaved = false}) async {
    _db!.execute(
      includingSaved
          ? 'DELETE FROM articles'
          : 'DELETE FROM articles WHERE saved=0',
    );
    _readArticles();
    status = includingSaved
        ? 'All articles cleared.'
        : 'Old articles cleared. Saved stories are safe.';
    notifyListeners();
  }

  /// Re-scans the models folder. Public so tests can observe how the app
  /// classifies a file without going through the file picker.
  Future<void> scanModelsForTesting() => _scanModels();

  Future<void> _scanModels() async {
    final list = <LocalModel>[];
    final directory = Directory(p.join(_support!.path, 'models'));
    await directory.create(recursive: true);
    await for (final file in directory.list()) {
      final lower = file.path.toLowerCase();
      if (file is! File) continue;
      // Leave half-finished imports/downloads alone; the next run resumes them
      // instead of presenting a truncated file as a loadable model.
      if (lower.endsWith('.importing') || lower.endsWith('.part')) continue;
      if (!lower.endsWith('.gguf')) continue;
      final length = await file.length();
      // Tiny .gguf files are still listed (and flagged) so a truncated
      // download is visible instead of silently missing.
      list.add(LocalModel(file.path, p.basename(file.path), length));
    }
    list.sort((a, b) => a.name.compareTo(b.name));
    models = list;
    if (activeModel != null && !models.any((m) => m.path == activeModel))
      activeModel = null;
    await _refreshModelInfo();
  }

  /// Parse the GGUF header of every imported model so the UI can show what a
  /// file actually is (architecture, size, quant) and flag unusable files.
  Future<void> _refreshModelInfo() async {
    for (final model in models) {
      final info = await GgufHeader.read(model.path);
      model.info = info;
      model.problem = _modelProblem(model, info);
      model.note = _modelNote(info);
    }
    final active = models.where((m) => m.path == activeModel).firstOrNull;
    if (active != null && active.problem != null) {
      engineSupport = active.problem!.reason;
      modelState = active.problem!.title;
    }
    notifyListeners();
  }

  /// Returns a human-readable problem when [model] cannot be loaded, or null
  /// when the file looks loadable.
  ///
  /// The bar for a hard failure is deliberately low: only things llama.cpp
  /// cannot possibly recover from are reported here. Architecture and
  /// quantization are *not* blockers — llama.cpp owns that decision and will
  /// say so itself if it cannot run the model. An earlier version rejected
  /// any file whose architecture was missing from a hand-written list, which
  /// blocked valid `qwen35` and `gemma4` models outright.
  ModelProblem? _modelProblem(LocalModel model, GgufHeader? info) {
    if (model.bytes < GgufHeader.minimumBytes) {
      return const ModelProblem(
        'Truncated or empty model file',
        'The file is only a few bytes long, so it cannot contain model weights. The download or copy was interrupted; import it again.',
      );
    }
    if (info == null || info.magic != 'GGUF') {
      return const ModelProblem(
        'Not a GGUF model',
        'This file does not start with the GGUF header. It is not a llama.cpp model — re-download or re-convert it.',
      );
    }
    if (!info.isGguf) {
      return ModelProblem(
        'Unsupported GGUF version',
        'This file is GGUF v${info.version}. The bundled runtime reads GGUF v2–v4; older files may still load.',
      );
    }
    return null;
  }

  /// A short, non-blocking note about a model that may still work.
  ///
  /// This is advisory only: it never prevents loading. It exists so the user
  /// understands a model that the app cannot describe in detail (unknown
  /// architecture, unusual quantization) instead of seeing a silent import.
  String? _modelNote(GgufHeader? info) {
    if (info == null || info.magic != 'GGUF') return null;
    final arch = info.architecture ?? '';
    if (arch.isEmpty) {
      return 'No architecture metadata in the header; the runtime will '
          'determine the model type itself.';
    }
    if (!supportedArchitectures.contains(arch)) {
      return 'Architecture “$arch” is not in the runtime’s known list. It may '
          'still load — the runtime has the final say.';
    }
    final fileType = info.fileType;
    if (fileType != null && fileType > 28) {
      return 'Quantization type $fileType is newer than the app’s list. It may '
          'still load — the runtime has the final say.';
    }
    return null;
  }

  /// Tries to load the selected model right away so the user gets feedback
  /// immediately instead of only when they first ask a question.
  Future<void> loadModel() async {
    if (generating || busy) return;
    final path = activeModel;
    if (path == null) {
      status = 'Import or download a GGUF model first.';
      notifyListeners();
      return;
    }
    final model = models.where((m) => m.path == path).firstOrNull;
    if (model?.problem != null) {
      modelState = model!.problem!.title;
      engineSupport = model.problem!.reason;
      status = '${model.problem!.title}. ${model.problem!.reason}';
      notifyListeners();
      return;
    }
    busy = true;
    status = 'Loading ${p.basename(path)}…';
    notifyListeners();
    try {
      await _localSession();
      status = 'Model loaded and ready for offline chat.';
    } catch (e) {
      status = _human(e);
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> downloadModel(String name, String url) async {
    if (busy || generating) return;
    final directory = Directory(p.join(_support!.path, 'models'));
    await directory.create(recursive: true);
    final target = p.join(directory.path, name), temp = '$target.part';
    if (File(target).existsSync()) {
      status = 'That model is already imported.';
      notifyListeners();
      return;
    }
    busy = true;
    status = 'Downloading $name · starting…';
    notifyListeners();
    try {
      var complete = false;
      for (var attempt = 1; attempt <= 2 && !complete; attempt++) {
        try {
          await _downloadTo(url, temp, name);
          complete = true;
        } on _InterruptedDownload {
          if (attempt == 2) {
            throw const FormatException(
              'The download kept stopping early. Check your connection and try again.',
            );
          }
          status = 'Download of $name was interrupted; retrying…';
          notifyListeners();
        }
      }
      final file = File(temp);
      final info = await GgufHeader.read(temp);
      if (info == null || !info.isGguf) {
        await file.delete();
        throw const FormatException(
          'Downloaded file is not GGUF. Nothing was installed.',
        );
      }
      await file.rename(target);
      await _scanModels();
      activeModel = target;
      provider = 'local';
      _persist();
      status =
          'Downloaded $name (${info.summary}). Ready for offline chat; model loads on first use.';
    } catch (e) {
      try {
        if (File(temp).existsSync()) await File(temp).delete();
      } catch (_) {}
      status = 'Download stopped: ${_human(e)}';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Streams [url] into [temp]. A partially written file is kept on an
  /// interruption so the retry can resume from the last byte.
  Future<void> _downloadTo(String url, String temp, String name) async {
    final existing = File(temp).existsSync() ? await File(temp).length() : 0;
    final request = http.Request('GET', Uri.parse(url))
      ..headers['User-Agent'] = 'VamjokeNews/1.0';
    if (existing > 0) request.headers['Range'] = 'bytes=$existing-';
    final response = await _http
        .send(request)
        .timeout(const Duration(seconds: 30));
    final resuming = response.statusCode == 206 && existing > 0;
    if (response.statusCode != 200 && !resuming) {
      await response.stream.drain<void>();
      throw http.ClientException(
        'Download returned HTTP ${response.statusCode}',
      );
    }
    if (!resuming) await File(temp).delete();
    final total = resuming
        ? existing + (response.contentLength ?? 0)
        : (response.contentLength ?? 0);
    if (total > 12 * 1024 * 1024 * 1024)
      throw const FormatException('Download exceeds the 12 GB limit.');
    final sink = File(temp).openWrite(mode: resuming ? FileMode.append : FileMode.write);
    var bytes = resuming ? existing : 0, lastTick = DateTime.now();
    try {
      await for (final chunk in response.stream) {
        bytes += chunk.length;
        if (bytes > 12 * 1024 * 1024 * 1024) {
          throw const FormatException('Download exceeded the 12 GB limit.');
        }
        sink.add(chunk);
        if (DateTime.now().difference(lastTick).inMilliseconds > 350) {
          status =
              'Downloading $name · ${(bytes / 1048576).toStringAsFixed(1)} MB${total > 0 ? ' / ${(total / 1048576).toStringAsFixed(1)} MB' : ''}';
          lastTick = DateTime.now();
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();
      // A short body means the connection dropped mid-file. Keep the bytes
      // and signal the caller to resume.
      if (total > 0 && bytes < total) throw const _InterruptedDownload();
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      rethrow;
    }
  }

  /// The private folder every imported model is stored in.
  ///
  /// The directory is created on demand: an import must never assume a
  /// previous scan ran. On Android the folder can be missing when the app
  /// booted with a partial setup (SQLite/keystore error) or after the OS
  /// cleared app storage — importing then failed with "cannot open file ...
  /// No such file or directory", which surfaced to the user as "the GGUF file
  /// could not be opened".
  Future<Directory> _modelsDir() async {
    final dir = Directory(p.join(_support!.path, 'models'));
    await dir.create(recursive: true);
    return dir;
  }

  /// Sanitises a picked file name into a safe file name for app storage.
  static String _safeModelName(String name) =>
      p.basename(name).replaceAll(RegExp(r'[^a-zA-Z0-9._ -]'), '_');

  /// Imports picked GGUF file(s) into private app storage.
  ///
  /// Every picked file is copied (a split model is picked as a set of
  /// shards), verified to be a GGUF container, then listed and loaded.
  Future<void> importModel() async {
    if (busy) return;
    try {
      // Accept a range of model extensions, not just `.gguf`. Some tools
      // export with `.gguf.part`, `.gguf.tmp` or `.bin`/`.safetensors`
      // names, and the picker filter was hiding perfectly loadable files.
      final result = await (testFilePicker ?? FilePicker.platform).pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'gguf',
          'gguf3',
          'gguf2',
          'ggml',
          'bin',
        ],
        // Multiple selection lets the user import every shard of a split
        // GGUF in one go; llama.cpp needs the whole set to load it.
        allowMultiple: true,
        withData: false,
      );
      final picked = result?.files ?? const <PlatformFile>[];
      if (picked.isEmpty) return;
      for (final f in picked) {
        if (f.size > 12 * 1024 * 1024 * 1024) {
          status =
              'Choose a GGUF under 12 GB. Tiny quantized models are recommended.';
          notifyListeners();
          return;
        }
        if (f.path == null && f.bytes == null) {
          status =
              'The file picker did not provide access to this model. Copy it to app storage and try again.';
          notifyListeners();
          return;
        }
      }
      busy = true;

      // A single picked shard is only useful with its siblings: on desktop
      // the rest sit next to the file, on Android the picker only copies the
      // picked file into its cache so the user must pick every shard.
      var files = List<PlatformFile>.of(picked);
      if (files.length == 1 && files.first.path != null) {
        final siblings = await _splitSiblingsFor(files.first.path!);
        if (siblings.isNotEmpty) {
          for (final s in siblings) {
            if (p.basename(s) == p.basename(files.first.path!)) continue;
            files.add(
              PlatformFile(
                name: p.basename(s),
                path: s,
                size: File(s).lengthSync(),
              ),
            );
          }
        }
      }
      final skipped = <String>[];
      final imported = <String>[];
      var done = 0;
      for (final file in files) {
        done++;
        status =
            files.length > 1
                ? 'Importing GGUF $done/${files.length}: ${file.name}…'
                : 'Importing GGUF into private app storage…';
        notifyListeners();
        try {
          final target = await _importPickedFile(file);
          imported.add(target);
          // The picker kept a cached copy of the picked file; it is not
          // needed once the model lives in app storage and only bloats the
          // system cache (Android "Cache" can grow to hundreds of MB).
          await _cleanupPickerCopy(file.path);
        } on FormatException catch (e) {
          if (files.length == 1) rethrow;
          // With several files picked, a non-GGUF extra (e.g. a README)
          // should not abort the real model import.
          skipped.add('${file.name}: ${e.message}');
        }
      }
      if (imported.isEmpty) {
        throw FormatException(
          skipped.isEmpty
              ? 'No GGUF file could be imported.'
              : 'No GGUF file could be imported (${skipped.first}).',
        );
      }
      await _scanModels();
      // Prefer the first shard of a split model when several were imported.
      var target = imported.first;
      for (final path in imported) {
        if (splitGgufShardIndex(path) == 1) {
          target = path;
          break;
        }
      }
      activeModel = target;
      final model = models.where((m) => m.path == target).firstOrNull;
      if (model?.problem != null) {
        status =
            'Imported ${p.basename(target)}, but it cannot run: ${model!.problem!.title}. ${model.problem!.reason}';
        modelState = model.problem!.title;
      } else {
        final what =
            imported.length > 1
                ? '${imported.length} shards'
                : 'Model imported';
        status =
            '$what (${model?.info?.summary ?? p.basename(target)}). Loading it…';
        modelState = 'Ready to load';
        // loadModel() refuses to start while an import is in flight, so the
        // import must be marked finished before loading. (It used to call
        // loadModel() while busy was still true, so an imported model was
        // listed but never actually loaded or used.)
        busy = false;
        notifyListeners();
        await loadModel();
      }
    } catch (e) {
      status = 'Import failed safely: ${_human(e)}';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Copies one picked file into the private models folder and checks that
  /// it really is a GGUF container. Returns the final path.
  Future<String> _importPickedFile(PlatformFile file) async {
    final dir = await _modelsDir();
    final name = _safeModelName(file.name);
    final target = p.join(dir.path, name);
    final temp = '$target.importing';
    var copied = 0;
    RandomAccessFile? output;
    try {
      // Re-importing the same file replaces the old copy safely via rename.
      output = await File(temp).open(mode: FileMode.write);
      if (file.path != null) {
        final source = File(file.path!);
        if (!await source.exists()) {
          throw const FormatException(
            'The file the picker handed over is no longer there. On phones the '
            'system can clear the picker cache when storage is low — pick the '
            'model again.',
          );
        }
        final input = await source.open();
        try {
          const chunk = 2 * 1024 * 1024;
          while (true) {
            final bytes = await input.read(chunk);
            if (bytes.isEmpty) break;
            await output.writeFrom(bytes);
            copied += bytes.length;
            if (copied > 12 * 1024 * 1024 * 1024) {
              throw const FormatException('Choose a GGUF under 12 GB.');
            }
            if (copied % (16 * 1024 * 1024) < chunk) {
              status =
                  'Importing GGUF · ${(copied / 1048576).toStringAsFixed(0)} MB copied…';
              notifyListeners();
            }
          }
        } finally {
          await input.close();
        }
      } else if (file.bytes != null) {
        await output.writeFrom(file.bytes!);
        copied = file.bytes!.length;
      } else {
        throw const FormatException('Could not read the selected GGUF.');
      }
      await output.flush();
      await output.close();
      output = null;
      // Accept the file and let llama.cpp decide what it can run.
      //
      // The only thing rejected here is a file that is not a GGUF container
      // at all (wrong magic) or is too small to hold weights. Architecture,
      // quantization and metadata completeness are deliberately NOT
      // checked: an earlier version rejected any file whose architecture
      // was missing from a hand-written list, which blocked valid `qwen35`
      // and `gemma4` models before the runtime ever saw them.
      final info = await GgufHeader.read(temp);
      if (copied < GgufHeader.minimumBytes) {
        throw FormatException(
          'This file is only $copied bytes, too small to be a model. The '
          'download or copy was interrupted — import it again.',
        );
      }
      if (info == null || info.magic != 'GGUF') {
        // Spell out what was actually found so the user can tell a
        // truncated download from a wrong file type.
        final head = await _readHeadBytes(temp, 8);
        final seen = head.isEmpty ? 'an empty file' : '\u201c${_printable(head)}\u201d';
        throw FormatException(
          'This file is not a GGUF model: it starts with $seen instead of '
          'the GGUF header. If this is a split model, import every shard; '
          'if it was just downloaded, download it again.',
        );
      }
      await File(temp).rename(target);
      return target;
    } catch (_) {
      await output?.close();
      try {
        if (await File(temp).exists()) await File(temp).delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Removes the cached copy the file picker made of a picked file.
  ///
  /// The picker copies every picked file into the app cache
  /// (`cacheDir/file_picker/<timestamp>/<name>` on Android). Keeping that
  /// copy after the model has been imported into app storage wastes hundreds
  /// of megabytes. Only files that live under a `file_picker` folder are
  /// removed, so a user's own file (Windows desktop) is never touched.
  Future<void> _cleanupPickerCopy(String? pickedPath) async {
    if (pickedPath == null) return;
    try {
      final normalized = pickedPath.replaceAll('\\', '/');
      // Android/iOS copies live in `.../file_picker/<timestamp>/<name>`.
      if (!normalized.contains('/file_picker/')) return;
      final file = File(pickedPath);
      if (await file.exists()) await file.delete();
      // The pick sits in its own per-pick folder: remove it when empty now.
      final parent = file.parent;
      if (p.basename(parent.path) != 'file_picker' &&
          parent.existsSync() &&
          parent.listSync().isEmpty) {
        await parent.delete();
      }
    } catch (_) {
      /* Cache cleanup must never fail the import. */
    }
  }

  /// Finds the sibling shards of a split GGUF next to [path].
  ///
  /// llama.cpp loads a split model from its prefix and discovers the shards
  /// itself, but every shard must already be in the same folder. When the
  /// user picks one shard we look for the rest next to it and import them
  /// together.
  Future<List<String>> _splitSiblingsFor(String path) async {
    final prefix = splitGgufPrefix(path);
    final count = splitGgufShardCount(path);
    if (prefix == null || count == null || count < 2) return const [];
    final dir = Directory(p.dirname(path));
    if (!dir.existsSync()) return const [];
    final wanted = <String>{};
    for (var i = 1; i <= count; i++) {
      wanted.add(
        '$prefix-${i.toString().padLeft(5, '0')}-of-${count.toString().padLeft(5, '0')}.gguf',
      );
    }
    final found = <String>[];
    try {
      await for (final entity in dir.list()) {
        if (entity is File && wanted.contains(p.basename(entity.path))) {
          found.add(entity.path);
        }
      }
    } catch (_) {
      return const [];
    }
    // Only treat it as a split model when every shard is present.
    if (found.length < count) return const [];
    found.sort();
    return found;
  }

  /// Reads the first [n] bytes of a file, for diagnostics.
  Future<List<int>> _readHeadBytes(String path, int n) async {
    try {
      final f = File(path);
      if (!await f.exists()) return const [];
      final raf = await f.open();
      try {
        final bytes = await raf.read(n);
        return bytes;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return const [];
    }
  }

  /// Renders bytes as printable text so a bad header can be shown to the
  /// user instead of a wall of numbers.
  static String _printable(List<int> bytes) {
    final out = StringBuffer();
    for (final b in bytes) {
      if (b >= 0x20 && b < 0x7f) {
        out.writeCharCode(b);
      } else {
        out.write('.');
      }
    }
    return out.toString();
  }

  Future<void> removeModel(LocalModel model) async {
    if (generating) return;
    if (activeModel == model.path) await _disposeLocal();
    models.removeWhere((m) => m.path == model.path);
    if (activeModel == model.path) {
      activeModel = null;
      modelState = 'No model loaded';
    }
    try {
      await File(model.path).delete();
    } catch (_) {
      /* File may be managed elsewhere. */
    }
    status = 'Model removed from Vamjoke News.';
    notifyListeners();
  }

  void chooseModel(LocalModel model) {
    if (generating) return;
    if (activeModel != model.path) {
      // Switching models: drop the previous engine so its RAM is freed and
      // the next question starts the new model cleanly.
      unawaited(_disposeLocal());
    }
    activeModel = model.path;
    if (model.problem != null) {
      modelState = model.problem!.title;
      engineSupport = model.problem!.reason;
    } else {
      modelState = 'Ready to load on demand';
      engineSupport = '';
    }
    notifyListeners();
  }

  LlamaEngine? _engine;
  EngineSession? _session;
  String? _enginePath;
  Future<EngineSession>? _loading;
  String _engineBackend = 'CPU';

  /// Last native failure reason (e.g. unsupported CPU op) to show once.
  String? _nativeError;

  // ---------------------------------------------------------------------------
  // Engine tuning
  // ---------------------------------------------------------------------------

  /// Context window actually requested from llama.cpp. Phone budgets and very
  /// small models are clamped so a 512-token model or a 2 GB device does not
  /// fail to allocate the KV cache.
  int get effectiveContext {
    var ctx = contextSize.clamp(512, 8192);
    final model = models.where((m) => m.path == activeModel).firstOrNull;
    final info = model?.info;
    final trained = info?.contextLength;
    if (trained != null && trained > 0 && ctx > trained) ctx = trained;
    final params = info?.blockCount != null && info?.embeddingLength != null
        ? info!.blockCount! * info.embeddingLength! * info.embeddingLength! * 12
        : null;
    if (params != null && params <= 800000000) {
      // Sub-1B models rarely need more than 4k and allocate faster with less.
      if (ctx > 4096) ctx = 4096;
    }
    if (Platform.isAndroid && ctx > 2048 && (params == null || params > 2000000000)) {
      ctx = 2048;
    }
    return ctx;
  }

  /// Threads used for prefill/decode. `batterySafe` caps at 2 so the phone
  /// stays cool; otherwise the configured value is used, capped at the core
  /// count reported by Dart.
  int get effectiveThreads {
    final cores = Platform.numberOfProcessors;
    final configured = batterySafe ? min(2, threads) : threads;
    final n = configured.clamp(1, cores < 1 ? 1 : cores);
    return n < 1 ? 1 : n;
  }

  /// Number of layers to offload to an accelerator (Hexagon NPU / OpenCL on
  /// Android, or a GPU when one is reported). `-1` means "all layers" — the
  /// runtime keeps unsupported layers on CPU.
  int get _gpuLayers {
    if (!useAccelerator || !acceleratorAvailable) return 0;
    if (!_probeDone) return -1;
    return (_hexagonSeen || _openClSeen) ? -1 : 0;
  }
  bool _probeDone = false;

  /// Probe the native runtime for accelerators without loading a model.
  /// Runs in a short-lived isolate so the main thread never touches the
  /// native library. Results drive [_gpuLayers] and the settings diagnostics.
  Future<void> detectAccelerators() async {
    if (!acceleratorAvailable || _probeDone) return;
    try {
      final names = await _probeBackendsOnce(_nativeLibraryPath());
      if (names != null) _applyDevices(names);
    } catch (_) {
      // Without a usable library the probe is unavailable; treat as CPU only.
      _probeDone = true;
    }
    notifyListeners();
  }

  void _applyDevices(List<String> names) {
    final lower = names.map((n) => n.toLowerCase()).toList();
    _hexagonSeen = lower.any((n) => n.contains('htp') || n.contains('hexagon'));
    _openClSeen = lower.any((n) => n.contains('opencl') || n.contains('gpu'));
    _probeDone = true;
  }

  /// True when the loaded runtime reported something other than a plain CPU
  /// device (Hexagon HTP, OpenCL, Metal, ...).
  bool get isUsingAccelerator =>
      _engine != null && _engineBackend != 'CPU' && _gpuLayers != 0;

  Future<void> _disposeLocal() async {
    final session = _session;
    final engine = _engine;
    _session = null;
    _engine = null;
    _enginePath = null;
    _engineBackend = 'CPU';
    try {
      await session?.dispose();
    } catch (_) {}
    try {
      await engine?.dispose();
    } catch (_) {}
  }

  /// The Windows build ships llama.cpp's DLLs in a `runtime` folder next to
  /// the executable; Android bundles them inside the app (llama_cpp_dart AAR).
  String? _nativeLibraryPath() {
    final testLib = testRuntimeLibrary;
    if (testLib != null) return testLib;
    if (!Platform.isWindows) return null;
    final dir = p.join(p.dirname(Platform.resolvedExecutable), 'runtime');
    final lib = p.join(dir, 'llama.dll');
    if (!File(lib).existsSync()) {
      throw const FormatException(
        'Native Windows runtime is missing. Reinstall Vamjoke News.',
      );
    }
    return lib;
  }

  /// Loads the selected GGUF once. Concurrent callers share the same future,
  /// so a double tap cannot spawn two engines.
  Future<EngineSession> _localSession() async {
    final existing = _session;
    if (existing != null && _enginePath == activeModel) return existing;
    if (_loading == null) {
      final fut = _loadLocal();
      _loading = fut;
      // Observe the future so a failed load is reported by the caller only
      // (never as an unhandled async error).
      fut.then(
        (_) {
          if (identical(_loading, fut)) _loading = null;
        },
        onError: (Object _) {
          if (identical(_loading, fut)) _loading = null;
        },
      );
    }
    return _loading!;
  }

  Future<EngineSession> _loadLocal() async {
    final path = activeModel;
    if (path == null || !File(path).existsSync()) {
      throw const FormatException(
        'Import and select a GGUF model in Settings first.',
      );
    }
    // Fail fast when the native runtime is missing instead of waiting for a
    // worker isolate that will never come up (e.g. an unsupported platform).
    if (testRuntimeLibrary == null &&
        !Platform.isAndroid &&
        !Platform.isWindows) {
      throw const FormatException(
        'On-device GGUF runs on Android and Windows builds only.',
      );
    }
    final model = models.where((m) => m.path == path).firstOrNull;
    if (model?.problem != null) {
      throw FormatException('${model!.problem!.title}. ${model.problem!.reason}');
    }
    // A split GGUF must be loaded by its *prefix*, not by an individual
    // shard: llama.cpp discovers the remaining shards and the index file
    // itself when given `model` for `model-00001-of-00003.gguf`.
    final loadPath = splitGgufPrefix(path) ?? path;
    await _disposeLocal();
    final threadsUsed = effectiveThreads;
    final ctx = effectiveContext;
    final layers = _gpuLayers;
    final where = layers != 0 ? 'accelerator' : 'CPU';
    final header = models.where((m) => m.path == path).firstOrNull?.info;
    // q8_0 KV halves memory vs f16 but needs both head dimensions to be a
    // multiple of the 32-value quant block. A model whose head is narrower
    // (or odd) is rejected by llama.cpp at context creation, so skip the
    // quantized cache up front instead of failing the load.
    final quantizedKv = kvCacheTypeAllowed(header);
    modelState = 'Loading GGUF with $where · $threadsUsed threads · $ctx ctx…';
    notifyListeners();
    try {
      final engineHandle = await LlamaEngine.spawn(
        libraryPath: _nativeLibraryPath(),
        modelParams: ModelParams(
          path: loadPath,
          gpuLayers: layers,
          useMmap: true,
          useMlock: false,
        ),
        contextParams: ContextParams(
          nCtx: ctx,
          nBatch: 256,
          nUbatch: 64,
          nSeqMax: 1,
          nThreads: threadsUsed,
          nThreadsBatch: threadsUsed,
          // q8_0 KV halves memory vs f16, and generally needs FlashAttention;
          // let the runtime choose and fall back to f16 in the retry below.
          typeK: quantizedKv ? KvCacheType.q8_0 : KvCacheType.f16,
          typeV: quantizedKv ? KvCacheType.q8_0 : KvCacheType.f16,
          flashAttn: quantizedKv ? FlashAttention.auto : FlashAttention.off,
          opOffload: layers != 0,
        ),
      ).timeout(const Duration(seconds: 120));
      if (engineHandle.devices.isNotEmpty) {
        _applyDevices(engineHandle.devices.map((d) => d.name).toList());
      }
      final session = await engineHandle.createSession();
      _engine = engineHandle;
      _session = session;
      _enginePath = path;
      _engineBackend = engineHandle.primaryAcceleratorName ?? 'CPU';
      _nativeError = null;
      modelState =
          'Local GGUF · ${p.basename(path)} · $_engineBackend · $ctx ctx';
      notifyListeners();
      unawaited(_probeEngineSupport(engineHandle));
      return session;
    } catch (e) {
      await _disposeLocal();
      if (retryableLoadError(e)) {
        // Retry once with the most conservative context settings: some
        // models/backends reject quantized KV (e.g. when a head dimension is
        // not a multiple of the quant block), flash-attention, or larger
        // batches. `nSeqMax` is pinned to 1 here: the library default may be
        // higher and some builds reject it.
        try {
          final engineHandle = await LlamaEngine.spawn(
            libraryPath: _nativeLibraryPath(),
            modelParams: ModelParams(
              path: loadPath,
              gpuLayers: 0,
              useMmap: true,
              useMlock: false,
            ),
            contextParams: ContextParams(
              nCtx: min(ctx, 2048),
              nBatch: 64,
              nUbatch: 32,
              nSeqMax: 1,
              nThreads: threadsUsed,
              nThreadsBatch: threadsUsed,
              typeK: KvCacheType.f16,
              typeV: KvCacheType.f16,
              flashAttn: FlashAttention.off,
              opOffload: false,
            ),
          ).timeout(const Duration(seconds: 120));
          final session = await engineHandle.createSession();
          _engine = engineHandle;
          _session = session;
          _enginePath = path;
          _engineBackend = 'CPU';
          _nativeError = null;
          modelState = 'Local GGUF · ${p.basename(path)} · CPU (safe mode)';
          notifyListeners();
          return session;
        } catch (_) {
          // Safe-mode attempt failed too; the original error is reported.
        }
      }
      modelState = 'Could not load this GGUF';
      _nativeError = _human(e);
      notifyListeners();
      throw FormatException(
        'This GGUF could not be loaded on this device: $_nativeError',
      );
    }
  }

  /// Whether q8_0 KV cache can be used for a model with this header.
  ///
  /// llama.cpp rejects a quantized K or V cache when the head dimension is
  /// not a multiple of the quant block (32 for q8_0): "K cache type q8_0 with
  /// block size 32 does not divide n_embd_head_k=8". Typical 7B–70B models
  /// have 128-wide heads and are fine; tiny/experimental models with 8-wide
  /// heads are not. When the header does not state the head dimensions we
  /// optimistically say yes and let the runtime's own check (and the retry)
  /// decide.
  @visibleForTesting
  static bool kvCacheTypeAllowed(GgufHeader? header) {
    if (header == null) return true;
    final k = header.headDimension, v = header.valueDimension;
    if (k != null && k % 32 != 0) return false;
    if (v != null && v % 32 != 0) return false;
    return true;
  }

  /// Whether an error is worth one conservative retry (f16 KV cache, no
  /// flash-attention, small batches, CPU only) rather than a hard failure.
  ///
  /// The library strips llama.cpp's own log line from the exception, so the
  /// error text is usually just "llama_init_from_model returned null". A
  /// failed context creation is therefore always worth one retry with the
  /// conservative settings above.
  @visibleForTesting
  static bool retryableLoadError(Object e) {
    final s = e.toString().toLowerCase();
    if (s.contains('out of memory') || s.contains('failed to allocate')) {
      return true;
    }
    if (s.contains('kv') || s.contains('flash') || s.contains('batch')) {
      return true;
    }
    if (s.contains('cache type') || s.contains('cache')) return true;
    if (s.contains('divide') || s.contains('block size')) return true;
    if (s.contains('unsupported') || s.contains('not supported')) return true;
    // Context creation returned null: the conservative f16/no-flash settings
    // are the next thing to try.
    if (s.contains('llama_init_from_model') ||
        s.contains('failed to create context') ||
        s.contains('failed to initialize')) {
      return true;
    }
    return false;
  }

  /// After a successful load, query the native runtime from a short-lived
  /// worker so the settings page can say which backends the build offers
  /// (Hexagon NPU / OpenCL on Snapdragon, CPU on everything else). This is
  /// informational only: the model is already running on [_engineBackend].
  Future<void> _probeEngineSupport(LlamaEngine engine) async {
    try {
      final devices = engine.devices
          .map((d) => '${d.name} (${d.type.name})')
          .toList();
      final info = LlamaVersion.systemInfo();
      final hexagon = devices.any(
        (d) => d.toLowerCase().contains('htp') || d.toLowerCase().contains('hexagon'),
      );
      final gpu = devices.any(
        (d) => d.toLowerCase().contains('opencl') || d.toLowerCase().contains('gpu'),
      );
      final backend = engine.primaryAcceleratorName ?? 'CPU';
      engineSupport = [
        'Backend: $backend',
        if (hexagon) 'Hexagon NPU: available',
        if (gpu) 'OpenCL GPU: available',
        if (!hexagon && !gpu) 'Accelerators: none (CPU only on this build)',
        if (devices.isNotEmpty) 'Devices: ${devices.join(', ')}',
        if (info.isNotEmpty) info,
      ].join('\n');
      notifyListeners();
    } catch (_) {
      /* Diagnostic only. */
    }
  }

  Future<void> unloadModel() async {
    if (generating) return;
    await _disposeLocal();
    modelState = 'No model loaded';
    status = 'Model unloaded. RAM and CPU released.';
    notifyListeners();
  }

  /// Unload the model after a short idle period so the CPU stays cool between
  /// questions. The next question transparently reloads it (mmap makes this fast).
  void _scheduleIdleUnload() {
    _idleTimer?.cancel();
    if (!batterySafe) return;
    _idleTimer = Timer(const Duration(seconds: 150), () {
      if (!generating && _preferLocal) unloadModel();
    });
  }

  Timer? _idleTimer;

  String _stripThink(String text) => text.replaceAll(
    RegExp(r'<think>.*?</think>', dotAll: true),
    '',
  ).trim();

  String _promptTemplate(String prompt, String family) {
    if (family == 'qwen')
      return '<|im_start|>system\nYou are Vamjoke, a concise, accurate local assistant.<|im_end|>\n<|im_start|>user\n$prompt<|im_end|>\n<|im_start|>assistant\n';
    if (family == 'gemma')
      return '<start_of_turn>user\n$prompt<end_of_turn>\n<start_of_turn>model\n';
    if (family == 'llama')
      return '<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\nYou are Vamjoke, a concise local assistant.<|eot_token|><|start_header_id|>user<|end_header_id|>\n\n$prompt<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n';
    if (family == 'mistral')
      return '[INST] You are Vamjoke, a concise local assistant. $prompt [/INST]';
    return '<|im_start|>user\n$prompt<|im_end|>\n<|im_start|>assistant\n';
  }

  String _family() {
    final n = (activeModel ?? '').toLowerCase();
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

  /// Builds the prompt for a single-shot local task (digest or chess move).
  ///
  /// Uses the model's own chat template when the runtime exposes one; if the
  /// chat-template call fails the hand-written family template is used.
  Future<String> _buildPrompt(
    EngineSession session,
    LlamaEngine engineHandle, {
    required String system,
    required String user,
  }) async {
    final messages = <ChatMessage>[
      ChatMessage.system(system),
      ChatMessage.user(user),
    ];
    var input = _promptTemplate('$system\n\n$user', _family());
    var rendered = false;
    if (engineHandle.modelChatTemplate != null &&
        engineHandle.modelChatTemplate!.isNotEmpty) {
      try {
        input = await engineHandle.renderChat(messages, addAssistant: true);
        rendered = true;
      } catch (_) {
        rendered = false;
      }
    }
    if (!rendered) {
      final family = _family();
      final sentinel = switch (family) {
        'gemma' => KnownChatTemplates.gemma,
        'llama' => KnownChatTemplates.llama3,
        'mistral' => KnownChatTemplates.mistral,
        'phi' => KnownChatTemplates.phi3,
        'deepseek' => KnownChatTemplates.deepseek,
        _ => KnownChatTemplates.chatml,
      };
      try {
        input = await engineHandle.renderChat(
          messages,
          templateOverride: sentinel,
          addAssistant: true,
        );
      } catch (_) {
        /* Keep the hand-written _promptTemplate fallback. */
      }
    }
    return input;
  }

  /// Runs the local model once and returns the generated text.
  ///
  /// If the prompt overflows the context the session is rebuilt and the prompt
  /// is cut roughly in half; a model that emits nothing at all is retried once
  /// with the plain family template (some GGUFs carry a chat template that the
  /// runtime renders into an empty prompt).
  Future<String> _localComplete(
    String prompt, {
    required String purpose,
    required int maxOut,
    required bool stream,
    SamplerParams? sampler,
    bool plain = false,
  }) async {
    final output = StringBuffer();
    Future<void> runOnce(String input, int limit) async {
      final session = await _localSession();
      final engineHandle = _engine!;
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
            maxTokens: limit,
            sampler: sampler ??
                SamplerParams(
                  temperature: temperature,
                  topK: 40,
                  topP: .92,
                  minP: .05,
                  repeatPenalty: 1.1,
                  penaltyLastN: 64,
                ),
            shiftPolicy: engineHandle.canShift
                ? ContextShiftPolicy.auto
                : ContextShiftPolicy.off,
          )
          .listen(
            (event) {
              if (stopRequested) {
                sub?.cancel();
                finish();
                return;
              }
              if (event is TokenEvent) {
                output.write(event.text);
                written++;
                // Repaint the chat bubble at ~15 fps, not per token: a
                // notifyListeners per token stalls the UI on long answers.
                final now = DateTime.now().millisecondsSinceEpoch;
                if (stream && now - lastUi >= 66) {
                  lastUi = now;
                  streamStatus = output.toString();
                  notifyListeners();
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
      await done.future;
      await sub.cancel();
      if (written == 0 && !stopRequested) {
        throw const FormatException(
          'The model produced no text. It may be too small for this task, or the prompt exceeded its context.',
        );
      }
    }

    var attempt = 0;
    while (true) {
      attempt++;
      final session = await _localSession();
      final engineHandle = _engine!;
      final messages = <ChatMessage>[
        ChatMessage.system(
          'You are Vamjoke, a concise, accurate local assistant. Answer in the user\'s language. If you do not know, say so.',
        ),
        ChatMessage.user(prompt),
      ];
      // attempt 1: chat template as the model declares it; attempt 2: the
      // plain family template (the model's own template may render to an
      // empty prompt); attempt 3: bare user text.
      String input;
      if (plain) {
        input = prompt;
      } else if (attempt == 1) {
        input = await _buildPrompt(
          session,
          engineHandle,
          system: messages.first.content,
          user: prompt,
        );
      } else if (attempt == 2) {
        input = _promptTemplate(prompt, _family());
      } else {
        input = prompt;
      }
      final budget = effectiveContext;
      // Rough guard: ~3.5 bytes per token; trim a huge prompt before the
      // native tokenizer rejects the whole request.
      if (input.length > budget * 3) {
        input = input.substring(0, budget * 3);
      }
      try {
        await runOnce(input, maxOut);
      } catch (e) {
        final msg = e.toString().toLowerCase();
        final contextFull =
            msg.contains('context') ||
            msg.contains('n_ctx') ||
            msg.contains('exceed') ||
            msg.contains('too long') ||
            msg.contains('no text');
        if (stopRequested) rethrow;
        if (contextFull && attempt < 3) {
          // Context overflow: unload and reload with a fresh session, then
          // retry with the prompt cut roughly in half.
          await _disposeLocal();
          output.clear();
          continue;
        }
        if (msg.contains('no text') && attempt < 3) {
          output.clear();
          continue;
        }
        rethrow;
      }
      // Retry once when the model produced nothing readable (e.g. only
      // template tokens).
      if (_stripThink(output.toString()).trim().isEmpty && attempt < 3) {
        output.clear();
        continue;
      }
      final text = _stripThink(output.toString()).trim();
      if (text.isEmpty) {
        throw const FormatException(
          'The model produced no text. It may be too small for this task, or the prompt exceeded its context.',
        );
      }
      return text;
    }
  }

  /// Makes the configured provider (local GGUF or online) answer [prompt].
  ///
  /// [purpose] is passed through for diagnostics; [tokenLimit], [temp] and
  /// [stream] tune the request. The whole call is serialised: a second
  /// request while one is generating fails fast instead of interleaving.
  Future<String> _complete(
    String prompt, {
    required String purpose,
    int? tokenLimit,
    bool stream = false,
    double? temp,
    bool plain = false,
  }) async {
    if (generating)
      throw const FormatException(
        'Another response is still generating. Stop it first.',
      );
    // Priority: an uploaded local GGUF always wins. The online API is only
    // used when no usable local model is installed (or nothing is installed
    // and the user explicitly picked the API provider).
    final useLocal = _preferLocal;
    // Validate the configuration *before* entering the busy state so a missing
    // key or model name fails instantly instead of flashing "generating".
    if (useLocal) {
      if (activeModel == null || !File(activeModel!).existsSync())
        throw const FormatException(
          'Import and select a GGUF model in Settings first.',
        );
    } else {
      final endpoint = safeApiEndpoint(apiUrl);
      if (endpoint == null)
        throw const FormatException(
          'Use an HTTPS OpenAI-compatible chat completions URL. Localhost HTTP is allowed.',
        );
      final endpointHost = Uri.parse(endpoint).host;
      final localHost =
          endpointHost == 'localhost' || endpointHost == '127.0.0.1';
      if (apiKey.isEmpty && !localHost)
        throw const FormatException(
          'Add your online provider API key in Settings.',
        );
      if (apiModel.isEmpty)
        throw const FormatException('Enter an online model name in Settings.');
    }
    generating = true;
    stopRequested = false;
    _pending.clear();
    streamStatus = useLocal ? 'Thinking locally…' : 'Contacting provider…';
    notifyListeners();
    try {
      if (useLocal) {
        final text = await _localComplete(
          prompt,
          purpose: purpose,
          maxOut: tokenLimit ?? maxTokens,
          stream: stream,
          plain: plain,
          sampler: SamplerParams(
            temperature: temp ?? temperature,
            topK: 40,
            topP: .92,
            minP: .05,
            repeatPenalty: 1.1,
            penaltyLastN: 64,
          ),
        );
        _scheduleIdleUnload();
        return text;
      }
      final endpoint = safeApiEndpoint(apiUrl)!;
      final req = http.Request('POST', Uri.parse(endpoint))
        ..headers.addAll({
          'Content-Type': 'application/json',
          if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
          'Accept': stream ? 'text/event-stream' : 'application/json',
        })
        ..body = jsonEncode({
          'model': apiModel,
          'messages': [
            {
              'role': 'system',
              'content': 'You are Vamjoke, a concise, accurate assistant.',
            },
            {'role': 'user', 'content': prompt},
          ],
          'temperature': temp ?? temperature,
          'max_tokens': tokenLimit ?? maxTokens,
          'stream': stream,
        });
      final resp = await _http.send(req).timeout(const Duration(seconds: 120));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.stream.drain<void>();
        throw http.ClientException('Provider error ${resp.statusCode}');
      }
      if (!stream) {
        final body = await resp.stream.bytesToString().timeout(
          const Duration(seconds: 60),
        );
        final text = _extractChat(jsonDecode(body));
        if (text.isEmpty)
          throw const FormatException('The provider returned no text.');
        return text;
      }
      final output = StringBuffer();
      await for (final line
          in resp.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (stopRequested) break;
        if (!line.startsWith('data:')) continue;
        final chunk = line.substring(5).trim();
        if (chunk == '[DONE]') break;
        final data = jsonDecode(chunk) as Map<String, dynamic>;
        final delta =
            (data['choices'] as List?)?.firstOrNull?['delta']?['content'];
        if (delta is String) {
          output.write(delta);
          _pending.write(delta);
          streamStatus = output.toString();
          notifyListeners();
        }
      }
      return output.toString().trim();
    } finally {
      generating = false;
      streamStatus = null;
      _pending.clear();
      notifyListeners();
    }
  }
  String _extractChat(dynamic d) {
    if (d is! Map) return '';
    final content =
        (d['choices'] as List?)?.firstOrNull?['message']?['content'];
    if (content is String) return content.trim();
    if (content is List)
      return content.whereType<Map>().map((x) => x['text'] ?? '').join().trim();
    return '';
  }

  void stopGeneration() {
    stopRequested = true;
    notifyListeners();
  }

  Future<void> sendChat(String input) async {
    final text = input.trim();
    if (text.isEmpty || generating) return;
    chat.add({'role': 'user', 'content': text});
    _db!.execute('INSERT INTO messages(role,content,created) VALUES(?,?,?)', [
      'user',
      text,
      DateTime.now().millisecondsSinceEpoch,
    ]);
    notifyListeners();
    try {
      // Only the newest message is sent. Older turns are dropped on purpose:
      // a 0.5B–3B model loses track of the question when the transcript is
      // pasted into the prompt, and a long transcript also overflows the
      // little context these phones can afford.
      final prompt =
          '$text\n\n(Reply briefly and directly. If you do not know, say so.)';
      final answer = await _complete(prompt, purpose: 'chat', stream: true);
      if (answer.isNotEmpty) {
        chat.add({'role': 'assistant', 'content': answer});
        _db!.execute(
          'INSERT INTO messages(role,content,created) VALUES(?,?,?)',
          ['assistant', answer, DateTime.now().millisecondsSinceEpoch],
        );
      }
    } catch (e) {
      chat.add({
        'role': 'assistant',
        'content': 'I could not answer: ${_human(e)}',
      });
    } finally {
      // `_complete` toggles this on entry and clears it in its own finally;
      // mirror it here so an early throw (e.g. a missing API key) can never
      // leave the chat stuck in "generating" forever.
      generating = false;
      streamStatus = null;
    }
    notifyListeners();
  }

  /// The AI "daily horizon": one short briefing across the current top
  /// stories, written by the configured model. Stored so it survives restarts.
  String horizonBrief = '';
  String horizonBriefAt = '';
  Future<void> summarizeHorizon() async {
    if (generating) return;
    if (articles.isEmpty) {
      status = 'Sync some stories first — then the AI can brief you.';
      notifyListeners();
      return;
    }
    try {
      final top = articles
          .take(8)
          .map((a) => '- ${a.title} (${a.source})')
          .join('\n');
      final answer = await _complete(
        'You are the editor of a personal news digest called Horizon. '
        'Write one short briefing of 4–6 sentences for the reader, in their '
        'language, based only on these headlines. Group related stories, '
        'say what matters and why, and do not invent facts or links.\n\n'
        'Headlines:\n$top',
        purpose: 'horizon',
        tokenLimit: 220,
        temp: .2,
      );
      if (answer.isNotEmpty) {
        horizonBrief = answer;
        horizonBriefAt = DateTime.now().toIso8601String();
        _setSetting('horizonBrief', horizonBrief);
        _setSetting('horizonBriefAt', horizonBriefAt);
        status = 'Horizon brief is ready.';
      }
    } catch (e) {
      status = 'Horizon brief unavailable: ${_human(e)}';
    }
    notifyListeners();
  }

  Future<void> summarize(Article a) async {
    if (generating) return;
    try {
      final answer = await _complete(
        'Summarize this story in at most three plain sentences. Do not add facts that are not in the excerpt. Title: ${a.title}\nSource: ${a.source}\nExcerpt: ${a.summary.take(4000)}',
        purpose: 'digest',
        tokenLimit: 150,
        temp: .15,
      );
      if (answer.isNotEmpty) {
        setAiBrief(a, answer);
        status = 'Story summarized.';
      }
    } catch (e) {
      status = 'Summary unavailable: ${_human(e)}';
    }
    notifyListeners();
  }

  Future<void> newChat() async {
    if (generating) return;
    chat.clear();
    _db!.execute('DELETE FROM messages');
    status = 'Started a fresh private conversation.';
    notifyListeners();
  }

  /// Whether an uploaded GGUF model is available (first priority for every
  /// AI feature: chat, horizon brief, chess).
  bool get hasLocalModel {
    final path = _localPath;
    return path != null && File(path).existsSync();
  }

  /// Whether AI features currently run on the uploaded GGUF (true) or fall
  /// back to the online API (false).
  bool get usesLocalAi => _preferLocal;

  /// The GGUF path to use: the selected model if usable, otherwise the first
  /// usable one that is installed.
  String? get _localPath {
    if (activeModel != null && File(activeModel!).existsSync()) return activeModel;
    final usable = models.where((m) => m.problem == null);
    return usable.isEmpty ? null : usable.first.path;
  }

  /// Local GGUF wins whenever one is uploaded; otherwise the online provider
  /// (when configured).
  bool get _preferLocal => hasLocalModel || provider == 'local';

  /// Whether a chatbot is configured (local GGUF, or online API as fallback).
  bool get aiConfigured => _preferLocal
      ? hasLocalModel
      : apiKey.isNotEmpty && apiUrl.isNotEmpty && apiModel.isNotEmpty;

  /// Makes sure a usable local model is selected and loaded, loading the
  /// first usable one if none was chosen yet. Returns when the model is
  /// loaded (or failed to load; the caller's next step reports the error).
  /// Only when no GGUF is installed may the online API be used instead.
  Future<void> ensureModelReady() async {
    if (!hasLocalModel) return;
    if (activeModel == null) {
      final usable = models.where((m) => m.problem == null).toList();
      if (usable.isEmpty) return;
      chooseModel(usable.first);
    }
    try {
      await _localSession();
    } catch (_) {
      /* loadModel/_complete reports the failure to the user */
    }
  }

  /// Last chess move source: 'model' when the GGUF/online model picked it,
  /// 'engine' when the built-in minimax had to step in.
  String chessSource = 'engine';
  String chessLastMove = '';
  String chessModelReply = '';

  Future<void> chessMove(String uci, {bool model = false}) async {
    if (game.over) return;
    if (!game.playText(uci)) return;
    chessReply = model
        ? 'Choosing a reply with the model…'
        : 'Your move. White plays first.';
    notifyListeners();
    if (!game.over) await _aiChess();
  }

  /// Asks the configured model for a move. The built-in engine is only a
  /// fallback when the model cannot answer or suggests an illegal move.
  Future<void> _aiChess() async {
    final legal = game.legalMoves();
    if (legal.isEmpty) return;
    final fallback = game.bestMove(depth: 2) ?? legal.first.uci;
    var chosen = fallback;
    var usedModel = false;
    if (aiConfigured) {
      final options =
          legal.take(24).map((m) => '${m.uci} (${m.san})').join(', ');
      final prompt =
          'You are playing a chess game as Black. Position (FEN): ${game.fen}\n'
          'Choose exactly one move from this legal list: $options\n'
          'Answer with only the move in UCI notation (for example e7e5).';
      try {
        // The model only has to pick one of the listed legal moves; the reply
        // is matched back to the list and an illegal suggestion is ignored.
        // We read the reply as plain text (no chat template): the tiny chat
        // models on phones otherwise answer with an empty or templated reply.
        final reply = await _completePlain(
          prompt,
          tokenLimit: 16,
          temp: 0,
        );
        chessModelReply = reply;
        final picked = game.chooseFromModel(reply);
        if (picked != null) {
          chosen = picked;
          usedModel = true;
        }
      } catch (_) {
        usedModel = false;
      }
    }
    if (!game.playText(chosen)) {
      chosen = fallback;
      usedModel = false;
      if (!game.playText(chosen)) return;
    }
    chessSource = usedModel ? 'model' : 'engine';
    chessLastMove = chosen;
    chessReply = game.over
        ? game.outcome
        : usedModel
        ? 'Model played ${game.history.last}. Your move.'
        : 'Engine played ${game.history.last}. Your move.';
    notifyListeners();
  }

  /// Like [_complete] but for short, plain-text answers (chess moves): the
  /// prompt is sent as bare text without a chat template, which is what the
  /// small local models answer most reliably.
  Future<String> _completePlain(
    String prompt, {
    int? tokenLimit,
    double? temp,
  }) => _complete(
    prompt,
    purpose: 'chess',
    tokenLimit: tokenLimit,
    temp: temp,
    plain: true,
  );

  void newChessGame() {
    if (generating) return;
    game.reset();
    chessReply = 'Fresh board. White plays first.';
    notifyListeners();
  }
}

extension on String {
  String take(int n) => length <= n ? this : substring(0, n);
}

/// Names of the ggml devices the bundled runtime exposes (CPU, HTP0,
/// OpenCL0, ...). Run inside [Isolate.run].
List<String>? _probeBackendsInIsolate(String? libraryPath) {
  try {
    LlamaLibrary.load(path: libraryPath ?? LlamaLibrary.defaultFileName());
    return LlamaBackends.list().map((d) => d.name).toList();
  } catch (_) {
    return null;
  }
}

Future<List<String>?> _probeBackendsOnce(String? libraryPath) =>
    Isolate.run(() => _probeBackendsInIsolate(libraryPath));
