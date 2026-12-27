/// Small, pure helpers shared across the app: hashing, text normalisation,
/// URL cleaning, HTML stripping and feed parsing.
library;

import 'dart:convert';

/// FNV-1a 64-bit hash rendered as 16 hex chars.
String stableHash(String input) {
  var hash = 0xcbf29ce484222325;
  for (final c in utf8.encode(input)) {
    hash = (hash ^ c) * 0x100000001b3;
  }
  return hash.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

const _trackingParams = {
  'utm_source',
  'utm_medium',
  'utm_campaign',
  'utm_term',
  'utm_content',
  'fbclid',
  'gclid',
  'mc_cid',
  'mc_eid',
  'ref',
  'ref_src',
  'igshid',
};

/// Removes tracking parameters and fragments while keeping the story id.
String cleanArticleUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return value.trim();
  }
  final kept = Map<String, String>.fromEntries(
    uri.queryParameters.entries.where((e) => !_trackingParams.contains(e.key.toLowerCase())),
  );
  if (kept.isEmpty) {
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

/// Stable key for deduplicating the same story from several URLs/feeds.
String storyKey(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  final params = uri.queryParameters.entries
      .where((e) => !e.key.toLowerCase().startsWith('utm_'))
      .toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final query = params.isEmpty ? '' : '?${Uri(queryParameters: Map.fromEntries(params)).query}';
  return '$host$path$query';
}

bool validUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty;
}

/// Lower-cases, strips punctuation and stop-words for headline comparison.
String normalizeHeadline(String title) {
  final lower = title.toLowerCase();
  final words = lower
      .replaceAll(RegExp(r'[^a-z0-9\u00c0-\u024f\u4e00-\u9fff ]+'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.length > 1 && !_stopWords.contains(w))
      .toList();
  return words.join(' ');
}

const _stopWords = {
  'the', 'a', 'an', 'and', 'or', 'but', 'of', 'to', 'in', 'on', 'for', 'with',
  'at', 'by', 'from', 'as', 'is', 'are', 'was', 'were', 'be', 'been', 'it',
  'its', 'this', 'that', 'these', 'those', 'new', 'says', 'say', 'after',
  'over', 'into', 'about', 'how', 'why', 'what', 'who', 'will', 'can', 'has',
  'have', 'had', 'not', 'more', 'than', 'you', 'your', 'our', 'their',
};

/// Jaccard similarity of the significant words of two headlines, 0..1.
double headlineSimilarity(String a, String b) {
  final wa = normalizeHeadline(a).split(' ').where((w) => w.isNotEmpty).toSet();
  final wb = normalizeHeadline(b).split(' ').where((w) => w.isNotEmpty).toSet();
  if (wa.isEmpty || wb.isEmpty) return 0;
  final inter = wa.intersection(wb).length;
  final union = wa.union(wb).length;
  return union == 0 ? 0 : inter / union;
}

/// Strips HTML tags and collapses whitespace.
String stripHtml(String input) {
  var s = input.replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), ' ');
  s = s.replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), ' ');
  s = s.replaceAll(RegExp(r'<[^>]+>'), ' ');
  s = s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ')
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
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Reads the publisher domain of a URL, e.g. `theverge.com`.
String publisherFromUrl(Uri uri) {
  var host = uri.host.toLowerCase();
  if (host.startsWith('www.')) host = host.substring(4);
  if (host.isEmpty) return 'Web';
  final parts = host.split('.');
  if (parts.length >= 3 && (parts[0] == 'm' || parts[0] == 'amp')) {
    host = parts.sublist(1).join('.');
  }
  return host;
}

/// Rough token estimate (≈ 4 characters per token for Latin scripts), used
/// for context budgeting without a native tokenizer.
int estimateTokens(String text) {
  if (text.isEmpty) return 0;
  final cjk = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]').allMatches(text).length;
  final rest = text.length - cjk;
  return cjk + (rest / 4).ceil();
}

/// Bounded access to a string prefix.
String prefix(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';

/// Human readable byte size.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  return '${(bytes / 1073741824).toStringAsFixed(2)} GB';
}

/// Human readable relative age.
String timeAgo(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.isNegative) return 'now';
  if (d.inSeconds < 60) return 'now';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h';
  if (d.inDays < 30) return '${d.inDays}d';
  final months = d.inDays ~/ 30;
  if (months < 12) return '${months}mo';
  return '${d.inDays ~/ 365}y';
}
