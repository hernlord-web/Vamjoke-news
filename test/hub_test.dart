import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vamjoke_news/hub.dart';
import 'package:vamjoke_news/store.dart';

void main() {
  testWidgets('hub renders every section on phone and desktop', (tester) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('vamjoke-hub-')))!;
    final store = AppStore(support: dir, testHttp: MockClient((_) async => http.Response('', 502)));
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(home: HubPage(store: store)));
    await tester.pumpAndSettle();
    expect(find.text('Newsroom'), findsOneWidget);
    // All seven sections exist in the desktop side navigation.
    for (final label in ['Briefings', 'Search', 'Saved & notes', 'Sources', 'Storage', 'Diagnostics', 'Web search']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    // Briefings: local generation is offered even without an AI model.
    expect(find.textContaining('briefing'), findsWidgets);
    await tester.tap(find.text('Search').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved & notes').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sources').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('enabled'), findsWidgets);
    await tester.tap(find.text('Storage').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('SQLite'), findsWidgets);
    await tester.tap(find.text('Diagnostics').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('diagnostics'), findsWidgets);
    await tester.tap(find.text('Web search').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Off'), findsWidgets);

    // Phone layout: horizontal pills replace the side navigation.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(find.text('Briefings'), findsWidgets);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('hub search runs a local query and shows the empty result honestly', (tester) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('vamjoke-hub2-')))!;
    final store = AppStore(support: dir, testHttp: MockClient((_) async => http.Response('', 502)));
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });
    await tester.pumpWidget(MaterialApp(home: HubPage(store: store, initialSection: 1)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'quantum');
    await tester.tap(find.widgetWithText(FilledButton, 'Search'));
    await tester.pumpAndSettle();
    expect(store.searchHistory, isNotEmpty);
    expect(store.searchHistory.first.query, 'quantum');
    expect(find.textContaining('0 local stories'), findsWidgets);
    // Web search is off by default, so no live toggle is offered.
    expect(store.searchProvider, 'none');
  });
}
