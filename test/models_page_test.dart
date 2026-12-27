import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/store.dart';
import 'package:vamjoke_news/ui.dart';
import 'gguf_test.dart' show buildGguf;

void main() {
  testWidgets('local models page shows model info, problems and engine controls', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('vamjoke-models-ui-'),
    ))!;
    final models = Directory('${dir.path}/models')..createSync(recursive: true);
    File('${models.path}/qwen2.5-0.5b-instruct-q4_k_m.gguf')
        .writeAsBytesSync(buildGguf());
    File('${models.path}/weird.gguf')
        .writeAsBytesSync(buildGguf(arch: 'madeuparch'));
    File('${models.path}/tiny.gguf').writeAsStringSync('GGUF');
    final store = AppStore(support: dir);
    await tester.runAsync(store.init);
    addTearDown(() {
      store.disposeResources();
      dir.deleteSync(recursive: true);
    });
    expect(store.models.length, 3);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: LocalModelsPage(store: store)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Local GGUF models'), findsOneWidget);
    expect(find.text('qwen2.5-0.5b-instruct-q4_k_m.gguf'), findsOneWidget);
    expect(find.textContaining('qwen2 · 231M params · IQ2_XS quant · 32k ctx'), findsOneWidget);
    // An architecture the runtime does not know is an advisory note, not a
    // blocker: the model stays selectable so llama.cpp can decide. The tile
    // may sit below the fold, so scroll it into view first.
    await tester.dragUntilVisible(
      find.text('weird.gguf'),
      find.byType(Scrollable).first,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('madeuparch'), findsWidgets);
    expect(find.textContaining('runtime has the final say'), findsWidgets);
    await tester.tap(find.text('weird.gguf'));
    await tester.pumpAndSettle();
    expect(store.activeModel, endsWith('weird.gguf'));
    expect(store.models.firstWhere((m) => m.name == 'weird.gguf').problem, isNull);
    // Scroll down to the tiny (truncated) file: it is flagged, not hidden.
    // The list is a lazy ListView; scroll it far enough to build the card.
    final state = tester.state<ScrollableState>(find.byType(Scrollable).first);
    state.position.jumpTo(650);
    await tester.pumpAndSettle();
    // A 4-byte file is rejected as truncated/empty rather than as a
    // non-GGUF file: the size is checked first because it is the more
    // specific failure.
    expect(find.textContaining('Truncated or empty'), findsWidgets);
    await tester.dragUntilVisible(
      find.text('qwen2.5-0.5b-instruct-q4_k_m.gguf'),
      find.byType(Scrollable).first,
      const Offset(0, 200),
    );
    await tester.pumpAndSettle();
    // Tap the usable model and use the Load button path (no native runtime here,
    // so it must report an error rather than hang or crash).
    await tester.tap(find.text('qwen2.5-0.5b-instruct-q4_k_m.gguf'));
    await tester.pumpAndSettle();
    expect(store.activeModel, endsWith('qwen2.5-0.5b-instruct-q4_k_m.gguf'));
    final state2 = tester.state<ScrollableState>(find.byType(Scrollable).first);
    state2.position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('Load'), findsOneWidget);
    expect(find.text('Unload'), findsOneWidget);
    // Loading without a native runtime must report a failure, not hang.
    await tester.tap(find.text('Load'));
    await tester.pumpAndSettle();
    expect(store.busy, isFalse);
    expect(store.status, isNotEmpty);
  });
}
