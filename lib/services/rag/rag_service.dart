/// Local retrieval-augmented generation over collected news.
///
/// SQLite FTS5 (BM25 ranking) when the bundled SQLite supports it, with a
/// deterministic keyword fallback otherwise. No embeddings, no paid API.
library;

import '../../core/database/database.dart';
import '../../core/models.dart';
import '../../core/utilities/text.dart';
import 'scoring.dart';

class RetrievalHit {
  const RetrievalHit(this.article, this.score);
  final Article article;
  final double score;
}

class RagService {
  RagService(this._db);
  final VamjokeDatabase _db;

  static const _stop = {
    'the', 'a', 'an', 'and', 'or', 'of', 'to', 'in', 'on', 'for', 'with', 'is',
    'are', 'was', 'were', 'be', 'been', 'it', 'its', 'this', 'that', 'what',
    'who', 'when', 'where', 'how', 'why', 'did', 'does', 'do', 'from', 'by',
    'about', 'as', 'at', 'into', 'than', 'then', 'there', 'their', 'they',
    'you', 'your', 'i', 'we', 'me', 'my', 'can', 'could', 'would', 'should',
    'any', 'all', 'some', 'more', 'most', 'much', 'many', 'tell', 'give',
    'know', 'please', 'say', 'said', 'says',
  };

  /// Searches stored articles for [query]. Optional metadata filters.
  List<RetrievalHit> search(
    String query, {
    int limit = 8,
    String? topic,
    String? source,
    DateTime? since,
    bool savedOnly = false,
  }) {
    final terms = _terms(query);
    if (terms.isEmpty) return const [];
    final clauses = <String>[];
    final args = <Object?>[];
    if (topic != null && topic.isNotEmpty && topic != 'All') {
      clauses.add('a.topic = ?');
      args.add(topic);
    }
    if (source != null && source.isNotEmpty) {
      clauses.add('a.source = ?');
      args.add(source);
    }
    if (since != null) {
      clauses.add('COALESCE(a.published, a.created) >= ?');
      args.add(since.millisecondsSinceEpoch);
    }
    if (savedOnly) clauses.add('a.saved = 1');
    final filter = clauses.isEmpty ? '' : ' ${clauses.join(' AND ')}';

    if (_db.fts5) {
      try {
        final match = terms.map((t) => '"${t.replaceAll('"', '')}"').join(' OR ');
        final rows = _db.select('''
          SELECT a.*, bm25(articles_fts, 4.0, 1.5, 1.0, 0.5, 1.0) AS rank
          FROM articles_fts
          JOIN articles a ON a.rowid = articles_fts.rowid
          WHERE articles_fts MATCH ?$filter
          ORDER BY rank
          LIMIT ?
        ''', [match, ...args, limit * 2]);
        final hits = <RetrievalHit>[];
        for (final r in rows) {
          final rank = (r['rank'] as num?)?.toDouble() ?? 0;
          hits.add(RetrievalHit(_rowArticle(r), -rank));
        }
        if (hits.isNotEmpty) {
          // Boost title matches; keep the list bounded.
          hits.sort((a, b) => _adjusted(b, terms).compareTo(_adjusted(a, terms)));
          return hits.take(limit).toList();
        }
      } catch (_) {
        // Fall through to the LIKE path.
      }
    }
    final like = <String>[];
    final likeArgs = <Object?>[];
    for (final t in terms) {
      like.add('(lower(a.title) LIKE ? OR lower(a.summary) LIKE ? OR lower(COALESCE(a.content, \'\')) LIKE ?)');
      likeArgs.addAll(['%$t%', '%$t%', '%$t%']);
    }
    final rows = _db.select('''
      SELECT a.* FROM articles a
      WHERE (${like.join(' OR ')})$filter
      ORDER BY COALESCE(a.published, a.created) DESC
      LIMIT ?
    ''', [...likeArgs, ...args, limit * 2]);
    final hits = rows.map((r) => RetrievalHit(_rowArticle(r), 0)).toList();
    hits.sort((a, b) => _adjusted(b, terms).compareTo(_adjusted(a, terms)));
    return hits.take(limit).toList();
  }

  double _adjusted(RetrievalHit hit, List<String> terms) {
    final title = hit.article.title.toLowerCase();
    var boost = 0.0;
    for (final t in terms) {
      if (title.contains(t)) boost += 1.0;
      if (hit.article.summary.toLowerCase().contains(t)) boost += 0.25;
    }
    return hit.score + boost;
  }

  static List<String> _terms(String query) {
    final words = query
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u00c0-\u024f\u4e00-\u9fff ]+'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 2 && !_stop.contains(w))
        .toSet()
        .toList();
    // Keep the most useful words (longer words are more specific).
    if (words.length > 12) {
      words.sort((a, b) => b.length.compareTo(a.length));
      return words.take(12).toList();
    }
    return words;
  }

  Article _rowArticle(row) => rowToArticle(row);

  /// Builds the context block from evidence. Each evidence block carries its
  /// index, source and date so the model can cite `[1]`, `[2]`, …
  String buildContext(List<Article> evidence, {int perArticleChars = 900}) {
    final b = StringBuffer();
    for (var i = 0; i < evidence.length; i++) {
      final a = evidence[i];
      final date = a.published.toIso8601String().substring(0, 10);
      b.writeln('[${i + 1}] ${a.title}');
      b.writeln('Source: ${a.source} · Date: $date · URL: ${a.url}');
      final text = prefix(a.body.replaceAll(RegExp(r'\s+'), ' ').trim(), perArticleChars);
      if (text.isNotEmpty) b.writeln(text);
      b.writeln();
    }
    return b.toString();
  }

  /// Whether local evidence exists for the question.
  bool hasEvidence(String query) => search(query, limit: 1).isNotEmpty;

  /// Cosine-like overlap used as a cheap relevance diagnostic for the UI.
  double relevance(String query, Article article) {
    final q = _terms(query).toSet();
    if (q.isEmpty) return 0;
    final text = '${article.title} ${article.summary} ${article.content}'.toLowerCase();
    final hits = q.where(text.contains).length;
    return hits / q.length;
  }
}
