import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/paper_transition.dart';

void main() {
  const origin = Rect.fromLTWH(16, 260, 360, 96);
  const surface = ValueKey('paper-expansion');
  final mask = find.byKey(surface);
  Widget scene(
    bool open, {
    bool reduced = false,
    FocusNode? focus,
    WidgetBuilder? list,
  }) {
    return MaterialApp(
      home: PaperTransition(
        overviewBuilder: list ?? (_) => const Text('list'),
        detail: open ? Scaffold(body: TextField(focusNode: focus)) : null,
        origin: origin,
        preview: const Text('preview'),
        focusOnOpen: focus,
        disableAnimations: reduced,
      ),
    );
  }

  testWidgets(
    'Reversing a partially opened card starts at its current bounds',
    (tester) async {
      await tester.pumpWidget(scene(false));
      await tester.pumpWidget(scene(true));
      await tester.pump();
      expect(tester.getRect(mask), origin);
      await tester.pump(const Duration(milliseconds: 210));
      final middle = tester.getRect(mask);
      expect(middle.height, inExclusiveRange(origin.height, 600));
      await tester.pumpWidget(scene(false));
      expect(tester.getRect(mask), middle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.getRect(mask).height,
        inExclusiveRange(origin.height, middle.height),
      );
      await tester.pumpAndSettle();
      expect(mask, findsNothing);
      expect(find.text('list'), findsOneWidget);
    },
  );

  testWidgets(
    'Long list stays mounted and idle, keyboard waits for expansion',
    (tester) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      var builds = 0;
      Widget list(BuildContext context) {
        builds++;
        return ListView.builder(
          itemCount: 200,
          itemExtent: 80,
          itemBuilder: (_, i) => Text('row $i'),
        );
      }

      await tester.pumpWidget(scene(false, list: list));
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      final offset = scroll.position.pixels;
      expect(offset, greaterThan(0));
      final before = builds;
      await tester.pumpWidget(scene(true, focus: focus, list: list));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 370));
      expect(focus.hasFocus, isFalse);
      expect(tester.getRect(mask).height, lessThan(600));
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      await tester.pumpWidget(scene(true, focus: focus, list: list));
      expect(builds, before);
      await tester.pumpWidget(scene(false, list: list));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)),
        same(scroll),
      );
      expect(scroll.position.pixels, offset);
    },
  );

  testWidgets('Reduced motion goes straight to the requested endpoint', (
    tester,
  ) async {
    await tester.pumpWidget(scene(false, reduced: true));
    await tester.pumpWidget(scene(true, reduced: true));
    expect(tester.getSize(mask), const Size(800, 600));
    await tester.pumpWidget(scene(false, reduced: true));
    expect(mask, findsNothing);
  });
}
