/// Core data model for articles, sources, topics, chats and briefings.
library;


class Topic {
  const Topic(this.name, this.query, this.icon, {this.enabled = false});
  final String name;
  final String query;
  final String icon;
  final bool enabled;

  Topic copyWith({bool? enabled}) => Topic(name, query, icon, enabled: enabled ?? this.enabled);

  Map<String, Object?> toJson() => {'name': name, 'query': query, 'icon': icon, 'enabled': enabled};
  factory Topic.fromJson(Map<String, Object?> j) => Topic(
        j['name'] as String? ?? '',
        j['query'] as String? ?? '',
        j['icon'] as String? ?? '#',
        enabled: j['enabled'] == true || j['enabled'] == 1,
      );
}

const suggestions = <Topic>[
  Topic('Local AI', 'local AI OR GGUF OR llama.cpp', '◈', enabled: true),
  Topic('Gaming', 'video games OR esports OR game releases', '✦', enabled: true),
  Topic('Free API', 'free API OR open source developer tools', '⌘', enabled: true),
  Topic('World', 'world news headlines', '◉'),
  Topic('Politics', 'politics government election', '◈'),
  Topic('Technology', 'technology startups funding', '△'),
  Topic('Science', 'science OR space discovery', '◉'),
  Topic('Business', 'business markets economy', '▤'),
  Topic('Security', 'cybersecurity OR software vulnerabilities', '◇'),
  Topic('Entertainment', 'entertainment film music games', '♫'),
  Topic('Open source', 'open source software OR GitHub', '⌥'),
  Topic('Asmongold', 'Asmongold OR Asmongold TV', '☠'),
];

/// A news source (RSS/Atom feed, Hacker News, GitHub or a topic query).
class Feed {
  const Feed({
    required this.name,
    required this.url,
    this.enabled = true,
    this.topic = 'Technology',
    this.category = '',
    this.priority = 1,
    this.intervalMinutes = 120,
    this.reliability = 0.5,
    this.kind = 'rss',
    this.lastOk,
    this.lastError,
  });
  final String name;
  final String url;
  final bool enabled;
  final String topic;
  final String category;
  final int priority;
  final int intervalMinutes;
  final double reliability;

  /// `rss`, `hackernews`, `github`, `gnews`.
  final String kind;
  final DateTime? lastOk;
  final String? lastError;

  Feed copyWith({
    String? name,
    String? url,
    bool? enabled,
    String? topic,
    String? category,
    int? priority,
    int? intervalMinutes,
    double? reliability,
    String? kind,
    DateTime? lastOk,
    String? lastError,
    bool clearError = false,
  }) =>
      Feed(
        name: name ?? this.name,
        url: url ?? this.url,
        enabled: enabled ?? this.enabled,
        topic: topic ?? this.topic,
        category: category ?? this.category,
        priority: priority ?? this.priority,
        intervalMinutes: intervalMinutes ?? this.intervalMinutes,
        reliability: reliability ?? this.reliability,
        kind: kind ?? this.kind,
        lastOk: lastOk ?? this.lastOk,
        lastError: clearError ? null : (lastError ?? this.lastError),
      );
}

