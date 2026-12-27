/// Vamjoke News 2.0 hub: briefings, search, saved stories & notes, sources
/// health, storage, diagnostics, onboarding and live web search settings.
///
/// It deliberately reuses the palette and small widgets of `ui.dart` (the
/// premium shell) so the V2 surfaces look native to the app. Every panel
/// works offline; anything that needs the network or an AI engine says so
/// explicitly instead of faking a result.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../core/models.dart';
import '../core/security/secret_store.dart';
import '../services/search/search_service.dart';
import '../store.dart';
import 'core/utilities/text.dart';
import 'hub_shared.dart';
import 'ui.dart';

/// Entry points used by the shell (Settings, News header).
Future<void> openHub(BuildContext context, AppStore store, {int section = 0}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => HubPage(store: store, initialSection: section)));

class HubPage extends StatefulWidget {
  const HubPage({super.key, required this.store, this.initialSection = 0});
  final AppStore store;
  final int initialSection;
  @override
  State<HubPage> createState() => _HubPageState();
}

class _HubPageState extends State<HubPage> {
  late int section = widget.initialSection;
  final query = TextEditingController();
  final briefingCategory = ValueNotifier<String>('');
  bool live = false;
  SearchOutcome? outcome;

  AppStore get store => widget.store;

  @override
  void dispose() {
    query.dispose();
    briefingCategory.dispose();
    super.dispose();
  }

