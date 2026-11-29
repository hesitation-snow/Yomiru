import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yomiru/api/lk_api.dart';
import 'package:yomiru/api/lk_client.dart';
import 'package:yomiru/api/models.dart';
import 'package:yomiru/api/reader_cache.dart';
import 'package:yomiru/api/store.dart';
import 'package:yomiru/pages/brave_quiz_page.dart';
import 'package:yomiru/pages/comments_page.dart';
import 'package:yomiru/pages/epub_maker_page.dart';
import 'package:yomiru/pages/follow_list_page.dart';
import 'package:yomiru/pages/login_page.dart';
import 'package:yomiru/pages/medal_center_page.dart';
import 'package:yomiru/pages/reader_page.dart';
import 'package:yomiru/pages/user_profile_page.dart';
import 'package:yomiru/reader/reader_speech_session.dart';
import 'package:yomiru/services/reader_volume_keys.dart';
import 'package:yomiru/services/app_motion.dart';
import 'package:yomiru/services/epub/epub_download_service.dart';
import 'package:yomiru/services/epub/epub_models.dart';
import 'package:yomiru/services/reader_audio_handler.dart';
import 'package:yomiru/services/reader_tts_preferences.dart';

import 'reader_audio_handler_test.dart' show FakeReaderAudioPlayer;

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.rootPath);
  final String rootPath;

  @override
  Future<String?> getTemporaryPath() async =>
      '$rootPath${Platform.pathSeparator}tmp';

  @override
  Future<String?> getApplicationSupportPath() async =>
      '$rootPath${Platform.pathSeparator}support';

  @override
  Future<String?> getApplicationDocumentsPath() async =>
      '$rootPath${Platform.pathSeparator}docs';
}

