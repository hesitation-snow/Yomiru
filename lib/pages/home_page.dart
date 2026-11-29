import '../services/app_motion.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/lk_api.dart';
import '../api/lk_client.dart';
import '../api/lk_rank.dart';
import '../api/home_channels.dart';
import '../api/models.dart';
import '../api/pagination.dart';
import '../api/store.dart';
import '../services/app_background.dart';
import '../services/avatar_cache.dart';
import '../services/app_update_service.dart';
import '../services/listening_now.dart';
import '../widgets/listening_dock.dart';
import '../widgets/liquid_glass_bottom_bar.dart';
import '../widgets/common.dart';
import '../widgets/content_state_view.dart';
import '../widgets/filtered_list_continuation.dart';
import '../widgets/m3_controls.dart';
import '../widgets/m3_menu_sheet.dart';
import '../widgets/scrollable_status.dart';
import 'book_detail_page.dart';
import 'brave_quiz_page.dart';
import 'channel_page.dart';
import 'network_diagnostic_page.dart';
import 'settings_page.dart';
import 'dynamic_page.dart';
import 'follow_list_page.dart';
import 'home_channel_picker.dart';
import 'home_book_actions.dart';
import 'login_page.dart';
import 'medal_center_page.dart';
import 'messages_page.dart';
import 'search_page.dart';
import 'shelf_page.dart';
import 'user_profile_page.dart';
import 'welfare_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;
  final Set<int> _loadedTabs = <int>{0};

  final ValueNotifier<double> _barFrac = ValueNotifier<double>(1.0);

  static const double _barFlex = 104.0;
  late List<String> _channelOrder;
  late String _channelCode;
  late final PageController _channelPager;
  final ValueNotifier<int> _homeScrollTop = ValueNotifier<int>(0);
  final ValueNotifier<int> _shelfScrollTop = ValueNotifier<int>(0);
  final ValueNotifier<int> _dynamicScrollTop = ValueNotifier<int>(0);
  bool _listMode = LKStore.feedListMode.value;

  @override
  void initState() {
    super.initState();
    _channelOrder = normalizeHomeChannelOrder(LKStore.homeChannelOrder.value);
    _channelCode = _channelOrder.first;
    _channelPager = PageController();
    LKClient.sessionRev.addListener(_onSessionRev);
    _loadListMode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(YomiruUpdateService.checkAtStartup(context));
    });
  }

  Future<void> _loadListMode() async {
    final v = await ReaderPrefs.feedListMode();
    if (mounted) setState(() => _listMode = v);
  }

  @override
  void dispose() {
    LKClient.sessionRev.removeListener(_onSessionRev);
    _channelPager.dispose();
    _homeScrollTop.dispose();
    _shelfScrollTop.dispose();
    _dynamicScrollTop.dispose();
    _barFrac.dispose();
    super.dispose();
  }

  void _onSessionRev() {
    if (mounted) setState(() {});
  }

  void _onFeedScroll(ScrollNotification n) {
    if (_tab != 0 && _tab != 1 && _tab != 2) return;
    if (n.metrics.axis != Axis.vertical) return;
    if (n is ScrollUpdateNotification) {
      if (n.dragDetails == null) return;
      final delta = n.scrollDelta ?? 0.0;
      if (delta == 0) return;
      final current = _barFrac.value;
      final newFrac = (current - delta / _barFlex).clamp(0.0, 1.0);
      final diff = newFrac - current;
      if (diff == 0) return;
      _barFrac.value = newFrac;
      if (_tab == 0) {
        Scrollable.of(n.context!).position.correctBy(diff * _barFlex);
      }
    } else if (n is OverscrollNotification) {
      final current = _barFrac.value;
      final newFrac = (current - n.overscroll / _barFlex).clamp(0.0, 1.0);
      if (newFrac != current) _barFrac.value = newFrac;
    }
  }

  void _selectTab(int index) {
    if (index == _tab && _loadedTabs.contains(index)) {
      _barFrac.value = 1.0;
      switch (index) {
        case 0:
          _homeScrollTop.value++;
          break;
        case 1:
          _shelfScrollTop.value++;
          break;
        case 2:
          _dynamicScrollTop.value++;
          break;
      }
      return;
    }
    setState(() {
      _tab = index;
      _loadedTabs.add(index);
    });
    _barFrac.value = 1.0;
  }

  List<String> get _primaryChannels =>
      _channelOrder.take(homePrimaryChannelCount).toList(growable: false);

  void _moveChannelPagerTo(String code, {bool animate = true}) {
    final page = _primaryChannels.indexOf(code);
    if (page < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _channelCode != code || !_channelPager.hasClients) return;
      final duration = AppMotion.duration(context, 220);
      if (!animate || duration == Duration.zero) {
        _channelPager.jumpToPage(page);
      } else {
        unawaited(_channelPager.animateToPage(
          page,
          duration: duration,
          curve: Curves.easeOutCubic,
        ));
      }
    });
  }

  void _selectHomeChannel(String code) {
    if (code == _channelCode) {
      _barFrac.value = 1.0;
      _homeScrollTop.value++;
      return;
    }
    setState(() => _channelCode = code);
    _barFrac.value = 1.0;
    _moveChannelPagerTo(code);
  }

  void _onChannelPageChanged(int page) {
    final channels = _primaryChannels;
    if (page >= channels.length || !channels.contains(_channelCode)) return;
    final code = channels[page];
    if (code != _channelCode) setState(() => _channelCode = code);
    _barFrac.value = 1.0;
  }

  Future<void> _showCategoryPicker() async {
    final result = await showModalBottomSheet<HomeChannelPickerResult>(
      context: context,
      useSafeArea: true,
      sheetAnimationStyle: AppMotion.style(context),
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      showDragHandle: false,
      isScrollControlled: true,
      builder: (_) => HomeChannelPicker(
        order: _channelOrder,
        selectedCode: _channelCode,
      ),
    );
    if (!mounted || result == null) return;
    if (result.order != null) {
      final order = normalizeHomeChannelOrder(result.order);
      setState(() {
        _channelOrder = order;
        if (!order.take(homePrimaryChannelCount).contains(_channelCode)) {
          _channelCode = order.first;
        }
      });
      _moveChannelPagerTo(_channelCode, animate: false);
      await LKStore.setHomeChannelOrder(order);
    } else if (result.selectedCode != _channelCode) {
      _selectHomeChannel(result.selectedCode);
    }
  }

  Widget _homeChannelBody() {
    final channels = _primaryChannels;
    final isPrimary = channels.contains(_channelCode);
    return IndexedStack(
      index: isPrimary ? 0 : 1,
      children: [
        PageView(
          key: const ValueKey('home_channel_pager'),
          controller: _channelPager,
          onPageChanged: _onChannelPageChanged,
          children: [
            for (final code in channels)
              FeedTab(
                key: ValueKey('home_channel_$code'),
                channelCode: code,
                path: homeChannelByCode(code).path,
                listMode: _listMode,
                scrollToTopTrigger: _homeScrollTop,
              ),
          ],
        ),
        if (isPrimary)
          const SizedBox.shrink()
        else
          FeedTab(
            key: ValueKey('home_extra_$_channelCode'),
            channelCode: _channelCode,
            path: homeChannelByCode(_channelCode).path,
            listMode: _listMode,
            scrollToTopTrigger: _homeScrollTop,
          ),
      ],
    );
  }

  Widget _tabBody(int index) {
    if (!_loadedTabs.contains(index)) return const SizedBox.shrink();
    return switch (index) {
      0 => _homeChannelBody(),
      1 => ShelfPage(
          embedded: true,
          listMode: _listMode,
          scrollToTopTrigger: _shelfScrollTop,
        ),
      2 => DynamicPage(
          embedded: true,
          scrollToTopTrigger: _dynamicScrollTop,
        ),
      3 => MyTab(onOpenShelf: () => _selectTab(1)),
      _ => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final padTop = MediaQuery.of(context).padding.top;
    final pageColor = Theme.of(context).scaffoldBackgroundColor;
    return ListenableBuilder(
      listenable: ListeningNow.instance,
      builder: (context, child) {
        final keepInBackground =
            defaultTargetPlatform == TargetPlatform.android &&
                ListeningNow.instance.isPlayingOrLoading;
        return PopScope(
          canPop: !keepInBackground,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && keepInBackground) {
              unawaited(AppBackground.moveToBackground());
            }
          },
          child: child!,
        );
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          statusBarColor: pageColor,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
        ),
        child: ValueListenableBuilder<bool>(
        valueListenable: LKStore.liquidGlassBottomBarEnabled,
        builder: (context, useLiquidGlass, _) {
          final outerBottomPadding = MediaQuery.paddingOf(context).bottom;
          final outerKeyboardInset = MediaQuery.viewInsetsOf(context).bottom;
          return Scaffold(
            extendBody: useLiquidGlass,
            body: Stack(
              children: [
                Column(
                  children: [
                SizedBox(
                  height: padTop,
                  width: double.infinity,
                  child: ColoredBox(
                    color: pageColor,
                  ),
                ),
                ValueListenableBuilder<double>(
                  valueListenable: _barFrac,
                  builder: (context, barFrac, topBarChild) => ExcludeSemantics(
                    excluding: _tab != 0 || barFrac <= 0.01,
                    child: SizedBox(
                      height: _tab == 0 ? _barFlex * barFrac : 0.0,
                      child: Stack(
                        clipBehavior: Clip.hardEdge,
                        children: [
                          Positioned(
                            top: _tab == 0 ? -_barFlex * (1.0 - barFrac) : 0.0,
                            left: 0,
                            right: 0,
                            height: _barFlex,
                            child: topBarChild!,
                          ),
                        ],
                      ),
                    ),
                  ),
                  child: ColoredBox(
                    color: pageColor,
                    child: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(20),
                                    onTap: () => Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) =>
                                                const SearchPage())),
                                    child: Container(
                                      height: 40,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14),
                                      alignment: Alignment.centerLeft,
                                      decoration: BoxDecoration(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .surfaceContainerHigh,
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                                border: Border.all(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .outlineVariant
                                                      .withValues(alpha: 0.25),
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(Icons.search_rounded,
                                                      size: 19,
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .onSurfaceVariant),
                                                  const SizedBox(width: 8),
                                                  Flexible(
                                                    child: Text(
                                                      '搜索书名或作者',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                          fontSize: 13.5,
                                                          color: Theme.of(
                                                                  context)
                                                              .colorScheme
                                                              .onSurfaceVariant),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        GestureDetector(
                                          onLongPress: () =>
                                              showGridColumnsSheet(context),
                                          child: IconButton(
                                            tooltip: _listMode
                                                ? '切换为网格（长按设置列数）'
                                                : '切换为列表（长按设置列数）',
                                            visualDensity:
                                                VisualDensity.compact,
                                            icon: Icon(
                                              _listMode
                                                  ? Icons.grid_view_rounded
                                                  : Icons.view_agenda_outlined,
                                              size: 21,
                                            ),
                                            onPressed: () {
                                              setState(
                                                  () => _listMode = !_listMode);
                                              ReaderPrefs.setFeedListMode(
                                                  _listMode);
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  SizedBox(
                                    height: 40,
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          12, 0, 12, 4),
                                      child: Row(
                                        children: [
                                          for (final code in _channelOrder
                                              .take(homePrimaryChannelCount))
                                            Expanded(
                                              child: InkWell(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                onTap: () =>
                                                    _selectHomeChannel(code),
                                                child: Column(
                                                  children: [
                                                    Expanded(
                                                      child: Center(
                                                        child:
                                                            AnimatedDefaultTextStyle(
                                                          duration: AppMotion
                                                              .duration(
                                                                  context, 160),
                                                          style: TextStyle(
                                                            fontSize: 13.5,
                                                            fontWeight:
                                                                _channelCode ==
                                                                        code
                                                                    ? FontWeight
                                                                        .w600
                                                                    : FontWeight
                                                                        .w500,
                                                            color: _channelCode ==
                                                                    code
                                                                ? Theme.of(
                                                                        context)
                                                                    .colorScheme
                                                                    .primary
                                                                : Theme.of(
                                                                        context)
                                                                    .colorScheme
                                                                    .onSurfaceVariant,
                                                          ),
                                                          child: Text(
                                                            homeChannelByCode(
                                                                    code)
                                                                .label,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                    AnimatedContainer(
                                                      duration:
                                                          AppMotion.duration(
                                                              context, 180),
                                                      width:
                                                          _channelCode == code
                                                              ? 18
                                                              : 0,
                                                      height: 2,
                                                      decoration: BoxDecoration(
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .primary,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(2),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          const SizedBox(width: 4),
                                          IconButton(
                                            tooltip: !_channelOrder
                                                    .take(
                                                        homePrimaryChannelCount)
                                                    .contains(_channelCode)
                                                ? '分类：${homeChannelByCode(_channelCode).label}'
                                                : '选择分类',
                                            onPressed: _showCategoryPicker,
                                            style: IconButton.styleFrom(
                                              foregroundColor: !_channelOrder
                                                      .take(
                                                          homePrimaryChannelCount)
                                                      .contains(_channelCode)
                                                  ? Theme.of(context)
                                                      .colorScheme
                                                      .primary
                                                  : Theme.of(context)
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                            ),
                                            constraints: const BoxConstraints(
                                                minWidth: 40, minHeight: 32),
                                            padding: EdgeInsets.zero,
                                            visualDensity:
                                                VisualDensity.compact,
                                            icon: const Icon(Icons.menu_rounded,
                                                size: 22),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                ),
                Expanded(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      _onFeedScroll(n);
                      return false;
                    },
                    child: IndexedStack(
                      index: _tab,
                      children: List<Widget>.generate(4, _tabBody),
                    ),
                  ),
                ),
              ],
            ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: useLiquidGlass
                      ? _LiquidGlassListeningDockOverlay(
                          barFrac: _barFrac,
                          outerBottomPadding: outerBottomPadding,
                          keyboardInset: outerKeyboardInset,
                        )
                      : _DockedListeningDockOverlay(
                          barFrac: _barFrac,
                          outerBottomPadding: outerBottomPadding,
                          keyboardInset: outerKeyboardInset,
                        ),
                ),
              ],
            ),
            bottomNavigationBar: useLiquidGlass
                ? ValueListenableBuilder<double>(
                    valueListenable: _barFrac,
                    builder: (context, barFrac, _) => LiquidGlassBottomBar(
                      selectedIndex: _tab,
                      onDestinationSelected: _selectTab,
                      barFrac: barFrac,
                      destinations: const [
                        LiquidGlassDestination(
                            icon: Icons.home_outlined,
                            selectedIcon: Icons.home,
                            label: '首页'),
                        LiquidGlassDestination(
                            icon: Icons.bookmark_border_rounded,
                            selectedIcon: Icons.bookmark_rounded,
                            label: '书架'),
                        LiquidGlassDestination(
                            icon: Icons.dynamic_feed_outlined,
                            selectedIcon: Icons.dynamic_feed,
                            label: '动态'),
                        LiquidGlassDestination(
                            icon: Icons.person_outline,
                            selectedIcon: Icons.person,
                            label: '我的'),
                      ],
                    ),
                  )
                : ValueListenableBuilder<double>(
                    valueListenable: _barFrac,
                    builder: (context, barFrac, navChild) => ExcludeSemantics(
                      excluding: barFrac <= 0.01,
                      child: ClipRect(
                        child: SizedBox(
                          height:
                              (64 + MediaQuery.of(context).padding.bottom) *
                                  barFrac,
                          child: navChild,
                        ),
                      ),
                    ),
                    child: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: NavigationBar(
                        animationDuration: AppMotion.duration(context, 500),
                        selectedIndex: _tab,
                        onDestinationSelected: _selectTab,
                        destinations: const [
                          NavigationDestination(
                              icon: Icon(Icons.home_outlined),
                              selectedIcon: Icon(Icons.home),
                              label: '首页'),
                          NavigationDestination(
                              icon: Icon(Icons.bookmark_border_rounded),
                              selectedIcon: Icon(Icons.bookmark_rounded),
                              label: '书架'),
                          NavigationDestination(
                              icon: Icon(Icons.dynamic_feed_outlined),
                              selectedIcon: Icon(Icons.dynamic_feed),
                              label: '动态'),
                          NavigationDestination(
                              icon: Icon(Icons.person_outline),
                              selectedIcon: Icon(Icons.person),
                              label: '我的'),
                        ],
                      ),
                    ),
                  ),
          );
        },
        ),
      ),
    );
  }
}

class FeedTab extends StatefulWidget {
  final String channelCode;
  final String path;
  final bool listMode;
  final ValueListenable<int>? scrollToTopTrigger;
  const FeedTab(
      {super.key,
      required this.channelCode,
      required this.path,
      required this.listMode,
      this.scrollToTopTrigger});

  @override
  State<FeedTab> createState() => _FeedTabState();
}

class _FeedTabState extends State<FeedTab>
    with AutomaticKeepAliveClientMixin<FeedTab> {
  @override
  bool get wantKeepAlive => true;

  static final Map<String, _FeedMemoryEntry> _feedMemoryCache = {};
  static final Map<int, _RecommendMemoryEntry> _recommendMemoryCache = {};

  final List<LKBook> _items = [];
  static const _recommendCachePrefix = 'home_recommend_v2_';
  List<LKBook> _recommendBooks = [];
  int _page = 0;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasMore = true;
  String? _error;
  String? _loadMoreError;
  int _requestSerial = 0;
  int _recommendSerial = 0;

  int _lastGridColumnCount = LKStore.gridColumnCount.value;
  int _anchorBookIndex = 0;
  double _anchorFraction = 0.0;
  final ScrollController _gridScrollController = ScrollController();
  final ScrollController _listScrollController = ScrollController();
  String _rankScene = 'weekly_hot';

  bool get _listMode => widget.listMode;
  bool get _showRecommend => widget.channelCode == 'hot';

  bool get _showRankSelector => widget.path == 'rank';

  double get _rankSelectorHeight =>
      60 + (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0.0, 40.0);

  @override
  void initState() {
    super.initState();
    LKClient.sessionRev.addListener(_onSessionChanged);
    LKStore.hideBraveBooks.addListener(_onHideBraveRev);
    LKStore.braveBookRevision.addListener(_onHideBraveRev);
    LKStore.gridColumnCount.addListener(_onGridColumnsChanged);
    widget.scrollToTopTrigger?.addListener(_scrollToTop);
    _hydrateFeedMemory(_feedCacheKey());
    if (_showRecommend) {
      _hydrateRecommendMemory(LKClient.shared.session.uid);
      _loadRecommend();
    }
    unawaited(_startLoad());
  }

  void _scrollToTop() {
    if (!_mountedAndCurrentTab) return;
    final c = _listMode ? _listScrollController : _gridScrollController;
    if (c.hasClients && c.offset > 0) {
      unawaited(AppMotion.scrollTo(context, c, 0));
    }
  }

  bool get _mountedAndCurrentTab => mounted && (TickerMode.valuesOf(context).enabled);

  @override
  void dispose() {
    LKClient.sessionRev.removeListener(_onSessionChanged);
    LKStore.hideBraveBooks.removeListener(_onHideBraveRev);
    LKStore.braveBookRevision.removeListener(_onHideBraveRev);
    LKStore.gridColumnCount.removeListener(_onGridColumnsChanged);
    widget.scrollToTopTrigger?.removeListener(_scrollToTop);
    _gridScrollController.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  void _onHideBraveRev() {
    if (mounted) setState(() {});
  }

  void _updateGridAnchor({
    required List<LKBook> visibleItems,
    required bool showRecommend,
    required bool showRankSelector,
  }) {
    if (!_gridScrollController.hasClients || visibleItems.isEmpty) return;
    final offset = _gridScrollController.offset;
    final headerH = (showRankSelector ? _rankSelectorHeight : 0) +
        (showRecommend
            ? _HomeRecommendCard.heightForWidth(
                MediaQuery.sizeOf(context).width)
            : 0.0);
    const topPad = 6.0;
    if (offset <= headerH) {
      _anchorBookIndex = 0;
      _anchorFraction = 0.0;
      return;
    }
    final gridOffset = offset - headerH - topPad;
    final width = MediaQuery.sizeOf(context).width - 24;
    final metrics = BookGridDelegate.computeMetrics(
      usableWidth: width,
      columnCount: _lastGridColumnCount,
      textScaler: MediaQuery.textScalerOf(context),
    );
    if (metrics.rowStride > 0 && metrics.count > 0) {
      final row = (gridOffset / metrics.rowStride).floor();
      _anchorBookIndex =
          (row * metrics.count).clamp(0, visibleItems.length - 1);
      _anchorFraction = ((gridOffset % metrics.rowStride) / metrics.rowStride)
          .clamp(0.0, 1.0);
    }
  }

  void _onGridColumnsChanged() {
    final newCount = LKStore.gridColumnCount.value;
    if (newCount == _lastGridColumnCount) return;
    if (!mounted) return;

    final hideBrave = LKStore.hideBraveBooks.value;
    final visibleItems =
        hideBrave ? _items.where((b) => !b.isBrave).toList() : _items;
    final visibleRecommend = hideBrave
        ? _recommendBooks.where((b) => !b.isBrave).toList()
        : _recommendBooks;
    final showRecommend = _showRecommend && visibleRecommend.isNotEmpty;
    final showRankSelector = _showRankSelector;

    _updateGridAnchor(
      visibleItems: visibleItems,
      showRecommend: showRecommend,
      showRankSelector: showRankSelector,
    );
    _lastGridColumnCount = newCount;
    setState(() {});

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_gridScrollController.hasClients ||
          visibleItems.isEmpty) {
        return;
      }
      final headerH = (showRankSelector ? _rankSelectorHeight : 0) +
          (showRecommend
              ? _HomeRecommendCard.heightForWidth(
                  MediaQuery.sizeOf(context).width)
              : 0.0);
      const topPad = 6.0;
      final width = MediaQuery.sizeOf(context).width - 24;
      final newMetrics = BookGridDelegate.computeMetrics(
        usableWidth: width,
        columnCount: newCount,
        textScaler: MediaQuery.textScalerOf(context),
      );
      if (newMetrics.rowStride > 0 && newMetrics.count > 0) {
        final newRow = _anchorBookIndex ~/ newMetrics.count;
        final newGridOffset = newRow * newMetrics.rowStride +
            _anchorFraction * newMetrics.rowStride;
        final targetOffset = (headerH + topPad + newGridOffset)
            .clamp(0.0, _gridScrollController.position.maxScrollExtent);
        _gridScrollController.jumpTo(targetOffset);
      }
    });
  }

  String _feedCacheKey({
    int? uid,
    String? channelCode,
    String? path,
  }) {
    return LKStore.pageCacheKey(
      kind: 'home_feed',
      uid: uid ?? LKClient.shared.session.uid,
      variant:
          '${channelCode ?? widget.channelCode}|${path ?? widget.path}${(path ?? widget.path) == 'rank' ? '|$_rankScene' : ''}',
    );
  }

  String _recommendCacheKeyFor(int uid) => '${_recommendCachePrefix}u$uid';

  void _hydrateFeedMemory(String cacheKey) {
    final entry = _feedMemoryCache[cacheKey];
    if (entry == null) return;
    if (!identical(entry.client, LKApi.client) ||
        entry.uid != LKClient.shared.session.uid ||
        entry.sessionRev != LKClient.sessionRev.value ||
        entry.cacheEpoch != LKStore.contentCacheEpoch) {
      _feedMemoryCache.remove(cacheKey);
      return;
    }
    if (entry.items.isNotEmpty) {
      _items
        ..clear()
        ..addAll(entry.items);
      _page = entry.page;
      _hasMore = entry.hasMore;
      _loading = false;
      _error = null;
      _loadMoreError = null;
    }
  }

  void _writeFeedMemory(String cacheKey, List<LKBook> items, int page,
      bool hasMore, LKClient client, int uid, int rev, int epoch) {
    if (items.isEmpty) return;
    _feedMemoryCache[cacheKey] = _FeedMemoryEntry(
      client: client,
      uid: uid,
      sessionRev: rev,
      cacheEpoch: epoch,
      items: List<LKBook>.unmodifiable(items),
      page: page,
      hasMore: hasMore,
    );
  }

  void _hydrateRecommendMemory(int uid) {
    final entry = _recommendMemoryCache[uid];
    if (entry == null) return;
    if (!identical(entry.client, LKApi.client) ||
        entry.sessionRev != LKClient.sessionRev.value ||
        entry.cacheEpoch != LKStore.contentCacheEpoch) {
      _recommendMemoryCache.remove(uid);
      return;
    }
    if (entry.books.isNotEmpty) {
      _recommendBooks = entry.books;
    }
  }

  Future<void> _startLoad() async {
    final rev = LKClient.sessionRev.value;
    final cacheKey = _feedCacheKey();
    var networkDone = false;
    final networkFuture = _load(
      1,
      false,
      silent: true,
      singlePage: true,
      onNetworkResolved: () => networkDone = true,
    );
    final cached = await LKStore.cachedBooksPage(cacheKey);
    if (!mounted ||
        networkDone ||
        rev != LKClient.sessionRev.value ||
        cacheKey != _feedCacheKey()) {
      await networkFuture;
      return;
    }
    if (cached != null && cached.isNotEmpty && _items.isEmpty) {
      setState(() {
        _items
          ..clear()
          ..addAll(cached);
        _page = 1;
        _hasMore = true;
        _error = null;
        _loadMoreError = null;
        _loading = false;
        _refreshing = true;
      });
    }
    await networkFuture;
  }

  void _onSessionChanged() {
    if (!mounted) return;
    _requestSerial++;
    _recommendSerial++;
    _feedMemoryCache.clear();
    setState(() {
      _items.clear();
      _recommendBooks = [];
      _page = 0;
      _hasMore = true;
      _error = null;
      _loadMoreError = null;
      _loading = true;
      _refreshing = false;
    });
    if (_showRecommend) unawaited(_loadRecommend());
    unawaited(_startLoad());
  }

  Future<void> _loadRecommend() async {
    final serial = ++_recommendSerial;
    final rev = LKClient.sessionRev.value;
    final client = LKApi.client;
    final epoch = LKStore.contentCacheEpoch;
    final uid = LKClient.shared.session.uid;
    final cacheKey = _recommendCacheKeyFor(uid);
    bool isCurrent() =>
        mounted &&
        serial == _recommendSerial &&
        rev == LKClient.sessionRev.value &&
        uid == LKClient.shared.session.uid;

    var networkResolved = false;
    final networkFuture = LKApi.homeRecommend(pageSize: 8);
    unawaited(networkFuture.catchError((Object _) => const <LKBook>[]));
    final prefsFuture = SharedPreferences.getInstance();

    try {
      final p = await prefsFuture;
      final raw = _recommendBooks.isEmpty ? p.getString(cacheKey) : null;
      if (raw != null && !networkResolved && isCurrent()) {
        try {
          final cached = (jsonDecode(raw) as List)
              .map((e) => LKBook.fromJson((e as Map).cast<String, dynamic>()))
              .toList();
          if (cached.isNotEmpty) {
            setState(() => _recommendBooks = cached);
          }
        } catch (_) {}
      }
      final books = await networkFuture;
      networkResolved = true;
      if (!isCurrent()) return;
      if (books.isNotEmpty) {
        _recommendMemoryCache[uid] = _RecommendMemoryEntry(
          client: client,
          sessionRev: rev,
          cacheEpoch: epoch,
          books: List<LKBook>.unmodifiable(books),
        );
        setState(() => _recommendBooks = books);
        unawaited(p.setString(
          cacheKey,
          jsonEncode(books.map((b) => b.toJson()).toList()),
        ));
      }
    } catch (_) {
      try {
        await networkFuture;
      } catch (_) {}
    }
  }

  @override
  void didUpdateWidget(FeedTab old) {
    super.didUpdateWidget(old);
    if (old.scrollToTopTrigger != widget.scrollToTopTrigger) {
      old.scrollToTopTrigger?.removeListener(_scrollToTop);
      widget.scrollToTopTrigger?.addListener(_scrollToTop);
    }
    if (old.channelCode != widget.channelCode || old.path != widget.path) {
      _requestSerial++;
      _items.clear();
      _page = 0;
      _hasMore = true;
      _error = null;
      _loadMoreError = null;
      _loading = true;
      _refreshing = false;
      _hydrateFeedMemory(_feedCacheKey());
      if (_showRecommend) {
        _hydrateRecommendMemory(LKClient.shared.session.uid);
        _loadRecommend();
      }
      unawaited(_startLoad());
    }
  }

  Future<void> _load(int page, bool append,
      {bool silent = false,
      bool forceRefresh = false,
      bool singlePage = false,
      VoidCallback? onNetworkResolved}) async {
    if (append && (_loading || _refreshing)) return;
    final serial = append ? _requestSerial : ++_requestSerial;
    final client = LKApi.client;
    final uid = LKClient.shared.session.uid;
    final rev = LKClient.sessionRev.value;
    final epoch = LKStore.contentCacheEpoch;
    final path = widget.path;
    final channelCode = widget.channelCode;
    final cacheKey = _feedCacheKey();
    final isRank = path == 'rank';
    final rankScene = _rankScene;
    final hasExisting = _items.isNotEmpty;
    setState(() {
      if (append) {
        _loading = true;
        _loadMoreError = null;
      } else if (hasExisting) {
        _refreshing = true;
        _error = null;
        _loadMoreError = null;
      } else {
        _loading = true;
        _error = null;
        _loadMoreError = null;
      }
    });
    try {
      Future<LoadedPage<LKBook>> fetchPage(int number, String cursor) async {
        final items = isRank
            ? await LKApi.rank(number,
                pageSize: 20, rankScene: rankScene, forceRefresh: forceRefresh)
            : path == '/api/bff/home-feed-v1'
                ? await LKApi.homeFeed(channelCode, number,
                    forceRefresh: forceRefresh)
                : path == '/api/bff/home-recent-updates-feed-v1'
                    ? await LKApi.homeRecentUpdatesFeed(number,
                        forceRefresh: forceRefresh)
                    : await LKApi.channelFeed(path, number,
                        forceRefresh: forceRefresh);
        return LoadedPage(
            items: items, page: number, hasMore: items.length >= 20);
      }

      final result = append
          ? await fetchPage(page, '')
          : singlePage
              ? await fetchPage(1, '')
              : await refreshPageWindow(
                  loadPage: fetchPage,
                  keyOf: (book) => book.bookId,
                  targetItems: _items.length.clamp(0, 100),
                  isCurrent: () => mounted && serial == _requestSerial,
                );
      if (!mounted || serial != _requestSerial) return;
      onNetworkResolved?.call();
      final items = append
          ? mergePagedItems(_items, result.items, keyOf: (book) => book.bookId)
          : result.items;
      _writeFeedMemory(
          cacheKey, items, result.page, result.hasMore, client, uid, rev, epoch);
      setState(() {
        _items
          ..clear()
          ..addAll(items);
        _page = result.page;
        _hasMore = result.hasMore;
        _error = null;
        _loadMoreError = null;
        _loading = false;
        _refreshing = false;
      });
      unawaited(LKStore.cacheBooksPage(cacheKey, _items));
    } catch (e) {
      if (mounted && serial == _requestSerial) {
        onNetworkResolved?.call();
        if (append) {
          setState(() => _loadMoreError = e.toString());
        } else if (_items.isEmpty) {
          setState(() => _error = e.toString());
        } else {
          _showRefreshError();
        }
      }
    } finally {
      if (mounted && serial == _requestSerial) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _refresh() async {
    final requests = <Future<void>>[_load(1, false, forceRefresh: true)];
    if (_showRecommend) requests.add(_loadRecommend());
    await Future.wait(requests);
  }

  int? _rankOf(int i) => null;

  void _selectRankScene(String scene) {
    if (scene == _rankScene || !_showRankSelector) return;
    _requestSerial++;
    if (!_listMode && _gridScrollController.hasClients) {
      _gridScrollController.jumpTo(0);
    }
    if (_listMode && _listScrollController.hasClients) {
      _listScrollController.jumpTo(0);
    }
    setState(() {
      _rankScene = scene;
      _items.clear();
      _page = 0;
      _hasMore = true;
      _error = null;
      _loadMoreError = null;
      _loading = true;
      _refreshing = false;
      _hydrateFeedMemory(_feedCacheKey());
    });
    unawaited(_startLoad());
  }

  Widget _rankSelector() {
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: _rankSelectorHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final (label, icon, value) in [
              ('综合热度', Icons.local_fire_department_rounded, 'weekly_hot'),
              ('新书', Icons.auto_stories_rounded, 'daily_fresh'),
            ])
              M3ChoiceChip(
                icon: icon,
                label: label,
                selected: _rankScene == value,
                onSelected: (_) => _selectRankScene(value),
              ),
          ],
        ),
      ),
    );
  }

  void _showRefreshError() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _items.isEmpty) return;
      showFloatingPrompt(context, '连接失败，请检查网络连接');
    });
  }

  Widget _loadMoreFooter() {
    if (_loadMoreError != null) {
      return Center(
        child: TextButton.icon(
          onPressed: () => _load(_page + 1, true),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('加载失败，点击重试'),
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_loading && !_refreshing) _load(_page + 1, true);
    });
    return const Padding(
      padding: EdgeInsets.all(12),
      child: LkLoadingIndicator(),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null && _items.isEmpty) {
      return _refreshableHint(icon: Icons.wifi_off_rounded, text: _error!);
    }
    if (_items.isEmpty && _loading) {
      return MotionRefreshIndicator(
        onRefresh: _refresh,
        child: const ScrollableStatus(child: LkLoadingIndicator()),
      );
    }
    if (_items.isEmpty) {
      return _refreshableHint(
          icon: Icons.inbox_outlined, text: '没有获取到内容,请点击重试');
    }

    final hideBrave = LKStore.hideBraveBooks.value;
    final visibleItems =
        hideBrave ? _items.where((b) => !b.isBrave).toList() : _items;
    final visibleRecommend = hideBrave
        ? _recommendBooks.where((b) => !b.isBrave).toList()
        : _recommendBooks;
    final showRecommend = _showRecommend && visibleRecommend.isNotEmpty;
    final showRankSelector = _showRankSelector;

    if (visibleItems.isEmpty) {
      return MotionRefreshIndicator(
        onRefresh: _refresh,
        child: Stack(
          children: [
            ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                if (showRankSelector) _rankSelector(),
                if (showRecommend) _HomeRecommendCard(books: visibleRecommend),
                FilteredListContinuation(
                  message: '当前列表作品已根据“隐藏勇者书籍”设置过滤',
                  hasMore: _hasMore,
                  loading: _loading || _refreshing,
                  error: _loadMoreError,
                  pageKey: _page,
                  onLoadMore: () => _load(_page + 1, true),
                )
              ],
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
      );
    }

    final listView = CustomScrollView(
      controller: _listScrollController,
      scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (showRankSelector) SliverToBoxAdapter(child: _rankSelector()),
        if (showRecommend)
          SliverToBoxAdapter(
            child: _HomeRecommendCard(books: visibleRecommend),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
              10, 1, 10, 12 + MediaQuery.paddingOf(context).bottom),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (_, i) {
                if (i >= visibleItems.length) {
                  return _loadMoreFooter();
                }
                final book = visibleItems[i];
                return BookCard(
                  key: ValueKey(book.bookId),
                  book: book,
                  rank: _rankOf(i),
                  onLongPress: () => showHomeBookActions(context, book),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => BookDetailPage(bookId: book.bookId)),
                  ),
                );
              },
              childCount: visibleItems.length + (_hasMore ? 1 : 0),
            ),
          ),
        ),
      ],
    );

    final gridView = CustomScrollView(
        controller: _gridScrollController,
        scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (showRankSelector) SliverToBoxAdapter(child: _rankSelector()),
          if (showRecommend)
            SliverToBoxAdapter(
                child: _HomeRecommendCard(books: visibleRecommend)),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
                12, 6, 12, 12 + MediaQuery.paddingOf(context).bottom),
            sliver: SliverGrid(
              gridDelegate: bookGridDelegate(context),
              delegate: SliverChildBuilderDelegate(
                (_, i) {
                  if (i >= visibleItems.length) {
                    return _loadMoreFooter();
                  }
                  final book = visibleItems[i];
                  return BookGridCard(
                    key: ValueKey(book.bookId),
                    book: book,
                    rank: _rankOf(i),
                    onLongPress: () => showHomeBookActions(context, book),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => BookDetailPage(bookId: book.bookId)),
                    ),
                  );
                },
                childCount: visibleItems.length + (_hasMore ? 1 : 0),
              ),
            ),
          ),
        ],
    );

    return MotionRefreshIndicator(
      onRefresh: _refresh,
      child: Stack(
        children: [
          _listMode ? listView : gridView,
          if (_refreshing)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: MotionLinearProgressIndicator(minHeight: 2),
            ),
        ],
      ),
    );
  }

  Widget _refreshableHint({required IconData icon, required String text}) {
    return MotionRefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.7,
            child: _feedHint(
              icon: icon,
              text: text,
              onRetry: () => _refresh(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _feedHint(
      {required IconData icon,
      required String text,
      required VoidCallback onRetry}) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 44,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonal(
                  onPressed: onRetry,
                  child: const Text('重试'),
                ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const NetworkDiagnosticPage(),
                    ),
                  ),
                  icon: const Icon(Icons.network_check_rounded, size: 16),
                  label: const Text('网络诊断'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeRecommendCard extends StatelessWidget {
  final List<LKBook> books;

  static double _coverWidthFor(double screenWidth) =>
      screenWidth >= 600 ? 112 : 96;

  static double heightForWidth(double screenWidth) =>
      82 + _coverWidthFor(screenWidth) * (4 / 3);

  const _HomeRecommendCard({
    required this.books,
  });

  @override
  Widget build(BuildContext context) {
    if (books.isEmpty) return const SizedBox.shrink();
    final itemWidth = _coverWidthFor(MediaQuery.sizeOf(context).width);
    final coverHeight = itemWidth * (4 / 3);
    final titleHeight =
        (MediaQuery.textScalerOf(context).scale(12.5) * 1.35 * 2 + 8)
            .ceilToDouble()
            .clamp(36.0, 96.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 22),
            child: Row(
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 12,
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '好书推荐',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: coverHeight + titleHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              itemCount: books.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, i) {
                final book = books[i];
                return SizedBox(
                  width: itemWidth,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onLongPress: () => showHomeBookActions(context, book),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => BookDetailPage(bookId: book.bookId)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CoverImage(
                          url: book.coverUrl,
                          bookId: book.bookId,
                          accessStatus: book.accessStatus,
                          width: itemWidth,
                          height: coverHeight,
                          radius: 8,
                          isBrave: book.isBrave,
                        ),
                        const SizedBox(height: 5),
                        Text(
                          book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: itemWidth > 100 ? 12 : 11.5,
                            height: 1.25,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class SectionTab extends StatefulWidget {
  const SectionTab({super.key});

  @override
  State<SectionTab> createState() => _SectionTabState();
}

class _SectionTabState extends State<SectionTab> {
  static const _sections = [
    (
      Icons.auto_stories_rounded,
      '轻小说',
      '日轻翻译 / 文库本',
      '/api/bff/home-lightnovel-feed-v1'
    ),
    (
      Icons.lightbulb_outline_rounded,
      '原创',
      '站内原创作品',
      '/api/bff/home-original-feed-v1'
    ),
    (Icons.groups_2_outlined, '同人', '同人 / 二创', '/api/bff/home-fanfic-feed-v1'),
    (
      Icons.menu_book_outlined,
      'EPUB',
      'EPUB 电子书',
      '/api/bff/home-epub-feed-v1'
    ),
  ];

  final Map<String, List<LKBook>> _latest = {};
  bool _refreshed = false;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    LKStore.hideBraveBooks.addListener(_onBookAccessChanged);
    LKStore.braveBookRevision.addListener(_onBookAccessChanged);
    _init();
  }

  void _onBookAccessChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    LKStore.hideBraveBooks.removeListener(_onBookAccessChanged);
    LKStore.braveBookRevision.removeListener(_onBookAccessChanged);
    super.dispose();
  }

  Future<void> _init() async {
    await _loadCache();
    await _refreshAll();
  }

  String _cacheKey(String path) => 'section_latest_$path';

  Future<void> _loadCache() async {
    final p = await SharedPreferences.getInstance();
    for (final s in _sections) {
      final raw = p.getString(_cacheKey(s.$4));
      if (raw == null) continue;
      try {
        final list = (jsonDecode(raw) as List)
            .map((e) => LKBook.fromJson((e as Map).cast<String, dynamic>()))
            .toList();
        if (!mounted) return;
        unawaited(LKStore.markBooksBrave(
            list.where((book) => book.isBrave).map((book) => book.bookId)));
        setState(() => _latest[s.$4] = list);
      } catch (_) {}
    }
  }

  Future<void> _refreshAll() async {
    if (_refreshing) return;
    _refreshing = true;
    final p = await SharedPreferences.getInstance();
    try {
      for (final s in _sections) {
        try {
          final items = await LKApi.channelFeed(s.$4, 1, pageSize: 5);
          final top = items.take(5).toList();
          if (!mounted) return;
          setState(() => _latest[s.$4] = top);
          await p.setString(
              _cacheKey(s.$4), jsonEncode(top.map(_bookJson).toList()));
        } catch (_) {}
      }
      if (mounted) setState(() => _refreshed = true);
    } finally {
      _refreshing = false;
    }
  }

  static Map<String, dynamic> _bookJson(LKBook b) => {
        'book_id': b.bookId,
        'title': b.title,
        'author_name': b.authorName,
        'cover_url': b.coverUrl,
        'is_brave': b.isBrave ? 1 : 0,
        'book_access_state': b.accessStatus.name,
      };

  void _openBook(LKBook b) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => BookDetailPage(bookId: b.bookId)),
    );
  }

  Widget _latestRow(String path) {
    final source = _latest[path];
    final items = LKStore.hideBraveBooks.value
        ? source?.where((book) => !book.isBrave).toList(growable: false)
        : source;
    if (items == null || items.isEmpty) return const SizedBox.shrink();
    final titleLine = MediaQuery.textScalerOf(context).scale(12) * 1.3;
    final rowH = 191 + 6 + titleLine * 2 + 10;
    return SizedBox(
      height: rowH,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, i) {
          final b = items[i];
          return SizedBox(
            width: 143,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _openBook(b),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CoverImage(
                        url: b.coverUrl,
                        bookId: b.bookId,
                        accessStatus: b.accessStatus,
                        width: 143,
                        height: 191,
                        radius: 10,
                        isBrave: b.isBrave),
                    const SizedBox(height: 6),
                    Text(
                      b.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ]),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MotionRefreshIndicator(
      onRefresh: _refreshAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Text('分区',
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: scheme.onSurface)),
          const SizedBox(height: 4),
          Text('按类型浏览作品,每类附最新五部',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
          const SizedBox(height: 14),
          ..._sections.map((s) {
            final latest = _latest[s.$4];
            final loading = (latest == null || latest.isEmpty) && !_refreshed;
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: Column(children: [
                  InkWell(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => ChannelPage(path: s.$4, label: s.$2)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(s.$1, color: scheme.primary, size: 24),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(s.$2,
                                    style: const TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w600)),
                                Text(s.$3,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.onSurfaceVariant)),
                              ]),
                        ),
                        Icon(Icons.chevron_right_rounded,
                            color: scheme.onSurfaceVariant),
                      ]),
                    ),
                  ),
                  if (latest != null && latest.isNotEmpty) _latestRow(s.$4),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 14),
                      child: LkLoadingIndicator(
                        minHeight: 32,
                        size: 16,
                        strokeWidth: 2,
                      ),
                    ),
                ]),
              ),
            );
          }),
        ],
      ),
    );
  }
}

