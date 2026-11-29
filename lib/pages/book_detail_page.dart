import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_motion.dart';

import '../api/lk_api.dart';
import '../api/follow_relation.dart';
import '../api/lk_client.dart';
import '../api/models.dart';
import '../api/store.dart';
import '../services/avatar_cache.dart';
import '../services/book_access_probe.dart';
import '../widgets/common.dart';
import '../widgets/content_state_view.dart';
import '../widgets/scrollable_status.dart';
import 'catalog_paging.dart';
import 'login_page.dart';
import 'reader_page.dart';
import 'comments_page.dart';
import 'search_page.dart';
import 'user_profile_page.dart';
import 'epub_maker_page.dart';
import 'media_viewer_page.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:share_plus/share_plus.dart';

PopupMenuItem<T> _detailMenuItem<T>(
  BuildContext context, {
  required T value,
  required String label,
  required IconData icon,
  bool? selected,
  String? subtitle,
}) {
  final colors = Theme.of(context).colorScheme;
  final foreground =
      selected == true ? colors.onSecondaryContainer : colors.onSurface;
  return PopupMenuItem<T>(
    value: value,
    height: 48,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Semantics(
      selected: selected,
      child: Ink(
        decoration: BoxDecoration(
          color:
              selected == true ? colors.secondaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(children: [
          Icon(icon, size: 20, color: foreground),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: foreground)),
              if (subtitle != null)
                Text(subtitle,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: colors.onSurfaceVariant)),
            ],
          )),
          if (selected != null) ...[
            const SizedBox(width: 8),
            Icon(selected ? Icons.check_rounded : null,
                size: 20, color: foreground),
          ],
        ]),
      ),
    ),
  );
}

int _bookDetailInt(dynamic value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

bool _bookDetailFlag(dynamic value) =>
    value == true || value == 1 || value == '1' || value == 'true';

LKBook _preservePublisher(LKBook book, LKBook? fallback) {
  if (fallback == null ||
      (fallback.publisherUid <= 0 &&
          fallback.publisherName.trim().isEmpty &&
          fallback.publisherAvatar.trim().isEmpty)) {
    return book;
  }
  final data = book.toJson();
  if (book.publisherUid <= 0 && fallback.publisherUid > 0) {
    data['publisher_uid'] = fallback.publisherUid;
  }
  if (book.publisherName.trim().isEmpty &&
      fallback.publisherName.trim().isNotEmpty) {
    data['publisher_name'] = fallback.publisherName;
  }
  if (book.publisherAvatar.trim().isEmpty &&
      fallback.publisherAvatar.trim().isNotEmpty) {
    data['publisher_avatar'] = fallback.publisherAvatar;
  }
  if (!book.publisherFollowed && fallback.publisherFollowed) {
    data['publisher_followed'] = true;
  }
  if (!book.isBrave && fallback.isBrave) {
    data['is_brave'] = 1;
  }
  return LKBook.fromJson(data);
}

Widget _braveAccessBadge(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return Container(
    margin: const EdgeInsets.only(right: 8),
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
    decoration: BoxDecoration(
      color: scheme.tertiaryContainer.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(
        color: scheme.tertiary.withValues(alpha: 0.45),
        width: 0.8,
      ),
    ),
    child: Text('勇者可读',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: scheme.onTertiaryContainer, fontWeight: FontWeight.w600)),
  );
}

class BookDetailPage extends StatefulWidget {
  final int bookId;
  const BookDetailPage({super.key, required this.bookId});

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

class _BookDetailPageState extends State<BookDetailPage> {
  LKBook? _book;
  List<LKVolume> _volumes = const [];
  bool _inShelf = false;
  int _readVolumeId = 0;
  int _readChapterId = 0;
  String _readChapterTitle = '';
  bool _hasHistory = false;
  final _publisherRelation = FollowRelationState();
  bool get _publisherFollowed => _publisherRelation.followed;
  bool _publisherFollowBusy = false;
  String? _error;
  int _bookRequestSerial = 0;
  bool _volumesLoading = true;
  String? _volumesError;
  String? _volumesAppendError;
  int _volumesRequestSerial = 0;
  int _volumesPage = 0;
  bool _volumesHasMore = true;
  final _scroll = ScrollController();
  final _moreMenuButtonKey = GlobalKey();
  bool _fabVisible = true;
  bool _readingActionEntranceScheduled = false;
  bool _readingActionEntrancePlayed = false;
  double _lastOffset = 0;
  double _fabScrollDistance = 0;

  final Set<int> _expandedVolumeIds = <int>{};
  final Map<int, List<LKChapter>> _volumeChapters = {};
  final Map<int, String> _volumeErrors = {};
  final Set<int> _loadingVolumeIds = <int>{};
  final Map<int, int> _volumeChapterRequests = {};
  bool _loadingAllVolumes = false;
  List<LKChapter> _catalogPreview = const [];
  int _catalogPreviewVolumeId = 0;
  bool _catalogPreviewLoading = false;
  String? _catalogPreviewError;
  int _catalogPreviewRequestSerial = 0;

  bool get _usesPagedCatalog => shouldUsePagedCatalogForVolumes(
        _volumes,
        bookChapterCount: _book?.chapterCount ?? 0,
      );

  bool get _canExpandAllVolumes =>
      !_volumesHasMore &&
      shouldOfferExpandAllVolumes(
        _volumes,
        bookChapterCount: _book?.chapterCount ?? 0,
      );

  bool _volumeUsesPagedCatalog(LKVolume volume) =>
      shouldUsePagedCatalog(_chapterTotalFor(volume));

  LKVolume? get _initialCatalogVolume {
    final preferredId = _hasHistory && _readVolumeId > 0
        ? _readVolumeId
        : (_book?.defaultVolumeId ?? 0);
    final candidates = _usesPagedCatalog
        ? _volumes.where(_volumeUsesPagedCatalog).toList(growable: false)
        : _volumes;
    return selectCatalogStartVolume(
      candidates,
      preferredVolumeId: preferredId,
    );
  }

  @override
  void initState() {
    super.initState();
    LKClient.sessionRev.addListener(_onPublisherSessionChanged);
    LKClient.followChanged.addListener(_onFollowChanged);
    _scroll.addListener(() {
      final position = _scroll.position;
      final o = _scroll.offset
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      final delta = o - _lastOffset;
      _lastOffset = o;
      if (o < 80) {
        _fabScrollDistance = 0;
        if (!_fabVisible && mounted) setState(() => _fabVisible = true);
        return;
      }
      if (delta == 0) return;
      if ((_fabScrollDistance > 0 && delta < 0) ||
          (_fabScrollDistance < 0 && delta > 0)) {
        _fabScrollDistance = 0;
      }
      _fabScrollDistance += delta;
      final hide = _fabVisible && _fabScrollDistance >= 12;
      final show = !_fabVisible && _fabScrollDistance <= -24;
      if ((hide || show) && mounted) {
        _fabScrollDistance = 0;
        setState(() => _fabVisible = show);
      }
    });
    _load();
  }

