import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomiru/pages/media_viewer_page.dart';

void main() {
  testWidgets('single image remains compatible and double tap toggles zoom',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: MediaViewerPage(url: 'https://example.invalid/one.png')));
    expect(find.text('1 / 1'), findsNothing);
    final detector = tester.widget<GestureDetector>(find.byWidgetPredicate(
        (w) => w is GestureDetector && w.onDoubleTap != null));
    detector.onDoubleTapDown!(
        TapDownDetails(localPosition: const Offset(100, 100)));
    detector.onDoubleTap!();
    await tester.pump();
    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 2.5);
    expect(tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>());
    detector.onDoubleTap!();
    await tester.pump();
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'chapter gallery starts at selected illustration and updates count',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: MediaViewerPage(url: 'https://example.invalid/2.png', urls: [
      'https://example.invalid/1.png',
      'https://example.invalid/2.png',
      'https://example.invalid/3.png',
    ])));
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-600, 0));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'small two-finger pinch spread zooms immediately without deadzone and locks PageView',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: MediaViewerPage(url: 'https://example.invalid/1.png', urls: [
      'https://example.invalid/1.png',
      'https://example.invalid/2.png',
    ])));
    await tester.pump();

    final p1 = await tester.startGesture(const Offset(350, 300));
    final p2 = await tester.startGesture(const Offset(450, 300));
    await p1.moveTo(const Offset(340, 300));
    await p2.moveTo(const Offset(460, 300));
    await tester.pump();

    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.2, 0.02));
    expect(tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>());

    await p1.up();
    await p2.up();
    await tester.pump(const Duration(milliseconds: 350));
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.2, 0.02));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'vertical two-finger pinch at 1x is not stolen by vertical dismiss or PageView',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: MediaViewerPage(url: 'https://example.invalid/1.png', urls: [
      'https://example.invalid/1.png',
      'https://example.invalid/2.png',
    ])));
    await tester.pump();

    final p1 = await tester.startGesture(const Offset(400, 260));
    await p1.moveBy(const Offset(0, 12));
    final p2 = await tester.startGesture(const Offset(400, 360));
    await p1.moveTo(const Offset(400, 200));
    await p2.moveTo(const Offset(400, 440));
    await tester.pump();

    expect(find.byType(MediaViewerPage), findsOneWidget);
    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(),
        greaterThan(2.0));
    final pageTranslation = tester.widget<Transform>(find.byWidgetPredicate(
        (w) => w is Transform && w.child is PageView));
    expect(pageTranslation.transform.storage[13], 0.0);

    await p1.up();
    await p2.up();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'pinching below 1x gives elastic feedback and settles back to 1x unlocking PageView',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: MediaViewerPage(url: 'https://example.invalid/1.png', urls: [
      'https://example.invalid/1.png',
      'https://example.invalid/2.png',
    ])));
    await tester.pump();

    final p1 = await tester.startGesture(const Offset(350, 300));
    final p2 = await tester.startGesture(const Offset(450, 300));
    await p1.moveTo(const Offset(300, 300));
    await p2.moveTo(const Offset(500, 300));
    await tester.pump();

    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(2.0, 0.02));

    await p1.up();
    await p2.up();
    await tester.pump();

    final p3 = await tester.startGesture(const Offset(300, 300));
    final p4 = await tester.startGesture(const Offset(500, 300));
    await p3.moveTo(const Offset(370, 300));
    await p4.moveTo(const Offset(430, 300));
    await tester.pump();

    expect(viewer.transformationController!.value.storage[0],
        closeTo(0.86, 0.02));

    await p3.up();
    await p4.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 1.0);
    expect(tester.widget<PageView>(find.byType(PageView)).physics, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'lifting one finger during pinch pans smoothly without toggling chrome',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: MediaViewerPage(url: 'https://example.invalid/1.png')));
    await tester.pump();

    final p1 = await tester.startGesture(const Offset(350, 300));
    final p2 = await tester.startGesture(const Offset(450, 300));
    await p1.moveTo(const Offset(300, 300));
    await p2.moveTo(const Offset(500, 300));
    await tester.pump();

    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    final txBeforePan = viewer.transformationController!.value.storage[12];
    final tyBeforePan = viewer.transformationController!.value.storage[13];

    await p2.up();
    await p1.moveBy(const Offset(40, 30));
    await tester.pump();

    expect(viewer.transformationController!.value.storage[12],
        closeTo(txBeforePan + 40.0, 0.5));
    expect(viewer.transformationController!.value.storage[13],
        closeTo(tyBeforePan + 30.0, 0.5));

    await p1.up();
    await tester.pump(const Duration(milliseconds: 400));

    final chromeAfterPan =
        tester.widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(chromeAfterPan.every((o) => o.opacity == 1), isTrue);

    await tester.tapAt(const Offset(300, 300));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 250));
    final chromeAfterTap =
        tester.widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(chromeAfterTap.every((o) => o.opacity == 0), isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
