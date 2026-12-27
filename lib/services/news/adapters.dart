/// Source adapters. Each adapter knows how to turn one kind of source into
/// [RawItem]s; scheduling, caching and persistence live elsewhere.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/models.dart';
import 'feed_parser.dart';

/// Fetches the body of a URL, with conditional request headers supported.
abstract class HttpFetcher {
  Future<FetchResult> get(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 18),
  });
}

class FetchResult {
  FetchResult({required this.statusCode, required this.body, this.headers = const {}});
  final int statusCode;
  final String body;
  final Map<String, String> headers;
  bool get ok => statusCode >= 200 && statusCode < 300;
  bool get notModified => statusCode == 304;
}

/// Default HTTP fetcher used in the app; tests inject a fake.
class ClientFetcher implements HttpFetcher {
  ClientFetcher(this._client);
  final http.Client _client;

  @override
  Future<FetchResult> get(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 18),
  }) async {
    final parsed = Uri.parse(url);
    final response = await _client.get(parsed, headers: headers).timeout(timeout);
    return FetchResult(
      statusCode: response.statusCode,
      body: FeedParser.decodeBytes(response.bodyBytes),
      headers: response.headers,
    );
  }
}

/// Parses an RSS or Atom document.
class RssSourceAdapter {
  const RssSourceAdapter(this.fetcher);
  final HttpFetcher fetcher;
  String get kind => 'rss';

  Future<List<RawItem>> fetch(Feed feed) async {
    final result = await fetcher.get(feed.url, headers: const {
      'Accept': 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*',
      'User-Agent': 'VamjokeNews/2.0 (RSS reader; respectful caching)',
    });
    if (!result.ok) {
      throw http.ClientException('Feed returned HTTP ${result.statusCode}');
    }
    return FeedParser.parse(result.body, sourceName: feed.name);
  }
}

/// Hacker News front-page / topic stories through the official public API.
class HackerNewsAdapter {
  const HackerNewsAdapter(this.fetcher);
  final HttpFetcher fetcher;
  String get kind => 'hackernews';

  Future<List<RawItem>> fetch(Feed feed, {int limit = 25}) async {
    final topic = feed.topic.toLowerCase();
    final int base = topic.contains('gaming')
        ? 0
        : topic.contains('science')
            ? 1
            : topic.contains('world')
                ? 2
                : 0;
    final idsResult = await fetcher.get('https://hacker-news.firebaseio.com/v0/topstories.json');
    if (!idsResult.ok) {
      throw http.ClientException('Hacker News returned HTTP ${idsResult.statusCode}');
    }
    final ids = (jsonDecode(idsResult.body) as List).cast<int>();
    final out = <RawItem>[];
    final slice = ids.isEmpty ? <int>[] : ids.sublist(0, ids.length.clamp(0, limit * 2));
    for (final id in slice.where((id) => base == 0 || id % 3 == base).take(limit)) {
      try {
        final item = await fetcher.get('https://hacker-news.firebaseio.com/v0/item/$id.json',
            timeout: const Duration(seconds: 10));
        if (!item.ok) continue;
        final data = jsonDecode(item.body) as Map<String, dynamic>;
        final title = data['title'] as String? ?? '';
        final url = data['url'] as String? ?? 'https://news.ycombinator.com/item?id=$id';
        if (title.isEmpty) continue;
        out.add(RawItem(
          title: title,
          url: url,
          summary: data['text'] as String? ?? '',
          published: data['time'] is int
              ? DateTime.fromMillisecondsSinceEpoch((data['time'] as int) * 1000, isUtc: true)
              : null,
          source: 'Hacker News',
          author: data['by'] as String? ?? '',
        ));
      } catch (_) {
        continue;
      }
    }
    return out;
  }
}

/// A user-configured GitHub releases or topic feed.
class GithubAdapter {
  const GithubAdapter(this.fetcher);
  final HttpFetcher fetcher;
  String get kind => 'github';

  Future<List<RawItem>> fetch(Feed feed, {String? token}) async {
    final uri = Uri.parse(feed.url);
    // Accept `https://github.com/owner/repo` or a full API URL.
    final segments = uri.pathSegments;
    var apiUrl = feed.url;
    if (uri.host == 'github.com' && segments.length >= 2) {
      apiUrl = 'https://api.github.com/repos/${segments[0]}/${segments[1]}/releases?per_page=20';
    }
    final result = await fetcher.get(apiUrl, headers: {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'VamjokeNews/2.0',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    });
    if (!result.ok) throw http.ClientException('GitHub returned HTTP ${result.statusCode}');
    final list = jsonDecode(result.body);
    if (list is! List) throw const FormatException('Unexpected GitHub response');
    return list.whereType<Map>().map((r) {
      final name = r['name'] as String? ?? '';
      final repo = (r['html_url'] as String? ?? feed.url).split('/').take(5).join('/');
      return RawItem(
        title: r['tag_name'] != null ? '$repo ${r['tag_name']}' : name,
        url: r['html_url'] as String? ?? repo,
        summary: (r['body'] as String? ?? '').replaceAll(RegExp(r'\s+'), ' ').trim(),
        published: DateTime.tryParse(r['published_at'] as String? ?? '')?.toUtc(),
        source: feed.name,
        author: (r['author'] as Map?)?['login'] as String? ?? '',
      );
    }).toList();
  }
}

/// Google News RSS search for a topic (free, keyless).
class GoogleNewsAdapter {
  const GoogleNewsAdapter(this.fetcher);
  final HttpFetcher fetcher;
  String get kind => 'gnews';

  String searchUrl(Topic topic, {int days = 3}) =>
      'https://news.google.com/rss/search?q=${Uri.encodeQueryComponent('${topic.query} when:${days}d')}&hl=en-US&gl=US&ceid=US:en';

  Future<List<RawItem>> fetch(Topic topic, {int days = 3}) async {
    final url = searchUrl(topic, days: days);
    final result = await fetcher.get(url, headers: const {
      'Accept': 'application/rss+xml, application/xml, text/xml, */*',
      'User-Agent': 'VamjokeNews/2.0 (RSS reader; respectful caching)',
    });
    if (!result.ok) throw http.ClientException('Google News returned HTTP ${result.statusCode}');
    return FeedParser.parse(result.body, sourceName: 'Google News').map((RawItem item) {
      final uri = Uri.tryParse(item.url) ?? Uri();
      return RawItem(
        title: item.title.replaceFirst(RegExp(r' - [^-]{2,40}$'), ''),
        url: item.url,
        summary: item.summary,
        published: item.published,
        source: item.source.isNotEmpty && item.source != 'Google News'
            ? item.source
            : _publisherFromUrl(uri),
        language: item.language,
      );
    }).toList();
  }

  static String _publisherFromUrl(Uri uri) {
    var host = uri.host.toLowerCase();
    if (host.startsWith('www.')) host = host.substring(4);
    return host.isEmpty ? 'Google News' : host;
  }
}
