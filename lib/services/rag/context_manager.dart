/// Conversation context management.
///
/// Builds the prompt window for a chat turn from: the system instruction, a
/// stored running summary of older turns, the most relevant recent turns and
/// retrieved article evidence — all bounded by [ContextBudget].
library;

import '../../core/utilities/text.dart';

class ContextBudget {
  const ContextBudget({
    required this.contextTokens,
    this.reserveForOutput = 384,
    this.maxEvidenceChars = 2400,
  });

  final int contextTokens;
  final int reserveForOutput;
  final int maxEvidenceChars;

  int get promptTokens => contextTokens <= reserveForOutput + 256
      ? (contextTokens * 0.6).round()
      : contextTokens - reserveForOutput;
}

class BuiltContext {
  const BuiltContext({required this.messages, required this.usedTokens, required this.summaryUsed});
  final List<Map<String, String>> messages;
  final int usedTokens;
  final String summaryUsed;
}

class ContextManager {
  ContextManager._();

  /// Splits [history] (oldest first) into the turns that fit the budget plus
  /// the older turns that should be summarised.
  static ({List<Map<String, String>> keep, List<Map<String, String>> older}) splitByBudget(
    List<Map<String, String>> history,
    int budgetTokens,
  ) {
    final keep = <Map<String, String>>[];
    var used = 0;
    for (var i = history.length - 1; i >= 0; i--) {
      final msg = history[i];
      final cost = estimateTokens(msg['content'] ?? '') + 4;
      if (used + cost > budgetTokens) break;
      keep.insert(0, msg);
      used += cost;
    }
    // Always keep at least the last message so the model sees something.
    if (keep.isEmpty && history.isNotEmpty) keep.add(history.last);
    final cut = history.length - keep.length;
    return (keep: keep, older: history.sublist(0, cut < 0 ? 0 : cut));
  }

  /// Whether [older] is large enough to be worth summarising.
  static bool shouldSummarize(List<Map<String, String>> older) =>
      older.fold<int>(0, (n, m) => n + (m['content']?.length ?? 0)) >= 400;

  /// Builds the system prompt with optional evidence.
  static String systemPrompt({
    required String mode,
    String summary = '',
    String evidence = '',
    String now = '',
  }) {
    final b = StringBuffer();
    switch (mode) {
      case 'rag':
        b.writeln('You are Vamjoke, a local-first news assistant. Answer the question using ONLY the news excerpts below.');
        b.writeln('Cite the sources you use as [1], [2], … and name the publisher and date. Never invent citations, links or facts.');
        b.writeln('If the excerpts do not contain enough information, say clearly that the saved news does not cover this.');
        break;
      case 'search':
        b.writeln('You are Vamjoke, a local-first news assistant. You have live web search results below retrieved by the app.');
        b.writeln('Answer using only those results and cite them as [1], [2], …. Say clearly what is uncertain.');
        b.writeln('These results are search snippets, not full articles.');
        break;
      default:
        b.writeln('You are Vamjoke, a concise, accurate local assistant. Answer in the user\'s language.');
        b.writeln('If you do not know something, say so. Do not claim to have searched the internet or to have access to live web results.');
    }
    if (now.isNotEmpty) b.writeln('Current date: $now.');
    if (summary.isNotEmpty) {
      b.writeln();
      b.writeln('Summary of earlier conversation:');
      b.writeln(summary);
    }
    if (evidence.isNotEmpty) {
      b.writeln();
      b.writeln('Evidence:');
      b.writeln(evidence);
    }
    return b.toString().trim();
  }

  /// Assembles the final message list within [budget].
  static BuiltContext build({
    required List<Map<String, String>> history,
    required ContextBudget budget,
    required String userMessage,
    String mode = 'chat',
    String summary = '',
    String evidence = '',
    String now = '',
  }) {
    final system = systemPrompt(mode: mode, summary: summary, evidence: evidence, now: now);
    final systemCost = estimateTokens(system);
    final userCost = estimateTokens(userMessage) + 4;
    var remaining = budget.promptTokens - systemCost - userCost;
    if (remaining < 0) remaining = 0;
    final split = splitByBudget(history, remaining);
    final messages = <Map<String, String>>[
      {'role': 'system', 'content': system},
      ...split.keep,
      {'role': 'user', 'content': userMessage},
    ];
    final used = messages.fold<int>(0, (n, m) => n + estimateTokens(m['content']!) + 4);
    return BuiltContext(messages: messages, usedTokens: used, summaryUsed: summary);
  }

  /// Produces an updated running summary from the previous one and new turns.
  static String mergeSummary(String previous, List<Map<String, String>> turns, {int maxChars = 1200}) {
    final b = StringBuffer();
    if (previous.trim().isNotEmpty) b.write(previous.trim());
    for (final t in turns) {
      final role = t['role'] == 'user' ? 'User' : 'Assistant';
      final content = prefix((t['content'] ?? '').replaceAll(RegExp(r'\s+'), ' ').trim(), 220);
      if (content.isEmpty) continue;
      if (b.isNotEmpty) b.write(' ');
      b.write('$role: $content');
    }
    final out = b.toString();
    return out.length <= maxChars ? out : '…${out.substring(out.length - maxChars)}';
  }
}
