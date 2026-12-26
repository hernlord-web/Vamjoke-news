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

class LocalModel {
  const LocalModel(this.path, this.name, this.bytes);
  final String path, name;
  final int bytes;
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
  }) : supportOverride = support,
       documentsOverride = documents;
  final Directory? supportOverride, documentsOverride;
  final http.Client? testHttp;
  final FilePicker? testFilePicker;
  Database? _db;
  String _bootError = '';
  Directory? _support, _cache;
  http.Client? _httpClient;
  bool _httpReady = false;
  http.Client get _http => _httpClient!;
  bool ready = false, busy = false, generating = false, demo = false;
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

  String _human(Object e) {
    final s = e.toString();
    if (s.contains('SocketException') ||
        s.contains('ClientException') ||
        s.contains('TimeoutException'))
      return 'You appear to be offline. Saved stories and local models still work.';
    if (s.contains('401') || s.contains('403'))
      return 'The provider rejected the API key or request permissions.';
    if (s.contains('429'))
      return 'The provider is rate limiting requests. Try again later.';
    if (s.contains('out of memory') ||
        s.contains('failed to allocate') ||
        s.contains('alloc'))
      return 'Not enough memory for this model and context. Close other apps or reduce context.';
    if (s.contains('Unsupported GGUF') ||
        s.contains('unknown model architecture') ||
        s.contains('load model failed'))
      return 'This GGUF architecture is not supported by the installed runtime. Choose a compatible quantized model.';
    return s.length > 180 ? '${s.substring(0, 180)}…' : s;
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
    _persist();
    _schedule();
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

  Future<void> sync({bool bypass = false, String? specificUrl}) async {
    if (busy || !ready || _db == null) return;
    busy = true;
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

  Future<void> _scanModels() async {
    final list = <LocalModel>[];
    final directory = Directory(p.join(_support!.path, 'models'));
    await directory.create(recursive: true);
    await for (final file in directory.list()) {
      if (file is File && file.path.toLowerCase().endsWith('.gguf')) {
        final length = await file.length();
        if (length >= 8)
          list.add(LocalModel(file.path, p.basename(file.path), length));
      }
    }
    list.sort((a, b) => a.name.compareTo(b.name));
    models = list;
    if (activeModel != null && !models.any((m) => m.path == activeModel))
      activeModel = null;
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
      final request = http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = 'VamjokeNews/1.0';
      final response = await _http
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw http.ClientException(
          'Download returned HTTP ${response.statusCode}',
        );
      }
      if ((response.contentLength ?? 0) > 1024 * 1024 * 1024)
        throw const FormatException('Download exceeds the 1 GB limit.');
      final sink = File(temp).openWrite();
      var bytes = 0, lastTick = DateTime.now();
      await for (final chunk in response.stream) {
        bytes += chunk.length;
        if (bytes > 1024 * 1024 * 1024) {
          await sink.close();
          throw const FormatException('Download exceeded the 1 GB limit.');
        }
        sink.add(chunk);
        if (DateTime.now().difference(lastTick).inMilliseconds > 350) {
          status =
              'Downloading $name · ${(bytes / 1048576).toStringAsFixed(1)} MB${(response.contentLength ?? 0) > 0 ? ' / ${((response.contentLength ?? 0) / 1048576).toStringAsFixed(1)} MB' : ''}';
          lastTick = DateTime.now();
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();
      if ((response.contentLength ?? 0) > 0 && bytes != response.contentLength)
        throw const FormatException('Download was interrupted; try again.');
      final file = File(temp);
      final magic = await file.openRead(0, 4).expand((x) => x).toList();
      if (magic.length != 4 || String.fromCharCodes(magic) != 'GGUF') {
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
          'Downloaded $name. Ready for offline chat; model loads on first use.';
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

  Future<void> importModel() async {
    if (busy) return;
    try {
      final result = await (testFilePicker ?? FilePicker.platform).pickFiles(
        type: FileType.custom,
        allowedExtensions: ['gguf'],
        allowMultiple: false,
        withData: false,
      );
      final file = result?.files.firstOrNull;
      if (file == null) return;
      if (file.size > 12 * 1024 * 1024 * 1024) {
        status =
            'Choose a GGUF under 12 GB. Tiny quantized models are recommended.';
        notifyListeners();
        return;
      }
      if (file.path == null && file.bytes == null) {
        status =
            'The file picker did not provide access to this model. Copy it to app storage and try again.';
        notifyListeners();
        return;
      }
      busy = true;
      status = 'Importing GGUF into private app storage…';
      notifyListeners();
      final name = p
          .basename(file.name)
          .replaceAll(RegExp(r'[^a-zA-Z0-9._ -]'), '_');
      final target = p.join(_support!.path, 'models', name);
      final temp = '$target.importing';
      RandomAccessFile? output;
      try {
        output = await File(temp).open(mode: FileMode.write);
        if (file.path != null) {
          final source = await File(file.path!).open();
          try {
            const chunk = 2 * 1024 * 1024;
            while (true) {
              final bytes = await source.read(chunk);
              if (bytes.isEmpty) break;
              await output.writeFrom(bytes);
              if (await output.length() > 12 * 1024 * 1024 * 1024) {
                throw const FormatException('Choose a GGUF under 12 GB.');
              }
            }
          } finally {
            await source.close();
          }
        } else if (file.bytes != null) {
          await output.writeFrom(file.bytes!);
        } else {
          status = 'Could not read the selected GGUF.';
          return;
        }
        await output.flush();
        await output.close();
        output = null;
        final header = await File(
          temp,
        ).openRead(0, 4).expand((b) => b).toList();
        if (header.length != 4 || String.fromCharCodes(header) != 'GGUF') {
          throw const FormatException('This file is not a GGUF model.');
        }
        await File(temp).rename(target);
      } catch (_) {
        await output?.close();
        if (await File(temp).exists()) await File(temp).delete();
        rethrow;
      }
      await _scanModels();
      activeModel = target;
      status = 'Model imported. Loading it on demand only.';
      modelState = 'Ready to load';
    } catch (e) {
      status = 'Import failed safely: ${_human(e)}';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> removeModel(LocalModel model) async {
    if (generating) return;
    await _disposeLocal();
    models.removeWhere((m) => m.path == model.path);
    if (activeModel == model.path) activeModel = null;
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
    activeModel = model.path;
    modelState = 'Ready to load on demand';
    notifyListeners();
  }

  LlamaEngine? _engine;
  EngineSession? _session;
  String? _sessionPath;
  /// Last native failure reason (e.g. unsupported CPU op) to show once.
  String? _nativeError;

  Future<void> _disposeLocal() async {
    final session = _session;
    final engine = _engine;
    _session = null;
    _engine = null;
    _sessionPath = null;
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

  Future<EngineSession?> _localSession(String purpose) async {
    final path = activeModel;
    if (path == null || !File(path).existsSync()) return null;
    if (_session != null && _sessionPath == purpose) return _session;
    await _disposeLocal();
    final threadsUsed = batterySafe ? min(2, threads) : threads;
    modelState = 'Loading GGUF with CPU · $threadsUsed threads…';
    notifyListeners();
    try {
      final engine = await LlamaEngine.spawn(
        libraryPath: _nativeLibraryPath(),
        modelParams: ModelParams(
          path: path,
          gpuLayers: 0, // CPU only: no GPU wake-ups, no Adreno/Mali heat spikes
          useMmap: true,
          useMlock: false,
        ),
        contextParams: ContextParams(
          nCtx: contextSize,
          nBatch: 128,
          nUbatch: 64,
          nThreads: threadsUsed,
          nThreadsBatch: threadsUsed,
          typeK: KvCacheType.q8_0,
          typeV: KvCacheType.q8_0,
          flashAttn: FlashAttention.auto,
          opOffload: false,
        ),
      ).timeout(const Duration(seconds: 90));
      final session = await engine.createSession();
      _engine = engine;
      _session = session;
      _sessionPath = purpose;
      _nativeError = null;
      modelState = 'Local GGUF · ${p.basename(path)}';
      notifyListeners();
      return _session;
    } catch (e) {
      await _disposeLocal();
      modelState = 'Could not load this GGUF';
      _nativeError = _human(e);
      notifyListeners();
      throw FormatException('This GGUF could not be loaded on this device: $_nativeError');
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
      if (!generating && provider == 'local') unloadModel();
    });
  }

  Timer? _idleTimer;

  /// Pull the JSON-ish answer out of whatever the model wrote.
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

  Future<String> _generate(
    String prompt, {
    required String purpose,
    int? tokenLimit,
    bool stream = false,
    double? temp,
  }) async {
    if (generating)
      throw const FormatException(
        'Another response is still generating. Stop it first.',
      );
    // Validate the configuration *before* entering the busy state so a missing
    // key or model name fails instantly instead of flashing "generating".
    if (provider == 'local') {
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
    streamStatus = provider == 'local' ? 'Thinking locally…' : 'Contacting provider…';
    notifyListeners();
    try {
      if (provider == 'local') {
        final session = await _localSession(purpose);
        if (session == null)
          throw const FormatException(
            'Import and select a GGUF model in Settings first.',
          );
        final template = _promptTemplate(prompt, _family());
        final useTemplate =
            _engine!.modelChatTemplate != null &&
            _engine!.modelChatTemplate!.isNotEmpty;
        // Render the model's embedded chat template when available. User/reply text is not inserted as a raw template.
        String? raw;
        if (useTemplate) {
          try {
            raw = await _engine!.renderChat([
              ChatMessage.system(
                'You are Vamjoke, a concise, accurate local assistant.',
              ),
              ChatMessage.user(prompt),
            ], addAssistant: true);
          } catch (_) {
            raw = null;
          }
        }
        final input = raw ?? template;
        final output = StringBuffer();
        final params = SamplerParams(
          temperature: temp ?? temperature,
          topK: 30,
          topP: .9,
          minP: .05,
          repeatPenalty: 1.08,
        );
        await for (final event in session.generate(
          prompt: input,
          addSpecial: false,
          maxTokens: tokenLimit ?? maxTokens,
          sampler: params,
        )) {
          if (stopRequested) break;
          if (event is TokenEvent) {
            output.write(event.text);
            if (stream) {
              _pending.write(event.text);
              streamStatus = output.toString();
              notifyListeners();
            }
          }
        }
        _scheduleIdleUnload();
        return _stripThink(output.toString());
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
      final recent = chat
          .skip(max(0, chat.length - 10))
          .map((m) => '${m['role']}: ${m['content']}')
          .join('\n');
      final prompt =
          'Conversation:\n${recent.take(9000)}\nReply to the latest user message. If you do not know, say so. Do not invent links or current events.';
      final answer = await _generate(prompt, purpose: 'chat', stream: true);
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
      // `_generate` toggles this on entry and clears it in its own finally;
      // mirror it here so an early throw (e.g. a missing API key) can never
      // leave the chat stuck in "generating" forever.
      generating = false;
      streamStatus = null;
    }
    notifyListeners();
  }

  Future<void> summarize(Article a) async {
    if (generating) return;
    try {
      final answer = await _generate(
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

  Future<void> chessMove(String uci, {bool model = false}) async {
    if (game.over) return;
    if (!game.playText(uci)) return;
    chessReply = model
        ? 'Checking a legal move…'
        : 'Your move. White plays first.';
    notifyListeners();
    if (!game.over) await _aiChess();
  }

  Future<void> _aiChess() async {
    final legal = game.legalMoves();
    final options = legal.take(12).map((m) => '${m.uci} (${m.san})').join(', ');
    var chosen = game.bestMove(depth: 2);
    try {
      final reply = await _generate(
        'You are choosing a move in chess. Only choose from these exact legal UCI moves: $options. Reply with only one UCI move.',
        purpose: 'chess',
        tokenLimit: 16,
        temp: 0,
        stream: true,
      );
      chosen = game.chooseFromModel(reply) ?? chosen;
    } catch (_) {
      chosen ??= legal.isEmpty ? null : legal.first.uci;
    }
    // Some minimal models lose the JSON or decline the task; the built-in bounded minimax supplies a safe fallback.
    if (chosen == null || !game.playText(chosen)) {
      chosen = game.bestMove(depth: 2) ?? legal.first.uci;
      if (!game.playText(chosen)) return;
    }
    chessReply = game.over
        ? game.outcome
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

extension on String {
  String take(int n) => length <= n ? this : substring(0, n);
}
