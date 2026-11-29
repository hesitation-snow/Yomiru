import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'lk_client.dart';
import 'models.dart';
import 'medal_catalog.dart';
import 'pagination.dart';
import 'reading_session.dart';
import 'store.dart';

class LKApi {
  static LKClient client = LKClient.shared;
  static final Map<String, Future<LKChapterDetail>> _chapterDetailInFlight = {};
  static List<LKTopicTag> _cachedTopicTags = const [];

  static List<LKTopicTag> get cachedTopicTags =>
      List.unmodifiable(_cachedTopicTags);

  static void clearTopicTagsCache() {
    _cachedTopicTags = const [];
  }

  static Future<void> _invalidateOwnPublicProfile({int? uid}) async {
    final targetUid = uid ?? client.session.uid;
    if (targetUid <= 0) return;
    await client.invalidateCachePrefix('public_user_$targetUid-$targetUid-');
  }

  static Future<void> _invalidateVisibleDynamicCaches({int? uid}) async {
    final targetUid = uid ?? client.session.uid;
    if (targetUid <= 0) return;
    await client.invalidateCachePrefix('public_dynamic_$targetUid-');
  }

  static Future<void> login(String username, String password,
      {bool notifySessionChange = true}) async {
    final d = await client.post('/api/bff/auth-password-login-v1', {
      'username': username,
      'password': password,
    });
    final auth = (d['auth'] as Map<String, dynamic>?) ?? const {};
    final key = (auth['security_key'] as String?) ?? '';
    if (key.isEmpty) throw LKException(-1, '登录响应缺少 auth');
    _chapterDetailInFlight.clear();
    if (identical(client, LKClient.shared)) {
      LKReadingSession.shared.reset();
    }
    client.session
      ..securityKey = key
      ..uid = (auth['uid'] as num?)?.toInt() ?? 0;
    final u = (d['user'] as Map<String, dynamic>?) ?? const {};
    client.session
      ..nickname = (u['nickname'] as String?) ?? ''
      ..avatar = (u['avatar'] as String?) ?? '';
    if (notifySessionChange) LKClient.sessionRev.value++;
  }

  static Future<bool> validateSession() async {
    if (!client.session.isLoggedIn) return false;
    final securityKey = client.session.securityKey;
    final d = await client.post('/api/bff/auth-session-v1', client.authed());
    final ok = (d['logged_in'] as num?)?.toInt() == 1;
    if (!ok) await client.expireSessionIfCurrent(securityKey);
    return ok;
  }

  static Future<void> logout({bool allDevices = true}) async {
    final uid = client.session.uid;
    final key = client.session.securityKey;
    if (allDevices && client.session.isLoggedIn) {
      await client.post('/api/bff/logout-v1', client.authed());
    }
    if (client.session.uid != uid || client.session.securityKey != key) return;
    _chapterDetailInFlight.clear();
    if (identical(client, LKClient.shared)) {
      await LKStore.clear(expectedSecurityKey: key, expectedUid: uid);
    } else {
      client.session.clear();
      LKClient.sessionRev.value++;
    }
  }

  static Future<List<LKBook>> homeFeed(String channel, int page,
      {int pageSize = 20, bool forceRefresh = false}) async {
    final d = await client.post(
        '/api/bff/home-feed-v1',
        {
          'channel': channel,
          'page': page,
          'pageSize': pageSize,
          'page_size': pageSize,
        },
        cacheKey: 'home_feed_$channel-$page-$pageSize',
        allowCachedFallback: false,
        forceRefresh: forceRefresh);
    return _bookList(d);
  }

  static Future<List<LKBook>> homeRecentUpdatesFeed(int page,
      {int pageSize = 20, bool forceRefresh = false}) async {
    final size = LKClient.clampPageSize(pageSize);
    final apiPage = page > 0 ? page - 1 : 0;
    final d = await client.post(
      '/api/bff/home-recent-updates-feed-v1',
      {'page': apiPage, 'pageSize': size, 'page_size': size},
      cacheKey: 'home_recent_updates-$apiPage-$size',
      allowCachedFallback: false,
      forceRefresh: forceRefresh,
    );
    return _bookList(d);
  }

  static Future<List<LKBook>> channelFeed(String path, int page,
      {int pageSize = 20, bool forceRefresh = false}) async {
    final d = await client.post(
        path, {'page': page, 'pageSize': pageSize, 'page_size': pageSize},
        cacheKey: 'channel_feed_${Uri.encodeComponent(path)}-$page-$pageSize',
        allowCachedFallback: false,
        forceRefresh: forceRefresh);
    return _bookList(d);
  }

  static Future<List<LKBook>> rank(int page,
      {int pageSize = 20,
      String rankScene = 'weekly_hot',
      bool forceRefresh = false}) async {
    final size = LKClient.clampPageSize(pageSize);
    final d = await client.post(
        '/api/bff/book-rank-list-v1',
        client.authed({
          'rank_scene': rankScene,
          'page': page,
          'pageSize': size,
          'page_size': size,
        }),
        cacheKey: 'book_rank_${client.session.uid}_$rankScene-$page-$size',
        allowCachedFallback: false,
        forceRefresh: forceRefresh);
    return _bookList(d);
  }

  static Future<List<LKBook>> homeRecommend({int pageSize = 8}) async {
    final d = await client.post('/api/bff/home-promo-v1', {
      'page': 1,
      'pageSize': LKClient.clampPageSize(pageSize),
      'page_size': LKClient.clampPageSize(pageSize),
    });
    return _bookList(d);
  }

  static Future<List<LKBook>> search(String q, int page,
      {int pageSize = 20,
      String sort = 'relevance',
      String primaryTag = '',
      String preset = '',
      String channelCode = '',
      String workType = ''}) async {
    final d = await client.post('/api/bff/apk-search-result-v1', {
      'q': q,
      'page': page,
      'pageSize': pageSize,
      'sort': sort,
      'primary_tag': primaryTag,
      'preset': preset,
      'channel_code': channelCode,
      'work_type': workType,
      'filters': '{}',
    });
    return _bookList(d);
  }