  static const _sections = [
    ('Briefings', Icons.article_outlined),
    ('Search', Icons.manage_search_rounded),
    ('Saved & notes', Icons.bookmark_border_rounded),
    ('Sources', Icons.rss_feed_rounded),
    ('Storage', Icons.sd_storage_outlined),
    ('Diagnostics', Icons.monitor_heart_outlined),
    ('Web search', Icons.travel_explore_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final body = switch (section) {
          0 => _BriefingsView(store: store, category: briefingCategory),
          1 => _SearchView(
              store: store,
              query: query,
              live: live,
              outcome: outcome,
              onLive: (v) => setState(() => live = v),
              onOutcome: (o) => setState(() => outcome = o),
            ),
          2 => _SavedView(store: store),
          3 => _SourcesView(store: store),
          4 => _StorageView(store: store),
          5 => _DiagnosticsView(store: store),
          _ => _WebSearchSettings(store: store),
        };
        return Scaffold(
          appBar: AppBar(
            title: const Text('Newsroom', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20, letterSpacing: -.5)),
            backgroundColor: cBg(context),
            surfaceTintColor: Colors.transparent,
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 220,
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(12, 8, 4, 24),
                            children: [
                              for (var i = 0; i < _sections.length; i++)
                                _HubNavItem(
                                  label: _sections[i].$1,
                                  icon: _sections[i].$2,
                                  active: section == i,
                                  onTap: () => setState(() => section = i),
                                ),
                            ],
                          ),
                        ),
                        Expanded(child: body),
                      ],
                    )
                  : Column(
                      children: [
                        SizedBox(
                          height: 46,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                            children: [
                              for (var i = 0; i < _sections.length; i++)
                                Padding(
                                  padding: const EdgeInsets.only(right: 7),
                                  child: HubPill(
                                    _sections[i].$1,
                                    active: section == i,
                                    onTap: () => setState(() => section = i),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(child: body),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _HubNavItem extends StatelessWidget {
  const _HubNavItem({required this.label, required this.icon, required this.active, required this.onTap});
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: active ? cSelectedCard(context) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(icon, size: 19, color: active ? cViolet(context) : cMuted(context)),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        color: active ? cInk(context) : cMuted(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

// ---------------------------------------------------------------------------
// Briefings
// ---------------------------------------------------------------------------
class _BriefingsView extends StatelessWidget {
  const _BriefingsView({required this.store, required this.category});
  final AppStore store;
  final ValueNotifier<String> category;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
        valueListenable: category,
        builder: (context, cat, _) {
          final topics = <String>{...store.articles.map((a) => a.topic)}.toList()..sort();
          return ListView(
            key: const PageStorageKey('hub-briefings'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              const HubTitle('Your briefings', 'A short, readable digest of the stories you already synced. Saved on this device.'),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  HubPill('All topics', active: cat.isEmpty, onTap: () => category.value = ''),
                  for (final t in topics) HubPill(t, active: cat == t, onTap: () => category.value = t),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  FilledButton.icon(
                    onPressed: store.generating ? null : () => store.generateBriefing(category: cat),
                    icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                    label: Text(store.aiConfigured ? 'Generate with AI' : 'Generate link briefing'),
                  ),
                  OutlinedButton.icon(
                    onPressed: store.generating ? null : () => copyToClipboard(context, store.buildLocalBriefing(category: cat), 'Briefing copied.'),
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: const Text('Copy local briefing'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                store.aiConfigured
                    ? 'Uses ${store.usesLocalAi ? 'your local GGUF model (offline)' : 'the online provider you configured'}. If it fails, a link-based briefing is saved instead.'
                    : 'No AI engine configured — briefings are built from headlines and keep every source link.',
                style: TextStyle(fontSize: 12, color: cMuted(context)),
              ),
              const SizedBox(height: 6),
              if (store.generating) const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 16),
              if (store.briefings.isEmpty)
                const HubEmpty(icon: Icons.article_outlined, title: 'No briefings yet', hint: 'Sync your sources, then generate your first briefing.')
              else
                for (final b in store.briefings) _BriefingCard(store: store, briefing: b),
            ],
          );
        },
      );
}

class _BriefingCard extends StatelessWidget {
  const _BriefingCard({required this.store, required this.briefing});
  final AppStore store;
  final Briefing briefing;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
        decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(18), border: Border.all(color: cLine(context))),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                HubTag(
                  briefing.mode == 'model' ? (briefing.model.isEmpty ? 'AI' : briefing.model).toUpperCase() : 'LINK-BASED',
                  color: briefing.mode == 'model' ? cViolet(context) : cMint(context),
                  icon: briefing.mode == 'model' ? Icons.auto_awesome_rounded : Icons.link_rounded,
                ),
                if (briefing.category.isNotEmpty) ...[const SizedBox(width: 6), HubTag(briefing.category.toUpperCase(), color: cMuted(context))],
                const Spacer(),
                Text(timeAgo(briefing.generatedAt), style: TextStyle(fontSize: 11, color: cMuted(context))),
              ],
            ),
            const SizedBox(height: 9),
            SelectableText(briefing.text, style: TextStyle(fontSize: 13.5, height: 1.5, color: cInk(context))),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: 'Copy briefing',
                  icon: Icon(Icons.copy_rounded, size: 17, color: cMuted(context)),
                  onPressed: () => copyToClipboard(context, briefing.text, 'Briefing copied.'),
                ),
                IconButton(
                  tooltip: 'Share briefing',
                  icon: Icon(Icons.ios_share_rounded, size: 17, color: cMuted(context)),
                  onPressed: () => shareText(context, briefing.text, 'Vamjoke briefing'),
                ),
                IconButton(
                  tooltip: 'Delete briefing',
                  icon: Icon(Icons.delete_outline_rounded, size: 18, color: cMuted(context)),
                  onPressed: () => store.deleteBriefing(briefing.id),
                ),
              ],
            ),
          ],
        ),
      );
}

// ---------------------------------------------------------------------------
// Search (local RAG first, optional live web)
// ---------------------------------------------------------------------------
class _SearchView extends StatelessWidget {
  const _SearchView({
    required this.store,
    required this.query,
    required this.live,
    required this.outcome,
    required this.onLive,
    required this.onOutcome,
  });
  final AppStore store;
  final TextEditingController query;
  final bool live;
  final SearchOutcome? outcome;
  final ValueChanged<bool> onLive;
  final ValueChanged<SearchOutcome?> onOutcome;

  Future<void> _run() async {
    onOutcome(await store.searchNews(query.text, live: live));
  }