const suggestedFeeds = <Feed>[
  Feed(name: 'Hacker News', url: 'https://hnrss.org/frontpage', topic: 'Technology'),
  Feed(name: 'BBC Technology', url: 'https://feeds.bbci.co.uk/news/technology/rss.xml', topic: 'Technology'),
  Feed(name: 'BBC World', url: 'https://feeds.bbci.co.uk/news/world/rss.xml', topic: 'World'),
  Feed(name: 'BBC Science', url: 'https://feeds.bbci.co.uk/news/science_and_environment/rss.xml', topic: 'Science'),
  Feed(name: 'BBC Business', url: 'https://feeds.bbci.co.uk/news/business/rss.xml', topic: 'Business'),
  Feed(name: 'Lobsters', url: 'https://lobste.rs/rss', topic: 'Open source'),
  Feed(name: 'GitHub Blog', url: 'https://github.blog/feed/', topic: 'Open source'),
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
    this.author = '',
    this.imageUrl = '',
    this.language = '',
    this.tags = '',
    this.content = '',
    this.importance = 0,
    this.clusterId,
    this.feedUrl,
    this.contentHash = '',
  });

  final String id;
  final String title;
  final String url;
  final String source;
  final DateTime published;
  final DateTime created;
  final String topic;
  final String summary;
  final String author;
  final String imageUrl;
  final String language;
  final String tags;
  final String content;
  final double importance;
  final String? clusterId;
  final String? feedUrl;
  final String contentHash;

  bool get hasFullContent => content.trim().isNotEmpty;

  /// Text used for retrieval and reading.
  String get body => hasFullContent ? content : summary;

  Article copyWith({double? importance, String? clusterId, String? content, String? summary, String? imageUrl, String? author, String? feedUrl}) =>
      Article(
        id: id,
        title: title,
        url: url,
        source: source,
        published: published,
        created: created,
        topic: topic,
        summary: summary ?? this.summary,
        author: author ?? this.author,
        imageUrl: imageUrl ?? this.imageUrl,
        language: language,
        tags: tags,
        content: content ?? this.content,
        importance: importance ?? this.importance,
        clusterId: clusterId ?? this.clusterId,
        feedUrl: feedUrl ?? this.feedUrl,
        contentHash: contentHash,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'url': url,
        'source': source,
        'published': published.millisecondsSinceEpoch,
        'created': created.millisecondsSinceEpoch,
        'topic': topic,
        'summary': summary,
        'author': author,
        'image_url': imageUrl,
        'language': language,
        'tags': tags,
        'content': content,
        'importance': importance,
        'cluster_id': clusterId,
        'feed_url': feedUrl,
        'content_hash': contentHash,
      };
}

/// A raw item produced by a source adapter before normalisation.
class RawItem {
  const RawItem({
    required this.title,
    required this.url,
    this.summary = '',
    this.content = '',
    this.published,
    this.source = '',
    this.author = '',
    this.imageUrl = '',
    this.language = '',
  });
  final String title;
  final String url;
  final String summary;
  final String content;
  final DateTime? published;
  final String source;
  final String author;
  final String imageUrl;
  final String language;
}

class ChatMessageRecord {
  const ChatMessageRecord({
    required this.role,
    required this.content,
    required this.created,
    this.id,
    this.model,
    this.provider,
    this.tokens,
  });
  final int? id;
  final String role;
  final String content;
  final DateTime created;
  final String? model;
  final String? provider;
  final int? tokens;
}

class Conversation {
  const Conversation({
    required this.id,
    required this.title,
    required this.created,
    required this.updated,
    this.model,
    this.summary,
  });
  final String id;
  final String title;
  final DateTime created;
  final DateTime updated;
  final String? model;
  final String? summary;
}

class Briefing {
  const Briefing({
    required this.id,
    required this.text,
    required this.generatedAt,
    required this.mode,
    this.model = '',
    this.category = '',
  });
  final String id;
  final String text;
  final DateTime generatedAt;
  final String mode;
  final String model;
  final String category;
}

class SyncRecord {
  const SyncRecord({
    required this.at,
    required this.source,
    required this.added,
    required this.found,
    required this.failed,
    required this.ok,
  });
  final DateTime at;
  final String source;
  final int added;
  final int found;
  final int failed;
  final bool ok;
}

/// Article importance score (0..1), transparent and deterministic.
///
/// Components: recency, source reliability, topic preference, cross-source
/// coverage (cluster size) and duplicate-free status. No AI involved.
double computeImportance({
  required DateTime published,
  required DateTime now,
  required double sourceReliability,
  bool topicPreferred = false,
  int clusterSize = 1,
  bool saved = false,
}) {
  final ageHours = now.difference(published).inMinutes / 60.0;
  final recency = ageHours <= 0 ? 1.0 : (1.0 / (1.0 + ageHours / 24.0));
  final coverage = clusterSize <= 1 ? 0.0 : (clusterSize.clamp(2, 6) - 1) / 5.0;
  final score = 0.40 * recency +
      0.25 * sourceReliability.clamp(0.0, 1.0) +
      0.15 * (topicPreferred ? 1.0 : 0.3) +
      0.15 * coverage +
      (saved ? 0.05 : 0.0);
  return (score * 1000).round() / 1000;
}

/// Splits a list into pages for lazy rendering.
List<T> pageSlice<T>(List<T> items, int offset, int limit) {
  if (offset >= items.length) return const [];
  final end = (offset + limit).clamp(0, items.length);
  return items.sublist(offset, end);
}

