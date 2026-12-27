import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vamjoke_news/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an uploaded GGUF always wins over a configured online API', () async {
    var apiCalls = 0;
    final client = MockClient((request) async {
      if (request.url.host != 'news.google.com') {
        if (request.url.host == 'api.example.test') apiCalls++;
        return http.Response('{}', 500);
      }
      final topic = request.url.queryParameters['q'] ?? 'all';
      final name = topic.split(' ').first;
      return http.Response(
        '<?xml version="1.0"?><rss version="2.0"><channel><title>$name</title>'
        '<item><title>$name story</title><link>https://news.test/$name</link>'
        '<description>Body</description>'
        '<pubDate>${DateTime.now().toUtc().toIso8601String()}</pubDate></item>'
        '</channel></rss>',
        200,
      );
    });
    final dir = await Directory.systemTemp.createTemp('vamjoke-p-');
    final docs = await Directory.systemTemp.createTemp('vamjoke-pd-');
    addTearDown(() async {
      for (final d in [dir, docs]) {
        if (await d.exists()) await d.delete(recursive: true);
      }
    });
    final store = AppStore(support: dir, documents: docs, testHttp: client);
    await store.init();
    await store.sync();
    expect(store.articles, isNotEmpty);
    expect(store.feeds, isNotEmpty);
    expect(store.topics.where((t) => t.name == 'Gaming'), isNotEmpty);
    store.selectTopic('Gaming');
    expect(store.filtered.every((a) => a.topic == 'Gaming'), isTrue);
    store.selectTopic('All');

    // Online API configured, no GGUF: API is the fallback.
    store.updateConfig(
      provider: 'online',
      apiUrl: 'https://api.example.test/v1/chat/completions',
      apiModel: 'm1',
      apiKey: 'sk-test',
    );
    expect(store.aiConfigured, isTrue);
    expect(store.usesLocalAi, isFalse);

    // A broken/empty GGUF placeholder still counts as "uploaded" here only if
    // the file exists; simulate a real model file present on disk.
    final gguf = File('${dir.path}/tiny.gguf')..writeAsBytesSync([1, 2, 3]);
    store.activeModel = gguf.path;
    expect(store.hasLocalModel, isTrue);
    expect(store.usesLocalAi, isTrue);
    expect(store.aiConfigured, isTrue);
    expect(apiCalls, 0);

    // Even if the provider selection says "online", the GGUF wins.
    store.updateConfig(provider: 'online');
    expect(store.usesLocalAi, isTrue);
    expect(apiCalls, 0);

    // Removing the GGUF falls back to the API (selection is still online).
    gguf.deleteSync();
    store.models.clear();
    expect(store.hasLocalModel, isFalse);
    expect(store.usesLocalAi, isFalse);
    expect(store.aiConfigured, isTrue);
    // With no GGUF and the default local selection, AI is simply unset.
    store.updateConfig(provider: 'local');
    expect(store.usesLocalAi, isTrue);
    expect(store.aiConfigured, isFalse);
    store.disposeResources();
  });

  test('GGUF without an API key still enables AI features (offline)', () async {
    final dir = await Directory.systemTemp.createTemp('vamjoke-p2-');
    final docs = await Directory.systemTemp.createTemp('vamjoke-p2d-');
    addTearDown(() async {
      for (final d in [dir, docs]) {
        if (await d.exists()) await d.delete(recursive: true);
      }
    });
    final store = AppStore(support: dir, documents: docs);
    await store.init();
    final gguf = File('${dir.path}/tiny.gguf')..writeAsBytesSync([1, 2, 3]);
    store.activeModel = gguf.path;
    store.updateConfig(provider: 'online'); // stale selection stored earlier
    expect(store.usesLocalAi, isTrue);
    expect(store.aiConfigured, isTrue);
    store.disposeResources();
  });
}
