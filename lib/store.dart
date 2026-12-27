/// Vamjoke News application store.
///
/// A thin, UI-facing facade over the V2 services. It keeps the public surface
/// the screens already use (and that the v1.5 tests pin down) while the work
/// is delegated to focused components:
///
///  * [VamjokeDatabase]     – SQLite with versioned migrations, backups, FTS5
///  * [FeedParser] + adapters – RSS/Atom/HN/GitHub/Google News collection
///  * [RagService] / [ContextManager] – retrieval and bounded prompt context
///  * [AiService] + providers – local GGUF by default, online only on opt-in
///  * [NotificationService] / [SyncScheduler] – digests and periodic sync
///
/// Everything stays on the device unless the user explicitly configures an
/// online provider or search key.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:llama_cpp_dart/llama_cpp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' show Database, Row;

import 'core/background/sync_scheduler.dart';
import 'core/database/database.dart';
import 'core/database/sqlite_bundle.dart';
import 'core/models.dart';
import 'core/networking/safe_http.dart';
import 'core/notifications/notification_service.dart';
import 'core/security/secret_store.dart';
import 'core/utilities/text.dart';
import 'chess.dart';
import 'domain.dart';
import 'gguf.dart';
import 'runtime_arch.dart';
import 'services/ai/ai_service.dart';
import 'services/ai/common/provider.dart';
import 'services/ai/local/llama_engine_adapter.dart';
import 'services/ai/local/llama_engine_adapter.dart' as llama_engine show kvCacheTypeAllowed, retryableLoadError;
import 'services/ai/local/local_gguf_provider.dart';
import 'services/ai/online/openai_compatible_provider.dart';
import 'services/chess/pawn.dart';
import 'services/news/adapters.dart';
import 'services/news/feed_parser.dart';
import 'services/rag/context_manager.dart';
import 'services/rag/rag_service.dart';
import 'services/rag/scoring.dart';
import 'services/search/search_service.dart';

export 'core/models.dart' show Topic, Feed, Article, Briefing, Conversation, SyncRecord, suggestedFeeds, suggestions;
export 'gguf.dart';
export 'services/ai/local/llama_engine_adapter.dart' show kvCacheTypeAllowed, retryableLoadError;

String truncateText(String s, int n) => s.length <= n ? s : '${s.substring(0, n)}…';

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

/// Architectures the bundled llama.cpp runtime can load (discovered at
/// runtime; informational only — llama.cpp has the final say).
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
  OnlinePreset('OpenAI', 'https://api.openai.com/v1/chat/completions', 'gpt-4o-mini', 'Official OpenAI API'),
  OnlinePreset('Groq', 'https://api.groq.com/openai/v1/chat/completions', 'llama-3.1-8b-instant', 'Very fast, free tier'),
  OnlinePreset('OpenRouter', 'https://openrouter.ai/api/v1/chat/completions', 'qwen/qwen-2.5-7b-instruct', 'Many models, free options'),
  OnlinePreset('Together AI', 'https://api.together.xyz/v1/chat/completions', 'meta-llama/Llama-3.1-8B-Instruct-Turbo', 'Hosted open models'),
  OnlinePreset('Ollama (localhost)', 'http://localhost:11434/v1/chat/completions', 'qwen2.5:3b', 'Local server, no key needed'),
];

/// Live web-search provider choices (all optional, none on by default).
const searchProviders = <String, String>{
  'none': 'Off — local news only',
  'brave': 'Brave Search',
  'tavily': 'Tavily',
  'custom': 'Custom JSON endpoint',
};

class AppStore extends ChangeNotifier {
  /// Compatibility: the GGUF KV-cache sanity check (v1.5 exposed it as a
  /// static helper on the store; tests still call it that way).
  static bool kvCacheTypeAllowed(GgufHeader? header) => llama_engine.kvCacheTypeAllowed(header);

  /// Compatibility: which llama.cpp load errors are worth retrying with a
  /// more conservative configuration.
  static bool retryableLoadError(Object e) => llama_engine.retryableLoadError(e);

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
  /// of the bundled runtime.
  final String? testRuntimeLibrary;

  VamjokeDatabase? _database;
  Database get _db => _database!.db;
  String _bootError = '';
  Directory? _support, _cache;
  http.Client? _httpClient;
  bool _httpReady = false;
  http.Client get _http => _httpClient!;
  bool ready = false, busy = false, generating = false, demo = false;

  /// Opt-in hardware acceleration (Hexagon NPU / OpenCL) for local GGUF
  /// models. Off by default.
  bool useAccelerator = false;

  /// Human-readable summary of the last engine probe (backends/devices).
  String engineSupport = '';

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
  Timer? _debounce;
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

  // Services -----------------------------------------------------------------
  late final RagService rag;
  late final LocalGgufProvider _localProvider;
  OpenAiCompatibleProvider? _onlineProvider;
  AiService? _aiService;
  AiService get ai => _aiService!;
  final NotificationService notifier = NotificationService();
  final SecretStore secrets = SecretStore();
  SyncScheduler? _scheduler;

  /// Last failed sync message per source URL (for the Sources screen).
  final Map<String, String> feedErrors = {};

  // V2 state ------------------------------------------------------------------
  List<Conversation> conversations = [];
  String? activeConversationId;
  String conversationSummary = '';
  List<Briefing> briefings = [];
  List<SyncRecord> syncHistory = [];
  final Map<String, String> notes = {};
  final Set<String> bookmarkedIds = {};
  bool searching = false;
  String searchStatus = '';
  List<WebResult> webResults = [];
  final List<SearchOutcome> searchHistory = [];
  String diagnosticsReport = '';
  bool showOnboarding = false;
  String searchProvider = 'none';
  String searchApiKey = '';
  String searchEndpoint = '';
  bool onlineConsent = false;

