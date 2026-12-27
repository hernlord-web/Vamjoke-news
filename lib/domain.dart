/// Compatibility facade: the domain model now lives in `core/models.dart`
/// and `core/utilities/text.dart`. Existing screens and tests import this
/// file, so it re-exports the shared types and keeps the few rules that were
/// always domain logic (topic mapping, deterministic digest, LRU sizing).
library;

import 'dart:math' as math;

import 'core/models.dart';
import 'core/networking/safe_http.dart';
import 'core/utilities/text.dart';

export 'core/models.dart';
export 'core/utilities/text.dart' show storyKey, validUrl, cleanArticleUrl;

/// Maps a feed to the user's enabled topic that best matches it, falling back
/// to the feed's own topic.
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

/// Deterministic, bounded extraction fallback; never sends feeds to an online
/// model. Used when no AI engine is available for a briefing.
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

/// Accept only public HTTP(S) endpoints (localhost HTTP allowed for local
/// model servers). Blocks metadata and loopback SSRF.
String? safeApiEndpoint(String value) => SafeHttp.safeEndpoint(value, allowLocalhost: true);

/// Fixed-size cache budget. LRU only holds recently opened articles.
int lruCapacity(int maxBytes, int averageItemBytes) =>
    math.max(2, maxBytes ~/ math.max(1, averageItemBytes));
