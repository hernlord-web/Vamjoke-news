import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:url_launcher/url_launcher.dart';

import 'chess.dart';
import 'domain.dart';
import 'hub.dart';
import 'hub_shared.dart' show hubAgo;
import 'store.dart';

/// The interface palette. Dark is the signature "X" look; a light palette is
/// used when the device is in light mode.
class VamjokeColors extends ThemeExtension<VamjokeColors> {
  const VamjokeColors({
    required this.bg,
    required this.panel,
    required this.raised,
    required this.line,
    required this.ink,
    required this.muted,
    required this.violet,
    required this.mint,
    required this.coral,
    required this.artColors,
    required this.navBg,
    required this.railBg,
    required this.railActive,
    required this.selectedCard,
    required this.avatarBg,
    required this.pieceLight,
    required this.pieceDark,
  });

  final Color bg, panel, raised, line, ink, muted, violet, mint, coral;
  final List<Color> artColors;
  final Color navBg, railBg, railActive, selectedCard, avatarBg;
  final Color pieceLight, pieceDark;

  static const dark = VamjokeColors(
    bg: Color(0xFF0C0D11),
    panel: Color(0xFF14151A),
    raised: Color(0xFF1B1D25),
    line: Color(0xFF282B35),
    ink: Color(0xFFF3F3F8),
    muted: Color(0xFF9499AB),
    violet: Color(0xFFA78BFA),
    mint: Color(0xFF6BE7B2),
    coral: Color(0xFFF27789),
    artColors: [
      Color(0xFF3C2858),
      Color(0xFF23484A),
      Color(0xFF3A394D),
      Color(0xFF53433B),
      Color(0xFF3B4B68),
    ],
    navBg: Color(0xFF14151A),
    railBg: Color(0xFF0A0B0F),
    railActive: Color(0xFF1B1727),
    selectedCard: Color(0xFF1B1B29),
    avatarBg: Color(0xFF201A30),
    pieceLight: Color(0xFFF1E9DA),
    pieceDark: Color(0xFF4A3B57),
  );

  static const light = VamjokeColors(
    bg: Color(0xFFF5F6FA),
    panel: Color(0xFFFFFFFF),
    raised: Color(0xFFECEEF4),
    line: Color(0xFFE1E4EC),
    ink: Color(0xFF12131A),
    muted: Color(0xFF5E6474),
    violet: Color(0xFF6D4FD8),
    mint: Color(0xFF0F8A5F),
    coral: Color(0xFFC93B52),
    artColors: [
      Color(0xFFCBB8F2),
      Color(0xFFA9DED9),
      Color(0xFFC9CCE4),
      Color(0xFFE6C9B5),
      Color(0xFFB5C8E8),
    ],
    navBg: Color(0xFFFFFFFF),
    railBg: Color(0xFFFBFBFD),
    railActive: Color(0xFFEDE9FB),
    selectedCard: Color(0xFFF0EDFB),
    avatarBg: Color(0xFFEDE9FB),
    pieceLight: Color(0xFFFFF8EC),
    pieceDark: Color(0xFF6D4FD8),
  );

  @override
  VamjokeColors copyWith() => this;

  @override
  VamjokeColors lerp(ThemeExtension<VamjokeColors>? other, double t) =>
      other is VamjokeColors && t >= .5 ? other : this;
}

extension VamjokeContext on BuildContext {
  /// Palette of the current theme.
  VamjokeColors get c =>
      Theme.of(this).extension<VamjokeColors>() ?? VamjokeColors.dark;
}

/// Short palette lookups for the widgets below (resolved per [BuildContext]).
Color cBg(BuildContext c) => c.c.bg;
Color cPanel(BuildContext c) => c.c.panel;
Color cRaised(BuildContext c) => c.c.raised;
Color cLine(BuildContext c) => c.c.line;
Color cInk(BuildContext c) => c.c.ink;
Color cMuted(BuildContext c) => c.c.muted;
Color cViolet(BuildContext c) => c.c.violet;
Color cMint(BuildContext c) => c.c.mint;
Color cCoral(BuildContext c) => c.c.coral;
Color cArt(BuildContext c, int i) => c.c.artColors[i % c.c.artColors.length];
Color cNavBg(BuildContext c) => c.c.navBg;
Color cRailBg(BuildContext c) => c.c.railBg;
Color cRailActive(BuildContext c) => c.c.railActive;
Color cSelectedCard(BuildContext c) => c.c.selectedCard;
Color cAvatarBg(BuildContext c) => c.c.avatarBg;
Color cPieceLight(BuildContext c) => c.c.pieceLight;
Color cPieceDark(BuildContext c) => c.c.pieceDark;

ThemeData vamjokeTheme({bool light = false}) {
  final p = light ? VamjokeColors.light : VamjokeColors.dark;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: p.violet,
        brightness: light ? Brightness.light : Brightness.dark,
        surface: p.bg,
        primary: p.violet,
        secondary: p.mint,
      ).copyWith(
        surface: p.bg,
        surfaceContainer: p.panel,
        surfaceContainerHigh: p.raised,
        outline: p.line,
        onSurface: p.ink,
        onSurfaceVariant: p.muted,
      );
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: color, width: width),
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.bg,
    fontFamily: 'Roboto',
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    dividerColor: p.line,
    extensions: [p],
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.violet,
      selectionColor: p.violet.withValues(alpha: .33),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.panel,
      hintStyle: TextStyle(color: p.muted, fontSize: 14),
      labelStyle: TextStyle(color: p.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: border(p.line),
      enabledBorder: border(p.line),
      focusedBorder: border(p.violet, 1.3),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.ink,
        foregroundColor: p.bg,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.ink,
        side: BorderSide(color: p.line),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.raised,
      contentTextStyle: TextStyle(color: p.ink, fontSize: 13),
      behavior: SnackBarBehavior.floating,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: p.line),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.raised,
      surfaceTintColor: Colors.transparent,
      textStyle: TextStyle(color: p.ink, fontSize: 14),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(p.muted.withValues(alpha: .45)),
      thickness: WidgetStateProperty.all(5),
      radius: const Radius.circular(8),
    ),
  );
}

class VamjokeApp extends StatefulWidget {
  const VamjokeApp({super.key, this.store});
  final AppStore? store;
  @override
  State<VamjokeApp> createState() => _VamjokeAppState();
}

class _VamjokeAppState extends State<VamjokeApp> {
  late final AppStore store = widget.store ?? AppStore();
  @override
  void initState() {
    super.initState();
    // The owner of a store (main() or a test) is responsible for init(); only
    // create it here when this widget created its own default store.
    if (widget.store == null) store.init();
  }

  @override
  void dispose() {
    if (widget.store == null) store.disposeResources();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Vamjoke News',
    theme: vamjokeTheme(light: true),
    darkTheme: vamjokeTheme(),
    themeMode: ThemeMode.system,
    home: VamjokeHome(store: store),
  );
}

class VamjokeHome extends StatefulWidget {
  const VamjokeHome({super.key, required this.store});
  final AppStore store;
  @override
  State<VamjokeHome> createState() => _VamjokeHomeState();
}

class _VamjokeHomeState extends State<VamjokeHome> {
  int tab = 0;
  AppStore get store => widget.store;
  void go(int value) {
    if (value != tab) setState(() => tab = value);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (context, _) {
      final wide = MediaQuery.sizeOf(context).width >= 860;
      final pages = [
        NewsPage(store: store, onOpenSettings: () => go(3)),
        ChatPage(store: store),
        ChessPage(store: store),
        SettingsPage(store: store),
      ];
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
              go(0),
          const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
            if (!store.busy) store.sync(bypass: true);
          },
          const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
              go(0),
          const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
              go(1),
          const SingleActivator(LogicalKeyboardKey.digit3, control: true): () =>
              go(2),
          const SingleActivator(LogicalKeyboardKey.digit4, control: true): () =>
              go(3),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: Row(
              children: [
                if (wide) _SideRail(tab: tab, onSelect: go),
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [cBg(context), cBg(context)],
                        stops: [0, .42],
                      ),
                    ),
                    child: IndexedStack(index: tab, children: pages),
                  ),
                ),
              ],
            ),
            bottomNavigationBar: wide
                ? null
                : NavigationBar(
                    backgroundColor: cNavBg(context),
                    indicatorColor: cViolet(context).withValues(alpha: .16),
                    height: 68,
                    labelBehavior:
                        NavigationDestinationLabelBehavior.alwaysShow,
                    selectedIndex: tab,
                    onDestinationSelected: go,
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.home_outlined),
                        selectedIcon: Icon(Icons.home_rounded),
                        label: 'Home',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.chat_bubble_outline_rounded),
                        selectedIcon: Icon(Icons.chat_bubble_rounded),
                        label: 'Chat',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.grid_on_outlined),
                        selectedIcon: Icon(Icons.grid_on),
                        label: 'Chess',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.tune_rounded),
                        label: 'Settings',
                      ),
                    ],
                  ),
          ),
        ),
      );
    },
  );
}

class _SideRail extends StatelessWidget {
  const _SideRail({required this.tab, required this.onSelect});
  final int tab;
  final ValueChanged<int> onSelect;
  @override
  Widget build(BuildContext context) => Container(
    width: 224,
    decoration: BoxDecoration(
      color: Color(0xFF0A0B0F),
      border: Border(right: BorderSide(color: cLine(context))),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 28, 16, 25),
          child: _Wordmark(),
        ),
        for (final (i, icon, label) in const [
          (0, Icons.home_rounded, 'Home'),
          (1, Icons.chat_bubble_rounded, 'Ask Vamjoke'),
          (2, Icons.grid_on_rounded, 'Night chess'),
          (3, Icons.tune_rounded, 'Settings'),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 3),
            child: Material(
              color: tab == i ? const Color(0xFF1B1727) : Colors.transparent,
              borderRadius: BorderRadius.circular(15),
              child: InkWell(
                borderRadius: BorderRadius.circular(15),
                onTap: () => onSelect(i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        icon,
                        size: 21,
                        color: tab == i ? cViolet(context) : cMuted(context),
                      ),
                      const SizedBox(width: 15),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tab == i ? cInk(context) : cMuted(context),
                            fontWeight: tab == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const Spacer(),
        Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 18, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.shield_outlined, size: 15, color: cMint(context)),
                  SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      'Private by design',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cInk(context),
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 8),
              Text(
                'News, AI and chess.\nRight where you are.',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.65,
                  color: cMuted(context),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Image.asset('assets/vamjoke-logo.png', width: 37, height: 37),
      const SizedBox(width: 9),
      Flexible(
        child: Text(
          'Vamjoke',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: cInk(context),
            fontSize: 21,
            fontWeight: FontWeight.w900,
            letterSpacing: -.9,
          ),
        ),
      ),
      Flexible(
        child: Text(
          ' news',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: cMuted(context),
            fontSize: 12,
            letterSpacing: .2,
          ),
        ),
      ),
    ],
  );
}

