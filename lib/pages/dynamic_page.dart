import '../widgets/m3_menu_sheet.dart';
import '../widgets/m3_controls.dart';
import '../services/app_motion.dart';
import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/safe_sliver_masonry_grid.dart';

import '../api/lk_api.dart';
import '../api/lk_client.dart';
import '../api/models.dart';
import '../api/pagination.dart';
import '../api/store.dart';
import '../services/avatar_cache.dart';
import '../services/emoji_catalog.dart';
import '../services/dynamic_like_state.dart';
import '../widgets/common.dart';
import '../widgets/content_state_view.dart';
import '../widgets/emoji_text.dart';
import '../widgets/filtered_list_continuation.dart';
import '../widgets/scrollable_status.dart';
import '../widgets/topic_picker_sheet.dart';
import 'book_detail_page.dart';
import 'dynamic_publish_page.dart';
import 'media_viewer_page.dart';
import 'comments_page.dart';
import 'user_profile_page.dart';

int dynamicFeedColumnCount(Size viewport) {
  final phoneLandscape =
      LKStore.landscapeEnabled.value && viewport.width > viewport.height;
  if ((!phoneLandscape && viewport.shortestSide < 600) ||
      viewport.width < 560) {
    return 1;
  }
  return viewport.width >= 1100 ? 3 : 2;
}

String normalizedDynamicFeedTab(String tab, {required bool loggedIn}) =>
    !loggedIn && tab == 'follow' ? 'mixed' : tab;

({String tab, bool anonymous}) dynamicFeedSource(String tab,
        {required bool loggedIn,
        DynamicFeedMode mode = DynamicFeedMode.anonymousFollow}) =>
    tab == 'mixed' && mode == DynamicFeedMode.legacyMixed
        ? (tab: 'mixed', anonymous: !loggedIn)
        : (
            tab: tab == 'mixed' ? 'follow' : tab,
            anonymous: tab == 'mixed' || !loggedIn
          );

String dynamicFeedCacheVariant(({String tab, bool anonymous}) source) =>
    '${source.anonymous ? 'anonymous' : 'account'}_${source.tab}_v1';

class DynamicPage extends StatefulWidget {
  final bool embedded;
  final ValueListenable<int>? scrollToTopTrigger;
  const DynamicPage({
    super.key,
    this.embedded = false,
    this.scrollToTopTrigger,
  });

  @override
  State<DynamicPage> createState() => _DynamicPageState();
}

class _DynamicPageState extends State<DynamicPage> {
  List<LKDynamicItem> _items = [];
  String _cursor = '';
  int _page = 1;
  bool _hasMore = true;
  bool _loading = false;
  String? _error;
  bool _errorFromAppend = false;
  static final Map<String, _DynamicMemoryEntry> _memoryCache = {};

  bool _refreshing = false;
  String _feedTab = 'mixed';
  String _contentFilter = 'all';
  LKTopicTag? _topicFilter;
  int _requestSerial = 0;
  int _unreadRequestSerial = 0;
  final Map<int, bool> _likeFallback = {};
  final Map<int, bool> _likeActions = {};
  final Set<int> _likePending = {};
  bool _showingCachedFeed = false;
  final Map<int, bool> _favoriteOverrides = {};
  final Set<int> _favoritePending = {};
  final Set<int> _deletePending = {};
  Map<int, List<LKMedal>> _globalMedals = {};
  Map<String, String> _emojiUrls = YomiruEmojiCatalog.urls;
  int _unreadCount = 0;
  final ValueNotifier<double> _topBarFrac = ValueNotifier<double>(1.0);
  final ScrollController _scrollController = ScrollController();
  List<LKDynamicItem> _visibleItems = const [];
  int _layoutVersion = 0;
  double get _topBarFlex =>
      116 +
      (MediaQuery.textScalerOf(context).scale(20) - 20).clamp(0.0, 40.0) +
      (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(0.0, 40.0);

  String _dynamicKey(LKDynamicItem item) {
    if (item.dynamicId > 0) return 'id:${item.dynamicId}';
    return 'fallback:${item.authorUid}:${item.time}:${item.displayContent}';
  }

  int _compareDynamicItems(LKDynamicItem a, LKDynamicItem b) {
    final aTime = _parseDynamicTime(a.time);
    final bTime = _parseDynamicTime(b.time);
    if (aTime == null && bTime == null) {
      final rawOrder = b.time.compareTo(a.time);
      if (rawOrder != 0) return rawOrder;
    } else {
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      final timeOrder = bTime.compareTo(aTime);
      if (timeOrder != 0) return timeOrder;
    }
    return b.dynamicId.compareTo(a.dynamicId);
  }

  bool _dynamicShowsBook(LKDynamicItem item) =>
      item.bookId <= 0 ||
      !(item.bookMarkedBrave || LKStore.isBraveBook(item.bookId));

  void _rebuildVisibleItems() {
    final prevKeys = _visibleItems.map(_dynamicKey).toList(growable: false);
    final hideBrave = LKStore.hideBraveBooks.value;
    final visible = _items.where((item) {
      if (_contentFilter == 'book' && !item.isWorkPost) return false;
      if (_topicFilter != null &&
          !item.topicTags.any((tag) => tag.matches(_topicFilter!))) {
        return false;
      }
      if (hideBrave && !_dynamicShowsBook(item)) return false;
      return true;
    }).toList();
    final indexed = visible.asMap().entries.toList();
    indexed.sort((a, b) {
      final order = _compareDynamicItems(a.value, b.value);
      return order == 0 ? a.key.compareTo(b.key) : order;
    });
    final nextVisible = indexed.map((entry) => entry.value).toList();
    final isPureAppend = nextVisible.length >= prevKeys.length &&
        prevKeys.asMap().entries.every(
            (entry) => _dynamicKey(nextVisible[entry.key]) == entry.value);
    if (!isPureAppend) {
      _layoutVersion++;
    }
    _visibleItems = nextVisible;
  }

  void _onBraveFilterChanged() {
    if (!mounted) return;
    setState(_rebuildVisibleItems);
  }

  @override
  void initState() {
    super.initState();
    LKClient.sessionRev.addListener(_onSessionChanged);
    LKClient.dynamicDeleted.addListener(_onDynamicDeleted);
    LKClient.dynamicCommentCountChanged.addListener(_onDynamicCommentCountChanged);
    LKStore.dynamicFeedMode.addListener(_onFeedSourceChanged);
    LKStore.hideBraveBooks.addListener(_onBraveFilterChanged);
    LKStore.braveBookRevision.addListener(_onBraveFilterChanged);
    widget.scrollToTopTrigger?.addListener(_scrollToTop);
    _hydrateMemorySnapshot(_dynamicCacheKey());
    _loadGlobalMedals();
    _loadEmojis();
    _loadUnread();
    unawaited(_startLoad());
  }

  void _scrollToTop() {
    _topBarFrac.value = 1.0;
    if (_scrollController.hasClients && _scrollController.offset > 0) {
      unawaited(AppMotion.scrollTo(context, _scrollController, 0));
    }
  }

  @override
  void didUpdateWidget(covariant DynamicPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollToTopTrigger != widget.scrollToTopTrigger) {
      oldWidget.scrollToTopTrigger?.removeListener(_scrollToTop);
      widget.scrollToTopTrigger?.addListener(_scrollToTop);
    }
  }

