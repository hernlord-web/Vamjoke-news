import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vamjoke_news/store.dart';
import 'package:vamjoke_news/ui.dart';

void main() {
  testWidgets(
    'news screen renders at phone and desktop sizes and all navigation works',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('vamjoke-ui-'),
      ))!;
      final store = AppStore(
        support: dir,
        testHttp: MockClient((_) async => http.Response('', 502)),
      );
      await tester.runAsync(store.init);
      addTearDown(() {
        store.disposeResources();
        dir.delete(recursive: true);
      });
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(VamjokeApp(store: store));
      await tester.pumpAndSettle();
      expect(find.textContaining('Here’s what matters.'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      await tester.tap(find.text('Chat').last);
      await tester.pumpAndSettle();
      expect(find.text('Ask Vamjoke'), findsOneWidget);
      await tester.tap(find.text('Chess').last);
      await tester.pumpAndSettle();
      expect(find.text('Night chess'), findsOneWidget);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(find.text('AI engine'), findsOneWidget);
      tester.view.physicalSize = const Size(1440, 920);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('Private by design'), findsOneWidget);
    },
  );
}