class _Pill extends StatelessWidget {
  const _Pill(
    this.label, {
    this.icon,
    this.active = false,
    this.onTap,
    this.color,
  });
  final String label;
  final IconData? icon;
  final bool active;
  final VoidCallback? onTap;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final color = this.color ?? cViolet(context);
    return Material(
      color: active ? color.withValues(alpha: .14) : cPanel(context),
      shape: StadiumBorder(
        side: BorderSide(
          color: active ? color.withValues(alpha: .32) : cLine(context),
        ),
      ),
      child: InkWell(
        onTap: onTap,
        customBorder: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14, color: active ? color : cMuted(context)),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? cInk(context) : cMuted(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.label, {this.color, this.icon});
  final String label;
  final Color? color;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final color = this.color ?? cViolet(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
              letterSpacing: .1,
            ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    this.trailing,
    this.icon,
  });
  final String title, subtitle;
  final Widget? trailing;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 30, 24, 18),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 29,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -1.2,
                        color: cInk(context),
                      ),
                    ),
                  ),
                  if (icon != null) ...[
                    const SizedBox(width: 9),
                    Icon(icon, size: 21, color: cViolet(context)),
                  ],
                ],
              ),
              const SizedBox(height: 7),
              Text(
                subtitle,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: cMuted(context),
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 12), trailing!],
      ],
    ),
  );
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'now';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h';
  return '${d.inDays}d';
}

class NewsPage extends StatelessWidget {
  const NewsPage({
    super.key,
    required this.store,
    required this.onOpenSettings,
  });
  final AppStore store;
  final VoidCallback onOpenSettings;
  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 860;
    final count = store.filtered.length;
    final last = DateTime.tryParse(store.lastSync);
    return SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: CustomScrollView(
            key: const PageStorageKey('news'),
            slivers: [
              if (!narrow)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(25, 23, 25, 0),
                    child: Row(
                      children: [
                        const _Wordmark(),
                        const Spacer(),
                        _ConnectionBadge(
                          store: store,
                          onTap: () => _openModelPicker(context, store),
                        ),
                      ],
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 20 : 28,
                    narrow ? 22 : 27,
                    narrow ? 20 : 28,
                    0,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _Tag(
                                  'YOUR DAILY HORIZON',
                                  color: cMint(context),
                                  icon: Icons.auto_awesome_outlined,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Good evening.\nHere’s what matters.',
                                  style: TextStyle(
                                    fontSize: narrow ? 27 : 34,
                                    height: 1.17,
                                    letterSpacing: -1.2,
                                    fontWeight: FontWeight.w800,
                                    color: cInk(context),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'One quiet place for the things you’re curious about.',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: cMuted(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (narrow)
                            const Padding(
                              padding: EdgeInsets.only(left: 12, top: 25),
                              child: SizedBox.shrink(),
                            ),
                        ],
                      ),
                      if (store.showOnboarding) ...[
                        const SizedBox(height: 16),
                        _OnboardingCard(store: store),
                      ],
                      const SizedBox(height: 22),
                      if (narrow)
                        Row(
                          children: [
                            Expanded(
                              child: _ConnectionBadge(
                                store: store,
                                onTap: () => _openModelPicker(context, store),
                              ),
                            ),
                            const SizedBox(width: 9),
                            _SyncButton(store: store),
                          ],
                        )
                      else
                        Row(
                          children: [
                            Expanded(
                              child: _SearchBox(onChanged: store.setSearch),
                            ),
                            const SizedBox(width: 12),
                            _SyncButton(store: store),
                            const SizedBox(width: 8),
                            _IconButton(
                              icon: Icons.dashboard_customize_outlined,
                              tooltip: 'Newsroom hub',
                              onTap: () => openHub(context, store),
                            ),
                            const SizedBox(width: 8),
                            _IconButton(
                              icon: Icons.tune_rounded,
                              tooltip: 'Topics & sources',
                              onTap: onOpenSettings,
                            ),
                          ],
                        ),
                      const SizedBox(height: 13),
                      if (narrow)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 13),
                          child: _SearchBox(onChanged: store.setSearch),
                        ),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final label in [
                              'All',
                              ...store.topics
                                  .where((t) => t.enabled)
                                  .map((t) => t.name),
                            ])
                              Padding(
                                padding: const EdgeInsets.only(right: 7),
                                child: _Pill(
                                  label == 'All' ? 'For you' : label,
                                  active: store.topic == label,
                                  onTap: () => store.selectTopic(label),
                                ),
                              ),
                            if (narrow) ...[
                              const SizedBox(width: 7),
                              _Pill(
                                'Add topics',
                                icon: Icons.add,
                                color: cMint(context),
                                onTap: onOpenSettings,
                              ),
                              const SizedBox(width: 7),
                              _Pill(
                                'Hub',
                                icon: Icons.dashboard_customize_outlined,
                                color: cViolet(context),
                                onTap: () => openHub(context, store),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
                  child: _HorizonBrief(store: store),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 23, 24, 13),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          store.topic == 'All' ? 'Today’s picks' : store.topic,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: cInk(context),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cRaised(context),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          '$count',
                          style: TextStyle(
                            fontSize: 11,
                            color: cMuted(context),
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (!narrow) ...[
                        Icon(
                          Icons.schedule_rounded,
                          size: 13,
                          color: cMuted(context),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          last == null
                              ? 'Local · auto-expiring'
                              : 'Synced ${_ago(last)} ago · ${store.retention}d expiry',
                          style: TextStyle(
                            fontSize: 11,
                            color: cMuted(context),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (store.busy)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: LinearProgressIndicator(
                        minHeight: 2,
                        color: cViolet(context),
                        backgroundColor: cRaised(context),
                      ),
                    ),
                  ),
                ),
              if (count == 0)
                SliverToBoxAdapter(
                  child: _EmptyNews(store: store, onSetup: onOpenSettings),
                )
              else
                ..._feedSlivers(context, narrow),
              const SliverToBoxAdapter(child: SizedBox(height: 26)),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _feedSlivers(BuildContext context, bool narrow) {
    if (narrow)
      return [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          sliver: SliverList.separated(
            itemCount: store.filtered.length,
            separatorBuilder: (_, _) =>
                Divider(height: 1, color: cLine(context)),
            itemBuilder: (context, i) => NewsRow(
              store: store,
              article: store.filtered[i],
              index: i,
              onTap: () => showNewsDetail(context, store, store.filtered[i]),
            ),
          ),
        ),
      ];
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 26),
        sliver: SliverGrid(
          delegate: SliverChildBuilderDelegate(
            (context, i) => NewsCard(
              store: store,
              article: store.filtered[i],
              index: i,
              onTap: () => showNewsDetail(context, store, store.filtered[i]),
            ),
            childCount: store.filtered.length,
          ),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 640,
            mainAxisExtent: 166,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
          ),
        ),
      ),
    ];
  }
}

void _openModelPicker(BuildContext context, AppStore store) {
  Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => ModelPickerPage(store: store)));
}

class _SearchBox extends StatefulWidget {
  const _SearchBox({required this.onChanged});
  final ValueChanged<String>? onChanged;
  @override
  State<_SearchBox> createState() => _SearchBoxState();
}

class _SearchBoxState extends State<_SearchBox> {
  final controller = TextEditingController();
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 44,
    child: TextField(
      controller: controller,
      enabled: widget.onChanged != null,
      onChanged: widget.onChanged,
      style: TextStyle(fontSize: 13, color: cInk(context)),
      decoration: InputDecoration(
        hintText: 'Search stories, topics or sources',
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 20,
          color: cMuted(context),
        ),
        prefixIconConstraints: const BoxConstraints(minWidth: 41),
        suffixIcon: widget.onChanged == null
            ? null
            : IconButton(
                tooltip: 'Clear search',
                onPressed: () {
                  controller.clear();
                  widget.onChanged!('');
                },
                icon: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: cMuted(context),
                ),
              ),
        suffixIconConstraints: const BoxConstraints(minWidth: 40),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
      ),
    ),
  );
}

class _ConnectionBadge extends StatelessWidget {
  const _ConnectionBadge({required this.store, required this.onTap});
  final AppStore store;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final local = store.usesLocalAi;
    final text = local ? 'On-device AI' : 'Online AI';
    return Tooltip(
      message: 'Choose your AI provider',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: cPanel(context),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: cLine(context)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                local ? Icons.memory_rounded : Icons.cloud_outlined,
                size: 13,
                color: local ? cMint(context) : cViolet(context),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: cInk(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.expand_more_rounded, size: 14, color: cMuted(context)),
            ],
          ),
        ),
      ),
    );
  }
}

class _IconButton extends StatelessWidget {
  const _IconButton({required this.icon, required this.tooltip, this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    icon: Icon(icon, size: 19, color: cMuted(context)),
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(
      minWidth: 34,
      minHeight: 34,
      maxWidth: 34,
      maxHeight: 34,
    ),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: cPanel(context),
      side: BorderSide(color: cLine(context)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}

class _SyncButton extends StatelessWidget {
  const _SyncButton({required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => FilledButton.icon(
    // A manual sync must always fetch fresh feeds: without bypass a tap
    // inside the 8-hour cache window appeared to do nothing at all.
    onPressed: store.busy ? null : () => _manualSync(context, store),
    icon: const Icon(Icons.refresh_rounded, size: 17),
    label: Text(store.busy ? 'Syncing…' : 'Sync now'),
  );
}

/// Shows the result of a manual sync so the button always visibly reacts.
Future<void> _manualSync(BuildContext context, AppStore store) async {
  await store.sync(bypass: true);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(store.status)));
}

/// "Your daily horizon": the AI reads the top headlines and writes a short
/// briefing. Uses the selected GGUF / online model; the button explains itself
/// when no model is connected yet.
class _HorizonBrief extends StatelessWidget {
  const _HorizonBrief({required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) {
    final hasBrief = store.horizonBrief.trim().isNotEmpty;
    final hasModel = store.aiConfigured;
    final busy = store.generating;
    final at = DateTime.tryParse(store.horizonBriefAt);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [cMint(context).withValues(alpha: .13), cPanel(context)],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cLine(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 16,
                color: cMint(context),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'AI HORIZON BRIEF',
                  style: TextStyle(
                    fontSize: 10,
                    letterSpacing: 1.4,
                    fontWeight: FontWeight.w700,
                    color: cMint(context),
                  ),
                ),
              ),
              if (at != null && hasBrief)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    _ago(at),
                    style: TextStyle(fontSize: 11, color: cMuted(context)),
                  ),
                ),
              FilledButton.icon(
                onPressed: busy || !hasModel
                    ? null
                    : () => store.summarizeHorizon(),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 8,
                  ),
                  minimumSize: const Size(0, 34),
                  textStyle: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
                icon: busy
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: cBg(context),
                        ),
                      )
                    : const Icon(Icons.auto_awesome_rounded, size: 14),
                label: Text(hasBrief ? 'Refresh brief' : 'Brief me with AI'),
              ),
            ],
          ),
          const SizedBox(height: 9),
          if (busy && store.streamStatus != null)
            Text(
              store.streamStatus!,
              maxLines: 6,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, height: 1.6, color: cInk(context)),
            )
          else if (hasBrief)
            SelectableText(
              store.horizonBrief,
              style: TextStyle(
                fontSize: 13,
                height: 1.65,
                color: cInk(context),
              ),
            )
          else
            Text(
              hasModel
                  ? 'Let your model read the top stories and write one short briefing of what matters today.'
                  : 'Connect a GGUF model or an online API in Settings and your AI will write a short briefing of the top stories here.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.55,
                color: cMuted(context),
              ),
            ),
        ],
      ),
    );
  }
}

