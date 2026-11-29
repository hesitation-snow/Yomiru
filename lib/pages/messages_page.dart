import '../services/app_motion.dart';
import '../widgets/account_scope.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/lk_api.dart';
import '../api/models.dart';
import '../services/avatar_cache.dart';
import '../widgets/common.dart';
import '../widgets/scrollable_status.dart';
import 'book_detail_page.dart';
import 'dm_chat_page.dart';
import 'reader_page.dart';
import 'comments_page.dart';
import 'user_profile_page.dart';

class _MessageCategory {
  final String type;
  final String label;
  final IconData icon;

  const _MessageCategory(this.type, this.label, this.icon);
}

const _messageCategories = <_MessageCategory>[
  _MessageCategory('reply', '回复', Icons.reply_outlined),
  _MessageCategory('mention', '提及', Icons.alternate_email),
  _MessageCategory('like', '点赞', Icons.favorite_border),
  _MessageCategory('dm', '私信', Icons.mail_outline),
  _MessageCategory('system', '系统', Icons.notifications_none),
  _MessageCategory('fan', '关注', Icons.person_add_alt_1_outlined),
];

class _NotificationFeedData {
  List<LKMessageItem> items = const [];
  int page = 0;
  bool hasMore = true;
  bool loading = false;
  bool refreshing = false;
  bool loadingMore = false;
  bool markedRead = false;
  bool markingRead = false;
  Object? error;
  Object? loadMoreError;
  int requestSerial = 0;
}

class MessagesPage extends StatelessWidget {
  const MessagesPage({super.key});

  @override
  Widget build(BuildContext context) => AccountScope(
        title: '消息中心',
        builder: (_) => const _MessagesPageBody(),
      );
}

class _MessagesPageBody extends StatefulWidget {
  const _MessagesPageBody();

  @override
  State<_MessagesPageBody> createState() => _MessagesPageState();
}