  Future<void> _init() async {
    try {
      _support = supportOverride ?? await getApplicationSupportDirectory();
      await _support!.create(recursive: true);
      Directory docs;
      try {
        docs = documentsOverride ?? await getTemporaryDirectory();
      } catch (_) {
        docs = _support!;
      }
      _cache = Directory(p.join(docs.path, 'vamjoke-cache'));
      try {
        await _cache!.create(recursive: true);
      } catch (_) {
        _cache = _support;
      }
      // Android/Windows have no system SQLite: load the bundled copy first.
      final bundled = await BundledSqlite.ensureLoaded(_support!);
      if (Platform.isAndroid || Platform.isWindows) {
        if (!bundled) {
          throw StateError(
            'The SQLite database library could not be loaded'
            '${BundledSqlite.lastError == null ? '' : ': ${BundledSqlite.lastError}'}',
          );
        }
      }
      final database = VamjokeDatabase(p.join(_support!.path, 'vamjoke.db'));
      await database.open(backupDir: Directory(p.join(_support!.path, 'backups')));
      _database = database;
      rag = RagService(database);
      _httpClient = testHttp ?? http.Client();
      _httpReady = true;
      final raw = _setting('config');
      if (raw != null) {
        try {
          _decodeConfig(jsonDecode(raw));
        } catch (_) {
          /* keep defaults on a malformed config */
        }
      }
      horizonBrief = _setting('horizonBrief') ?? '';
      horizonBriefAt = _setting('horizonBriefAt') ?? '';
      topics = database
          .select('SELECT * FROM topics ORDER BY rowid')
          .map((r) => Topic(r['name'] as String, r['query'] as String? ?? '', r['icon'] as String? ?? '#', enabled: r['enabled'] == 1))
          .toList();
      if (topics.isEmpty) {
        topics = List.of(suggestions);
        await _saveTopics();
      }
      feeds = database.select('SELECT * FROM feeds ORDER BY rowid').map(_rowFeed).toList();
      if (feeds.isEmpty) {
        feeds = List.of(suggestedFeeds);
        await _saveFeeds();
      }
      _loadConversations(legacy: true);
      _loadBriefings();
      _loadBookmarks();
      _loadHistory();
      game = ChessGame();
      await _scanModels();
      _readArticles();
      await _prune(force: true);
      await detectAccelerators();
      // Secrets: Android/Windows use the OS keystore; development platforms
      // keep them in memory only, unless an older build stored one in settings.
      apiKey = await secrets.read('online');
      if (apiKey.isEmpty) {
        // Migrate a key an older build stored in the plain settings table.
        final legacyKey = _setting('apiKey') ?? '';
        if (legacyKey.isNotEmpty) {
          apiKey = legacyKey;
          await secrets.write('online', legacyKey);
          _db.execute('DELETE FROM settings WHERE k=?', ['apiKey']);
        }
      }
      onlineConsent = _setting('onlineConsent') == 'true' || _setting('onlineConsent') == '1';
      searchProvider = _setting('searchProvider') ?? 'none';
      searchEndpoint = _setting('searchEndpoint') ?? '';
      searchApiKey = await secrets.read('search');
      if (searchApiKey.isEmpty) {
        final legacy = _setting('searchApiKey') ?? '';
        if (legacy.isNotEmpty) {
          searchApiKey = legacy;
          await secrets.write('search', legacy);
          _db.execute('DELETE FROM settings WHERE k=?', ['searchApiKey']);
        }
      }
      _configureProviders();
      _localProvider = LocalGgufProvider(
        resolvedPath: () => _localPath,
        headerOf: () => models.where((m) => m.path == activeModel).firstOrNull?.info,
        settings: _runtimeSettings(),
        nativeLibraryPath: _nativeLibraryPath,
        requireNativePlatform: testRuntimeLibrary == null,
      )..onState = (state) {
          modelState = state;
        };
      _localProvider.onSupport = (text) {
        engineSupport = text;
      };
      _aiService = AiService(local: _localProvider, online: _onlineProvider);
      _scheduler = SyncScheduler(onTick: _onSchedulerTick)..start();
      showOnboarding = _setting('onboardingDone') != 'true';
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

  Feed _rowFeed(Row row) => Feed(
        name: row['name'] as String? ?? 'Feed',
        url: row['url'] as String,
        enabled: (row['enabled'] as int? ?? 1) == 1,
        topic: row['topic'] as String? ?? 'Technology',
        category: row['category'] as String? ?? '',
        priority: row['priority'] as int? ?? 1,
        intervalMinutes: row['interval_minutes'] as int? ?? 120,
        reliability: (row['reliability'] as num?)?.toDouble() ?? 0.5,
        kind: row['kind'] as String? ?? 'rss',
        lastOk: _dateFrom(row['last_ok']),
        lastError: row['last_error'] as String?,
      );

  static DateTime? _dateFrom(Object? v) =>
      v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;

  // Error text ----------------------------------------------------------------
  static String _errText(Object e) {
    final s = e.toString().replaceFirst(
        RegExp(r'^(FormatException|Exception|StateError|ProviderException|ClientException|DatabaseException): '), '');
    return s.length > 600 ? '${s.substring(0, 600)}…' : s;
  }

  String _human(Object e) {
    final s = _errText(e);
    final lower = s.toLowerCase();
    if (lower.contains('socketexception') || lower.contains('clientexception')) {
      return 'You appear to be offline. Saved stories and local models still work.';
    }
    if (lower.contains('timeout') || lower.contains('timed out')) return 'The request timed out. Try again.';
    if (s.contains('401') || s.contains('403')) return 'The provider rejected the API key or request permissions.';
    if (s.contains('429')) return 'The provider is rate limiting requests. Try again later.';
    final engine = humanizeEngineError(e);
    if (engine != s) return engine;
    return s.length > 220 ? '${s.substring(0, 220)}…' : s;
  }

  // Settings ------------------------------------------------------------------
  String? _setting(String key) => _database?.getSetting(key);
  String _unquote(String value) =>
      value.length >= 2 && value.startsWith('"') && value.endsWith('"') ? value.substring(1, value.length - 1) : value;
  void _setSetting(String key, Object? value) =>
      _database?.setSetting(key, value is String ? value : jsonEncode(value));

  void _persist() {
    if (_database == null) return;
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
    retention = pick('retention', retention).clamp(1, 14);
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
    final wasEmpty = this.apiKey.isEmpty;
    if (apiKey != null) {
      this.apiKey = apiKey.trim();
      unawaited(secrets.write('online', this.apiKey));
      // Typing a key for the first time is an explicit opt-in to the online
      // provider; the user can switch back to Local at any time.
      if (wasEmpty && this.apiKey.isNotEmpty && provider == 'local' && this.apiModel.isNotEmpty) {
        provider = 'openai';
      }
      // The key never goes into the settings table / database: on desktop
      // it is read back from the keystore on the next launch.
      if (_database != null) {
        _db.execute('DELETE FROM settings WHERE k=?', ['apiKey']);
      }
    }
    if (autoCollect != null) this.autoCollect = autoCollect;
    if (notifications != null) this.notifications = notifications;
    if (wifiOnly != null) this.wifiOnly = wifiOnly;
    if (batterySafe != null) this.batterySafe = batterySafe;
    if (interval != null) this.interval = interval.clamp(1, 30);
    if (retention != null) this.retention = retention.clamp(1, 14);
    if (contextSize != null) this.contextSize = contextSize.clamp(512, 8192);
    if (threads != null) this.threads = threads.clamp(1, 8);
    if (maxTokens != null) this.maxTokens = maxTokens.clamp(32, 1024);
    if (temperature != null) this.temperature = temperature.clamp(0, 1.5);
    if (useAccelerator != null) {
      this.useAccelerator = useAccelerator;
      if (activeModel != null && !generating) unawaited(_localProvider.unload());
    }
    _configureProviders();
    _persist();
    unawaited(detectAccelerators());
  }

  /// Whether the online provider is fully configured (key, model, endpoint).
  bool get onlineConfigured {
    final online = _onlineProvider;
    if (online == null) return false;
    final safe = SafeHttp.safeEndpoint(apiUrl, allowLocalhost: true);
    if (safe == null) return false;
    final h = Uri.parse(safe).host;
    final local = h == 'localhost' || h == '127.0.0.1';
    return apiModel.trim().isNotEmpty && (apiKey.isNotEmpty || local);
  }

  /// Whether any AI engine can answer right now.
  bool get aiConfigured => _preferLocal ? hasLocalModel : onlineConfigured;

  void _configureProviders() {
    final online = OpenAiCompatibleProvider(
      client: _http,
      endpoint: apiUrl,
      model: apiModel,
      apiKey: apiKey,
    );
    _onlineProvider = online;
    if (_aiService != null) {
      _aiService!.online = online;
    }
  }

  LlamaRuntimeSettings _runtimeSettings() => LlamaRuntimeSettings(
        contextSize: contextSize,
        threads: threads,
        batterySafe: batterySafe,
        acceleratorEnabled: useAccelerator && acceleratorAvailable,
        acceleratorProbed: _probeDone || !acceleratorAvailable,
        temperature: temperature,
        maxTokens: maxTokens,
      );

  /// App data folder (database, models, backups) — null before init.
  String? get supportDirectory => _support?.path;

  /// Schema / SQLite / FTS5 details of the open database.
  DatabaseInfo? get databaseInfo => _database?.info();

  /// Creates a consistent copy of the database in `<support>/backups`.
  Future<String?> createBackup() async {
    try {
      final path = await _database?.createBackup();
      status = path == null ? 'Backup failed.' : 'Backup saved: ${p.basename(path)}';
      notifyListeners();
      return path;
    } catch (e) {
      status = 'Backup failed: ${_human(e)}';
      notifyListeners();
      return null;
    }
  }

  /// Runs SQLite's `PRAGMA integrity_check` and reports the result in [status].
  bool runIntegrityCheck() {
    try {
      final ok = _database?.checkIntegrity() ?? false;
      status = ok ? 'Database check: ok' : 'Database check found a problem. A backup was kept.';
      notifyListeners();
      return ok;
    } catch (e) {
      status = 'Database check failed: ${_human(e)}';
      notifyListeners();
      return false;
    }
  }

  /// Runs SQLite's `PRAGMA integrity_check`; true when the database is sound.
  bool integrityOk() {
    try {
      return _database?.checkIntegrity() ?? false;
    } catch (_) {
      return false;
    }
  }

  // Lifecycle -----------------------------------------------------------------
  bool _disposed = false;
  void disposeResources() {
    if (_disposed) return;
    _disposed = true;
    _scheduler?.stop();
    _debounce?.cancel();
    unawaited(_localProvider.dispose());
    if (_httpReady) _http.close();
    _database?.close();
    _database = null;
    super.dispose();
  }

  // Articles ------------------------------------------------------------------
  void _readArticles() {
    if (_database == null) return;
    articles = _db.select('SELECT * FROM articles ORDER BY COALESCE(published,created) DESC LIMIT 250').map(rowToArticle).toList();
    saved = _db.select('SELECT * FROM articles WHERE saved=1 ORDER BY created DESC').map(rowToArticle).toList();
    aiBriefs
      ..clear()
      ..addEntries(_db.select('SELECT id, text FROM briefs').map((r) => MapEntry(r['id'] as String, r['text'] as String)));
    notes.clear();
    for (final r in _db.select('SELECT article_id, note FROM article_notes')) {
      notes[r['article_id'] as String] = r['note'] as String? ?? '';
    }
    _loadBookmarks();
    _applyFilters();
  }

  void _loadBookmarks() {
    if (_database == null) return;
    bookmarkedIds
      ..clear()
      ..addAll(_db.select('SELECT article_id FROM bookmarks').map((r) => r['article_id'] as String));
    for (final r in _db.select('SELECT id FROM articles WHERE saved=1')) {
      bookmarkedIds.add(r['id'] as String);
    }
  }

  void _applyFilters() {
    final words = search.trim().toLowerCase();
    filtered = articles
        .where((a) =>
            (topic == 'All' || a.topic == topic) &&
            (words.isEmpty || '${a.title} ${a.summary} ${a.source} ${a.topic}'.toLowerCase().contains(words)))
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

  // Topics & feeds --------------------------------------------------------------
  Future<void> _saveTopics() async {
    if (_database == null) return;
    _db.execute('DELETE FROM topics');
    for (final t in topics) {
      _db.execute('INSERT INTO topics(name,query,icon,enabled) VALUES(?,?,?,?)', [t.name, t.query, t.icon, t.enabled ? 1 : 0]);
    }
  }

  Future<void> _saveFeeds() async {
    if (_database == null) return;
    _db.execute('DELETE FROM feeds');
    for (final f in feeds) {
      _db.execute(
        'INSERT OR REPLACE INTO feeds(url,name,topic,enabled,category,priority,interval_minutes,last_ok,last_error,reliability,kind) VALUES(?,?,?,?,?,?,?,?,?,?,?)',
        [
          f.url,
          f.name,
          f.topic,
          f.enabled ? 1 : 0,
          f.category,
          f.priority,
          f.intervalMinutes,
          f.lastOk?.millisecondsSinceEpoch,
          f.lastError,
          f.reliability,
          f.kind,
        ],
      );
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
    topics.removeWhere((t) => t.name.toLowerCase() == name.trim().toLowerCase());
    topics.insert(0, Topic(name.trim(), query.trim(), icon, enabled: true));
    _saveTopics();
    notifyListeners();
  }

  void removeTopic(String name) {
    topics.removeWhere((t) => t.name == name);
    _saveTopics();
    notifyListeners();
  }

  /// Adds a source. Only public HTTP(S) URLs are accepted; duplicates and
  /// private hosts are rejected.
  void addFeed(String name, String url, String topic, {String? kind}) {
    final cleanUrl = url.trim();
    final parsed = Uri.tryParse(cleanUrl);
    final valid = validUrl(cleanUrl) &&
        parsed != null &&
        parsed.userInfo.isEmpty &&
        SafeHttp.safeFeedUrl(cleanUrl) != null;
    if (name.trim().isEmpty || !valid || feeds.any((f) => f.url == cleanUrl)) {
      status = 'Enter a source name and a valid RSS/Atom HTTP(S) URL.';
      notifyListeners();
      return;
    }
    feeds.add(Feed(
      name: name.trim(),
      url: cleanUrl,
      topic: topic,
      kind: kind ?? _kindFor(cleanUrl),
    ));
    _saveFeeds();
    notifyListeners();
  }

  static String _kindFor(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host == 'api.github.com' || (host.contains('github.com') && url.contains('/releases'))) return 'github';
    return 'rss';
  }

  void toggleFeed(String url) {
    final i = feeds.indexWhere((f) => f.url == url);
    if (i < 0) return;
    feeds[i] = feeds[i].copyWith(enabled: !feeds[i].enabled);
    _saveFeeds();
    notifyListeners();
  }

  void removeFeed(String url) {
    feeds.removeWhere((f) => f.url == url);
    feedErrors.remove(url);
    _saveFeeds();
    notifyListeners();
  }

  /// Updates a source's metadata (topic, priority, interval, enabled).
  void updateFeed(Feed feed) {
    final i = feeds.indexWhere((f) => f.url == feed.url);
    if (i < 0) return;
    feeds[i] = feed;
    _saveFeeds();
    notifyListeners();
  }

  // Synchronisation -------------------------------------------------------------
  DateTime? _syncStarted;

  Future<void> sync({bool bypass = false, String? specificUrl}) async {
    if (busy && _syncStarted != null && DateTime.now().difference(_syncStarted!) > const Duration(minutes: 3)) {
      busy = false;
    }
    if (busy || !ready || _database == null) {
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
      final selected = feeds.where((f) => f.enabled && (specificUrl == null || f.url == specificUrl)).toList();
      final enabledTopics = topics.where((t) => t.enabled).toList();
      if (selected.isEmpty && enabledTopics.isEmpty) {
        status = 'Enable a topic or a feed first.';
        return;
      }
      final fetcher = _FetchAdapter(this, bypass: bypass);
      final rss = RssSourceAdapter(fetcher);
      final hn = HackerNewsAdapter(fetcher);
      final github = GithubAdapter(fetcher);
      final gnews = GoogleNewsAdapter(fetcher);
      for (final f in selected) {
        final cacheKey = 'cache-hit:${f.url}';
        try {
          final List<RawItem> items;
          switch (f.kind) {
            case 'hackernews':
              items = await hn.fetch(f);
              break;
            case 'github':
              items = await github.fetch(f);
              break;
            default:
              items = await rss.fetch(f);
          }
          if (_setting(cacheKey) == '1') fromCache++;
          for (final item in items) {
            found++;
            if (_storeItem(item, f, feedTopicFor(f, topics))) added++;
          }
          _markFeed(f, ok: true);
          feedErrors.remove(f.url);
        } catch (e) {
          failed++;
          feedErrors[f.url] = _errText(e);
          _markFeed(f, ok: false, error: _errText(e));
        }
      }
      for (final t in enabledTopics) {
        try {
          final items = await gnews.fetch(t, days: retention);
          if (items.isEmpty) continue;
          for (final item in items) {
            found++;
            if (_storeItem(item, Feed(name: 'Google News', url: '', topic: t.name), t.name)) added++;
          }
        } catch (e) {
          failed++;
          feedErrors['topic:${t.name}'] = _errText(e);
        }
      }
      final now = DateTime.now();
      _db.execute('DELETE FROM cache WHERE expires < ?', [now.millisecondsSinceEpoch - const Duration(days: 2).inMilliseconds]);
      _db.execute('DELETE FROM cache WHERE key IN (SELECT key FROM cache ORDER BY used DESC LIMIT -1 OFFSET 48)');
      // Group stories covered by several sources and refresh importance.
      _recluster();
      await _prune();
      _readArticles();
      lastSync = now.toIso8601String();
      _setSetting('lastSync', lastSync);
      _recordSync(now, found: found, added: added, failed: failed);
      status = failed == 0
          ? 'Synced $added new of $found stories${fromCache > 0 ? ' · $fromCache cached feed${fromCache == 1 ? '' : 's'}' : ''}.'
          : 'Synced $added new stories. $failed source${failed == 1 ? '' : 's'} could not be reached; cached stories are still available.';
      if (notifications && added > 0) unawaited(notifier.notifyDigest(added));
    } catch (e) {
      status = 'Sync stopped safely: ${_human(e)}';
    } finally {
      busy = false;
      _syncStarted = null;
      notifyListeners();
    }
  }

  /// Assigns story clusters among the newest articles (cross-source coverage)
  /// and boosts importance for clustered stories.
  void _recluster() {
    try {
      final recent = _db.select('SELECT * FROM articles ORDER BY COALESCE(published,created) DESC LIMIT 120').map(rowToArticle).toList();
      if (recent.isEmpty) return;
      final ids = assignClusters(recent);
      final counts = <String, int>{};
      for (final c in ids) {
        counts[c] = (counts[c] ?? 0) + 1;
      }
      for (var i = 0; i < recent.length; i++) {
        final a = recent[i];
        final cluster = counts[ids[i]]! > 1 ? ids[i] : null;
        final score = computeImportance(
          published: a.published,
          now: DateTime.now(),
          sourceReliability: feeds.where((f) => f.url == a.feedUrl).map((f) => f.reliability).firstOrNull ?? 0.5,
          topicPreferred: topics.any((t) => t.enabled && t.name == a.topic),
          clusterSize: cluster == null ? 1 : counts[ids[i]]!,
          saved: bookmarkedIds.contains(a.id),
        );
        if (a.clusterId != cluster || (a.importance - score).abs() > 0.005) {
          _db.execute('UPDATE articles SET cluster_id=?, importance=? WHERE id=?', [cluster, score, a.id]);
        }
      }
    } catch (_) {
      // Ranking is best-effort; never break a sync.
    }
  }

  /// Other stories covering the same event as [a] (same cluster).
  List<Article> clusterFor(Article a) {
    if (a.clusterId == null) return const [];
    return articles.where((o) => o.clusterId == a.clusterId && o.id != a.id).toList();
  }

  /// Inserts one normalised item; returns true when it was new.
  bool _storeItem(RawItem item, Feed feed, String topicName) {
    final uri = Uri.tryParse(item.url.trim());
    if (uri == null || !validUrl(uri.toString())) return false;
    final cleaned = cleanArticleUrl(uri.toString());
    final now = DateTime.now();
    final published = item.published ?? now;
    final id = stableHash(storyKey(uri));
    final title = stripHtml(item.title).trim();
    if (title.isEmpty) return false;
    final summary = stripHtml(item.summary);
    final contentText = stripHtml(item.content);
    final hash = contentHashFor(title: title, url: cleaned);
    final source = item.source.trim().isEmpty ? feed.name : item.source.trim();
    final result = _db.select(
      'INSERT OR IGNORE INTO articles(id,url,title,source,published,created,topic,summary,content,author,image_url,language,content_hash,feed_url,importance,cluster_id) '
      'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,NULL)',
      [
        id,
        cleaned,
        title,
        source,
        published.millisecondsSinceEpoch,
        now.millisecondsSinceEpoch,
        topicName,
        summary,
        contentText,
        item.author,
        item.imageUrl,
        item.language,
        hash,
        feed.url,
        computeImportance(
          published: published,
          now: now,
          sourceReliability: feed.reliability,
          topicPreferred: topics.any((t) => t.enabled && t.name == topicName),
        ),
      ],
    );
    if (result == 0) return false;
    _indexKeys(id, title);
    return true;
  }

  void _indexKeys(String id, String title) {
    final words = normalizeHeadline(title).split(' ').where((w) => w.length >= 3).take(6);
    for (final w in words) {
      _db.execute('INSERT OR IGNORE INTO article_keys(key,article_id) VALUES(?,?)', [w, id]);
    }
  }

  void _markFeed(Feed feed, {required bool ok, String? error}) {
    final i = feeds.indexWhere((f) => f.url == feed.url);
    if (i < 0) return;
    feeds[i] = ok ? feeds[i].copyWith(lastOk: DateTime.now(), clearError: true) : feeds[i].copyWith(lastError: error);
    _saveFeeds();
  }

  void _recordSync(DateTime at, {required int found, required int added, required int failed}) {
    _db.execute(
      'INSERT INTO sync_history(at,source,added,found,failed,ok) VALUES(?,?,?,?,?,?)',
      [at.millisecondsSinceEpoch, 'all', added, found, failed, failed == 0 ? 1 : 0],
    );
    _db.execute('DELETE FROM sync_history WHERE id NOT IN (SELECT id FROM sync_history ORDER BY at DESC LIMIT 50)');
    _loadHistory();
  }

  void _loadHistory() {
    if (_database == null) return;
    syncHistory = _db
        .select('SELECT * FROM sync_history ORDER BY at DESC LIMIT 20')
        .map((r) => SyncRecord(
              at: DateTime.fromMillisecondsSinceEpoch(r['at'] as int? ?? 0),
              source: r['source'] as String? ?? 'all',
              added: r['added'] as int? ?? 0,
              found: r['found'] as int? ?? 0,
              failed: r['failed'] as int? ?? 0,
              ok: (r['ok'] as int? ?? 0) == 1,
            ))
        .toList();
  }

  Future<void> _onSchedulerTick() async {
    if (!ready || busy || _database == null) return;
    await _prune();
    final now = DateTime.now();
    if (_dueSources(now).isNotEmpty) {
      await sync();
      return;
    }
    if (autoCollect) {
      final last = DateTime.tryParse(lastSync);
      if (syncDue(lastSync: last, now: now, intervalDays: interval, autoCollect: autoCollect)) {
        await sync();
      }
    }
  }

  /// Enabled feeds whose own interval has elapsed.
  List<Feed> _dueSources(DateTime now) {
    final out = <Feed>[];
    for (final f in feeds.where((f) => f.enabled)) {
      final last = f.lastOk ?? _dateFrom(int.tryParse(_setting('feed-last:${f.url}') ?? ''));
      if (last != null && now.difference(last) < Duration(minutes: f.intervalMinutes.clamp(15, 10080))) continue;
      out.add(f);
    }
    return out;
  }

  // Cache & HTTP ----------------------------------------------------------------
  Future<String?> _cachedGet(String url, {bool bypass = false}) async {
    if (_database == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch, key = url;
    final row = _db.select('SELECT body,expires FROM cache WHERE key=?', [key]).firstOrNull;
    if (row != null && !bypass && (row['expires'] as int) > now) {
      _db.execute('UPDATE cache SET used=? WHERE key=?', [now, key]);
      _setSetting('cache-hit:$key', '1');
      return row['body'] as String;
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null || SafeHttp.safeFeedUrl(url) == null) {
      throw const FormatException('Feed URL must be a public HTTP(S) address');
    }
    final headers = {
      'User-Agent': 'VamjokeNews/2.0 (RSS reader; respectful caching)',
      'Accept': 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*',
      'If-Modified-Since': _setting('http-date:$key') ?? '',
      'If-None-Match': _unquote(_setting('http-etag:$key') ?? ''),
    }..removeWhere((_, value) => value.isEmpty);
    final response = await _http.get(parsed, headers: headers).timeout(const Duration(seconds: 18));
    if (response.statusCode == 304 &&
        row != null &&
        (row['expires'] as int) > now - const Duration(days: 2).inMilliseconds) {
      _db.execute('UPDATE cache SET expires=?,used=? WHERE key=?', [now + const Duration(hours: 8).inMilliseconds, now, key]);
      _setSetting('cache-hit:$key', '1');
      return row['body'] as String;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw http.ClientException('Feed returned HTTP ${response.statusCode}');
    }
    if (response.headers['last-modified'] != null) _setSetting('http-date:$key', response.headers['last-modified']);
    if (response.headers['etag'] != null) _setSetting('http-etag:$key', response.headers['etag']);
    if (response.bodyBytes.length > 6000000) {
      throw const FormatException('Feed exceeds the 6 MB safety limit');
    }
    final text = FeedParser.decodeBytes(response.bodyBytes);
    if (!text.contains('<rss') && !text.contains('<feed') && !text.contains('<rdf:RDF')) {
      throw const FormatException('This URL did not return RSS or Atom');
    }
    _db.execute('INSERT OR REPLACE INTO cache(key,body,expires,used) VALUES(?,?,?,?)',
        [key, text, now + const Duration(hours: 8).inMilliseconds, now]);
    _setSetting('cache-hit:$key', '0');
    return text;
  }

  // Saved / notes ---------------------------------------------------------------
  Future<void> _prune({bool force = false}) async {
    if (_database == null) return;
    final last = int.tryParse(_setting('pruned') ?? '0') ?? 0,
        now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - last < const Duration(hours: 3).inMilliseconds) return;
    final cutoff = now - Duration(days: retention).inMilliseconds;
    // Saved (bookmarked) stories, notes and AI briefs are never pruned.
    _db.execute(
      'DELETE FROM articles WHERE saved=0 AND created < ? '
      'AND id NOT IN (SELECT article_id FROM bookmarks) '
      'AND id NOT IN (SELECT id FROM briefs) '
      'AND id NOT IN (SELECT article_id FROM article_notes)',
      [cutoff],
    );
    _setSetting('pruned', now);
  }

  void toggleSaved(Article a) {
    final exists = _db.select('SELECT saved FROM articles WHERE id=?', [a.id]).firstOrNull != null;
    if (!exists) {
      _db.execute(
        'INSERT OR IGNORE INTO articles(id,url,title,source,published,created,topic,summary,saved) VALUES(?,?,?,?,?,?,?,?,1)',
        [a.id, a.url, a.title, a.source, a.published.millisecondsSinceEpoch, a.created.millisecondsSinceEpoch, a.topic, a.summary],
      );
    } else {
      _db.execute('UPDATE articles SET saved=1-saved WHERE id=?', [a.id]);
    }
    final on = (_db.select('SELECT saved FROM articles WHERE id=?', [a.id]).firstOrNull?['saved'] as int? ?? 0) == 1;
    if (on) {
      _db.execute('INSERT OR REPLACE INTO bookmarks(article_id,created) VALUES(?,?)', [a.id, DateTime.now().millisecondsSinceEpoch]);
      bookmarkedIds.add(a.id);
    } else {
      _db.execute('DELETE FROM bookmarks WHERE article_id=?', [a.id]);
      bookmarkedIds.remove(a.id);
    }
    _readArticles();
    notifyListeners();
  }

  bool isSaved(Article a) => saved.any((s) => s.id == a.id);

  void removeArticle(Article a) {
    _db.execute('DELETE FROM articles WHERE id=?', [a.id]);
    _db.execute('DELETE FROM bookmarks WHERE article_id=?', [a.id]);
    _db.execute('DELETE FROM article_notes WHERE article_id=?', [a.id]);
    _db.execute('DELETE FROM briefs WHERE id=?', [a.id]);
    _readArticles();
    notifyListeners();
  }

  String noteFor(Article a) => notes[a.id] ?? '';

  void setNote(Article a, String note) {
    final text = note.trim();
    if (text.isEmpty) {
      _db.execute('DELETE FROM article_notes WHERE article_id=?', [a.id]);
      notes.remove(a.id);
    } else {
      _db.execute('INSERT OR REPLACE INTO article_notes(article_id,note,updated) VALUES(?,?,?)',
          [a.id, text, DateTime.now().millisecondsSinceEpoch]);
      notes[a.id] = text;
    }
    notifyListeners();
  }

  /// The AI-written brief for a story, if one has been generated.
  String aiBriefFor(Article a) => aiBriefs[a.id] ?? '';

  void setAiBrief(Article a, String value) {
    final text = value.trim();
    if (text.isEmpty) return;
    aiBriefs[a.id] = text;
    _db.execute('INSERT OR REPLACE INTO briefs(id, text, created) VALUES(?,?,?)', [a.id, text, DateTime.now().millisecondsSinceEpoch]);
    notifyListeners();
  }

  Future<void> clearOld({bool includingSaved = false}) async {
    if (includingSaved) {
      _db.execute('DELETE FROM articles');
      _db.execute('DELETE FROM bookmarks');
    } else {
      _db.execute('DELETE FROM articles WHERE saved=0 AND id NOT IN (SELECT article_id FROM bookmarks)');
    }
    _readArticles();
    status = includingSaved ? 'All articles cleared.' : 'Old articles cleared. Saved stories are safe.';
    notifyListeners();
  }

  // Models ---------------------------------------------------------------------
  Future<void> scanModelsForTesting() => _scanModels();

  Future<void> _scanModels() async {
    final list = <LocalModel>[];
    final directory = Directory(p.join(_support!.path, 'models'));
    await directory.create(recursive: true);
    await for (final file in directory.list()) {
      final lower = file.path.toLowerCase();
      if (file is! File) continue;
      if (lower.endsWith('.importing') || lower.endsWith('.part')) continue;
      if (!lower.endsWith('.gguf')) continue;
      final length = await file.length();
      list.add(LocalModel(file.path, p.basename(file.path), length));
    }
    list.sort((a, b) => a.name.compareTo(b.name));
    models = list;
    if (activeModel != null && !models.any((m) => m.path == activeModel)) activeModel = null;
    await _refreshModelInfo();
  }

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
  String? _modelNote(GgufHeader? info) {
    if (info == null || info.magic != 'GGUF') return null;
    final arch = info.architecture ?? '';
    if (arch.isEmpty) {
      return 'No architecture metadata in the header; the runtime will '
          'determine the model type itself.';
    }
    if (supportedArchitectures.isNotEmpty && !supportedArchitectures.contains(arch)) {
      return 'Architecture “$arch” is not in the runtime’s known list. It may '
          'still load — the runtime has the final say.';
    }
    final ft = info.fileType;
    if (ft != null && ft > 28) {
      return 'Quantization type $ft is newer than the app’s list. It may '
          'still load — the runtime has the final say.';
    }
    return null;
  }

  void chooseModel(LocalModel model) {
    if (generating) return;
    activeModel = model.path;
    if (model.problem != null) {
      modelState = model.problem!.title;
      engineSupport = model.problem!.reason;
    } else {
      modelState = 'Ready to load on demand';
      engineSupport = '';
    }
    if (_database != null) {
      _localProvider.updateSettings(_runtimeSettings());
      _localProvider.header = model.info;
      unawaited(_localProvider.switchModel());
    }
    notifyListeners();
  }

  Future<void> loadModel() async {
    if (generating) return;
    final path = _localPath;
    if (path == null) {
      modelState = 'No GGUF model imported yet';
      status = 'Import a GGUF model first.';
      notifyListeners();
      return;
    }
    if (activeModel == null) chooseModel(models.firstWhere((m) => m.path == path));
    status = 'Loading GGUF…';
    modelState = 'Loading GGUF…';
    notifyListeners();
    try {
      await _localProvider.loadOnly();
      modelState = 'Local GGUF · ${_localProvider.modelName} · ${_localProvider.backend} · $effectiveContext ctx';
      status = 'Model loaded.';
    } catch (e) {
      modelState = 'Could not load this GGUF';
      status = 'Model load: ${_human(e)}';
    }
    notifyListeners();
  }

  Future<void> unloadModel() async {
    if (generating) return;
    await _localProvider.unload();
    modelState = 'No model loaded';
    status = 'Model unloaded. RAM and CPU released.';
    notifyListeners();
  }

  Future<void> removeModel(LocalModel model) async {
    if (activeModel == model.path) {
      await _localProvider.unload();
    }
    try {
      await File(model.path).delete();
    } catch (_) {}
    await _scanModels();
    status = 'Model removed from Vamjoke News.';
    notifyListeners();
  }

  Future<void> importModel() async {
    if (busy) return;
    try {
      // Accept a range of model extensions, not just `.gguf`. Some tools
      // export with `.gguf.part`, `.gguf3` or `.ggml` names, and a strict
      // filter would hide loadable files.
      final result = await (testFilePicker ?? FilePicker.platform).pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['gguf', 'gguf3', 'gguf2', 'ggml', 'bin'],
        // Multiple selection lets the user import every shard of a split
        // GGUF in one go; llama.cpp needs the whole set to load it.
        allowMultiple: true,
        withData: false,
      );
      final picked = result?.files ?? const <PlatformFile>[];
      if (picked.isEmpty) return;
      for (final f in picked) {
        if (f.size > 12 * 1024 * 1024 * 1024) {
          status = 'Choose a GGUF under 12 GB. Tiny quantized models are recommended.';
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
      status = 'Importing GGUF into private app storage…';
      notifyListeners();

      // A single picked shard is only useful with its siblings: on desktop
      // the rest sit next to the file, on Android the picker only copies the
      // picked file into its cache so the user must pick every shard.
      final files = List<PlatformFile>.of(picked);
      if (files.length == 1 && files.first.path != null) {
        final siblings = await _splitSiblingsFor(files.first.path!);
        if (siblings.isNotEmpty) {
          for (final sibling in siblings) {
            if (p.basename(sibling) == p.basename(files.first.path!)) continue;
            files.add(PlatformFile(name: p.basename(sibling), path: sibling, size: File(sibling).lengthSync()));
          }
        }
      }
      final skipped = <String>[];
      final imported = <String>[];
      var done = 0;
      for (final file in files) {
        done++;
        status = files.length > 1
            ? 'Importing GGUF $done/${files.length}: ${file.name}…'
            : 'Importing GGUF into private app storage…';
        notifyListeners();
        try {
          final target = await _importPickedFile(file);
          imported.add(target);
          // The picker kept a cached copy of the picked file; it is not
          // needed once the model lives in app storage and only bloats the
          // system cache.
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
          skipped.isEmpty ? 'No GGUF file could be imported.' : 'No GGUF file could be imported (${skipped.first}).',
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
      if (model != null) _localProvider.header = model.info;
      if (model?.problem != null) {
        status = 'Imported ${p.basename(target)}, but it cannot run: ${model!.problem!.title}. ${model.problem!.reason}';
        modelState = model.problem!.title;
      } else {
        final what = imported.length > 1 ? '${imported.length} shards' : 'Model imported';
        status = '$what (${model?.info?.summary ?? p.basename(target)}). Ready to load.';
        modelState = 'Ready to load';
      }
      _persist();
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
    final dir = Directory(p.join(_support!.path, 'models'));
    await dir.create(recursive: true);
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
              status = 'Importing GGUF · ${(copied / 1048576).toStringAsFixed(0)} MB copied…';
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
      // Only reject what is not a GGUF container at all (wrong magic) or is
      // too small to hold weights; the runtime decides what it can run.
      final info = await GgufHeader.read(temp);
      if (copied < GgufHeader.minimumBytes) {
        throw FormatException(
          'This file is only $copied bytes, too small to be a model. The '
          'download or copy was interrupted — import it again.',
        );
      }
      if (info == null || info.magic != 'GGUF') {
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

  /// Removes the cached copy the file picker made of a picked file. Only
  /// files that live under a `file_picker` folder are removed, so a user's
  /// own file (Windows desktop) is never touched.
  Future<void> _cleanupPickerCopy(String? pickedPath) async {
    if (pickedPath == null) return;
    try {
      final normalized = pickedPath.replaceAll('\\', '/');
      if (!normalized.contains('/file_picker/')) return;
      final file = File(pickedPath);
      if (await file.exists()) await file.delete();
      final parent = file.parent;
      if (p.basename(parent.path) != 'file_picker' && parent.existsSync() && parent.listSync().isEmpty) {
        await parent.delete();
      }
    } catch (_) {
      // Cache cleanup must never fail the import.
    }
  }

  /// Finds the sibling shards of a split GGUF next to [path].
  Future<List<String>> _splitSiblingsFor(String path) async {
    final prefix = splitGgufPrefix(path);
    final count = splitGgufShardCount(path);
    if (prefix == null || count == null || count < 2) return const [];
    final dir = Directory(p.dirname(path));
    if (!dir.existsSync()) return const [];
    final wanted = <String>{
      for (var i = 1; i <= count; i++)
        '$prefix-${i.toString().padLeft(5, '0')}-of-${count.toString().padLeft(5, '0')}.gguf',
    };
    final found = <String>[];
    try {
      await for (final entity in dir.list()) {
        if (entity is File && wanted.contains(p.basename(entity.path))) found.add(entity.path);
      }
    } catch (_) {}
    found.sort();
    return found;
  }

  Future<List<int>> _readHeadBytes(String path, int n) async {
    try {
      final raf = await File(path).open();
      try {
        return await raf.read(n);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return const [];
    }
  }

  static String _printable(List<int> bytes) =>
      bytes.map((b) => b >= 32 && b < 127 ? String.fromCharCode(b) : '.').join();

  static String _safeModelName(String name) => name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  Future<void> downloadModel(String name, String url) async {
    final safe = SafeHttp.safeEndpoint(url);
    if (safe == null) {
      status = 'Enter a public HTTPS URL for the model.';
      notifyListeners();
      return;
    }
    if (busy) return;
    busy = true;
    status = 'Downloading $name…';
    notifyListeners();
    try {
      final dir = Directory(p.join(_support!.path, 'models'));
      await dir.create(recursive: true);
      final fileName = _safeModelName(name.toLowerCase().endsWith('.gguf') ? name : '$name.gguf');
      final target = p.join(dir.path, fileName);
      final part = File('$target.part');
      final existing = await part.exists() ? await part.length() : 0;
      final req = http.Request('GET', Uri.parse(safe));
      if (existing > 0) req.headers['Range'] = 'bytes=$existing-';
      final resp = await _http.send(req).timeout(const Duration(seconds: 30));
      if (resp.statusCode >= 400) throw http.ClientException('Download failed (HTTP ${resp.statusCode})');
      final total = int.tryParse(resp.headers['content-length'] ?? '') ?? -1;
      final resume = existing > 0 && resp.statusCode == 206;
      final sink = part.openWrite(mode: resume ? FileMode.append : FileMode.write);
      var received = resume ? existing : 0;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        status = 'Downloading $name · ${formatBytes(received)}${total > 0 ? ' / ${formatBytes(received - (resume ? existing : 0) + total)}' : ''}';
        notifyListeners();
      }
      await sink.close();
      final len = await part.length();
      if (len < GgufHeader.minimumBytes) throw const FormatException('The downloaded file is too small.');
      await part.rename(target);
      await _scanModels();
      status = '$name downloaded.';
    } on _InterruptedDownload {
      status = 'Download interrupted. Tap download again to resume.';
    } catch (e) {
      status = 'Download failed: ${_human(e)}';
    } finally {
      busy = false;
      detectAccelerators();
      notifyListeners();
    }
  }

  // Accelerators ----------------------------------------------------------------
  bool _probeDone = false;

  Future<void> detectAccelerators() async {
    if (!acceleratorAvailable || _probeDone) return;
    try {
      final names = await _probeBackendsOnce(_nativeLibraryPath());
      if (names != null) _applyDevices(names);
    } catch (_) {
      _probeDone = true;
    }
    notifyListeners();
  }

  void _applyDevices(List<String> names) {
    final lower = names.map((n) => n.toLowerCase()).toList();
    _hexagonSeen = lower.any((n) => n.contains('htp') || n.contains('hexagon'));
    _openClSeen = lower.any((n) => n.contains('opencl') || n.contains('gpu'));
    _probeDone = true;
    if (names.isEmpty) {
      engineSupport = 'Accelerators: none reported (CPU only on this build)';
    } else {
      engineSupport = [
        if (_hexagonSeen) 'Hexagon NPU: available',
        if (_openClSeen) 'OpenCL GPU: available',
        if (!_hexagonSeen && !_openClSeen) 'Accelerators: none (CPU only on this build)',
        'Devices: ${names.join(', ')}',
      ].join('\n');
    }
  }

  bool get isUsingAccelerator => _localProvider.isLoaded && _localProvider.backend != 'CPU' && useAccelerator;

  String? _nativeLibraryPath() {
    final testLib = testRuntimeLibrary;
    if (testLib != null) return testLib;
    if (!Platform.isWindows) return null;
    final dir = p.join(p.dirname(Platform.resolvedExecutable), 'runtime');
    final lib = p.join(dir, 'llama.dll');
    if (!File(lib).existsSync()) {
      throw const FormatException('Native Windows runtime is missing. Reinstall Vamjoke News.');
    }
    return lib;
  }

  // Local AI getters ------------------------------------------------------------
  bool get hasLocalModel {
    final path = _localPath;
    return path != null && File(path).existsSync();
  }

  bool get usesLocalAi => _preferLocal;

  String? get _localPath {
    if (activeModel != null && File(activeModel!).existsSync()) return activeModel;
    final usable = models.where((m) => m.problem == null);
    return usable.isEmpty ? null : usable.first.path;
  }

  bool get _preferLocal => ai.preferLocal(hasLocalModel: hasLocalModel, provider: provider);

  Future<void> ensureModelReady() async {
    if (!hasLocalModel) return;
    if (activeModel == null) {
      final usable = models.where((m) => m.problem == null).toList();
      if (usable.isNotEmpty) chooseModel(usable.first);
    }
    try {
      await _localProvider.loadOnly();
      modelState = 'Local GGUF · ${_localProvider.modelName} · ${_localProvider.backend} · $effectiveContext ctx';
      notifyListeners();
    } catch (e) {
      modelState = 'Could not load this GGUF';
      status = 'Model load: ${_human(e)}';
      notifyListeners();
    }
  }

  // Generation -------------------------------------------------------------------
  int get effectiveContext => LlamaCppEngine.effectiveContext(
        requested: contextSize,
        header: models.where((m) => m.path == activeModel).firstOrNull?.info,
        isAndroid: Platform.isAndroid,
      );

  int get effectiveThreads => _runtimeSettings().effectiveThreads;

  int? get lastPromptTokens => _preferLocal ? _localProvider.lastPromptTokens : _onlineProvider?.lastPromptTokens;

  /// Runs one generation through [AiService] (single-flight, explicit provider
  /// selection, no silent fallback).
  Future<String> _complete(
    String prompt, {
    required String purpose,
    int? tokenLimit,
    bool stream = false,
    double? temp,
    bool plain = false,
    String? system,
    List<ChatTurn>? turns,
  }) async {
    if (generating) throw const FormatException('Another response is still generating. Stop it first.');
    final preferred = ai.activeProvider(hasLocalModel: hasLocalModel, provider: provider);
    if (preferred == null || !preferred.ready) {
      throw FormatException(preferred?.unavailableReason ?? 'Import and select a GGUF model in Settings first.');
    }
    generating = true;
    stopRequested = false;
    _pending.clear();
    streamStatus = _preferLocal ? 'Thinking locally…' : 'Contacting provider…';
    notifyListeners();
    try {
      final result = await ai.generate(
        prompt: prompt,
        system: system,
        turns: turns,
        purpose: switch (purpose) {
          'chat' => AiPurpose.chat,
          'rag' || 'search' => AiPurpose.rag,
          'horizon' || 'briefing' => AiPurpose.briefing,
          'digest' || 'summary' => AiPurpose.summary,
          'chess' => AiPurpose.chess,
          _ => AiPurpose.chat,
        },
        hasLocalModel: hasLocalModel,
        provider: provider,
        options: GenerationOptions(
          temperature: temp ?? temperature,
          maxTokens: tokenLimit ?? maxTokens,
          plain: plain,
        ),
        stream: stream,
        onUpdate: (partial) {
          streamStatus = partial;
          notifyListeners();
        },
        onStarted: (p) {
          if (p.kind == ProviderKind.online) cloudState = 'Online request sent';
        },
      );
      if (result.text.isEmpty) throw const FormatException('The provider returned no text.');
      return result.text;
    } catch (e) {
      throw FormatException(_human(e));
    } finally {
      generating = false;
      streamStatus = null;
      _pending.clear();
      notifyListeners();
    }
  }

  void stopGeneration() {
    stopRequested = true;
    _localProvider.cancel();
    _onlineProvider?.cancel();
    notifyListeners();
  }

  Future<String> _completePlain(String prompt, {int? tokenLimit, double? temp}) =>
      _complete(prompt, purpose: 'chess', tokenLimit: tokenLimit, temp: temp, plain: true);

  // Chat ----------------------------------------------------------------------------
  void _loadConversations({bool legacy = false}) {
    if (_database == null) return;
    var rows = _db.select('SELECT * FROM conversations ORDER BY updated DESC').toList();
    if (rows.isEmpty && legacy) {
      // v1.5 had a single message list. Adopt it as the first conversation.
      final old = _db.select('SELECT role,content FROM messages ORDER BY id DESC LIMIT 32').toList().reversed.toList();
      final id = 'c-default';
      final now = DateTime.now().millisecondsSinceEpoch;
      _db.execute('INSERT OR IGNORE INTO conversations(id,title,model,created,updated,summary) VALUES(?,?,?,?,?,?)',
          [id, 'Conversation', null, now, now, null]);
      for (final m in old) {
        _db.execute('INSERT INTO messages(role,content,created,conversation_id) VALUES(?,?,?,?)', [m['role'], m['content'], now, id]);
      }
      rows = _db.select('SELECT * FROM conversations ORDER BY updated DESC').toList();
    }
    conversations = rows
        .map((r) => Conversation(
              id: r['id'] as String,
              title: r['title'] as String? ?? 'Conversation',
              created: DateTime.fromMillisecondsSinceEpoch(r['created'] as int? ?? 0),
              updated: DateTime.fromMillisecondsSinceEpoch(r['updated'] as int? ?? 0),
              model: r['model'] as String?,
              summary: r['summary'] as String?,
            ))
        .toList();
    if (conversations.isEmpty) {
      conversations = [_insertConversation('Conversation')];
    }
    if (activeConversationId == null || !conversations.any((c) => c.id == activeConversationId)) {
      activeConversationId = conversations.first.id;
    }
    _loadMessages();
  }

  Conversation _insertConversation(String title) {
    final now = DateTime.now();
    final id = 'c-${now.microsecondsSinceEpoch.toRadixString(36)}';
    _db.execute('INSERT INTO conversations(id,title,model,created,updated,summary) VALUES(?,?,?,?,?,?)',
        [id, title, null, now.millisecondsSinceEpoch, now.millisecondsSinceEpoch, null]);
    return Conversation(id: id, title: title, created: now, updated: now);
  }

  void _loadMessages() {
    chat.clear();
    conversationSummary = '';
    final id = activeConversationId;
    if (id == null || _database == null) return;
    final rows = _db.select('SELECT role,content FROM messages WHERE conversation_id=? ORDER BY id ASC', [id]).toList();
    chat.addAll(rows.map((r) => {'role': r['role'] as String, 'content': r['content'] as String}));
    final c = conversations.where((c) => c.id == id).firstOrNull;
    conversationSummary = c?.summary ?? '';
  }

  void _persistMessage(String role, String content, {String? model, String? providerId}) {
    final id = activeConversationId;
    if (id == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
      'INSERT INTO messages(role,content,created,conversation_id,model,provider) VALUES(?,?,?,?,?,?)',
      [role, content, now, id, model, providerId],
    );
    _db.execute('UPDATE conversations SET updated=? WHERE id=?', [now, id]);
  }

  Future<void> newChat() async {
    if (generating) return;
    final c = _insertConversation('New conversation');
    conversations.insert(0, c);
    activeConversationId = c.id;
    _loadMessages();
    status = 'Started a fresh private conversation.';
    notifyListeners();
  }

  void selectConversation(String id) {
    if (generating || id == activeConversationId) return;
    activeConversationId = id;
    _loadMessages();
    notifyListeners();
  }

  void renameConversation(String id, String title) {
    final t = truncateText(title.trim(), 80);
    if (t.isEmpty) return;
    _db.execute('UPDATE conversations SET title=? WHERE id=?', [t, id]);
    conversations = conversations
        .map((c) => c.id == id
            ? Conversation(id: c.id, title: t, created: c.created, updated: c.updated, model: c.model, summary: c.summary)
            : c)
        .toList();
    notifyListeners();
  }

  void deleteConversation(String id) {
    if (generating) return;
    _db.execute('DELETE FROM messages WHERE conversation_id=?', [id]);
    _db.execute('DELETE FROM conversation_summaries WHERE conversation_id=?', [id]);
    _db.execute('DELETE FROM conversations WHERE id=?', [id]);
    conversations.removeWhere((c) => c.id == id);
    if (conversations.isEmpty) conversations = [_insertConversation('Conversation')];
    if (activeConversationId == id) activeConversationId = conversations.first.id;
    _loadMessages();
    notifyListeners();
  }

  /// Answered a chat message: builds bounded context (RAG evidence when the
  /// question matches stored news, otherwise plain chat with recent turns and
  /// a running summary), then generates. The full transcript is never sent.
  Future<void> sendChat(String input) async {
    final text = input.trim();
    if (text.isEmpty || generating) return;
    chat.add({'role': 'user', 'content': text});
    _persistMessage('user', text);
    _touchConversation(text);
    notifyListeners();
    var evidence = <Article>[];
    var mode = 'chat';
    try {
      final hits = rag.search(text, limit: 5);
      evidence = hits.where((h) => rag.relevance(text, h.article) >= 0.25).map((h) => h.article).toList();
      if (evidence.isNotEmpty) mode = 'rag';
      final history = chat.length > 1 ? chat.sublist(0, chat.length - 1) : const <Map<String, String>>[];
      final budget = ContextBudget(contextTokens: effectiveContext, reserveForOutput: maxTokens, maxEvidenceChars: 2400);
      final evidenceText = evidence.isEmpty ? '' : rag.buildContext(evidence);
      final built = ContextManager.build(
        history: history,
        budget: budget,
        userMessage: text,
        mode: mode,
        summary: conversationSummary,
        evidence: evidenceText,
        now: DateTime.now().toIso8601String().substring(0, 10),
      );
      final system = built.messages.first['content'] ?? '';
      final turns = built.messages.length > 1
          ? built.messages.sublist(1, built.messages.length - 1).map((m) => ChatTurn(role: m['role'] ?? 'user', content: m['content'] ?? '')).toList()
          : const <ChatTurn>[];
      final prompt = mode == 'rag' ? '$text\n\n$evidenceText' : text;
      // Streaming: only providers that speak SSE incrementally. The local
      // GGUF provider streams through LlamaRunner; an online provider is
      // streamed only when it is the active one, and the request is a single
      // non-streaming round trip otherwise.
      final stream = _preferLocal || _onlineProvider != null;
      final answer = await _complete(
        prompt,
        purpose: mode,
        stream: stream,
        system: system,
        turns: turns,
      );
      if (answer.isNotEmpty) {
        final decorated = evidence.isEmpty ? answer : _appendSources(answer, evidence);
        chat.add({'role': 'assistant', 'content': decorated});
        _persistMessage('assistant', decorated,
            model: ai.activeProvider(hasLocalModel: hasLocalModel, provider: provider)?.modelName,
            providerId: _preferLocal ? 'local' : 'openai');
        _touchConversation(text);
      }
    } catch (e) {
      chat.add({'role': 'assistant', 'content': 'I could not answer: ${_human(e)}'});
    } finally {
      generating = false;
      streamStatus = null;
    }
    notifyListeners();
  }

  void _touchConversation(String firstText) {
    final id = activeConversationId;
    if (id == null) return;
    final now = DateTime.now();
    final c = conversations.where((c) => c.id == id).firstOrNull;
    final title = (c == null || c.title == 'New conversation' || c.title == 'Conversation')
        ? truncateText(firstText, 48)
        : c.title;
    _db.execute('UPDATE conversations SET title=?, updated=?, model=? WHERE id=?',
        [title, now.millisecondsSinceEpoch, _localProvider.isLoaded ? _localProvider.modelName : apiModel, id]);
    conversations = conversations
        .map((x) => x.id == id ? Conversation(id: x.id, title: title, created: x.created, updated: now, model: x.model, summary: x.summary) : x)
        .toList()
      ..sort((a, b) => b.updated.compareTo(a.updated));
  }

  /// Drops the last assistant reply and asks the model again for the last
  /// user message.
  Future<void> regenerateLast() async {
    if (generating || chat.isEmpty) return;
    var lastUser = '';
    for (var i = chat.length - 1; i >= 0; i--) {
      if (chat[i]['role'] == 'assistant') {
        chat.removeAt(i);
        _db.execute(
          "DELETE FROM messages WHERE id = (SELECT id FROM messages WHERE conversation_id=? AND role='assistant' ORDER BY id DESC LIMIT 1)",
          [activeConversationId],
        );
        break;
      }
    }
    for (var i = chat.length - 1; i >= 0; i--) {
      if (chat[i]['role'] == 'user') {
        lastUser = chat[i]['content'] ?? '';
        chat.removeAt(i);
        _db.execute(
          'DELETE FROM messages WHERE id = (SELECT id FROM messages WHERE conversation_id=? ORDER BY id DESC LIMIT 1)',
          [activeConversationId],
        );
        break;
      }
    }
    if (lastUser.isEmpty) return;
    notifyListeners();
    await sendChat(lastUser);
  }

  String _appendSources(String answer, List<Article> evidence) {
    if (RegExp(r'\[\d+\]').hasMatch(answer)) return answer;
    final links = StringBuffer();
    for (var i = 0; i < evidence.length && i < 4; i++) {
      links.writeln('[${i + 1}] ${evidence[i].source} — ${evidence[i].title}');
    }
    return '$answer\n\nSources:\n$links'.trim();
  }

  /// Summarises older turns into the running conversation summary. Uses the
  /// model when configured; otherwise a deterministic extractive summary.
  Future<void> compactConversation() async {
    final id = activeConversationId;
    if (id == null || chat.length < 8) return;
    final older = chat.sublist(0, chat.length - 4);
    var summary = ContextManager.mergeSummary('', older);
    if (aiConfigured) {
      try {
        final text = older.map((m) => '${m['role'] == 'user' ? 'User' : 'Assistant'}: ${m['content']}').join('\n');
        summary = await _complete(
          'Summarise this conversation in at most 4 short bullet points, keeping names, decisions and open questions.\n\n$text',
          purpose: 'summary',
          tokenLimit: 160,
        );
      } catch (_) {
        // Keep the extractive summary.
      }
    }
    conversationSummary = summary;
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('INSERT INTO conversation_summaries(conversation_id,summary,covers_until,created) VALUES(?,?,?,?)', [id, summary, now, now]);
    _db.execute('UPDATE conversations SET summary=? WHERE id=?', [summary, id]);
    conversations = conversations
        .map((c) => c.id == id ? Conversation(id: c.id, title: c.title, created: c.created, updated: c.updated, model: c.model, summary: summary) : c)
        .toList();
    notifyListeners();
  }

  // Horizon & briefings ------------------------------------------------------------
  String horizonBrief = '';
  String horizonBriefAt = '';

  Future<void> summarizeHorizon() async {
    if (generating) return;
    if (articles.isEmpty) {
      status = 'Sync some stories first — then the AI can brief you.';
      notifyListeners();
      return;
    }
    final source = articles.take(8).map((a) => '- ${a.title} (${a.source})').join('\n');
    try {
      final answer = await _complete(
        'You are the editor of a personal news digest called Horizon. '
        'Write one short briefing of 4–6 sentences for the reader, in their '
        'language, based only on these headlines. Group related stories, '
        'say what matters and why, and do not invent facts or links.\n\n'
        'Headlines:\n$source',
        purpose: 'horizon',
        tokenLimit: 220,
        temp: .2,
      );
      if (answer.isNotEmpty) {
        horizonBrief = answer;
        horizonBriefAt = DateTime.now().toIso8601String();
        _setSetting('horizonBrief', horizonBrief);
        _setSetting('horizonBriefAt', horizonBriefAt);
        _saveBriefing(answer, mode: 'model');
        status = 'Horizon brief is ready.';
      }
    } catch (e) {
      status = 'Horizon brief unavailable: ${_human(e)}';
    }
    notifyListeners();
  }

  void _loadBriefings() {
    if (_database == null) return;
    briefings = _db
        .select('SELECT * FROM briefings ORDER BY generated_at DESC LIMIT 30')
        .map((r) => Briefing(
              id: r['id'] as String,
              text: r['text'] as String? ?? '',
              generatedAt: DateTime.fromMillisecondsSinceEpoch(r['generated_at'] as int? ?? 0),
              mode: r['mode'] as String? ?? 'model',
              model: r['model'] as String? ?? '',
              category: r['category'] as String? ?? '',
            ))
        .toList();
  }

  Briefing _saveBriefing(String text, {required String mode, String category = ''}) {
    final b = Briefing(
      id: 'b-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
      text: text,
      generatedAt: DateTime.now(),
      mode: mode,
      model: mode == 'model' ? (ai.activeProvider(hasLocalModel: hasLocalModel, provider: provider)?.modelName ?? '') : '',
      category: category,
    );
    _db.execute('INSERT OR REPLACE INTO briefings(id,text,generated_at,model,mode,category) VALUES(?,?,?,?,?,?)',
        [b.id, b.text, b.generatedAt.millisecondsSinceEpoch, b.model, b.mode, b.category]);
    briefings.insert(0, b);
    return b;
  }

  /// Deterministic, link-preserving briefing used when no AI engine is
  /// configured (or on request). Never calls the network.
  String buildLocalBriefing({String category = ''}) {
    final pool = category.isEmpty
        ? articles
        : articles.where((a) => a.topic == category || a.topic.toLowerCase() == category.toLowerCase()).toList();
    final top = pool.take(6).toList();
    if (top.isEmpty) return 'No stories yet${category.isEmpty ? '' : ' in $category'}. Sync your sources to get a briefing.';
    final b = StringBuffer('Your briefing · ${DateTime.now().toIso8601String().substring(0, 10)}\n\n');
    final byTopic = <String, List<Article>>{};
    for (final a in top) {
      byTopic.putIfAbsent(a.topic, () => []).add(a);
    }
    for (final entry in byTopic.entries) {
      b.writeln('${entry.key}:');
      for (final a in entry.value) {
        b.writeln('• ${a.title} — ${a.source} (${timeAgo(a.published)}) · ${a.url}');
      }
      b.writeln();
    }
    return b.toString().trim();
  }

  /// Generates a briefing for [category] with the model when available, else
  /// saves the deterministic local briefing.
  Future<void> generateBriefing({String category = ''}) async {
    if (generating) return;
    final pool = category.isEmpty ? articles : articles.where((a) => a.topic == category).toList();
    if (pool.isEmpty) {
      status = 'No stories to brief yet.';
      notifyListeners();
      return;
    }
    final local = buildLocalBriefing(category: category);
    if (!aiConfigured) {
      _saveBriefing(local, mode: 'local', category: category);
      status = 'Saved a link-based briefing (no AI model configured).';
      notifyListeners();
      return;
    }
    try {
      final top = pool.take(10).map((a) => '- ${a.title} (${a.source})').join('\n');
      final answer = await _complete(
        'You are the editor of a personal news briefing. Write 4–6 concise sentences for the reader in their language using ONLY these headlines. '
        'Group related stories, explain what matters and why, do not invent facts or links, and do not repeat this instruction.\n\n'
        '${category.isEmpty ? '' : 'Category: $category\n'}Headlines:\n$top',
        purpose: 'briefing',
        tokenLimit: 260,
        temp: .25,
      );
      if (answer.isNotEmpty) {
        _saveBriefing(answer, mode: 'model', category: category);
        status = 'Briefing saved.';
      }
    } catch (e) {
      _saveBriefing(local, mode: 'local', category: category);
      status = 'AI briefing unavailable (${_human(e)}). Saved a link-based briefing instead.';
    }
    notifyListeners();
  }

  void deleteBriefing(String id) {
    _db.execute('DELETE FROM briefings WHERE id=?', [id]);
    briefings.removeWhere((b) => b.id == id);
    notifyListeners();
  }

  Future<void> summarize(Article a) async {
    if (generating) return;
    try {
      final answer = await _complete(
        'Summarize this story in at most three plain sentences. Do not add facts that are not in the excerpt. Title: ${a.title}\nSource: ${a.source}\nExcerpt: ${a.body.take(4000)}',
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

  // Search ---------------------------------------------------------------------------
  /// Test seam for a fake custom search endpoint.
  String? testSearchEndpoint;

  WebSearchProvider? _searchProvider() {
    switch (searchProvider) {
      case 'brave':
        if (searchApiKey.trim().isEmpty) return null;
        return BraveSearchProvider(_http, searchApiKey.trim());
      case 'tavily':
        if (searchApiKey.trim().isEmpty) return null;
        return TavilySearchProvider(_http, searchApiKey.trim());
      case 'custom':
        final endpoint = testSearchEndpoint ?? searchEndpoint;
        if (SafeHttp.safeEndpoint(endpoint) == null) return null;
        return CustomSearchProvider(_http, endpoint, key: searchApiKey.trim());
      default:
        return null;
    }
  }

  void configureSearch({String? provider, String? key, String? endpoint}) {
    if (provider != null) searchProvider = provider;
    if (key != null) {
      searchApiKey = key.trim();
      unawaited(secrets.write('search', searchApiKey));
    }
    if (endpoint != null) searchEndpoint = endpoint.trim();
    _setSetting('searchProvider', searchProvider);
    _setSetting('searchEndpoint', searchEndpoint);
    if (_database != null) _db.execute('DELETE FROM settings WHERE k=?', ['searchApiKey']);
    notifyListeners();
  }

  /// Searches local news first; when a live provider is explicitly configured
  /// and [live] is true it is queried too and its snippets are marked as web
  /// results.
  Future<SearchOutcome> searchNews(String query, {bool live = false}) async {
    final q = query.trim();
    if (q.isEmpty) return const SearchOutcome(kind: 'none', query: '', status: 'Type something to search.');
    final local = rag.search(q, limit: 12).map((h) => h.article).toList();
    _db.execute('INSERT INTO search_history(query,at,kind) VALUES(?,?,?)', [q, DateTime.now().millisecondsSinceEpoch, live ? 'web' : 'local']);
    _db.execute('DELETE FROM search_history WHERE id NOT IN (SELECT id FROM search_history ORDER BY at DESC LIMIT 30)');
    if (live && _searchProvider() != null) {
      searching = true;
      searchStatus = 'Searching the web…';
      notifyListeners();
      try {
        final results = await _searchProvider()!.search(q, limit: 6);
        webResults = results;
        final out = SearchOutcome(
          kind: 'web',
          query: q,
          local: local,
          web: results,
          status: results.isEmpty ? 'The web search returned no results.' : '${results.length} web results · ${local.length} local stories.',
        );
        searchHistory.insert(0, out);
        return out;
      } catch (e) {
        final out = SearchOutcome(kind: 'local', query: q, local: local, status: 'Web search failed: ${_human(e)}. Showing local news.');
        searchHistory.insert(0, out);
        return out;
      } finally {
        searching = false;
        searchStatus = '';
        notifyListeners();
      }
    }
    webResults = [];
    final out = SearchOutcome(kind: 'local', query: q, local: local, status: '${local.length} local stories.');
    searchHistory.insert(0, out);
    return out;
  }

  // Onboarding ---------------------------------------------------------------------
  void completeOnboarding() {
    _setSetting('onboardingDone', 'true');
    showOnboarding = false;
    notifyListeners();
  }

  // Diagnostics ---------------------------------------------------------------------
  String exportDiagnostics() {
    final info = _database?.info();
    final b = StringBuffer();
    b.writeln('Vamjoke News diagnostics');
    b.writeln('Generated: ${DateTime.now().toIso8601String()}');
    b.writeln('Build: local V2 working tree (version not bumped; not published)');
    b.writeln('Platform: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
    b.writeln('Dart: ${Platform.version.split(' ').first}  CPUs: ${Platform.numberOfProcessors}');
    b.writeln();
    b.writeln('[Database]');
    b.writeln('Path: ${info?.path ?? 'n/a'}');
    b.writeln('SQLite: ${info?.sqliteVersion ?? 'n/a'}  schema v${info?.userVersion ?? 0}  FTS5: ${info?.fts5 ?? false}');
    b.writeln('Status: ${info?.status ?? 'n/a'}${info?.recoveredFromBackup == true ? ' (recovered from backup)' : ''}');
    b.writeln('Articles: ${articles.length}  saved: ${saved.length}  conversations: ${conversations.length}  briefings: ${briefings.length}');
    b.writeln();
    b.writeln('[AI]');
    b.writeln('Local model: ${_localProvider.modelName.isEmpty ? 'none' : _localProvider.modelName}');
    b.writeln('Loaded: ${_localProvider.isLoaded}  backend: ${_localProvider.backend}');
    b.writeln('Provider preference: $provider  effective: ${_preferLocal ? 'local' : 'online'}');
    b.writeln('Online configured: $onlineConfigured  key: ${SecretStore.mask(apiKey)}  model: ${apiModel.isEmpty ? 'n/a' : apiModel}');
    b.writeln('Context: $contextSize (effective $effectiveContext)  threads: $effectiveThreads  accel: $useAccelerator');
    b.writeln(engineSupport.isEmpty ? 'Engine: not probed' : engineSupport);
    b.writeln();
    b.writeln('[Search]');
    b.writeln('Live search: $searchProvider  key: ${SecretStore.mask(searchApiKey)}  endpoint: ${searchEndpoint.isEmpty ? 'n/a' : searchEndpoint}');
    b.writeln();
    b.writeln('[Sync]');
    b.writeln('Last sync: $lastSync  auto: $autoCollect every $interval d  wifiOnly: $wifiOnly  batterySafe: $batterySafe');
    b.writeln('Feeds: ${feeds.where((f) => f.enabled).length}/${feeds.length} enabled  topics: ${topics.where((t) => t.enabled).length}/${topics.length} enabled');
    for (final f in feeds) {
      b.writeln(' - ${f.name}: ${f.kind}${f.lastOk != null ? ' last ok ${f.lastOk!.toIso8601String()}' : ''}${f.lastError != null ? ' last error ${f.lastError}' : ''}');
    }
    b.writeln();
    b.writeln('[Chess]');
    b.writeln('Pawn: ${pawnAvailable ? 'loaded (${p.basename(pawnWeightsPath!)})' : (pawnWeightsPath == null ? 'not installed (built-in minimax / LLM only)' : 'weights present but not loaded yet')}');
    b.writeln('Last engine: $chessEngineName  source: $chessSource');
    b.writeln();
    b.writeln('[Network]');
    b.writeln('Cloud: $cloudState');
    diagnosticsReport = b.toString();
    return diagnosticsReport;
  }

  // Chess ------------------------------------------------------------------------------
  String chessSource = 'engine';
  String chessLastMove = '';
  String chessModelReply = '';
  String chessEngineName = 'Built-in minimax';

  PawnModel? _pawn;
  String? _pawnTried; // path we already attempted to load (avoid retrying a broken file)

  /// Pawn weights placed in the app's data folder (`<support>/models/pawn*.safetensors`)
  /// are picked up automatically; no native runtime is needed for this engine.
  String? get pawnWeightsPath {
    final dir = Directory(p.join(_support!.path, 'models'));
    if (!dir.existsSync()) return null;
    final files = dir.listSync().whereType<File>().where((f) => p.basename(f.path).toLowerCase().startsWith('pawn') && f.path.toLowerCase().endsWith('.safetensors')).toList()..sort((a, b) => a.path.compareTo(b.path));
    return files.isEmpty ? null : files.first.path;
  }

  /// True only when the Pawn network is actually loaded and usable.
  bool get pawnAvailable => _pawn != null;

  /// Loads Pawn lazily from the models folder. Returns null when no weights
  /// are present or the file cannot be parsed — the caller then falls back to
  /// the built-in minimax, and [chessEngineName] never claims Pawn.
  PawnModel? ensurePawn() {
    if (_pawn != null) return _pawn;
    final path = pawnWeightsPath;
    if (path == null || _pawnTried == path) return null;
    _pawnTried = path;
    try {
      _pawn = PawnModel.load(path);
    } catch (e) {
      _pawn = null;
      status = 'Pawn weights could not be loaded: ${_human(e)}';
    }
    return _pawn;
  }

  /// Move chosen by Pawn (searchless network), or null when unavailable / illegal.
  String? _pawnMove() {
    final model = ensurePawn();
    if (model == null) return null;
    try {
      final ev = model.bestMove(game);
      final slot = legalSlots(game, encodeBoard(game).flip).firstWhere((s) => s.index == ev.bestIndex, orElse: () => const PawnSlot(-1, ''));
      if (slot.index < 0) return null;
      return slot.uci;
    } catch (_) {
      return null;
    }
  }

  Future<void> chessMove(String uci, {bool model = false}) async {
    if (game.over) return;
    if (!game.playText(uci)) return;
    chessReply = model ? 'Choosing a reply with the model…' : 'Your move. White plays first.';
    notifyListeners();
    if (!game.over) await _aiChess(useModel: model);
  }

  /// Plays Black's reply. Priority:
  ///  1. the configured LLM (local GGUF or online) when [useModel] is true —
  ///     or whenever no local neural engine is installed;
  ///  2. Pawn (local, searchless) when its weights are present;
  ///  3. the built-in minimax as the final, always-legal fallback.
  Future<void> _aiChess({bool useModel = false}) async {
    final legal = game.legalMoves();
    if (legal.isEmpty) return;
    String? chosen;
    var source = 'engine';
    var engine = 'Built-in minimax';

    Future<bool> tryModel() async {
      if (!aiConfigured) return false;
      final options = legal.take(24).map((m) => '${m.uci} (${m.san})').join(', ');
      final prompt = 'You are playing a chess game as Black. Position (FEN): ${game.fen}\n'
          'Choose exactly one move from this legal list: $options\n'
          'Answer with only the move in UCI notation (for example e7e5).';
      try {
        final reply = await _completePlain(prompt, tokenLimit: 16, temp: 0);
        chessModelReply = reply;
        final picked = game.chooseFromModel(reply);
        if (picked != null) {
          chosen = picked;
          source = 'model';
          engine = 'Model';
          return true;
        }
      } catch (_) {}
      return false;
    }

    void tryPawn() {
      final move = _pawnMove();
      if (move != null) {
        chosen = move;
        source = 'pawn';
        engine = 'Pawn';
      }
    }

    if (useModel) {
      if (!await tryModel()) tryPawn();
    } else {
      tryPawn();
      if (chosen == null) await tryModel();
    }
    if (chosen == null) {
      chosen = game.bestMove(depth: 2) ?? legal.first.uci;
      source = 'engine';
      engine = 'Built-in minimax';
    }
    var finalMove = chosen!;
    if (!game.playText(finalMove)) {
      finalMove = legal.first.uci;
      source = 'engine';
      engine = 'Built-in minimax';
      if (!game.playText(finalMove)) return;
    }
    chessSource = source;
    chessEngineName = engine;
    chessLastMove = finalMove;
    chessReply = game.over
        ? game.outcome
        : source == 'model'
            ? 'Model played ${game.history.last}. Your move.'
            : source == 'pawn'
                ? 'Pawn played ${game.history.last}. Your move.'
                : 'Engine played ${game.history.last}. Your move.';
    notifyListeners();
  }

  void newChessGame() {
    if (generating) return;
    game.reset();
    chessReply = 'Fresh board. White plays first.';
    notifyListeners();
  }
}

/// Fetcher that routes adapter requests through the store's conditional cache.
class _FetchAdapter implements HttpFetcher {
  _FetchAdapter(this.store, {required this.bypass});
  final AppStore store;
  final bool bypass;

  @override
  Future<FetchResult> get(String url, {Map<String, String> headers = const {}, Duration timeout = const Duration(seconds: 18)}) async {
    final body = await store._cachedGet(url, bypass: bypass);
    if (body == null) throw http.ClientException('Feed returned no content');
    return FetchResult(statusCode: 200, body: body);
  }
}

extension on String {
  String take(int n) => length <= n ? this : substring(0, n);
}

/// Names of the ggml devices the bundled runtime exposes (CPU, HTP0, ...).
/// Run inside [Isolate.run].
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
