/// RSS 2.0, RSS 1.0 (RDF) and Atom parsing into [RawItem]s.
///
/// A tolerant regex-based reader: real-world feeds do not always validate, so
/// it accepts un-namespaced and namespaced tags, CDATA sections and
/// self-closing links.
library;

import 'dart:convert';
import 'dart:io' show HttpDate;

import '../../core/models.dart';
import '../../core/utilities/text.dart';

class FeedParser {
  FeedParser._();

  static List<RawItem> parse(String body, {required String sourceName}) {
    final text = _prepare(body);
    if (text.contains('<rss') || text.contains('<channel')) {
      return _items(text, 'item', sourceName);
    }
    if (text.contains('<feed') || text.contains('<entry')) {
      return _items(text, 'entry', sourceName);
    }
    if (text.contains('<rdf:RDF') || text.contains('<item')) {
      return _items(text, 'item', sourceName);
    }
    throw const FormatException('This URL did not return RSS or Atom');
  }

  static String _prepare(String body) {
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('\ufeff')) return trimmed.substring(1);
    return trimmed;
  }

  static List<RawItem> _items(String raw, String tagName, String sourceName) {
    final itemRe = RegExp('<$tagName(?:\\s[^>]*)?>([\\s\\S]*?)</$tagName>', caseSensitive: false);
    final out = <RawItem>[];
    for (final m in itemRe.allMatches(raw)) {
      final chunk = m.group(1)!;
      final item = _item(chunk, sourceName);
      if (item != null) out.add(item);
      if (out.length >= _maxItems) break;
    }
    return out;
  }

  static const _maxItems = 60;

  static RawItem? _item(String chunk, String sourceName) {
    final title = _text(chunk, 'title');
    final url = _link(chunk);
    if (title.isEmpty || !validUrl(url)) return null;
    final summary = _text(chunk, 'description').isNotEmpty
        ? _text(chunk, 'description')
        : _text(chunk, 'summary').isNotEmpty
            ? _text(chunk, 'summary')
            : _text(chunk, 'content');
    final content = _text(chunk, 'encoded');
    final dateRaw = _text(chunk, 'pubDate').isNotEmpty
        ? _text(chunk, 'pubDate')
        : _text(chunk, 'published').isNotEmpty
            ? _text(chunk, 'published')
            : _text(chunk, 'updated').isNotEmpty
                ? _text(chunk, 'updated')
                : _text(chunk, 'date');
    final published = _parseDate(dateRaw);
    final author = _text(chunk, 'creator').isNotEmpty
        ? _text(chunk, 'creator')
        : _text(chunk, 'author');
    final source = _text(chunk, 'source').isNotEmpty ? _text(chunk, 'source') : sourceName;
    final image = _image(chunk);
    final lang = _text(chunk, 'language');
    return RawItem(
      title: title,
      url: url,
      summary: stripHtml(summary),
      content: stripHtml(content),
      published: published,
      source: source,
      author: stripHtml(author),
      imageUrl: image,
      language: lang,
    );
  }

  static String _text(String s, String name) {
    final m = RegExp('<$name(?:\\s[^>]*)?>([\\s\\S]*?)</$name>', caseSensitive: false).firstMatch(s);
    if (m == null) return '';
    var value = m.group(1)!.trim();
    final cdata = RegExp(r'^<!\[CDATA\[([\s\S]*?)\]\]>$').firstMatch(value);
    if (cdata != null) value = cdata.group(1)!;
    return value.replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _link(String s) {
    final href = RegExp("<link[^>]*href\\s*=\\s*[\"']([^\"']+)[\"']", caseSensitive: false).firstMatch(s);
    if (href != null) return _unescape(href.group(1)!.trim());
    final plain = _text(s, 'link');
    if (plain.isNotEmpty) return _unescape(plain);
    final guid = _text(s, 'guid');
    if (validUrl(guid)) return guid;
    return '';
  }

  static String _image(String s) {
    final enclosure = RegExp(
      "<enclosure[^>]*url\\s*=\\s*[\"']([^\"']+)[\"']",
      caseSensitive: false,
    ).firstMatch(s);
    if (enclosure != null) {
      final url = _unescape(enclosure.group(1)!);
      if (_looksLikeImage(url)) return url;
    }
    final media = RegExp(
      "<media:(?:content|thumbnail)[^>]*url\\s*=\\s*[\"']([^\"']+)[\"']",
      caseSensitive: false,
    ).firstMatch(s);
    if (media != null) return _unescape(media.group(1)!);
    final img = RegExp("<img[^>]*src\\s*=\\s*[\"']([^\"']+)[\"']", caseSensitive: false)
        .firstMatch(s);
    return img == null ? '' : _unescape(img.group(1)!);
  }

  static bool _looksLikeImage(String url) =>
      RegExp(r'\.(jpe?g|png|gif|webp)(\?|$)', caseSensitive: false).hasMatch(url);

  static String _unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'");

  static DateTime? _parseDate(String raw) {
    if (raw.isEmpty) return null;
    var s = raw.trim();
    // RFC 822 sometimes has a timezone name: "Mon, 01 Jan 2026 10:00:00 GMT".
    final parsed = DateTime.tryParse(s) ?? _tryRfc822(s) ?? _tryDateTime(s);
    return parsed?.toUtc();
  }

  static DateTime? _tryDateTime(String s) {
    try {
      final dt = HttpDate.parse(s);
      return dt;
    } catch (_) {
      return null;
    }
  }

  static DateTime? _tryRfc822(String input) {
    var s = input.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Drop the day name ("Mon,").
    s = s.replaceFirst(RegExp(r'^[A-Za-z]{3},?\s*'), '');
    // Normalise common timezone abbreviations.
    s = s
        .replaceAll(' GMT', ' +0000')
        .replaceAll(' UTC', ' +0000')
        .replaceAll(' UT', ' +0000')
        .replaceAll(' EST', ' -0500')
        .replaceAll(' EDT', ' -0400')
        .replaceAll(' PST', ' -0800')
        .replaceAll(' PDT', ' -0700')
        .replaceAll(' CET', ' +0100')
        .replaceAll(' CEST', ' +0200');
    final m = RegExp(
      r'^(\d{1,2}) ([A-Za-z]{3}) (\d{2,4}) (\d{2}):(\d{2})(?::(\d{2}))?(?: ([+-]\d{2})(\d{2}))?$',
    ).firstMatch(s);
    if (m == null) return null;
    final day = int.parse(m.group(1)!);
    final month = _months[m.group(2)!.toLowerCase()];
    if (month == null) return null;
    var year = int.parse(m.group(3)!);
    if (year < 100) year += year < 50 ? 2000 : 1900;
    final hour = int.parse(m.group(4)!);
    final minute = int.parse(m.group(5)!);
    final second = int.tryParse(m.group(6) ?? '') ?? 0;
    try {
      final dt = DateTime.utc(year, month, day, hour, minute, second);
      if (m.group(7) != null) {
        final sign = m.group(7)!.startsWith('-') ? -1 : 1;
        final hh = int.parse(m.group(7)!.substring(1));
        final mm = int.parse(m.group(8)!);
        return dt.subtract(Duration(minutes: sign * (hh * 60 + mm)));
      }
      return dt;
    } catch (_) {
      return null;
    }
  }

  static const _months = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  /// Parses an Atom/RSS body whose encoding is not UTF-8 (from raw bytes).
  static String decodeBytes(List<int> bytes) {
    // Sniff the XML encoding declaration; default UTF-8.
    final head = latin1.decode(bytes.take(200).toList(), allowInvalid: true);
    final m = RegExp("encoding\\s*=\\s*[\"']([^\"']+)[\"']", caseSensitive: false).firstMatch(head);
    final enc = m?.group(1)?.toLowerCase();
    if (enc != null && enc != 'utf-8' && enc != 'utf8') {
      try {
        return latin1.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
