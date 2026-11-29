import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yomiru/api/lk_api.dart';
import 'package:yomiru/api/lk_client.dart';
import 'package:yomiru/api/models.dart';
import 'package:yomiru/api/reader_cache.dart';
import 'package:yomiru/api/store.dart';
import 'package:yomiru/pages/reader_page.dart';
import 'package:yomiru/reader/reader_tts_resume.dart';
import 'package:yomiru/reader/reading_position.dart';
import 'package:yomiru/reader/scroll_layout_index.dart';
import 'package:yomiru/services/app_motion.dart';
import 'package:yomiru/services/reader_volume_keys.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ReaderScrollLayoutIndex centers normal and tall segments in viewport',
      () {
    final index = ReaderScrollLayoutIndex(
      itemExtents: const [100, 100, 80, 900],
      leadingPadding: 40,
    );

    expect(
      index.centeredScrollOffsetForRange(
        rawIndex: 2,
        segmentTop: 10,
        segmentBottom: 50,
        viewportHeight: 800,
      ),
      closeTo(-130, 0.01),
    );

    expect(
      index.centeredScrollOffsetForRange(
        rawIndex: 2,
        segmentTop: 10,
        segmentBottom: 50,
        viewportHeight: 300,
      ),
      closeTo(120, 0.01),
    );

    expect(
      index.centeredScrollOffsetForRange(
        rawIndex: 3,
        segmentTop: 0,
        segmentBottom: 800,
        viewportHeight: 600,
      ),
      closeTo(200, 0.01),
    );
  });

  testWidgets(
      'starting TTS, advancing segment, and double-tapping another line center the spoken line',
      (tester) async {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const wakeChannel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    const ttsChannel = MethodChannel('moe.yutro.yomiru/tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final spokenTexts = <String>[];

    Directory? root;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('yomiru_tts_focus_');
    });

    messenger.setMockMethodCallHandler(pathChannel, (_) async => root!.path);
    messenger.setMockMessageHandler(wakeChannel,
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(ReaderVolumeKeys.channel, (_) async => null);
    messenger.setMockMethodCallHandler(ttsChannel, (call) async {
      if (call.method == 'getEngines') {
        return [
          {'name': 'test.engine', 'label': '测试引擎', 'isSystem': true}
        ];
      }
      if (call.method == 'getVoices') {
        return [
          {'id': 'zh-CN-test', 'name': '测试中文', 'locale': 'zh-CN'}
        ];
      }
      if (call.method == 'setLanguage') return {'available': true};
      if (call.method == 'setVoice' || call.method == 'setSpeechRate') {
        return true;
      }
      if (call.method == 'speak') {
        final args = call.arguments as Map;
        spokenTexts.add(args['text'] as String);
        return {'accepted': true, 'utteranceId': args['utteranceId']};
      }
      return null;
    });

    SharedPreferences.setMockInitialValues({
      'r_paged': false,
      'r_vol_turn': false,
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    LKStore.animationsEnabled.value = false;
    LKClient.shared.session.clear();
    LKApi.client = LKClient.forTesting(httpClient: MockClient((request) async {
      final data = <String, dynamic>{};
      if (request.url.path.endsWith('/get-chapter-detail')) {
        data.addAll({
          'chapter_id': 317999,
          'volume_id': 1,
          'chapter_no': 1,
          'title': 'TTS focus fixture',
          'body_snapshot': {
            'body_html': List.generate(
              60,
              (i) =>
                  '<p>段落编号$i：这是一段用于验证听书垂直居中聚焦的测试正文内容。</p>',
            ).join(),
          },
        });
      }
      return http.Response(jsonEncode({'code': 0, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));

    try {
      await tester.runAsync(ReaderContentCache.clear);
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [readerRouteObserver],
          theme: ThemeData(pageTransitionsTheme: AppMotion.noPageTransitions),
          home: const ReaderPage(
            bookId: 1338,
            bookTitle: 'fixture',
            chapterId: 317999,
            chapterTitle: 'TTS focus fixture',
            volumeId: 1,
            initialTtsSource: 'system',
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      final scrollable = find.byType(Scrollable).first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      final viewportRect = tester.getRect(find.byType(CustomScrollView).first);
      final viewportCenterY = viewportRect.center.dy;

      scrollState.position.jumpTo(1400);
      await tester.pumpAndSettle();

      await tester.tapAt(viewportRect.center);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('系统朗读'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const ValueKey('listening-source-system')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('listening-source-system')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('从当前位置朗读'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('从当前位置朗读'));
      await tester.pumpAndSettle();

      expect(spokenTexts, isNotEmpty);
      final firstSpokenText = spokenTexts.last;
      final firstMatch = RegExp(r'段落编号(\d+)：').firstMatch(firstSpokenText);
      expect(firstMatch, isNotNull);
      final firstBlockIndex = int.parse(firstMatch!.group(1)!);
      expect(firstBlockIndex, greaterThan(5));

      Finder readerBlockFinder(int index) => find.descendant(
            of: find.byType(CustomScrollView).first,
            matching:
                find.textContaining('段落编号$index：', findRichText: true),
          );

      final firstBlockFinder = readerBlockFinder(firstBlockIndex);
      expect(firstBlockFinder, findsOneWidget);
      final firstCenterY = tester.getCenter(firstBlockFinder).dy;
      expect(
        (firstCenterY - viewportCenterY).abs(),
        lessThan(35),
        reason:
            'Active TTS line (block=$firstBlockIndex, scroll=${scrollState.position.pixels}) should be vertically centered ($viewportCenterY), got $firstCenterY',
      );

      await tester.ensureVisible(find.byTooltip('下一段'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下一段'));
      await tester.pumpAndSettle();

      final secondBlockIndex = firstBlockIndex + 1;
      final secondBlockFinder = readerBlockFinder(secondBlockIndex);
      expect(secondBlockFinder, findsOneWidget);
      final secondCenterY = tester.getCenter(secondBlockFinder).dy;
      expect(
        (secondCenterY - viewportCenterY).abs(),
        lessThan(35),
        reason:
            'Next TTS line should stay vertically centered ($viewportCenterY), got $secondCenterY',
      );

      await tester.tap(find.byTooltip('收起面板'));
      await tester.pumpAndSettle();

      final tappedBlockIndex = secondBlockIndex + 3;
      final tappedBlockFinder = readerBlockFinder(tappedBlockIndex);
      expect(tappedBlockFinder, findsOneWidget);
      final beforeTapCenterY = tester.getCenter(tappedBlockFinder).dy;
      expect(
        beforeTapCenterY,
        greaterThan(viewportCenterY + 80),
        reason: 'Target line should initially sit well below viewport center',
      );

      final tapPoint = tester.getCenter(tappedBlockFinder);
      await tester.tapAt(tapPoint);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(tapPoint);
      await tester.pumpAndSettle();

      expect(spokenTexts.last, contains('段落编号$tappedBlockIndex：'));
      final afterTapCenterY = tester.getCenter(tappedBlockFinder).dy;
      expect(
        (afterTapCenterY - viewportCenterY).abs(),
        lessThan(35),
        reason:
            'Double-tapped TTS line should scroll to viewport center ($viewportCenterY), got $afterTapCenterY',
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(ReaderContentCache.clear);
      LKApi.client = LKClient.shared;
      LKStore.animationsEnabled.value = true;
      messenger.setMockMethodCallHandler(pathChannel, null);
      messenger.setMockMethodCallHandler(ReaderVolumeKeys.channel, null);
      messenger.setMockMessageHandler(wakeChannel, null);
      messenger.setMockMethodCallHandler(ttsChannel, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
      await tester.runAsync(() async {
        for (var attempt = 0;; attempt++) {
          try {
            if (await root!.exists()) await root!.delete(recursive: true);
            break;
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != 32 || attempt >= 5) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      });
    }
  });

  testWidgets(
      'manual scroll pauses TTS auto-follow and resumes via button or inactivity timeout',
      (tester) async {
    ReaderPage.ttsFollowAutoResumeDelay = const Duration(milliseconds: 800);
    addTearDown(
        () => ReaderPage.ttsFollowAutoResumeDelay = const Duration(seconds: 6));

    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const wakeChannel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    const ttsChannel = MethodChannel('moe.yutro.yomiru/tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final spokenTexts = <String>[];
    String? lastUtteranceId;

    Directory? root;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('yomiru_tts_pause_');
    });

    messenger.setMockMethodCallHandler(pathChannel, (_) async => root!.path);
    messenger.setMockMessageHandler(wakeChannel,
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        ReaderVolumeKeys.channel, (_) async => null);
    messenger.setMockMethodCallHandler(ttsChannel, (call) async {
      if (call.method == 'getEngines') {
        return [
          {'name': 'test.engine', 'label': '测试引擎', 'isSystem': true}
        ];
      }
      if (call.method == 'getVoices') {
        return [
          {'id': 'zh-CN-test', 'name': '测试中文', 'locale': 'zh-CN'}
        ];
      }
      if (call.method == 'setLanguage') return {'available': true};
      if (call.method == 'setVoice' || call.method == 'setSpeechRate') {
        return true;
      }
      if (call.method == 'speak') {
        final args = call.arguments as Map;
        spokenTexts.add(args['text'] as String);
        lastUtteranceId = args['utteranceId'] as String?;
        return {'accepted': true, 'utteranceId': lastUtteranceId};
      }
      return null;
    });

    SharedPreferences.setMockInitialValues({
      'r_paged': false,
      'r_vol_turn': false,
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    LKStore.animationsEnabled.value = false;
    LKClient.shared.session.clear();
    LKApi.client = LKClient.forTesting(httpClient: MockClient((request) async {
      final data = <String, dynamic>{};
      if (request.url.path.endsWith('/get-chapter-detail')) {
        data.addAll({
          'chapter_id': 318000,
          'volume_id': 1,
          'chapter_no': 1,
          'title': 'TTS pause fixture',
          'body_snapshot': {
            'body_html': List.generate(
              60,
              (i) =>
                  '<p>段落编号$i：这是一段用于验证听书滚动暂停跟随与恢复聚焦的测试正文内容。</p>',
            ).join(),
          },
        });
      }
      return http.Response(jsonEncode({'code': 0, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));

    try {
      await tester.runAsync(ReaderContentCache.clear);
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [readerRouteObserver],
          theme: ThemeData(pageTransitionsTheme: AppMotion.noPageTransitions),
          home: const ReaderPage(
            bookId: 1338,
            bookTitle: 'fixture',
            chapterId: 318000,
            chapterTitle: 'TTS pause fixture',
            volumeId: 1,
            initialTtsSource: 'system',
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      final scrollable = find.byType(Scrollable).first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      final viewportRect = tester.getRect(find.byType(CustomScrollView).first);
      final viewportCenterY = viewportRect.center.dy;

      scrollState.position.jumpTo(1400);
      await tester.pumpAndSettle();

      await tester.tapAt(viewportRect.center);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('系统朗读'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const ValueKey('listening-source-system')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('listening-source-system')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('从当前位置朗读'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('从当前位置朗读'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('收起面板'));
      await tester.pumpAndSettle();

      final firstMatch = RegExp(r'段落编号(\d+)：').firstMatch(spokenTexts.last);
      expect(firstMatch, isNotNull);
      final firstBlockIndex = int.parse(firstMatch!.group(1)!);
      expect(
          find.byKey(const ValueKey('reader-tts-resume-follow')), findsNothing);

      final beforeDragPixels = scrollState.position.pixels;
      await tester.drag(find.byType(CustomScrollView).first, const Offset(0, 320));
      await tester.pumpAndSettle();
      final afterDragPixels = scrollState.position.pixels;
      expect(afterDragPixels, lessThan(beforeDragPixels - 150));

      final pillFinder = find.byKey(const ValueKey('reader-tts-resume-follow'));
      expect(pillFinder, findsOneWidget);
      expect(find.text('回到朗读位置'), findsOneWidget);

      final finishedUtteranceId = lastUtteranceId!;
      await tester.runAsync(() async {
        await messenger.handlePlatformMessage(
          ttsChannel.name,
          ttsChannel.codec.encodeMethodCall(
            MethodCall('onComplete', {'utteranceId': finishedUtteranceId}),
          ),
          (_) {},
        );
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(spokenTexts.last, contains('段落编号${firstBlockIndex + 1}：'));
      expect(
        (scrollState.position.pixels - afterDragPixels).abs(),
        lessThan(5),
        reason: 'Segment progression must not yank scroll while follow is paused',
      );

      await tester.tap(pillFinder);
      await tester.pumpAndSettle();

      Finder readerBlockFinder(int index) => find.descendant(
            of: find.byType(CustomScrollView).first,
            matching: find.textContaining('段落编号$index：', findRichText: true),
          );
      final resumedBlockFinder = readerBlockFinder(firstBlockIndex + 1);
      expect(resumedBlockFinder, findsOneWidget);
      expect(
        (tester.getCenter(resumedBlockFinder).dy - viewportCenterY).abs(),
        lessThan(35),
      );
      expect(pillFinder, findsNothing);

      await tester.drag(find.byType(CustomScrollView).first, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(pillFinder, findsOneWidget);
      expect(scrollState.position.pixels, lessThan(beforeDragPixels - 150));

      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      expect(pillFinder, findsNothing);
      expect(
        (tester.getCenter(resumedBlockFinder).dy - viewportCenterY).abs(),
        lessThan(35),
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(ReaderContentCache.clear);
      LKApi.client = LKClient.shared;
      LKStore.animationsEnabled.value = true;
      messenger.setMockMethodCallHandler(pathChannel, null);
      messenger.setMockMethodCallHandler(ReaderVolumeKeys.channel, null);
      messenger.setMockMessageHandler(wakeChannel, null);
      messenger.setMockMethodCallHandler(ttsChannel, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
      await tester.runAsync(() async {
        for (var attempt = 0;; attempt++) {
          try {
            if (await root!.exists()) await root!.delete(recursive: true);
            break;
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != 32 || attempt >= 5) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      });
    }
  });

  testWidgets(
      'autoStartTts ignores stale resume and keeps playing when background cache refresh has same speakable text',
      (tester) async {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const wakeChannel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    const ttsChannel = MethodChannel('moe.yutro.yomiru/tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final ttsMethods = <String>[];
    final spokenTexts = <String>[];
    String? lastUtteranceId;
    final networkRelease = Completer<void>();

    Directory? root;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('yomiru_auto_tts_same_');
    });

    messenger.setMockMethodCallHandler(pathChannel, (_) async => root!.path);
    messenger.setMockMessageHandler(wakeChannel,
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        ReaderVolumeKeys.channel, (_) async => null);
    messenger.setMockMethodCallHandler(ttsChannel, (call) async {
      ttsMethods.add(call.method);
      if (call.method == 'getEngines') {
        return [
          {'name': 'test.engine', 'label': '测试引擎', 'isSystem': true}
        ];
      }
      if (call.method == 'getVoices') {
        return [
          {'id': 'zh-CN-test', 'name': '测试中文', 'locale': 'zh-CN'}
        ];
      }
      if (call.method == 'setLanguage') return {'available': true};
      if (call.method == 'setVoice' || call.method == 'setSpeechRate') {
        return true;
      }
      if (call.method == 'speak') {
        final args = call.arguments as Map;
        spokenTexts.add(args['text'] as String);
        lastUtteranceId = args['utteranceId'] as String?;
        return {'accepted': true, 'utteranceId': lastUtteranceId};
      }
      return null;
    });

    SharedPreferences.setMockInitialValues({
      'r_paged': false,
      'r_vol_turn': false,
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    LKStore.animationsEnabled.value = false;
    LKClient.shared.session.clear();
    LKApi.client = LKClient.forTesting(httpClient: MockClient((request) async {
      final data = <String, dynamic>{};
      if (request.url.path.endsWith('/get-chapter-detail')) {
        await networkRelease.future;
        data.addAll({
          'chapter_id': 318001,
          'volume_id': 1,
          'chapter_no': 2,
          'title': 'Next chapter fixture',
          'body_snapshot': {
            'body_html':
                '<p data-v="2">第0段：自动下一章开篇句。</p><p>第1段：自动下一章第二句。</p>',
          },
        });
      }
      return http.Response(jsonEncode({'code': 0, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));

    try {
      await tester.runAsync(() async {
        await ReaderContentCache.clear();
        await ReaderContentCache.write(
          1338,
          LKChapterDetail(
            chapterId: 318001,
            chapterNo: 2,
            volumeId: 1,
            title: 'Next chapter fixture',
            bodyHtml:
                '<p data-v="1">第0段：自动下一章开篇句。</p><p>第1段：自动下一章第二句。</p>',
          ),
          ownerUid: 0,
        );
        await ReaderTtsResumeStore.save(
          accountId: 'guest',
          bookId: 1338,
          chapterId: 318001,
          position: const ReadingPosition.text(blockIndex: 1, offset: 0),
        );
        await ReaderPrefs.setReadPosFrac(318001, 0.99);
        await ReaderPrefs.setPosition(
          318001,
          const ReadingPosition.text(blockIndex: 1, offset: 0),
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [readerRouteObserver],
          theme: ThemeData(pageTransitionsTheme: AppMotion.noPageTransitions),
          home: const ReaderPage(
            bookId: 1338,
            bookTitle: 'fixture',
            chapterId: 318001,
            chapterTitle: 'Next chapter fixture',
            volumeId: 1,
            autoStartTts: true,
            initialTtsSource: 'system',
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      expect(spokenTexts, ['第0段：自动下一章开篇句。']);
      final speakCallIdx = ttsMethods.lastIndexOf('speak');
      expect(speakCallIdx, greaterThanOrEqualTo(0));

      networkRelease.complete();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      expect(ttsMethods.sublist(speakCallIdx + 1), isNot(contains('stop')));

      final firstUtteranceId = lastUtteranceId!;
      await tester.runAsync(() async {
        await messenger.handlePlatformMessage(
          ttsChannel.name,
          ttsChannel.codec.encodeMethodCall(
            MethodCall('onComplete', {'utteranceId': firstUtteranceId}),
          ),
          (_) {},
        );
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(spokenTexts, ['第0段：自动下一章开篇句。', '第1段：自动下一章第二句。']);
      expect(tester.takeException(), isNull);
    } finally {
      if (!networkRelease.isCompleted) networkRelease.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(ReaderContentCache.clear);
      LKApi.client = LKClient.shared;
      LKStore.animationsEnabled.value = true;
      messenger.setMockMethodCallHandler(pathChannel, null);
      messenger.setMockMethodCallHandler(ReaderVolumeKeys.channel, null);
      messenger.setMockMessageHandler(wakeChannel, null);
      messenger.setMockMethodCallHandler(ttsChannel, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
      await tester.runAsync(() async {
        for (var attempt = 0;; attempt++) {
          try {
            if (await root!.exists()) await root!.delete(recursive: true);
            break;
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != 32 || attempt >= 5) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      });
    }
  });

  testWidgets(
      'autoStartTts restarts cleanly when background cache refresh changes speakable text',
      (tester) async {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const wakeChannel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    const ttsChannel = MethodChannel('moe.yutro.yomiru/tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final spokenTexts = <String>[];
    final networkRelease = Completer<void>();

    Directory? root;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('yomiru_auto_tts_diff_');
    });

    messenger.setMockMethodCallHandler(pathChannel, (_) async => root!.path);
    messenger.setMockMessageHandler(wakeChannel,
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        ReaderVolumeKeys.channel, (_) async => null);
    messenger.setMockMethodCallHandler(ttsChannel, (call) async {
      if (call.method == 'getEngines') {
        return [
          {'name': 'test.engine', 'label': '测试引擎', 'isSystem': true}
        ];
      }
      if (call.method == 'getVoices') {
        return [
          {'id': 'zh-CN-test', 'name': '测试中文', 'locale': 'zh-CN'}
        ];
      }
      if (call.method == 'setLanguage') return {'available': true};
      if (call.method == 'setVoice' || call.method == 'setSpeechRate') {
        return true;
      }
      if (call.method == 'speak') {
        final args = call.arguments as Map;
        spokenTexts.add(args['text'] as String);
        return {'accepted': true, 'utteranceId': args['utteranceId']};
      }
      return null;
    });

    SharedPreferences.setMockInitialValues({
      'r_paged': false,
      'r_vol_turn': false,
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    LKStore.animationsEnabled.value = false;
    LKClient.shared.session.clear();
    LKApi.client = LKClient.forTesting(httpClient: MockClient((request) async {
      final data = <String, dynamic>{};
      if (request.url.path.endsWith('/get-chapter-detail')) {
        await networkRelease.future;
        data.addAll({
          'chapter_id': 318002,
          'volume_id': 1,
          'chapter_no': 2,
          'title': 'Updated chapter fixture',
          'body_snapshot': {
            'body_html': '<p>新版第一段内容。</p><p>新版第二段内容。</p>',
          },
        });
      }
      return http.Response(jsonEncode({'code': 0, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));

    try {
      await tester.runAsync(() async {
        await ReaderContentCache.clear();
        await ReaderContentCache.write(
          1338,
          LKChapterDetail(
            chapterId: 318002,
            chapterNo: 2,
            volumeId: 1,
            title: 'Updated chapter fixture',
            bodyHtml: '<p>旧版第一段内容。</p><p>旧版第二段内容。</p>',
          ),
          ownerUid: 0,
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [readerRouteObserver],
          theme: ThemeData(pageTransitionsTheme: AppMotion.noPageTransitions),
          home: const ReaderPage(
            bookId: 1338,
            bookTitle: 'fixture',
            chapterId: 318002,
            chapterTitle: 'Updated chapter fixture',
            volumeId: 1,
            autoStartTts: true,
            initialTtsSource: 'system',
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      expect(spokenTexts, ['旧版第一段内容。']);

      networkRelease.complete();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      expect(spokenTexts, ['旧版第一段内容。', '新版第一段内容。']);
      expect(tester.takeException(), isNull);
    } finally {
      if (!networkRelease.isCompleted) networkRelease.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(ReaderContentCache.clear);
      LKApi.client = LKClient.shared;
      LKStore.animationsEnabled.value = true;
      messenger.setMockMethodCallHandler(pathChannel, null);
      messenger.setMockMethodCallHandler(ReaderVolumeKeys.channel, null);
      messenger.setMockMessageHandler(wakeChannel, null);
      messenger.setMockMethodCallHandler(ttsChannel, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
      await tester.runAsync(() async {
        for (var attempt = 0;; attempt++) {
          try {
            if (await root!.exists()) await root!.delete(recursive: true);
            break;
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != 32 || attempt >= 5) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      });
    }
  });
}
