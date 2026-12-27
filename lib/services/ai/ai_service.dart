/// The AI service: one entry point for every generation request.
///
/// Selection policy (and why):
///  * A local GGUF model always wins when one is installed. News stays
///    private by default and nothing leaves the device.
///  * The online provider is used only when the user explicitly chose it and
///    no local model is installed — `provider == 'local'` is the default and
///    means "never call the cloud".
///  * There is **no silent fallback**: if the selected provider fails, the
///    error is reported; the app never switches to another provider behind
///    the user's back (except an explicitly configured local server, which
///    is the online provider itself).
library;

import 'dart:async';

import 'common/provider.dart';

enum AiPurpose { chat, rag, search, briefing, summary, chess, title }

class AiResult {
  const AiResult({required this.text, required this.providerId, required this.model, this.tokens});
  final String text;
  final String providerId;
  final String model;
  final int? tokens;

  bool get fromLocal => providerId == 'local';
}

class AiService {
  AiService({required this.local, required this.online, this.maxConcurrent = 1});

  final AiProvider local;

  /// Configured online provider, or null when none is configured.
  AiProvider? online;

  final int maxConcurrent;
  bool _busy = false;

  bool get busy => _busy;

  /// Priority decision: local model installed → local; otherwise the user's
  /// explicit provider choice (`local` = stay offline).
  bool preferLocal({required bool hasLocalModel, required String provider}) {
    // Explicitly choosing the local engine means "never call the cloud",
    // even before a model file has been imported.
    if (provider == 'local') return true;
    // A local GGUF model wins over any online preset.
    if (hasLocalModel) return true;
    // `provider == 'online'` is the v1.5 name of the OpenAI-compatible preset.
    return false;
  }

  /// The provider that would answer a request right now.
  AiProvider? activeProvider({required bool hasLocalModel, required String provider}) {
    if (preferLocal(hasLocalModel: hasLocalModel, provider: provider)) return local;
    return online;
  }

  /// Human explanation of why AI cannot answer, or null when ready.
  String? unavailableReason({required bool hasLocalModel, required String provider}) {
    final preferred = activeProvider(hasLocalModel: hasLocalModel, provider: provider);
    if (preferred == null) return 'Configure an online provider in Settings, or import a local GGUF model.';
    if (preferred.ready) return null;
    return preferred.unavailableReason;
  }

  /// Runs one request on the selected provider, single-flight. Never switches
  /// provider implicitly.
  Future<AiResult> generate({
    required String prompt,
    required AiPurpose purpose,
    required bool hasLocalModel,
    required String provider,
    GenerationOptions options = const GenerationOptions(),
    bool stream = false,
    void Function(String partial)? onUpdate,
    void Function(AiProvider provider)? onStarted,
    String? system,
    List<ChatTurn>? turns,
  }) async {
    if (_busy) {
      throw ProviderException('Another response is still generating. Stop it first.');
    }
    final preferred = activeProvider(hasLocalModel: hasLocalModel, provider: provider);
    if (preferred == null) {
      throw ProviderException('Configure an online provider in Settings, or import a local GGUF model.');
    }
    if (!preferred.ready) throw ProviderException(preferred.unavailableReason);
    _busy = true;
    onStarted?.call(preferred);
    try {
      final text = await preferred.generate(
        prompt: prompt,
        options: options,
        stream: stream,
        onUpdate: onUpdate,
        system: system,
        turns: turns,
      );
      return AiResult(
        text: text,
        providerId: preferred.id,
        model: preferred.modelName,
        tokens: preferred.lastPromptTokens,
      );
    } on ProviderException {
      rethrow;
    } catch (e) {
      throw ProviderException(e.toString());
    } finally {
      _busy = false;
    }
  }

  Future<void> dispose() async {
    await local.dispose();
    await online?.dispose();
  }
}
