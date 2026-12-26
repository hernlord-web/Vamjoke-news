import 'dart:math' as math;

/// Domain rules kept independent from storage and UI so they can be tested.
class Topic {
  const Topic(this.name, this.query, this.icon, {this.enabled = false});
  final String name;
  final String query;
  final String icon;
  final bool enabled;
}

const suggestions = <Topic>[
  Topic('Local AI', 'local AI OR GGUF OR llama.cpp', '◈', enabled: true),
  Topic(
    'Gaming',
    'video games OR esports OR game releases',
    '✦',
    enabled: true,
  ),
  Topic(
    'Free API',
    'free API OR open source developer tools',
    '⌘',
    enabled: true,
  ),
  Topic('Asmongold', 'Asmongold OR Asmongold TV', '☠'),
  Topic('Open source', 'open source software OR GitHub', '⌥'),
  Topic('Science', 'science OR space discovery', '◉'),
  Topic('Security', 'cybersecurity OR software vulnerabilities', '◇'),
  Topic('Startups', 'technology startups OR funding', '△'),
];

class Feed {
  const Feed({
    required this.name,
    required this.url,
    this.enabled = true,
    this.topic = 'Technology',
  });
  final String name;
  final String url;
  final bool enabled;
  final String topic;
}

const suggestedFeeds = <Feed>[
  Feed(
    name: 'Hacker News',
    url: 'https://hnrss.org/frontpage',
    topic: 'Technology',
  ),
  Feed(
    name: 'BBC Technology',
    url: 'https://feeds.bbci.co.uk/news/technology/rss.xml',
    topic: 'Technology',
  ),
  Feed(
    name: 'BBC Gaming',
    url: 'https://feeds.bbci.co.uk/news/technology/rss.xml',
    topic: 'Gaming',
  ),
  Feed(name: 'Lobsters', url: 'https://lobste.rs/rss', topic: 'Programming'),
  Feed(
    name: 'GitHub Blog',
    url: 'https://github.blog/feed/',
    topic: 'Open source',
  ),
];

class Article {
  const Article({
    required this.id,
    required this.title,
    required this.url,
    required this.source,
    required this.published,
    required this.created,
    required this.topic,
    this.summary = '',
  });
  final String id;
  final String title;
  final String url;
  final String source;
  final DateTime published;
  final DateTime created;
  final String topic;
  final String summary;
}

/// Stable key for deduplicating the same story from several URLs/feeds.
String storyKey(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  var path = uri.path.replaceAll(RegExp(r'/+$'), '');
  final params = uri.queryParameters.entries
      .where((e) => !e.key.startsWith('utm_'))
      .toList();
  final sorted = Map.fromEntries(
    params..sort((a, b) => a.key.compareTo(b.key)),
  );
  final query = sorted.isEmpty ? '' : '?${Uri(queryParameters: sorted).query}';
  return '$host$path$query';
}

bool validUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty;
}

/// Remove tracking query parameters, keeping the story identifier.
String cleanArticleUrl(String value) {
  var uri = Uri.tryParse(value.trim());
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http'))
    return value.trim();
  final kept = Map.fromEntries(
    uri.queryParameters.entries.where(
      (e) => !const [
        'utm_source',
        'utm_medium',
        'utm_campaign',
        'utm_term',
        'utm_content',
        'fbclid',
        'gclid',
      ].contains(e.key),
    ),
  );
  if (kept.isEmpty) {
    // Dart keeps the old query when `query: null` is passed, so rebuild the
    // URI from its components and drop the query and fragment entirely.
    return Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  }
  return uri.replace(queryParameters: kept, fragment: null).toString();
}

String feedTopicFor(Feed feed, List<Topic> topics) {
  final name = '${feed.name} ${feed.topic} ${feed.url}'.toLowerCase();
  for (final t in topics.where((t) => t.enabled)) {
    final aliases = t.name.toLowerCase() == 'asmongold'
        ? ['asmongold', 'asmon']
        : t.name.toLowerCase().split(' ');
    if (aliases.any(name.contains)) return t.name;
  }
  return feed.topic.isEmpty ? 'Technology' : feed.topic;
}

/// Deterministic, bounded extraction fallback; never sends feeds to an online model.
List<Article> localDigest(List<Article> articles, String topic, int limit) {
  final seen = <String>{};
  final result = <Article>[];
  for (final a in articles) {
    if (!a.topic.toLowerCase().contains(topic.toLowerCase())) continue;
    if (seen.add(storyKey(Uri.parse(a.url)))) result.add(a);
    if (result.length >= limit) break;
  }
  return result;
}

/// Accept only public HTTP(S) endpoints. Blocks local metadata and loopback SSRF.
String? safeApiEndpoint(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.host.isEmpty ||
      (uri.scheme != 'https' && uri.scheme != 'http'))
    return null;
  if (uri.scheme == 'http' &&
      !(uri.host == 'localhost' || uri.host == '127.0.0.1'))
    return null;
  if (uri.userInfo.isNotEmpty) return null;
  final host = uri.host.toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  if (host == '::1' || host.endsWith('.local')) return null;
  final ip = _ipv4(host);
  if (ip != null &&
      (ip[0] == 10 ||
          ip[0] == 127 ||
          ip[0] == 0 ||
          (ip[0] == 169 && ip[1] == 254) ||
          (ip[0] == 192 && ip[1] == 168) ||
          (ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31) ||
          (ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127) ||
          ip[0] >= 224))
    return null;
  if (host.contains(':')) return null;
  return uri.toString();
}

List<int>? _ipv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final out = <int>[];
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null || n < 0 || n > 255) return null;
    out.add(n);
  }
  return out;
}

/// Fixed-size cache budget. LRU only holds recent opened articles.
int lruCapacity(int maxBytes, int averageItemBytes) =>
    math.max(2, maxBytes ~/ math.max(1, averageItemBytes));
