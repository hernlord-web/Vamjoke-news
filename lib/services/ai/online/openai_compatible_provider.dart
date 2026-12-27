/// OpenAI-compatible chat-completions provider (the only online AI protocol
/// the app speaks). Works with OpenAI, Groq, OpenRouter, Together, Ollama or
/// any compatible gateway the user configures explicitly.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../core/networking/safe_http.dart';
import '../common/provider.dart';

class OpenAiCompatibleProvider extends AiProvider {
  OpenAiCompatibleProvider({
    required http.Client client,
    required this.endpoint,
    required this.model,
    required this.apiKey,
    this.timeout = const Duration(seconds: 120),
  }) : _client = client;

  final http.Client _client;
  final String endpoint;
  final String model;
  final String apiKey;
  final Duration timeout;

  bool _cancelled = false;
  int? _lastPromptTokens;

  @override
  String get id => 'openai';

  @override
  String get displayName => 'Online · OpenAI-compatible';

  @override
  ProviderKind get kind => ProviderKind.online;

  @override
  String get modelName => model;

  @override
  int? get lastPromptTokens => _lastPromptTokens;

  @override
  bool get ready => unavailableReason.isEmpty;

  @override
  String get unavailableReason {
    final safe = SafeHttp.safeEndpoint(endpoint, allowLocalhost: true);
    if (safe == null) {
      return 'Use an HTTPS OpenAI-compatible chat completions URL. Localhost HTTP is allowed.';
    }
    final host = Uri.parse(safe).host;
    final local = host == 'localhost' || host == '127.0.0.1';
    if (apiKey.isEmpty && !local) return 'Add your online provider API key in Settings.';
    if (model.isEmpty) return 'Enter an online model name in Settings.';
    return '';
  }

  @override
  Future<void> dispose() async {}

  /// Stops a streaming response at the next chunk.
  void cancel() => _cancelled = true;

  @override
  Future<String> generate({
    required String prompt,
    required GenerationOptions options,
    bool stream = false,
    void Function(String partial)? onUpdate,
    String? system,
    List<ChatTurn>? turns,
  }) async {
    final reason = unavailableReason;
    if (reason.isNotEmpty) throw ProviderException(reason);
    final endpointUri = Uri.parse(SafeHttp.safeEndpoint(endpoint, allowLocalhost: true)!);
    _cancelled = false;
    final req = http.Request('POST', endpointUri)
      ..headers.addAll({
        'Content-Type': 'application/json',
        if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
        // Local OpenAI-compatible servers (Ollama, LM Studio) stream SSE even
        // on the loopback address; only the Accept header is sent locally.
        'Accept': stream ? 'text/event-stream' : 'application/json',
      })
      ..body = jsonEncode({
        'model': model,
        'messages': [
          {
            'role': 'system',
            'content': (system != null && system.trim().isNotEmpty)
                ? system.trim()
                : 'You are Vamjoke, a concise, accurate assistant.',
          },
          for (final t in turns ?? const <ChatTurn>[])
            {'role': t.role == 'assistant' ? 'assistant' : 'user', 'content': t.role == 'assistant' ? t.content : 'User: ${t.content}'},
          {'role': 'user', 'content': prompt},
        ],
        'temperature': options.temperature,
        'max_tokens': options.maxTokens,
        'stream': stream,
      });
    final resp = await _client.send(req).timeout(timeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      await resp.stream.drain<void>();
      throw http.ClientException('Provider error ${resp.statusCode}');
    }
    if (!stream) {
      final body = await resp.stream.bytesToString().timeout(const Duration(seconds: 60));
      final json = jsonDecode(body);
      final usage = json is Map ? json['usage'] : null;
      _lastPromptTokens = usage is Map ? usage['prompt_tokens'] as int? : null;
      final text = extractChat(json);
      if (text.isEmpty) throw ProviderException('The provider returned no text.');
      return text;
    }
    final output = StringBuffer();
    await for (final line in resp.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (_cancelled) break;
      if (!line.startsWith('data:')) continue;
      final chunk = line.substring(5).trim();
      if (chunk == '[DONE]') break;
      if (chunk.isEmpty) continue;
      try {
        final data = jsonDecode(chunk);
        if (data is Map && data['usage'] is Map) {
          _lastPromptTokens = (data['usage'] as Map)['prompt_tokens'] as int?;
        }
        final choice = data is Map ? (data['choices'] as List?)?.firstOrNull : null;
        final delta = choice is Map ? choice['delta'] : null;
        final content = delta is Map ? delta['content'] : null;
        if (content is String) {
          output.write(content);
          onUpdate?.call(output.toString());
        }
      } on FormatException {
        // Ignore keep-alive comments or partial JSON lines.
      }
    }
    return output.toString().trim();
  }

  static String extractChat(dynamic d) {
    if (d is! Map) return '';
    final message = (d['choices'] as List?)?.firstOrNull;
    final msg = message is Map ? message['message'] : null;
    final content = msg is Map ? msg['content'] : null;
    if (content is String) return content.trim();
    if (content is List) {
      return content.whereType<Map>().map((x) => x['text'] ?? '').join().trim();
    }
    return '';
  }
}
