/// Scoring, deduplication and story clustering (pure functions over rows).
library;

import '../../core/models.dart';
import '../../core/utilities/text.dart';

/// Maps an `articles` row to an [Article].
Article rowToArticle(row) => Article(
      id: row['id'] as String,
      title: row['title'] as String,
      url: row['url'] as String,
      source: row['source'] as String? ?? 'RSS',
      published: DateTime.fromMillisecondsSinceEpoch(row['published'] as int? ?? 0),
      created: DateTime.fromMillisecondsSinceEpoch(row['created'] as int? ?? 0),
      topic: row['topic'] as String? ?? 'Technology',
      summary: row['summary'] as String? ?? '',
      author: row['author'] as String? ?? '',
      imageUrl: row['image_url'] as String? ?? '',
      language: row['language'] as String? ?? '',
      tags: row['tags'] as String? ?? '',
      content: row['content'] as String? ?? '',
      importance: (row['importance'] as num?)?.toDouble() ?? 0,
      clusterId: row['cluster_id'] as String?,
      feedUrl: row['feed_url'] as String?,
      contentHash: row['content_hash'] as String? ?? '',
    );

/// Content fingerprint for exact-duplicate detection (title + cleaned URL).
String contentHashFor({required String title, required String url}) =>
    stableHash('${normalizeHeadline(title)}|${storyKey(Uri.parse(url))}');

/// Two articles are duplicates when they share the story key or the
/// normalised headline. Independent coverage of the same event is NOT a
/// duplicate — those are grouped into story clusters instead.
bool isDuplicate({
  required String titleA,
  required String urlA,
  required String titleB,
  required String urlB,
}) {
  if (urlA == urlB) return true;
  final na = normalizeHeadline(titleA);
  final nb = normalizeHeadline(titleB);
  if (na.length >= 12 && na == nb) return true;
  return headlineSimilarity(titleA, titleB) >= 0.9;
}

/// Groups articles into clusters when several sources cover the same event.
/// Returns cluster ids aligned with [articles] input order.
List<String> assignClusters(List<Article> articles, {double threshold = 0.5}) {
  final ids = List<String?>.filled(articles.length, null);
  final groups = <int, List<int>>{};
  var next = 0;
  for (var i = 0; i < articles.length; i++) {
    if (ids[i] != null) continue;
    final cluster = next++;
    groups[cluster] = [i];
    ids[i] = 'c$cluster';
    for (var j = i + 1; j < articles.length; j++) {
      if (ids[j] != null) continue;
      if (articles[i].source == articles[j].source) continue;
      if (headlineSimilarity(articles[i].title, articles[j].title) >= threshold) {
        ids[j] = 'c$cluster';
        groups[cluster]!.add(j);
      }
    }
  }
  return ids.cast<String>();
}
