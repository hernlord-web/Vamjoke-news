import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vamjoke_news/domain.dart';
import 'package:vamjoke_news/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(
    () async => dir = await Directory.systemTemp.createTemp('vamjoke-test-'),
  );
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test(
    'chess: Pawn weights in the models folder play the reply; minimax stays the fallback',
    () async {
      const weights = '/tmp/pawn_w/pawn-1m.safetensors';
      final store = AppStore(support: dir, testHttp: MockClient((_) async => http.Response('', 502)));
      await store.init();
      expect(store.pawnAvailable, isFalse);
      expect(store.pawnWeightsPath, isNull);
      expect(store.diagnosticsReport, isEmpty);
      // No weights: minimax answers and nothing claims Pawn.
      await store.chessMove('e2e4');
      expect(store.chessSource, 'engine');
      expect(store.chessEngineName, 'Built-in minimax');
      expect(store.chessReply, contains('Engine played'));
      expect(store.diagnosticsReport, isEmpty);
      final report = store.exportDiagnostics();
      expect(report, contains('[Chess]'));
      expect(report, contains('Pawn: not installed'));
      store.disposeResources();

      if (!File(weights).existsSync()) return; // real weights are optional
      final dir2 = await Directory.systemTemp.createTemp('vamjoke-pawn-');
      addTearDown(() async {
        if (await dir2.exists()) await dir2.delete(recursive: true);
      });
      final models = Directory('${dir2.path}/models')..createSync(recursive: true);
      File(weights).copySync('${models.path}/pawn-1m.safetensors');
      final s2 = AppStore(support: dir2, testHttp: MockClient((_) async => http.Response('', 502)));
      await s2.init();
      expect(s2.pawnWeightsPath, endsWith('pawn-1m.safetensors'));
      expect(s2.pawnAvailable, isFalse, reason: 'loaded lazily on first chess move');
      await s2.chessMove('e2e4');
      expect(s2.chessSource, 'pawn');
      expect(s2.chessEngineName, 'Pawn');
      expect(s2.chessReply, contains('Pawn played'));
      expect(s2.pawnAvailable, isTrue);
      expect(s2.chessLastMove, isNotEmpty);
      expect(s2.game.legalMoves().isEmpty, isFalse);
      // A corrupt file never claims Pawn and still yields a legal minimax move.
      s2.disposeResources();
      final bad = Directory('${dir2.path}/models');
      for (final f in bad.listSync().whereType<File>()) {
        f.deleteSync();
      }
      File('${bad.path}/pawn-broken.safetensors').writeAsStringSync('not a safetensors file');
      final s3 = AppStore(support: dir2, testHttp: MockClient((_) async => http.Response('', 502)));
      await s3.init();
      await s3.chessMove('e2e4');
      expect(s3.pawnAvailable, isFalse);
      expect(s3.chessSource, 'engine');
      expect(s3.chessEngineName, 'Built-in minimax');
      expect(s3.status, isNot(contains('Setup error')));
      s3.disposeResources();
    },
  );

  test(
    'RSS and Atom ingest, cache, conditional refresh, expiry and saved stories',
    () async {
      var requests = 0, status = 200, conditional = false;
      final client = MockClient((request) async {
        requests++;
        if (request.url.host == 'news.test') {
          conditional = request.headers['If-None-Match'] == 'v1';
          if (status == 304) return http.Response('', 304);
          return http.Response(
            '''<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><item><title>Fresh &amp; local</title><link>https://news.test/a?utm_source=rss</link><description>Hello</description><pubDate>${DateTime.now().toUtc().toIso8601String()}</pubDate></item></channel></rss>''',
            200,
            headers: {'etag': 'v1'},
          );
        }
        return http.Response(
          '<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><entry><title>Atom story</title><link href="https://atom.test/post"/><summary>World</summary><updated>${DateTime.now().toUtc().toIso8601String()}</updated></entry></feed>',
          200,
        );
      });
      final docs = await Directory.systemTemp.createTemp('vamjoke-docs-');
      addTearDown(() async {
        if (await docs.exists()) await docs.delete(recursive: true);
      });
      final store = AppStore(support: dir, documents: docs, testHttp: client);
      await store.init();
      expect(store.ready, isTrue);
      expect(store.status, isNot(contains('Setup error')));
      for (final t in store.topics) {
        if (t.enabled) store.toggleTopic(t.name);
      }
      // toggleFeed flips the first row with the URL, so repeat until every
      // default feed is off (two BBC suggestions share one URL).
      for (final f in List.of(store.feeds)) {
        store.removeFeed(f.url);
      }
      expect(store.feeds, isEmpty);
      store.addFeed('My news', 'https://news.test/feed.xml', 'Local AI');
      store.addFeed('My atom', 'https://atom.test/feed.xml', 'Gaming');
      await store.sync();
      expect(store.status, isNot(contains('Setup error')));
      expect(
        requests,
        2,
        reason:
            store.status +
            ' feeds=' +
            store.feeds.where((f) => f.enabled).map((f) => f.url).join(','),
      );
      expect(store.articles, hasLength(2));
      expect(
        store.articles.firstWhere((a) => a.source == 'My news').url,
        'https://news.test/a',
      );
      expect(
        store.articles.firstWhere((a) => a.source == 'My news').summary,
        'Hello',
      );
      await store.sync();
      expect(requests, 2, reason: 'fresh feeds must use the 8h cache');
      status = 304;
      await store.sync(bypass: true);
      expect(requests, 4);
      expect(conditional, isTrue);
      expect(store.articles, hasLength(2));
      final saved = store.articles.first;
      store.toggleSaved(saved);
      expect(store.isSaved(saved), isTrue);
      store.toggleSaved(saved);
      expect(store.isSaved(saved), isFalse);
      store.toggleSaved(saved);
      await store.clearOld(includingSaved: true);
      expect(store.articles, isEmpty);
      store.disposeResources();
    },
  );
  test(
    'failed feeds are bounded and do not crash; bad model endpoint stays safe',
    () async {
      final client = MockClient(
        (request) async => http.Response('not a feed', 502),
      );
      final docs = await Directory.systemTemp.createTemp('vamjoke-docs-');
      addTearDown(() async {
        if (await docs.exists()) await docs.delete(recursive: true);
      });
      final store = AppStore(support: dir, documents: docs, testHttp: client);
      await store.init();
      for (final t in store.topics) {
        if (t.enabled) store.toggleTopic(t.name);
      }
      for (final url
          in store.feeds.where((f) => f.enabled).map((f) => f.url).toSet()) {
        store.toggleFeed(url);
      }
      store.addFeed('Broken', 'https://broken.test/rss', 'Tech');
      await store.sync();
      expect(store.busy, isFalse);
      expect(store.status, contains('could not be reached'));
      expect(store.articles, isEmpty);
      store.addFeed('Reject', 'http://192.168.1.3/feed', 'Tech');
      expect(store.feeds.any((f) => f.name == 'Reject'), isFalse);
      store.disposeResources();
    },
  );

  test('online API is used when selected, local Ollama needs no key, and chat streams', () async {
    final seen = <http.BaseRequest>[];
    final client = MockClient((request) async {
      seen.add(request);
      if (request.url.host == 'api.example.test') {
        if (request.headers['Authorization'] == null) {
          return http.Response('{"error":"missing key"}', 401);
        }
        if (request.headers['Accept'] == 'text/event-stream') {
          return http.Response(
            'data: {"choices":[{"delta":{"content":"Online "}}]}\n'
            'data: {"choices":[{"delta":{"content":"answer"}}]}\n'
            'data: [DONE]\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        return http.Response(
          '{"choices":[{"message":{"role":"assistant","content":"Online answer"}}]}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.host == 'localhost') {
        // Local OpenAI-compatible server (Ollama): SSE stream, no key.
        return http.Response(
          'data: {"choices":[{"delta":{"content":"Local "}}]}\n'
          'data: {"choices":[{"delta":{"content":"server"}}]}\n'
          'data: [DONE]\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }
      return http.Response('', 502);
    });
    final docs = await Directory.systemTemp.createTemp('vamjoke-docs-');
    addTearDown(() async {
      if (await docs.exists()) await docs.delete(recursive: true);
    });
    final store = AppStore(support: dir, documents: docs, testHttp: client);
    await store.init();

    // Online provider without a key must fail cleanly, not crash.
    store.updateConfig(provider: 'online', apiUrl: 'https://api.example.test/v1/chat/completions', apiModel: 'm1');
    await store.sendChat('hello');
    expect(store.chat, isNotEmpty);
    expect(store.chat.last['role'], 'assistant');
    expect(store.chat.last['content'], contains('API key'));
    expect(seen, isEmpty, reason: 'no request should be sent without a key');

    // With a key the online endpoint answers.
    store.updateConfig(apiKey: 'sk-test');
    await store.sendChat('hello again');
    expect(store.chat.last['content'], 'Online answer');
    expect(seen.last.headers['Authorization'], 'Bearer sk-test');

    // Localhost OpenAI-compatible server works with an empty key and streams.
    store.updateConfig(apiUrl: 'http://localhost:11434/v1/chat/completions', apiModel: 'qwen2.5:3b', apiKey: '');
    await store.sendChat('hi local');
    expect(store.chat.last['content'], 'Local server');
    expect(seen.last.headers['Authorization'], isNull);
    expect(seen.last.headers['Accept'], 'text/event-stream');
    store.disposeResources();
  });

  test('manual sync (bypass) refetches fresh feeds and clears the stuck guard', () async {
    var hits = 0;
    final client = MockClient((request) async {
      hits++;
      return http.Response(
        '''<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><item><title>Story $hits</title><link>https://news.test/s$hits</link><description>Body</description><pubDate>${DateTime.now().toUtc().toIso8601String()}</pubDate></item></channel></rss>''',
        200,
      );
    });
    final docs = await Directory.systemTemp.createTemp('vamjoke-docs-');
    addTearDown(() async {
      if (await docs.exists()) await docs.delete(recursive: true);
    });
    final store = AppStore(support: dir, documents: docs, testHttp: client);
    await store.init();
    for (final t in store.topics) {
      if (t.enabled) store.toggleTopic(t.name);
    }
    for (final f in List.of(store.feeds)) {
      store.removeFeed(f.url);
    }
    store.addFeed('My news', 'https://news.test/feed.xml', 'Local AI');
    await store.sync();
    final first = hits;
    expect(first, greaterThanOrEqualTo(1));
    // A normal sync inside the 8h cache window does not hit the network...
    await store.sync();
    expect(hits, first);
    // ...but the Sync button (bypass) always fetches fresh content.
    await store.sync(bypass: true);
    expect(hits, first + 1);
    expect(store.status, contains('Synced'));
    expect(store.busy, isFalse);
    // A leftover busy flag from a hung sync older than 3 minutes is ignored
    // (a recent one still blocks the button, as intended).
    store.busy = true;
    await store.sync(bypass: true);
    expect(hits, first + 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(store.status, contains('Synced'));
    expect(store.busy, isTrue, reason: 'recent busy keeps the guard');
    store.busy = false;
    store.disposeResources();
  });

  test('chat sends only the question, horizon brief and chess use the configured model', () async {
    final bodies = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      bodies.add(body);
      final prompt = ((body['messages'] as List).last)['content'] as String;
      String reply = 'ok';
      if (prompt.contains('Position (FEN)')) reply = 'e7e5';
      if (prompt.contains('Horizon')) reply = 'Today: one story dominates.';
      if (body['stream'] != true) {
        return http.Response(
          jsonEncode({'choices': [{'message': {'role': 'assistant', 'content': reply}}]}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        'data: {"choices":[{"delta":{"content":"Direct answer"}}]}\n'
        'data: [DONE]\n',
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    final docs = await Directory.systemTemp.createTemp('vamjoke-docs-');
    addTearDown(() async {
      if (await docs.exists()) await docs.delete(recursive: true);
    });
    final store = AppStore(support: dir, documents: docs, testHttp: client);
    await store.init();
    store.updateConfig(
      provider: 'online',
      apiUrl: 'https://api.example.test/v1/chat/completions',
      apiModel: 'm1',
      apiKey: 'sk-test',
    );
    expect(store.aiConfigured, isTrue);
    store.updateConfig(apiKey: '');
    expect(store.aiConfigured, isFalse);
    store.updateConfig(apiKey: 'sk-test');

    // Chat: the newest question is sent on its own, not the whole transcript.
    await store.sendChat('first question');
    await store.sendChat('second question');
    final chatPrompt = ((bodies.last['messages'] as List).last)['content'] as String;
    expect(chatPrompt, startsWith('second question'));
    expect(chatPrompt, isNot(contains('first question')));
    expect(store.chat.last['content'], 'Direct answer');

    // Horizon brief: stored and persisted.
    final a = Article(
      id: 'x',
      url: 'https://news.test/x',
      title: 'Top story',
      source: 'news.test',
      published: DateTime.now(),
      created: DateTime.now(),
      topic: 'Local AI',
      summary: '',
    );
    store.articles
      ..clear()
      ..add(a);
    await store.summarizeHorizon();
    expect(store.horizonBrief, contains('one story dominates'));
    expect(store.horizonBriefAt, isNotEmpty);

    // Chess: the model's move is matched to the legal list and played.
    await store.chessMove('e2e4', model: true);
    expect(store.chessSource, 'model');
    expect(store.chessLastMove, isNotEmpty);
    expect(store.chessReply, contains('Model played'));
    expect(store.busy, isFalse);
    store.disposeResources();
  });
}