  @override
  void dispose() {
    LKClient.sessionRev.removeListener(_onSessionChanged);
    LKClient.dynamicDeleted.removeListener(_onDynamicDeleted);
    LKClient.dynamicCommentCountChanged
        .removeListener(_onDynamicCommentCountChanged);
    LKStore.dynamicFeedMode.removeListener(_onFeedSourceChanged);
    LKStore.hideBraveBooks.removeListener(_onBraveFilterChanged);
    LKStore.braveBookRevision.removeListener(_onBraveFilterChanged);
    widget.scrollToTopTrigger?.removeListener(_scrollToTop);
    _scrollController.dispose();
    _topBarFrac.dispose();
    super.dispose();
  }

  void _onFeedSourceChanged() {
    if (_feedTab == 'mixed') _onSessionChanged();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    _requestSerial++;
    _unreadRequestSerial++;
    setState(() {
      _feedTab = normalizedDynamicFeedTab(_feedTab,
          loggedIn: LKClient.shared.session.isLoggedIn);
      _favoriteOverrides.clear();
      _favoritePending.clear();
      _deletePending.clear();
      _likeFallback.clear();
      _likeActions.clear();
      _likePending.clear();
      _showingCachedFeed = false;
      _items = [];
      _visibleItems = const [];
      _cursor = '';
      _page = 1;
      _hasMore = true;
      _loading = true;
      _refreshing = false;
      _unreadCount = 0;
      _error = null;
      _errorFromAppend = false;
    });
    unawaited(_startLoad());
    _loadUnread();
  }

  String _dynamicCacheKey({int? uid, String? feedTab}) {
    final source = dynamicFeedSource(feedTab ?? _feedTab,
        loggedIn: LKClient.shared.session.isLoggedIn,
        mode: LKStore.dynamicFeedMode.value);
    return LKStore.pageCacheKey(
      kind: 'dynamic_feed',
      uid: source.anonymous ? 0 : uid ?? LKClient.shared.session.uid,
      variant: dynamicFeedCacheVariant(source),
    );
  }

  void _hydrateMemorySnapshot(String cacheKey) {
    final entry = _memoryCache[cacheKey];
    if (entry == null) return;
    final uid = entry.anonymous ? 0 : LKClient.shared.session.uid;
    final deleteRev = LKClient.dynamicDeleted.value?.rev ?? 0;
    if (!identical(entry.client, LKApi.client) ||
        entry.uid != uid ||
        entry.sessionRev != LKClient.sessionRev.value ||
        entry.cacheEpoch != LKStore.contentCacheEpoch ||
        entry.dynamicDeleteRev != deleteRev ||
        (_topicFilter?.effectiveId ?? 0) != 0) {
      _memoryCache.remove(cacheKey);
      return;
    }
    if (entry.items.isNotEmpty) {
      _items = [...entry.items];
      _cursor = entry.cursor;
      _page = entry.page;
      _hasMore = entry.hasMore;
      _loading = false;
      _error = null;
      _errorFromAppend = false;
      _showingCachedFeed = true;
      _rebuildVisibleItems();
    }
  }

  void _writeMemorySnapshot(
    String cacheKey, {
    required LKClient client,
    required int uid,
    required int sessionRev,
    required int cacheEpoch,
    required bool anonymous,
    required List<LKDynamicItem> items,
    required String cursor,
    required int page,
    required bool hasMore,
  }) {
    if (items.isEmpty) return;
    _memoryCache[cacheKey] = _DynamicMemoryEntry(
      client: client,
      uid: anonymous ? 0 : uid,
      sessionRev: sessionRev,
      cacheEpoch: cacheEpoch,
      dynamicDeleteRev: LKClient.dynamicDeleted.value?.rev ?? 0,
      anonymous: anonymous,
      items: List<LKDynamicItem>.unmodifiable(items),
      cursor: cursor,
      page: page,
      hasMore: hasMore,
    );
  }