http.Response _okJson(Map<String, dynamic> data) => http.Response(
      jsonEncode({'code': 0, 'data': data}),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void _setSession({
  required int uid,
  required String securityKey,
  String nickname = 'tester',
}) {
  LKClient.shared.session
    ..uid = uid
    ..securityKey = securityKey
    ..nickname = nickname;
  LKApi.client.session
    ..uid = uid
    ..securityKey = securityKey
    ..nickname = nickname;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final originalPathProvider = PathProviderPlatform.instance;
  late Directory testSandboxDir;
  String? storedSecureKey;
  var failNextSecureWrite = false;

  setUpAll(() {
    testSandboxDir = Directory.systemTemp.createTempSync('pre_release_test_');
    PathProviderPlatform.instance = _FakePathProvider(testSandboxDir.path);
  });

  tearDownAll(() {
    PathProviderPlatform.instance = originalPathProvider;
    if (testSandboxDir.existsSync()) {
      testSandboxDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LKApi.client = LKClient.shared;
    LKClient.shared.session.clear();
    LKClient.followChanged.value = null;
    EpubDownloadService.shared.currentTask.value = null;
    storedSecureKey = null;
    failNextSecureWrite = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
      switch (call.method) {
        case 'read':
          return storedSecureKey;
        case 'write':
          if (failNextSecureWrite) {
            throw PlatformException(code: 'IO_ERR', message: 'disk full');
          }
          storedSecureKey = (call.arguments as Map)['value'] as String?;
          return null;
        case 'delete':
          storedSecureKey = null;
          return null;
      }
      return null;
    });
  });

  tearDown(() {
    LKApi.client = LKClient.shared;
    LKClient.shared.session.clear();
    LKClient.followChanged.value = null;
    EpubDownloadService.shared.currentTask.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  test(
      'LKApi.toggleFollow sends target uid (not viewer uid), invalidates target cache, and notifies targetUid',
      () async {
    final followBodies = <Map<String, dynamic>>[];
    var homeFetches = 0;

    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.endsWith('/api/bff/public-user-home-v1')) {
          homeFetches++;
          return _okJson({
            'profile': {'uid': 999, 'nickname': 'TargetUser'},
            'publications': [],
          });
        }
        if (request.url.path.endsWith('/api/bff/toggle-user-follow-v1')) {
          followBodies.add(body);
          return _okJson({});
        }
        return _okJson({});
      }),
    );
    _setSession(uid: 7, securityKey: 'sec-7');

    await LKApi.publicUserHome(999, 1);
    expect(homeFetches, 1);

    await LKApi.toggleFollow(999, true);
    expect(followBodies.single['uid'], 999);
    expect(followBodies.single['act'], 'follow');
    expect(LKClient.followChanged.value,
        (viewerUid: 7, targetUid: 999, followed: true));

    await LKApi.publicUserHome(999, 1);
    expect(homeFetches, 2);
  });

  testWidgets(
      'BraveQuizPage keeps passing result visible and bumps profileRefreshRev without bumping sessionRev',
      (tester) async {
    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/api/question/is-answered')) {
          return _okJson({'answered': false, 'available': true});
        }
        if (request.url.path.endsWith('/api/question/get-questions')) {
          return _okJson({
            'passing_score': 60,
            'questions': [
              {
                'question_id': 1,
                'title': '测试题目',
                'options': [
                  {'key': 'A', 'text': '选项 A'},
                  {'key': 'B', 'text': '选项 B'},
                ],
              },
            ],
          });
        }
        if (request.url.path.endsWith('/api/question/get-score')) {
          return _okJson({'score': 85, 'passed': true, 'correct_count': 1});
        }
        return _okJson({});
      }),
    );
    _setSession(uid: 7, securityKey: 'sec-7');

    final sessionRevBefore = LKClient.sessionRev.value;
    final profileRevBefore = LKClient.profileRefreshRev.value;

    await tester.pumpWidget(const MaterialApp(home: BraveQuizPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('选项 A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认交卷'));
    await tester.pumpAndSettle();

    expect(find.text('恭喜通过勇者考试'), findsOneWidget);
    expect(find.text('85 / 100'), findsOneWidget);
    expect(LKClient.sessionRev.value, sessionRevBefore);
    expect(LKClient.profileRefreshRev.value, profileRevBefore + 1);
  });

  testWidgets(
      'LoginPage saves store & clears caches before firing sessionRev and rolls back session on store save error',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'lk_response_cache_v1_stale_feed': jsonEncode({
        'saved_at': 1,
        'data': {'stale': true},
      }),
    });
    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/api/bff/auth-password-login-v1')) {
          LKClient.shared.session
            ..uid = 88
            ..securityKey = 'new-key'
            ..nickname = 'NewUser';
          return _okJson({
            'auth': {'security_key': 'new-key', 'uid': 88},
            'user': {'nickname': 'NewUser', 'avatar': ''},
          });
        }
        return _okJson({});
      }),
    );
    LKClient.shared.session
      ..uid = 5
      ..securityKey = 'old-key'
      ..nickname = 'OldUser';
    LKApi.client.session
      ..uid = 5
      ..securityKey = 'old-key'
      ..nickname = 'OldUser';

    int? observedUidAtSessionRev;
    String? observedStaleCacheAtSessionRev;
    final epochBefore = LKStore.contentCacheEpoch;
    var checkPrefsDone = false;
    void onSessionRev() {
      observedUidAtSessionRev = LKApi.client.session.uid;
      unawaited(SharedPreferences.getInstance().then((p) {
        observedStaleCacheAtSessionRev =
            p.getString('lk_response_cache_v1_stale_feed');
        checkPrefsDone = true;
      }));
    }

    LKClient.sessionRev.addListener(onSessionRev);
    addTearDown(() => LKClient.sessionRev.removeListener(onSessionRev));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push<bool>(
                context,
                MaterialPageRoute(builder: (_) => const LoginPage()),
              ),
              child: const Text('去登录页'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('去登录页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'user@example.com');
    await tester.enterText(find.byType(TextField).last, 'secret');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    for (var i = 0; i < 30 && !checkPrefsDone; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(checkPrefsDone, isTrue);
    expect(observedUidAtSessionRev, 88);
    expect(LKStore.contentCacheEpoch, greaterThan(epochBefore));
    expect(observedStaleCacheAtSessionRev, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('lk_response_cache_v1_stale_feed'), isFalse);

    LKClient.sessionRev.removeListener(onSessionRev);
    failNextSecureWrite = true;
    LKApi.client.session
      ..uid = 5
      ..securityKey = 'old-key'
      ..nickname = 'OldUser'
      ..avatar = 'old.png';
    final revBeforeFail = LKClient.sessionRev.value;

    await tester.tap(find.text('去登录页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'user@example.com');
    await tester.enterText(find.byType(TextField).last, 'secret');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    for (var i = 0;
        i < 30 &&
            find
                .text('登录成功但本地保存失败，请检查设备存储后重试')
                .evaluate()
                .isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pump();

    expect(LKApi.client.session.uid, 5);
    expect(LKApi.client.session.securityKey, 'old-key');
    expect(LKApi.client.session.nickname, 'OldUser');
    expect(LKClient.sessionRev.value, revBeforeFail);
    expect(find.text('登录成功但本地保存失败，请检查设备存储后重试'), findsOneWidget);
    await tester.runAsync(ReaderContentCache.clear);
  });

  testWidgets(
      'MedalCenterPage does not overwrite fast empty network result with stale disk cache or stick _refreshing',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'my_medals_cache_7': jsonEncode([
        {'medal_id': 1, 'name': '旧磁盘勋章', 'image': '', 'equipped': true},
      ]),
    });
    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/api/bff/my-medals-v1')) {
          return _okJson({'list': []});
        }
        return _okJson({});
      }),
    );
    _setSession(uid: 7, securityKey: 'sec-7');

    await tester.pumpWidget(const MaterialApp(home: MedalCenterPage()));
    await tester.pumpAndSettle();

    expect(find.text('旧磁盘勋章'), findsNothing);
    expect(find.byType(MotionLinearProgressIndicator), findsNothing);
  });

  testWidgets(
      'EpubMakerPage failed view retry catches activeRun StateError instead of crashing',
      (tester) async {
    final activeHold = Completer<http.Response>();
    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((_) => activeHold.future),
    );
    _setSession(uid: 7, securityKey: 'sec-7');
    addTearDown(() {
      if (!activeHold.isCompleted) {
        activeHold.complete(http.Response('{"code":500}', 500));
      }
    });

    final book = LKBook(bookId: 99, title: '测试轻小说', authorName: '作者');
    final activeFuture = EpubDownloadService.shared
        .startTask(
          book: book,
          selectedVolumes: [LKVolume(volumeId: 1, title: '第一卷')],
          options: const EpubExportOptions(),
        )
        .catchError((_) {});
    await tester.pump();
    EpubDownloadService.shared.currentTask.value = EpubDownloadTask(
      ownerUid: 7,
      bookId: 99,
      bookTitle: '测试轻小说',
      authorName: '作者',
      coverUrl: '',
      selectedVolumes: [LKVolume(volumeId: 1, title: '第一卷')],
      options: const EpubExportOptions(),
      phase: EpubTaskPhase.failed,
      statusMessage: '账号状态变化，任务已取消',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: EpubMakerPage(
          book: book,
          initialVolumes: [LKVolume(volumeId: 1, title: '第一卷')],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    activeHold.complete(http.Response('{"code":500}', 500));
    await activeFuture;
  });

  testWidgets(
      'FollowListPage clears stale false overrides after successful explicit refresh',
      (tester) async {
    var followingCalls = 0;
    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path.contains('user-following-v1')) {
          followingCalls++;
          return _okJson({
            'list': [
              {'uid': 201, 'nickname': '老友甲', 'followed': true},
            ],
            'total': 1,
            'page': 1,
            'has_more': false,
          });
        }
        if (path.contains('user-followers-v1')) {
          return _okJson({'list': [], 'total': 0, 'page': 1, 'has_more': false});
        }
        if (path.contains('toggle-user-follow-v1')) {
          return _okJson({});
        }
        return _okJson({});
      }),
    );
    _setSession(uid: 7, securityKey: 'sec-7');

    await tester.pumpWidget(const MaterialApp(home: FollowListPage()));
    await tester.pumpAndSettle();

    expect(find.text('老友甲'), findsOneWidget);
    await tester.tap(find.text('已关注'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('老友甲'), findsNothing);

    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(followingCalls, 2);
    expect(find.text('老友甲'), findsOneWidget);
  });

  test('iOS AppDelegate, Podfile, and Android Gradle release hygiene checks', () {
    final appDelegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(appDelegate, contains('FlutterImplicitEngineDelegate'));
    expect(appDelegate, contains('didInitializeImplicitFlutterEngine'));
    expect(appDelegate, contains('.cachesDirectory'));
    expect(appDelegate, contains('temporaryDirectory'));
    final cancelStart = appDelegate.indexOf('func cancel()');
    expect(cancelStart, greaterThan(0));
    final cancelSnippet = appDelegate.substring(cancelStart, cancelStart + 220);
    expect(cancelSnippet, isNot(contains('[weak self]')));
    expect(appDelegate, contains('configureAudioSessionForLiveSpeech()'));
    expect(appDelegate, contains('canonicalFileURL'));
    expect(appDelegate, contains('normalizedPathForComparison'));
    expect(appDelegate, contains('/private/var/'));
    expect(appDelegate, contains('/private/tmp/'));
    final liveSessionStart =
        appDelegate.indexOf('func configureAudioSessionForLiveSpeech()');
    expect(liveSessionStart, greaterThan(0));
    final liveSessionSnippet =
        appDelegate.substring(liveSessionStart, liveSessionStart + 260);
    expect(liveSessionSnippet, contains('options: []'));
    expect(liveSessionSnippet, isNot(contains('.duckOthers')));
    expect(appDelegate, contains('runOnMain'));

    final podfile = File('ios/Podfile').readAsStringSync();
    expect(podfile, contains("platform :ios, '15.0'"));
    expect(podfile, contains("IPHONEOS_DEPLOYMENT_TARGET"));
    expect(podfile, contains("ENABLE_BITCODE"));
    expect(podfile, contains("-fembed-bitcode"));
    expect(podfile, contains("aggregate_targets"));

    expect(appDelegate, contains('copyPCMBuffer'));
    expect(appDelegate, contains('frameLength <= 1'));
    expect(appDelegate, contains('fileSynthesisQueue'));
    expect(appDelegate, contains('copyMemory(from:'));

    final infoPlist = File('ios/Runner/Info.plist').readAsStringSync();
    final ipadOrientationsStart =
        infoPlist.indexOf('UISupportedInterfaceOrientations~ipad');
    expect(ipadOrientationsStart, greaterThan(0));
    final ipadOrientationsSnippet = infoPlist.substring(ipadOrientationsStart);
    expect(ipadOrientationsSnippet,
        contains('UIInterfaceOrientationPortraitUpsideDown'));

    final dataRules =
        File('android/app/src/main/res/xml/data_extraction_rules.xml')
            .readAsStringSync();
    expect(dataRules, contains('FlutterSecureStorage.xml'));
    expect(dataRules, contains('FlutterSecureKeyStorage.xml'));

    final lkApiSource = File('lib/api/lk_api.dart').readAsStringSync();
    final bookCommentStart = lkApiSource.indexOf('static Future<LKCommentPage> bookCommentPage');
    final volumeCommentEnd = lkApiSource.indexOf('static Future<List<LKComment>> volumeComments');
    expect(bookCommentStart, greaterThan(0));
    expect(volumeCommentEnd, greaterThan(bookCommentStart));
    final commentPageSection =
        lkApiSource.substring(bookCommentStart, volumeCommentEnd);
    expect('client.authed('.allMatches(commentPageSection).length, 2);

    final gradle = File('android/gradle.properties').readAsStringSync();
    expect(gradle, isNot(contains('kotlin.incremental=false')));
    expect(gradle, isNot(contains('org.gradle.workers.max=2')));
  });

  test('EpubDownloadService.sanitizeExportFileName enforces UTF-8 byte cap and strips control chars', () {
    final longTitle = '${'轻小说测试标题' * 18}\x00\x1f:/\\*?"<>|';
    final fileName = EpubDownloadService.sanitizeExportFileName(
      title: longTitle,
      exportIncomplete: true,
      exportAsTxt: false,
    );
    expect(utf8.encode(fileName).length, lessThanOrEqualTo(240));
    expect(fileName, endsWith('_不完整版.epub'));
    expect(fileName.contains(RegExp(r'[\x00-\x1f\\/:*?"<>|]')), isFalse);
  });

  test('SpeechAudioCache sizeBytes, clearAccountDir, and clearAll manage temp files cleanly', () async {
    const config = SpeechSynthesisConfig(
      source: 'system',
      voice: 'default',
      language: 'zh-CN',
      rate: 1.0,
    );
    final cache = SpeechAudioCache();
    await cache.put('uid:101', '第一句', config, (path) async {
      final f = File(path);
      await f.writeAsBytes(List<int>.filled(512, 7));
      return f;
    });
    await cache.put('uid:202', '第二句', config, (path) async {
      final f = File(path);
      await f.writeAsBytes(List<int>.filled(256, 9));
      return f;
    });

    final totalBefore = await SpeechAudioCache.sizeBytes();
    expect(totalBefore, 768);

    await SpeechAudioCache.clearAccountDir('uid:101');
    expect(await SpeechAudioCache.sizeBytes(), 256);

    await SpeechAudioCache.clearAll();
    expect(await SpeechAudioCache.sizeBytes(), 0);
  });

  testWidgets(
      'UserProfilePage pull-to-refresh resets stuck publication loading state',
      (tester) async {
    final loadMoreHold = Completer<http.Response>();
    var refreshCount = 0;
    var page1Calls = 0;

    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/api/bff/public-user-home-v1')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final page = (body['page'] as num?)?.toInt() ?? 1;
          if (page == 2) {
            return loadMoreHold.future;
          }
          page1Calls++;
          return _okJson({
            'profile': {
              'uid': 55,
              'nickname': 'ProfileTester',
              'public_bookshelf': false,
              'followed': false,
              'followers_count': 1,
            },
            'articles': [
              {'book_id': 1, 'title': '作品一', 'author_name': '作者'}
            ],
            'article_page': {
              'page': 1,
              'page_size': 20,
              'total': 30,
              'has_more': true,
            },
          });
        }
        if (path.endsWith('/api/bff/public-user-dynamic-v1')) {
          return _okJson({'list': [], 'cursor': '', 'has_more': false});
        }
        return _okJson({});
      }),
    );

    await tester.pumpWidget(const MaterialApp(home: UserProfilePage(uid: 55)));
    await tester.pumpAndSettle();

    await tester.tap(find.text('公开发布'));
    await tester.pumpAndSettle();
    expect(find.text('作品一'), findsOneWidget);
    expect(find.text('正在加载…'), findsOneWidget);

    refreshCount = page1Calls;
    await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(page1Calls, greaterThan(refreshCount));
    expect(find.text('作品一'), findsOneWidget);

    loadMoreHold.complete(_okJson({
      'profile': {'uid': 55, 'nickname': 'ProfileTester'},
      'publications': [],
      'page': 2,
      'page_size': 20,
      'total': 30,
      'has_more': false,
    }));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'CommentsPage does not fire concurrent load-more while pull-to-refresh is active',
      (tester) async {
    final refreshHold = Completer<http.Response>();
    var page1Calls = 0;
    var page2Calls = 0;

    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/api/new-content-read/get-book-comments')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final page = (body['page'] as num?)?.toInt() ?? 1;
          if (page == 1) {
            page1Calls++;
            if (page1Calls == 1) {
              return _okJson({
                'list': List.generate(
                  15,
                  (i) => {
                    'comment_id': i + 1,
                    'content': '第${i + 1}条测试评论内容用于测试分页状态',
                    'user_info': {'uid': 10 + i, 'nickname': 'User$i'},
                    'created_at': '2026-01-01 00:00:00',
                    'replies': [],
                  },
                ),
                'page': 1,
                'pageSize': 20,
                'total': 40,
                'has_more': true,
              });
            }
            return refreshHold.future;
          }
          page2Calls++;
          return _okJson({
            'list': [],
            'page': 2,
            'pageSize': 20,
            'total': 40,
            'has_more': false,
          });
        }
        return _okJson({});
      }),
    );

    await tester.pumpWidget(
      const MaterialApp(home: CommentsPage(bookId: 99, bookTitle: '评论测试书')),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, 320));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(page1Calls, 2);

    await tester.drag(find.byType(ListView), const Offset(0, -1500));
    await tester.pump();
    expect(page2Calls, 0);

    refreshHold.complete(_okJson({
      'list': [
        {
          'comment_id': 999,
          'content': '刷新后第一条',
          'user_info': {'uid': 99, 'nickname': 'FreshUser'},
          'created_at': '2026-01-02 00:00:00',
          'replies': [],
        }
      ],
      'page': 1,
      'pageSize': 20,
      'total': 1,
      'has_more': false,
    }));
    await tester.pumpAndSettle();
    expect(find.text('刷新后第一条'), findsOneWidget);
  });

  testWidgets(
      'ReaderPage replays from start at end-of-chapter, keeps online TTS source across chapters, and prompts on empty language filter',
      (tester) async {
    const ttsChannel = MethodChannel('moe.yutro.yomiru/tts');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const wakeChannel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final synthTexts = <String>[];

    messenger.setMockMethodCallHandler(
        pathChannel, (_) async => '${testSandboxDir.path}${Platform.pathSeparator}tmp');
    messenger.setMockMethodCallHandler(ttsChannel, (call) async {
      switch (call.method) {
        case 'requestNotificationPermission':
          return true;
        case 'getEngines':
          return [
            {'name': 'default', 'label': '默认引擎', 'isSystem': true}
          ];
        case 'getVoices':
          return [
            {
              'id': 'zh-CN-voice',
              'voiceId': 'zh-CN-voice',
              'name': 'Chinese Voice',
              'locale': 'zh-CN',
              'engine': 'default',
              'networkRequired': false,
            }
          ];
        case 'synthesizeToFile':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final filePath = args['filePath'] as String;
          synthTexts.add(args['text'] as String);
          final f = File(filePath);
          await f.parent.create(recursive: true);
          await f.writeAsBytes(List<int>.filled(64, 1));
          return {'completed': true, 'path': filePath};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
        ReaderVolumeKeys.channel, (_) async => null);
    messenger.setMockMessageHandler(wakeChannel,
        (_) async => const StandardMessageCodec().encodeMessage([null]));

    final player = FakeReaderAudioPlayer();
    final handler = ReaderAudioHandler(
      player: player,
      configureAudioSession: false,
      temporaryDirectory: () async =>
          Directory('${testSandboxDir.path}${Platform.pathSeparator}tmp'),
    );
    activeReaderAudioHandler = handler;

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    LKStore.animationsEnabled.value = false;
    LKApi.client = LKClient.forTesting(
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/get-chapter-detail')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final cid = (body['chapter_id'] as num?)?.toInt() ?? 101;
          final bodyHtml = List.generate(
            40,
            (i) => '<p>第${i + 1}段：轻小说正文朗读测试内容，章节编号$cid。</p>',
          ).join();
          return _okJson({
            'chapter_id': cid,
            'volume_id': 1,
            'chapter_no': cid == 101 ? 1 : 2,
            'title': cid == 101 ? '第一章' : '第二章',
            'navigation': {
              if (cid == 101)
                'next_chapter': {
                  'chapter_id': 102,
                  'title': '第二章',
                  'volume_id': 1,
                },
            },
            'body_snapshot': {'body_html': bodyHtml},
          });
        }
        return _okJson({});
      }),
    );

    try {
      await ReaderTtsPreferences.save(
        const ReaderTtsPreferences(sourceMode: 'system'),
        accountKey: 'guest',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(pageTransitionsTheme: AppMotion.noPageTransitions),
          home: const ReaderPage(
            bookId: 777,
            bookTitle: '朗读测试书籍',
            chapterId: 101,
            chapterTitle: '第一章',
            volumeId: 1,
            initialTtsSource: 'system',
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }

      final scrollable =
          tester.widget<CustomScrollView>(find.byType(CustomScrollView).first);
      final sc = scrollable.controller!;
      sc.jumpTo(sc.position.maxScrollExtent);
      await tester.pump();

      await tester.tapAt(const Offset(200, 350));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('系统朗读'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      final playFinder = find.byTooltip('从当前位置朗读');
      expect(playFinder, findsOneWidget);
      await tester.tap(playFinder);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
      }

      expect(find.text('本章没有可朗读内容'), findsNothing);
      expect(synthTexts, isNotEmpty);
      expect(synthTexts.first, contains('第1段'));

      await tester.tap(find.byTooltip('停止朗读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.ensureVisible(find.text('朗读语言'));
      await tester.pump();
      await tester.tap(find.text('朗读语言'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('仅日文'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('从当前位置朗读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('当前语言筛选下没有可朗读内容'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('listening-source-online')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('listening-source-online')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byTooltip('收起面板'));
      await tester.pumpAndSettle();
      ScaffoldMessenger.of(tester.element(find.byType(ReaderPage)))
          .removeCurrentSnackBar();
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一章').first);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      final nextReader =
          tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(nextReader.chapterId, 102);
      expect(nextReader.initialTtsSource, 'online');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      activeReaderAudioHandler = null;
      unawaited(handler.dispose());
      await tester.pump();
      await tester.runAsync(ReaderContentCache.clear);
      LKStore.animationsEnabled.value = true;
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(pathChannel, null);
      messenger.setMockMethodCallHandler(ttsChannel, null);
      messenger.setMockMethodCallHandler(ReaderVolumeKeys.channel, null);
      messenger.setMockMessageHandler(wakeChannel, null);
    }
  });
}