class _MessagesPageState extends State<_MessagesPageBody>
    with SingleTickerProviderStateMixin {
  final _session = SessionStamp();
  late final TabController _tabs;
  late final Map<String, _NotificationFeedData> _feeds;
  int _activeIndex = 0;
  LKMessageSummary _summary = const LKMessageSummary();
  bool _summaryLoading = false;
  bool _markingAll = false;
  int _summaryMutationSerial = 0;

  List<LKConversation> _conversations = const [];
  bool _dmLoading = false;
  bool _dmRefreshing = false;
  bool _dmLoadingMore = false;
  bool _refreshingAll = false;
  int _dmPage = 1;
  bool _dmHasMore = true;
  Object? _dmLoadMoreError;
  Object? _dmError;
  int _dmRequestSerial = 0;

  @override
  void initState() {
    super.initState();
    _feeds = {
      for (final category
          in _messageCategories.where((item) => item.type != 'dm'))
        category.type: _NotificationFeedData(),
    };
    _tabs = MotionTabController(length: _messageCategories.length, vsync: this)
      ..addListener(_handleTabChanged);
    unawaited(_loadInitial());
  }

  Future<void> _loadInitial() async {
    unawaited(_loadSummary());
    final category = _messageCategories[_activeIndex];
    if (category.type == 'dm') {
      if (_conversations.isEmpty && !_dmLoading) unawaited(_loadDm());
    } else {
      final feed = _feeds[category.type];
      if (feed != null && feed.items.isEmpty && !feed.loading) {
        unawaited(_loadNotification(category.type));
      }
    }
  }

  @override
  void dispose() {
    _tabs
      ..removeListener(_handleTabChanged)
      ..dispose();
    super.dispose();
  }

  void _handleTabChanged() {
    final next = _tabs.index;
    if (next == _activeIndex) return;
    setState(() => _activeIndex = next);
    final type = _messageCategories[next].type;
    if (type == 'dm') {
      if (_conversations.isEmpty && !_dmLoading) unawaited(_loadDm());
    } else {
      final feed = _feeds[type]!;
      if (feed.items.isEmpty && !feed.loading) {
        unawaited(_loadNotification(type));
      } else if (_summary.countFor(type) > 0 && !feed.markedRead) {
        unawaited(_markCategoryRead(type));
      }
    }
  }

  Future<void> _loadSummary() async {
    if (_summaryLoading) return;
    final mutationAtStart = _summaryMutationSerial;
    setState(() => _summaryLoading = true);
    try {
      final summary = await LKApi.messageUnread();
      if (!mounted || !_session.isCurrent) return;
      if (mutationAtStart != _summaryMutationSerial) return;
      setState(() => _summary = summary);
      final type = _messageCategories[_activeIndex].type;
      final feed = _feeds[type];
      if (feed != null &&
          feed.page > 0 &&
          summary.countFor(type) > 0 &&
          !feed.markedRead) {
        unawaited(_markCategoryRead(type));
      }
    } catch (_) {
    } finally {
      if (mounted && _session.isCurrent) {
        setState(() => _summaryLoading = false);
      }
    }
  }

  Future<void> _loadNotification(String type, {bool loadMore = false}) async {
    final feed = _feeds[type]!;
    if (loadMore) {
      if (feed.loading ||
          feed.refreshing ||
          feed.loadingMore ||
          !feed.hasMore) {
        return;
      }
    } else {
      if (feed.loading || feed.refreshing) return;
      if (feed.loadingMore) {
        feed.requestSerial++;
        feed.loadingMore = false;
      }
    }

    final page = loadMore ? feed.page + 1 : 1;
    final request = ++feed.requestSerial;
    setState(() {
      if (loadMore) {
        feed.loadingMore = true;
        feed.loadMoreError = null;
      } else {
        feed.loading = feed.items.isEmpty;
        feed.refreshing = feed.items.isNotEmpty;
        feed.error = null;
      }
    });

    try {
      final result = await LKApi.messages(type, page);
      if (!mounted || !_session.isCurrent || request != feed.requestSerial) {
        return;
      }
      setState(() {
        if (!loadMore) feed.markedRead = false;
        feed.items =
            loadMore ? _mergeMessages(feed.items, result.items) : result.items;
        feed.page = page;
        feed.hasMore = result.hasMore && result.items.isNotEmpty;
        feed.error = null;
        feed.loadMoreError = null;
      });
      if (page == 1 &&
          !feed.markedRead &&
          _messageCategories[_activeIndex].type == type &&
          (_summary.countFor(type) > 0 ||
              result.items.any((item) => item.unread))) {
        unawaited(_markCategoryRead(type));
      }
    } catch (error) {
      if (!mounted || !_session.isCurrent || request != feed.requestSerial) {
        return;
      }
      setState(() {
        if (loadMore) {
          feed.loadMoreError = error;
        } else {
          feed.error = error;
        }
      });
    } finally {
      if (mounted && _session.isCurrent && request == feed.requestSerial) {
        setState(() {
          feed.loading = false;
          feed.refreshing = false;
          feed.loadingMore = false;
        });
      }
    }
  }

  List<LKMessageItem> _mergeMessages(
      List<LKMessageItem> current, List<LKMessageItem> incoming) {
    final result = <LKMessageItem>[];
    final seen = <String>{};
    for (final item in [...current, ...incoming]) {
      if (seen.add(_messageKey(item))) result.add(item);
    }
    return result;
  }

  String _messageKey(LKMessageItem item) => item.id > 0
      ? '${item.type}:${item.id}'
      : '${item.type}:${item.time}:${item.uid}:${item.content}';

  Future<void> _markCategoryRead(String type) async {
    final feed = _feeds[type]!;
    if (feed.markedRead || feed.markingRead) return;
    feed.markingRead = true;
    try {
      await LKApi.markMessagesRead('category', category: type);
      if (!mounted || !_session.isCurrent) return;
      setState(() {
        _summaryMutationSerial++;
        feed.markedRead = true;
        _summary = _summary.clearCategory(type);
      });
    } catch (_) {
    } finally {
      feed.markingRead = false;
    }
  }

  Future<void> _markAllNotificationsRead() async {
    if (_markingAll) return;
    setState(() => _markingAll = true);
    try {
      await LKApi.markMessagesRead('all');
      if (!mounted || !_session.isCurrent) return;
      setState(() {
        _summaryMutationSerial++;
        _summary = _summary.clearNotifications();
        for (final feed in _feeds.values) {
          feed.markedRead = true;
        }
      });
      showFloatingPrompt(context, '通知已全部标记为已读');
    } catch (error) {
      if (mounted && _session.isCurrent) showLkError(context, error);
    } finally {
      if (mounted && _session.isCurrent) setState(() => _markingAll = false);
    }
  }

  Future<void> _markAllDmsRead() async {
    if (_markingAll) return;
    setState(() => _markingAll = true);
    try {
      final unreadConversations =
          _conversations.where((c) => c.unread > 0).toList();
      final clearedPeerUids = <int>{};
      var failures = 0;
      if (unreadConversations.isNotEmpty) {
        await Future.wait(
          unreadConversations.map((c) async {
            try {
              await LKApi.dmMarkRead(c.peerUid);
              clearedPeerUids.add(c.peerUid);
            } catch (_) {
              failures++;
            }
          }),
        );
      }
      if (!mounted || !_session.isCurrent) return;
      if (clearedPeerUids.isNotEmpty) {
        setState(() {
          _conversations = [
            for (final c in _conversations)
              clearedPeerUids.contains(c.peerUid)
                  ? LKConversation(
                      peerUid: c.peerUid,
                      peerName: c.peerName,
                      peerAvatar: c.peerAvatar,
                      lastMessage: c.lastMessage,
                      updatedAt: c.updatedAt,
                      unread: 0,
                    )
                  : c,
          ];
          if (!_dmHasMore && failures == 0) {
            _summaryMutationSerial++;
            _summary = _summary.clearDm();
          }
        });
      }
      if (_dmHasMore || failures > 0) {
        await _loadSummary();
      }
      if (!mounted || !_session.isCurrent) return;
      if (failures > 0) {
        showLkError(context, '部分私信标记失败，请重试');
      } else {
        showFloatingPrompt(context, '私信已全部标记为已读');
      }
    } catch (error) {
      if (mounted && _session.isCurrent) showLkError(context, error);
    } finally {
      if (mounted && _session.isCurrent) setState(() => _markingAll = false);
    }
  }

  Future<void> _loadDm({bool loadMore = false, bool force = false}) async {
    if (loadMore) {
      if (_dmLoading || _dmRefreshing || _dmLoadingMore || !_dmHasMore) return;
    } else {
      if ((_dmLoading || _dmRefreshing) && !force) return;
      if (_dmLoadingMore) {
        _dmRequestSerial++;
        _dmLoadingMore = false;
      }
    }
    final request = ++_dmRequestSerial;
    final targetPage = loadMore ? _dmPage + 1 : 1;
    setState(() {
      if (loadMore) {
        _dmLoadingMore = true;
        _dmLoadMoreError = null;
      } else {
        _dmLoading = _conversations.isEmpty;
        _dmRefreshing = _conversations.isNotEmpty;
        _dmError = null;
      }
    });
    try {
      final conversations =
          await LKApi.dmConversations(page: targetPage, pageSize: 20);
      if (!mounted || !_session.isCurrent || request != _dmRequestSerial) {
        return;
      }
      setState(() {
        if (loadMore) {
          final existing = _conversations.map((c) => c.peerUid).toSet();
          final newItems = conversations
              .where((c) => !existing.contains(c.peerUid))
              .toList();
          _conversations = [..._conversations, ...newItems];
          _dmPage = targetPage;
          _dmHasMore = conversations.length >= 20;
        } else {
          _conversations = conversations;
          _dmPage = 1;
          _dmHasMore = conversations.length >= 20;
        }
        _dmError = null;
        _dmLoadMoreError = null;
      });
    } catch (error) {
      if (!mounted || !_session.isCurrent || request != _dmRequestSerial) {
        return;
      }
      if (loadMore) {
        setState(() => _dmLoadMoreError = error);
      } else if (_conversations.isNotEmpty) {
        showLkError(context, error);
      } else {
        setState(() => _dmError = error);
      }
    } finally {
      if (mounted && _session.isCurrent && request == _dmRequestSerial) {
        setState(() {
          _dmLoading = false;
          _dmRefreshing = false;
          _dmLoadingMore = false;
        });
      }
    }
  }

  Future<void> _refreshAll() async {
    if (_refreshingAll) return;
    setState(() => _refreshingAll = true);
    try {
      final activeType = _messageCategories[_activeIndex].type;
      await Future.wait<void>([
        _loadSummary(),
        if (activeType == 'dm' || _conversations.isNotEmpty || _dmError != null)
          _loadDm(force: true),
        for (final cat in _messageCategories)
          if (cat.type != 'dm' &&
              (cat.type == activeType ||
                  (_feeds[cat.type]?.page ?? 0) > 0 ||
                  _feeds[cat.type]?.error != null))
            _loadNotification(cat.type),
      ]);
    } finally {
      if (mounted && _session.isCurrent) {
        setState(() => _refreshingAll = false);
      }
    }
  }

  Future<void> _refreshActive() async {
    final type = _messageCategories[_activeIndex].type;
    if (type == 'dm') {
      await Future.wait<void>([_loadDm(force: true), _loadSummary()]);
    } else {
      await Future.wait<void>([
        _loadNotification(type),
        _loadSummary(),
      ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = _messageCategories[_activeIndex].type;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Flexible(
                child: Text('消息中心', overflow: TextOverflow.ellipsis)),
            if (_summary.unreadCount > 0) ...[
              const SizedBox(width: 8),
              Badge(label: Text('${_summary.unreadCount}')),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: '全部刷新',
            onPressed: _refreshingAll ? null : _refreshAll,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: type == 'dm' ? '私信全部已读' : '通知全部已读',
            onPressed: _markingAll ||
                    (type == 'dm'
                        ? _summary.dmCount == 0 &&
                            !_conversations.any((c) => c.unread > 0)
                        : _summary.countFor(type) == 0)
                ? null
                : () => type == 'dm'
                    ? _markAllDmsRead()
                    : _markAllNotificationsRead(),
            icon: _markingAll
                ? const SizedBox.square(
                    dimension: 20,
                    child: MotionProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.done_all_rounded),
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          padding: EdgeInsets.zero,
          tabs: [for (final category in _messageCategories) _tab(category)],
        ),
      ),
      body: TabBarView(
        controller: _tabs,
        children: [
          for (final category in _messageCategories)
            KeyedSubtree(
              key: ValueKey(category.type),
              child: category.type == 'dm'
                  ? _buildDmBody()
                  : _buildNotificationBody(category.type),
            ),
        ],
      ),
    );
  }

  Widget _tab(_MessageCategory category) {
    final feed = _feeds[category.type];
    final count = category.type == 'dm'
        ? _summary.dmCount
        : (feed?.markedRead == true ? 0 : _summary.countFor(category.type));
    return Tab(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(category.icon, size: 18),
          const SizedBox(width: 5),
          Text(category.label),
          if (count > 0) ...[
            const SizedBox(width: 5),
            Badge(label: Text(count > 99 ? '99+' : '$count')),
          ],
        ],
      ),
    );
  }

  Widget _buildNotificationBody(String type) {
    final feed = _feeds[type]!;
    if (feed.loading && feed.items.isEmpty) {
      return MotionRefreshIndicator(
        onRefresh: _refreshActive,
        child: const ScrollableStatus(child: LkLoadingIndicator()),
      );
    }
    if (feed.error != null && feed.items.isEmpty) {
      return _refreshableState(
        icon: Icons.cloud_off_outlined,
        title: type == 'like' ? '点赞消息刷新失败，请稍后重试' : '消息加载失败',
        detail: feed.error.toString(),
        onRefresh: _refreshActive,
      );
    }
    if (feed.items.isEmpty) {
      return _refreshableState(
        icon: type == 'like'
            ? Icons.favorite_border_rounded
            : Icons.mark_email_read_outlined,
        title: type == 'like'
            ? '暂无点赞消息'
            : '暂时没有${_messageCategories.firstWhere((e) => e.type == type).label}消息',
        onRefresh: _refreshActive,
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.extentAfter < 360 &&
            feed.hasMore &&
            !feed.loading &&
            !feed.refreshing &&
            !feed.loadingMore &&
            feed.loadMoreError == null) {
          unawaited(_loadNotification(type, loadMore: true));
        }
        return false;
      },
      child: MotionRefreshIndicator(
        onRefresh: _refreshActive,
        child: Stack(
          children: [
            ListView.builder(
              key: PageStorageKey<String>('messages-$type'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                  16, 12, 16, MediaQuery.paddingOf(context).bottom + 16),
              itemCount: feed.items.length + 1,
              itemBuilder: (context, index) {
                if (index == feed.items.length) {
                  return _messageFooter(type, feed);
                }
                final item = feed.items[index];
                if (type == 'like' || item.type == 'like') {
                  return _likeMessageCard(item, feed.markedRead);
                }
                return _messageCard(item, feed.markedRead);
              },
            ),
            if (feed.refreshing)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: MotionLinearProgressIndicator(minHeight: 2),
              ),
          ],
        ),
      ),
    );
  }

  Widget _messageFooter(String type, _NotificationFeedData feed) {
    if (feed.loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox.square(
            dimension: 22,
            child: MotionProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (feed.loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _loadNotification(type, loadMore: true),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    if (feed.error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _loadNotification(type),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('刷新失败，点击重试'),
          ),
        ),
      );
    }
    return const SizedBox(height: 8);
  }

  Widget _likeMessageCard(LKMessageItem item, bool categoryMarkedRead) {
    final scheme = Theme.of(context).colorScheme;
    final canOpen = _canOpen(item);

    final targetType = item.targetType.toLowerCase();
    final String targetName;
    if (targetType.contains('paragraph')) {
      targetName = '你的段评';
    } else if (targetType.contains('comment') || targetType.contains('reply')) {
      targetName = '你的评论';
    } else if (targetType.contains('book')) {
      targetName = '你的书评';
    } else if (item.targetDynamicId > 0 && item.targetCommentId == 0) {
      targetName = '你的动态';
    } else if (item.targetCommentId > 0) {
      targetName = '你的评论';
    } else if (item.targetChapterId > 0) {
      targetName = '你的段评';
    } else if (item.targetBookId > 0) {
      targetName = '你的书评';
    } else {
      targetName = '你的内容';
    }

    final users = item.likeUsers;
    final firstUser = users.isNotEmpty ? users.first : null;
    final firstNick = (firstUser?.nickname.isNotEmpty ?? false)
        ? firstUser!.nickname
        : (item.nickname.isNotEmpty
            ? item.nickname
            : (item.sourceName.isNotEmpty ? item.sourceName : '书友'));
    final firstUid = firstUser?.uid ?? (item.uid > 0 ? item.uid : 0);

    final isMulti = users.length > 1 || item.likeCount > 1;
    final count = item.likeCount > users.length ? item.likeCount : users.length;

    final quoteContent = item.quoteText.isNotEmpty
        ? item.quoteText
        : (item.content.isNotEmpty ? item.content : '');

    return Card.filled(
      key: ValueKey<String>(_messageKey(item)),
      color: scheme.surfaceContainerLow,
      margin: const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: canOpen ? () => _openMessage(item) : null,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildLikeAvatars(item),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                WidgetSpan(
                                  alignment: PlaceholderAlignment.middle,
                                  child: GestureDetector(
                                    onTap: firstUid > 0
                                        ? () =>
                                            openUserProfile(context, firstUid)
                                        : null,
                                    child: Text(
                                      firstNick,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  ),
                                ),
                                TextSpan(
                                  text: isMulti
                                      ? ' 等 $count 人赞了$targetName'
                                      : ' 赞了$targetName',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (item.unread && !categoryMarkedRead)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(top: 5, left: 8),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: scheme.primary,
                            ),
                          ),
                      ],
                    ),
                    if (item.time.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        _formatTime(item.time),
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (quoteContent.isNotEmpty ||
                        item.targetBookTitle.isNotEmpty ||
                        item.relatedTitle.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color:
                                scheme.outlineVariant.withValues(alpha: 0.35),
                            width: 0.5,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (item.targetBookTitle.isNotEmpty ||
                                item.relatedTitle.isNotEmpty) ...[
                              Row(
                                children: [
                                  Icon(Icons.auto_stories_outlined,
                                      size: 13, color: scheme.primary),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      item.targetBookTitle.isNotEmpty
                                          ? item.targetBookTitle
                                          : item.relatedTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: scheme.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (quoteContent.isNotEmpty)
                                const SizedBox(height: 4),
                            ],
                            if (quoteContent.isNotEmpty)
                              Text(
                                quoteContent,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: scheme.onSurfaceVariant,
                                  height: 1.35,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (canOpen)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Icon(Icons.chevron_right_rounded,
                      size: 20, color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLikeAvatars(LKMessageItem item) {
    final scheme = Theme.of(context).colorScheme;
    final users = item.likeUsers;

    if (users.isEmpty) {
      final avatar = item.avatar.isNotEmpty ? item.avatar : item.sourceAvatar;
      return CircleAvatar(
        radius: 20,
        backgroundColor: scheme.surfaceContainerHighest,
        backgroundImage: YomiruAvatarCache.providerOrNull(avatar),
        child: YomiruAvatarCache.providerOrNull(avatar) == null
            ? Icon(Icons.favorite_rounded, size: 18, color: scheme.primary)
            : null,
      );
    }

    if (users.length == 1) {
      final u = users.first;
      return GestureDetector(
        onTap: u.uid > 0 ? () => openUserProfile(context, u.uid) : null,
        child: CircleAvatar(
          radius: 20,
          backgroundColor: scheme.surfaceContainerHighest,
          backgroundImage: YomiruAvatarCache.providerOrNull(u.avatar),
          child: YomiruAvatarCache.providerOrNull(u.avatar) == null
              ? Icon(Icons.person_outline,
                  size: 18, color: scheme.onSurfaceVariant)
              : null,
        ),
      );
    }

    final displayUsers = users.take(3).toList(growable: false);
    const avatarRadius = 15.0;
    const overlap = 14.0;
    final totalWidth = (avatarRadius * 2) + (displayUsers.length - 1) * overlap;

    return SizedBox(
      width: totalWidth,
      height: avatarRadius * 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (int i = 0; i < displayUsers.length; i++) ...[
            Positioned(
              left: i * overlap,
              child: GestureDetector(
                onTap: displayUsers[i].uid > 0
                    ? () => openUserProfile(context, displayUsers[i].uid)
                    : null,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: scheme.surface,
                      width: 1.5,
                    ),
                  ),
                  child: CircleAvatar(
                    radius: avatarRadius,
                    backgroundColor: scheme.surfaceContainerHighest,
                    backgroundImage: YomiruAvatarCache.providerOrNull(
                        displayUsers[i].avatar),
                    child: YomiruAvatarCache.providerOrNull(
                                displayUsers[i].avatar) ==
                            null
                        ? Icon(Icons.person_outline,
                            size: 14, color: scheme.onSurfaceVariant)
                        : null,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _messageCard(LKMessageItem item, bool categoryMarkedRead) {
    final scheme = Theme.of(context).colorScheme;
    final actor = item.nickname.isNotEmpty ? item.nickname : item.sourceName;
    final avatar = item.avatar.isNotEmpty ? item.avatar : item.sourceAvatar;
    final canOpen = _canOpen(item);
    return Card.filled(
      key: ValueKey<String>(_messageKey(item)),
      color: scheme.surfaceContainerLow,
      margin: const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: canOpen ? () => _openMessage(item) : null,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: item.uid > 0
                    ? () => openUserProfile(context, item.uid)
                    : null,
                child: CircleAvatar(
                  radius: 21,
                  backgroundColor: scheme.surfaceContainerHighest,
                  backgroundImage: YomiruAvatarCache.providerOrNull(avatar),
                  child: YomiruAvatarCache.providerOrNull(avatar) == null
                      ? Icon(_categoryFor(item.type).icon,
                          size: 21, color: scheme.onSurfaceVariant)
                      : null,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            actor.isEmpty ? item.title : actor,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        if (item.unread && !categoryMarkedRead)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(top: 5, left: 8),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: scheme.primary,
                            ),
                          ),
                      ],
                    ),
                    if (actor.isNotEmpty && item.title.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(item.title,
                          style: TextStyle(
                              fontSize: 13, color: scheme.onSurfaceVariant)),
                    ],
                    if (item.content.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(item.content),
                    ],
                    if (item.quoteText.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          item.quoteText,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                    if (item.relatedTitle.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        item.relatedTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: scheme.primary),
                      ),
                    ],
                    if (item.time.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        _formatTime(item.time),
                        style: TextStyle(
                            fontSize: 11, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
              if (canOpen)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Icon(Icons.chevron_right_rounded,
                      size: 20, color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ),
    );
  }

  bool _canOpen(LKMessageItem item) =>
      item.targetDynamicId > 0 ||
      item.targetBookId > 0 ||
      item.uid > 0 ||
      (item.likeUsers.isNotEmpty && item.likeUsers.first.uid > 0) ||
      item.targetUrl.isNotEmpty ||
      item.contentTargetUrl.isNotEmpty;

  bool _targetsComments(LKMessageItem item) {
    final targetType = item.targetType.toLowerCase();
    return item.targetCommentId > 0 ||
        item.targetReplyId > 0 ||
        item.rootCommentId > 0 ||
        item.type == 'reply' ||
        item.type == 'mention' ||
        targetType.contains('comment') ||
        targetType.contains('reply');
  }

  Future<void> _openMessage(LKMessageItem item) async {
    if (item.targetDynamicId > 0) {
      await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => CommentsPage(
                  dynamicId: item.targetDynamicId,
                )),
      );
      return;
    }
    if (item.targetBookId > 0) {
      final targetType = item.targetType.toLowerCase();
      if (item.targetChapterId > 0 &&
          (targetType.contains('paragraph') || !_targetsComments(item))) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ReaderPage(
              bookId: item.targetBookId,
              bookTitle: item.targetBookTitle.isNotEmpty
                  ? item.targetBookTitle
                  : item.relatedTitle,
              chapterId: item.targetChapterId,
              chapterTitle: item.title,
              volumeId: item.targetVolumeId,
            ),
          ),
        );
        return;
      }
      if (_targetsComments(item)) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => CommentsPage(
              bookId: item.targetBookId,
              bookTitle: item.targetBookTitle.isNotEmpty
                  ? item.targetBookTitle
                  : item.relatedTitle,
              volumeId: item.targetVolumeId,
            ),
          ),
        );
        return;
      }
      if (item.targetChapterId > 0) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ReaderPage(
              bookId: item.targetBookId,
              bookTitle: item.targetBookTitle.isNotEmpty
                  ? item.targetBookTitle
                  : item.relatedTitle,
              chapterId: item.targetChapterId,
              chapterTitle: item.title,
              volumeId: item.targetVolumeId,
            ),
          ),
        );
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => BookDetailPage(bookId: item.targetBookId)),
      );
      return;
    }
    final targetUid = item.uid > 0
        ? item.uid
        : (item.likeUsers.isNotEmpty ? item.likeUsers.first.uid : 0);
    if (targetUid > 0) {
      openUserProfile(context, targetUid);
      return;
    }
    final raw = item.contentTargetUrl.isNotEmpty
        ? item.contentTargetUrl
        : item.targetUrl;
    final uri = Uri.tryParse(
        raw.startsWith('/') ? 'https://www.lightnovel.fun$raw' : raw);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) showLkError(context, '无法打开消息链接');
    }
  }

  Widget _buildDmBody() {
    if (_dmLoading && _conversations.isEmpty) {
      return MotionRefreshIndicator(
        onRefresh: _refreshActive,
        child: const ScrollableStatus(child: LkLoadingIndicator()),
      );
    }
    if (_dmError != null && _conversations.isEmpty) {
      return _refreshableState(
        icon: Icons.cloud_off_outlined,
        title: '私信加载失败',
        detail: _dmError.toString(),
        onRefresh: _refreshActive,
      );
    }
    if (_conversations.isEmpty) {
      return _refreshableState(
        icon: Icons.mark_email_read_outlined,
        title: '暂时没有私信',
        onRefresh: _refreshActive,
      );
    }
    final showFooter = _dmHasMore || _dmLoadingMore || _dmLoadMoreError != null;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.extentAfter < 360 &&
            _dmHasMore &&
            !_dmLoading &&
            !_dmRefreshing &&
            !_dmLoadingMore &&
            _dmLoadMoreError == null) {
          unawaited(_loadDm(loadMore: true));
        }
        return false;
      },
      child: MotionRefreshIndicator(
        onRefresh: _refreshActive,
        child: Stack(
          children: [
            ListView.builder(
              key: const PageStorageKey<String>('messages-dm'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                  16, 12, 16, MediaQuery.paddingOf(context).bottom + 16),
              itemCount: _conversations.length + (showFooter ? 1 : 0),
              itemBuilder: (context, index) {
                if (index == _conversations.length) {
                  return _dmFooter();
                }
                return _conversationCard(_conversations[index]);
              },
            ),
            if (_dmRefreshing)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: MotionLinearProgressIndicator(minHeight: 2),
              ),
          ],
        ),
      ),
    );
  }

  Widget _dmFooter() {
    if (_dmLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox.square(
            dimension: 22,
            child: MotionProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_dmLoadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _loadDm(loadMore: true),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    return const SizedBox(height: 8);
  }

  Widget _conversationCard(LKConversation conversation) {
    final scheme = Theme.of(context).colorScheme;
    return Card.filled(
      color: scheme.surfaceContainerLow,
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          if (conversation.unread > 0) {
            setState(() {
              _summary = _summary.clearDm(conversation.unread);
              _conversations = [
                for (final c in _conversations)
                  if (c.peerUid == conversation.peerUid)
                    LKConversation(
                      peerUid: c.peerUid,
                      peerName: c.peerName,
                      peerAvatar: c.peerAvatar,
                      lastMessage: c.lastMessage,
                      updatedAt: c.updatedAt,
                      unread: 0,
                    )
                  else
                    c,
              ];
            });
          }
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => DMChatPage(
                peerUid: conversation.peerUid,
                peerName: conversation.peerName,
              ),
            ),
          );
          if (!mounted || !_session.isCurrent) return;
          await Future.wait<void>([_loadDm(), _loadSummary()]);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              GestureDetector(
                onTap: conversation.peerUid > 0
                    ? () => openUserProfile(context, conversation.peerUid)
                    : null,
                child: CircleAvatar(
                  backgroundColor: scheme.surfaceContainerHighest,
                  backgroundImage:
                      YomiruAvatarCache.providerOrNull(conversation.peerAvatar),
                  child: YomiruAvatarCache.providerOrNull(
                              conversation.peerAvatar) ==
                          null
                      ? Icon(Icons.person_outline,
                          color: scheme.onSurfaceVariant)
                      : null,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LayoutBuilder(builder: (context, constraints) {
                      return Row(
                        children: [
                          Expanded(
                            child: Text(
                              conversation.peerName.isEmpty
                                  ? '用户 ${conversation.peerUid}'
                                  : conversation.peerName,
                              style: Theme.of(context).textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (conversation.updatedAt.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                  maxWidth: constraints.maxWidth * .5),
                              child: Text(
                                _formatTime(conversation.updatedAt),
                                textScaler: MediaQuery.textScalerOf(context)
                                    .clamp(maxScaleFactor: 1.4),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.end,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ],
                      );
                    }),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            conversation.lastMessage.isEmpty
                                ? '暂无消息内容'
                                : conversation.lastMessage,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                        if (conversation.unread > 0) ...[
                          const SizedBox(width: 8),
                          Badge(
                            label: Text(
                              conversation.unread > 99
                                  ? '99+'
                                  : '${conversation.unread}',
                            ),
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
      ),
    );
  }

  Widget _refreshableState({
    required IconData icon,
    required String title,
    String? detail,
    required Future<void> Function() onRefresh,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return MotionRefreshIndicator(
      onRefresh: onRefresh,
      child: LayoutBuilder(
        builder: (context, constraints) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: constraints.maxHeight,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 42, color: scheme.onSurfaceVariant),
                      const SizedBox(height: 12),
                      Text(title, style: const TextStyle(fontSize: 16)),
                      if (detail != null && detail.isNotEmpty) ...[
                        const SizedBox(height: 7),
                        Text(
                          detail,
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                      ],
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: onRefresh,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('刷新'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  _MessageCategory _categoryFor(String type) => _messageCategories.firstWhere(
        (category) => category.type == type,
        orElse: () => _messageCategories[4],
      );

  String _formatTime(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    final number = int.tryParse(value);
    final date = number == null
        ? DateTime.tryParse(value.replaceFirst(' ', 'T'))
        : DateTime.fromMillisecondsSinceEpoch(
            number > 20000000000 ? number : number * 1000);
    if (date == null) return value.replaceFirst('T', ' ').split('.').first;
    final local = date.toLocal();
    final now = DateTime.now();
    String two(int number) => number.toString().padLeft(2, '0');
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return '${two(local.hour)}:${two(local.minute)}';
    }
    if (local.year == now.year) {
      return '${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
    }
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }
}
