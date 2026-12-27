/// Search orchestration: local database search is always available; live web
/// search runs only through an explicitly configured provider.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/models.dart';
import '../../core/networking/safe_http.dart';
import '../../core/utilities/text.dart';

class WebResult {
  const WebResult({required this.title, required this.url, required this.snippet, this.source = ''});
  final String title;
  final String url;
  final String snippet;
  final String source;
}

class SearchOutcome {
  const SearchOutcome({
    required this.kind,
    required this.query,
    this.local = const [],
    this.web = const [],
    this.status = '',
    this.usedEvidence = true,
  });
  /// `local`, `web` or `none`.
  final String kind;
  final String query;
  final List<Article> local;
  final List<WebResult> web;
  final String status;
  final bool usedEvidence;
}

/// A live-search provider. None is configured by default.
abstract class WebSearchProvider {
  String get name;
  Future<List<WebResult>> search(String query, {int limit = 6});
}

class BraveSearchProvider implements WebSearchProvider {
  BraveSearchProvider(this._client, this._key);
  final http.Client _client;
  final String _key;
  @override
  String get name => 'Brave Search';

  @override
  Future<List<WebResult>> search(String query, {int limit = 6}) async {
    final uri = Uri.https('api.search.brave.com', '/res/v1/web/search', {
      'q': query,
      'count': '$limit',
    });
    final resp = await _client
        .get(uri, headers: {'Accept': 'application/json', 'X-Subscription-Token': _key})
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw http.ClientException('Brave Search error ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final web = data['web'] as Map?;
    final results = web?['results'] as List? ?? const [];
    return results.whereType<Map>().map((r) {
      final url = r['url'] as String? ?? '';
      return WebResult(
        title: r['title'] as String? ?? '',
        url: url,
        snippet: stripHtml(r['description'] as String? ?? ''),
        source: publisherFromUrl(Uri.tryParse(url) ?? Uri()),
      );
    }).toList();
  }
}

class TavilySearchProvider implements WebSearchProvider {
  TavilySearchProvider(this._client, this._key);
  final http.Client _client;
  final String _key;
  @override
  String get name => 'Tavily';

  @override
  Future<List<WebResult>> search(String query, {int limit = 6}) async {
    final resp = await _client
        .post(
          Uri.parse('https://api.tavily.com/search'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'api_key': _key, 'query': query, 'max_results': limit, 'search_depth': 'basic'}),
        )
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw http.ClientException('Tavily error ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final results = data['results'] as List? ?? const [];
    return results.whereType<Map>().map((r) {
      final url = r['url'] as String? ?? '';
      return WebResult(
        title: r['title'] as String? ?? '',
        url: url,
        snippet: stripHtml(r['content'] as String? ?? ''),
        source: publisherFromUrl(Uri.tryParse(url) ?? Uri()),
      );
    }).toList();
  }
}

/// Any other service that speaks the common JSON `{results:[{title,url,snippet}]}`.
class CustomSearchProvider implements WebSearchProvider {
  CustomSearchProvider(this._client, this._endpoint, {String key = ''}) : _key = key;
  final http.Client _client;
  final String _endpoint;
  final String _key;
  @override
  String get name => Uri.tryParse(_endpoint)?.host ?? 'Custom search';

  @override
  Future<List<WebResult>> search(String query, {int limit = 6}) async {
    final endpoint = SafeHttp.safeEndpoint(_endpoint);
    if (endpoint == null) throw const FormatException('Search endpoint must be a public HTTPS URL');
    final uri = Uri.parse(endpoint).replace(queryParameters: {
      ...Uri.parse(endpoint).queryParameters,
      'q': query,
      'limit': '$limit',
    });
    final resp = await _client.get(uri, headers: {
      'Accept': 'application/json',
      if (_key.isNotEmpty) 'Authorization': 'Bearer $_key',
    }).timeout(const Duration(seconds: 15));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw http.ClientException('Search endpoint error ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body);
    final results = (data is Map ? data['results'] : data) as List? ?? const [];
    return results.whereType<Map>().map((r) {
      final url = r['url'] as String? ?? r['link'] as String? ?? '';
      return WebResult(
        title: r['title'] as String? ?? '',
        url: url,
        snippet: stripHtml(r['snippet'] as String? ?? r['content'] as String? ?? r['description'] as String? ?? ''),
        source: publisherFromUrl(Uri.tryParse(url) ?? Uri()),
      );
    }).toList();
  }
}

class SearchQuery {
  const SearchQuery({
    required this.text,
    this.kind = 'web', // 'web' | 'local' | 'news'
    this.source = '',
    this.days = 7,
  });
  final String text;
  final String kind;
  final String source;
  final int days;

  Map<String, Object?> toJson() => {'text': text, 'kind': kind, 'source': source, 'days': days};
}