  Future<void> _startLoad() async {
    final uid = LKClient.shared.session.uid;
    final rev = LKClient.sessionRev.value;
    final feedTab = _feedTab;
    final cacheKey = _dynamicCacheKey(uid: uid, feedTab: feedTab);
    if (mounted) {
      setState(() {
        if (_items.isEmpty) {
          _loading = true;
        } else {
          _refreshing = true;
        }
      });
    }
    var networkDone = false;
    final networkFuture = _load(
      silent: true,
      singlePage: true,
      onNetworkResolved: () => networkDone = true,
    );
    final results = await Future.wait<Object?>([
      LKStore.cachedDynamicPage(cacheKey),
      DynamicLikeState.load(LKClient.shared.session.isLoggedIn ? uid : 0)
          .catchError((_) => <int, bool>{}),
    ]);
    final cached = results[0] as List<LKDynamicItem>?;
    final likes = results[1] as Map<int, bool>;
    if (!mounted ||
        rev != LKClient.sessionRev.value ||
        uid != LKClient.shared.session.uid ||
        feedTab != _feedTab ||
        cacheKey != _dynamicCacheKey()) {
      await networkFuture;
      return;
    }
    _likeFallback
      ..clear()
      ..addAll(likes);
    if (cached != null && cached.isNotEmpty && _items.isEmpty && !networkDone) {
      setState(() {
        _showingCachedFeed = true;
        _items = [...cached];
        _visibleItems = const [];
        _cursor = '';
        _page = 1;
        _hasMore = true;
        _loading = false;
        _refreshing = true;
        _error = null;
        _rebuildVisibleItems();
      });
    }
    await networkFuture;
  }

  Future<void> _loadUnread() async {
    if (!LKClient.shared.session.isLoggedIn) return;
    final request = ++_unreadRequestSerial;
    final sessionRevision = LKClient.sessionRev.value;
    final securityKey = LKClient.shared.session.securityKey;
    try {
      final data = await LKApi.dynamicUnread();
      final raw = data['unread_count'] ??
          data['unreadCount'] ??
          data['count'] ??
          data['total_unread'];
      final count = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
      if (!mounted ||
          request != _unreadRequestSerial ||
          sessionRevision != LKClient.sessionRev.value ||
          securityKey != LKClient.shared.session.securityKey ||
          !LKClient.shared.session.isLoggedIn) {
        return;
      }
      setState(() => _unreadCount = count.clamp(0, 99));
    } catch (_) {}
  }

  Future<void> _loadGlobalMedals() async {
    final cached = await LKStore.cachedGlobalMedals();
    if (mounted) setState(() => _globalMedals = cached);
  }

  Future<void> _loadEmojis() async {
    try {
      await YomiruEmojiCatalog.load();
      if (mounted) setState(() => _emojiUrls = YomiruEmojiCatalog.urls);
    } catch (_) {
    }
  }