/// First-run card shown on the News page until the user dismisses it. It is
/// informational only — nothing is blocked on it, and it never comes back
/// once "Got it" is tapped ([AppStore.completeOnboarding]).
class _OnboardingCard extends StatelessWidget {
  const _OnboardingCard({required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
    decoration: BoxDecoration(
      color: cPanel(context),
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: cViolet(context).withValues(alpha: .35)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.waving_hand_outlined, size: 16, color: cViolet(context)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Welcome to your local-first newsroom',
                style: TextStyle(
                  color: cInk(context),
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Dismiss',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 18, color: cMuted(context)),
              onPressed: store.completeOnboarding,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Stories, AI briefings and notes stay on this device. Nothing is sent to a cloud unless you connect an online model yourself.',
          style: TextStyle(
            color: cMuted(context),
            fontSize: 12.5,
            height: 1.55,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonal(
              onPressed: () => openHub(context, store, section: 5),
              child: const Text('Run a health check'),
            ),
            OutlinedButton(
              onPressed: () => openHub(context, store),
              child: const Text('Open the hub'),
            ),
            TextButton(
              onPressed: store.completeOnboarding,
              child: const Text('Got it'),
            ),
          ],
        ),
      ],
    ),
  );
}

class _EmptyNews extends StatelessWidget {
  const _EmptyNews({required this.store, required this.onSetup});
  final AppStore store;
  final VoidCallback onSetup;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 510),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: cPanel(context),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: cLine(context)),
              ),
              child: Icon(
                Icons.auto_stories_outlined,
                color: cViolet(context),
                size: 28,
              ),
            ),
            const SizedBox(height: 17),
            Text(
              store.search.trim().isNotEmpty
                  ? 'No stories match this search.'
                  : store.topic != 'All'
                  ? 'Nothing in ${store.topic} yet.'
                  : 'Your newsroom is ready when you are.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 20,
                color: cInk(context),
              ),
            ),
            const SizedBox(height: 9),
            Text(
              store.status,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: cMuted(context),
                height: 1.6,
              ),
            ),
            const SizedBox(height: 17),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 9,
              runSpacing: 9,
              children: [
                FilledButton.icon(
                  onPressed: store.busy
                      ? null
                      : () => _manualSync(context, store),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Sync news'),
                ),
                OutlinedButton.icon(
                  onPressed: onSetup,
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('Topics & sources'),
                ),
              ],
            ),
            const SizedBox(height: 13),
            Text(
              'Pick a few topics or bring an RSS feed. No account or API key is needed to read the news.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: cMuted(context),
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A compact label that always tells the reader where a story came from.
class _SourceChip extends StatelessWidget {
  const _SourceChip({required this.source});
  final String source;
  @override
  Widget build(BuildContext context) {
    final label = source.trim().isEmpty ? 'Unknown source' : source.trim();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: cRaised(context),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: cLine(context)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.public_rounded, size: 11, color: cMint(context)),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: cInk(context),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class NewsRow extends StatelessWidget {
  const NewsRow({
    super.key,
    required this.store,
    required this.article,
    required this.index,
    required this.onTap,
  });
  final AppStore store;
  final Article article;
  final int index;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 15),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _StoryArt(article: article, index: index, size: 86, radius: 16),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        article.topic.toUpperCase(),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          letterSpacing: .7,
                          color: cMint(context),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Spacer(),
                    _ArticleMenu(store: store, article: article),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  article.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: cInk(context),
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    height: 1.35,
                    letterSpacing: -.2,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Flexible(child: _SourceChip(source: article.source)),
                    const SizedBox(width: 6),
                    Text(
                      _ago(article.published),
                      style: TextStyle(color: cMuted(context), fontSize: 11),
                    ),
                    if (store.isSaved(article)) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.bookmark_rounded,
                        size: 15,
                        color: cViolet(context),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class NewsCard extends StatelessWidget {
  const NewsCard({
    super.key,
    required this.store,
    required this.article,
    required this.index,
    required this.onTap,
  });
  final AppStore store;
  final Article article;
  final int index;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: cPanel(context),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: BorderSide(color: cLine(context)),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StoryArt(article: article, index: index, size: 136, radius: 14),
            const SizedBox(width: 15),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          article.topic.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            letterSpacing: .8,
                            color: cMint(context),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _ArticleMenu(store: store, article: article),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Text(
                      article.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cInk(context),
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                        height: 1.3,
                        letterSpacing: -.25,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Flexible(child: _SourceChip(source: article.source)),
                      const SizedBox(width: 7),
                      Text(
                        _ago(article.published),
                        style: TextStyle(color: cMuted(context), fontSize: 11),
                      ),
                      const Spacer(),
                      if (store.isSaved(article))
                        Icon(
                          Icons.bookmark_rounded,
                          size: 15,
                          color: cViolet(context),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _StoryArt extends StatelessWidget {
  const _StoryArt({
    required this.article,
    required this.index,
    required this.size,
    required this.radius,
  });
  final Article article;
  final int index;
  final double size, radius;
  @override
  Widget build(BuildContext context) {
    final hash = article.title.codeUnits.fold<int>(
      index,
      (a, b) => (a * 31 + b) & 0x7fffffff,
    );
    final color = cArt(context, hash);
    final letter = article.title.trim().isEmpty
        ? 'V'
        : article.title.trim()[0].toUpperCase();
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: .95),
            color.withValues(alpha: .42),
            const Color(0xFF11131C),
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: .06)),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -size * .18,
            top: -size * .22,
            child: Container(
              width: size * .75,
              height: size * .75,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withValues(alpha: .08),
                  width: 1.2,
                ),
              ),
            ),
          ),
          Positioned(
            left: size * .16,
            bottom: size * .14,
            child: Text(
              letter,
              style: TextStyle(
                color: Colors.white.withValues(alpha: .9),
                fontSize: size * .35,
                fontWeight: FontWeight.w900,
                height: 1,
                letterSpacing: -2,
              ),
            ),
          ),
          Positioned(
            left: size * .16,
            top: size * .14,
            child: Icon(
              Icons.auto_awesome_rounded,
              size: size * .14,
              color: Colors.white.withValues(alpha: .46),
            ),
          ),
        ],
      ),
    );
  }
}

class _ArticleMenu extends StatelessWidget {
  const _ArticleMenu({required this.store, required this.article});
  final AppStore store;
  final Article article;
  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'Story actions',
    padding: EdgeInsets.zero,
    iconSize: 18,
    icon: Icon(Icons.more_horiz_rounded, color: cMuted(context)),
    constraints: const BoxConstraints(minWidth: 190),
    onSelected: (v) async {
      if (v == 'saved') store.toggleSaved(article);
      if (v == 'open') {
        final u = Uri.tryParse(article.url);
        if (u != null) await launchUrl(u, mode: LaunchMode.externalApplication);
      }
      if (v == 'hide') store.removeArticle(article);
    },
    itemBuilder: (_) => [
      PopupMenuItem(
        value: 'saved',
        child: Text(
          store.isSaved(article) ? 'Remove bookmark' : 'Save for later',
        ),
      ),
      const PopupMenuItem(value: 'open', child: Text('Open original')),
      const PopupMenuItem(value: 'hide', child: Text('Hide this story')),
    ],
  );
}