  @override
  void dispose() {
    LKClient.sessionRev.removeListener(_onPublisherSessionChanged);
    LKClient.followChanged.removeListener(_onFollowChanged);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool forceRefresh = false}) async {
    final request = ++_bookRequestSerial;
    if (mounted) {
      setState(() {
        _error = null;
        _volumesLoading = true;
      });
    }
    await Future.wait<void>([
      _loadPrimary(request: request, forceRefresh: forceRefresh),
      _loadVolumes(forceRefresh: forceRefresh),
    ]);
    if (!mounted || request != _bookRequestSerial) return;
    await _loadCatalogPreview(forceRefresh: forceRefresh);
    if (mounted &&
        request == _bookRequestSerial &&
        !LKStore.dataSaverMode.value &&
        _book != null &&
        !_book!.isBrave &&
        !LKStore.isBraveBook(widget.bookId)) {
      unawaited(BookAccessProbe.shelf.lookup(
        widget.bookId,
        isCurrent: () =>
            mounted &&
            request == _bookRequestSerial &&
            !LKStore.dataSaverMode.value,
      ));
    }
    if (forceRefresh && mounted) {
      final expanded = _volumes
          .where((volume) => _expandedVolumeIds.contains(volume.volumeId))
          .toList();
      for (var start = 0; start < expanded.length; start += 3) {
        if (!mounted || request != _bookRequestSerial) return;
        await Future.wait(expanded
            .skip(start)
            .take(3)
            .map((volume) => _loadVolumeChapters(volume, forceRefresh: true)));
      }
    }
  }

  Future<void> _loadPrimary(
      {required int request, bool forceRefresh = false}) async {
    Future<(LKReaderBootstrap?, Object?)> bootstrapSafely() async {
      try {
        return (await LKApi.readerBootstrap(widget.bookId), null);
      } catch (e) {
        return (null, e);
      }
    }

    Future<(LKBook?, Object?)> detailSafely() async {
      try {
        return (
          await LKApi.bookDetail(widget.bookId, forceRefresh: forceRefresh),
          null,
        );
      } catch (e) {
        return (null, e);
      }
    }

    final bootstrapFuture = bootstrapSafely();
    final detailFuture = detailSafely();
    final localShelfFuture = !LKClient.shared.session.isLoggedIn
        ? LKStore.isLocalShelf(widget.bookId)
        : Future<bool>.value(false);

    var bootstrapApplied = false;
    final detailDone = detailFuture.then((res) async {
      final detailBook = res.$1;
      if (detailBook == null || !mounted || request != _bookRequestSerial) {
        return;
      }
      final detail = detailBook.bookId > 0
          ? detailBook
          : LKBook.fromJson({...detailBook.toJson(), 'book_id': widget.bookId});
      final localShelf = await localShelfFuture;
      if (!mounted || request != _bookRequestSerial) return;
      setState(() {
        _book = _preservePublisher(detail, _book);
        if (!bootstrapApplied && localShelf) _inShelf = true;
        _bindPublisher(_book!);
        _error = null;
      });
      unawaited(
          _refreshPublisherFollowStatus(_book!, forceRefresh: forceRefresh));
      if (!forceRefresh && _volumes.isNotEmpty) {
        unawaited(_loadCatalogPreview());
      }
    });

    final bootstrapDone = bootstrapFuture.then((res) async {
      final bootstrap = res.$1;
      if (bootstrap == null || !mounted || request != _bookRequestSerial) {
        return;
      }
      final localShelf = await localShelfFuture;
      if (!mounted || request != _bookRequestSerial) return;
      bootstrapApplied = true;
      final detailBook = bootstrap.book;
      final bootBook = detailBook.bookId > 0
          ? detailBook
          : LKBook.fromJson({...detailBook.toJson(), 'book_id': widget.bookId});
      setState(() {
        _book =
            _book != null ? _preservePublisher(_book!, bootBook) : bootBook;
        _inShelf = bootstrap.inShelf || localShelf;
        _hasHistory = bootstrap.hasHistory && bootstrap.readChapterId > 0;
        _readVolumeId = bootstrap.readVolumeId;
        _readChapterId = bootstrap.readChapterId;
        _readChapterTitle = bootstrap.readChapterTitle;
        _bindPublisher(_book!);
        _error = null;
      });
      unawaited(
          _refreshPublisherFollowStatus(_book!, forceRefresh: forceRefresh));
    });

    await Future.wait<void>([detailDone, bootstrapDone]);
    if (!mounted || request != _bookRequestSerial) return;
    final bootRes = await bootstrapFuture;
    final detailRes = await detailFuture;
    if (!mounted || request != _bookRequestSerial) return;
    if (bootRes.$1 == null) {
      if (detailRes.$1 != null) {
        await _loadLibraryState();
      } else {
        final err = detailRes.$2 ?? bootRes.$2;
        if (_book == null) {
          setState(() => _error = err?.toString() ?? '书籍加载失败');
        } else if (forceRefresh && err != null) {
          showLkError(context, err);
        }
      }
    }
  }

  Future<void> _loadVolumes(
      {bool append = false, bool forceRefresh = false}) async {
    if (append && (_volumesLoading || !_volumesHasMore)) return;
    final request = append ? _volumesRequestSerial : ++_volumesRequestSerial;
    final page = append ? _volumesPage + 1 : 1;
    const pageSize = 50;
    if (mounted) {
      setState(() {
        _volumesLoading = true;
        if (append) {
          _volumesAppendError = null;
        } else {
          _volumesError = null;
          _volumesAppendError = null;
        }
      });
    }
    try {
      final pageItems = await LKApi.volumes(widget.bookId, page,
          pageSize: pageSize, forceRefresh: forceRefresh);
      if (!mounted || request != _volumesRequestSerial) return;
      final volumes = append
          ? (() {
              final seen = _volumes.map((volume) => volume.volumeId).toSet();
              return [
                ..._volumes,
                ...pageItems.where((volume) => seen.add(volume.volumeId)),
              ];
            })()
          : pageItems;
      final expectedTotal = _book?.volumeCount ?? 0;
      setState(() {
        _volumes = volumes;
        _volumesPage = page;
        _volumesHasMore = pageItems.length >= pageSize &&
            (expectedTotal <= 0 || volumes.length < expectedTotal);
        if (!append) {
          final validIds = volumes.map((volume) => volume.volumeId).toSet();
          _expandedVolumeIds.removeWhere((id) => !validIds.contains(id));
          _volumeChapters.removeWhere((id, _) => !validIds.contains(id));
          _volumeErrors.removeWhere((id, _) => !validIds.contains(id));
        }
        _volumesError = null;
        _volumesAppendError = null;
      });
      if (!forceRefresh) unawaited(_loadCatalogPreview());
    } catch (e) {
      if (mounted && request == _volumesRequestSerial) {
        if (append) {
          setState(() => _volumesAppendError = '更多目录加载失败，点击重试');
        } else if (_volumes.isNotEmpty) {
          showLkError(context, e);
        } else {
          setState(() => _volumesError = '目录加载失败，请检查网络后重试');
        }
      }
    } finally {
      if (mounted && request == _volumesRequestSerial) {
        setState(() => _volumesLoading = false);
      }
    }
  }

  int _chapterTotalFor(LKVolume volume) {
    return effectiveVolumeChapterCount(
      volume,
      loadedVolumeCount: _volumes.length,
      bookChapterCount: _book?.chapterCount ?? 0,
    );
  }