  @override
  Widget build(BuildContext context) {
    final webConfigured = store.searchProvider != 'none';
    final out = outcome;
    return ListView(
      key: const PageStorageKey('hub-search'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const HubTitle('Search your newsroom', 'Full-text search over every story on this device. Web search is optional and off unless you enable it.'),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: query,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _run(),
                decoration: const InputDecoration(hintText: 'e.g. local AI on phones, GPU prices…', prefixIcon: Icon(Icons.search_rounded, size: 19)),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(onPressed: store.searching ? null : _run, child: const Text('Search')),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Switch(
              value: live && webConfigured,
              onChanged: webConfigured ? onLive : null,
            ),
            Expanded(
              child: Text(
                webConfigured
                    ? 'Also search the web with ${searchProviders[store.searchProvider]} (results are labelled Web)'
                    : 'Web search is off. Enable Brave, Tavily or a custom endpoint under “Web search”.',
                style: TextStyle(fontSize: 12, color: cMuted(context)),
              ),
            ),
          ],
        ),
        if (store.searching) ...[
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 6),
          Text(store.searchStatus, style: TextStyle(fontSize: 12, color: cMuted(context))),
        ],
        const SizedBox(height: 10),
        if (out != null) ...[
          Text(out.status, style: TextStyle(fontSize: 12, color: cMuted(context))),
          const SizedBox(height: 10),
          if (out.web.isNotEmpty) ...[
            HubSectionLabel('WEB RESULTS · ${searchProviders[store.searchProvider]?.toUpperCase()}'),
            for (final r in out.web) _WebResultTile(result: r),
            const SizedBox(height: 10),
          ],
          if (out.local.isNotEmpty) ...[
            HubSectionLabel('LOCAL STORIES · ${out.local.length}'),
            for (final a in out.local) _ResultTile(store: store, article: a),
          ],
          if (out.web.isEmpty && out.local.isEmpty)
            const HubEmpty(icon: Icons.search_off_rounded, title: 'No matches', hint: 'Try fewer or different words. Local search looks at titles and summaries.'),
        ] else if (store.searchHistory.isNotEmpty) ...[
          HubSectionLabel('RECENT SEARCHES'),
          for (final h in store.searchHistory.take(8))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.history_rounded, size: 18, color: cMuted(context)),
              title: Text(h.query, style: TextStyle(fontSize: 13.5, color: cInk(context))),
              subtitle: Text(h.kind == 'web' ? 'web + local' : 'local', style: TextStyle(fontSize: 11.5, color: cMuted(context))),
              onTap: () {
                query.text = h.query;
                _run();
              },
            ),
        ] else
          const HubEmpty(icon: Icons.manage_search_rounded, title: 'Ask your newsroom', hint: 'Search every synced story offline — no account, no cloud index.'),
      ],
    );
  }
}

class _WebResultTile extends StatelessWidget {
  const _WebResultTile({required this.result});
  final WebResult result;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(14), border: Border.all(color: cLine(context))),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            HubTag('WEB', color: cCoral(context), icon: Icons.public_rounded),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(result.title.isEmpty ? result.url : result.title, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: cInk(context))),
                  if (result.snippet.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(result.snippet, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, height: 1.4, color: cMuted(context))),
                  ],
                  const SizedBox(height: 3),
                  Text(result.url, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cViolet(context))),
                ],
              ),
            ),
          ],
        ),
      );
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.store, required this.article});
  final AppStore store;
  final Article article;
  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => showNewsDetail(context, store, article),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(article.title, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: cInk(context))),
              const SizedBox(height: 2),
              Text(
                '${article.source} · ${article.topic} · ${timeAgo(article.published)}${store.noteFor(article).isNotEmpty ? ' · has note' : ''}',
                style: TextStyle(fontSize: 11.5, color: cMuted(context)),
              ),
            ],
          ),
        ),
      );
}

// ---------------------------------------------------------------------------
// Saved & notes
// ---------------------------------------------------------------------------
class _SavedView extends StatefulWidget {
  const _SavedView({required this.store});
  final AppStore store;
  @override
  State<_SavedView> createState() => _SavedViewState();
}

