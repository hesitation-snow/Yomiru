import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yomiru/api/lk_api.dart';
import 'package:yomiru/api/lk_client.dart';
import 'package:yomiru/api/store.dart';
import 'package:yomiru/pages/dynamic_page.dart';
import 'package:yomiru/widgets/safe_sliver_masonry_grid.dart';

Map<String, dynamic> _buildFeedPayload({int count = 60}) {
  final list = List<Map<String, dynamic>>.generate(count, (i) {
    final repeat = (i % 5) + 1;
    final body = List<String>.filled(
      repeat * 2,
      'dynamic-item-$i sample content paragraph',
    ).join('\n');
    return <String, dynamic>{
      'dynamic_id': 2000 - i,
      'uid': 200 + (i % 7),
      'nickname': 'User $i',
      'content': body,
      'title': i.isEven ? 'Title $i' : '',
      'summary': body,
      'time': '2025-01-01 12:${(59 - (i % 60)).toString().padLeft(2, '0')}:00',
      'like_count': i,
      'comment_count': i % 9,
      'images': i % 3 == 0
          ? [
              {
                'url': 'https://example.com/img_$i.jpg',
                'width': 400,
                'height': 600,
              }
            ]
          : const [],
    };
  });
  return {
    'code': 0,
    'data': {
      'list': list,
      'has_more': false,
      'cursor': '',
    },
  };
}