  static Future<Map<String, dynamic>> searchTaxonomy() async =>
      client.post('/api/bff/apk-search-taxonomy-v1', const {},
          cacheKey: 'search_taxonomy');

  static Future<List<LKBook>> searchSuggest(String q) async {
    final d = await client
        .post('/api/bff/apk-search-suggest-v1', {'q': q, 'limit': 10});
    return _bookList(d);
  }

  static List<LKBook> _bookList(Map<String, dynamic> d) {
    final list = d['list'];
    if (list is! List) {
      throw LKException(-1, '接口未返回列表(字段: ${d.keys.join(', ')})');
    }
    final books = list
        .whereType<Map>()
        .map((e) => LKBook.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    unawaited(LKStore.markBooksBrave(
        books.where((book) => book.isBrave).map((book) => book.bookId)));
    return books;
  }

  static Future<LKBook> bookDetail(int bookId,
      {bool forceRefresh = false,
      bool forAccessVerification = false,
      Duration requestTimeout = const Duration(seconds: 30)}) async {
    final book = LKBook.fromJson(await client.post(
        '/api/new-content-read/get-book-detail',
        client.authed({'book_id': bookId, 'with_volumes': 0}),
        cacheKey: forAccessVerification
            ? null
            : 'book_detail_${client.session.uid}-$bookId',
        forceRefresh: forceRefresh,
        requestTimeout: requestTimeout));
    if (!forAccessVerification && book.isBrave) {
      unawaited(LKStore.markBookBrave(book.bookId > 0 ? book.bookId : bookId));
    }
    return book;
  }

  static Future<LKReaderBootstrap> readerBootstrap(int bookId) async {
    final bootstrap = LKReaderBootstrap.fromJson(await client.post(
        '/api/bff/reader-bootstrap-v1', client.authed({'book_id': bookId}),
        requestTimeout: const Duration(seconds: 20)));
    if (bootstrap.book.isBrave) unawaited(LKStore.markBookBrave(bookId));
    return bootstrap;
  }

  static Future<List<LKVolume>> volumes(int bookId, int page,
      {int pageSize = 50,
      bool forceRefresh = false,
      Duration requestTimeout = const Duration(seconds: 30)}) async {
    final d = await client.post(
        '/api/new-content-read/get-book-volumes',
        {
          'book_id': bookId,
          'page': page,
          'pageSize': LKClient.clampPageSize(pageSize),
        },
        cacheKey: 'book_volumes_$bookId-$page-$pageSize',
        forceRefresh: forceRefresh,
        requestTimeout: requestTimeout);
    return ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => LKVolume.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static Future<LKVolumePage> volumeCatalogPage(int bookId, int page,
      {int pageSize = 50,
      Duration requestTimeout = const Duration(seconds: 8)}) async {
    final size = LKClient.clampPageSize(pageSize);
    final data = await client.post('/api/new-content-read/get-book-volumes',
        {'book_id': bookId, 'page': page, 'pageSize': size},
        forceRefresh: true, requestTimeout: requestTimeout);
    return LKVolumePage.fromJson(data,
        fallbackPage: page, fallbackPageSize: size);
  }

  static Future<LKChapterPage> chapterPage(int bookId, int volumeId, int page,
      {int pageSize = 50,
      bool forceRefresh = false,
      bool requireList = false,
      Duration requestTimeout = const Duration(seconds: 30)}) async {
    final size = LKClient.clampPageSize(pageSize);
    final d = await client.post(
        '/api/new-content-read/get-volume-chapters',
        {
          'book_id': bookId,
          'volume_id': volumeId,
          'page': page,
          'pageSize': size,
        },
        cacheKey: requireList
            ? null
            : 'volume_chapters_$bookId-$volumeId-$page-$size',
        forceRefresh: forceRefresh,
        requestTimeout: requestTimeout);
    if (requireList) {
      final list = d['list'] ?? d['items'];
      if (list is! List || list.any((item) => item is! Map)) {
        throw const FormatException(
            'Chapter catalog list missing or malformed');
      }
    }
    final chPage =
        LKChapterPage.fromJson(d, fallbackPage: page, fallbackPageSize: size);
    if (!requireList && chPage.items.any((c) => c.braveOnly)) {
      unawaited(LKStore.markBookBrave(bookId));
    }
    return chPage;
  }

  static Future<List<LKChapter>> chapters(int bookId, int volumeId, int page,
          {int pageSize = 50, bool forceRefresh = false}) async =>
      (await chapterPage(bookId, volumeId, page,
              pageSize: pageSize, forceRefresh: forceRefresh))
          .items;

  static Future<List<LKVolume>> allVolumes(int bookId) => collectPaged(
        loadPage: (page, pageSize) => volumes(bookId, page, pageSize: pageSize),
        keyOf: (volume) => '${volume.volumeId}:${volume.title}',
      );

  static Future<List<LKChapter>> allChapters(int bookId, int volumeId,
          {bool forceRefresh = false}) =>
      collectPaged(
        loadPage: (page, pageSize) => chapters(bookId, volumeId, page,
            pageSize: pageSize, forceRefresh: forceRefresh),
        keyOf: (chapter) => '${chapter.chapterId}:${chapter.title}',
      );

  static Future<LKChapterDetail> chapterDetail(int bookId, int chapterId) {
    final key =
        '${client.session.uid}:${LKClient.sessionRev.value}:$bookId:$chapterId';
    final existing = _chapterDetailInFlight[key];
    if (existing != null) return existing;
    final request = _fetchChapterDetail(bookId, chapterId);
    _chapterDetailInFlight[key] = request;
    return request.whenComplete(() {
      if (identical(_chapterDetailInFlight[key], request)) {
        _chapterDetailInFlight.remove(key);
      }
    });
  }

  static Future<LKChapterDetail> _fetchChapterDetail(
      int bookId, int chapterId) async {
    final loggedIn = client.session.isLoggedIn;
    final accessMessage =
        loggedIn ? '无法阅读\n没有权限访问或者内容已删除' : '该正文可能需要登录才能访问,请先登录。';
    late final Map<String, dynamic> data;
    try {
      data = await client.post(
        '/api/new-content-read/get-chapter-detail',
        client.authed({'book_id': bookId, 'chapter_id': chapterId}),
        accessErrorMessage: accessMessage,
      );
    } on LKException catch (e) {
      if (e.code == 403 ||
          e.message.contains('没有权限') ||
          e.message.contains('无权限') ||
          e.message.contains('无法阅读') ||
          e.message.contains('内容已删除')) {
        throw LKException(e.code, accessMessage, accessRestricted: true);
      }
      rethrow;
    }

    final braveRequired = classifyChapterAccess(data) == BookAccessStatus.brave;
    if (braveRequired) {
      unawaited(LKStore.markBookBrave(bookId));
    }
    final unlocked = _flag(data['unlocked']);
    if (!_hasChapterBody(data) && braveRequired && !unlocked) {
      throw LKException(403, accessMessage, accessRestricted: true);
    }
    return LKChapterDetail.fromJson(data);
  }

  static bool _flag(dynamic value) =>
      value == true || value == 1 || value == '1' || value == 'true';

  static bool _hasChapterBody(Map<String, dynamic> data) {
    bool hasBody(dynamic value) {
      if (value is Map) {
        final text = value['body_text'];
        final html = value['body_html'];
        return (text is String && text.isNotEmpty) ||
            (html is String && html.isNotEmpty);
      }
      if (value is List) return value.any(hasBody);
      return false;
    }

    return hasBody(data['body_snapshot']) || hasBody(data['render_preview']);
  }

  static Future<List<LKParagraph>> paragraphs(int bookId, int chapterId) async {
    final d = await client.post('/api/new-content-read/get-chapter-paragraphs',
        {'book_id': bookId, 'chapter_id': chapterId});
    final list = (d['paragraphs'] as List?) ?? (d['list'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => LKParagraph.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static Future<LKCommentPage> bookCommentPage(int bookId, int page,
      {int pageSize = 20, int commentId = 0}) async {
    final size = LKClient.clampPageSize(pageSize);
    final d = await client.post(
      '/api/new-content-read/get-book-comments',
      client.authed({
        'book_id': bookId,
        'page': page,
        'pageSize': size,
        'rating_filter': 'all',
        'include_user_interactions': 1,
        if (commentId > 0) 'comment_id': commentId,
      }),
    );
    return LKCommentPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: size);
  }

  static Future<List<LKComment>> bookComments(int bookId, int page) async =>
      (await bookCommentPage(bookId, page)).items;

  static Future<LKCommentPage> volumeCommentPage(
      int bookId, int volumeId, int page,
      {int pageSize = 20, int commentId = 0}) async {
    final size = LKClient.clampPageSize(pageSize);
    final d = await client.post(
      '/api/new-content-read/get-book-comments',
      client.authed({
        'book_id': bookId,
        'page': page,
        'pageSize': size,
        'rating_filter': 'all',
        'include_user_interactions': 1,
        'volume_id': volumeId,
        'chapter_id': 0,
        if (commentId > 0) 'comment_id': commentId,
      }),
    );
    return LKCommentPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: size);
  }

  static Future<List<LKComment>> volumeComments(
          int bookId, int volumeId, int page) async =>
      (await volumeCommentPage(bookId, volumeId, page)).items;

  static Future<List<LKEmojiGroup>> commentEmojis() async {
    final d = await client.post('/api/bff/comment-emoji-list-v1', {});
    return ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => LKEmojiGroup.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static Future<void> publishBookComment(int bookId, String content,
      {int volumeId = 0,
      int rootCommentId = 0,
      int replyCommentId = 0,
      List<LKDynamicMedia> media = const []}) {
    final body = client.authed({
      'scope': volumeId > 0 ? 'volume' : 'book',
      'book_id': bookId,
      'volume_id': volumeId,
      'chapter_id': 0,
      'root_comment_id': rootCommentId,
      'reply_comment_id': replyCommentId,
      'content': content,
      'rating_stars': 0,
      'read_duration_seconds': 0,
    });
    if (media.isNotEmpty) {
      body['media_json'] = jsonEncode(media.map(_mediaJson).toList());
    }
    return client.post('/api/discuss/publish-book-comment', body);
  }

  static Future<void> likeBookComment(int bookId, int commentId, bool like,
          {int volumeId = 0, int rootCommentId = 0}) =>
      client.post(
          '/api/discuss/like-book-comment',
          client.authed({
            'scope': volumeId > 0 ? 'volume' : 'book',
            'book_id': bookId,
            'volume_id': volumeId,
            'chapter_id': 0,
            'comment_id': commentId,
            'root_comment_id': rootCommentId,
            'act': like ? 'like' : 'unlike',
          }));

  static Future<List<LKComment>> paragraphComments(
      int bookId, int chapterId, LKParagraph p) async {
    final d =
        await client.post('/api/new-content-read/get-paragraph-comments', {
      'book_id': bookId,
      'chapter_id': chapterId,
      'paragraph_hash': p.hash,
      'body_version': p.bodyVersion,
      'paragraph_no': p.paragraphNo,
      'page': 1,
      'pageSize': 20,
    });
    return _commentList(d);
  }

  static Future<void> publishParagraphComment(
          int bookId, int chapterId, LKParagraph p, String content) =>
      client.post(
          '/api/new-content-read/publish-paragraph-comment',
          client.authed({
            'book_id': bookId,
            'chapter_id': chapterId,
            'paragraph_hash': p.hash,
            'body_version': p.bodyVersion,
            'paragraph_no': p.paragraphNo,
            'content': content,
            'parent_comment_id': 0,
          }));

  static List<LKComment> _commentList(Map<String, dynamic> d) {
    dynamic raw = d['list'] ??
        d['comments'] ??
        d['replies'] ??
        d['reply_list'] ??
        d['items'];
    if (raw is Map) {
      raw = raw['list'] ?? raw['comments'] ?? raw['replies'] ?? raw['items'];
    }
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => LKComment.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static Map<String, dynamic> _mediaJson(LKDynamicMedia media) => {
        'url': media.url,
        'res_url': media.resUrl,
        'res_path': media.resPath,
        'stored_url': media.storedUrl,
        'source_url': media.sourceUrl,
        'width': media.width,
        'height': media.height,
        'res_id': media.resId,
      };

  static Future<LKDynamicMedia> uploadCommentImage(String filePath) async {
    final d = await client.uploadMultipart(
        '/api/dynamic/upload-image-v1', filePath, {'scene': 'book_comment'});
    return LKDynamicMedia.fromJson(d);
  }

  static Future<bool> inShelf(int bookId) async {
    final d = await client.post('/api/new-content-read/get-book-library-state',
        client.authed({'book_id': bookId}));
    return (d['in_shelf'] as num?)?.toInt() == 1;
  }

  static Future<void> toggleShelf(int bookId, bool add) async {
    final uid = client.session.uid;
    await client.post(
        '/api/new-content-read/toggle-book-shelf',
        client.authed({
          'book_id': bookId,
          'action': add ? 'add' : 'remove',
          'source': 'android',
        }));
    await Future.wait([
      client.invalidateCacheKey('book_detail_$uid-$bookId'),
      if (uid > 0) client.invalidateCachePrefix('public_bookshelf_$uid-'),
      _invalidateOwnPublicProfile(uid: uid),
    ]);
  }

  static Future<List<LKBook>> bookshelf(int page, {int pageSize = 50}) async {
    final d = await client.post(
        '/api/bff/bookshelf-v1',
        client.authed(
            {'page': page, 'pageSize': LKClient.clampPageSize(pageSize)}));
    return _bookList(d);
  }

  static Future<List<LKHistoryItem>> cloudHistory(int page,
      {int pageSize = 50}) async {
    final d = await client.post(
        '/api/bff/history-v1',
        client.authed(
            {'page': page, 'pageSize': LKClient.clampPageSize(pageSize)}));
    final items = ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => LKHistoryItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    unawaited(LKStore.markBooksBrave(
        items.where((book) => book.isBrave).map((book) => book.bookId)));
    return items;
  }

  static Future<void> saveHistory(
          int bookId, int volumeId, int chapterId, int progressPercent,
          {int readFinished = 0}) =>
      client.post(
          '/api/new-content-read/save-book-history',
          client.authed({
            'book_id': bookId,
            'volume_id': volumeId,
            'chapter_id': chapterId,
            'progress_percent': progressPercent,
            'read_finished': readFinished,
            'source': 'android',
          }));

  static Future<Map<String, dynamic>> reportReadingProgress({
    required int bookId,
    required int volumeId,
    required int chapterId,
    required int progressPercent,
    required int readDurationSeconds,
    int? activeSecondsDelta,
  }) =>
      client.post(
          '/api/new-content-read/report-reading-progress',
          client.authed({
            'book_id': bookId,
            'volume_id': volumeId,
            'chapter_id': chapterId,
            'progress_percent': progressPercent.clamp(0, 100),
            'read_duration_seconds': readDurationSeconds.clamp(0, 86400),
            'active_seconds_delta':
                (activeSecondsDelta ?? readDurationSeconds).clamp(0, 86400),
            'source': 'android',
          }));

  static Future<void> deleteHistory(int bookId) => client.post(
      '/api/new-content-read/delete-book-history',
      client.authed({'book_id': bookId}));

  static Future<LKBraveQuizStatus> getBraveQuizState() async {
    final data = await client.post(
      '/api/question/is-answered',
      client.authed(),
    );
    return LKBraveQuizStatus.fromJson(data);
  }

  static Future<LKBraveQuizPaper> getBraveQuizQuestions() async {
    final data = await client.post(
      '/api/question/get-questions',
      client.authed(),
    );
    return LKBraveQuizPaper.fromJson(data);
  }

  static Future<LKBraveQuizResult> submitBraveQuiz({
    required String sessionId,
    required Map<LKBraveQuizQuestion, LKBraveQuizOption> answers,
  }) async {
    final answerList = answers.entries
        .where((entry) =>
            entry.key.questionId > 0 &&
            (entry.value.optionKey.isNotEmpty || entry.value.optionId > 0))
        .map((entry) {
      final option = entry.value;
      return <String, dynamic>{
        'question_id': entry.key.questionId,
        if (option.optionKey.isNotEmpty)
          'selected_option_keys': [option.optionKey]
        else if (option.optionId > 0)
          'selected_option_ids': [option.optionId],
      };
    }).toList(growable: false);
    if (answerList.length != answers.length) {
      throw LKException(-1, '部分题目缺少有效选项，请返回检查后再提交');
    }
    final payload = <String, dynamic>{'answers': answerList};
    final normalizedSessionId = sessionId.trim();
    if (normalizedSessionId.isNotEmpty) {
      payload['session_id'] = normalizedSessionId;
    }
    final data = await client.post(
      '/api/question/get-score',
      client.authed(payload),
    );
    return LKBraveQuizResult.fromJson(data);
  }

  static Future<void> unlockChapter(int chapterId) async {
    await client.post('/api/new-content-read/unlock-chapter',
        client.authed({'chapter_id': chapterId}));
    _chapterDetailInFlight.removeWhere((key, _) => key.endsWith(':$chapterId'));
  }

  static Future<Map<String, dynamic>> welfareEarnCoinDetail() =>
      client.post('/api/bff/welfare-earn-coin-detail-v1', client.authed());

  static Future<Map<String, dynamic>> claimWelfareEarnCoin(
      {String taskKey = ''}) {
    final body = <String, dynamic>{};
    if (taskKey.isNotEmpty) body['task_key'] = taskKey;
    return client.post(
        '/api/bff/claim-welfare-earn-coin-v1', client.authed(body));
  }

  static Future<LKDynamicPage> dynamicFeedPage(
      {String tab = 'mixed',
      bool anonymous = false,
      String cursor = '',
      int page = 1,
      int pageSize = 20,
      int topicTagId = 0}) async {
    final payload = <String, dynamic>{
      'tab': tab,
      'cursor': cursor,
      'page': page,
      'page_size': pageSize,
      'pageSize': pageSize,
      if (topicTagId > 0) 'topic_tag_id': topicTagId,
    };
    final d = await client.post('/api/dynamic/get-feed-v1',
        anonymous ? payload : client.authed(payload));
    final feed = LKDynamicPage.fromJson(d);
    unawaited(LKStore.markBooksBrave(feed.items
        .where((item) => item.bookMarkedBrave)
        .map((item) => item.bookId)));
    return feed;
  }

  static Future<List<LKDynamicItem>> dynamicFeed(
      {String tab = 'mixed',
      bool anonymous = false,
      String cursor = '',
      int page = 1,
      int pageSize = 20,
      int topicTagId = 0}) async {
    return (await dynamicFeedPage(
            tab: tab,
            anonymous: anonymous,
            cursor: cursor,
            page: page,
            pageSize: pageSize,
            topicTagId: topicTagId))
        .items;
  }

  static Future<LKCommentPage> dynamicCommentPage(int dynamicId,
      {int commentId = 0,
      String cursor = '',
      int page = 1,
      int pageSize = 20}) async {
    final size = LKClient.clampPageSize(pageSize);
    final d = await client.post(
        '/api/dynamic/get-comments-v1',
        client.authed({
          'dynamic_id': dynamicId,
          'comment_id': commentId,
          'cursor': cursor,
          'page': page,
          'sort': 'latest',
          'page_size': size,
          'pageSize': size,
        }));
    return LKCommentPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: size);
  }

  static Future<List<LKComment>> dynamicComments(int dynamicId,
          {int commentId = 0,
          String cursor = '',
          int page = 1,
          int pageSize = 20}) async =>
      (await dynamicCommentPage(dynamicId,
              commentId: commentId,
              cursor: cursor,
              page: page,
              pageSize: pageSize))
          .items;

  static Future<LKDynamicItem> dynamicDetail(int dynamicId) async {
    final d = await client.post(
        '/api/dynamic/get-detail-v1', client.authed({'dynamic_id': dynamicId}));
    final raw = d['dynamic'] ?? d['detail'] ?? d;
    if (raw is! Map) throw LKException(-1, '动态详情格式错误');
    return LKDynamicItem.fromJson(Map<String, dynamic>.from(raw));
  }

  static Future<Map<String, dynamic>> dynamicUnread() =>
      client.post('/api/dynamic/get-unread-v1', client.authed());

  static Future<void> markDynamicRead({int dynamicId = 0}) => client.post(
      '/api/dynamic/mark-read-v1',
      client.authed({
        'dynamic_id': dynamicId,
        'last_read_dynamic_id': dynamicId,
        'current_time': DateTime.now().toIso8601String(),
      }));

  static Future<LKComment> publishDynamicComment(int dynamicId, String content,
      {int replyCommentId = 0, List<LKDynamicMedia> media = const []}) async {
    final uid = client.session.uid;
    final d = await client.post(
        '/api/dynamic/publish-comment-v1',
        client.authed({
          'dynamic_id': dynamicId,
          'content': content,
          'reply_comment_id': replyCommentId,
          'media_json': jsonEncode(media.map(_mediaJson).toList()),
        }));
    final raw = d['comment'] ?? d['reply'] ?? d;
    if (raw is! Map) throw LKException(-1, '评论响应格式错误');
    await _invalidateVisibleDynamicCaches(uid: uid);
    return LKComment.fromJson(Map<String, dynamic>.from(raw));
  }

  static Future<LKDynamicMedia> uploadDynamicImage(String filePath) async {
    final d = await client.uploadMultipart(
        '/api/dynamic/upload-image-v1', filePath, {'scene': 'dynamic'});
    return LKDynamicMedia.fromJson(d);
  }

  static Future<List<LKTopicTag>> dynamicTopicTags(
      {String q = '', int limit = 50}) async {
    final query = q.trim();
    try {
      final d = await client.post('/api/dynamic/get-topic-tags-v1', {
        'q': query,
        'limit': limit.clamp(1, 100),
      });
      final tags = LKTopicTag.parseList(
        d['list'] ?? d['items'] ?? d['topic_tags'] ?? const [],
      );
      if (query.isEmpty && tags.isNotEmpty) {
        _cachedTopicTags = List.unmodifiable(tags);
      }
      return tags;
    } catch (_) {
      if (_cachedTopicTags.isNotEmpty) {
        if (query.isEmpty) return _cachedTopicTags;
        final lower = query.toLowerCase();
        final matched = _cachedTopicTags
            .where((tag) => tag.name.toLowerCase().contains(lower))
            .toList(growable: false);
        if (matched.isNotEmpty) return matched;
      }
      rethrow;
    }
  }

  static Future<LKDynamicItem> publishShortDynamic(String content,
      {List<LKDynamicMedia> media = const [],
      LKTopicTag? topic,
      String title = ''}) async {
    final uid = client.session.uid;
    final payload = <String, dynamic>{
      'title': title.trim(),
      'summary': content,
      'content': content,
      'media_json': jsonEncode(media.map(_mediaJson).toList()),
      'target_type': '',
      if (topic != null && topic.isUsable)
        'topic_tags': [topic.toPublishJson()],
      'feed_scope': 'follow',
      'visibility': 'public',
      'request_id': 'short-post-${DateTime.now().millisecondsSinceEpoch}',
    };
    final d = await client.post(
        '/api/dynamic/publish-short-post-v1', client.authed(payload));
    final raw = d['dynamic'] ?? d;
    if (raw is! Map) throw LKException(-1, '发布动态响应格式错误');
    await Future.wait([
      _invalidateVisibleDynamicCaches(uid: uid),
      _invalidateOwnPublicProfile(uid: uid),
    ]);
    return LKDynamicItem.fromJson(Map<String, dynamic>.from(raw));
  }

  static Future<bool> deleteDynamic(int dynamicId) async {
    if (dynamicId <= 0) throw LKException(-1, '动态不存在');
    final uid = client.session.uid;
    final key = client.session.securityKey;
    final d = await client.post(
      '/api/dynamic/delete-dynamic-v1',
      client.authed({'dynamic_id': dynamicId}),
    );
    final deleted = parseJsonFlag(d['deleted']);
    if (deleted) {
      await Future.wait([
        _invalidateVisibleDynamicCaches(uid: uid),
        _invalidateOwnPublicProfile(uid: uid),
        LKStore.removeDynamicFromCachedPages(dynamicId),
      ]);
      if (client.session.uid == uid && client.session.securityKey == key) {
        LKClient.dynamicDeleted.value = (
          viewerUid: uid,
          dynamicId: dynamicId,
          rev: (LKClient.dynamicDeleted.value?.rev ?? 0) + 1,
        );
      }
    }
    return deleted;
  }

  static Future<({bool deleted, int rootCommentId})> deleteDynamicComment(
      int dynamicId, int commentId) async {
    if (dynamicId <= 0 || commentId <= 0) {
      throw LKException(-1, '评论不存在');
    }
    final uid = client.session.uid;
    final key = client.session.securityKey;
    final d = await client.post(
      '/api/dynamic/delete-comment-v1',
      client.authed({
        'dynamic_id': dynamicId,
        'comment_id': commentId,
      }),
    );
    final deleted = parseJsonFlag(d['deleted']);
    final rawRoot = d['root_comment_id'] ?? d['rootCommentId'];
    final rootCommentId = rawRoot is num
        ? rawRoot.toInt()
        : int.tryParse('${rawRoot ?? ''}') ?? 0;
    if (deleted) {
      await Future.wait([
        _invalidateVisibleDynamicCaches(uid: uid),
        _invalidateOwnPublicProfile(uid: uid),
      ]);
      if (client.session.uid == uid && client.session.securityKey == key) {
        LKClient.dynamicCommentCountChanged.value = (
          viewerUid: uid,
          dynamicId: dynamicId,
          delta: -1,
          rev: (LKClient.dynamicCommentCountChanged.value?.rev ?? 0) + 1,
        );
      }
    }
    return (deleted: deleted, rootCommentId: rootCommentId);
  }

  static Future<Map<String, dynamic>> toggleDynamicCommentLike(
          int dynamicId, int commentId, bool like) =>
      client.post(
          '/api/dynamic/toggle-comment-vote-v1',
          client.authed({
            'dynamic_id': dynamicId,
            'comment_id': commentId,
            'act': like ? 'like' : 'unlike',
          }));

  static Future<Map<String, dynamic>> submitDynamicPollVote(
      int dynamicId, List<String> optionIds) async {
    final uid = client.session.uid;
    final result = await client.post(
        '/api/dynamic/submit-poll-vote-v1',
        client.authed({
          'dynamic_id': dynamicId,
          'option_ids': optionIds,
          'request_id':
              'poll-vote-$dynamicId-${DateTime.now().millisecondsSinceEpoch}',
        }));
    await _invalidateVisibleDynamicCaches(uid: uid);
    return result;
  }

  static Future<void> toggleDynamicLike(int dynamicId, bool like) async {
    final uid = client.session.uid;
    await client.post(
        '/api/dynamic/toggle-like-v1',
        client.authed(
            {'dynamic_id': dynamicId, 'act': like ? 'like' : 'unlike'}));
    await _invalidateVisibleDynamicCaches(uid: uid);
  }

  static Future<void> toggleDynamicFavorite(int dynamicId, bool fav) async {
    final uid = client.session.uid;
    await client.post(
        '/api/dynamic/toggle-favorite-v1',
        client.authed(
            {'dynamic_id': dynamicId, 'act': fav ? 'favorite' : 'unfavorite'}));
    await _invalidateVisibleDynamicCaches(uid: uid);
  }

  static Future<LKMessageSummary> messageUnread() async =>
      LKMessageSummary.fromJson(
          await client.post('/api/bff/message-unread-v1', client.authed()));

  static Future<LKMessagePage> messages(String type, int page,
      {int pageSize = 20}) async {
    final path = switch (type) {
      'like' => '/api/bff/message-likes-v1',
      'fan' => '/api/bff/message-fans-v1',
      'system' => '/api/bff/message-system-v1',
      _ => '/api/bff/message-replies-v1',
    };
    final normalizedPage = page < 1 ? 1 : page;
    final normalizedPageSize = LKClient.clampPageSize(pageSize);
    final d = await client.post(
        path,
        client.authed({
          if (type == 'mention') 'filter': 'mention',
          'page': normalizedPage - 1,
          'page_size': normalizedPageSize,
        }));
    return LKMessagePage.fromJson(
      d,
      type: type,
      fallbackPage: normalizedPage,
      fallbackPageSize: normalizedPageSize,
    );
  }

  static Future<void> markMessagesRead(String scope, {String? category}) =>
      client.post(
          '/api/bff/message-mark-read-v1',
          client.authed({
            'scope': scope,
            if (category != null && category.isNotEmpty) 'category': category,
            'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            'nonce': DateTime.now().microsecondsSinceEpoch.toRadixString(16),
          }));

  static Future<List<LKConversation>> dmConversations(
      {int page = 1, int pageSize = 20}) async {
    final d = await client.post(
        '/api/bff/dm-conversations-v1',
        client.authed({
          'page': page,
          'page_size': LKClient.clampPageSize(pageSize),
          'pageSize': LKClient.clampPageSize(pageSize),
        }));
    final raw = d['list'] ?? d['items'] ?? d['cards'] ?? const [];
    return raw is List
        ? raw
            .whereType<Map>()
            .map((e) => LKConversation.fromJson(Map<String, dynamic>.from(e)))
            .where((e) => e.peerUid > 0)
            .toList(growable: false)
        : const [];
  }

  static Future<List<LKDMMessage>> dmMessages(int peerUid,
      {int page = 1, int pageSize = 30}) async {
    final d = await client.post(
        '/api/bff/dm-messages-v1',
        client.authed({
          'peer_uid': peerUid,
          'page': page,
          'page_size': LKClient.clampPageSize(pageSize),
          'pageSize': LKClient.clampPageSize(pageSize),
        }));
    return ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => LKDMMessage.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static Future<void> dmSend(int peerUid, String content) => client.post(
      '/api/bff/dm-send-v1',
      client.authed({
        'peer_uid': peerUid,
        'content_text': content,
        'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'nonce': DateTime.now().microsecondsSinceEpoch.toRadixString(16),
        'client_msg_id': 'app-${DateTime.now().millisecondsSinceEpoch}',
      }));

  static Future<void> dmMarkRead(int peerUid) => client.post(
      '/api/bff/dm-mark-read-v1',
      client.authed({
        'peer_uid': peerUid,
        'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'nonce': DateTime.now().microsecondsSinceEpoch.toRadixString(16),
      }));

  static Future<Map<String, dynamic>> myHome() async =>
      client.post('/api/bff/my-home-v1', client.authed());

  static Future<Map<String, dynamic>> _profileLibraryCount(String path) async {
    try {
      return await client.post(
        path,
        client.authed({
          'page': 1,
          'pageSize': 1,
          'page_size': 1,
        }),
      );
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  static int? _profilePageTotal(Map<String, dynamic> data) {
    final pageInfo = data['pagination'] is Map
        ? Map<String, dynamic>.from(data['pagination'] as Map)
        : data['page_info'] is Map
            ? Map<String, dynamic>.from(data['page_info'] as Map)
            : const <String, dynamic>{};
    final raw = pageInfo['total'] ??
        pageInfo['total_count'] ??
        pageInfo['count'] ??
        data['total'] ??
        data['total_count'] ??
        data['count'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '');
  }

  static Future<LKMyProfile> myProfile() async {
    final results = await Future.wait<Map<String, dynamic>>([
      client.post('/api/bff/my-home-v1', client.authed()),
      _profileLibraryCount('/api/bff/bookshelf-v1'),
      _profileLibraryCount('/api/bff/history-v1'),
    ]);
    final data = Map<String, dynamic>.from(results[0]);
    final bookshelfCount = _profilePageTotal(results[1]);
    final historyCount = _profilePageTotal(results[2]);
    if (bookshelfCount != null) data['bookshelf_count'] = bookshelfCount;
    if (historyCount != null) data['history_count'] = historyCount;
    return LKMyProfile.fromJson(data);
  }

  static Future<LKFollowPage> myFollowing(int page, {int pageSize = 20}) async {
    final d = await client.post(
        '/api/bff/user-following-v1',
        client.authed({
          'uid': client.session.uid,
          'page': page,
          'pageSize': LKClient.clampPageSize(pageSize),
        }));
    return LKFollowPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: pageSize);
  }

  static Future<LKFollowPage> myFollowers(int page, {int pageSize = 20}) async {
    final d = await client.post(
        '/api/bff/user-followers-v1',
        client.authed({
          'uid': client.session.uid,
          'page': page,
          'pageSize': LKClient.clampPageSize(pageSize),
        }));
    return LKFollowPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: pageSize);
  }

  static Future<LKPublicUserPage> publicUserHome(int uid, int page,
      {int pageSize = 20, bool forceRefresh = false}) async {
    final d = await client.post(
        '/api/bff/public-user-home-v1',
        client.authed({
          'uid': uid,
          'page': page,
          'pageSize': LKClient.clampPageSize(pageSize),
        }),
        cacheKey: 'public_user_${client.session.uid}-$uid-$page-$pageSize',
        forceRefresh: forceRefresh);
    final result = LKPublicUserPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: pageSize);
    unawaited(LKStore.markBooksBrave(result.publications
        .where((book) => book.isBrave)
        .map((book) => book.bookId)));
    return result;
  }

  static Future<LKPublicBookshelfPage> publicUserBookshelf(int uid, int page,
      {int pageSize = 20, bool forceRefresh = false}) async {
    final d = await client.post(
        '/api/bff/public-user-bookshelf-v1',
        {
          'uid': uid,
          'page': page,
          'pageSize': LKClient.clampPageSize(pageSize),
        },
        cacheKey: 'public_bookshelf_$uid-$page-$pageSize',
        forceRefresh: forceRefresh);
    final result = LKPublicBookshelfPage.fromJson(d,
        fallbackPage: page, fallbackPageSize: pageSize);
    unawaited(LKStore.markBooksBrave(
        result.books.where((book) => book.isBrave).map((book) => book.bookId)));
    return result;
  }

  static Future<LKDynamicPage> publicUserDynamics(int uid,
      {String cursor = '',
      int pageSize = 20,
      bool forceRefresh = false}) async {
    final size = LKClient.clampPageSize(pageSize);
    final d = await client.post(
        '/api/dynamic/get-user-feed-v1',
        client.authed({
          'author_uid': uid,
          'cursor': cursor,
          'page_size': size,
          'pageSize': size,
        }),
        cacheKey:
            'public_dynamic_${client.session.uid}-$uid-${Uri.encodeComponent(cursor)}-$size',
        forceRefresh: forceRefresh);
    final feed = LKDynamicPage.fromJson(d);
    unawaited(LKStore.markBooksBrave(feed.items
        .where((item) => item.bookMarkedBrave)
        .map((item) => item.bookId)));
    return feed;
  }

  static Future<int> myCoins() async {
    final d = await client.post('/api/bff/my-home-v1', client.authed());
    final profile = d['profile'] as Map<String, dynamic>?;
    return (profile?['coin'] as num?)?.toInt() ?? 0;
  }

  static Future<void> toggleFollow(int uid, bool follow) async {
    final viewerUid = client.session.uid;
    final key = client.session.securityKey;
    await client.post('/api/bff/toggle-user-follow-v1',
        client.authed({'uid': uid, 'act': follow ? 'follow' : 'unfollow'}));
    await Future.wait([
      client.invalidateCachePrefix('public_user_$viewerUid-$uid-'),
      _invalidateOwnPublicProfile(uid: viewerUid),
    ]);
    if (client.session.uid == viewerUid && client.session.securityKey == key) {
      LKClient.followChanged.value =
          (viewerUid: viewerUid, targetUid: uid, followed: follow);
    }
  }

  static Future<List<LKMedal>> myMedals() async {
    final d = await client.post('/api/bff/my-medals-v1', client.authed());
    final raw = d['list'] ?? d['medals'] ?? d['items'] ?? const [];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => LKMedal.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.image.isNotEmpty || e.medalId > 0)
        .toList();
  }

  static Future<Map<String, dynamic>> medalCenter() {
    final requestClient = client;
    final uid = requestClient.session.uid;
    final key = requestClient.session.securityKey;
    final loadAllPages = LKStore.allMedalsEnabled.value;
    Future<Map<String, dynamic>> page(int number) {
      if (requestClient.session.uid != uid ||
          requestClient.session.securityKey != key) {
        throw LKException(-1, '账号已变更，请重新打开勋章商城');
      }
      return requestClient.post(
          '/api/bff/my-medal-center-v1',
          requestClient
              .authed({'page': number, 'pageSize': loadAllPages ? 50 : 20}));
    }

    return loadAllPages ? loadAllMedalPages(page) : page(0);
  }

  static Future<void> exchangeMedal(int medalId, {int? goodsId}) async {
    final exchangeGoodsId = goodsId ?? medalId;
    if (exchangeGoodsId <= 0) {
      throw LKException(-1, '勋章兑换参数无效');
    }
    final uid = client.session.uid;
    await client.post('/api/bff/exchange-my-medal-v1',
        client.authed({'goods_id': exchangeGoodsId}));
    await _invalidateOwnPublicProfile(uid: uid);
  }

  static Future<void> claimMedal(int taskId) async {
    final uid = client.session.uid;
    await client.post('/api/bff/claim-my-medal-v1',
        client.authed({'task_id': taskId, 'medal_id': taskId}));
    await _invalidateOwnPublicProfile(uid: uid);
  }

  static Future<Map<String, dynamic>> welfareHome() => client.post(
      '/api/bff/welfare-home-v1', client.authed({'includeTaskList': 1}));

  static Future<Map<String, dynamic>> welfareSignDetail() =>
      client.post('/api/bff/welfare-sign-detail-v1', client.authed());

  static Future<Map<String, dynamic>> welfareTaskList() =>
      client.post('/api/bff/welfare-task-list-v1', client.authed());

  static Future<Map<String, dynamic>> welfareSleepDetail() =>
      client.post('/api/bff/welfare-sleep-detail-v1', client.authed());

  static Future<Map<String, dynamic>> startWelfareSleep() =>
      client.post('/api/bff/start-welfare-sleep-v1', client.authed());

  static Future<Map<String, dynamic>> claimWelfareSleep() =>
      client.post('/api/bff/claim-welfare-sleep-v1', client.authed());

  static Future<Map<String, dynamic>> finishWelfareSleep() =>
      client.post('/api/bff/finish-welfare-sleep-v1', client.authed());

  static Future<Map<String, dynamic>> claimWelfareSign() =>
      client.post('/api/bff/claim-welfare-sign-v1', client.authed());

  static Future<Map<String, dynamic>> welfareTreasureBoxDetail() =>
      client.post('/api/bff/welfare-treasure-box-detail-v1', client.authed());

  static Future<Map<String, dynamic>> claimWelfareTreasureBox(int boxIndex) =>
      client.post('/api/bff/claim-welfare-treasure-box-v1',
          client.authed({'box_index': boxIndex}));

  static Future<Map<String, dynamic>> reportWelfareTreasureBoxProgress({
    required int boxIndex,
    required String action,
  }) =>
      client.post('/api/bff/report-welfare-treasure-box-progress-v1',
          client.authed({'box_index': boxIndex, 'action': action}));

  static Future<Map<String, dynamic>> inviteMyCode() =>
      client.post('/api/bff/invite-my-code-v1', client.authed());

  static Future<Map<String, dynamic>> claimWelfareTask(
      {int taskId = 0, String taskKey = ''}) {
    final body = <String, dynamic>{};
    if (taskId > 0) body['task_id'] = taskId;
    if (taskKey.isNotEmpty) body['task_key'] = taskKey;
    return client.post('/api/bff/claim-welfare-task-v1', client.authed(body));
  }

  static Future<Map<String, dynamic>> welfareCoinRecords(int page,
      {int pageSize = 30}) async {
    final size = LKClient.clampPageSize(pageSize);
    return client.post('/api/bff/welfare-coin-records-v1',
        client.authed({'page': page, 'pageSize': size, 'page_size': size}));
  }

  static Future<void> toggleMedal(int medalId, bool equip) async {
    final uid = client.session.uid;
    await client.post(
        '/api/bff/toggle-my-medal-v1',
        client
            .authed({'medal_id': medalId, 'act': equip ? 'equip' : 'unequip'}));
    await _invalidateOwnPublicProfile(uid: uid);
  }

  static Future<Map<String, dynamic>> about() async =>
      client.post('/api/bff/settings-about-v1', const {});

  static Future<LKRelease?> latestRelease() async {
    late final http.Response resp;
    try {
      resp = await http.get(
          Uri.parse(
              'https://api.github.com/repos/hesitation-snow/yomiru/releases/latest'),
          headers: const {
            'User-Agent': 'LKFlutter',
            'Accept': 'application/vnd.github+json',
            'X-GitHub-Api-Version': '2022-11-28',
          }).timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw LKException(-1, '更新检查连接超时，请稍后重试');
    } catch (_) {
      throw LKException(-1, '更新检查连接失败，请稍后重试');
    }
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) {
      if (resp.statusCode == 403 &&
          resp.headers['x-ratelimit-remaining'] == '0') {
        throw LKException(403, 'GitHub 更新接口暂时达到访问限制，请稍后重试');
      }
      throw LKException(resp.statusCode, '网络异常(HTTP ${resp.statusCode})');
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    } catch (_) {
      throw LKException(-1, '更新检查响应格式错误');
    }
    if (decoded is! Map<String, dynamic>) {
      throw LKException(-1, '更新检查响应格式错误');
    }
    return LKRelease.fromJson(decoded);
  }

  static Future<Map<String, dynamic>> authorStatus() async =>
      client.post('/api/bff/author-center-status-v1', client.authed());

  static Future<void> applyAuthor() =>
      client.post('/api/bff/apply-author-v1', client.authed());
}
