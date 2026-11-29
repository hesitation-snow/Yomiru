import '../services/app_motion.dart';
import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/lk_api.dart';
import '../api/lk_client.dart';
import '../api/models.dart';
import '../api/store.dart';
import '../services/avatar_cache.dart';
import '../widgets/filtered_list_continuation.dart';
import '../services/emoji_catalog.dart';
import '../widgets/common.dart';
import '../widgets/content_state_view.dart';
import '../widgets/emoji_text.dart';
import '../widgets/m3_controls.dart';
import '../widgets/m3_menu_sheet.dart';
import '../widgets/scrollable_status.dart';
import 'book_detail_page.dart';
import 'dm_chat_page.dart';
import 'media_viewer_page.dart';
import 'comments_page.dart';

Future<void> openUserProfile(BuildContext context, int uid) async {
  if (uid <= 0) return;
  await Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => UserProfilePage(uid: uid)),
  );
}

class UserProfilePage extends StatefulWidget {
  final int uid;

  const UserProfilePage({super.key, required this.uid});

  @override
  State<UserProfilePage> createState() => _UserProfilePageState();
}

class _UserProfilePageState extends State<UserProfilePage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  LKPublicUserPage? _home;
  Map<int, List<LKMedal>> _globalMedals = const {};
  Map<String, String> _emojiUrls = YomiruEmojiCatalog.urls;
  LKPublicBookshelfPage? _bookshelf;
  final _dynamics = <LKDynamicItem>[];
  String _dynamicCursor = '';
  bool _dynamicLoading = false;
  bool _refreshing = false;
  bool _publicationLoading = false;
  bool _bookshelfLoading = false;
  bool _dynamicHasMore = true;
  bool _followed = false;
  bool _followBusy = false;
  int _followersCount = 0;
  String? _error;
  String? _dynamicError;
  String? _bookshelfError;
  int _homeLoadSerial = 0;
  int _relationRevision = 0;
  int _dynamicLoadSerial = 0;
  int _bookshelfLoadSerial = 0;
  final Set<int> _likePending = {};
  final Set<int> _favoritePending = {};
  final Set<int> _deletePending = {};
  final Map<int, bool> _likeOverrides = {};
  final Map<int, bool> _favoriteOverrides = {};
  String? _publicationError;

  @override
  void initState() {
    super.initState();
    _tabs = MotionTabController(length: 3, vsync: this);
    _tabs.addListener(_onTabChanged);
    LKClient.followChanged.addListener(_onFollowChanged);
    LKClient.sessionRev.addListener(_onSessionChanged);
    LKClient.dynamicDeleted.addListener(_onDynamicDeleted);
    LKClient.dynamicCommentCountChanged
        .addListener(_onDynamicCommentCountChanged);
    LKStore.braveBookRevision.addListener(_onHideBraveRev);
    _loadGlobalMedals();
    _loadEmojis();
    _loadInitial();
  }

  @override
  void dispose() {
    LKClient.followChanged.removeListener(_onFollowChanged);
    LKClient.sessionRev.removeListener(_onSessionChanged);
    LKClient.dynamicDeleted.removeListener(_onDynamicDeleted);
    LKClient.dynamicCommentCountChanged
        .removeListener(_onDynamicCommentCountChanged);
    LKStore.braveBookRevision.removeListener(_onHideBraveRev);
    _tabs
      ..removeListener(_onTabChanged)
      ..dispose();
    super.dispose();
  }

  void _onHideBraveRev() {
    if (mounted) setState(() {});
  }

  void _onSessionChanged() {
    _dynamicLoadSerial++;
    _bookshelfLoadSerial++;
    _likePending.clear();
    _favoritePending.clear();
    _deletePending.clear();
    _likeOverrides.clear();
    _favoriteOverrides.clear();
    setState(() {
      _followed = false;
      _followBusy = false;
      _home = null;
      _bookshelf = null;
      _error = null;
      _dynamicError = null;
      _bookshelfError = null;
      _publicationError = null;
      _refreshing = false;
      _dynamicLoading = _bookshelfLoading = _publicationLoading = false;
      _dynamicCursor = '';
      _dynamicHasMore = true;
      _dynamics.clear();
    });
    unawaited(_loadInitial(forceRefresh: true));
  }

  void _onFollowChanged() {
    final change = LKClient.followChanged.value;
    if (!mounted ||
        _followBusy ||
        change == null ||
        change.viewerUid != LKClient.shared.session.uid ||
        change.targetUid != widget.uid) {
      return;
    }
    _relationRevision++;
    setState(() {
      if (_followed != change.followed) {
        _followersCount =
            (_followersCount + (change.followed ? 1 : -1)).clamp(0, 1 << 31);
      }
      _followed = change.followed;
    });
  }

  void _onTabChanged() {
    if (_tabs.indexIsChanging || _tabs.index != 0 || _dynamics.isNotEmpty) {
      return;
    }
    _loadDynamics();
  }

  Future<void> _loadGlobalMedals() async {
    final cached = await LKStore.cachedGlobalMedals();
    if (!mounted || cached.isEmpty) return;
    setState(() => _globalMedals = cached);
  }

  Future<void> _loadEmojis() async {
    try {
      await YomiruEmojiCatalog.load();
      if (mounted) setState(() => _emojiUrls = YomiruEmojiCatalog.urls);
    } catch (_) {
    }
  }

  Future<void> _loadInitial({bool forceRefresh = false}) async {
    final request = ++_homeLoadSerial;
    final relationRevision = _relationRevision;
    final hasHome = _home != null;
    if (mounted) {
      setState(() {
        _error = null;
        _publicationError = null;
        _publicationLoading = false;
        if (hasHome) _refreshing = true;
      });
    }
    final dynamicsFuture = _loadDynamics(forceRefresh: forceRefresh);
    try {
      final home = await LKApi.publicUserHome(widget.uid, 1,
          pageSize: 20, forceRefresh: forceRefresh);
      if (!mounted || request != _homeLoadSerial) return;
      setState(() {
        _home = home;
        if (relationRevision == _relationRevision) {
          _followed = home.profile.followed;
          _followersCount = home.profile.followersCount;
        }
        _error = null;
        if (home.profile.publicBookshelf) {
          _bookshelfLoading = true;
          _bookshelfError = null;
        } else {
          _bookshelf = null;
          _bookshelfLoading = false;
        }
      });
      if (mounted) {
        YomiruAvatarCache.precache(context, [home.profile.avatar]);
      }
      if (home.profile.medals.isNotEmpty) {
        unawaited(LKStore.cacheGlobalMedals({
          home.profile.uid > 0 ? home.profile.uid : widget.uid:
              home.profile.medals,
        }));
      }
      final pending = <Future<void>>[dynamicsFuture];
      if (home.profile.publicBookshelf) {
        pending.add(_loadInitialBookshelf(forceRefresh: forceRefresh));
      }
      await Future.wait(pending);
    } catch (e) {
      await dynamicsFuture;
      if (mounted && request == _homeLoadSerial) {
        if (_home == null) {
          setState(() => _error = '用户主页加载失败，请点击重试');
        } else {
          showLkError(context, e);
        }
      }
    } finally {
      if (mounted && request == _homeLoadSerial) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _loadInitialBookshelf({bool forceRefresh = false}) async {
    final request = ++_bookshelfLoadSerial;
    if (mounted) {
      setState(() {
        _bookshelfLoading = true;
        _bookshelfError = null;
      });
    }
    try {
      final bookshelf = await LKApi.publicUserBookshelf(widget.uid, 1,
          pageSize: 20, forceRefresh: forceRefresh);
      if (!mounted || request != _bookshelfLoadSerial) return;
      setState(() {
        _bookshelf = bookshelf;
        _bookshelfError = null;
      });
    } catch (_) {
      if (mounted && request == _bookshelfLoadSerial) {
        setState(() => _bookshelfError = '书架无法加载，请点击重试');
      }
    } finally {
      if (mounted && request == _bookshelfLoadSerial) {
        setState(() => _bookshelfLoading = false);
      }
    }
  }

  Future<void> _loadDynamics(
      {bool append = false, bool forceRefresh = false}) async {
    if ((_dynamicLoading && !forceRefresh) || append && !_dynamicHasMore) {
      return;
    }
    final request = ++_dynamicLoadSerial;
    if (mounted) {
      setState(() {
        _dynamicLoading = true;
        if (!append) _dynamicError = null;
      });
    }
    try {
      final result = await LKApi.publicUserDynamics(
        widget.uid,
        cursor: append ? _dynamicCursor : '',
        pageSize: 20,
        forceRefresh: forceRefresh,
      );
      if (!mounted || request != _dynamicLoadSerial) return;
      YomiruAvatarCache.precache(
          context, result.items.map((item) => item.avatar));
      setState(() {
        if (!append) {
          _dynamics
            ..clear()
            ..addAll(result.items);
        } else {
          final seen = _dynamics
              .where((item) => item.dynamicId > 0)
              .map((item) => item.dynamicId)
              .toSet();
          for (final item in result.items) {
            if (item.dynamicId <= 0 || seen.add(item.dynamicId)) {
              _dynamics.add(item);
            }
          }
        }
        _dynamicCursor = result.cursor;
        _dynamicHasMore = result.hasMore;
        _dynamicError = null;
      });
    } catch (_) {
      if (mounted && request == _dynamicLoadSerial) {
        if (!append && _dynamics.isNotEmpty) {
          showLkError(context, '动态刷新失败，请重试');
        } else {
          setState(() => _dynamicError = '动态无法加载，请点击重试');
        }
      }
    } finally {
      if (mounted && request == _dynamicLoadSerial) {
        setState(() => _dynamicLoading = false);
      }
    }
  }

  Future<void> _loadMorePublications() async {
    final home = _home;
    final request = _homeLoadSerial;
    if (home == null || _publicationLoading || !home.hasMore) return;
    setState(() => _publicationLoading = true);
    try {
      final next = await LKApi.publicUserHome(widget.uid, home.page + 1,
          pageSize: home.pageSize);
      if (!mounted || request != _homeLoadSerial) return;
      setState(() {
        _home = LKPublicUserPage(
          profile: home.profile,
          publications: [...home.publications, ...next.publications],
          page: next.page,
          pageSize: next.pageSize,
          total: next.total,
          hasMore: next.hasMore,
        );
      });
      _publicationError = null;
    } catch (_) {
      if (mounted && request == _homeLoadSerial) {
        setState(() => _publicationError = '作品无法加载，请点击重试');
      }
    } finally {
      if (mounted && request == _homeLoadSerial) {
        setState(() => _publicationLoading = false);
      }
    }
  }

  Future<void> _loadMoreBookshelf() async {
    final bookshelf = _bookshelf;
    final request = _bookshelfLoadSerial;
    if (bookshelf == null || _bookshelfLoading || !bookshelf.hasMore) return;
    setState(() => _bookshelfLoading = true);
    try {
      final next = await LKApi.publicUserBookshelf(
          widget.uid, bookshelf.page + 1,
          pageSize: bookshelf.pageSize);
      if (!mounted || request != _bookshelfLoadSerial) return;
      setState(() {
        _bookshelf = LKPublicBookshelfPage(
          visible: bookshelf.visible,
          books: [...bookshelf.books, ...next.books],
          page: next.page,
          pageSize: next.pageSize,
          total: next.total,
          hasMore: next.hasMore,
        );
        _bookshelfError = null;
      });
    } catch (_) {
      if (mounted && request == _bookshelfLoadSerial) {
        setState(() => _bookshelfError = '书架无法加载，请点击重试');
      }
    } finally {
      if (mounted && request == _bookshelfLoadSerial) {
        setState(() => _bookshelfLoading = false);
      }
    }
  }

  Future<void> _refresh() async {
    _bookshelfError = null;
    await _loadInitial(forceRefresh: true);
  }

  bool _canShowActions(LKPublicUserProfile profile) {
    final session = LKClient.shared.session;
    final targetUid = profile.uid > 0 ? profile.uid : widget.uid;
    return targetUid > 0 && targetUid != session.uid && !profile.isSelf;
  }

  Future<void> _toggleFollow() async {
    if (_followBusy) return;
    if (!LKClient.shared.session.isLoggedIn) {
      showFloatingPrompt(context, '请先登录');
      return;
    }
    final profile = _home?.profile;
    if (profile == null) return;
    final targetUid = profile.uid > 0 ? profile.uid : widget.uid;
    final follow = !_followed;
    if (!follow) {
      final confirmed =
          await confirmUnfollowUser(context, nickname: profile.nickname);
      if (!confirmed || !mounted) return;
    }
    final revision = LKClient.sessionRev.value;
    _relationRevision++;
    setState(() => _followBusy = true);
    try {
      await LKApi.toggleFollow(targetUid, follow);
      if (!mounted || revision != LKClient.sessionRev.value) return;
      setState(() {
        _followed = follow;
        _followersCount =
            (_followersCount + (follow ? 1 : -1)).clamp(0, 1 << 31);
      });
      showFloatingPrompt(context, follow ? '已关注' : '已取消关注');
    } catch (e) {
      if (mounted && revision == LKClient.sessionRev.value) {
        showLkError(context, '操作失败：$e');
      }
    } finally {
      if (mounted && revision == LKClient.sessionRev.value) {
        setState(() => _followBusy = false);
      }
    }
  }

  void _openDm(LKPublicUserProfile profile) {
    if (!LKClient.shared.session.isLoggedIn) {
      showFloatingPrompt(context, '请先登录');
      return;
    }
    final targetUid = profile.uid > 0 ? profile.uid : widget.uid;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DMChatPage(
          peerUid: targetUid,
          peerName:
              profile.nickname.isEmpty ? '用户 $targetUid' : profile.nickname,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_home == null && _error == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('个人主页')),
        body: const Center(child: LkLoadingIndicator()),
      );
    }
    if (_home == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('个人主页')),
        body: ContentStateView(
          message: _error ?? '个人主页加载失败，请重试',
          onRetry: _loadInitial,
        ),
      );
    }
    final profile = _home!.profile;
    return Scaffold(
      appBar: AppBar(
        title: const Text('个人主页'),
      ),
      body: MotionRefreshIndicator(
        notificationPredicate: (n) => n.depth == 2 || n.depth == 0,
        onRefresh: _refresh,
        child: Stack(
          children: [
            NestedScrollView(
              headerSliverBuilder: (context, _) => [
                SliverToBoxAdapter(child: _buildProfileHeader(profile)),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _ProfileTabsHeader(
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    tabBar: TabBar(
                      controller: _tabs,
                      dividerHeight: 0,
                      tabs: const [
                        Tab(text: '动态'),
                        Tab(text: '公开发布'),
                        Tab(text: '公开书架'),
                      ],
                    ),
                  ),
                ),
              ],
              body: TabBarView(
                physics: AppMotion.isDisabled(context)
                    ? const NeverScrollableScrollPhysics()
                    : null,
                controller: _tabs,
                children: [
                  _buildDynamicTab(),
                  _buildPublicationTab(),
                  _buildBookshelfTab(),
                ],
              ),
            ),
            if (_refreshing)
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

  Widget _buildProfileHeader(LKPublicUserProfile profile) {
    final scheme = Theme.of(context).colorScheme;
    final avatar = profile.avatar;
    final medals = (profile.medals.isNotEmpty
            ? profile.medals
            : (_globalMedals[profile.uid > 0 ? profile.uid : widget.uid] ??
                const <LKMedal>[]))
        .take(5)
        .toList();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 32,
                  backgroundColor: scheme.surfaceContainerHighest,
                  backgroundImage: YomiruAvatarCache.providerOrNull(avatar),
                  child: YomiruAvatarCache.providerOrNull(avatar) == null
                      ? Icon(Icons.person,
                          size: 32, color: scheme.onSurfaceVariant)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile.nickname.isEmpty ? '未知用户' : profile.nickname,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: scheme.onSurface,
                            fontSize: 20,
                            fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text('UID: ${profile.uid > 0 ? profile.uid : widget.uid}',
                          style: TextStyle(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                if (_canShowActions(profile)) ...[
                  const SizedBox(width: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: _followed ? '取消关注' : '关注',
                        visualDensity: VisualDensity.compact,
                        onPressed: _followBusy ? null : _toggleFollow,
                        icon: _followBusy
                            ? const SizedBox.square(
                                dimension: 18,
                                child: MotionProgressIndicator(strokeWidth: 2),
                              )
                            : Icon(
                                _followed
                                    ? Icons.how_to_reg_rounded
                                    : Icons.person_add_alt_1_outlined,
                                color: _followed
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                      ),
                      IconButton(
                        tooltip: '私信',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openDm(profile),
                        icon: Icon(
                          Icons.mail_outline_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _heroChip(
                        profile.levelName.isEmpty ? '用户' : profile.levelName),
                    if (profile.isBrave) ...[
                      const SizedBox(width: 6),
                      _heroChip('勇者'),
                    ],
                    for (final medal in medals) ...[
                      const SizedBox(width: 6),
                      Tooltip(
                        message: medal.name,
                        child: GestureDetector(
                          onTap: () => _showMedalName(medal.name),
                          child: CircleAvatar(
                            radius: 16,
                            backgroundColor: scheme.surfaceContainerHighest,
                            backgroundImage:
                                YomiruMedalCache.providerOrNull(medal.image),
                            child:
                                YomiruMedalCache.providerOrNull(medal.image) ==
                                        null
                                    ? Icon(Icons.military_tech,
                                        size: 18,
                                        color: scheme.onSurfaceVariant)
                                    : null,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (profile.signature.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(profile.signature,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                _stat('粉丝', _followersCount),
                _stat('关注', profile.followingCount),
                _stat('发布', profile.postCount),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showMedalName(String name) {
    showFloatingPrompt(context, name.isEmpty ? '未知勋章' : name);
  }

  Widget _heroChip(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(text,
            style: TextStyle(
                color: Theme.of(context).colorScheme.onPrimaryContainer,
                fontSize: 12)),
      );

  Widget _stat(String label, int value) => Expanded(
        child: Column(
          children: [
            Text('$value',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ),
      );

  Widget _buildDynamicTab() {
    if (_dynamicLoading && _dynamics.isEmpty) {
      return const ScrollableStatus(child: LkLoadingIndicator());
    }
    return ValueListenableBuilder<bool>(
      valueListenable: LKStore.hideBraveBooks,
      builder: (context, hideBrave, _) {
        final visibleDynamics = hideBrave
            ? _dynamics
                .where((d) =>
                    d.bookId <= 0 ||
                    !(d.bookMarkedBrave || LKStore.isBraveBook(d.bookId)))
                .toList()
            : _dynamics;
        return visibleDynamics.isEmpty
            ? _filteredList(
                hideBrave && _dynamics.isNotEmpty
                    ? '已按设置隐藏勇者相关动态'
                    : (_dynamicError ?? '暂无公开动态'),
                hasMore: _dynamicHasMore,
                loading: _dynamicLoading || _refreshing,
                pageKey: _dynamicCursor,
                error: _dynamicError,
                onLoadMore: () => _loadDynamics(append: true))
            : ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.only(
                    top: 8, bottom: 16 + MediaQuery.paddingOf(context).bottom),
                itemCount: visibleDynamics.length + (_dynamicHasMore ? 1 : 0),
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, index) {
                  if (index == visibleDynamics.length) {
                    return ListContinuation(
                        pageKey: _dynamicCursor,
                        loading: _dynamicLoading || _refreshing,
                        error: _dynamicError,
                        onLoadMore: () => _loadDynamics(append: true));
                  }
                  return _dynamicTile(visibleDynamics[index]);
                },
              );
      },
    );
  }

  Widget _dynamicTile(LKDynamicItem item) {
    final hasBook = item.bookId > 0 && item.bookTitle.isNotEmpty;
    final medals = item.authorMedals.isNotEmpty
        ? item.authorMedals
        : (_globalMedals[item.authorUid] ?? const <LKMedal>[]);
    final canOpenAuthor =
        item.authorUid > 0 && item.authorUid != widget.uid;
    final liked = _likeOverrides[item.dynamicId] ?? item.liked;
    final likeCount = item.likeCount +
        (liked == item.liked ? 0 : (liked ? 1 : -1));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: item.dynamicId > 0
              ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CommentsPage(
                        dynamicId: item.dynamicId,
                        dynamicPreview: item,
                      ),
                    ),
                  )
              : null,
          onLongPress:
              item.dynamicId > 0 ? () => _showDynamicActions(item) : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      onTap: canOpenAuthor
                          ? () => openUserProfile(context, item.authorUid)
                          : null,
                      child: CircleAvatar(
                        radius: 16,
                        backgroundImage:
                            YomiruAvatarCache.providerOrNull(item.avatar),
                        child: YomiruAvatarCache.providerOrNull(item.avatar) ==
                                null
                            ? const Icon(Icons.person, size: 18)
                            : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        spacing: 5,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          GestureDetector(
                            onTap: canOpenAuthor
                                ? () => openUserProfile(context, item.authorUid)
                                : null,
                            child: Text(
                              item.nickname.isEmpty
                                  ? '用户 ${item.authorUid}'
                                  : item.nickname,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontSize: 13),
                            ),
                          ),
                          ...medals.take(5).map(
                                (medal) => Tooltip(
                                  message: medal.name,
                                  child: GestureDetector(
                                    onTap: () => _showMedalName(medal.name),
                                    child: CircleAvatar(
                                      radius: 10,
                                      backgroundColor: Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerHighest,
                                      backgroundImage:
                                          YomiruMedalCache.providerOrNull(
                                              medal.image),
                                      child: YomiruMedalCache.providerOrNull(
                                                  medal.image) ==
                                              null
                                          ? const Icon(Icons.military_tech,
                                              size: 12)
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                          if (item.eventType.isNotEmpty)
                            _eventChip(_eventLabel(item.eventType)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (item.title.trim().isNotEmpty &&
                    item.summary.trim().isNotEmpty &&
                    item.title.trim() != item.summary.trim()) ...[
                  Text(
                    item.title,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                if (item.topicTags.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final tag in item.topicTags)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1),
                          child: Text(
                            '# ${tag.name}',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: Theme.of(context).colorScheme.primary,
                              height: 1.3,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                ],
                if (item.displayContent.isNotEmpty)
                  LkEmojiText(
                    text: item.displayContent,
                    emojiUrls: _emojiUrls,
                  ),
                if (hasBook)
                  InkWell(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => BookDetailPage(bookId: item.bookId)),
                    ),
                    child: Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        children: [
                          CoverImage(
                              url: item.bookCover,
                              bookId: item.bookId,
                              width: 40,
                              height: 53,
                              showPeekButton: false,
                              isBrave: item.bookMarkedBrave ||
                                  LKStore.isBraveBook(item.bookId)),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Text(item.bookTitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600))),
                        ],
                      ),
                    ),
                  ),
                _mediaGallery(item.media),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text('赞 ${likeCount.clamp(0, 1 << 30)} · 评论 ${item.commentCount}',
                        style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                    const Spacer(),
                    Text(_shortTime(item.time),
                        style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _onDynamicDeleted() {
    final event = LKClient.dynamicDeleted.value;
    if (event == null || !mounted) return;
    if (!_dynamics.any((e) => e.dynamicId == event.dynamicId)) return;
    setState(() {
      _dynamics.removeWhere((e) => e.dynamicId == event.dynamicId);
      _likeOverrides.remove(event.dynamicId);
      _favoriteOverrides.remove(event.dynamicId);
    });
  }

  void _onDynamicCommentCountChanged() {
    final event = LKClient.dynamicCommentCountChanged.value;
    if (event == null || !mounted) return;
    final index = _dynamics.indexWhere((e) => e.dynamicId == event.dynamicId);
    if (index < 0) return;
    setState(() {
      final item = _dynamics[index];
      _dynamics[index] = item.copyWith(
        commentCount: (item.commentCount + event.delta).clamp(0, 1 << 30),
      );
    });
  }

  bool _canDeleteDynamic(LKDynamicItem d) {
    final uid = LKClient.shared.session.uid;
    if (!LKClient.shared.session.isLoggedIn || uid <= 0 || d.dynamicId <= 0) {
      return false;
    }
    final ownerUid = d.authorUid > 0 ? d.authorUid : widget.uid;
    return ownerUid == uid;
  }

  Future<void> _confirmAndDeleteDynamic(LKDynamicItem d) async {
    if (d.dynamicId <= 0 || _deletePending.contains(d.dynamicId)) return;
    final ok = await confirmLkDelete(
      context,
      title: '删除动态',
      content: '删除后无法恢复，确定删除这条动态？',
    );
    if (!ok || !mounted) return;
    final rev = LKClient.sessionRev.value;
    final uid = LKClient.shared.session.uid;
    if (!_deletePending.add(d.dynamicId)) return;
    try {
      final deleted = await LKApi.deleteDynamic(d.dynamicId);
      if (!mounted ||
          rev != LKClient.sessionRev.value ||
          uid != LKClient.shared.session.uid) {
        return;
      }
      if (!deleted) {
        showLkError(context, '删除失败，请稍后再试');
        return;
      }
      setState(() {
        _dynamics.removeWhere((e) => e.dynamicId == d.dynamicId);
        _likeOverrides.remove(d.dynamicId);
        _favoriteOverrides.remove(d.dynamicId);
      });
      showLkSnackBar(context, '已删除动态', tone: LkNoticeTone.success);
    } catch (_) {
      if (mounted && rev == LKClient.sessionRev.value) {
        showLkError(context, '删除失败，请稍后再试');
      }
    } finally {
      if (rev == LKClient.sessionRev.value) {
        _deletePending.remove(d.dynamicId);
      }
    }
  }

  void _showDynamicActions(LKDynamicItem d) {
    if (d.dynamicId <= 0) return;
    final loggedIn = LKClient.shared.session.isLoggedIn;
    final liked = _likeOverrides[d.dynamicId] ?? d.liked;
    final favorited = _favoriteOverrides[d.dynamicId] ?? d.favorited;
    showModalBottomSheet<void>(
      sheetAnimationStyle: AppMotion.style(context),
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      isScrollControlled: true,
      builder: (sheetCtx) => M3MenuSheet(
        title: '动态操作',
        icon: Icons.more_horiz_rounded,
        children: [
          M3OptionTile(
            title: '复制动态链接',
            icon: Icons.link_rounded,
            onTap: () async {
              Navigator.pop(sheetCtx);
              await Clipboard.setData(
                  ClipboardData(text: dynamicWebsiteUrl(d.dynamicId)));
              if (mounted) {
                showLkSnackBar(context, '已复制动态链接', tone: LkNoticeTone.success);
              }
            },
          ),
          if (loggedIn) ...[
            M3OptionTile(
              title: liked ? '已点赞（点击取消）' : '点赞此动态',
              icon: liked ? Icons.thumb_up_rounded : Icons.thumb_up_outlined,
              selected: liked,
              onTap: () async {
                Navigator.pop(sheetCtx);
                if (!_likePending.add(d.dynamicId)) return;
                final rev = LKClient.sessionRev.value;
                try {
                  await LKApi.toggleDynamicLike(d.dynamicId, !liked);
                  if (mounted && rev == LKClient.sessionRev.value) {
                    setState(() => _likeOverrides[d.dynamicId] = !liked);
                  }
                } catch (_) {
                  if (mounted && rev == LKClient.sessionRev.value) {
                    showLkError(context, '点赞操作失败，请重试');
                  }
                } finally {
                  if (rev == LKClient.sessionRev.value) {
                    _likePending.remove(d.dynamicId);
                  }
                }
              },
            ),
            M3OptionTile(
              title: favorited ? '已收藏（点击取消）' : '收藏此动态',
              icon: favorited ? Icons.star_rounded : Icons.star_outline_rounded,
              selected: favorited,
              onTap: () async {
                Navigator.pop(sheetCtx);
                if (!_favoritePending.add(d.dynamicId)) return;
                final rev = LKClient.sessionRev.value;
                try {
                  await LKApi.toggleDynamicFavorite(d.dynamicId, !favorited);
                  if (mounted && rev == LKClient.sessionRev.value) {
                    setState(() => _favoriteOverrides[d.dynamicId] = !favorited);
                  }
                } catch (_) {
                  if (mounted && rev == LKClient.sessionRev.value) {
                    showLkError(context, '收藏操作失败，请重试');
                  }
                } finally {
                  if (rev == LKClient.sessionRev.value) {
                    _favoritePending.remove(d.dynamicId);
                  }
                }
              },
            ),
            if (_canDeleteDynamic(d))
              M3OptionTile(
                title: '删除动态',
                icon: Icons.delete_outline_rounded,
                danger: true,
                onTap: () {
                  Navigator.pop(sheetCtx);
                  unawaited(_confirmAndDeleteDynamic(d));
                },
              ),
          ],
        ],
      ),
    );
  }

  Widget _eventChip(String text) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w500,
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
  }

  double _previewRatio(LKDynamicMedia media) {
    if (media.width <= 0 || media.height <= 0) return 1.45;
    return (media.width / media.height).clamp(0.65, 1.8).toDouble();
  }

  Widget _mediaGallery(List<LKDynamicMedia> media) {
    final visible = media.where((item) => item.url.isNotEmpty).toList();
    if (visible.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          Widget image(LKDynamicMedia item, {double? width, double? height}) {
            final scheme = Theme.of(context).colorScheme;
            final isDataSaver = LKStore.dataSaverMode.value;
            return GestureDetector(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => MediaViewerPage(url: item.url)),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: isDataSaver
                    ? Container(
                        width: width,
                        height: height,
                        color: scheme.surfaceContainerHighest
                            .withValues(alpha: 0.5),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.image_outlined,
                                  size: 28, color: scheme.onSurfaceVariant),
                              const SizedBox(height: 4),
                              Text(
                                '流量节省模式\n点击查看大图',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      )
                    : CachedNetworkImage(
                  fadeOutDuration: AppMotion.duration(context, 1000),
                  fadeInDuration: AppMotion.duration(context, 500),
                  imageUrl: item.url,
                  width: width,
                  height: height,
                  memCacheWidth: width == null
                      ? null
                      : imageCacheDimension(context, width),
                  fit: BoxFit.cover,
                  placeholder: (_, __) => ColoredBox(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: const Center(child: LkLoadingIndicator(size: 20)),
                  ),
                  errorWidget: (_, __, ___) => ColoredBox(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    child:
                        const Center(child: Icon(Icons.broken_image_outlined)),
                  ),
                ),
              ),
            );
          }

          if (visible.length == 1) {
            final item = visible.first;
            final height = (constraints.maxWidth / _previewRatio(item))
                .clamp(140.0, 280.0)
                .toDouble();
            return image(item, width: constraints.maxWidth, height: height);
          }
          final size = (constraints.maxWidth - 12) / 3;
          return Wrap(
            spacing: 6,
            runSpacing: 6,
            children: visible
                .map((item) => image(item, width: size, height: size))
                .toList(),
          );
        },
      ),
    );
  }

  String _eventLabel(String value) {
    return dynamicEventLabel(value);
  }

  Widget _buildPublicationTab() {
    return ValueListenableBuilder<bool>(
      valueListenable: LKStore.hideBraveBooks,
      builder: (context, hideBrave, _) {
        final allPublications = _home!.publications;
        final publications = hideBrave
            ? allPublications
                .where((b) => !b.isBrave && !LKStore.isBraveBook(b.bookId))
                .toList()
            : allPublications;
        return publications.isEmpty
            ? _filteredList(
                hideBrave && allPublications.isNotEmpty
                    ? '已按设置隐藏勇者作品'
                    : '暂无公开发布',
                hasMore: _home!.hasMore,
                loading: _publicationLoading,
                pageKey: _home!.page,
                error: _publicationError,
                onLoadMore: _loadMorePublications)
            : ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.only(
                    top: 8, bottom: 16 + MediaQuery.paddingOf(context).bottom),
                itemCount: publications.length + (_home!.hasMore ? 1 : 0),
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, index) {
                  if (index == publications.length) {
                    return ListContinuation(
                        pageKey: _home!.page,
                        loading: _publicationLoading || _refreshing,
                        error: _publicationError,
                        onLoadMore: _loadMorePublications);
                  }
                  return _bookTile(publications[index]);
                },
              );
      },
    );
  }

  Widget _buildBookshelfTab() {
    final shelf = _bookshelf;
    if (_bookshelfLoading && shelf == null) {
      return const ScrollableStatus(child: LkLoadingIndicator());
    }
    if (_bookshelfError != null && shelf == null) {
      return _emptyList(
        _bookshelfError!,
        onRetry: () => _loadInitialBookshelf(forceRefresh: true),
      );
    }
    if (shelf == null || !shelf.visible) {
      return _emptyList('该用户未公开书架');
    }
    return ValueListenableBuilder<bool>(
      valueListenable: LKStore.hideBraveBooks,
      builder: (context, hideBrave, _) {
        final allBooks = shelf.books;
        final books = hideBrave
            ? allBooks
                .where((b) => !b.isBrave && !LKStore.isBraveBook(b.bookId))
                .toList()
            : allBooks;
        return books.isEmpty
            ? _filteredList(
                hideBrave && allBooks.isNotEmpty ? '已按设置隐藏勇者书籍' : '暂无作品',
                hasMore: shelf.hasMore,
                loading: _bookshelfLoading,
                pageKey: shelf.page,
                error: _bookshelfError,
                onLoadMore: _loadMoreBookshelf)
            : ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.only(
                    top: 8, bottom: 16 + MediaQuery.paddingOf(context).bottom),
                itemCount: books.length + (shelf.hasMore ? 1 : 0),
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, index) {
                  if (index == books.length) {
                    return ListContinuation(
                        pageKey: shelf.page,
                        loading: _bookshelfLoading || _refreshing,
                        error: _bookshelfError,
                        onLoadMore: _loadMoreBookshelf);
                  }
                  return _bookTile(books[index]);
                },
              );
      },
    );
  }

  Widget _bookTile(LKPublicBook book) {
    final isBrave = book.isBrave || LKStore.isBraveBook(book.bookId);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          leading: CoverImage(
            key: ValueKey(book.bookId),
            url: book.coverUrl,
            bookId: book.bookId,
            accessStatus: book.accessStatus,
            width: 48,
            height: 64,
            isBrave: isBrave,
            showPeekButton: false,
          ),
          title: Row(
            children: [
              if (isBrave) ...[
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .error
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: Theme.of(context)
                          .colorScheme
                          .error
                          .withValues(alpha: 0.4),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    '勇者',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
              Expanded(
                child: Text(book.title,
                    maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          subtitle: Text(
            [book.typeText, _shortTime(book.updatedAt)]
                .where((e) => e.isNotEmpty)
                .join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: book.bookId > 0
              ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => BookDetailPage(bookId: book.bookId)),
                  )
              : null,
        ),
      ),
    );
  }

  Widget _filteredList(String text,
      {required bool hasMore,
      required bool loading,
      required Object pageKey,
      required VoidCallback onLoadMore,
      String? error}) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        FilteredListContinuation(
          message: text,
          hasMore: hasMore,
          loading: loading,
          pageKey: pageKey,
          error: error,
          onLoadMore: onLoadMore,
        )
      ],
    );
  }

  Widget _emptyList(String text, {VoidCallback? onRetry}) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        ContentStateView(
          message: text,
          icon: onRetry != null
              ? Icons.error_outline_rounded
              : Icons.inbox_outlined,
          onRetry: onRetry,
        ),
      ],
    );
  }

  String _shortTime(String value) {
    if (value.length > 16) return value.substring(0, 16).replaceAll('T', ' ');
    return value;
  }
}

class _ProfileTabsHeader extends SliverPersistentHeaderDelegate {
  final TabBar tabBar;
  final Color backgroundColor;

  const _ProfileTabsHeader({
    required this.tabBar,
    required this.backgroundColor,
  });

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return ColoredBox(color: backgroundColor, child: tabBar);
  }

  @override
  bool shouldRebuild(covariant _ProfileTabsHeader oldDelegate) =>
      oldDelegate.tabBar.controller != tabBar.controller ||
      oldDelegate.backgroundColor != backgroundColor;
}
