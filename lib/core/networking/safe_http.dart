import 'dart:typed_data' show BytesBuilder;
import 'dart:convert';
import 'dart:io';

/// Network safety rules shared by feed collection, search and online AI.
class SafeHttp {
  SafeHttp._();

  /// Returns the normalised URL when [value] is a public HTTP(S) endpoint, or
  /// null. Blocks loopback, private networks, link-local and metadata
  /// addresses (SSRF guards), and user info in URLs.
  ///
  /// With [allowLocalhost] (local OpenAI-compatible servers) `localhost` and
  /// `127.0.0.1` are allowed for the chat endpoint only.
  static String? safeEndpoint(String value, {bool allowLocalhost = false}) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    if (uri.userInfo.isNotEmpty) return null;
    final host = uri.host.toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
    final isLoopback = host == 'localhost' || host == '127.0.0.1' || host == '::1';
    if (isLoopback) {
      // Plain-HTTP loopback is allowed only for explicit local servers (and
      // only over http: a TLS request to localhost is not a supported setup).
      if (allowLocalhost && uri.scheme == 'http') return uri.toString();
      return null;
    }
    if (uri.scheme == 'http') return null;
    if (host.endsWith('.local') || host.endsWith('.internal')) return null;
    if (host.contains(':')) return null;
    final ip = _ipv4(host);
    if (ip != null) {
      if (ip[0] == 0 ||
          ip[0] == 10 ||
          ip[0] == 127 ||
          ip[0] >= 224 ||
          (ip[0] == 169 && ip[1] == 254) ||
          (ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31) ||
          (ip[0] == 192 && ip[1] == 168) ||
          (ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127)) {
        return null;
      }
    }
    return uri.toString();
  }

  /// Feed URLs must be public. Plain http is allowed for public RSS feeds.
  static String? safeFeedUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    if (uri.userInfo.isNotEmpty) return null;
    final host = uri.host.toLowerCase();
    if (host == 'localhost' ||
        host == '0.0.0.0' ||
        host.endsWith('.local') ||
        _isPrivateHost(host)) {
      return null;
    }
    return uri.toString();
  }

  static bool _isPrivateHost(String host) {
    if (host.startsWith('127.') ||
        host.startsWith('10.') ||
        host.startsWith('192.168.') ||
        host == '169.254.169.254') {
      return true;
    }
    if (host.startsWith('172.')) {
      final second = int.tryParse(host.split('.').elementAt(1));
      if (second != null && second >= 16 && second <= 31) return true;
    }
    if (host.startsWith('100.')) {
      final second = int.tryParse(host.split('.').elementAt(1));
      if (second != null && second >= 64 && second <= 127) return true;
    }
    return false;
  }

  /// Reads a response body as UTF-8 with a hard byte limit.
  static Future<String> readBounded(
    HttpClientResponse response, {
    int maxBytes = 6 * 1024 * 1024,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw const FormatException('Response exceeds the safety limit');
      }
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  static List<int>? _ipv4(String host) {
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
}

/// Looks up whether the device currently has network access. Works offline
/// without any plugin: a failed socket lookup is treated as offline.
Future<bool> hasNetwork() async {
  try {
    final result = await InternetAddress.lookup(
      'news.google.com',
    ).timeout(const Duration(seconds: 3));
    return result.isNotEmpty;
  } catch (_) {
    return false;
  }
}