  Future<void> _loadCatalogPreview({bool forceRefresh = false}) async {
    if (!_usesPagedCatalog) return;
    final book = _book;
    final volume = _initialCatalogVolume;
    if (book == null || volume == null) return;
    if (!forceRefresh &&
        _catalogPreviewLoading &&
        _catalogPreviewVolumeId == volume.volumeId) {
      return;
    }
    if (!forceRefresh &&
        _catalogPreviewVolumeId == volume.volumeId &&
        _catalogPreview.isNotEmpty) {
      return;
    }
    final request = ++_catalogPreviewRequestSerial;
    if (mounted) {
      setState(() {
        _catalogPreviewVolumeId = volume.volumeId;
        _catalogPreviewLoading = true;
        _catalogPreviewError = null;
      });
    }
    try {
      final page = await LKApi.chapterPage(book.bookId, volume.volumeId, 1,
          forceRefresh: forceRefresh);
      if (!mounted || request != _catalogPreviewRequestSerial) return;
      final hasBrave = page.items.any((c) => c.braveOnly);
      if (hasBrave) {
        unawaited(LKStore.markBookBrave(book.bookId));
      }
      setState(() {
        _catalogPreview = page.items.take(8).toList(growable: false);
        _catalogPreviewError = null;
        if (hasBrave && !(_book?.isBrave ?? false)) {
          _book = _book?.copyWith(isBrave: true);
        }
      });
    } catch (_) {
      if (mounted && request == _catalogPreviewRequestSerial) {
        setState(() => _catalogPreviewError = '目录预览加载失败，点击重试');
      }
    } finally {
      if (mounted && request == _catalogPreviewRequestSerial) {
        setState(() => _catalogPreviewLoading = false);
      }
    }
  }

  Future<void> _pushAndRefreshLibrary(Route<void> route) async {
    await Navigator.push(context, route);
    if (mounted) unawaited(_loadLibraryState());
  }

  void _openCatalog([LKVolume? requestedVolume]) {
    final book = _book;
    final volume = requestedVolume ?? _initialCatalogVolume;
    if (book == null || volume == null) return;
    unawaited(_pushAndRefreshLibrary(
      MaterialPageRoute(
        builder: (_) => ChaptersPage(
          bookId: book.bookId,
          volumeId: volume.volumeId,
          volumeTitle: volume.title,
          bookTitle: book.title,
          bookCoverUrl: book.coverUrl,
          totalChapterCount: _chapterTotalFor(volume),
          currentChapterId: _readChapterId,
          volumes: _volumes,
        ),
      ),
    ));
  }

  Future<void> _loadLibraryState() async {
    final request = _bookRequestSerial;
    final rev = LKClient.sessionRev.value;
    final uid = LKClient.shared.session.uid;
    bool current() =>
        mounted &&
        request == _bookRequestSerial &&
        rev == LKClient.sessionRev.value &&
        uid == LKClient.shared.session.uid;
    if (LKClient.shared.session.isLoggedIn) {
      try {
        final st = await LKApi.client.post(
            '/api/new-content-read/get-book-library-state',
            LKApi.client.authed({'book_id': widget.bookId}));
        if (!current()) return;
        final historyRaw = st['history'];
        final history = historyRaw is Map
            ? Map<String, dynamic>.from(historyRaw)
            : const <String, dynamic>{};
        final hasHistory = _bookDetailFlag(st['has_history']);
        setState(() {
          _inShelf = _bookDetailFlag(st['in_shelf']);
          _hasHistory = hasHistory;
          _readChapterId = _bookDetailInt(st['last_read_chapter_id'] ??
              history['chapter_id'] ??
              (hasHistory ? st['latest_chapter_id'] : null));
          _readVolumeId =
              _bookDetailInt(st['last_read_volume_id'] ?? history['volume_id']);
          if (_readVolumeId <= 0) {
            _readVolumeId = _book?.defaultVolumeId ?? 0;
          }
          _readChapterTitle =
              (st['last_read_chapter_title'] ?? history['chapter_title'] ?? '')
                  .toString();
        });
      } catch (_) {}
      return;
    }
    if (await LKStore.isLocalShelf(widget.bookId) && current()) {
      setState(() => _inShelf = true);
    }
  }

  bool _shelfBusy = false;

  Future<void> _toggleShelf() async {
    if (_shelfBusy) return;
    final add = !_inShelf;
    setState(() => _shelfBusy = true);
    try {
      if (LKClient.shared.session.isLoggedIn) {
        await LKApi.toggleShelf(widget.bookId, add);
        final book = _book;
        if (book != null) {
          await LKStore.setLocalShelf(book, add);
        }
      } else {
        final book = _book;
        if (book == null) {
          if (mounted) showLkError(context, '书籍信息仍在加载,请稍后再试');
          return;
        }
        await LKStore.setLocalShelf(book, add);
      }
      if (mounted) {
        setState(() => _inShelf = add);
        showFloatingPrompt(context, add ? '已加入书架' : '已移出书架');
      }
    } catch (e) {
      if (mounted) showLkError(context, e);
    } finally {
      if (mounted) setState(() => _shelfBusy = false);
    }
  }

  void _openReading() {
    final b = _book;
    if (b == null) return;
    final chapterId = _readChapterId > 0 ? _readChapterId : b.defaultChapterId;
    final volumeId = _readVolumeId > 0 ? _readVolumeId : b.defaultVolumeId;
    if (chapterId > 0) {
      unawaited(_pushAndRefreshLibrary(
        MaterialPageRoute(
            builder: (_) => ReaderPage(
                  bookId: b.bookId,
                  bookTitle: b.title,
                  bookCoverUrl: b.coverUrl,
                  chapterId: chapterId,
                  chapterTitle: _readChapterTitle,
                  volumeId: volumeId,
                )),
      ));
      return;
    }
    if (_volumes.isNotEmpty) _openCatalog();
  }

  String get _fabLabel {
    if (_hasHistory && _readChapterId > 0) {
      return _readChapterTitle.isEmpty ? '继续阅读' : '继续阅读 · $_readChapterTitle';
    }
    return '开始阅读';
  }

  Future<void> _togglePublisherFollow() async {
    final book = _book;
    if (_publisherFollowBusy || book == null || book.publisherUid <= 0) return;
    final session = LKClient.shared.session;
    if (!session.isLoggedIn) {
      if (!mounted) return;
      await Navigator.push(
          context, MaterialPageRoute(builder: (_) => const LoginPage()));
      if (!mounted || !LKClient.shared.session.isLoggedIn) return;
      setState(() => _bindPublisher(book));
      await _refreshPublisherFollowStatus(book, forceRefresh: true);
      return;
    }
    if (session.uid == book.publisherUid) return;

    final follow = !_publisherFollowed;
    if (!follow) {
      final publisherName = book.publisherName.trim().isNotEmpty
          ? book.publisherName.trim()
          : (book.authorName.trim().isNotEmpty
              ? book.authorName.trim()
              : '该发布者');
      final confirmed =
          await confirmUnfollowUser(context, nickname: publisherName);
      if (!confirmed || !mounted) return;
    }

    final request = _publisherRelation.beginMutation();
    setState(() => _publisherFollowBusy = true);
    try {
      await LKApi.toggleFollow(book.publisherUid, follow);
      if (!mounted || !_publisherRelation.isCurrent(request)) return;
      setState(() => _publisherRelation.complete(request, follow));
      showFloatingPrompt(context, follow ? '已关注' : '已取消关注');
    } catch (e) {
      if (mounted && _publisherRelation.isCurrent(request)) {
        showLkError(context, '操作失败：$e');
      }
    } finally {
      if (mounted && _publisherRelation.isCurrent(request)) {
        setState(() {
          _publisherRelation.fail(request);
          _publisherFollowBusy = false;
        });
      }
    }
  }