  Future<void> _load({
    bool append = false,
    bool silent = false,
    bool singlePage = false,
    VoidCallback? onNetworkResolved,
  }) async {
    if (append && (_loading || _refreshing || !_hasMore)) return;
    final requestSerial = ++_requestSerial;
    final feedTab = _feedTab;
    final topicTagId = _topicFilter?.effectiveId ?? 0;
    final page = append ? _page + 1 : 1;
    final client = LKApi.client;
    final uid = LKClient.shared.session.uid;
    final rev = LKClient.sessionRev.value;
    final epoch = LKStore.contentCacheEpoch;
    final source = dynamicFeedSource(feedTab,
        loggedIn: LKClient.shared.session.isLoggedIn,
        mode: LKStore.dynamicFeedMode.value);
    final previousCursor = _cursor;
    final cacheKey = _dynamicCacheKey();
    final hasExisting = _items.isNotEmpty;
    if (mounted) {
      setState(() {
        if (append) {
          _loading = true;
          _error = null;
          _errorFromAppend = false;
        } else if (hasExisting) {
          _refreshing = true;
          _error = null;
          _errorFromAppend = false;
        } else {
          _loading = true;
          _error = null;
          _errorFromAppend = false;
        }
      });
    }
    try {
      final refreshKeys = <String>{};
      Future<LoadedPage<LKDynamicItem>> fetchPage(
          int number, String cursor) async {
        final result = await LKApi.dynamicFeedPage(
            tab: source.tab,
            anonymous: source.anonymous,
            cursor: cursor,
            page: number,
            pageSize: 20,
            topicTagId: topicTagId);
        final newKeys = result.items.map(_dynamicKey).toSet();
        final repeated =
            !append && number > 1 && newKeys.difference(refreshKeys).isEmpty;
        refreshKeys.addAll(newKeys);
        return LoadedPage(
            items: result.items,
            page: number,
            hasMore: result.hasMore && !repeated,
            cursor: result.cursor);
      }

      final result = append
          ? await fetchPage(page, previousCursor)
          : singlePage
              ? await fetchPage(1, '')
              : await refreshPageWindow(
                  loadPage: fetchPage,
                  keyOf: _dynamicKey,
                  targetItems: _items.length.clamp(0, 100),
                  isCurrent: () =>
                      mounted &&
                      requestSerial == _requestSerial &&
                      topicTagId == (_topicFilter?.effectiveId ?? 0),
                );
      if (!mounted ||
          requestSerial != _requestSerial ||
          feedTab != _feedTab ||
          topicTagId != (_topicFilter?.effectiveId ?? 0)) {
        return;
      }
      onNetworkResolved?.call();
      final medalUpdates = <int, List<LKMedal>>{};
      for (final item in result.items) {
        if (item.authorUid > 0 && item.authorMedals.isNotEmpty) {
          medalUpdates[item.authorUid] = item.authorMedals;
        }
      }
      YomiruAvatarCache.precache(
          context, result.items.map((item) => item.avatar));
      final oldKeys = _items.map(_dynamicKey).toSet();
      final addedItems =
          result.items.any((item) => !oldKeys.contains(_dynamicKey(item)));
      final nextItems = append
          ? mergePagedItems(_items, result.items, keyOf: _dynamicKey)
          : [...result.items];
      final nextHasMore = result.hasMore && !(append && !addedItems);
      if (topicTagId == 0) {
        _writeMemorySnapshot(
          cacheKey,
          client: client,
          uid: uid,
          sessionRev: rev,
          cacheEpoch: epoch,
          anonymous: source.anonymous,
          items: nextItems,
          cursor: result.cursor,
          page: result.page,
          hasMore: nextHasMore,
        );
      }
      setState(() {
        _showingCachedFeed = false;
        if (!source.anonymous) {
          for (final item in result.items) {
            if (item.hasLikedState) _likeActions.remove(item.dynamicId);
          }
        }
        _items = nextItems;
        _cursor = result.cursor;
        _page = result.page;
        _hasMore = nextHasMore;
        _error = null;
        _errorFromAppend = false;
        _loading = false;
        _refreshing = false;
        if (medalUpdates.isNotEmpty) {
          _globalMedals = {..._globalMedals, ...medalUpdates};
        }
        _rebuildVisibleItems();
      });
      if (medalUpdates.isNotEmpty) {
        unawaited(LKStore.cacheGlobalMedals(medalUpdates));
      }
      if (topicTagId == 0) {
        unawaited(LKStore.cacheDynamicPage(cacheKey, _items));
      }
    } catch (e) {
      if (mounted && requestSerial == _requestSerial) {
        onNetworkResolved?.call();
        if (append) {
          setState(() {
            _error = e.toString();
            _errorFromAppend = true;
          });
        } else if (_items.isEmpty) {
          setState(() {
            _error = e.toString();
            _errorFromAppend = false;
          });
        } else {
          _showRefreshError();
        }
      }
    } finally {
      if (mounted && requestSerial == _requestSerial) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  void _switchFeedTab(String tab) {
    if (_feedTab == tab) return;
    _requestSerial++;
    setState(() {
      _feedTab = tab;
      _items = [];
      _cursor = '';
      _page = 1;
      _hasMore = true;
      _error = null;
      _errorFromAppend = false;
      _loading = true;
      _refreshing = false;
      _showingCachedFeed = false;
      _hydrateMemorySnapshot(_dynamicCacheKey());
      _rebuildVisibleItems();
    });
    _topBarFrac.value = 1.0;
    unawaited(_topicFilter != null ? _load() : _startLoad());
  }

  void _switchContentFilter(String filter) {
    if (_contentFilter == filter) return;
    final clearingTopic = filter == 'book' && _topicFilter != null;
    if (clearingTopic) {
      _requestSerial++;
      setState(() {
        _contentFilter = filter;
        _topicFilter = null;
        _items = [];
        _visibleItems = const [];
        _cursor = '';
        _page = 1;
        _hasMore = true;
        _error = null;
        _errorFromAppend = false;
        _loading = false;
        _showingCachedFeed = false;
      });
      _topBarFrac.value = 1.0;
      unawaited(_startLoad());
      return;
    }
    setState(() {
      _contentFilter = filter;
      _rebuildVisibleItems();
    });
    _topBarFrac.value = 1.0;
  }

  void _applyTopicFilter(LKTopicTag? next) {
    final same = next == null
        ? _topicFilter == null
        : (_topicFilter != null && _topicFilter!.matches(next));
    if (same) return;
    _requestSerial++;
    setState(() {
      _topicFilter = next;
      if (next != null) _contentFilter = 'all';
      _items = [];
      _visibleItems = const [];
      _cursor = '';
      _page = 1;
      _hasMore = true;
      _error = null;
      _errorFromAppend = false;
      _loading = false;
      _showingCachedFeed = false;
    });
    _topBarFrac.value = 1.0;
    unawaited(next == null ? _startLoad() : _load());
  }

  void _toggleTopicFilter(LKTopicTag tag) {
    final clearing = _topicFilter != null && _topicFilter!.matches(tag);
    _applyTopicFilter(clearing ? null : tag);
  }

  void _selectTopicFilter(LKTopicTag tag) => _applyTopicFilter(tag);

  Future<void> _openTopicFilterSheet() async {
    final picked = await showTopicPickerSheet(
      context,
      initialTopics: LKApi.cachedTopicTags,
      selectedTopic: _topicFilter,
      title: '按话题筛选',
    );
    if (picked != null && mounted) {
      _toggleTopicFilter(picked);
    }
  }

  void _showRefreshError() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _items.isEmpty) return;
      showFloatingPrompt(context, '连接失败，请检查网络连接');
    });
  }

  List<LKMedal> _medalsFor(LKDynamicItem item) => item.authorMedals.isNotEmpty
      ? item.authorMedals
      : (_globalMedals[item.authorUid] ?? const <LKMedal>[]);

  Widget _dynamicTitle({bool compact = false}) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: _feedTab == 'mixed' ? null : () => _switchFeedTab('mixed'),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 8, vertical: 4),
        child: Badge(
          isLabelVisible: _unreadCount > 0,
          label: Text('$_unreadCount'),
          child: Text(
            '动态',
            style: TextStyle(
              color: scheme.onSurface,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }

  Widget _pillButton({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return M3ChoiceChip(
      label: label,
      icon: icon,
      selected: selected,
      onSelected: (_) => onTap(),
    );
  }

  Widget _feedControls() {
    final activeTopic = _topicFilter;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _pillButton(
              icon: _feedTab == 'follow'
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              label: '关注',
              selected: _feedTab == 'follow',
              onTap: () =>
                  _switchFeedTab(_feedTab == 'follow' ? 'mixed' : 'follow'),
            ),
            const SizedBox(width: 8),
            _pillButton(
              icon: Icons.menu_book_rounded,
              label: '仅作品',
              selected: _contentFilter == 'book',
              onTap: () => _switchContentFilter(
                  _contentFilter == 'book' ? 'all' : 'book'),
            ),
            const SizedBox(width: 8),
            M3ChoiceChip(
              key: ValueKey(
                activeTopic == null
                    ? 'dynamic-topic-filter-button'
                    : 'dynamic-active-topic-filter',
              ),
              icon: Icons.tag_rounded,
              label: activeTopic == null ? '话题' : activeTopic.name,
              selected: activeTopic != null,
              onSelected: (_) => _openTopicFilterSheet(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _scrollingHeader() {
    final headerContent = ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  _dynamicTitle(),
                  const Spacer(),
                  if (LKClient.shared.session.isLoggedIn)
                    IconButton(
                      tooltip: '发布动态',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.edit_note_rounded),
                      onPressed: () async {
                        final published = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                              builder: (_) => DynamicPublishPage(
                                  initialTopic: _topicFilter)),
                        );
                        if (published == true && mounted) _load();
                      },
                    ),
                ]),
              ),
            ),
            _feedControls(),
          ],
        ),
      ),
    );
    return ValueListenableBuilder<double>(
      valueListenable: _topBarFrac,
      child: headerContent,
      builder: (context, topBarFrac, child) => ExcludeSemantics(
        excluding: topBarFrac <= 0.01,
        child: ClipRect(
          child: SizedBox(
            height: _topBarFlex * topBarFrac,
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned(
                  top: -_topBarFlex * (1.0 - topBarFrac),
                  left: 0,
                  right: 0,
                  height: _topBarFlex,
                  child: child!,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _emptyState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        SizedBox(
          height: 260,
          child: Center(
            child: Text(
              message,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }

  double _previewRatio(LKDynamicMedia media) {
    if (media.width <= 0 || media.height <= 0) return 1.45;
    return (media.width / media.height).clamp(0.65, 1.8).toDouble();
  }

  Widget _mediaTile(LKDynamicMedia media, {double? width, double? height}) {
    if (media.url.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final isDataSaver = LKStore.dataSaverMode.value;
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(9),
      child: isDataSaver
          ? Container(
              width: width,
              height: height,
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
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
                          fontSize: 11, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            )
          : CachedNetworkImage(
              fadeOutDuration: AppMotion.duration(context, 1000),
              fadeInDuration: AppMotion.duration(context, 500),
              imageUrl: media.url,
              width: width,
              height: height,
              memCacheWidth:
                  width == null ? null : imageCacheDimension(context, width),
              fit: BoxFit.cover,
              placeholder: (_, __) => ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: const Center(child: LkLoadingIndicator(size: 22)),
              ),
              errorWidget: (_, __, ___) => ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: const Center(child: Icon(Icons.broken_image_outlined)),
              ),
            ),
    );
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => MediaViewerPage(url: media.url)),
      ),
      child: image,
    );
  }

  Widget _mediaGallery(List<LKDynamicMedia> media) {
    final visible = media.where((item) => item.url.isNotEmpty).toList();
    if (visible.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (visible.length == 1) {
            final item = visible.first;
            final height = (constraints.maxWidth / _previewRatio(item))
                .clamp(140.0, 280.0)
                .toDouble();
            return _mediaTile(item,
                width: constraints.maxWidth, height: height);
          }
          final size = ((constraints.maxWidth - 12) / 3)
              .clamp(0.0, double.infinity)
              .toDouble();
          return Wrap(
            spacing: 6,
            runSpacing: 6,
            children: visible
                .map((item) => _mediaTile(item, width: size, height: size))
                .toList(),
          );
        },
      ),
    );
  }

  bool _onFeedScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final delta = notification.scrollDelta ?? 0.0;
      if (delta.abs() < 0.5) return false;
      final current = _topBarFrac.value;
      final next = (current - delta / _topBarFlex).clamp(0.0, 1.0);
      final diff = next - current;
      if (diff == 0 || !mounted) return false;
      _topBarFrac.value = next;
      Scrollable.of(notification.context!)
          .position
          .correctBy(diff * _topBarFlex);
    } else if (notification is OverscrollNotification) {
      final current = _topBarFrac.value;
      final next =
          (current - notification.overscroll / _topBarFlex).clamp(0.0, 1.0);
      if (next != current && mounted) _topBarFrac.value = next;
    }
    return false;
  }

  Widget _paginationFooter() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: LkLoadingIndicator()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _load(append: _errorFromAppend),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_loading && !_refreshing) _load(append: true);
    });
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: LkLoadingIndicator()),
    );
  }

  Widget _feedBody() {
    final visibleItems = _visibleItems;
    final columns = dynamicFeedColumnCount(MediaQuery.sizeOf(context));
    final itemIndices = <String, int>{
      for (var i = 0; i < visibleItems.length; i++)
        _dynamicKey(visibleItems[i]): i,
    };
    return NotificationListener<ScrollNotification>(
      onNotification: _onFeedScroll,
      child: MotionRefreshIndicator(
        onRefresh: _load,
        child: _error != null && _items.isEmpty
            ? ScrollableStatus(
                child: ContentStateView(
                  message: _error!,
                  onRetry: _load,
                ),
              )
            : _loading && visibleItems.isEmpty
                ? const ScrollableStatus(child: LkLoadingIndicator())
                : visibleItems.isEmpty && _topicFilter != null && !_loading
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          SizedBox(
                            height: 260,
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '# ${_topicFilter!.name} 暂无相关动态',
                                    style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      TextButton(
                                        onPressed: _openTopicFilterSheet,
                                        child: const Text('切换话题'),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            _toggleTopicFilter(_topicFilter!),
                                        child: const Text('清除话题筛选'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      )
                    : visibleItems.isEmpty && !_hasMore && !_loading
                        ? _emptyState(_contentFilter == 'book'
                            ? '暂无作品发布动态'
                            : LKStore.hideBraveBooks.value && _items.isNotEmpty
                                ? '已按设置隐藏勇者相关动态'
                                : '暂无动态')
                        : visibleItems.isEmpty && _items.isNotEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: [
                                  FilteredListContinuation(
                                    message: _contentFilter == 'book'
                                        ? '当前页暂无作品发布动态'
                                        : '已按设置隐藏勇者相关动态',
                                    hasMore: _hasMore,
                                    loading: _loading || _refreshing,
                                    error: _errorFromAppend ? _error : null,
                                    pageKey: _page,
                                    onLoadMore: () => _load(append: true),
                                  ),
                                ],
                              )
                            : Stack(
                                children: [
                                  CustomScrollView(
                                    controller: _scrollController,
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    slivers: [
                                      SliverSafeMasonryGrid(
                                        crossAxisCount: columns,
                                        layoutVersion: _layoutVersion,
                                        mainAxisSpacing: 0,
                                        crossAxisSpacing: 0,
                                        delegate: SliverChildBuilderDelegate(
                                            (_, i) {
                                          Widget buildCard(int itemIndex) {
                                            final d = visibleItems[itemIndex];
                                final hasBook = d.bookId > 0 &&
                                    d.bookTitle.trim().isNotEmpty;
                                final medals = _medalsFor(d);
                                return Padding(
                                  key: ValueKey<String>(_dynamicKey(d)),
                                  padding:
                                      const EdgeInsets.fromLTRB(8, 0, 8, 4),
                                  child: Card(
                                    margin: EdgeInsets.zero,
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      onTap: d.dynamicId > 0
                                          ? () => Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (_) => CommentsPage(
                                                    dynamicId: d.dynamicId,
                                                    dynamicPreview: d,
                                                    onTopicTap: (tag) {
                                                      Navigator.pop(context);
                                                      _selectTopicFilter(tag);
                                                    },
                                                  ),
                                                ),
                                              )
                                          : null,
                                      onLongPress: () => _actions(d),
                                      child: Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  GestureDetector(
                                                    onTap: d.authorUid > 0
                                                        ? () => openUserProfile(
                                                            context,
                                                            d.authorUid)
                                                        : null,
                                                    child: CircleAvatar(
                                                        radius: 16,
                                                        backgroundImage:
                                                            YomiruAvatarCache
                                                                .providerOrNull(
                                                                    d.avatar),
                                                        child: YomiruAvatarCache
                                                                    .providerOrNull(d
                                                                        .avatar) ==
                                                                null
                                                            ? const Icon(
                                                                Icons.person,
                                                                size: 18)
                                                            : null),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Wrap(
                                                      spacing: 5,
                                                      runSpacing: 3,
                                                      crossAxisAlignment:
                                                          WrapCrossAlignment
                                                              .center,
                                                      children: [
                                                        GestureDetector(
                                                          onTap: d.authorUid > 0
                                                              ? () =>
                                                                  openUserProfile(
                                                                      context,
                                                                      d.authorUid)
                                                              : null,
                                                          child: Text(
                                                              d.nickname.isEmpty
                                                                  ? '用户 ${d.authorUid}'
                                                                  : d.nickname,
                                                              style: TextStyle(
                                                                  color: Colors
                                                                      .indigo
                                                                      .shade400,
                                                                  fontSize:
                                                                      13)),
                                                        ),
                                                        ...medals
                                                            .take(5)
                                                            .map(
                                                                (medal) =>
                                                                    Tooltip(
                                                                      message: medal
                                                                          .name,
                                                                      child:
                                                                          GestureDetector(
                                                                        onTap: () => showFloatingPrompt(
                                                                            context,
                                                                            medal.name.isEmpty
                                                                                ? '未知勋章'
                                                                                : medal.name),
                                                                        child:
                                                                            CircleAvatar(
                                                                          radius:
                                                                              10,
                                                                          backgroundColor: Theme.of(context)
                                                                              .colorScheme
                                                                              .surfaceContainerHighest,
                                                                          backgroundImage:
                                                                              YomiruMedalCache.providerOrNull(medal.image),
                                                                          child: YomiruMedalCache.providerOrNull(medal.image) == null
                                                                              ? const Icon(Icons.military_tech, size: 10)
                                                                              : null,
                                                                        ),
                                                                      ),
                                                                    )),
                                                        if (d.eventType
                                                            .isNotEmpty)
                                                          Container(
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                                    horizontal:
                                                                        6,
                                                                    vertical:
                                                                        2),
                                                            decoration:
                                                                BoxDecoration(
                                                              color: Theme.of(
                                                                      context)
                                                                  .colorScheme
                                                                  .secondaryContainer,
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          4),
                                                            ),
                                                            child: Text(
                                                                _eventLabel(d
                                                                    .eventType),
                                                                style: TextStyle(
                                                                    fontSize:
                                                                        10,
                                                                    color: Theme.of(
                                                                            context)
                                                                        .colorScheme
                                                                        .onSecondaryContainer)),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                ]),
                                            const SizedBox(height: 6),
                                            if (d.title.trim().isNotEmpty &&
                                                d.summary.trim().isNotEmpty &&
                                                d.title.trim() !=
                                                    d.summary.trim()) ...[
                                              Text(
                                                d.title,
                                                style: const TextStyle(
                                                  fontSize: 14.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                            ],
                                            if (d.topicTags.isNotEmpty) ...[
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 4,
                                                children: [
                                                  for (final tag in d.topicTags)
                                                    InkWell(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              6),
                                                      onTap: () =>
                                                          _toggleTopicFilter(
                                                              tag),
                                                      child: Padding(
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                                vertical: 1),
                                                        child: Text(
                                                          '# ${tag.name}',
                                                          style: TextStyle(
                                                            fontSize: 12.5,
                                                            fontWeight:
                                                                FontWeight.w500,
                                                            color: Theme.of(
                                                                    context)
                                                                .colorScheme
                                                                .primary,
                                                            height: 1.3,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                              const SizedBox(height: 4),
                                            ],
                                            LkEmojiText(
                                              text: d.displayContent,
                                              emojiUrls: _emojiUrls,
                                            ),
                                            if (hasBook)
                                              InkWell(
                                                onTap: () => Navigator.push(
                                                  context,
                                                  MaterialPageRoute(
                                                      builder: (_) =>
                                                          BookDetailPage(
                                                              bookId:
                                                                  d.bookId)),
                                                ),
                                                child: Container(
                                                  margin: const EdgeInsets.only(
                                                      top: 8),
                                                  padding:
                                                      const EdgeInsets.all(8),
                                                  decoration: BoxDecoration(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .surfaceContainerHigh,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: Row(children: [
                                                    CoverImage(
                                                        url: d.bookCover,
                                                        bookId: d.bookId,
                                                        isBrave: d
                                                                .bookMarkedBrave ||
                                                            LKStore.isBraveBook(
                                                                d.bookId),
                                                        width: 40,
                                                        height: 53),
                                                    const SizedBox(width: 10),
                                                    Expanded(
                                                      child: Text(d.bookTitle,
                                                          maxLines: 2,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: const TextStyle(
                                                              fontSize: 13,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600)),
                                                    ),
                                                  ]),
                                                ),
                                              ),
                                            _mediaGallery(d.media),
                                            const SizedBox(height: 6),
                                            Row(children: [
                                              Text(
                                                  '赞 ${d.likeCount} · 评论 ${d.commentCount}',
                                                  style: TextStyle(
                                                      fontSize: 12,
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .onSurfaceVariant)),
                                              const Spacer(),
                                              Text(_shortTime(d.time),
                                                  style: TextStyle(
                                                      fontSize: 12,
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .onSurfaceVariant)),
                                            ]),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }

                              return buildCard(i);
                            },
                                childCount: visibleItems.length,
                                findChildIndexCallback: (key) =>
                                    key is ValueKey<String>
                                        ? itemIndices[key.value]
                                        : null),
                          ),
                          if (_hasMore)
                            SliverToBoxAdapter(child: _paginationFooter()),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: 12 + MediaQuery.paddingOf(context).bottom,
                            ),
                          ),
                        ],
                      ),
                                  if (_refreshing)
                                    const Positioned(
                                      top: 0,
                                      left: 0,
                                      right: 0,
                                      child: MotionLinearProgressIndicator(
                                        minHeight: 2,
                                      ),
                                    ),
                                ],
                              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.embedded) {
      return Scaffold(
        body: Column(
          children: [
            SafeArea(bottom: false, child: _scrollingHeader()),
            Expanded(child: _feedBody()),
          ],
        ),
      );
    }
    return Column(children: [
      _scrollingHeader(),
      Expanded(child: _feedBody()),
    ]);
  }

  String _eventLabel(String e) {
    return dynamicEventLabel(e);
  }

  DateTime? _parseDynamicTime(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;
    final number = int.tryParse(value);
    if (number != null && number > 0) {
      return DateTime.fromMillisecondsSinceEpoch(
          number > 20000000000 ? number : number * 1000);
    }
    final normalized = value.replaceAll('/', '-').replaceFirst(' ', 'T');
    return DateTime.tryParse(value) ?? DateTime.tryParse(normalized);
  }

  String _shortTime(String raw) {
    final parsed = _parseDynamicTime(raw)?.toLocal();
    if (parsed == null) {
      return raw.replaceFirst('T', ' ').split('.').first;
    }
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    if (parsed.year == now.year &&
        parsed.month == now.month &&
        parsed.day == now.day) {
      return '${two(parsed.hour)}:${two(parsed.minute)}';
    }
    if (parsed.year == now.year) {
      return '${two(parsed.month)}-${two(parsed.day)} ${two(parsed.hour)}:${two(parsed.minute)}';
    }
    return '${parsed.year}-${two(parsed.month)}-${two(parsed.day)} ${two(parsed.hour)}:${two(parsed.minute)}';
  }

  void _applyLocalDynamicLike(
    int dynamicId,
    bool nextLiked, {
    required bool previousLiked,
  }) {
    final index = _items.indexWhere((e) => e.dynamicId == dynamicId);
    if (index < 0) return;
    final item = _items[index];
    final delta = nextLiked == previousLiked ? 0 : (nextLiked ? 1 : -1);
    _items[index] = item.copyWith(
      liked: nextLiked,
      hasLikedState: true,
      likeCount: (item.likeCount + delta).clamp(0, 1 << 30),
    );
    _rebuildVisibleItems();
  }

  void _onDynamicDeleted() {
    final event = LKClient.dynamicDeleted.value;
    if (event == null || !mounted) return;
    _removeDynamicLocally(event.dynamicId, deleteRev: event.rev);
  }

  void _onDynamicCommentCountChanged() {
    final event = LKClient.dynamicCommentCountChanged.value;
    if (event == null || !mounted) return;
    var cacheChanged = false;
    final staleKeys = _memoryCache.keys.toList(growable: false);
    for (final key in staleKeys) {
      final entry = _memoryCache[key]!;
      var entryChanged = false;
      final next = entry.items.map((item) {
        if (item.dynamicId != event.dynamicId) return item;
        entryChanged = true;
        return item.copyWith(
          commentCount: (item.commentCount + event.delta).clamp(0, 1 << 30),
        );
      }).toList(growable: false);
      if (entryChanged) {
        cacheChanged = true;
        _memoryCache[key] = _DynamicMemoryEntry(
          client: entry.client,
          uid: entry.uid,
          sessionRev: entry.sessionRev,
          cacheEpoch: entry.cacheEpoch,
          dynamicDeleteRev: entry.dynamicDeleteRev,
          anonymous: entry.anonymous,
          items: List<LKDynamicItem>.unmodifiable(next),
          cursor: entry.cursor,
          page: entry.page,
          hasMore: entry.hasMore,
        );
      }
    }
    final index = _items.indexWhere((e) => e.dynamicId == event.dynamicId);
    if (index >= 0) {
      setState(() {
        final item = _items[index];
        _items[index] = item.copyWith(
          commentCount: (item.commentCount + event.delta).clamp(0, 1 << 30),
        );
        _rebuildVisibleItems();
      });
    } else if (cacheChanged) {
      _rebuildVisibleItems();
    }
  }

  void _removeDynamicLocally(int dynamicId, {int? deleteRev}) {
    if (dynamicId <= 0) return;
    final nextDeleteRev = deleteRev ?? (LKClient.dynamicDeleted.value?.rev ?? 0);
    for (final key in _memoryCache.keys.toList(growable: false)) {
      final entry = _memoryCache[key]!;
      final filtered = entry.items
          .where((item) => item.dynamicId != dynamicId)
          .toList(growable: false);
      if (filtered.isEmpty) {
        _memoryCache.remove(key);
      } else {
        _memoryCache[key] = _DynamicMemoryEntry(
          client: entry.client,
          uid: entry.uid,
          sessionRev: entry.sessionRev,
          cacheEpoch: entry.cacheEpoch,
          dynamicDeleteRev: nextDeleteRev,
          anonymous: entry.anonymous,
          items: List<LKDynamicItem>.unmodifiable(filtered),
          cursor: entry.cursor,
          page: entry.page,
          hasMore: entry.hasMore,
        );
      }
    }
    if (!mounted) return;
    if (!_items.any((e) => e.dynamicId == dynamicId)) return;
    setState(() {
      _items = _items.where((e) => e.dynamicId != dynamicId).toList();
      _likeFallback.remove(dynamicId);
      _likeActions.remove(dynamicId);
      _favoriteOverrides.remove(dynamicId);
      _rebuildVisibleItems();
    });
    if (_items.isEmpty && _hasMore && !_loading && !_refreshing) {
      unawaited(_load(append: true));
    }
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
      _removeDynamicLocally(d.dynamicId);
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

  void _actions(LKDynamicItem d) {
    if (d.dynamicId <= 0) return;
    final loggedIn = LKClient.shared.session.isLoggedIn;
    final favorited = _favoriteOverrides[d.dynamicId] ?? d.favorited;
    final source = dynamicFeedSource(_feedTab,
        loggedIn: loggedIn, mode: LKStore.dynamicFeedMode.value);
    final revision = LKClient.sessionRev.value;
    final detailFuture = loggedIn
        ? LKApi.dynamicDetail(d.dynamicId)
            .then<LKDynamicItem?>((item) => item, onError: (_) => null)
            .timeout(const Duration(seconds: 2), onTimeout: () => null)
        : Future<LKDynamicItem?>.value(null);
    showModalBottomSheet<void>(
      sheetAnimationStyle: AppMotion.style(context),
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      isScrollControlled: true,
      builder: (sheetContext) => FutureBuilder<LKDynamicItem?>(
        future: detailFuture,
        builder: (_, snapshot) {
          final detail = snapshot.data;
          final checkingLike =
              loggedIn && snapshot.connectionState != ConnectionState.done;
          final liked = revision == LKClient.sessionRev.value &&
                  detail != null &&
                  detail.hasLikedState &&
                  (detail.dynamicId == 0 || detail.dynamicId == d.dynamicId)
              ? detail.liked
              : _likeActions[d.dynamicId] ??
                  DynamicLikeState.resolve(d, _likeFallback,
                      authenticated:
                          loggedIn && !source.anonymous && !_showingCachedFeed);
          return M3MenuSheet(
            title: '动态操作',
            icon: Icons.more_horiz_rounded,
            children: [
              M3OptionTile(
                title: '复制动态链接',
                icon: Icons.link_rounded,
                onTap: () async {
                  Navigator.pop(sheetContext);
                  await Clipboard.setData(
                      ClipboardData(text: dynamicWebsiteUrl(d.dynamicId)));
                  if (mounted) {
                    showLkSnackBar(context, '已复制动态链接',
                        tone: LkNoticeTone.success);
                  }
                },
              ),
              if (loggedIn) ...[
                M3OptionTile(
                  title: liked ? '已点赞（点击取消）' : '点赞此动态',
                  icon:
                      liked ? Icons.thumb_up_rounded : Icons.thumb_up_outlined,
                  selected: liked,
                  onTap: checkingLike
                      ? null
                      : () async {
                          Navigator.pop(sheetContext);
                          if (revision != LKClient.sessionRev.value ||
                              !_likePending.add(d.dynamicId)) {
                            return;
                          }
                          final uid = LKClient.shared.session.uid;
                          try {
                            await LKApi.toggleDynamicLike(d.dynamicId, !liked);
                            if (revision != LKClient.sessionRev.value ||
                                uid != LKClient.shared.session.uid) {
                              return;
                            }
                            if (mounted) {
                              setState(() {
                                _likeFallback[d.dynamicId] = !liked;
                                _likeActions[d.dynamicId] = !liked;
                                _applyLocalDynamicLike(
                                  d.dynamicId,
                                  !liked,
                                  previousLiked: liked,
                                );
                              });
                            }
                            try {
                              await DynamicLikeState.save(
                                  uid, d.dynamicId, !liked);
                            } catch (_) {
                            }
                          } catch (_) {
                            if (mounted &&
                                revision == LKClient.sessionRev.value) {
                              showLkError(context, '点赞操作失败，请重试');
                            }
                          } finally {
                            if (revision == LKClient.sessionRev.value) {
                              _likePending.remove(d.dynamicId);
                            }
                          }
                        },
                ),
                M3OptionTile(
                  title: favorited ? '已收藏（点击取消）' : '收藏此动态',
                  icon: favorited
                      ? Icons.star_rounded
                      : Icons.star_outline_rounded,
                  selected: favorited,
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    if (!_favoritePending.add(d.dynamicId)) return;
                    final sessionRevision = LKClient.sessionRev.value;
                    try {
                      await LKApi.toggleDynamicFavorite(
                          d.dynamicId, !favorited);
                      if (mounted &&
                          sessionRevision == LKClient.sessionRev.value) {
                        setState(
                            () => _favoriteOverrides[d.dynamicId] = !favorited);
                      }
                    } catch (_) {
                      if (mounted &&
                          sessionRevision == LKClient.sessionRev.value) {
                        showLkError(context, '收藏操作失败，请重试');
                      }
                    } finally {
                      if (sessionRevision == LKClient.sessionRev.value) {
                        _favoritePending.remove(d.dynamicId);
                      }
                    }
                  },
                ),
                if (d.authorUid > 0 &&
                    d.authorUid == LKClient.shared.session.uid)
                  M3OptionTile(
                    title: '删除动态',
                    icon: Icons.delete_outline_rounded,
                    danger: true,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      unawaited(_confirmAndDeleteDynamic(d));
                    },
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _DynamicMemoryEntry {
  const _DynamicMemoryEntry({
    required this.client,
    required this.uid,
    required this.sessionRev,
    required this.cacheEpoch,
    required this.dynamicDeleteRev,
    required this.anonymous,
    required this.items,
    required this.cursor,
    required this.page,
    required this.hasMore,
  });

  final LKClient client;
  final int uid;
  final int sessionRev;
  final int cacheEpoch;
  final int dynamicDeleteRev;
  final bool anonymous;
  final List<LKDynamicItem> items;
  final String cursor;
  final int page;
  final bool hasMore;
}