class CloudHistoryTab extends StatefulWidget {
  const CloudHistoryTab({super.key});

  @override
  State<CloudHistoryTab> createState() => _CloudHistoryTabState();
}

class _CloudHistoryTabState extends State<CloudHistoryTab> {
  List<dynamic> _items = [];
  String? _error;
  bool _loading = true;
  bool _loadingMore = false;
  int _page = 1;
  bool _hasMore = true;
  Object? _loadMoreError;
  final Set<int> _pendingDeletes = {};
  final Map<int, int> _itemGenerations = {};
  int _epoch = 0;
  int _loadRevision = 0;
  int _mutationRevision = 0;

  (int, String) get _identity =>
      (LKClient.shared.session.uid, LKClient.shared.session.securityKey);

  @override
  void initState() {
    super.initState();
    LKStore.hideBraveBooks.addListener(_onHideBraveRev);
    LKStore.braveBookRevision.addListener(_onHideBraveRev);
    LKClient.sessionRev.addListener(_onSessionChanged);
    _load();
  }

  @override
  void dispose() {
    LKStore.hideBraveBooks.removeListener(_onHideBraveRev);
    LKStore.braveBookRevision.removeListener(_onHideBraveRev);
    LKClient.sessionRev.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onHideBraveRev() {
    if (mounted) setState(() {});
  }

  void _onSessionChanged() {
    _epoch++;
    _items = [];
    _pendingDeletes.clear();
    _itemGenerations.clear();
    _page = 1;
    _hasMore = true;
    _loadingMore = false;
    _load();
  }

  Future<void> _load({bool loadMore = false}) async {
    if (loadMore) {
      if (_loading || _loadingMore || !_hasMore) return;
    }
    final epoch = _epoch;
    final identity = _identity;
    final revision = ++_loadRevision;
    final mutation = _mutationRevision;
    final hadPendingDeletes = _pendingDeletes.isNotEmpty;
    final targetPage = loadMore ? _page + 1 : 1;

    bool isCurrent() =>
        mounted &&
        epoch == _epoch &&
        identity == _identity &&
        revision == _loadRevision;
    setState(() {
      if (loadMore) {
        _loadingMore = true;
        _loadMoreError = null;
      } else {
        _loading = _items.isEmpty;
        _error = null;
      }
    });
    try {
      if (!LKClient.shared.session.isLoggedIn) {
        setState(() {
          _error = '未登录';
          _items = [];
        });
        return;
      }
      final items = await LKApi.cloudHistory(targetPage, pageSize: 20);
      if (!isCurrent()) return;
      if (!hadPendingDeletes &&
          _pendingDeletes.isEmpty &&
          mutation == _mutationRevision) {
        setState(() {
          if (loadMore) {
            final existingIds = _items.map((e) => e.bookId).toSet();
            for (final item in items) {
              if (existingIds.add(item.bookId)) {
                _items.add(item);
              }
            }
            _page = targetPage;
            _hasMore = items.length >= 20;
          } else {
            _items = items;
            _page = 1;
            _hasMore = items.length >= 20;
          }
        });
      }
    } catch (e) {
      if (!mounted || !isCurrent()) return;
      if (loadMore) {
        setState(() => _loadMoreError = e);
      } else if (_items.isEmpty) {
        setState(() => _error = e.toString());
      } else {
        showLkError(context, e);
      }
    } finally {
      if (isCurrent()) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  Future<void> _deleteHistory(dynamic item) async {
    final int bookId = item.bookId;
    if (_pendingDeletes.contains(bookId)) return;
    final epoch = _epoch;
    final identity = _identity;
    bool isCurrent() => mounted && epoch == _epoch && identity == _identity;
    setState(() {
      _pendingDeletes.add(bookId);
      _mutationRevision++;
    });
    try {
      await LKApi.deleteHistory(bookId);
      if (!mounted || !isCurrent()) return;
      setState(() {
        _pendingDeletes.remove(bookId);
        _items.removeWhere((h) => h.bookId == bookId);
        _mutationRevision++;
      });
      showLkSnackBar(
        context,
        '已删除《${item.title}》的阅读记录',
        tone: LkNoticeTone.success,
      );
    } catch (e) {
      if (!mounted || !isCurrent()) return;
      setState(() {
        _pendingDeletes.remove(bookId);
        _itemGenerations[bookId] = (_itemGenerations[bookId] ?? 0) + 1;
        _mutationRevision++;
      });
      showLkError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_error == '未登录') {
      return Center(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text('登录后可同步网页端阅读记录',
              style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          FilledButton(
              onPressed: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const LoginPage()))
                  .then((_) => _load()),
              child: const Text('去登录')),
        ]),
      );
    }
    if (_loading && _items.isEmpty) {
      return MotionRefreshIndicator(
        onRefresh: _load,
        child: const ScrollableStatus(child: LkLoadingIndicator()),
      );
    }
    if (_error != null && _items.isEmpty) {
      return MotionRefreshIndicator(
        onRefresh: _load,
        child: ScrollableStatus(
          child: ContentStateView(
            message: _error!,
            onRetry: _load,
          ),
        ),
      );
    }
    final hideBrave = LKStore.hideBraveBooks.value;
    final visibleItems = _items
        .where((h) =>
            !_pendingDeletes.contains(h.bookId) &&
            (!hideBrave || h is! LKHistoryItem || !h.isBrave))
        .toList();

    if (visibleItems.isEmpty) {
      return MotionRefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.5,
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.history_rounded,
                        size: 48,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
                    const SizedBox(height: 12),
                    Text('暂无阅读历史',
                        style: TextStyle(
                            color: scheme.onSurfaceVariant, fontSize: 14)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    final showFooter = _hasMore || _loadingMore || _loadMoreError != null;
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollUpdateNotification &&
            n.metrics.pixels > 0 &&
            n.metrics.extentAfter < 240 &&
            _hasMore &&
            !_loadingMore &&
            !_loading) {
          unawaited(_load(loadMore: true));
        }
        return false;
      },
      child: MotionRefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(
            bottom: 16 + MediaQuery.paddingOf(context).bottom,
          ),
          itemCount: visibleItems.length + (showFooter ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 2),
          itemBuilder: (_, i) {
            if (i == visibleItems.length) {
              return _historyFooter();
            }
            final h = visibleItems[i];
            final bookId = h.bookId;
            return Dismissible(
              key: ValueKey(
                  'history-$_epoch-$bookId-${_itemGenerations[bookId] ?? 0}'),
              direction: DismissDirection.endToStart,
              background: Container(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                alignment: Alignment.centerRight,
                decoration: BoxDecoration(
                  color: scheme.error,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.delete_outline_rounded,
                        color: scheme.onError, size: 22),
                    const SizedBox(width: 6),
                    Text(
                      '删除',
                      style: TextStyle(
                        color: scheme.onError,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              onDismissed: (_) => _deleteHistory(h),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Material(
                  color: Theme.of(context).cardTheme.color,
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => BookDetailPage(bookId: h.bookId)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(children: [
                        CoverImage(
                            url: h.coverUrl,
                            bookId: h.bookId,
                            accessStatus: h is LKHistoryItem
                                ? h.accessStatus
                                : BookAccessStatus.unknown,
                            width: 50,
                            height: 66,
                            radius: 8,
                            isBrave: h is LKHistoryItem ? h.isBrave : false),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${h.title} · ${h.authorName}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        height: 1.3)),
                                const SizedBox(height: 4),
                                if (h.chapterTitle.isNotEmpty)
                                  Text('读到 ${h.chapterTitle}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 12, color: scheme.primary)),
                                const SizedBox(height: 6),
                                if (h.progressPercent > 0)
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: (h.progressPercent / 100)
                                          .clamp(0.0, 1.0),
                                      minHeight: 5,
                                      backgroundColor:
                                          scheme.surfaceContainerHighest,
                                    ),
                                  ),
                                const SizedBox(height: 5),
                                Text(
                                  [
                                    if (h.progressPercent > 0)
                                      '进度 ${h.progressPercent}%',
                                    if (h.lastReadAt.isNotEmpty) h.lastReadAt,
                                    if (h.unreadChapters > 0)
                                      '未读 ${h.unreadChapters} 章',
                                  ].join(' · '),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.onSurfaceVariant),
                                ),
                              ]),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _historyFooter() {
    if (_loadingMore) {
      return const LkLoadingIndicator(
        minHeight: 56,
        size: 22,
        strokeWidth: 2,
      );
    }
    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _load(loadMore: true),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    return const SizedBox(height: 8);
  }
}

class MyTab extends StatefulWidget {
  final VoidCallback? onOpenShelf;

  const MyTab({super.key, this.onOpenShelf});

  @override
  State<MyTab> createState() => _MyTabState();
}

class _MyTabState extends State<MyTab> {
  int _loadedUid = 0;
  LKMyProfile? _profile;
  List<LKMedal> _medals = const [];
  bool _profileLoading = false;
  String? _profileError;
  int _profileRequest = 0;
  LKMessageSummary _messageSummary = const LKMessageSummary();

  @override
  void initState() {
    super.initState();
    LKClient.sessionRev.addListener(_onRev);
    LKClient.profileRefreshRev.addListener(_onRev);
    LKClient.followChanged.addListener(_onFollowChanged);
    _reloadProfile();
  }

  @override
  void dispose() {
    LKClient.sessionRev.removeListener(_onRev);
    LKClient.profileRefreshRev.removeListener(_onRev);
    LKClient.followChanged.removeListener(_onFollowChanged);
    super.dispose();
  }

  void _onFollowChanged() {
    if (LKClient.followChanged.value?.viewerUid ==
        LKClient.shared.session.uid) {
      unawaited(_reloadProfile());
    }
  }

  void _onRev() {
    _reloadProfile();
    if (mounted) setState(() {});
  }

  Future<void> _reloadProfile({bool waitForMessages = false}) async {
    final session = LKClient.shared.session;
    final request = ++_profileRequest;
    if (!session.isLoggedIn) {
      _loadedUid = 0;
      if (mounted) {
        setState(() {
          _profile = null;
          _medals = const [];
          _profileLoading = false;
          _profileError = null;
          _messageSummary = const LKMessageSummary();
        });
      }
      return;
    }
    final switchedAccount = session.uid != _loadedUid;
    _loadedUid = session.uid;
    if (mounted) {
      setState(() {
        if (switchedAccount) {
          _profile = null;
          _medals = const [];
          _messageSummary = const LKMessageSummary();
        }
        _profileLoading = true;
        _profileError = null;
      });
    } else {
      _profileLoading = true;
      _profileError = null;
      if (switchedAccount) {
        _profile = null;
        _medals = const [];
        _messageSummary = const LKMessageSummary();
      }
    }
    final messageSummaryFuture = _reloadMessageSummary(request);
    if (!waitForMessages) unawaited(messageSummaryFuture);
    final profileFuture = LKApi.myProfile();
    unawaited(profileFuture.catchError((Object _) => LKMyProfile()));
    final medalsFuture = _loadMedalsSafely();
    final cached = await Future.wait<Object?>([
      LKStore.cachedMyProfile(session.uid),
      LKStore.cachedMedals(session.uid),
    ]);
    final cachedProfile = cached[0] as LKMyProfile?;
    final cachedMedals = cached[1] as List<LKMedal>?;
    if (!mounted || request != _profileRequest) return;
    if (cachedProfile != null ||
        (_medals.isEmpty && cachedMedals != null && cachedMedals.isNotEmpty)) {
      setState(() {
        if (cachedProfile != null) _profile = cachedProfile;
        if (_medals.isEmpty) {
          _medals = cachedMedals ?? cachedProfile?.medals ?? const [];
        }
        _profileError = null;
      });
    }
    try {
      if (_profile == null) {
        final results = await Future.wait<Object?>([profileFuture, medalsFuture]);
        if (!mounted || request != _profileRequest) return;
        final profile = results[0]! as LKMyProfile;
        final loadedMedals = results[1] as List<LKMedal>?;
        YomiruAvatarCache.precache(context, [profile.avatar, session.avatar]);
        final nextMedals = loadedMedals ??
            (profile.medals.isNotEmpty
                ? profile.medals
                : (cachedMedals ?? const <LKMedal>[]));
        setState(() {
          _profile = profile;
          _medals = nextMedals;
          _profileLoading = false;
          _profileError = null;
        });
        unawaited(LKStore.cacheMyProfile(session.uid, profile));
        if (nextMedals.isNotEmpty) {
          unawaited(LKStore.cacheMedals(session.uid, nextMedals));
        }
      } else {
        final profile = await profileFuture;
        if (mounted) {
          YomiruAvatarCache.precache(context, [profile.avatar, session.avatar]);
        }
        if (!mounted || request != _profileRequest) return;
        final initialMedals = profile.medals.isNotEmpty
            ? profile.medals
            : (_medals.isNotEmpty
                ? _medals
                : (cachedMedals ?? const <LKMedal>[]));
        setState(() {
          _profile = profile;
          _medals = initialMedals;
          _profileLoading = false;
          _profileError = null;
        });
        unawaited(LKStore.cacheMyProfile(session.uid, profile));

        final loadedMedals = await medalsFuture;
        if (!mounted || request != _profileRequest) return;
        if (loadedMedals != null) {
          setState(() => _medals = loadedMedals);
          unawaited(LKStore.cacheMedals(session.uid, loadedMedals));
        } else if (initialMedals.isNotEmpty) {
          unawaited(LKStore.cacheMedals(session.uid, initialMedals));
        }
      }
    } catch (_) {
      final loadedMedals = await medalsFuture;
      if (!mounted || request != _profileRequest) return;
      setState(() {
        if (loadedMedals != null) _medals = loadedMedals;
        _profileLoading = false;
        _profileError = _profile == null ? '个人资料加载失败，点击重试' : null;
      });
      if (loadedMedals != null) {
        unawaited(LKStore.cacheMedals(session.uid, loadedMedals));
      }
    }
    if (waitForMessages) await messageSummaryFuture;
  }

  Future<List<LKMedal>?> _loadMedalsSafely() async {
    try {
      return await LKApi.myMedals();
    } catch (_) {
      return null;
    }
  }

  Future<void> _reloadMessageSummary(int request) async {
    try {
      final summary = await LKApi.messageUnread();
      if (!mounted || request != _profileRequest) return;
      setState(() => _messageSummary = summary);
    } catch (_) {
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = LKClient.shared.session;
    final scheme = Theme.of(context).colorScheme;
    final profile = _profile;
    final avatar =
        profile?.avatar.isNotEmpty == true ? profile!.avatar : s.avatar;
    final nickname =
        profile?.nickname.isNotEmpty == true ? profile!.nickname : s.nickname;
    final profileUid = profile != null && profile.uid > 0 ? profile.uid : s.uid;
    return MotionRefreshIndicator(
      onRefresh: () => _reloadProfile(waitForMessages: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                InkWell(
                  onTap: s.isLoggedIn && profileUid > 0
                      ? () => openUserProfile(context, profileUid)
                      : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const LoginPage()),
                          ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Row(children: [
                          Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: scheme.outline.withValues(alpha: 0.55),
                                  width: 2),
                            ),
                            child: CircleAvatar(
                              radius: 28,
                              backgroundColor: scheme.surfaceContainerHighest,
                              backgroundImage:
                                  YomiruAvatarCache.providerOrNull(avatar),
                              child: YomiruAvatarCache.providerOrNull(avatar) ==
                                      null
                                  ? Icon(Icons.person,
                                      size: 30, color: scheme.onSurfaceVariant)
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(s.isLoggedIn ? nickname : '未登录',
                                      style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          color: scheme.onSurface)),
                                  const SizedBox(height: 3),
                                  Text(
                                      s.isLoggedIn
                                          ? 'UID: ${s.uid}'
                                          : '登录后可同步书架、阅读进度、书评与消息',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: scheme.onSurfaceVariant)),
                                ]),
                          ),
                          Icon(Icons.chevron_right_rounded,
                              color: scheme.onSurfaceVariant),
                        ]),
                        if (s.isLoggedIn && _medals.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          _headerMedalStrip(_medals),
                        ],
                      ],
                    ),
                  ),
                ),
                if (s.isLoggedIn) ...[
                  const LkFadedDivider(),
                  if (_profileLoading && profile == null)
                    const LkLoadingIndicator(
                      minHeight: 48,
                      size: 22,
                      strokeWidth: 2,
                    ),
                  if (profile != null) _profileSummary(profile),
                  if (_profileError != null && profile == null)
                    ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text(_profileError!),
                      trailing: TextButton(
                        onPressed: _reloadProfile,
                        child: const Text('重试'),
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          AppSettingsGroup(
            children: [
              if (s.isLoggedIn) ...[
                _row(
                    context,
                    Icons.card_giftcard_outlined,
                    '任务中心',
                    () => Navigator.push(context,
                        MaterialPageRoute(builder: (_) => const WelfarePage()))),
                _row(context, Icons.chat_bubble_outline, '消息中心', () async {
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const MessagesPage()));
                  if (mounted) {
                    unawaited(_reloadMessageSummary(_profileRequest));
                  }
                }, badgeCount: _messageSummary.unreadCount),
                _row(
                    context,
                    Icons.military_tech_outlined,
                    '勋章中心',
                    () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const MedalCenterPage()))),
              ],
              _row(
                  context,
                  Icons.settings_outlined,
                  '设置',
                  () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const SettingsPage()))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(
      BuildContext context, IconData icon, String title, VoidCallback onTap,
      {String? subtitle, int badgeCount = 0}) {
    return ListTile(
      leading: AppSettingIcon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (badgeCount > 0) ...[
            Badge(label: Text(badgeCount > 99 ? '99+' : '$badgeCount')),
            const SizedBox(width: 8),
          ],
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
      onTap: onTap,
    );
  }

  void _showMedalName(String name) {
    showFloatingPrompt(context, name.isEmpty ? '未知勋章' : name);
  }

  Future<void> _confirmOpenBraveQuiz() async {
    final open = await showDialog<bool>(
      animationStyle: AppMotion.style(context),
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('进入勇者考试？'),
        content: const Text(
          '完成 50 道轻国知识题并达到 60 分，即可获得勇者身份。每天仅可提交一次。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('暂不进入'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('进入考试'),
          ),
        ],
      ),
    );
    if (open == true && mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const BraveQuizPage()),
      );
    }
  }

  Future<void> _showRankExpSheet(LKRankProgress rank) async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      sheetAnimationStyle: AppMotion.style(context),
      builder: (sheetCtx) {
        final scheme = Theme.of(sheetCtx).colorScheme;
        return M3MenuSheet(
          title: '身份组升级经验',
          icon: Icons.workspace_premium_outlined,
          description:
              '当前 ${formatLKExpNumber(rank.exp)} 经验 · ${rank.nextHintText}',
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: rank.totalProgress,
                minHeight: 6,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 14),
            for (final tier in kLKRankTiers)
              Builder(builder: (_) {
                final isCurrent = tier.name == rank.current.name;
                final reached = rank.exp >= tier.minExp;
                return Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? scheme.primaryContainer.withValues(alpha: 0.75)
                        : scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    border: isCurrent
                        ? Border.all(
                            color: scheme.primary.withValues(alpha: 0.5))
                        : null,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        reached
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 18,
                        color: isCurrent
                            ? scheme.primary
                            : (reached
                                ? scheme.primary.withValues(alpha: 0.7)
                                : scheme.outline),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        tier.name,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight:
                              isCurrent ? FontWeight.w700 : FontWeight.w500,
                          color: isCurrent
                              ? scheme.onPrimaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                      if (isCurrent) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: scheme.onPrimary,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      Text(
                        '${formatLKExpNumber(tier.minExp)} 经验起',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              isCurrent ? FontWeight.w600 : FontWeight.normal,
                          color: isCurrent
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        );
      },
    );
  }

  Widget _profileSummary(LKMyProfile profile) {
    final rank = profile.exp != null ? lkRankProgressForExp(profile.exp!) : null;
    final levelText = profile.levelName.isNotEmpty
        ? profile.levelName
        : (rank?.current.name ?? '等级未知');
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _profileChip(Icons.workspace_premium_outlined, levelText,
                  onTap: rank == null ? null : () => _showRankExpSheet(rank)),
              _profileChip(
                Icons.monetization_on_outlined,
                '${profile.coin} 轻币',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const WelfareCoinRecordsPage()),
                ),
              ),
              _profileChip(
                profile.isBrave ? Icons.shield_outlined : Icons.person_outline,
                profile.isBrave ? '勇者' : '普通用户',
                onTap: profile.isBrave ? null : _confirmOpenBraveQuiz,
              ),
            ],
          ),
          if (rank != null) ...[
            const SizedBox(height: 10),
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _showRankExpSheet(rank),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            rank.compactExpText,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.help_outline_rounded,
                          size: 15,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: rank.totalProgress,
                        minHeight: 5,
                        backgroundColor: scheme.surfaceContainerHighest,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              _profileAction(
                '粉丝',
                profile.followersCount,
                () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const FollowListPage(initialTab: 1)),
                ),
              ),
              _profileAction(
                '关注',
                profile.followingCount,
                () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const FollowListPage()),
                ),
              ),
              _profileAction(
                '书架',
                profile.bookshelfCount,
                widget.onOpenShelf ??
                    () => Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => const ShelfPage()),
                        ),
              ),
              _profileAction(
                '历史',
                profile.historyCount,
                () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('阅读历史')),
                      body: const CloudHistoryTab(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _profileAction(String label, int? value, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              Text(value == null ? '—' : '$value',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 2),
              Text(label,
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _headerMedalStrip(List<LKMedal> medals) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: medals.take(5).map((medal) {
          return Tooltip(
            message: medal.name,
            child: GestureDetector(
              onTap: () => _showMedalName(medal.name),
              child: CircleAvatar(
                radius: 16,
                backgroundColor:
                    Theme.of(context).colorScheme.surfaceContainerHighest,
                backgroundImage: YomiruMedalCache.providerOrNull(medal.image),
                child: YomiruMedalCache.providerOrNull(medal.image) == null
                    ? const Icon(Icons.military_tech, size: 18)
                    : null,
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _profileChip(IconData icon, String label,
      {Color? color, VoidCallback? onTap}) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: isDark
            ? scheme.surfaceContainerHighest.withValues(alpha: 0.4)
            : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: color?.withValues(alpha: 0.5) ??
              scheme.outlineVariant.withValues(alpha: 0.3),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color ?? scheme.primary),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
    return onTap == null
        ? child
        : InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: onTap,
            child: child,
          );
  }
}

class _LiquidGlassListeningDockOverlay extends StatelessWidget {
  const _LiquidGlassListeningDockOverlay({
    required this.barFrac,
    required this.outerBottomPadding,
    required this.keyboardInset,
  });

  final ValueNotifier<double> barFrac;
  final double outerBottomPadding;
  final double keyboardInset;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ListeningNow.instance,
        barFrac,
        LKStore.glassConfiguration,
      ]),
      builder: (context, _) {
        final now = ListeningNow.instance;
        if ((!now.active || now.session == null) && !now.hasErrorBanner) {
          return const SizedBox.shrink();
        }
        final optics =
            LKStore.glassConfigurationFor(MediaQuery.sizeOf(context));
        final fraction = optics.keepVisibleOnScroll
            ? 1.0
            : barFrac.value.clamp(0.0, 1.0).toDouble();
        final navVisible = fraction > 0.01 && keyboardInset == 0;
        final navBarHeight = liquidGlassBarHeight(context, optics);
        final navBottomMargin =
            math.max(outerBottomPadding, optics.floatingHeight);
        const dockGap = 10.0;
        final dockBottom = navVisible
            ? navBottomMargin + (navBarHeight + dockGap) * fraction
            : (keyboardInset > 0 ? 10.0 : navBottomMargin);
        return Padding(
          padding: EdgeInsets.only(bottom: dockBottom),
          child: Center(
            child: ListeningDock(
              liquidGlass: true,
              glassConfiguration: optics,
            ),
          ),
        );
      },
    );
  }
}