class _SavedViewState extends State<_SavedView> {
  bool notesOnly = false;
  final noteControllers = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final c in noteControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controllerFor(Article a) {
    final c = noteControllers.putIfAbsent(a.id, () => TextEditingController(text: widget.store.noteFor(a)));
    if (!c.selection.isValid && c.text != widget.store.noteFor(a) && !c.selection.isCollapsed) c.text = widget.store.noteFor(a);
    return c;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    var items = store.saved;
    if (notesOnly) items = items.where((a) => store.noteFor(a).trim().isNotEmpty).toList();
    return ListView(
      key: const PageStorageKey('hub-saved'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const HubTitle('Saved & notes', 'Bookmarked stories, your private notes and AI summaries are kept when old news expires.'),
        Row(
          children: [
            HubPill('All saved · ${store.saved.length}', active: !notesOnly, onTap: () => setState(() => notesOnly = false)),
            const SizedBox(width: 7),
            HubPill('With notes', active: notesOnly, onTap: () => setState(() => notesOnly = true)),
          ],
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          HubEmpty(
            icon: Icons.bookmark_border_rounded,
            title: notesOnly ? 'No notes yet' : 'Nothing saved yet',
            hint: 'Tap the bookmark on any story to keep it here — saved stories never expire automatically.',
          )
        else
          for (final a in items)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(16), border: Border.all(color: cLine(context))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => showNewsDetail(context, store, a),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(a.title, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: cInk(context))),
                              const SizedBox(height: 2),
                              Text('${a.source} · ${a.topic} · ${timeAgo(a.published)}', style: TextStyle(fontSize: 11.5, color: cMuted(context))),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove bookmark',
                        icon: Icon(Icons.bookmark_rounded, size: 19, color: cViolet(context)),
                        onPressed: () => store.toggleSaved(a),
                      ),
                    ],
                  ),
                  if (store.aiBriefFor(a).isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('AI: ${store.aiBriefFor(a)}', style: TextStyle(fontSize: 12, height: 1.4, color: cMuted(context))),
                    ),
                  TextField(
                    controller: _controllerFor(a),
                    minLines: 1,
                    maxLines: 4,
                    style: TextStyle(fontSize: 13, color: cInk(context)),
                    decoration: const InputDecoration(hintText: 'Add a private note…', isDense: true),
                    onChanged: (v) => store.setNote(a, v),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Sources health
// ---------------------------------------------------------------------------
class _SourcesView extends StatelessWidget {
  const _SourcesView({required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) {
    final feeds = [...store.feeds]..sort((a, b) => b.priority.compareTo(a.priority));
    return ListView(
      key: const PageStorageKey('hub-sources'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        HubTitle('Sources', '${feeds.where((f) => f.enabled).length} of ${feeds.length} enabled · priority decides which story wins a duplicate. ${store.feedErrors.length} failing.'),
        Row(
          children: [
            FilledButton.icon(
              onPressed: store.busy ? null : () => store.sync(),
              icon: const Icon(Icons.sync_rounded, size: 16),
              label: const Text('Sync now'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SourcesPage(store: store, initialTab: 1))),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Add feed'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (feeds.isEmpty) const HubEmpty(icon: Icons.rss_feed_rounded, title: 'No sources', hint: 'Add an RSS or Atom feed to get started.'),
        for (final f in feeds) _FeedHealthTile(store: store, feed: f, error: store.feedErrors[f.url] ?? f.lastError),
      ],
    );
  }
}

class _FeedHealthTile extends StatelessWidget {
  const _FeedHealthTile({required this.store, required this.feed, this.error});
  final AppStore store;
  final Feed feed;
  final String? error;
  @override
  Widget build(BuildContext context) {
    final ok = error == null || error!.isEmpty;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(16), border: Border.all(color: cLine(context))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(ok ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded, size: 18, color: ok ? cMint(context) : cCoral(context)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(feed.name, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: cInk(context))),
              ),
              Text('${feed.kind.toUpperCase()} · ${feed.topic}', style: TextStyle(fontSize: 11, color: cMuted(context))),
              Switch(value: feed.enabled, onChanged: (_) => store.toggleFeed(feed.url)),
            ],
          ),
          Text(
            'Priority ${feed.priority} · every ${feed.intervalMinutes} min · reliability ${(feed.reliability * 100).round()}%'
            '${feed.lastOk == null ? '' : ' · last ok ${timeAgo(feed.lastOk!)}'}',
            style: TextStyle(fontSize: 11.5, color: cMuted(context)),
          ),
          if (!ok) Padding(padding: const EdgeInsets.only(top: 3), child: Text('Last error: $error', style: TextStyle(fontSize: 11.5, color: cCoral(context)))),
          Row(
            children: [
              IconButton(
                tooltip: 'Lower priority',
                icon: const Icon(Icons.remove_circle_outline_rounded, size: 18),
                onPressed: feed.priority <= 0 ? null : () => store.updateFeed(feed.copyWith(priority: feed.priority - 1)),
              ),
              Text('P${feed.priority}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cInk(context))),
              IconButton(
                tooltip: 'Raise priority',
                icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                onPressed: feed.priority >= 5 ? null : () => store.updateFeed(feed.copyWith(priority: feed.priority + 1)),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Sync this source now',
                icon: const Icon(Icons.refresh_rounded, size: 18),
                onPressed: store.busy ? null : () => store.sync(bypass: true, specificUrl: feed.url),
              ),
              IconButton(
                tooltip: 'Remove source',
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                onPressed: () => store.removeFeed(feed.url),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Storage
// ---------------------------------------------------------------------------
class _StorageView extends StatelessWidget {
  const _StorageView({required this.store});
  final AppStore store;

  int _dirSize(Directory d) {
    if (!d.existsSync()) return 0;
    var total = 0;
    try {
      for (final e in d.listSync(recursive: true, followLinks: false)) {
        if (e is File) {
          try {
            total += e.lengthSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final support = store.supportDirectory;
    final isDesktopOrPhone = Platform.isAndroid || Platform.isIOS || Platform.isWindows || Platform.isLinux;
    final dbBytes = support == null ? 0 : _dirSize(Directory(support));
    final saved = store.saved.length;
    final noted = store.notes.values.where((n) => n.trim().isNotEmpty).length;
    return ListView(
      key: const PageStorageKey('hub-storage'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const HubTitle('Storage & retention', 'Everything is stored in a private SQLite database on this device. Old stories expire after the retention window; saved stories, notes, briefings and chats are never auto-deleted.'),
        _StatRow(label: 'App data folder', value: support == null ? 'n/a' : formatBytes(dbBytes), sub: support),
        _StatRow(label: 'Stories kept', value: '${store.articles.length}', sub: '$saved bookmarked · $noted with notes'),
        _StatRow(label: 'Saved stories protected from expiry', value: 'Yes', sub: 'Bookmarks, notes and AI briefs are excluded from pruning'),
        _StatRow(label: 'Retention window', value: '${store.retention} ${store.retention == 1 ? 'day' : 'days'}', sub: 'Change it in Settings → Automatic expiry'),
        _StatRow(
          label: 'On-device database',
          value: 'SQLite ${store.databaseInfo?.sqliteVersion ?? 'n/a'}',
          sub: 'schema v${store.databaseInfo?.userVersion ?? '?'} · FTS5 ${store.databaseInfo?.fts5 == true ? 'on' : 'off'} · ${store.databaseInfo?.status ?? ''}',
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 9,
          runSpacing: 9,
          children: [
            OutlinedButton.icon(
              onPressed: () => _confirmClear(context, store, includingSaved: false),
              icon: const Icon(Icons.delete_sweep_outlined, size: 16),
              label: const Text('Clear old stories now'),
            ),
            OutlinedButton.icon(
              onPressed: () => _confirmClear(context, store, includingSaved: true),
              icon: const Icon(Icons.delete_forever_outlined, size: 16),
              label: const Text('Delete all stories'),
            ),
            if (isDesktopOrPhone)
              TextButton.icon(onPressed: store.createBackup, icon: const Icon(Icons.backup_outlined, size: 16), label: const Text('Back up database')),
          ],
        ),
      ],
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value, this.sub});
  final String label, value;
  final String? sub;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(14), border: Border.all(color: cLine(context))),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: cInk(context))),
                  if (sub != null && sub!.isNotEmpty) Text(sub!, style: TextStyle(fontSize: 11.5, color: cMuted(context))),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(value, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: cViolet(context))),
          ],
        ),
      );
}

Future<void> _confirmClear(BuildContext context, AppStore store, {required bool includingSaved}) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(includingSaved ? 'Delete all stories?' : 'Clear old stories?'),
      content: Text(
        includingSaved
            ? 'This removes every story and bookmark on this device. Notes, briefings and chats are kept.'
            : 'Stories older than ${store.retention} days are removed. Saved stories are safe.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ),
  );
  if (yes == true) await store.clearOld(includingSaved: includingSaved);
}

// ---------------------------------------------------------------------------
// Diagnostics
// ---------------------------------------------------------------------------
class _DiagnosticsView extends StatelessWidget {
  const _DiagnosticsView({required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) {
    final report = store.diagnosticsReport.isEmpty ? store.exportDiagnostics() : store.diagnosticsReport;
    return ListView(
      key: const PageStorageKey('hub-diagnostics'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        HubTitle('Diagnostics', 'Device, database, AI engine, search and sync state. API keys are masked — share this report when something goes wrong.'),
        Wrap(
          spacing: 9,
          runSpacing: 9,
          children: [
            FilledButton.icon(
              onPressed: () {
                store.exportDiagnostics();
                copyToClipboard(context, store.diagnosticsReport, 'Diagnostics copied.');
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('Copy report'),
            ),
            OutlinedButton.icon(
              onPressed: () => shareText(context, report, 'Vamjoke News diagnostics'),
              icon: const Icon(Icons.ios_share_rounded, size: 16),
              label: const Text('Share'),
            ),
            OutlinedButton.icon(
              onPressed: () => store.runIntegrityCheck(),
              icon: const Icon(Icons.health_and_safety_outlined, size: 16),
              label: const Text('Check database'),
            ),
          ],
        ),
        if (store.status.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(store.status, style: TextStyle(fontSize: 12, color: cMuted(context))),
        ],
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: cPanel(context), borderRadius: BorderRadius.circular(16), border: Border.all(color: cLine(context))),
          child: SelectableText(report, style: TextStyle(fontSize: 12, height: 1.5, fontFamily: 'monospace', color: cInk(context))),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Web search settings
// ---------------------------------------------------------------------------
class _WebSearchSettings extends StatefulWidget {
  const _WebSearchSettings({required this.store});
  final AppStore store;
  @override
  State<_WebSearchSettings> createState() => _WebSearchSettingsState();
}

class _WebSearchSettingsState extends State<_WebSearchSettings> {
  late String provider = widget.store.searchProvider;
  final key = TextEditingController();
  final endpoint = TextEditingController();
  @override
  void initState() {
    super.initState();
    endpoint.text = widget.store.searchEndpoint;
  }

  @override
  void dispose() {
    key.dispose();
    endpoint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return ListView(
      key: const PageStorageKey('hub-websearch'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const HubTitle('Web search (optional)', 'News, chat context and briefings stay local. Only when you pick a provider here and turn on “also search the web” are queries sent to that service.'),
        for (final entry in searchProviders.entries)
          RadioListTile<String>(
            contentPadding: EdgeInsets.zero,
            value: entry.key,
            groupValue: provider,
            title: Text(entry.value, style: TextStyle(fontSize: 13.5, color: cInk(context))),
            onChanged: (v) => setState(() => provider = v ?? 'none'),
          ),
        if (provider != 'none') ...[
          const SizedBox(height: 6),
          TextField(
            controller: key,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'API key',
              hintText: store.searchApiKey.isEmpty ? 'Not set' : 'Stored: ${SecretStore.mask(store.searchApiKey)}',
              helperText: 'Kept in the device keystore on phones and Windows; never shown in diagnostics.',
            ),
          ),
          if (provider == 'custom') ...[
            const SizedBox(height: 8),
            TextField(
              controller: endpoint,
              decoration: const InputDecoration(
                labelText: 'Custom JSON endpoint (HTTPS)',
                hintText: 'https://search.example.com/api',
                helperText: 'GET ?q=… must return JSON with a list of {title, url, snippet} (or results/items).',
              ),
            ),
          ],
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton(
              onPressed: () {
                store.configureSearch(provider: provider, key: key.text, endpoint: endpoint.text);
                key.clear();
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Web search settings saved.')));
              },
              child: const Text('Save web search'),
            ),
            TextButton(
              onPressed: () => setState(() {
                provider = 'none';
                key.clear();
              }),
              child: const Text('Turn off'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          store.searchProvider == 'none'
              ? 'Web search is off.'
              : 'Active: ${searchProviders[store.searchProvider]}${store.searchApiKey.isEmpty ? ' · no key set' : ' · key ${SecretStore.mask(store.searchApiKey)}'}',
          style: TextStyle(fontSize: 12, color: cMuted(context)),
        ),
      ],
    );
  }
}

/// Text helpers used by hub screens (copy / share through share_plus).
Future<void> copyToClipboard(BuildContext context, String text, String message) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not copy to the clipboard.')));
    }
  }
}

Future<void> shareText(BuildContext context, String text, String title) async {
  try {
    await Share.share(text, subject: title);
  } catch (_) {
    // Desktop or a platform without share support: fall back to the clipboard.
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied instead of sharing.')));
      }
    } catch (_) {}
  }
}

/// JSON export of diagnostics (kept for support bundles / tests).
String diagnosticsJson(String report) => jsonEncode({'report': report});