void _setupDynamicMockClient({int count = 60}) {
  final payload = jsonEncode(_buildFeedPayload(count: count));
  LKApi.client = LKClient.forTesting(
    httpClient: MockClient((request) async {
      if (request.url.path.contains('/api/dynamic/')) {
        return http.Response(
          payload,
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response(
        '{"code":0,"data":{}}',
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
}

Future<void> _pumpDynamicFeed(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(home: DynamicPage(embedded: false)),
  );
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DynamicPage masonry tablet rotation regressions', () {
    late LKClient oldClient;
    late bool oldDataSaver;
    late bool oldLandscape;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      oldClient = LKApi.client;
      oldDataSaver = LKStore.dataSaverMode.value;
      oldLandscape = LKStore.landscapeEnabled.value;
      LKClient.shared.session.clear();
      LKStore.dataSaverMode.value = true;
    });

    tearDown(() {
      LKApi.client = oldClient;
      LKStore.dataSaverMode.value = oldDataSaver;
      LKStore.landscapeEnabled.value = oldLandscape;
      LKClient.shared.session.clear();
    });

    Finder feedScrollable() => find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        );

    ScrollPosition feedPosition(WidgetTester tester) =>
        tester.state<ScrollableState>(feedScrollable()).position;

    Future<void> dragFeed(WidgetTester tester, double dy) async {
      await tester.drag(feedScrollable(), Offset(0, dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets(
      'rotates from 3-col tablet landscape at top to 2-col portrait and back without errors or lockup',
      (tester) async {
        _setupDynamicMockClient(count: 60);
        tester.view.physicalSize = const Size(1366, 1024);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await _pumpDynamicFeed(tester);
        expect(find.byType(Card), findsWidgets);
        expect(find.textContaining('dynamic-item-0'), findsWidgets);
        expect(feedPosition(tester).maxScrollExtent, greaterThan(500));

        tester.view.physicalSize = const Size(800, 1280);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);
        expect(feedPosition(tester).maxScrollExtent, greaterThan(500));

        final beforeScroll = feedPosition(tester).pixels;
        await dragFeed(tester, -400);
        expect(feedPosition(tester).pixels, greaterThan(beforeScroll));
        await dragFeed(tester, 500);
        expect(feedPosition(tester).pixels, lessThan(400));

        tester.view.physicalSize = const Size(1366, 1024);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);
        final afterRotateBack = feedPosition(tester).pixels;
        await dragFeed(tester, -350);
        expect(feedPosition(tester).pixels, greaterThan(afterRotateBack));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rotates from 3-col landscape to 2-col portrait while scrolled deep past cache extent',
      (tester) async {
        _setupDynamicMockClient(count: 60);
        tester.view.physicalSize = const Size(1366, 1024);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await _pumpDynamicFeed(tester);

        for (var i = 0; i < 6 && feedPosition(tester).pixels <= 1200; i++) {
          await dragFeed(tester, -450);
        }
        expect(feedPosition(tester).pixels, greaterThan(1200));

        tester.view.physicalSize = const Size(800, 1280);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);

        final portraitStart = feedPosition(tester).pixels;
        await dragFeed(tester, -400);
        expect(feedPosition(tester).pixels, greaterThan(portraitStart));

        for (var i = 0; i < 20 && feedPosition(tester).pixels > 0; i++) {
          await dragFeed(tester, 500);
        }
        expect(feedPosition(tester).pixels, closeTo(0.0, 1.0));
        expect(find.textContaining('dynamic-item-0'), findsWidgets);

        tester.view.physicalSize = const Size(1366, 1024);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await dragFeed(tester, -500);
        expect(feedPosition(tester).pixels, greaterThan(300));
        await dragFeed(tester, 500);
        expect(feedPosition(tester).pixels, lessThan(200));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'handles same-column-count tablet rotation (1024x768 <-> 768x1024) cleanly when scrolled',
      (tester) async {
        expect(dynamicFeedColumnCount(const Size(1024, 768)), 2);
        expect(dynamicFeedColumnCount(const Size(768, 1024)), 2);

        _setupDynamicMockClient(count: 60);
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await _pumpDynamicFeed(tester);
        for (var i = 0; i < 5 && feedPosition(tester).pixels <= 1000; i++) {
          await dragFeed(tester, -400);
        }
        expect(feedPosition(tester).pixels, greaterThan(1000));

        tester.view.physicalSize = const Size(768, 1024);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);

        final p1 = feedPosition(tester).pixels;
        await dragFeed(tester, -350);
        expect(feedPosition(tester).pixels, greaterThan(p1));
        await dragFeed(tester, 350);
        expect(feedPosition(tester).pixels, lessThan(p1 + 350));

        tester.view.physicalSize = const Size(1024, 768);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);
        final p2 = feedPosition(tester).pixels;
        await dragFeed(tester, -300);
        expect(feedPosition(tester).pixels, greaterThan(p2));
        await dragFeed(tester, 600);
        expect(feedPosition(tester).pixels, lessThan(p2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'handles multi-column to single-column rotation (932x430 <-> 430x932) cleanly',
      (tester) async {
        LKStore.landscapeEnabled.value = true;
        expect(dynamicFeedColumnCount(const Size(932, 430)), 2);
        expect(dynamicFeedColumnCount(const Size(430, 932)), 1);

        _setupDynamicMockClient(count: 50);
        tester.view.physicalSize = const Size(932, 430);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await _pumpDynamicFeed(tester);
        for (var i = 0; i < 4 && feedPosition(tester).pixels <= 600; i++) {
          await dragFeed(tester, -300);
        }
        expect(feedPosition(tester).pixels, greaterThan(600));

        tester.view.physicalSize = const Size(430, 932);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);

        final portraitPos = feedPosition(tester).pixels;
        await dragFeed(tester, -400);
        expect(feedPosition(tester).pixels, greaterThan(portraitPos));
        await dragFeed(tester, 400);
        expect(feedPosition(tester).pixels, lessThan(portraitPos + 400));

        tester.view.physicalSize = const Size(932, 430);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsWidgets);
        final landscapePos = feedPosition(tester).pixels;
        await dragFeed(tester, -250);
        expect(feedPosition(tester).pixels, greaterThan(landscapePos));
        await dragFeed(tester, 350);
        expect(feedPosition(tester).pixels, lessThan(landscapePos + 50));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('SliverSafeMasonryGrid widget unit regressions', () {
    testWidgets(
      'supports dynamic tile height change, layoutVersion mid-list delete, tail append, and empty childCount',
      (tester) async {
        tester.view.physicalSize = const Size(600, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var expandedTile0 = false;
        var layoutVersion = 0;
        var items = List<int>.generate(10, (i) => i);
        final controller = ScrollController();
        addTearDown(controller.dispose);
        late void Function(VoidCallback) setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return Scaffold(
                  body: CustomScrollView(
                    controller: controller,
                    slivers: [
                      SliverSafeMasonryGrid(
                        crossAxisCount: 2,
                        layoutVersion: layoutVersion,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final id = items[index];
                            final height = (id == 0 && expandedTile0)
                                ? 260.0
                                : (80.0 + (id % 3) * 40.0);
                            return SizedBox(
                              key: ValueKey<int>(id),
                              height: height,
                              child: Card(child: Center(child: Text('tile-$id'))),
                            );
                          },
                          childCount: items.length,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );

        final tile2RectBefore = tester.getRect(find.text('tile-2'));
        setHostState(() => expandedTile0 = true);
        await tester.pump();
        final tile2RectAfter = tester.getRect(find.text('tile-2'));
        expect(tile2RectAfter.top, greaterThan(tile2RectBefore.top));
        expect(tester.takeException(), isNull);

        setHostState(() {
          items = List<int>.generate(30, (i) => i);
        });
        await tester.pump();
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -1500),
        );
        await tester.pump();
        expect(controller.offset, greaterThan(400));

        for (var i = 0; i < 6 && find.text('tile-29').evaluate().isEmpty; i++) {
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -400),
          );
          await tester.pump();
        }
        expect(find.text('tile-29'), findsOneWidget);

        controller.jumpTo(450);
        await tester.pump();
        final beforeDeleteOffset = controller.offset;
        expect(beforeDeleteOffset, greaterThan(300));

        setHostState(() {
          items = items.where((id) => id != 3).toList();
          layoutVersion++;
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('tile-3'), findsNothing);
        expect(controller.offset, greaterThan(100));

        controller.jumpTo(0);
        await tester.pump();
        setHostState(() {
          items = [];
          layoutVersion++;
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(Card), findsNothing);
      },
    );
  });
}