  void _bindPublisher(LKBook book) {
    final session = LKClient.shared.session;
    final changed = _publisherRelation.bind(
      viewerUid: session.isLoggedIn ? session.uid : 0,
      targetUid: book.publisherUid,
      initialValue: session.isLoggedIn && book.publisherFollowed,
    );
    if (changed) _publisherFollowBusy = false;
  }

  void _onFollowChanged() {
    final change = LKClient.followChanged.value;
    if (!mounted ||
        _publisherFollowBusy ||
        change == null ||
        change.viewerUid != LKClient.shared.session.uid ||
        change.targetUid != _book?.publisherUid) {
      return;
    }
    final request = _publisherRelation.beginMutation();
    setState(() => _publisherRelation.complete(request, change.followed));
  }

  void _onPublisherSessionChanged() {
    if (!mounted) return;
    _volumesRequestSerial++;
    _catalogPreviewRequestSerial++;
    _volumeChapterRequests.updateAll((_, v) => v + 1);
    final book = _book;
    setState(() {
      _inShelf = false;
      _hasHistory = false;
      _readVolumeId = 0;
      _readChapterId = 0;
      _readChapterTitle = '';
      _publisherFollowBusy = false;
      _catalogPreview = const [];
      _catalogPreviewLoading = false;
      _catalogPreviewError = null;
      if (book != null) _bindPublisher(book);
    });
    unawaited(_load(forceRefresh: true));
  }

  Future<void> _openPublisherProfile(LKBook book) async {
    await openUserProfile(context, book.publisherUid);
    if (!mounted || _book?.publisherUid != book.publisherUid) return;
    await _refreshPublisherFollowStatus(book, forceRefresh: true);
  }

  Future<void> _refreshPublisherFollowStatus(LKBook book,
      {bool forceRefresh = false}) async {
    final session = LKClient.shared.session;
    if (_publisherFollowBusy ||
        !session.isLoggedIn ||
        book.publisherUid <= 0 ||
        session.uid == book.publisherUid) {
      return;
    }
    final viewerUid = session.uid;
    final request = _publisherRelation.beginRefresh(force: forceRefresh);
    if (request == null) return;
    try {
      final page = await LKApi.publicUserHome(book.publisherUid, 1,
          pageSize: 1, forceRefresh: true);
      if (!mounted ||
          !_publisherRelation.isCurrent(request) ||
          viewerUid != LKClient.shared.session.uid ||
          _book?.publisherUid != book.publisherUid ||
          _publisherFollowBusy) {
        return;
      }
      setState(
          () => _publisherRelation.complete(request, page.profile.followed));
    } catch (_) {
      _publisherRelation.fail(request);
    }
  }

  void _showFullBookTitle(String title) {
    showFloatingPrompt(context, title, duration: const Duration(seconds: 4));
  }

