/// AI provider abstraction. Local GGUF is the primary, default engine;
/// online providers are optional extensions the user must explicitly enable.
library;

/// Who is answering. [local] is the primary GGUF engine on this device.
enum ProviderKind { local, online }

/// One message in a chat transcript.
class ChatTurn {
  const ChatTurn({required this.role, required this.content});
  final String role;
  final String content;
}

/// Generation parameters shared by every provider.
class GenerationOptions {
  const GenerationOptions({
    this.temperature = 0.35,
    this.topP = 0.92,
    this.topK = 40,
    this.minP = 0.05,
    this.repeatPenalty = 1.1,
    this.repeatLastN = 64,
    this.maxTokens = 384,
    this.plain = false,
  });
  final double temperature;
  final double topP;
  final int topK;
  final double minP;
  final double repeatPenalty;
  final int repeatLastN;
  final int maxTokens;

  /// Send the prompt as bare text without a chat template (short answers such
  /// as chess moves).
  final bool plain;
}

/// Thrown when a provider cannot answer (no model, no key, network error).
class ProviderException implements Exception {
  ProviderException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The contract every AI engine implements. Keeping this interface free of
/// llama.cpp / http types lets the app swap runtimes without touching UI.
abstract class AiProvider {
  /// Stable id stored in preferences (e.g. `local`, `openai`).
  String get id;

  /// Human-readable name shown to the user ("Local GGUF", "OpenAI-compatible").
  String get displayName;

  ProviderKind get kind;

  /// Model identifier, for context usage and indicators.
  String get modelName;

  /// Whether the provider is configured well enough to attempt a request.
  bool get ready;

  /// Human explanation when [ready] is false.
  String get unavailableReason;

  /// Prompt tokens consumed by the last request (null when unknown).
  int? get lastPromptTokens;

  /// Releases native resources (model in RAM, sockets).
  Future<void> dispose();

  /// Runs one generation. When [stream] is true, [onUpdate] receives the full
  /// text so far every time it grows. [options.plain] skips the chat template.
  ///
  /// Optional structured input: [system] is the instruction prompt and [turns]
  /// is the prior conversation (oldest first) without the current [prompt].
  Future<String> generate({
    required String prompt,
    required GenerationOptions options,
    bool stream = false,
    void Function(String partial)? onUpdate,
    String? system,
    List<ChatTurn>? turns,
  });
}

/// Flattens structured chat input into the plain prompt format used by simple
/// runtimes: system instructions, then `User:` / `Assistant:` history lines.
String flattenPrompt({required String prompt, String? system, List<ChatTurn>? turns}) {
  if ((system == null || system.trim().isEmpty) && (turns == null || turns.isEmpty)) {
    return prompt;
  }
  final b = StringBuffer();
  if (system != null && system.trim().isNotEmpty) {
    b.writeln(system.trim());
    b.writeln();
  }
  for (final t in turns ?? const <ChatTurn>[]) {
    final label = t.role == 'assistant' ? 'Assistant' : 'User';
    b.writeln('$label: ${t.content.trim()}');
  }
  b.writeln('User: $prompt');
  return b.toString().trim();
}