Future<void> showNewsDetail(
  BuildContext context,
  AppStore store,
  Article article,
) => showDialog<void>(
  context: context,
  builder: (_) => AnimatedBuilder(
    animation: store,
    builder: (context, _) {
      final current =
          store.articles.where((a) => a.id == article.id).firstOrNull ??
          article;
      final saved = store.isSaved(current);
      final brief = store.aiBriefFor(current);
      return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 30),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .86,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(25, 21, 25, 21),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _Tag(current.topic.toUpperCase(), color: cMint(context)),
                      const Spacer(),
                      _IconButton(
                        icon: Icons.close_rounded,
                        tooltip: 'Close story',
                        onTap: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  SelectableText(
                    current.title,
                    style: TextStyle(
                      color: cInk(context),
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      height: 1.27,
                      letterSpacing: -.6,
                    ),
                  ),
                  const SizedBox(height: 11),
                  Text(
                    '${current.source}  ·  ${_ago(current.published)} ago',
                    style: TextStyle(color: cMuted(context), fontSize: 12),
                  ),
                  const SizedBox(height: 22),
                  if (current.summary.trim().isNotEmpty)
                    SelectableText(
                      current.summary.trim(),
                      style: TextStyle(
                        color: cInk(context).withValues(alpha: .86),
                        fontSize: 14,
                        height: 1.75,
                      ),
                    ),
                  if (brief.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    Divider(height: 1, color: cLine(context)),
                    const SizedBox(height: 17),
                    _Tag(
                      'AI BRIEF',
                      color: cViolet(context),
                      icon: Icons.auto_awesome_outlined,
                    ),
                    const SizedBox(height: 10),
                    SelectableText(
                      brief,
                      style: TextStyle(
                        color: cInk(context),
                        fontSize: 14,
                        height: 1.75,
                      ),
                    ),
                    const SizedBox(height: 9),
                    Text(
                      'AI output can be inaccurate. Check the original story.',
                      style: TextStyle(color: cMuted(context), fontSize: 11),
                    ),
                  ],
                  const SizedBox(height: 26),
                  Wrap(
                    spacing: 9,
                    runSpacing: 9,
                    children: [
                      FilledButton.icon(
                        onPressed: () async {
                          final u = Uri.tryParse(current.url);
                          if (u != null) {
                            await launchUrl(
                              u,
                              mode: LaunchMode.externalApplication,
                            );
                          }
                        },
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const Text('Read original'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => store.toggleSaved(current),
                        icon: Icon(
                          saved
                              ? Icons.bookmark_rounded
                              : Icons.bookmark_border_rounded,
                          size: 16,
                          color: saved ? cViolet(context) : cInk(context),
                        ),
                        label: Text(saved ? 'Saved' : 'Save'),
                      ),
                      OutlinedButton.icon(
                        onPressed: store.generating
                            ? null
                            : () async {
                                await store.summarize(current);
                                if (context.mounted &&
                                    store.status.isNotEmpty &&
                                    store.aiBriefFor(current).isEmpty) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(store.status)),
                                  );
                                }
                              },
                        icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                        label: Text(
                          brief.isEmpty
                              ? 'Summarize with AI'
                              : 'Summarize again',
                        ),
                      ),
                    ],
                  ),
                  if (store.generating)
                    Padding(
                      padding: const EdgeInsets.only(top: 13),
                      child: LinearProgressIndicator(
                        minHeight: 2,
                        color: cViolet(context),
                        backgroundColor: cRaised(context),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  ),
);

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.store});
  final AppStore store;
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final input = TextEditingController();
  final scroll = ScrollController();
  AppStore get store => widget.store;

  void send([String? preset]) {
    final value = preset ?? input.text;
    if (value.trim().isEmpty || store.generating) return;
    input.clear();
    // Make sure the selected model is ready before asking: the model may
    // have been unloaded while idle, and a first question should load it
    // instead of failing with "import a model".
    final ready = store.usesLocalAi && store.activeModel == null
        ? store.ensureModelReady()
        : Future<void>.value();
    ready.then((_) => store.sendChat(value)).whenComplete(() {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) {
          scroll.animateTo(
            scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          );
        }
      });
    });
  }

  /// Bottom sheet listing saved conversations: switch, start a new one,
  /// rename, delete or compact the history into a summary.
  Future<void> _showConversations(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cPanel(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .7,
          ),
          child: AnimatedBuilder(
            animation: store,
            builder: (context, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Conversations',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 17,
                            color: cInk(context),
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          store.newChat();
                          Navigator.of(sheet).pop();
                        },
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('New'),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final c in store.conversations)
                        ListTile(
                          dense: true,
                          selected: c.id == store.activeConversationId,
                          title: Text(
                            c.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: cInk(context),
                              fontWeight: c.id == store.activeConversationId
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            'Updated ${hubAgo(c.updated)}${c.summary == null || c.summary!.isEmpty ? '' : ' · summarised'}',
                            style: TextStyle(
                              color: cMuted(context),
                              fontSize: 11,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _IconButton(
                                icon: Icons.drive_file_rename_outline_rounded,
                                tooltip: 'Rename',
                                onTap: () async {
                                  final controller = TextEditingController(
                                    text: c.title,
                                  );
                                  final name = await showDialog<String>(
                                    context: sheet,
                                    builder: (d) => AlertDialog(
                                      title: const Text('Rename conversation'),
                                      content: TextField(
                                        controller: controller,
                                        autofocus: true,
                                        decoration: const InputDecoration(
                                          labelText: 'Title',
                                        ),
                                        onSubmitted: (v) =>
                                            Navigator.of(d).pop(v),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.of(d).pop(),
                                          child: const Text('Cancel'),
                                        ),
                                        FilledButton(
                                          onPressed: () => Navigator.of(
                                            d,
                                          ).pop(controller.text),
                                          child: const Text('Rename'),
                                        ),
                                      ],
                                    ),
                                  );
                                  controller.dispose();
                                  final t = name?.trim() ?? '';
                                  if (t.isNotEmpty) {
                                    store.renameConversation(c.id, t);
                                  }
                                },
                              ),
                              _IconButton(
                                icon: Icons.delete_outline_rounded,
                                tooltip: 'Delete',
                                onTap: () {
                                  store.deleteConversation(c.id);
                                  if (store.conversations.isEmpty) {
                                    Navigator.of(sheet).pop();
                                  }
                                },
                              ),
                            ],
                          ),
                          onTap: () {
                            store.selectConversation(c.id);
                            Navigator.of(sheet).pop();
                          },
                        ),
                      if (store.conversations.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 10, 18, 20),
                          child: Text(
                            'No conversations yet. Ask something to start one.',
                            style: TextStyle(
                              color: cMuted(context),
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (store.chat.length > 4)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                    child: TextButton.icon(
                      onPressed: store.generating
                          ? null
                          : () {
                              store.compactConversation();
                              Navigator.of(sheet).pop();
                            },
                      icon: const Icon(Icons.compress_rounded, size: 16),
                      label: const Text('Compact this conversation'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final local = store.usesLocalAi;
    final canGenerate =
        store.hasLocalModel ||
        (!local &&
            store.apiKey.isNotEmpty &&
            store.apiUrl.isNotEmpty &&
            store.apiModel.isNotEmpty);
    return SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            children: [
              _Header(
                title: 'Ask Vamjoke',
                icon: Icons.auto_awesome_outlined,
                subtitle: local
                    ? 'A private conversation. Your prompts never leave this device.'
                    : 'Online chat · requests go to your configured provider.',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ConnectionBadge(
                      store: store,
                      onTap: () => _openModelPicker(context, store),
                    ),
                    const SizedBox(width: 7),
                    _IconButton(
                      icon: Icons.history_rounded,
                      tooltip: 'Conversations',
                      onTap: store.generating
                          ? null
                          : () => _showConversations(context),
                    ),
                    const SizedBox(width: 7),
                    _IconButton(
                      icon: Icons.add_comment_outlined,
                      tooltip: 'New conversation',
                      onTap: store.generating || store.chat.isEmpty
                          ? null
                          : store.newChat,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: store.chat.isEmpty
                    ? _ChatWelcome(store: store, onPick: send)
                    : ListView.builder(
                        controller: scroll,
                        padding: const EdgeInsets.fromLTRB(21, 6, 21, 20),
                        itemCount: store.chat.length,
                        itemBuilder: (context, i) {
                          final m = store.chat[i];
                          final user = m['role'] == 'user';
                          return Align(
                            alignment: user
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 14),
                              constraints: const BoxConstraints(maxWidth: 700),
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                13,
                                16,
                                13,
                              ),
                              decoration: BoxDecoration(
                                color: user
                                    ? cViolet(context).withValues(alpha: .16)
                                    : cPanel(context),
                                border: Border.all(
                                  color: user
                                      ? cViolet(context).withValues(alpha: .32)
                                      : cLine(context),
                                ),
                                borderRadius: BorderRadius.only(
                                  topLeft: const Radius.circular(19),
                                  topRight: const Radius.circular(19),
                                  bottomLeft: Radius.circular(user ? 19 : 4),
                                  bottomRight: Radius.circular(user ? 4 : 19),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (!user)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: _Tag(
                                        'VAMJOKE  /  AI',
                                        color: cViolet(context),
                                      ),
                                    ),
                                  SelectableText(
                                    m['content'] ?? '',
                                    style: TextStyle(
                                      fontSize: 14,
                                      height: 1.6,
                                      color: cInk(context),
                                    ),
                                  ),
                                  if (!user &&
                                      i == store.chat.length - 1 &&
                                      !store.generating)
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        onPressed: store.regenerateLast,
                                        icon: const Icon(
                                          Icons.refresh_rounded,
                                          size: 15,
                                        ),
                                        label: const Text('Regenerate'),
                                        style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          textStyle: const TextStyle(
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
              if (store.generating)
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 3, 22, 7),
                  child: Row(
                    children: [
                      Icon(
                        Icons.memory_rounded,
                        size: 15,
                        color: cMint(context),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          store.streamStatus ?? 'Thinking locally…',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: cMuted(context),
                            height: 1.4,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: store.stopGeneration,
                        child: Text(
                          'Stop',
                          style: TextStyle(
                            color: cCoral(context),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Container(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 15),
                child: Column(
                  children: [
                    if (!canGenerate)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 11),
                        child: InkWell(
                          onTap: () => _openModelPicker(context, store),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.lock_open_outlined,
                                size: 14,
                                color: cViolet(context),
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  'Connect a GGUF model or online API to chat',
                                  style: TextStyle(
                                    color: cViolet(context),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: input,
                            enabled: !store.generating,
                            minLines: 1,
                            maxLines: 4,
                            onSubmitted: (_) => send(),
                            textInputAction: TextInputAction.send,
                            decoration: const InputDecoration(
                              hintText: 'Ask anything…',
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 15,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                        SizedBox(
                          width: 47,
                          height: 47,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: store.generating || !canGenerate
                                ? null
                                : send,
                            child: const Icon(
                              Icons.arrow_upward_rounded,
                              size: 21,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),
                    Text(
                      local
                          ? 'Private on-device inference · CPU only · unloads after use'
                          : 'Online API · only messages you send are shared with your provider',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 10, color: cMuted(context)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatWelcome extends StatelessWidget {
  const _ChatWelcome({required this.store, required this.onPick});
  final AppStore store;
  final ValueChanged<String> onPick;
  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
    children: [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: const Color(0xFF201A30),
                  borderRadius: BorderRadius.circular(21),
                  border: Border.all(color: const Color(0x445D5098)),
                ),
                child: Icon(
                  Icons.auto_awesome_outlined,
                  color: cViolet(context),
                  size: 28,
                ),
              ),
              const SizedBox(height: 15),
              Text(
                'A little curiosity goes a long way.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: cInk(context),
                  fontSize: 23,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.65,
                ),
              ),
              const SizedBox(height: 9),
              Text(
                'Ask a question, think something through, or make a plan. Start a fresh thread whenever you like.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: cMuted(context),
                  height: 1.6,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 25),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  for (final (icon, text) in const [
                    (Icons.notes_rounded, 'Explain a new idea simply'),
                    (Icons.terminal_rounded, 'Help me debug a small script'),
                    (Icons.edit_note_rounded, 'Draft a short, friendly email'),
                    (
                      Icons.lightbulb_outline_rounded,
                      'Give me a week of dinner ideas',
                    ),
                  ])
                    SizedBox(
                      width: 280,
                      child: Material(
                        color: cPanel(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(15),
                          side: BorderSide(color: cLine(context)),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(15),
                          onTap: () => onPick(text),
                          child: Padding(
                            padding: const EdgeInsets.all(15),
                            child: Row(
                              children: [
                                Icon(icon, size: 18, color: cViolet(context)),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: Text(
                                    text,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: cInk(context),
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

class ChessPage extends StatelessWidget {
  const ChessPage({super.key, required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => SafeArea(
    bottom: false,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000),
        child: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(
              child: _Header(
                title: 'Night chess',
                subtitle:
                    'A small game with a long memory. Your AI model picks the black moves; a tiny built-in engine is the fallback.',
                icon: Icons.grid_on_rounded,
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 21),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth > 760;
                    final game = store.game;
                    final board = ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 515),
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: ChessBoard(store: store),
                      ),
                    );
                    final info = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: game.over
                                    ? cCoral(context)
                                    : cMint(context),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              game.over
                                  ? 'Game complete'
                                  : store.generating
                                  ? 'Thinking…'
                                  : store.chessSource == 'model' &&
                                        store.aiConfigured
                                  ? 'Model ready'
                                  : store.chessSource == 'pawn'
                                  ? 'Pawn ready'
                                  : 'Engine ready',
                              style: TextStyle(
                                color: cMint(context),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              'MOVE ${(game.history.length ~/ 2 + 1).toString().padLeft(2, '0')}',
                              style: TextStyle(
                                color: cMuted(context),
                                fontSize: 10,
                                letterSpacing: 1.6,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 15),
                        Text(
                          game.outcome,
                          style: TextStyle(
                            color: cInk(context),
                            fontSize: 23,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.7,
                          ),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          game.inCheck && !game.over
                              ? 'The king is in check. Find a safe move.'
                              : 'Tap a piece, then a lit square. White plays first.',
                          style: TextStyle(
                            color: cMuted(context),
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 19),
                        Container(
                          padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
                          decoration: BoxDecoration(
                            color: cPanel(context),
                            border: Border.all(color: cLine(context)),
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Row(
                            children: [
                              Image.asset(
                                'assets/vamjoke-logo.png',
                                width: 32,
                                height: 32,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  store.streamStatus ?? store.chessReply,
                                  style: TextStyle(
                                    color: cInk(context),
                                    fontSize: 12,
                                    height: 1.5,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _Tag(
                                store.chessSource == 'model' &&
                                        store.aiConfigured
                                    ? 'MODEL'
                                    : store.chessSource == 'pawn'
                                    ? 'PAWN · NEURAL'
                                    : 'ENGINE',
                                color: cMint(context),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 13),
                        Wrap(
                          spacing: 9,
                          runSpacing: 9,
                          children: [
                            FilledButton.icon(
                              onPressed: store.generating
                                  ? null
                                  : store.newChessGame,
                              icon: const Icon(Icons.replay_rounded, size: 16),
                              label: const Text('New game'),
                            ),
                            OutlinedButton.icon(
                              onPressed: store.generating
                                  ? null
                                  : () => _showChessHelp(context),
                              icon: const Icon(
                                Icons.info_outline_rounded,
                                size: 16,
                              ),
                              label: const Text('How it plays'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 15),
                        _Tag(
                          'LOCAL PLAY · NO ACCOUNT REQUIRED',
                          color: cMuted(context),
                          icon: Icons.lock_outline_rounded,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          store.pawnWeightsPath != null
                              ? 'Pawn — a tiny 0.94M-parameter chess transformer — picks each move locally from the legal move list. No GGUF model is needed for it; a GGUF or online model is used instead when you ask for the model, and the built-in engine is always the fallback.'
                              : store.hasLocalModel
                              ? 'Your GGUF model picks each move from the legal move list. If the model cannot answer or suggests something illegal, a small built-in engine plays instead. Add Pawn weights (pawn*.safetensors) to the models folder for a stronger local neural opponent.'
                              : !store.usesLocalAi && store.aiConfigured
                              ? 'Your online model picks each move from the legal move list. If it cannot answer or suggests something illegal, a small built-in engine plays instead. Add Pawn weights (pawn*.safetensors) to the models folder for a local neural opponent.'
                              : 'Import a GGUF model or connect an online model in Settings to let the AI pick the moves, or add Pawn weights (pawn*.safetensors) to the models folder for a local neural opponent. Until then a small built-in engine plays.',
                          style: TextStyle(
                            color: cMuted(context),
                            fontSize: 11,
                            height: 1.65,
                          ),
                        ),
                      ],
                    );
                    return wide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: Center(child: board)),
                              const SizedBox(width: 38),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 22),
                                  child: info,
                                ),
                              ),
                            ],
                          )
                        : Column(
                            children: [board, const SizedBox(height: 26), info],
                          );
                  },
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 30)),
          ],
        ),
      ),
    ),
  );
}

void _showChessHelp(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text(
      'A small board. A fair game.',
      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20),
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Select one of your white pieces, then a highlighted square. The engine plays black and only uses legal moves.',
          style: TextStyle(height: 1.6, fontSize: 14),
        ),
        const SizedBox(height: 12),
        Text(
          'If Pawn weights are in the models folder, Pawn (a tiny chess transformer that runs entirely on-device) picks a move from the list of legal moves. With a GGUF or online model configured, that model is asked instead; an illegal suggestion is filtered out and the built-in engine plays.',
          style: TextStyle(height: 1.6, fontSize: 13, color: cMuted(context)),
        ),
        const SizedBox(height: 12),
        Text(
          'Standard piece movements, check, castling and pawn promotion are supported. Choose your promotion piece when a pawn reaches the last rank. The game runs entirely on your device.',
          style: TextStyle(height: 1.6, fontSize: 13, color: cMuted(context)),
        ),
      ],
    ),
    actions: [
      FilledButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Got it'),
      ),
    ],
  ),
);

class ChessBoard extends StatefulWidget {
  const ChessBoard({super.key, required this.store});
  final AppStore store;
  @override
  State<ChessBoard> createState() => _ChessBoardState();
}

class _ChessBoardState extends State<ChessBoard> {
  int? selected;
  @override
  Widget build(BuildContext context) {
    final game = widget.store.game;
    final legal = game.legalMoves();
    final targets = selected == null
        ? <int>{}
        : legal.where((m) => m.from == selected).map((m) => m.to).toSet();
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: const Color(0xFF181A23),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cLine(context)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 24,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final square =
                math.min(constraints.maxWidth, constraints.maxHeight) / 8;
            return Stack(
              children: [
                for (var i = 0; i < 64; i++)
                  Positioned(
                    left: i % 8 * square,
                    top: i ~/ 8 * square,
                    width: square,
                    height: square,
                    child: _square(i, game, targets, square),
                  ),
                for (var i = 0; i < 64; i++)
                  Positioned(
                    left: i % 8 * square,
                    top: i ~/ 8 * square,
                    width: square,
                    height: square,
                    child: Semantics(
                      label:
                          '${String.fromCharCode(97 + i % 8)}${8 - i ~/ 8} ${game.board[i]}',
                      button: true,
                      selected: selected == i,
                      child: MouseRegion(
                        cursor:
                            game.turn == 'w' &&
                                !game.over &&
                                !widget.store.generating
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.basic,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.store.generating
                              ? null
                              : () => _tap(i, game, legal),
                          child:
                              selected == i ||
                                  (targets.contains(i) && game.board[i] != '.')
                              ? DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: cMint(
                                        context,
                                      ).withValues(alpha: .85),
                                      width: 2,
                                    ),
                                  ),
                                )
                              : const SizedBox(),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _square(int i, ChessGame game, Set<int> targets, double size) {
    final r = i ~/ 8, c = i % 8, piece = game.board[i], light = (r + c).isEven;
    final label = light ? const Color(0xFF5F5D70) : const Color(0xFFDAD8E8);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: light
              ? const [Color(0xFFB8B4C5), Color(0xFFABA9BA)]
              : const [Color(0xFF6C6C86), Color(0xFF5E6079)],
        ),
      ),
      child: Stack(
        children: [
          if (targets.contains(i) && piece == '.')
            Center(
              child: Container(
                width: size * .24,
                height: size * .24,
                decoration: const BoxDecoration(
                  color: Color(0x886BE7B2),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          if (piece != '.')
            Center(
              child: SizedBox(
                width: size * .9,
                height: size * .9,
                child: _ChessPiece(piece),
              ),
            ),
          if (c == 0)
            Positioned(
              left: 5,
              top: 3,
              child: Text(
                '${8 - r}',
                style: TextStyle(
                  color: label,
                  fontSize: math.max(8, size * .16),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (r == 7)
            Positioned(
              right: 5,
              bottom: 3,
              child: Text(
                String.fromCharCode(97 + c),
                style: TextStyle(
                  color: label,
                  fontSize: math.max(8, size * .16),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _tap(int i, ChessGame game, List<ChessMove> legal) async {
    if (game.over || game.turn != 'w' || widget.store.generating) return;
    final piece = game.board[i];
    if (selected != null) {
      final moves = legal
          .where((m) => m.from == selected && m.to == i)
          .toList();
      if (moves.isNotEmpty) {
        String? uci = moves.first.uci;
        if (moves.length > 1 &&
            moves.any((m) => m.promotion != null) &&
            mounted) {
          final name = (String p) => switch (p.toLowerCase()) {
            'q' => 'Queen',
            'r' => 'Rook',
            'b' => 'Bishop',
            _ => 'Knight',
          };
          uci = await showDialog<String>(
            context: context,
            builder: (context) => SimpleDialog(
              title: const Text('Choose a promotion'),
              children: [
                for (final m in moves.where((m) => m.promotion != null))
                  SimpleDialogOption(
                    onPressed: () => Navigator.of(context).pop(m.uci),
                    child: Text(name(m.promotion!)),
                  ),
              ],
            ),
          );
        }
        if (mounted) setState(() => selected = null);
        // The configured model is asked when the user has one; Pawn (when
        // installed) and the built-in engine are the fallbacks.
        if (uci != null) {
          await widget.store.chessMove(uci, model: widget.store.aiConfigured);
        }
        return;
      }
    }
    if (!mounted) return;
    setState(
      () => selected =
          piece != '.' &&
              piece == piece.toUpperCase() &&
              legal.any((m) => m.from == i)
          ? i
          : null,
    );
  }
}

class _ChessPiece extends StatelessWidget {
  const _ChessPiece(this.piece);
  final String piece;
  @override
  Widget build(BuildContext context) {
    final white = piece == piece.toUpperCase();
    final label = piece.toUpperCase();
    return Semantics(
      label:
          '${white ? 'White' : 'Black'} ${switch (piece.toLowerCase()) {
            'k' => 'king',
            'q' => 'queen',
            'r' => 'rook',
            'b' => 'bishop',
            'n' => 'knight',
            _ => 'pawn',
          }}',
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: piece.toLowerCase() == 'p'
              ? BoxShape.circle
              : BoxShape.rectangle,
          borderRadius: piece.toLowerCase() == 'p'
              ? null
              : BorderRadius.circular(10),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: white
                ? const [Color(0xFFFFFFFF), Color(0xFFD5D2E2)]
                : const [Color(0xFF383349), Color(0xFF181623)],
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x55000000),
              blurRadius: 4,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: FittedBox(
          fit: BoxFit.contain,
          child: Padding(
            padding: EdgeInsets.all(2),
            child: Text(
              label,
              style: TextStyle(
                color: white
                    ? const Color(0xFF332D48)
                    : const Color(0xFFEDE6FF),
                fontSize: 32,
                fontWeight: FontWeight.w900,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => SafeArea(
    bottom: false,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(
              child: _Header(
                title: 'Settings',
                subtitle:
                    'Your feed, your model, your rules. Everything stays on this device unless you choose an online provider.',
                icon: Icons.tune_rounded,
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(21, 0, 21, 32),
              sliver: SliverList.list(
                children: [
                  const _SectionTitle(
                    'NEWSROOM',
                    icon: Icons.dashboard_customize_outlined,
                  ),
                  _Panel(
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const _TileIcon(
                        Icons.dashboard_customize_outlined,
                      ),
                      title: Text('Newsroom hub', style: _tileTitle(context)),
                      subtitle: Text(
                        'Briefings, search, saved notes, sources, storage, diagnostics and web search',
                        style: _tileSub(context),
                      ),
                      trailing: Icon(
                        Icons.chevron_right_rounded,
                        color: cMuted(context),
                      ),
                      onTap: () => openHub(context, store),
                    ),
                  ),
                  const _SectionTitle(
                    'INTELLIGENCE',
                    icon: Icons.memory_rounded,
                  ),
                  _Panel(
                    child: Column(
                      children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const _TileIcon(Icons.auto_awesome_outlined),
                          title: Text('AI engine', style: _tileTitle(context)),
                          subtitle: Text(
                            store.usesLocalAi
                                ? 'On-device GGUF · offline after model download'
                                : 'Online · OpenAI-compatible chat completions',
                            style: _tileSub(context),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cMuted(context),
                          ),
                          onTap: () => _openModelPicker(context, store),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const _TileIcon(Icons.memory_rounded),
                          title: Text(
                            'Local model',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            store.activeModel == null
                                ? 'No GGUF selected · tap to import or download'
                                : '${store.models.where((m) => m.path == store.activeModel).firstOrNull?.name ?? 'Selected GGUF'}  ·  ${store.modelState}',
                            style: _tileSub(context),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cMuted(context),
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => LocalModelsPage(store: store),
                            ),
                          ),
                        ),
                        if (store.activeModel != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(0, 6, 0, 2),
                            child: Row(
                              children: [
                                OutlinedButton.icon(
                                  onPressed: store.busy || store.generating
                                      ? null
                                      : store.loadModel,
                                  icon: const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 16,
                                  ),
                                  label: const Text('Load model'),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  onPressed: store.generating
                                      ? null
                                      : store.unloadModel,
                                  icon: const Icon(
                                    Icons.power_settings_new_rounded,
                                    size: 15,
                                  ),
                                  label: const Text('Unload'),
                                ),
                              ],
                            ),
                          ),
                        if (store.modelState.contains('Loading'))
                          LinearProgressIndicator(
                            minHeight: 2,
                            color: cViolet(context),
                            backgroundColor: cRaised(context),
                          ),
                      ],
                    ),
                  ),
                  const _SectionTitle('NEWSROOM', icon: Icons.rss_feed_rounded),
                  _Panel(
                    child: Column(
                      children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const _TileIcon(Icons.tag_rounded),
                          title: Text(
                            'Topics & suggestions',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            '${store.topics.where((t) => t.enabled).length} enabled · Local AI, Gaming, Free API, Asmongold and more',
                            style: _tileSub(context),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cMuted(context),
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => SourcesPage(store: store),
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const _TileIcon(Icons.language_rounded),
                          title: Text(
                            'RSS & Atom sources',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            '${store.feeds.where((f) => f.enabled).length} of ${store.feeds.length} sources enabled',
                            style: _tileSub(context),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cMuted(context),
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  SourcesPage(store: store, initialTab: 1),
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const _TileIcon(
                            Icons.bookmark_border_rounded,
                          ),
                          title: Text(
                            'Saved stories',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            '${store.saved.length} bookmarked · excluded from automatic expiry',
                            style: _tileSub(context),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: cMuted(context),
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => SavedPage(store: store),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const _SectionTitle(
                    'SCHEDULE & STORAGE',
                    icon: Icons.schedule_rounded,
                  ),
                  _Panel(
                    child: Column(
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          secondary: const _TileIcon(Icons.autorenew_rounded),
                          title: Text(
                            'Automatic collection',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            'Runs while the app is open, on the schedule below',
                            style: _tileSub(context),
                          ),
                          value: store.autoCollect,
                          activeThumbColor: cBg(context),
                          activeTrackColor: cViolet(context),
                          onChanged: (v) => store.updateConfig(autoCollect: v),
                        ),
                        const Divider(height: 1),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          secondary: const _TileIcon(
                            Icons.notifications_none_rounded,
                          ),
                          title: Text(
                            'Notify after new stories',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            'Android notifications; permission is requested when enabled',
                            style: _tileSub(context),
                          ),
                          value: store.notifications,
                          activeThumbColor: cBg(context),
                          activeTrackColor: cViolet(context),
                          onChanged: (v) async {
                            if (v && Platform.isAndroid) {
                              try {
                                final plugin =
                                    FlutterLocalNotificationsPlugin();
                                await plugin
                                    .resolvePlatformSpecificImplementation<
                                      AndroidFlutterLocalNotificationsPlugin
                                    >()
                                    ?.requestNotificationsPermission();
                              } catch (_) {}
                            }
                            store.updateConfig(notifications: v);
                          },
                        ),
                        const Divider(height: 1),
                        _ChoiceRow(
                          label: 'Collection cadence',
                          selected:
                              '${store.interval} ${store.interval == 1 ? 'day' : 'days'}',
                          options: const [1, 3, 4, 6, 7],
                          onPick: (i) => store.updateConfig(
                            interval: const [1, 3, 4, 6, 7][i],
                          ),
                        ),
                        const Divider(height: 1),
                        _ChoiceRow(
                          label: 'Automatic expiry',
                          selected:
                              '${store.retention} ${store.retention == 1 ? 'day' : 'days'}',
                          options: const [1, 2, 3, 4, 7],
                          onPick: (i) => store.updateConfig(
                            retention: const [1, 2, 3, 4, 7][i],
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: _TileIcon(Icons.cached_rounded),
                          title: Text(
                            'Smart cache',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            '8-hour feed cache · 48-entry LRU · 3-hour expiry checks',
                            style: _tileSub(context),
                          ),
                        ),
                        const Divider(height: 1),
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () => _confirmClear(context, store),
                              icon: const Icon(
                                Icons.delete_sweep_outlined,
                                size: 16,
                              ),
                              label: const Text('Clear old stories'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const _SectionTitle(
                    'ON-DEVICE EFFICIENCY',
                    icon: Icons.energy_savings_leaf_outlined,
                  ),
                  _Panel(
                    child: Column(
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          secondary: const _TileIcon(
                            Icons.battery_saver_rounded,
                          ),
                          title: Text(
                            'Battery-safe inference',
                            style: _tileTitle(context),
                          ),
                          subtitle: Text(
                            'CPU-only, 2 compute threads, quantized KV cache, unload when idle',
                            style: _tileSub(context),
                          ),
                          value: store.batterySafe,
                          activeThumbColor: cBg(context),
                          activeTrackColor: cMint(context),
                          onChanged: (v) => store.updateConfig(batterySafe: v),
                        ),
                        const Divider(height: 1),
                        _ChoiceRow(
                          label: 'Compute threads',
                          selected: '${store.threads}',
                          options: const [1, 2, 3, 4, 6, 8],
                          onPick: (i) => store.updateConfig(
                            threads: const [1, 2, 3, 4, 6, 8][i],
                          ),
                        ),
                        const Divider(height: 1),
                        _ChoiceRow(
                          label: 'Context window',
                          selected: '${store.contextSize} tokens',
                          options: const [1024, 2048, 4096, 8192],
                          onPick: (i) => store.updateConfig(
                            contextSize: const [1024, 2048, 4096, 8192][i],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            'Smaller contexts use less memory and heat. Use at most 2048 tokens on phones. Model loading and generation run off the UI thread.',
                            style: _tileSub(context),
                          ),
                        ),
                        if (store.acceleratorAvailable) ...[
                          const Divider(height: 1),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            secondary: const _TileIcon(Icons.speed_rounded),
                            title: Text(
                              'Hardware acceleration',
                              style: _tileTitle(context),
                            ),
                            subtitle: Text(
                              store.useAccelerator
                                  ? 'Offload layers to the Hexagon NPU / OpenCL GPU when available. Falls back to CPU when unsupported.'
                                  : 'CPU only (default, coolest). Enable to try the Hexagon NPU / OpenCL GPU on Snapdragon devices.',
                              style: _tileSub(context),
                            ),
                            value: store.useAccelerator,
                            activeThumbColor: cBg(context),
                            activeTrackColor: cMint(context),
                            onChanged: (v) =>
                                store.updateConfig(useAccelerator: v),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 26),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Image.asset(
                        'assets/vamjoke-logo.png',
                        width: 27,
                        height: 27,
                      ),
                      const SizedBox(width: 9),
                      Text(
                        'VAMJOKE NEWS  /  1.5.0',
                        style: TextStyle(
                          fontSize: 10,
                          color: cMuted(context),
                          letterSpacing: 1.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'A quieter corner of the internet.',
                    style: TextStyle(fontSize: 11, color: cMuted(context)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

TextStyle _tileTitle(BuildContext context) =>
    TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: cInk(context));
TextStyle _tileSub(BuildContext context) =>
    TextStyle(fontSize: 12, color: cMuted(context), height: 1.5);

class _TileIcon extends StatelessWidget {
  const _TileIcon(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) => Container(
    width: 35,
    height: 35,
    decoration: BoxDecoration(
      color: cRaised(context),
      borderRadius: BorderRadius.circular(11),
    ),
    child: Icon(icon, size: 18, color: cViolet(context)),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, {this.icon});
  final String text;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 22, 4, 10),
    child: Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 13, color: cMuted(context)),
          const SizedBox(width: 7),
        ],
        Text(
          text,
          style: TextStyle(
            fontSize: 10,
            color: cMuted(context),
            fontWeight: FontWeight.w700,
            letterSpacing: 1.4,
          ),
        ),
      ],
    ),
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Material(
    color: cPanel(context),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(19),
      side: BorderSide(color: cLine(context)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(17, 8, 17, 8),
      child: child,
    ),
  );
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.label,
    required this.selected,
    required this.options,
    required this.onPick,
  });
  final String label, selected;
  final List<int> options;
  final ValueChanged<int> onPick;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 11),
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 9,
      runSpacing: 8,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: cInk(context),
            fontWeight: FontWeight.w600,
          ),
        ),
        Text('· $selected', style: _tileSub(context)),
        for (final v in options)
          InkWell(
            onTap: () => onPick(options.indexOf(v)),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: selected.startsWith('$v ')
                    ? cViolet(context).withValues(alpha: .17)
                    : cRaised(context),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: selected.startsWith('$v ')
                      ? cViolet(context).withValues(alpha: .4)
                      : cLine(context),
                ),
              ),
              child: Text(
                '$v',
                style: TextStyle(fontSize: 11, color: cInk(context)),
              ),
            ),
          ),
      ],
    ),
  );
}

Future<void> _confirmClear(BuildContext context, AppStore store) async {
  final action = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Clear your local archive?'),
      content: const Text(
        'Old, unbookmarked stories will be removed. Saved stories stay unless you choose to delete those too.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(context, 'saved'),
          child: const Text('Delete saved too'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, 'old'),
          child: const Text('Keep saved'),
        ),
      ],
    ),
  );
  if (action != null) await store.clearOld(includingSaved: action == 'saved');
}

class ModelPickerPage extends StatelessWidget {
  const ModelPickerPage({super.key, required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text(
          'Choose your AI',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            letterSpacing: -.5,
          ),
        ),
        backgroundColor: cBg(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 850),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 30),
            children: [
              Text(
                'PRIVATE ON-DEVICE',
                style: TextStyle(
                  fontSize: 10,
                  color: cMint(context),
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              _ChoiceCard(
                selected: store.usesLocalAi,
                icon: Icons.memory_rounded,
                title: 'Local GGUF',
                subtitle:
                    'Use llama.cpp on your device. This is always preferred: an uploaded GGUF wins over any API key. News collection and reading need no model.',
                color: cMint(context),
                onTap: () {
                  store.updateConfig(provider: 'local');
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LocalModelsPage(store: store),
                    ),
                  );
                },
              ),
              const SizedBox(height: 23),
              Text(
                'ONLINE · YOUR API KEY',
                style: TextStyle(
                  fontSize: 10,
                  color: cViolet(context),
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              _ChoiceCard(
                selected: !store.usesLocalAi && store.provider == 'online',
                icon: Icons.cloud_outlined,
                title: 'OpenAI-compatible API',
                subtitle: store.hasLocalModel
                    ? 'Fallback only: a local GGUF is uploaded, so the online API is not used while it is available. Remove the GGUF to fall back to this API.'
                    : 'Fallback when no GGUF is uploaded. Used for chat, summaries and chess with a compatible online endpoint.',
                color: cViolet(context),
                onTap: () => store.updateConfig(provider: 'online'),
              ),
              const SizedBox(height: 16),
              _OnlineApiForm(store: store),
              const SizedBox(height: 20),
              Text(store.status, style: _tileSub(context)),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });
  final bool selected;
  final IconData icon;
  final String title, subtitle;
  final Color color;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: selected ? const Color(0xFF1B1B29) : cPanel(context),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(19),
      side: BorderSide(
        color: selected ? color.withValues(alpha: .5) : cLine(context),
      ),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(19),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Row(
          children: [
            _TileIcon(icon),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: _tileTitle(context)),
                  const SizedBox(height: 4),
                  Text(subtitle, style: _tileSub(context)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: selected ? color : cMuted(context),
              size: 21,
            ),
          ],
        ),
      ),
    ),
  );
}

class _OnlineApiForm extends StatefulWidget {
  const _OnlineApiForm({required this.store});
  final AppStore store;
  @override
  State<_OnlineApiForm> createState() => _OnlineApiFormState();
}

class _OnlineApiFormState extends State<_OnlineApiForm> {
  late final url = TextEditingController(text: widget.store.apiUrl);
  late final model = TextEditingController(text: widget.store.apiModel);
  late final key = TextEditingController(text: widget.store.apiKey);
  bool obscure = true;

  void _applyPreset(OnlinePreset preset) {
    url.text = preset.url;
    model.text = preset.model;
    widget.store.updateConfig(apiUrl: preset.url, apiModel: preset.model);
    setState(() {});
  }

  @override
  void dispose() {
    url.dispose();
    model.dispose();
    key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Panel(
    child: Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Quick setup', style: _tileSub(context)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final preset in onlinePresets)
                _Pill(
                  preset.name,
                  active: widget.store.apiUrl == preset.url,
                  onTap: () => _applyPreset(preset),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            onlinePresets
                .firstWhere(
                  (p) => p.url == widget.store.apiUrl,
                  orElse: () => onlinePresets.first,
                )
                .note,
            style: TextStyle(color: cMuted(context), fontSize: 11),
          ),
          const SizedBox(height: 13),
          Text('Chat completions endpoint', style: _tileSub(context)),
          const SizedBox(height: 7),
          TextField(
            controller: url,
            onChanged: (v) => widget.store.updateConfig(apiUrl: v),
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              hintText: 'https://api.openai.com/v1/chat/completions',
            ),
          ),
          const SizedBox(height: 12),
          Text('Model', style: _tileSub(context)),
          const SizedBox(height: 7),
          TextField(
            controller: model,
            onChanged: (v) => widget.store.updateConfig(apiModel: v),
            autocorrect: false,
            decoration: const InputDecoration(hintText: 'Provider’s model ID'),
          ),
          const SizedBox(height: 12),
          Text('API key', style: _tileSub(context)),
          const SizedBox(height: 7),
          TextField(
            controller: key,
            onChanged: (v) => widget.store.updateConfig(apiKey: v),
            obscureText: obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              hintText: 'Stored in secure storage on Android',
              suffixIcon: IconButton(
                tooltip: 'Show or hide API key',
                onPressed: () => setState(() => obscure = !obscure),
                icon: Icon(
                  obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                  color: cMuted(context),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'HTTPS required for remote endpoints; HTTP is allowed only for localhost. Your key is never bundled in the app or uploaded by Vamjoke. On Windows it is stored locally in the app database, so use a dedicated key and protect your account.',
            style: TextStyle(
              color: cMuted(context),
              fontSize: 11,
              height: 1.55,
            ),
          ),
        ],
      ),
    ),
  );
}

class LocalModelsPage extends StatelessWidget {
  const LocalModelsPage({super.key, required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text(
          'Local GGUF models',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            letterSpacing: -.5,
          ),
        ),
        backgroundColor: cBg(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 850),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 35),
            children: [
              Container(
                padding: const EdgeInsets.all(17),
                decoration: BoxDecoration(
                  color: const Color(0xFF17221F),
                  borderRadius: BorderRadius.circular(17),
                  border: Border.all(color: const Color(0xFF29443B)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.eco_outlined, color: cMint(context), size: 21),
                    SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Small models, cool devices',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: cInk(context),
                              fontSize: 13,
                            ),
                          ),
                          SizedBox(height: 5),
                          Text(
                            'Start with Qwen 2.5 0.5B or Gemma 3 270M. GGUF is the file format; quantization (Q4/Q8) sets the memory cost. Allow at least 1 GB of free RAM per 0.5B parameters, plus context overhead. Models are not bundled.',
                            style: _tileSub(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: store.busy || store.generating
                          ? null
                          : store.importModel,
                      icon: const Icon(Icons.file_upload_outlined, size: 17),
                      label: const Text('Import a .gguf file'),
                    ),
                  ),
                  if (store.activeModel != null) ...[
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: store.busy || store.generating
                          ? null
                          : store.loadModel,
                      child: const Text('Load'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: store.generating ? null : store.unloadModel,
                      child: const Text('Unload'),
                    ),
                  ],
                ],
              ),
              if (store.busy ||
                  store.status.contains('Import') ||
                  store.status.contains('Loading') ||
                  store.status.contains('Download'))
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (store.busy)
                        const LinearProgressIndicator(minHeight: 2),
                      const SizedBox(height: 6),
                      Text(
                        store.status,
                        style: TextStyle(fontSize: 11, color: cMuted(context)),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 24),
              Text(
                'YOUR MODELS',
                style: TextStyle(
                  fontSize: 10,
                  color: cMuted(context),
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 9),
              if (store.models.isEmpty)
                _Panel(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Icon(
                          Icons.inventory_2_outlined,
                          size: 34,
                          color: cMuted(context),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'No GGUF models imported yet',
                          style: TextStyle(
                            color: cInk(context),
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          'Download a compatible quantized model below, or import a GGUF from your device. Any GGUF the bundled runtime understands is accepted — Qwen, Gemma, Llama, Phi, Mistral and the other families it ships with.',
                          textAlign: TextAlign.center,
                          style: _tileSub(context),
                        ),
                      ],
                    ),
                  ),
                )
              else
                for (final m in store.models)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: cPanel(context),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15),
                        side: BorderSide(
                          color: store.activeModel == m.path
                              ? cViolet(context).withValues(alpha: .55)
                              : cLine(context),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        onTap: store.generating
                            ? null
                            : () {
                                store.chooseModel(m);
                                store.updateConfig(provider: 'local');
                              },
                        contentPadding: const EdgeInsets.fromLTRB(14, 4, 7, 4),
                        leading: Icon(
                          store.activeModel == m.path
                              ? Icons.check_circle_rounded
                              : Icons.circle_outlined,
                          color: store.activeModel == m.path
                              ? cMint(context)
                              : cMuted(context),
                          size: 21,
                        ),
                        title: Text(
                          m.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _tileTitle(context),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m.problem != null
                                  ? '${(m.bytes / 1048576).toStringAsFixed(1)} MB  ·  ⚠ ${m.problem!.title}'
                                  : '${(m.bytes / 1048576).toStringAsFixed(1)} MB${m.info?.summary.isNotEmpty == true ? '  ·  ${m.info!.summary}' : ''}',
                              style: _tileSub(context).copyWith(
                                color: m.problem != null
                                    ? cCoral(context)
                                    : null,
                              ),
                            ),
                            if (m.problem != null)
                              Text(
                                m.problem!.reason,
                                style: _tileSub(context).copyWith(fontSize: 11),
                              )
                            else if (m.note != null)
                              Text(
                                m.note!,
                                style: _tileSub(context).copyWith(fontSize: 11),
                              )
                            else if (store.activeModel == m.path)
                              Text(
                                store.modelState,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: cMint(context),
                                ),
                              )
                            else
                              Text(
                                'Tap to select, then Load (or just ask in Chat)',
                                style: _tileSub(context).copyWith(fontSize: 11),
                              ),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (store.activeModel == m.path &&
                                m.problem == null)
                              IconButton(
                                tooltip: store.modelState.startsWith('Loading')
                                    ? 'Loading…'
                                    : 'Load model now',
                                onPressed: store.busy || store.generating
                                    ? null
                                    : store.loadModel,
                                icon: Icon(
                                  Icons.play_arrow_rounded,
                                  size: 21,
                                  color: cMint(context),
                                ),
                              ),
                            IconButton(
                              tooltip: 'Remove model from this device',
                              onPressed: store.generating
                                  ? null
                                  : () =>
                                        _confirmDeleteModel(context, store, m),
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 19,
                                color: cMuted(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              if (store.modelState != 'No model loaded')
                Padding(
                  padding: const EdgeInsets.only(top: 3, bottom: 6),
                  child: Text(
                    store.modelState,
                    style: TextStyle(fontSize: 11, color: cMint(context)),
                  ),
                ),
              if (store.status.isNotEmpty &&
                  (store.status.contains('Import') ||
                      store.status.contains('Download') ||
                      store.status.contains('Load') ||
                      store.status.contains('could') ||
                      store.status.contains('GGUF') ||
                      store.status.contains('Model')))
                Padding(
                  padding: const EdgeInsets.only(top: 0, bottom: 10),
                  child: Text(
                    store.status,
                    style: TextStyle(fontSize: 11, color: cMuted(context)),
                  ),
                ),
              if (store.engineSupport.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 0, bottom: 14),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cPanel(context),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: cLine(context)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ENGINE RUNTIME',
                          style: TextStyle(
                            fontSize: 10,
                            color: cMuted(context),
                            letterSpacing: 1.4,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 5),
                        SelectableText(
                          store.engineSupport,
                          style: TextStyle(
                            fontSize: 11,
                            color: cMuted(context),
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 19),
              Text(
                'CURATED DOWNLOADS',
                style: TextStyle(
                  fontSize: 10,
                  color: cMuted(context),
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Official model publishers on Hugging Face. Wi-Fi recommended; the download stays in app storage for offline use.',
                style: _tileSub(context),
              ),
              const SizedBox(height: 13),
              for (final m in const [
                _Downloadable(
                  'Qwen 2.5 0.5B Instruct',
                  'Q4_K_M · fast, chat + summaries · about 397 MB',
                  'https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf',
                  'qwen2.5-0.5b-instruct-q4_k_m.gguf',
                ),
                _Downloadable(
                  'Gemma 3 270M IT',
                  'Q8_0 · tiny text model · about 277 MB',
                  'https://huggingface.co/ggml-org/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q8_0.gguf',
                  'gemma-3-270m-it-Q8_0.gguf',
                ),
                _Downloadable(
                  'Qwen 2.5 0.5B Instruct · lighter',
                  'Q3_K_M · smaller download, lower quality · about 349 MB',
                  'https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q3_k_m.gguf',
                  'qwen2.5-0.5b-instruct-q3_k_m.gguf',
                ),
              ])
                _DownloadTile(store: store, model: m),
              const SizedBox(height: 13),
              _DownloadFromUrl(store: store),
              const SizedBox(height: 17),
              Text(
                'No model is downloaded automatically. Local news collection and chess are usable before any model is installed.',
                style: _tileSub(context),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Lets the user paste a public HTTPS link to any GGUF file (for example a
/// model from Hugging Face) and downloads it into app storage. The URL is
/// validated by [SafeHttp.safeEndpoint] inside [AppStore.downloadModel].
class _DownloadFromUrl extends StatefulWidget {
  const _DownloadFromUrl({required this.store});
  final AppStore store;
  @override
  State<_DownloadFromUrl> createState() => _DownloadFromUrlState();
}

class _DownloadFromUrlState extends State<_DownloadFromUrl> {
  final url = TextEditingController();
  final name = TextEditingController();

  @override
  void dispose() {
    url.dispose();
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final busy = store.busy || store.generating;
    String suggested() {
      final raw = url.text.trim();
      if (raw.isEmpty) return 'my-model.gguf';
      final last =
          Uri.tryParse(
            raw,
          )?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ??
          '';
      return last.toLowerCase().endsWith('.gguf') && last.isNotEmpty
          ? last
          : 'my-model.gguf';
    }

    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const _TileIcon(Icons.link_rounded),
            title: Text('Download from a URL', style: _tileTitle(context)),
            subtitle: Text(
              'Paste a direct HTTPS link to a .gguf file. Only public, well-known hosts are allowed; the download can be resumed.',
              style: _tileSub(context),
            ),
          ),
          TextField(
            controller: url,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'GGUF URL (https://…)',
              hintText: 'https://huggingface.co/…/model.gguf',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: name,
            decoration: InputDecoration(
              labelText: 'Save as (optional)',
              helperText:
                  'File name in the models folder · default ${suggested()}',
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: busy || url.text.trim().isEmpty
                  ? null
                  : () async {
                      final n = name.text.trim().isEmpty
                          ? suggested()
                          : name.text.trim();
                      await store.downloadModel(n, url.text.trim());
                      if (!context.mounted) return;
                      url.clear();
                      name.clear();
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(SnackBar(content: Text(store.status)));
                    },
              icon: const Icon(Icons.download_rounded, size: 17),
              label: const Text('Download model'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Downloadable {
  const _Downloadable(this.title, this.subtitle, this.url, this.name);
  final String title, subtitle, url, name;
}

class _DownloadTile extends StatelessWidget {
  const _DownloadTile({required this.store, required this.model});
  final AppStore store;
  final _Downloadable model;
  @override
  Widget build(BuildContext context) => _Panel(
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const _TileIcon(Icons.download_outlined),
      title: Text(model.title, style: _tileTitle(context)),
      subtitle: Text(model.subtitle, style: _tileSub(context)),
      trailing: IconButton(
        tooltip: 'Download ${model.title}',
        onPressed: store.busy || store.generating
            ? null
            : () async {
                await store.downloadModel(model.name, model.url);
                if (context.mounted)
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(store.status)));
              },
        icon: Icon(
          Icons.arrow_downward_rounded,
          color: cViolet(context),
          size: 19,
        ),
      ),
    ),
  );
}

Future<void> _confirmDeleteModel(
  BuildContext context,
  AppStore store,
  LocalModel model,
) async {
  final remove = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Remove this local model?'),
      content: Text(
        'This deletes the app’s copy of ${model.name}. You can import or download it again later.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Keep model'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Remove model'),
        ),
      ],
    ),
  );
  if (remove == true) await store.removeModel(model);
}

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, required this.store, this.initialTab = 0});
  final AppStore store;
  final int initialTab;
  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  late int tab = widget.initialTab;
  final name = TextEditingController(),
      query = TextEditingController(),
      url = TextEditingController();
  @override
  void dispose() {
    name.dispose();
    query.dispose();
    url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: const Text(
            'Newsroom sources',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 20,
              letterSpacing: -.5,
            ),
          ),
          backgroundColor: cBg(context),
          surfaceTintColor: Colors.transparent,
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 850),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 35),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _Pill(
                        'Topics & suggestions',
                        active: tab == 0,
                        onTap: () => setState(() => tab = 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Pill(
                        'RSS & Atom feeds',
                        active: tab == 1,
                        onTap: () => setState(() => tab = 1),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                if (tab == 0) ...[
                  Text(
                    'SUGGESTED TOPICS',
                    style: TextStyle(
                      fontSize: 10,
                      color: cMuted(context),
                      letterSpacing: 1.4,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Enabled topics search Google News RSS, a free API with no key. Select as many as you like; shared feed requests are cached.',
                    style: _tileSub(context),
                  ),
                  const SizedBox(height: 12),
                  for (final t in store.topics)
                    _Panel(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: _TileIconText(t.icon),
                        title: Text(t.name, style: _tileTitle(context)),
                        subtitle: Text(t.query, style: _tileSub(context)),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              value: t.enabled,
                              activeThumbColor: cBg(context),
                              activeTrackColor: cMint(context),
                              onChanged: (_) => store.toggleTopic(t.name),
                            ),
                            IconButton(
                              tooltip: 'Remove topic',
                              onPressed: () => store.removeTopic(t.name),
                              icon: Icon(
                                Icons.close_rounded,
                                size: 17,
                                color: cMuted(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  _Panel(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'ADD YOUR OWN TOPIC',
                            style: TextStyle(
                              fontSize: 10,
                              color: cViolet(context),
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.3,
                            ),
                          ),
                          const SizedBox(height: 13),
                          TextField(
                            controller: name,
                            decoration: const InputDecoration(
                              labelText: 'Topic name',
                              hintText: 'e.g. Retro gaming',
                            ),
                            textInputAction: TextInputAction.next,
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: query,
                            decoration: const InputDecoration(
                              labelText: 'Search terms',
                              hintText: 'retro games OR emulation',
                            ),
                            onSubmitted: (_) => _addTopic(store),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: () => _addTopic(store),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('Add topic'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else ...[
                  Text(
                    'YOUR FEEDS',
                    style: TextStyle(
                      fontSize: 10,
                      color: cMuted(context),
                      letterSpacing: 1.4,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'RSS and Atom are public standards. Bring a blog, newsroom, GitHub releases or community feed. Feeds refresh every 8 hours, with a separate cooldown for manual sync.',
                    style: _tileSub(context),
                  ),
                  const SizedBox(height: 12),
                  for (final f in store.feeds)
                    _Panel(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const _TileIcon(Icons.rss_feed_rounded),
                        title: Text(f.name, style: _tileTitle(context)),
                        subtitle: Text(
                          '${f.topic} · ${f.url}',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: _tileSub(context),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              value: f.enabled,
                              activeThumbColor: cBg(context),
                              activeTrackColor: cMint(context),
                              onChanged: (_) => store.toggleFeed(f.url),
                            ),
                            IconButton(
                              tooltip: 'Remove feed',
                              onPressed: () => store.removeFeed(f.url),
                              icon: Icon(
                                Icons.close_rounded,
                                size: 17,
                                color: cMuted(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  _Panel(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'ADD AN RSS OR ATOM FEED',
                            style: TextStyle(
                              fontSize: 10,
                              color: cViolet(context),
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.3,
                            ),
                          ),
                          const SizedBox(height: 13),
                          TextField(
                            controller: name,
                            decoration: const InputDecoration(
                              labelText: 'Source name',
                              hintText: 'My favorite blog',
                            ),
                            textInputAction: TextInputAction.next,
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: url,
                            decoration: const InputDecoration(
                              labelText: 'Feed URL',
                              hintText: 'https://example.org/feed.xml',
                            ),
                            autocorrect: false,
                            keyboardType: TextInputType.url,
                            textInputAction: TextInputAction.next,
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: query,
                            decoration: const InputDecoration(
                              labelText: 'Topic tag',
                              hintText: 'Technology',
                            ),
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _addFeed(store),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: () => _addFeed(store),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('Add feed'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _addTopic(AppStore store) {
    store.addTopic(name.text, query.text);
    if (name.text.trim().isNotEmpty && query.text.trim().isNotEmpty) {
      name.clear();
      query.clear();
    }
  }

  void _addFeed(AppStore store) {
    store.addFeed(
      name.text,
      url.text,
      query.text.trim().isEmpty ? 'Technology' : query.text.trim(),
    );
    if (validUrl(url.text)) {
      name.clear();
      url.clear();
      query.clear();
    }
  }
}

class _TileIconText extends StatelessWidget {
  const _TileIconText(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    width: 35,
    height: 35,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: cRaised(context),
      borderRadius: BorderRadius.circular(11),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: cViolet(context),
        fontWeight: FontWeight.w700,
        fontSize: 16,
      ),
    ),
  );
}

class SavedPage extends StatelessWidget {
  const SavedPage({super.key, required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text(
          'Saved stories',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            letterSpacing: -.5,
          ),
        ),
        backgroundColor: cBg(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 850),
          child: store.saved.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(30),
                  child: Text(
                    'Bookmark stories to keep them beyond the automatic expiry window.',
                    textAlign: TextAlign.center,
                    style: _tileSub(context),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                  itemCount: store.saved.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) => NewsRow(
                    store: store,
                    article: store.saved[i],
                    index: i,
                    onTap: () => showNewsDetail(context, store, store.saved[i]),
                  ),
                ),
        ),
      ),
    ),
  );
}