  Widget _publisherRow(LKBook book) {
    final scheme = Theme.of(context).colorScheme;
    final canOpenProfile = book.publisherUid > 0;
    final canFollow = canOpenProfile &&
        (!LKClient.shared.session.isLoggedIn ||
            LKClient.shared.session.uid != book.publisherUid);
    final avatar = YomiruAvatarCache.providerOrNull(book.publisherAvatar);
    final name =
        book.publisherName.trim().isEmpty ? '未知用户' : book.publisherName.trim();
    final updatedAt = book.updatedAt.trim();
    final updateLabel = updatedAt.isEmpty
        ? '未知'
        : updatedAt.length > 16
            ? updatedAt.substring(0, 16)
            : updatedAt;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: const ValueKey('book-publisher-row'),
        onTap: canOpenProfile ? () => _openPublisherProfile(book) : null,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.8),
                      width: 1),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: CircleAvatar(
                    radius: 17,
                    backgroundColor: scheme.primary.withValues(alpha: 0.12),
                    backgroundImage: avatar,
                    child: avatar == null
                        ? Icon(Icons.person_outline_rounded,
                            size: 20, color: scheme.primary)
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: scheme.onSurface,
                            fontSize: 14,
                            height: 1.2,
                            fontWeight: FontWeight.w600)),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        Icon(Icons.schedule_rounded,
                            size: 13,
                            color: scheme.onSurfaceVariant
                                .withValues(alpha: 0.75)),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            updateLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.2,
                              color: scheme.onSurfaceVariant
                                  .withValues(alpha: 0.75),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (canFollow) ...[
                const SizedBox(width: 12),
                TextButton(
                  onPressed:
                      _publisherFollowBusy ? null : _togglePublisherFollow,
                  style: TextButton.styleFrom(
                    foregroundColor: _publisherFollowed
                        ? scheme.onSurfaceVariant
                        : scheme.primary,
                    backgroundColor: _publisherFollowed
                        ? scheme.surfaceContainerHighest.withValues(alpha: 0.45)
                        : scheme.primary.withValues(alpha: 0.09),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    minimumSize: const Size(60, 32),
                    visualDensity: VisualDensity.compact,
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                  child: Text(_publisherFollowed ? '已关注' : '关注'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _openEpubMaker() {
    final b = _book;
    if (b == null ||
        !LKClient.shared.session.isLoggedIn ||
        !LKStore.epubDownloadEnabled.value) {
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EpubMakerPage(
          book: b,
          initialVolumes: _volumes,
        ),
      ),
    );
  }

  Future<void> _shareBook(LKBook b) async {
    final url = 'https://www.lightnovel.fun/reader/${b.bookId}';
    try {
      final renderObject = _moreMenuButtonKey.currentContext?.findRenderObject() ??
          context.findRenderObject();
      Rect sharePositionOrigin;
      if (renderObject is RenderBox &&
          renderObject.hasSize &&
          !renderObject.size.isEmpty) {
        sharePositionOrigin =
            renderObject.localToGlobal(Offset.zero) & renderObject.size;
      } else {
        final size = MediaQuery.maybeSizeOf(context) ?? const Size(400, 800);
        sharePositionOrigin = Rect.fromLTWH(size.width / 2, 0, 1, 1);
      }
      if (sharePositionOrigin.isEmpty) {
        final size = MediaQuery.maybeSizeOf(context) ?? const Size(400, 800);
        sharePositionOrigin = Rect.fromLTWH(size.width / 2, 0, 1, 1);
      }
      await Share.share(
        url,
        subject: b.title,
        sharePositionOrigin: sharePositionOrigin,
      );
    } catch (e) {
      if (mounted) showLkError(context, '分享失败: $e');
    }
  }

  Widget _bookHeader(LKBook book) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cover = InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: book.coverUrl.trim().isEmpty
          ? null
          : () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => MediaViewerPage(
                        url: book.coverUrl.trim(),
                        cacheManager: DefaultCacheManager())),
              ),
      child: CoverImage(
          url: book.coverUrl,
          bookId: book.bookId,
          accessStatus: book.accessStatus,
          width: 112,
          height: 160,
          radius: 12,
          isBrave: book.isBrave),
    );
    final metadata = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => _showFullBookTitle(book.title),
          child: Text(book.title,
              style: const TextStyle(
                  fontSize: 18, fontWeight: FontWeight.bold, height: 1.3)),
        ),
        if (book.authorName.trim().isNotEmpty) ...[
          const SizedBox(height: 6),
          Text('作者: ${book.authorName}',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ],
        const SizedBox(height: 6),
        Text(
            '${book.volumeCount} 卷 · ${book.chapterCount} 章 · ${book.wordCount >= 10000 ? '${(book.wordCount / 10000).toStringAsFixed(1)} 万字' : '${book.wordCount} 字'}',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _miniBadge(scheme, book.isCompleted ? '完结' : '连载'),
            if (book.tags.any((tag) => tag.trim() == '原创'))
              _miniBadge(scheme, '原创'),
            if (book.isBrave) _braveAccessBadge(context),
          ],
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (context, constraints) {
          final stacked = constraints.maxWidth < 340 ||
              MediaQuery.textScalerOf(context).scale(16) > 22;
          if (stacked) {
            return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(child: cover),
                  const SizedBox(height: 20),
                  metadata
                ]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            cover,
            const SizedBox(width: 20),
            Expanded(child: metadata),
          ]);
        }),
        if (book.publisherUid > 0 ||
            book.publisherName.trim().isNotEmpty ||
            book.publisherAvatar.trim().isNotEmpty) ...[
          const SizedBox(key: ValueKey('publisher-row-gap'), height: 12),
          _publisherRow(book),
        ],
      ],
    );
  }

  void _scheduleReadingActionEntrance() {
    if (_readingActionEntranceScheduled || _readingActionEntrancePlayed) return;
    _readingActionEntranceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _book == null) return;
      setState(() => _readingActionEntrancePlayed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final b = _book;
    if (b != null) _scheduleReadingActionEntrance();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      floatingActionButtonAnimator: FloatingActionButtonAnimator.noAnimation,
      appBar: b == null ? AppBar(title: const Text('书籍详情')) : null,
      body: _error != null && b == null
          ? MotionRefreshIndicator(
              onRefresh: () => _load(forceRefresh: true),
              child: ScrollableStatus(
                child: ContentStateView(
                  message: '书籍加载失败：$_error',
                  onRetry: () => _load(forceRefresh: true),
                ),
              ),
            )
          : b == null
              ? MotionRefreshIndicator(
                  onRefresh: () => _load(forceRefresh: true),
                  child: const ScrollableStatus(child: LkLoadingIndicator()),
                )
              : MotionRefreshIndicator(
                  onRefresh: () => _load(forceRefresh: true),
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    controller: _scroll,
                    slivers: [
                      SliverAppBar(
                        pinned: true,
                        elevation: 0,
                        scrolledUnderElevation: 0,
                        backgroundColor: scheme.surface,
                        foregroundColor: scheme.onSurface,
                        expandedHeight: 8,
                        title: const Text('书籍详情'),
                        actions: [
                          ValueListenableBuilder<bool>(
                            valueListenable: LKStore.epubDownloadEnabled,
                            builder: (context, enabled, _) {
                              return PopupMenuButton<String>(
                                key: _moreMenuButtonKey,
                                tooltip: '更多操作',
                                position: PopupMenuPosition.under,
                                offset: const Offset(0, 8),
                                constraints: const BoxConstraints(
                                    minWidth: 160, maxWidth: 200),
                                menuPadding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                color: scheme.surfaceContainer,
                                surfaceTintColor: Colors.transparent,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16)),
                                onSelected: (value) {
                                  if (value == 'share') {
                                    _shareBook(b);
                                  } else if (value == 'epub') {
                                    _openEpubMaker();
                                  }
                                },
                                itemBuilder: (context) => [
                                  _detailMenuItem(context,
                                      value: 'share',
                                      label: '分享书籍',
                                      icon: Icons.share_outlined),
                                  if (enabled &&
                                      LKClient.shared.session.isLoggedIn)
                                    _detailMenuItem(context,
                                        value: 'epub',
                                        label: '书籍导出',
                                        icon: Icons
                                            .download_for_offline_outlined),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _bookHeader(b),
                              if (b.tags.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (var i = 0; i < b.tags.length; i++) ...[
                                        if (i > 0) const SizedBox(width: 8),
                                        GestureDetector(
                                          onTap: () => Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                                builder: (_) => SearchPage(
                                                    initialTag: b.tags[i])),
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 12, vertical: 5),
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: scheme
                                                  .surfaceContainerHighest
                                                  .withValues(alpha: 0.6),
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                            ),
                                            child: Text(b.tags[i],
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: scheme.primary)),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Row(children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: _shelfBusy ? null : _toggleShelf,
                                    icon: _shelfBusy
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: MotionProgressIndicator(
                                                strokeWidth: 2),
                                          )
                                        : Icon(
                                            _inShelf
                                                ? Icons.bookmark_added_rounded
                                                : Icons.bookmark_add_outlined,
                                            size: 18),
                                    label: Text(_inShelf ? '已加书架' : '加入书架'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                          builder: (_) => CommentsPage(
                                              bookId: b.bookId,
                                              bookTitle: b.title)),
                                    ),
                                    icon: const Icon(Icons.chat_bubble_outline,
                                        size: 18),
                                    label: const Text('书评'),
                                  ),
                                ),
                              ]),
                              const SizedBox(height: 18),
                              Text('简介',
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              const SizedBox(height: 6),
                              Text(b.summary,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(
                                          height: 1.65,
                                          color: scheme.onSurfaceVariant)),
                              const SizedBox(height: 18),
                              Row(children: [
                                Text('目录',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium),
                                const SizedBox(width: 8),
                                Text('${b.volumeCount} 卷',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(
                                            color: scheme.onSurfaceVariant)),
                                const Spacer(),
                                if (_usesPagedCatalog || _canExpandAllVolumes)
                                  TextButton.icon(
                                    onPressed: _usesPagedCatalog
                                        ? (_volumes.isEmpty
                                            ? null
                                            : () => _openCatalog())
                                        : (_loadingAllVolumes
                                            ? null
                                            : _toggleAllVolumes),
                                    icon: Icon(_usesPagedCatalog
                                        ? Icons.format_list_bulleted_rounded
                                        : _allVolumesExpanded
                                            ? Icons.unfold_less_rounded
                                            : Icons.unfold_more_rounded),
                                    label: Text(_usesPagedCatalog
                                        ? '展开目录'
                                        : _loadingAllVolumes
                                            ? '加载中'
                                            : _allVolumesExpanded
                                                ? '收起全部'
                                                : '展开全部'),
                                  ),
                              ]),
                              const SizedBox(height: 8),
                              if (_volumesLoading && _volumes.isEmpty)
                                const LkLoadingIndicator(
                                  minHeight: 72,
                                  size: 22,
                                  strokeWidth: 2,
                                ),
                              if (!_volumesLoading &&
                                  _volumesError != null &&
                                  _volumes.isEmpty)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Center(
                                    child: TextButton.icon(
                                      onPressed: _loadVolumes,
                                      icon: const Icon(Icons.refresh_rounded),
                                      label: Text(_volumesError!),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (_volumes.isNotEmpty)
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          sliver: SliverList.builder(
                            itemCount:
                                _volumes.length + (_volumesHasMore ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index < _volumes.length) {
                                final v = _volumes[index];
                                return KeyedSubtree(
                                  key: ValueKey(v.volumeId),
                                  child: _volumeCard(v),
                                );
                              }
                              if (_volumesAppendError != null) {
                                return Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Center(
                                    child: TextButton.icon(
                                      onPressed: () =>
                                          _loadVolumes(append: true),
                                      icon: const Icon(Icons.refresh_rounded),
                                      label: const Text('更多目录加载失败，点击重试'),
                                    ),
                                  ),
                                );
                              }
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted) {
                                  unawaited(_loadVolumes(append: true));
                                }
                              });
                              return const LkLoadingIndicator(
                                minHeight: 64,
                                size: 20,
                                strokeWidth: 2,
                              );
                            },
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: 80 + MediaQuery.of(context).padding.bottom,
                        ),
                      ),
                    ],
                  ),
                ),
      floatingActionButton: b == null
          ? null
          : IgnorePointer(
              key: const ValueKey('reading-action-visibility'),
              ignoring: !_fabVisible,
              child: AnimatedSlide(
                duration: AppMotion.duration(context, 240),
                curve: Curves.easeOutCubic,
                offset: !_fabVisible
                    ? const Offset(0, 2)
                    : _readingActionEntrancePlayed
                        ? Offset.zero
                        : const Offset(0, 0.65),
                child: AnimatedOpacity(
                  duration: AppMotion.duration(context, 240),
                  curve: Curves.easeOutCubic,
                  opacity: _fabVisible && _readingActionEntrancePlayed ? 1 : 0,
                  child: FloatingActionButton.extended(
                    key: const ValueKey('primary-reading-action'),
                    onPressed: _openReading,
                    icon: const Icon(Icons.menu_book_rounded),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Text(_fabLabel,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _miniBadge(ColorScheme scheme, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: scheme.outline.withValues(alpha: 0.35),
          width: 0.8,
        ),
      ),
      child: Text(label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: scheme.onSecondaryContainer, fontWeight: FontWeight.w500)),
    );
  }

  Widget _pagedVolumeCard(LKVolume volume) {
    final showPreview = _initialCatalogVolume?.volumeId == volume.volumeId;
    final total = _chapterTotalFor(volume);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => _openCatalog(volume),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(children: [
                  Expanded(
                    child: Text(volume.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                  if (total > 0) ...[
                    const SizedBox(width: 8),
                    Text('$total 章',
                        style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                  ],
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ]),
              ),
            ),
            if (showPreview &&
                _catalogPreviewLoading &&
                _catalogPreview.isEmpty)
              const LkLoadingIndicator(
                minHeight: 64,
                size: 20,
                strokeWidth: 2,
              ),
            if (showPreview &&
                !_catalogPreviewLoading &&
                _catalogPreviewError != null &&
                _catalogPreview.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Center(
                  child: TextButton.icon(
                    onPressed: _loadCatalogPreview,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(_catalogPreviewError!),
                  ),
                ),
              ),
            if (showPreview && _catalogPreview.isNotEmpty) ...[
              const LkFadedDivider(),
              ..._chapterRows(volume, _catalogPreview),
              const LkFadedDivider(),
              TextButton.icon(
                onPressed: () => _openCatalog(volume),
                icon: const Icon(Icons.format_list_bulleted_rounded, size: 18),
                label: Text(total > _catalogPreview.length
                    ? '查看全部 $total 章'
                    : '查看完整目录'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _volumeCard(LKVolume v) {
    if (_volumeUsesPagedCatalog(v)) return _pagedVolumeCard(v);
    final expanded = _expandedVolumeIds.contains(v.volumeId);
    final chs = _volumeChapters[v.volumeId];
    final total = _chapterTotalFor(v);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => _toggleVolume(v),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(children: [
                  Expanded(
                    child: Text(v.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                  if (total > 0) ...[
                    const SizedBox(width: 8),
                    Text('$total 章',
                        style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                      expanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.chevron_right_rounded,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ]),
              ),
            ),
            if (expanded) ..._chapterRows(v, chs),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleVolume(LKVolume v) async {
    if (_chapterTotalFor(v) == 1) {
      await _openSingleChapterVolume(v);
      return;
    }
    if (_volumeUsesPagedCatalog(v)) {
      _openCatalog(v);
      return;
    }
    final id = v.volumeId;
    if (_expandedVolumeIds.contains(id)) {
      setState(() => _expandedVolumeIds.remove(id));
      return;
    }
    setState(() {
      _expandedVolumeIds.add(id);
      _volumeErrors.remove(id);
    });
    await _loadVolumeChapters(v);
  }

  Future<void> _openSingleChapterVolume(LKVolume volume) async {
    final book = _book;
    if (book == null || _loadingVolumeIds.contains(volume.volumeId)) return;
    final cached = _volumeChapters[volume.volumeId];
    var chapterId = cached?.isNotEmpty == true
        ? cached!.first.chapterId
        : volume.firstChapterId > 0
            ? volume.firstChapterId
            : volume.lastChapterId;
    var chapterTitle =
        cached?.isNotEmpty == true ? cached!.first.title : volume.title;

    if (chapterId <= 0) {
      setState(() => _loadingVolumeIds.add(volume.volumeId));
      try {
        final page = await LKApi.chapterPage(
          book.bookId,
          volume.volumeId,
          1,
          pageSize: 1,
        );
        if (!mounted) return;
        if (page.items.isEmpty) {
          showLkError(context, '该卷暂时没有可阅读章节');
          return;
        }
        final chapter = page.items.first;
        chapterId = chapter.chapterId;
        chapterTitle = chapter.title;
        _volumeChapters[volume.volumeId] = [chapter];
      } catch (error) {
        if (mounted) showLkError(context, error);
        return;
      } finally {
        if (mounted) {
          setState(() => _loadingVolumeIds.remove(volume.volumeId));
        }
      }
    }
    if (!mounted || chapterId <= 0) return;
    unawaited(_pushAndRefreshLibrary(
      MaterialPageRoute(
        builder: (_) => ReaderPage(
          bookId: book.bookId,
          bookTitle: book.title,
          bookCoverUrl: book.coverUrl,
          chapterId: chapterId,
          chapterTitle: chapterTitle,
          volumeId: volume.volumeId,
        ),
      ),
    ));
  }

  bool get _allVolumesExpanded =>
      _volumes.isNotEmpty &&
      _volumes.every((volume) => _expandedVolumeIds.contains(volume.volumeId));

  Future<void> _toggleAllVolumes() async {
    if (!_canExpandAllVolumes) return;
    if (_usesPagedCatalog) {
      _openCatalog();
      return;
    }
    if (_volumes.isEmpty) return;
    if (_allVolumesExpanded) {
      setState(_expandedVolumeIds.clear);
      return;
    }
    setState(() {
      _expandedVolumeIds.addAll(_volumes.map<int>((volume) => volume.volumeId));
      _volumeErrors.clear();
      _loadingAllVolumes = true;
    });
    final pending = _volumes
        .where((volume) => !_volumeChapters.containsKey(volume.volumeId))
        .toList();
    try {
      var next = 0;
      final workerCount = pending.length < 4 ? pending.length : 4;
      Future<void> worker() async {
        while (next < pending.length) {
          final volume = pending[next++];
          await _loadVolumeChapters(volume);
        }
      }

      await Future.wait(List.generate(workerCount, (_) => worker()));
    } finally {
      if (mounted) setState(() => _loadingAllVolumes = false);
    }
  }

  Future<void> _loadVolumeChapters(LKVolume v,
      {bool forceRefresh = false}) async {
    final id = v.volumeId;
    final book = _book;
    if (book == null) return;
    if (!forceRefresh &&
        (_loadingVolumeIds.contains(id) || _volumeChapters.containsKey(id))) {
      return;
    }
    final request = (_volumeChapterRequests[id] ?? 0) + 1;
    _volumeChapterRequests[id] = request;
    if (mounted) {
      setState(() {
        _loadingVolumeIds.add(id);
        _volumeErrors.remove(id);
      });
    }
    try {
      final chs =
          await LKApi.allChapters(book.bookId, id, forceRefresh: forceRefresh);
      if (!mounted || _volumeChapterRequests[id] != request) return;
      setState(() {
        _volumeChapters[id] = chs;
        _volumeErrors.remove(id);
        if (chs.any((c) => c.braveOnly)) {
          unawaited(LKStore.markBookBrave(book.bookId));
          if (!(_book?.isBrave ?? false)) {
            _book = _book?.copyWith(isBrave: true);
          }
        }
      });
    } catch (_) {
      if (!mounted || _volumeChapterRequests[id] != request) return;
      setState(() => _volumeErrors[id] = '连接失败，请检查网络后重试');
    } finally {
      if (mounted && _volumeChapterRequests[id] == request) {
        setState(() => _loadingVolumeIds.remove(id));
      }
    }
  }

  List<Widget> _chapterRows(LKVolume v, List<LKChapter>? chs) {
    final book = _book;
    if (book == null) return const [];
    if (chs == null) {
      if (_volumeErrors[v.volumeId] != null) {
        return [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 14),
            child: Center(
              child: TextButton.icon(
                onPressed: () => _loadVolumeChapters(v),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('章节加载失败，点击重试'),
              ),
            ),
          ),
        ];
      }
      return const [
        Padding(
          padding: EdgeInsets.fromLTRB(14, 2, 14, 14),
          child: LkLoadingIndicator(
            minHeight: 32,
            size: 18,
            strokeWidth: 2,
          ),
        ),
      ];
    }
    return chs
        .map((c) => InkWell(
              onTap: () => unawaited(_pushAndRefreshLibrary(
                MaterialPageRoute(
                    builder: (_) => ReaderPage(
                          bookId: book.bookId,
                          bookTitle: book.title,
                          bookCoverUrl: book.coverUrl,
                          chapterId: c.chapterId,
                          chapterTitle: c.title,
                          volumeId: v.volumeId,
                        )),
              )),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(children: [
                  if (c.braveOnly) _braveAccessBadge(context),
                  Expanded(
                    child: Text(c.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5)),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    c.wordCount >= 10000
                        ? '${(c.wordCount / 10000).toStringAsFixed(1)}万字'
                        : '${c.wordCount}字',
                    style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                  if (c.locked && !c.unlocked)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Icon(Icons.lock_outline,
                          size: 14,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                ]),
              ),
            ))
        .toList();
  }
}

class ChaptersPage extends StatefulWidget {
  final int bookId;
  final int volumeId;
  final String volumeTitle;
  final String bookTitle;
  final String bookCoverUrl;
  final int totalChapterCount;
  final int currentChapterId;
  final List<LKVolume> volumes;
  const ChaptersPage({
    super.key,
    required this.bookId,
    required this.volumeId,
    required this.volumeTitle,
    required this.bookTitle,
    this.bookCoverUrl = '',
    this.totalChapterCount = 0,
    this.currentChapterId = 0,
    this.volumes = const [],
  });

  @override
  State<ChaptersPage> createState() => _ChaptersPageState();
}

class _ChaptersPageState extends State<ChaptersPage> {
  static const int _pageSize = 50;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _currentChapterKey = GlobalKey();
  List<LKChapter> _chapters = const [];
  String? _error;
  bool _initialLoading = true;
  bool _loadingMore = false;
  bool _refreshing = false;
  bool _locatingCurrent = false;
  bool _hasMore = true;
  bool _descending = false;
  int _total = 0;
  late int _volumeId;
  late String _volumeTitle;
  int _loadedLogicalPages = 0;
  int _requestSerial = 0;

  @override
  void initState() {
    super.initState();
    _volumeId = widget.volumeId;
    _volumeTitle = widget.volumeTitle;
    _total = widget.totalChapterCount;
    _scroll.addListener(_handleScroll);
    _loadPage(reset: true);
  }

  @override
  void dispose() {
    _scroll
      ..removeListener(_handleScroll)
      ..dispose();
    super.dispose();
  }

  List<LKVolume> get _availableVolumes => widget.volumes.isNotEmpty
      ? widget.volumes
      : [
          LKVolume(
            volumeId: widget.volumeId,
            title: widget.volumeTitle,
            chapterCount: widget.totalChapterCount,
          ),
        ];

  Future<void> _selectVolume(int volumeId) async {
    if (volumeId == _volumeId) return;
    LKVolume? selected;
    for (final volume in _availableVolumes) {
      if (volume.volumeId == volumeId) {
        selected = volume;
        break;
      }
    }
    if (selected == null) return;
    setState(() {
      _volumeId = selected!.volumeId;
      _volumeTitle = selected.title;
      _total = selected.chapterCount;
      _descending = false;
      _error = null;
    });
    await _loadPage(reset: true);
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  }

  void _handleScroll() {
    if (!_scroll.hasClients) return;
    if (shouldLoadNextCatalogPage(
      extentAfter: _scroll.position.extentAfter,
      hasMore: _hasMore,
      loading: _initialLoading || _loadingMore,
      hasError: _error != null,
    )) {
      unawaited(_loadPage());
    }
  }

  void _scheduleFillViewport() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (shouldLoadNextCatalogPage(
        extentAfter: _scroll.position.extentAfter,
        hasMore: _hasMore,
        loading: _initialLoading || _loadingMore,
        hasError: _error != null,
      )) {
        unawaited(_loadPage());
      }
    });
  }

  Future<void> _refresh() => _loadPage(
        reset: true,
        forceRefresh: true,
        preserveExisting: _chapters.isNotEmpty,
      );

  Future<void> _jumpToCurrentChapter() async {
    final targetId = widget.currentChapterId;
    final serial = _requestSerial;
    if (targetId <= 0 || _locatingCurrent) return;
    setState(() => _locatingCurrent = true);
    try {
      while (mounted &&
          serial == _requestSerial &&
          !_chapters.any((c) => c.chapterId == targetId) &&
          _hasMore &&
          _error == null) {
        if (_initialLoading || _loadingMore) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        } else {
          await _loadPage();
        }
      }
      if (!mounted || serial != _requestSerial) return;
      if (_chapters.any((c) => c.chapterId == targetId)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final ctx = _currentChapterKey.currentContext;
          if (ctx != null && mounted) {
            unawaited(Scrollable.ensureVisible(
              ctx,
              duration: AppMotion.duration(context, 240),
              curve: Curves.easeOutCubic,
              alignment: 0.3,
            ));
          }
        });
      } else {
        showFloatingPrompt(context, '当前章节不在此卷目录中');
      }
    } finally {
      if (mounted) setState(() => _locatingCurrent = false);
    }
  }

  Future<void> _loadPage({
    bool reset = false,
    bool forceRefresh = false,
    bool preserveExisting = false,
  }) async {
    if (!reset && (_initialLoading || _loadingMore || !_hasMore)) {
      return;
    }
    final request = reset ? ++_requestSerial : _requestSerial;
    final logicalPage = reset ? 1 : _loadedLogicalPages + 1;
    final keepingChapters = reset && preserveExisting && _chapters.isNotEmpty;
    setState(() {
      if (keepingChapters) {
        _refreshing = true;
      } else if (reset) {
        _chapters = const [];
        _loadedLogicalPages = 0;
        _hasMore = true;
        _initialLoading = true;
        _loadingMore = false;
      } else {
        _loadingMore = true;
      }
      _error = null;
    });
    try {
      final sourcePage = catalogSourcePage(
        logicalPage: logicalPage,
        total: _total,
        pageSize: _pageSize,
        descending: _descending,
      );
      final page = await LKApi.chapterPage(widget.bookId, _volumeId, sourcePage,
          pageSize: _pageSize, forceRefresh: forceRefresh);
      if (!mounted || request != _requestSerial) return;
      final pageItems = _descending
          ? page.items.reversed.toList(growable: false)
          : page.items;
      final merged = reset ? <LKChapter>[] : List<LKChapter>.of(_chapters);
      final seen = merged
          .map((chapter) =>
              '${chapter.chapterId}:${chapter.chapterNo}:${chapter.title}')
          .toSet();
      for (final chapter in pageItems) {
        final key =
            '${chapter.chapterId}:${chapter.chapterNo}:${chapter.title}';
        if (seen.add(key)) merged.add(chapter);
      }
      final total = page.total > 0 ? page.total : _total;
      setState(() {
        _chapters = merged;
        _total = total;
        _loadedLogicalPages = logicalPage;
        _hasMore = page.items.isNotEmpty &&
            (_descending ? sourcePage > 1 : page.hasMore);
        _error = null;
      });
    } catch (e) {
      if (mounted && request == _requestSerial) {
        if (keepingChapters) {
          showLkError(context, e);
        } else {
          setState(() => _error = e.toString());
        }
      }
    } finally {
      if (mounted && request == _requestSerial) {
        setState(() {
          _initialLoading = false;
          _loadingMore = false;
          _refreshing = false;
        });
        _scheduleFillViewport();
      }
    }
  }

  Future<void> _setDescending(bool value) async {
    if (_descending == value || _initialLoading || _loadingMore) return;
    if (value && _total <= 0) return;
    setState(() => _descending = value);
    await _loadPage(reset: true);
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  }

  String get _progressLabel => _total > 0
      ? '已加载 ${_chapters.length} / $_total'
      : '已加载 ${_chapters.length} 章';

  Widget _centeredList(Widget child) => ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.7,
            child: Center(child: child),
          ),
        ],
      );

  Widget _footer() {
    if (_loadingMore) {
      return const LkLoadingIndicator(
        minHeight: 72,
        size: 22,
        strokeWidth: 2,
      );
    }
    if (_error != null) {
      return SizedBox(
        height: 72,
        child: Center(
          child: TextButton.icon(
            onPressed: _loadPage,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    return SizedBox(
      height: 64,
      child: Center(
        child: Text(
          _hasMore ? '继续下滑加载' : '已加载全部章节',
          style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.bookTitle.isEmpty ? '章节列表' : widget.bookTitle,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              _chapters.isEmpty
                  ? _volumeTitle
                  : '$_volumeTitle · $_progressLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.normal,
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.58)),
            ),
          ],
        ),
        actions: [
          if (widget.currentChapterId > 0)
            IconButton(
              tooltip: '定位当前章节',
              onPressed: _locatingCurrent ? null : _jumpToCurrentChapter,
              icon: _locatingCurrent
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: MotionProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location_rounded),
            ),
          if (_availableVolumes.length > 1)
            PopupMenuButton<int>(
              tooltip: '切换分卷',
              position: PopupMenuPosition.under,
              offset: const Offset(0, 8),
              icon: const Icon(Icons.library_books_outlined),
              onSelected: _selectVolume,
              constraints: const BoxConstraints(minWidth: 224, maxWidth: 288),
              menuPadding: const EdgeInsets.symmetric(vertical: 8),
              color: Theme.of(context).colorScheme.surfaceContainer,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              itemBuilder: (_) => _availableVolumes
                  .map((volume) => _detailMenuItem<int>(
                        context,
                        value: volume.volumeId,
                        label: volume.title,
                        icon: Icons.library_books_outlined,
                        selected: volume.volumeId == _volumeId,
                        subtitle: volume.chapterCount > 0
                            ? '${volume.chapterCount} 章'
                            : null,
                      ))
                  .toList(growable: false),
            ),
          IconButton(
            tooltip: _descending ? '当前倒序，点击切换为正序' : '当前正序，点击切换为倒序',
            onPressed: _total > 0 && !_initialLoading && !_loadingMore
                ? () => _setDescending(!_descending)
                : null,
            icon: Icon(_descending
                ? Icons.arrow_downward_rounded
                : Icons.arrow_upward_rounded),
          ),
        ],
      ),
      body: MotionRefreshIndicator(
        onRefresh: _refresh,
        child: _initialLoading && _chapters.isEmpty
            ? _centeredList(const LkLoadingIndicator())
            : _error != null && _chapters.isEmpty
                ? _centeredList(
                    ContentStateView(
                      message: _error!,
                      onRetry: () => _loadPage(reset: true),
                    ),
                  )
                : Stack(
                    children: [
                      ListView.builder(
                        controller: _scroll,
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.only(
                            bottom: MediaQuery.of(context).padding.bottom),
                        itemCount: _chapters.length + 1,
                        itemBuilder: (_, i) {
                          if (i == _chapters.length) return _footer();
                      final c = _chapters[i];
                      final isCurrent = c.chapterId == widget.currentChapterId;
                      return Column(
                        key: isCurrent
                            ? _currentChapterKey
                            : ValueKey('chapter-${c.chapterId}'),
                        children: [
                          ListTile(
                            selected: c.chapterId == widget.currentChapterId,
                            selectedTileColor: Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.08),
                            title: Row(children: [
                              if (c.braveOnly) _braveAccessBadge(context),
                              Expanded(
                                child: Text(c.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ]),
                            subtitle: Text(c.wordCount >= 10000
                                ? '${(c.wordCount / 10000).toStringAsFixed(1)}万字'
                                : '${c.wordCount}字'),
                            trailing: c.locked && !c.unlocked
                                ? const Icon(Icons.lock_outline, size: 18)
                                : null,
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => ReaderPage(
                                        bookId: widget.bookId,
                                        bookTitle: widget.bookTitle,
                                        bookCoverUrl: widget.bookCoverUrl,
                                        chapterId: c.chapterId,
                                        chapterTitle: c.title,
                                        volumeId: _volumeId,
                                      )),
                            ),
                          ),
                          const LkFadedDivider(),
                        ],
                      );
                    },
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
}