class _DockedListeningDockOverlay extends StatelessWidget {
  const _DockedListeningDockOverlay({
    required this.barFrac,
    required this.outerBottomPadding,
    required this.keyboardInset,
  });

  final ValueNotifier<double> barFrac;
  final double outerBottomPadding;
  final double keyboardInset;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ListeningNow.instance,
        barFrac,
      ]),
      builder: (context, _) {
        final now = ListeningNow.instance;
        if ((!now.active || now.session == null) && !now.hasErrorBanner) {
          return const SizedBox.shrink();
        }
        final fraction = barFrac.value.clamp(0.0, 1.0).toDouble();
        final extraBottom =
            keyboardInset > 0 ? 0.0 : outerBottomPadding * (1.0 - fraction);
        return Padding(
          padding: EdgeInsets.only(bottom: 8.0 + extraBottom),
          child: const ListeningDock(),
        );
      },
    );
  }
}

class _FeedMemoryEntry {
  const _FeedMemoryEntry({
    required this.client,
    required this.uid,
    required this.sessionRev,
    required this.cacheEpoch,
    required this.items,
    required this.page,
    required this.hasMore,
  });

  final LKClient client;
  final int uid;
  final int sessionRev;
  final int cacheEpoch;
  final List<LKBook> items;
  final int page;
  final bool hasMore;
}

class _RecommendMemoryEntry {
  const _RecommendMemoryEntry({
    required this.client,
    required this.sessionRev,
    required this.cacheEpoch,
    required this.books,
  });

  final LKClient client;
  final int sessionRev;
  final int cacheEpoch;
  final List<LKBook> books;
}
