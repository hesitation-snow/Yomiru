import '../services/app_motion.dart';
import '../services/app_theme.dart';
import '../widgets/account_scope.dart';
import '../api/lk_client.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api/lk_api.dart';
import '../api/models.dart';
import '../services/avatar_cache.dart';
import '../services/emoji_catalog.dart';
import '../widgets/common.dart';
import '../widgets/content_state_view.dart';
import '../widgets/emoji_panel.dart';
import '../widgets/emoji_text.dart';
import '../widgets/m3_controls.dart';
import '../widgets/m3_menu_sheet.dart';
import '../widgets/scrollable_status.dart';
import 'media_viewer_page.dart';
import 'user_profile_page.dart';

class CommentsPage extends StatefulWidget {
  final int bookId;
  final String bookTitle;

  final int volumeId;
  final int dynamicId;
  final LKDynamicItem? dynamicPreview;
  final ValueChanged<LKTopicTag>? onTopicTap;
  const CommentsPage(
      {super.key,
      this.bookId = 0,
      this.bookTitle = '',
      this.volumeId = 0,
      this.dynamicId = 0,
      this.dynamicPreview,
      this.onTopicTap});

  @override
  State<CommentsPage> createState() => _CommentsPageState();
}

class _CommentsPageState extends State<CommentsPage> {
  static const int _pageSize = 20;
  List<LKComment> _comments = [];
  String? _error;
  bool _loading = true;
  bool _loadingMore = false;
  String? _loadMoreError;
  int _page = 0;
  String _cursor = '';
  bool _hasMore = true;
  int _loadSerial = 0;
  int _dynamicDetailSerial = 0;
  bool _refreshing = false;
  final _input = TextEditingController();
  final _inputBarKey = GlobalKey<_CommentsInputBarState>();
  bool _inputActive = false;
  bool _discardDialogOpen = false;
  bool _togglingDynamicLike = false;
  bool _togglingDynamicFav = false;
  bool _deletingDynamic = false;
  final Set<int> _deletingComments = <int>{};

  bool get _hasDraft =>
      _input.text.trim().isNotEmpty || _pendingMedia.isNotEmpty;

  final Map<String, String> _emojiUrl =
      Map<String, String>.from(YomiruEmojiCatalog.urls);
  List<LKEmojiGroup> _emojiGroups = YomiruEmojiCatalog.groups;
  final _picker = ImagePicker();
  final List<LKDynamicMedia> _pendingMedia = [];
  LKDynamicItem? _dynamicDetail;
  String? _dynamicDetailError;
  bool _uploadingImage = false;
  bool _publishing = false;
  final _liking = <int>{};
  final Set<String> _selectedPollOptions = <String>{};
  bool _pollSubmitting = false;
  final Map<int, List<LKComment>> _repliesByComment = {};
  final Set<int> _expandedReplies = <int>{};
  final Set<int> _loadingReplies = <int>{};
  final Map<int, String> _replyErrors = <int, String>{};
  final Map<int, int> _replyPages = <int, int>{};
  final Map<int, String> _replyCursors = <int, String>{};
  final Map<int, bool> _replyHasMore = <int, bool>{};
  LKComment? _replyTarget;
  int _replyParentCommentId = 0;

  bool get _isVolume => widget.volumeId > 0;
  bool get _isDynamic => widget.dynamicId > 0;

  @override
  void initState() {
    super.initState();
    LKClient.sessionRev.addListener(_onSessionChanged);
    _load();
    _loadEmojis();
    if (_isDynamic) _loadDynamicDetail();
  }

  @override
  void dispose() {
    LKClient.sessionRev.removeListener(_onSessionChanged);
    _input.dispose();
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    _loadSerial++;
    _dynamicDetailSerial++;
    _input.clear();
    setState(() {
      _page = 0;
      _cursor = '';
      _hasMore = true;
      _loading = true;
      _loadingMore = false;
      _refreshing = false;
      _error = null;
      _loadMoreError = null;
      _dynamicDetail = null;
      _dynamicDetailError = null;
      _togglingDynamicLike = false;
      _togglingDynamicFav = false;
      _deletingDynamic = false;
      _deletingComments.clear();
      _selectedPollOptions.clear();
      _pollSubmitting = false;
      _publishing = false;
      _liking.clear();
      _uploadingImage = false;
      _pendingMedia.clear();
      _replyErrors.clear();
      _replyPages.clear();
      _replyCursors.clear();
      _replyHasMore.clear();
      _replyTarget = null;
      _replyParentCommentId = 0;
      _comments = [];
      _repliesByComment.clear();
      _loadingReplies.clear();
      _expandedReplies.clear();
    });
    unawaited(_load());
    if (_isDynamic) unawaited(_loadDynamicDetail());
  }

  Future<void> _loadEmojis() async {
    try {
      final groups = await YomiruEmojiCatalog.load();
      if (!mounted) return;
      setState(() {
        _emojiGroups = groups;
        _emojiUrl
          ..clear()
          ..addAll(YomiruEmojiCatalog.urls);
      });
    } catch (_) {}
  }

  Future<LKCommentPage> _requestCommentPage({
    required int page,
    required String cursor,
    int commentId = 0,
  }) {
    if (_isDynamic) {
      return LKApi.dynamicCommentPage(
        widget.dynamicId,
        commentId: commentId,
        cursor: cursor,
        page: page,
        pageSize: _pageSize,
      );
    }
    if (_isVolume) {
      return LKApi.volumeCommentPage(
        widget.bookId,
        widget.volumeId,
        page,
        pageSize: _pageSize,
        commentId: commentId,
      );
    }
    return LKApi.bookCommentPage(
      widget.bookId,
      page,
      pageSize: _pageSize,
      commentId: commentId,
    );
  }

  static List<LKComment> _mergeComments(
      Iterable<LKComment> first, Iterable<LKComment> second) {
    final seen = <int>{};
    return [...first, ...second]
        .where(
            (comment) => comment.commentId <= 0 || seen.add(comment.commentId))
        .toList(growable: false);
  }

  void _seedReplyPreviews(Iterable<LKComment> comments) {
    for (final comment in comments) {
      if (comment.commentId <= 0 ||
          comment.replies.isEmpty ||
          _repliesByComment.containsKey(comment.commentId)) {
        continue;
      }
      _repliesByComment[comment.commentId] = comment.replies;
      _replyPages[comment.commentId] = 0;
      _replyCursors[comment.commentId] = '';
      _replyHasMore[comment.commentId] =
          comment.replyCount > comment.replies.length;
      _expandedReplies.add(comment.commentId);
    }
  }

  Future<void> _load({bool reset = true}) async {
    if (!reset && (_loading || _refreshing || _loadingMore || !_hasMore)) {
      return;
    }
    final requestSerial = reset ? ++_loadSerial : _loadSerial;
    final targetPage = reset ? 1 : _page + 1;
    final targetCursor = reset ? '' : _cursor;
    setState(() {
      if (reset) {
        _loadingReplies.clear();
        _loadingMore = false;
        _loading = _comments.isEmpty;
        _refreshing = _comments.isNotEmpty;
        _error = null;
        _loadMoreError = null;
      } else {
        _loadingMore = true;
        _loadMoreError = null;
      }
    });
    try {
      final result =
          await _requestCommentPage(page: targetPage, cursor: targetCursor);
      if (!mounted || requestSerial != _loadSerial) return;
      setState(() {
        if (reset) {
          _comments = result.items;
          _repliesByComment.clear();
          _expandedReplies.clear();
          _replyErrors.clear();
          _replyPages.clear();
          _replyCursors.clear();
          _replyHasMore.clear();
          _seedReplyPreviews(result.items);
        } else {
          final before = _comments.length;
          _comments = _mergeComments(_comments, result.items);
          _seedReplyPreviews(result.items);
          if (_comments.length == before && result.items.isNotEmpty) {
            _hasMore = false;
          }
        }
        _page = result.page;
        _cursor = result.nextCursor;
        if (reset || _hasMore) {
          _hasMore = result.hasMore && result.items.isNotEmpty;
        }
        _error = null;
      });
    } catch (e) {
      if (mounted && requestSerial == _loadSerial) {
        if (reset && _comments.isEmpty) {
          setState(() => _error = e.toString());
        } else if (reset) {
          showLkError(context, e);
        } else {
          setState(() => _loadMoreError = e.toString());
        }
      }
    } finally {
      if (mounted && requestSerial == _loadSerial) {
        setState(() {
          _loading = false;
          _loadingMore = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _loadDynamicDetail() async {
    final serial = ++_dynamicDetailSerial;
    final session = SessionStamp();
    if (mounted && _dynamicDetailError != null) {
      setState(() => _dynamicDetailError = null);
    }
    try {
      final detail = await LKApi.dynamicDetail(widget.dynamicId);
      if (!mounted || !session.isCurrent || serial != _dynamicDetailSerial) {
        return;
      }
      setState(() {
        _dynamicDetail = detail;
        _dynamicDetailError = null;
        _selectedPollOptions
          ..clear()
          ..addAll(detail.poll?.options
                  .where((option) => option.selected)
                  .map((option) => option.id) ??
              const []);
      });
      unawaited(
          LKApi.markDynamicRead(dynamicId: widget.dynamicId).catchError((_) {}));
    } catch (_) {
      if (!mounted || !session.isCurrent || serial != _dynamicDetailSerial) {
        return;
      }
      if (_dynamicDetail == null && widget.dynamicPreview == null) {
        setState(() => _dynamicDetailError = '动态加载失败，点击重试');
      }
    }
  }

  Future<void> _publish() async {
    final content = _input.text.trim();
    if (content.isEmpty || _publishing || _uploadingImage) return;
    final session = SessionStamp();
    final draft = _input.text;
    final media = List<LKDynamicMedia>.of(_pendingMedia);
    setState(() => _publishing = true);
    final replyTarget = _replyTarget;
    final replyIds = replyTarget == null
        ? (rootCommentId: 0, replyCommentId: 0)
        : resolveBookCommentReplyIds(
            replyTarget,
            parentCommentId: _replyParentCommentId,
          );
    final replyRootId = replyTarget == null
        ? 0
        : _isDynamic
            ? (_replyParentCommentId > 0
                ? _replyParentCommentId
                : replyTarget.rootCommentId > 0
                    ? replyTarget.rootCommentId
                    : replyTarget.commentId)
            : replyIds.rootCommentId;
    try {
      if (_isDynamic) {
        await LKApi.publishDynamicComment(widget.dynamicId, content,
            replyCommentId: replyTarget?.commentId ?? 0, media: media);
      } else if (_isVolume) {
        await LKApi.publishBookComment(widget.bookId, content,
            volumeId: widget.volumeId,
            rootCommentId: replyIds.rootCommentId,
            replyCommentId: replyIds.replyCommentId,
            media: media);
      } else {
        await LKApi.publishBookComment(widget.bookId, content,
            rootCommentId: replyIds.rootCommentId,
            replyCommentId: replyIds.replyCommentId,
            media: media);
      }
      if (!mounted || !session.isCurrent) return;
      if (_input.text == draft) _input.clear();
      _pendingMedia.removeWhere(media.contains);
      if (mounted && identical(_replyTarget, replyTarget)) {
        setState(() {
          _replyTarget = null;
          _replyParentCommentId = 0;
        });
      }
      if (replyRootId > 0 && mounted) {
        LKComment? root;
        for (final comment in _comments) {
          if (comment.commentId == replyRootId) {
            root = comment;
            break;
          }
        }
        if (root != null) {
          setState(() => _expandedReplies.add(replyRootId));
          await _loadReplies(root, reset: true);
        } else {
          await _load();
        }
      } else {
        await _load();
      }
    } catch (e) {
      if (mounted) showLkError(context, e);
    } finally {
      if (mounted && session.isCurrent) setState(() => _publishing = false);
    }
  }

  Future<void> _pickImage() async {
    if (_uploadingImage || _publishing || _pendingMedia.length >= 9) return;
    final session = SessionStamp();
    setState(() => _uploadingImage = true);
    try {
      final file = await _picker.pickImage(
          source: ImageSource.gallery, imageQuality: 88, maxWidth: 2048);
      if (file == null || !mounted || !session.isCurrent) return;
      final media = await LKApi.uploadCommentImage(file.path);
      if (mounted && session.isCurrent) {
        setState(() => _pendingMedia.add(media));
      }
    } catch (e) {
      if (mounted && session.isCurrent) showLkError(context, e);
    } finally {
      if (mounted && session.isCurrent) setState(() => _uploadingImage = false);
    }
  }

  Future<void> _toggleReplies(LKComment comment) async {
    if (comment.commentId <= 0 || _loadingReplies.contains(comment.commentId)) {
      return;
    }
    if (_expandedReplies.contains(comment.commentId)) {
      setState(() => _expandedReplies.remove(comment.commentId));
      return;
    }
    setState(() => _expandedReplies.add(comment.commentId));
    if (_repliesByComment.containsKey(comment.commentId) &&
        (_replyPages[comment.commentId] ?? 0) > 0) {
      return;
    }
    await _loadReplies(comment, reset: true);
  }

  Future<void> _loadReplies(LKComment comment, {bool reset = false}) async {
    final session = SessionStamp();
    final revision = _loadSerial;
    bool current() => mounted && session.isCurrent && revision == _loadSerial;
    final commentId = comment.commentId;
    if (commentId <= 0 || _loadingReplies.contains(commentId)) return;
    if (!reset && !(_replyHasMore[commentId] ?? false)) return;
    final page = reset ? 1 : (_replyPages[commentId] ?? 0) + 1;
    final cursor = reset ? '' : (_replyCursors[commentId] ?? '');
    setState(() {
      _loadingReplies.add(commentId);
      _replyErrors.remove(commentId);
    });
    try {
      final result = await _requestCommentPage(
          page: page, cursor: cursor, commentId: commentId);
      if (!current()) return;
      setState(() {
        final existing = _repliesByComment[commentId] ?? const <LKComment>[];
        final merged =
            reset ? result.items : _mergeComments(existing, result.items);
        _repliesByComment[commentId] = merged;
        _replyPages[commentId] = result.page;
        _replyCursors[commentId] = result.nextCursor;
        _replyHasMore[commentId] = result.hasMore;
      });
    } catch (e) {
      if (!current()) return;
      setState(() => _replyErrors[commentId] = e.toString());
    } finally {
      if (current()) setState(() => _loadingReplies.remove(commentId));
    }
  }

  Widget _renderContent(String content) =>
      LkEmojiText(text: content, emojiUrls: _emojiUrl);

  String _formatCommentTime(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    final number = int.tryParse(value);
    final date = number == null
        ? DateTime.tryParse(value.replaceFirst(' ', 'T'))
        : DateTime.fromMillisecondsSinceEpoch(
            number > 20000000000 ? number : number * 1000);
    if (date == null) return value.replaceFirst('T', ' ').split('.').first;
    String two(int n) => n.toString().padLeft(2, '0');
    final local = date.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _toggleLike(dynamic c) async {
    if (_liking.contains(c.commentId)) return;
    final session = SessionStamp();
    final wasLiked = c.liked as bool;
    final rootIndex = _comments.indexOf(c);
    var replyIndex = -1;
    var replyParentId = 0;
    if (rootIndex < 0) {
      for (final entry in _repliesByComment.entries) {
        final index = entry.value.indexOf(c);
        if (index >= 0) {
          replyParentId = entry.key;
          replyIndex = index;
          break;
        }
      }
    }
    if (rootIndex < 0 && replyIndex < 0) return;
    _liking.add(c.commentId as int);
    final updated = LKComment(
      commentId: c.commentId,
      rootCommentId: c.rootCommentId,
      replyToCommentId: c.replyToCommentId,
      userUid: c.userUid,
      nickname: c.nickname,
      replyToNickname: c.replyToNickname,
      avatar: c.avatar,
      content: c.content,
      time: c.time,
      likeCount: (c.likeCount as int) + (wasLiked ? -1 : 1),
      liked: !wasLiked,
      media: c.media,
      replyCount: c.replyCount,
      replies: c.replies,
    );
    setState(() {
      if (rootIndex >= 0) {
        _comments[rootIndex] = updated;
      } else {
        final replies = List<LKComment>.from(_repliesByComment[replyParentId]!);
        replies[replyIndex] = updated;
        _repliesByComment[replyParentId] = replies;
      }
    });
    try {
      if (_isDynamic) {
        await LKApi.toggleDynamicCommentLike(
            widget.dynamicId, c.commentId, !wasLiked);
      } else {
        await LKApi.likeBookComment(widget.bookId, c.commentId, !wasLiked,
            volumeId: widget.volumeId,
            rootCommentId:
                c.rootCommentId > 0 ? c.rootCommentId : replyParentId);
      }
    } catch (e) {
      if (!mounted || !session.isCurrent) return;
      setState(() {
        final currentRoot = _comments.indexOf(updated);
        if (currentRoot >= 0) {
          _comments[currentRoot] = c;
        } else {
          final replies =
              List<LKComment>.of(_repliesByComment[replyParentId] ?? []);
          final currentReply = replies.indexOf(updated);
          if (currentReply >= 0) {
            replies[currentReply] = c;
            _repliesByComment[replyParentId] = replies;
          }
        }
      });
      showLkError(context, e);
    } finally {
      if (session.isCurrent) _liking.remove(c.commentId);
    }
  }

  Widget _likeButton(dynamic c) {
    final liked = c.liked as bool;
    final scheme = Theme.of(context).colorScheme;
    final idleColor = scheme.onSurfaceVariant;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text('${c.likeCount}',
          style:
              TextStyle(fontSize: 11, color: liked ? scheme.error : idleColor)),
      IconButton(
        visualDensity: VisualDensity.compact,
        icon: Icon(
          liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          size: 18,
          color: liked ? scheme.error : idleColor,
        ),
        onPressed: () => _toggleLike(c),
      ),
    ]);
  }

  Future<void> _copyComment(dynamic c) async {
    final text = (c.content as String)
        .replaceAll(RegExp(r'\{:[^:]+:\}|\[[a-zA-Z]+:\d+\]'), '');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      showLkSnackBar(context, '已复制评论', tone: LkNoticeTone.success);
    }
  }

  Widget _mediaGallery(List<LKDynamicMedia> media) {
    if (media.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: media
            .map((item) => GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => MediaViewerPage(url: item.url)),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: CachedNetworkImage(
                      fadeOutDuration: AppMotion.duration(context, 1000),
                      fadeInDuration: AppMotion.duration(context, 500),
                      imageUrl: item.url,
                      width: 92,
                      height: 92,
                      memCacheWidth: imageCacheDimension(context, 92),
                      fit: BoxFit.cover,
                    ),
                  ),
                ))
            .toList(),
      ),
    );
  }

  Widget _dynamicHeader() {
    final item = _dynamicDetail ?? widget.dynamicPreview;
    if (item == null) {
      if (_dynamicDetailError != null) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: ContentStateView(
            message: _dynamicDetailError!,
            onRetry: _loadDynamicDetail,
          ),
        );
      }
      return const Padding(
        padding: EdgeInsets.all(16),
        child: LkLoadingIndicator(minHeight: 180),
      );
    }
    final poll = item.poll;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      child: InkWell(
        onLongPress: () => _copyDynamicContent(item),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                GestureDetector(
                  onTap: item.authorUid > 0
                      ? () => openUserProfile(context, item.authorUid)
                      : null,
                  child: CircleAvatar(
                    radius: 18,
                    backgroundImage:
                        YomiruAvatarCache.providerOrNull(item.avatar),
                    child: YomiruAvatarCache.providerOrNull(item.avatar) == null
                        ? const Icon(Icons.person)
                        : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: GestureDetector(
                    onTap: item.authorUid > 0
                        ? () => openUserProfile(context, item.authorUid)
                        : null,
                    child: Text(item.nickname.isEmpty ? '未知用户' : item.nickname,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ),
                Text(item.time,
                    style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ]),
              const SizedBox(height: 12),
              if (item.title.trim().isNotEmpty &&
                  item.summary.trim().isNotEmpty &&
                  item.title.trim() != item.summary.trim()) ...[
                Text(item.title,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
              ],
              Builder(builder: (context) {
                final topicTags = item.topicTags.isNotEmpty
                    ? item.topicTags
                    : (widget.dynamicPreview?.topicTags ??
                        const <LKTopicTag>[]);
                if (topicTags.isEmpty) return const SizedBox.shrink();
                final color = Theme.of(context).colorScheme.primary;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final tag in topicTags)
                        if (widget.onTopicTap != null)
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () => widget.onTopicTap!(tag),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              child: Text(
                                '# ${tag.name}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: color,
                                  height: 1.3,
                                ),
                              ),
                            ),
                          )
                        else
                          Text(
                            '# ${tag.name}',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: color,
                              height: 1.3,
                            ),
                          ),
                    ],
                  ),
                );
              }),
              if (item.displayContent.trim().isNotEmpty)
                _renderContent(item.displayContent),
              _mediaGallery(item.media),
              if (poll != null) _pollCard(poll),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('评论 ${item.commentCount} · 赞 ${item.likeCount}',
                      style: TextStyle(
                          fontSize: 12,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                  const Spacer(),
                  if (LKClient.shared.session.isLoggedIn &&
                      item.dynamicId > 0) ...[
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: item.liked ? '取消点赞' : '点赞',
                      onPressed: _togglingDynamicLike
                          ? null
                          : () => _toggleDynamicLike(item),
                      icon: Icon(
                        item.liked
                            ? Icons.thumb_up_rounded
                            : Icons.thumb_up_outlined,
                        size: 18,
                        color: item.liked
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: item.favorited ? '取消收藏' : '收藏',
                      onPressed: _togglingDynamicFav
                          ? null
                          : () => _toggleDynamicFavorite(item),
                      icon: Icon(
                        item.favorited
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        size: 19,
                        color: item.favorited
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _toggleDynamicLike(LKDynamicItem item) async {
    if (_togglingDynamicLike || item.dynamicId <= 0) return;
    final session = SessionStamp();
    final nextLiked = !item.liked;
    final delta = nextLiked ? 1 : -1;
    setState(() => _togglingDynamicLike = true);
    try {
      await LKApi.toggleDynamicLike(item.dynamicId, nextLiked);
      if (!mounted || !session.isCurrent) return;
      setState(() {
        _dynamicDetail = item.copyWith(
          liked: nextLiked,
          hasLikedState: true,
          likeCount: (item.likeCount + delta).clamp(0, 1 << 30),
        );
      });
    } catch (_) {
      if (mounted && session.isCurrent) {
        showLkError(context, '点赞操作失败，请重试');
      }
    } finally {
      if (mounted && session.isCurrent) {
        setState(() => _togglingDynamicLike = false);
      }
    }
  }

  Future<void> _toggleDynamicFavorite(LKDynamicItem item) async {
    if (_togglingDynamicFav || item.dynamicId <= 0) return;
    final session = SessionStamp();
    final nextFav = !item.favorited;
    setState(() => _togglingDynamicFav = true);
    try {
      await LKApi.toggleDynamicFavorite(item.dynamicId, nextFav);
      if (!mounted || !session.isCurrent) return;
      setState(() {
        _dynamicDetail = LKDynamicItem(
          dynamicId: item.dynamicId,
          authorUid: item.authorUid,
          targetType: item.targetType,
          eventType: item.eventType,
          nickname: item.nickname,
          avatar: item.avatar,
          authorMedals: item.authorMedals,
          title: item.title,
          summary: item.summary,
          likeCount: item.likeCount,
          commentCount: item.commentCount,
          favoriteCount:
              (item.favoriteCount + (nextFav ? 1 : -1)).clamp(0, 1 << 30),
          liked: item.liked,
          hasLikedState: item.hasLikedState,
          favorited: nextFav,
          read: item.read,
          time: item.time,
          bookId: item.bookId,
          bookTitle: item.bookTitle,
          bookCover: item.bookCover,
          bookMarkedBrave: item.bookMarkedBrave,
          media: item.media,
          topicTags: item.topicTags,
          poll: item.poll,
        );
      });
      showFloatingPrompt(context, nextFav ? '已收藏动态' : '已取消收藏');
    } catch (_) {
      if (mounted && session.isCurrent) {
        showLkError(context, '收藏操作失败，请重试');
      }
    } finally {
      if (mounted && session.isCurrent) {
        setState(() => _togglingDynamicFav = false);
      }
    }
  }

  Future<void> _copyDynamicContent(LKDynamicItem item) async {
    final buffer = StringBuffer();
    if (item.title.isNotEmpty && item.summary.trim().isNotEmpty) {
      buffer.writeln(item.title);
    }
    final content = item.displayContent.trim();
    if (content.isNotEmpty) {
      buffer.write(content);
    }
    final text = buffer.toString().trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      showLkSnackBar(context, '已复制动态内容', tone: LkNoticeTone.success);
    }
  }

  Future<void> _copyDynamicUrl(LKDynamicItem item) async {
    if (item.dynamicId <= 0) return;
    await Clipboard.setData(
        ClipboardData(text: dynamicWebsiteUrl(item.dynamicId)));
    if (mounted) {
      showLkSnackBar(context, '已复制动态链接', tone: LkNoticeTone.success);
    }
  }

  bool _canDeleteDynamicComment(LKComment c) =>
      _isDynamic &&
      LKClient.shared.session.isLoggedIn &&
      c.commentId > 0 &&
      c.userUid > 0 &&
      c.userUid == LKClient.shared.session.uid;

  void _showCommentActionsSheet(
    LKComment c, {
    required bool isReply,
    required int parentCommentId,
  }) {
    showModalBottomSheet<void>(
      sheetAnimationStyle: AppMotion.style(context),
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (sheetCtx) => M3MenuSheet(
        title: '评论操作',
        icon: Icons.more_horiz_rounded,
        children: [
          M3OptionTile(
            title: '复制评论',
            icon: Icons.copy_rounded,
            onTap: () {
              Navigator.pop(sheetCtx);
              unawaited(_copyComment(c));
            },
          ),
          if (_canDeleteDynamicComment(c))
            M3OptionTile(
              title: '删除评论',
              icon: Icons.delete_outline_rounded,
              danger: true,
              onTap: () {
                Navigator.pop(sheetCtx);
                unawaited(_confirmAndDeleteComment(
                  c,
                  isReply: isReply,
                  parentCommentId: parentCommentId,
                ));
              },
            ),
        ],
      ),
    );
  }

  Future<void> _confirmAndDeleteDynamic(LKDynamicItem item) async {
    if (!_isDynamic || _deletingDynamic || item.dynamicId <= 0) return;
    final ok = await confirmLkDelete(
      context,
      title: '删除动态',
      content: '删除后无法恢复，确定删除这条动态？',
    );
    if (!ok || !mounted) return;
    final session = SessionStamp();
    setState(() => _deletingDynamic = true);
    try {
      final deleted = await LKApi.deleteDynamic(item.dynamicId);
      if (!mounted || !session.isCurrent) return;
      if (!deleted) {
        showLkError(context, '删除失败，请稍后再试');
        return;
      }
      showLkSnackBar(context, '已删除动态', tone: LkNoticeTone.success);
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted && session.isCurrent) {
        showLkError(context, '删除失败，请稍后再试');
      }
    } finally {
      if (mounted && session.isCurrent) {
        setState(() => _deletingDynamic = false);
      }
    }
  }

  Future<void> _confirmAndDeleteComment(
    LKComment c, {
    required bool isReply,
    required int parentCommentId,
  }) async {
    if (!_isDynamic ||
        c.commentId <= 0 ||
        _deletingComments.contains(c.commentId)) {
      return;
    }
    final ok = await confirmLkDelete(
      context,
      title: '删除评论',
      content: '删除后无法恢复，确定删除这条评论？',
    );
    if (!ok || !mounted) return;
    final session = SessionStamp();
    if (!_deletingComments.add(c.commentId)) return;
    try {
      final result =
          await LKApi.deleteDynamicComment(widget.dynamicId, c.commentId);
      if (!mounted || !session.isCurrent) return;
      if (!result.deleted) {
        showLkError(context, '删除失败，请稍后再试');
        return;
      }
      final effectiveRootId = result.rootCommentId > 0
          ? result.rootCommentId
          : (isReply && parentCommentId > 0
              ? parentCommentId
              : (c.rootCommentId > 0 && c.rootCommentId != c.commentId
                  ? c.rootCommentId
                  : 0));
      LKComment? parentToRefresh;
      setState(() {
        final currentDetail = _dynamicDetail ?? widget.dynamicPreview;
        if (currentDetail != null) {
          _dynamicDetail = currentDetail.copyWith(
            commentCount: (currentDetail.commentCount - 1).clamp(0, 1 << 30),
          );
        }
        if (_replyTarget?.commentId == c.commentId ||
            (effectiveRootId == 0 && _replyParentCommentId == c.commentId)) {
          _replyTarget = null;
          _replyParentCommentId = 0;
        }
        if (effectiveRootId > 0) {
          final existingReplies = _repliesByComment[effectiveRootId];
          if (existingReplies != null) {
            _repliesByComment[effectiveRootId] = existingReplies
                .where((reply) => reply.commentId != c.commentId)
                .toList(growable: false);
          }
          final parentIdx =
              _comments.indexWhere((item) => item.commentId == effectiveRootId);
          if (parentIdx >= 0) {
            final parent = _comments[parentIdx];
            final updatedParent = LKComment(
              commentId: parent.commentId,
              rootCommentId: parent.rootCommentId,
              replyToCommentId: parent.replyToCommentId,
              userUid: parent.userUid,
              nickname: parent.nickname,
              replyToNickname: parent.replyToNickname,
              avatar: parent.avatar,
              content: parent.content,
              likeCount: parent.likeCount,
              time: parent.time,
              liked: parent.liked,
              media: parent.media,
              replyCount: (parent.replyCount - 1).clamp(0, 1 << 30),
              replies: parent.replies
                  .where((reply) => reply.commentId != c.commentId)
                  .toList(growable: false),
            );
            final nextComments = List<LKComment>.of(_comments);
            nextComments[parentIdx] = updatedParent;
            _comments = nextComments;
            parentToRefresh = updatedParent;
          }
        } else {
          _comments = _comments
              .where((item) => item.commentId != c.commentId)
              .toList();
          _repliesByComment.remove(c.commentId);
          _expandedReplies.remove(c.commentId);
          _loadingReplies.remove(c.commentId);
          _replyErrors.remove(c.commentId);
          _replyPages.remove(c.commentId);
          _replyCursors.remove(c.commentId);
          _replyHasMore.remove(c.commentId);
        }
      });
      showLkSnackBar(context, '已删除评论', tone: LkNoticeTone.success);
      if (effectiveRootId > 0 &&
          parentToRefresh != null &&
          _expandedReplies.contains(effectiveRootId)) {
        await _loadReplies(parentToRefresh!, reset: true);
      }
    } catch (_) {
      if (mounted && session.isCurrent) {
        showLkError(context, '删除失败，请稍后再试');
      }
    } finally {
      if (session.isCurrent) {
        _deletingComments.remove(c.commentId);
      }
    }
  }

  Widget _pollCard(LKDynamicPoll poll) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(poll.title.isEmpty ? '投票' : poll.title,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            if (poll.description.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(poll.description,
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            ],
            ...poll.options.map((option) {
              final selected = _selectedPollOptions.contains(option.id);
              final locked = poll.voted || poll.ended;
              final subtitle = locked
                  ? Text(
                      '${option.voteCount} 票${option.percent > 0 ? ' · ${option.percent.toStringAsFixed(1)}%' : ''}')
                  : null;
              if (!poll.multiple) {
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  title: Text(option.text),
                  subtitle: subtitle,
                  enabled: !locked,
                  onTap: locked
                      ? null
                      : () => setState(() {
                            _selectedPollOptions
                              ..clear()
                              ..add(option.id);
                          }),
                );
              }
              return CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: selected,
                title: Text(option.text),
                subtitle: subtitle,
                onChanged: locked
                    ? null
                    : (value) {
                        setState(() {
                          if (value == true) {
                            _selectedPollOptions.add(option.id);
                          } else {
                            _selectedPollOptions.remove(option.id);
                          }
                        });
                      },
              );
            }),
            if (!poll.voted && !poll.ended)
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                      onPressed: _pollSubmitting || _selectedPollOptions.isEmpty
                          ? null
                          : () async {
                              final session = SessionStamp();
                              setState(() => _pollSubmitting = true);
                              try {
                                await LKApi.submitDynamicPollVote(
                                    widget.dynamicId,
                                    _selectedPollOptions.toList());
                                if (!mounted || !session.isCurrent) return;
                                await _loadDynamicDetail();
                              } catch (e) {
                                if (mounted && session.isCurrent) {
                                  showLkError(context, e);
                                }
                              } finally {
                                if (mounted && session.isCurrent) {
                                  setState(() => _pollSubmitting = false);
                                }
                              }
                            },
                  child: Text(_pollSubmitting ? '提交中' : '投票'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _replyControls(LKComment comment,
      {bool isReply = false, int parentCommentId = 0}) {
    final expanded = !isReply && _expandedReplies.contains(comment.commentId);
    final loading = !isReply && _loadingReplies.contains(comment.commentId);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          TextButton.icon(
            onPressed: () {
              setState(() {
                _replyTarget = comment;
                _replyParentCommentId = isReply ? parentCommentId : 0;
              });
              _inputBarKey.currentState?.focusInput();
            },
            icon: const Icon(Icons.reply_rounded, size: 17),
            label: Text(
                _replyTarget?.commentId == comment.commentId ? '正在回复' : '回复'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
          ),
          if (!isReply &&
              (comment.replyCount > 0 ||
                  (_repliesByComment[comment.commentId]?.isNotEmpty ?? false)))
            TextButton.icon(
              onPressed: loading ? null : () => _toggleReplies(comment),
              icon: Icon(expanded
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded),
              label: Text(loading
                  ? '加载回复…'
                  : expanded
                      ? '收起回复'
                      : '查看 ${comment.replyCount} 条回复'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
            ),
        ],
      ),
    );
  }

  Widget _replyList(LKComment parent) {
    if (!_expandedReplies.contains(parent.commentId)) {
      return const SizedBox.shrink();
    }
    final replies = _repliesByComment[parent.commentId] ?? const <LKComment>[];
    final loading = _loadingReplies.contains(parent.commentId);
    final error = _replyErrors[parent.commentId];
    if (replies.isEmpty) {
      if (loading) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(child: LkLoadingIndicator()),
        );
      }
      if (error != null) {
        return Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _loadReplies(parent, reset: true),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('回复加载失败，点击重试'),
          ),
        );
      }
    }
    if (replies.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text('暂时没有可显示的回复',
            style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
    }
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
        ),
      ),
      child: Column(
        children: [
          ...replies.map((reply) => _commentItem(reply,
              isReply: true, parentCommentId: parent.commentId)),
          if (error != null)
            TextButton.icon(
              onPressed: () => _loadReplies(parent),
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('继续加载失败，点击重试'),
            )
          else if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Center(child: LkLoadingIndicator()),
            )
          else if (_replyHasMore[parent.commentId] ?? false)
            TextButton.icon(
              onPressed: () => _loadReplies(parent),
              icon: const Icon(Icons.expand_more_rounded, size: 18),
              label: const Text('加载更多回复'),
            ),
        ],
      ),
    );
  }

  bool _onCommentScroll(ScrollNotification notification) {
    if (notification.metrics.axis == Axis.vertical &&
        notification.metrics.extentAfter < 480 &&
        !_loading &&
        !_refreshing &&
        !_loadingMore &&
        _loadMoreError == null &&
        _hasMore) {
      unawaited(_load(reset: false));
    }
    return false;
  }

  Widget _commentPageFooter() {
    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _load(reset: false),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('加载更多失败，点击重试'),
          ),
        ),
      );
    }
    if (!_loading && !_refreshing && !_loadingMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_loading &&
            !_refreshing &&
            !_loadingMore &&
            _loadMoreError == null &&
            _hasMore) {
          unawaited(_load(reset: false));
        }
      });
    }
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 18),
      child: Center(child: LkLoadingIndicator()),
    );
  }

  Widget _commentItem(dynamic c,
      {bool isReply = false, int parentCommentId = 0}) {
    final platform = Theme.of(context).platform;
    final touchPlatform =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final avatar = CircleAvatar(
      radius: 24,
      backgroundImage: YomiruAvatarCache.providerOrNull(c.avatar),
      child: YomiruAvatarCache.providerOrNull(c.avatar) == null
          ? const Icon(Icons.person)
          : null,
    );
    final scheme = Theme.of(context).colorScheme;
    final author = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(c.nickname,
            style: TextStyle(fontSize: 13, color: scheme.primary)),
        if (c.replyToNickname.isNotEmpty)
          Text('回复 @${c.replyToNickname}',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        if (c.time.isNotEmpty)
          Text(
            _formatCommentTime(c.time),
            style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
          ),
      ],
    );
    final canDelete = c is LKComment && _canDeleteDynamicComment(c);
    return InkWell(
      hoverColor: touchPlatform ? Colors.transparent : null,
      focusColor: touchPlatform ? Colors.transparent : null,
      onLongPress: canDelete
          ? () => _showCommentActionsSheet(
                c,
                isReply: isReply,
                parentCommentId: parentCommentId,
              )
          : () => _copyComment(c),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 56,
              child: Align(
                alignment: Alignment.topCenter,
                child: GestureDetector(
                  onTap: c.userUid > 0
                      ? () => openUserProfile(context, c.userUid)
                      : null,
                  child: avatar,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: c.userUid > 0
                              ? () => openUserProfile(context, c.userUid)
                              : null,
                          child: author,
                        ),
                      ),
                      _likeButton(c),
                      if (canDelete)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: '评论操作',
                          icon: Icon(
                            Icons.more_horiz_rounded,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                          onPressed: () => _showCommentActionsSheet(
                            c,
                            isReply: isReply,
                            parentCommentId: parentCommentId,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  _renderContent(c.content),
                  _mediaGallery(c.media),
                  _replyControls(c,
                      isReply: isReply, parentCommentId: parentCommentId),
                  if (!isReply) _replyList(c),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDiscardAndPop() async {
    if (_publishing || _uploadingImage) {
      showFloatingPrompt(context, '评论或图片仍在发送中，请稍候');
      return;
    }
    if (!_hasDraft) {
      Navigator.of(context).pop();
      return;
    }
    if (_discardDialogOpen) return;
    _discardDialogOpen = true;
    try {
      final discard = await showDialog<bool>(
        animationStyle: AppMotion.style(context),
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('放弃这条评论？'),
          content: const Text('已输入的内容和图片不会被保存。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('放弃'),
            ),
          ],
        ),
      );
      if (discard == true && mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      _discardDialogOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final inputActive =
        _inputActive || MediaQuery.viewInsetsOf(context).bottom > 0;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (context, _, __) {
        final hasDraft = _hasDraft;
        return PopScope(
          canPop: !inputActive && !hasDraft && !_publishing && !_uploadingImage,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (inputActive) {
              _inputBarKey.currentState?._dismissInput();
            } else {
              unawaited(_confirmDiscardAndPop());
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => _inputBarKey.currentState?._dismissInput(),
            child: _buildScaffold(context, inputActive: inputActive),
          ),
        );
      },
    );
  }

  void _showDynamicActionsSheet() {
    final item = _dynamicDetail ?? widget.dynamicPreview;
    if (item == null) return;
    final loggedIn = LKClient.shared.session.isLoggedIn;
    showModalBottomSheet<void>(
      sheetAnimationStyle: AppMotion.style(context),
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (sheetCtx) => M3MenuSheet(
        title: '动态操作',
        icon: Icons.more_horiz_rounded,
        children: [
          if (loggedIn && item.dynamicId > 0) ...[
            M3OptionTile(
              title: item.liked ? '已点赞（点击取消）' : '点赞此动态',
              icon: item.liked
                  ? Icons.thumb_up_rounded
                  : Icons.thumb_up_outlined,
              selected: item.liked,
              onTap: () {
                Navigator.pop(sheetCtx);
                unawaited(_toggleDynamicLike(item));
              },
            ),
            M3OptionTile(
              title: item.favorited ? '已收藏（点击取消）' : '收藏此动态',
              icon: item.favorited
                  ? Icons.star_rounded
                  : Icons.star_outline_rounded,
              selected: item.favorited,
              onTap: () {
                Navigator.pop(sheetCtx);
                unawaited(_toggleDynamicFavorite(item));
              },
            ),
          ],
          M3OptionTile(
            title: '复制动态链接',
            icon: Icons.link_rounded,
            onTap: () {
              Navigator.pop(sheetCtx);
              _copyDynamicUrl(item);
            },
          ),
          M3OptionTile(
            title: '复制动态内容',
            icon: Icons.copy_rounded,
            onTap: () {
              Navigator.pop(sheetCtx);
              _copyDynamicContent(item);
            },
          ),
          if (_isDynamic &&
              loggedIn &&
              item.dynamicId > 0 &&
              item.authorUid > 0 &&
              item.authorUid == LKClient.shared.session.uid)
            M3OptionTile(
              title: '删除动态',
              icon: Icons.delete_outline_rounded,
              danger: true,
              onTap: () {
                Navigator.pop(sheetCtx);
                unawaited(_confirmAndDeleteDynamic(item));
              },
            ),
        ],
      ),
    );
  }

  void _handleInputActiveChanged(bool active) {
    if (mounted && _inputActive != active) {
      setState(() => _inputActive = active);
    }
  }

  Widget _buildScaffold(BuildContext context, {required bool inputActive}) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: Text(_isDynamic
            ? '动态详情'
            : _isVolume
                ? '本卷评论'
                : '书评'),
        actions: [
          if (_isDynamic)
            IconButton(
              icon: const Icon(Icons.more_vert_rounded),
              tooltip: '更多',
              onPressed: _showDynamicActionsSheet,
            ),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: Stack(
            children: [
              _loading && !(_isDynamic && widget.dynamicPreview != null)
                  ? MotionRefreshIndicator(
                      onRefresh: () => Future.wait([
                        _load(),
                        if (_isDynamic) _loadDynamicDetail(),
                      ]),
                      child: const ScrollableStatus(child: LkLoadingIndicator()),
                    )
                  : MotionRefreshIndicator(
                      onRefresh: () => Future.wait([
                        _load(),
                        if (_isDynamic) _loadDynamicDetail(),
                      ]),
                      child: Stack(
                        children: [
                          NotificationListener<ScrollNotification>(
                            onNotification: _onCommentScroll,
                            child: ListView.builder(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.only(bottom: 12),
                              itemCount: (_isDynamic ? 1 : 0) +
                                  (_comments.isEmpty ? 1 : _comments.length) +
                                  (_comments.isNotEmpty &&
                                          (_hasMore ||
                                              _loadingMore ||
                                              _loadMoreError != null)
                                      ? 1
                                      : 0),
                              itemBuilder: (_, i) {
                                if (_isDynamic && i == 0) {
                                  return _dynamicHeader();
                                }
                                final contentIndex = i - (_isDynamic ? 1 : 0);
                                if (_comments.isEmpty && contentIndex == 0) {
                                  if (_loading) {
                                    return const LkLoadingIndicator(
                                        minHeight: 160);
                                  }
                                  if (_error != null) {
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 24),
                                      child: ContentStateView(
                                        message: _error!,
                                        onRetry: () => _load(),
                                      ),
                                    );
                                  }
                                  return SizedBox(
                                    height: 240,
                                    child: Center(
                                      child: Text(
                                        _isDynamic
                                            ? '还没有评论'
                                            : _isVolume
                                                ? '本卷还没有评论'
                                                : '还没有书评，来抢沙发',
                                        style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                if (contentIndex >= _comments.length) {
                                  return _commentPageFooter();
                                }
                                final c = _comments[contentIndex];
                                return _commentItem(c);
                              },
                            ),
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
              if (inputActive)
                Positioned.fill(
                  child: GestureDetector(
                    key: const ValueKey('comments-input-dismiss-barrier'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _inputBarKey.currentState?._dismissInput(),
                    onVerticalDragStart: (_) =>
                        _inputBarKey.currentState?._dismissInput(),
                    child: const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
        _CommentsInputBar(
          key: _inputBarKey,
          onInputActiveChanged: _handleInputActiveChanged,
          publishing: _publishing || _uploadingImage,
          controller: _input,
          emojiGroups: _emojiGroups,
          isVolume: _isVolume,
          hintText: _isDynamic ? '输入回复内容' : null,
          replyLabel: _replyTarget == null
              ? null
              : '回复 @${_replyTarget!.nickname.isEmpty ? '用户' : _replyTarget!.nickname}',
          onCancelReply: _replyTarget == null
              ? null
              : () => setState(() {
                    _replyTarget = null;
                    _replyParentCommentId = 0;
                  }),
          onPickImage: _pickImage,
          pendingMedia: _pendingMedia,
          uploadingImage: _uploadingImage,
          onRemoveMediaAt: _pendingMedia.isEmpty
              ? null
              : (index) {
                  if (index >= 0 && index < _pendingMedia.length) {
                    setState(() => _pendingMedia.removeAt(index));
                  }
                },
          onPublish: _publish,
        ),
      ]),
    );
  }
}

class _CommentsInputBar extends StatefulWidget {
  final TextEditingController controller;
  final List<LKEmojiGroup> emojiGroups;
  final bool isVolume;
  final String? hintText;
  final String? replyLabel;
  final VoidCallback? onCancelReply;
  final VoidCallback? onPickImage;
  final List<LKDynamicMedia> pendingMedia;
  final bool uploadingImage;
  final ValueChanged<int>? onRemoveMediaAt;
  final VoidCallback onPublish;
  final bool publishing;
  final ValueChanged<bool>? onInputActiveChanged;

  const _CommentsInputBar({
    super.key,
    required this.controller,
    required this.emojiGroups,
    required this.isVolume,
    this.hintText,
    this.replyLabel,
    this.onCancelReply,
    this.onPickImage,
    this.pendingMedia = const [],
    this.uploadingImage = false,
    this.onRemoveMediaAt,
    required this.onPublish,
    this.publishing = false,
    this.onInputActiveChanged,
  });

  @override
  State<_CommentsInputBar> createState() => _CommentsInputBarState();
}

class _CommentsInputBarState extends State<_CommentsInputBar> {
  static double _globalKeyboardHeight = 0;

  final _focus = FocusNode();
  bool _showEmoji = false;
  bool _keyboardTransitioning = false;
  double _transitionHeight = 0;
  double _lastViewInset = 0;
  bool _lastReportedActive = false;
  Timer? _transitionTimer;
  Timer? _keyboardHeightSaveTimer;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_syncInputActive);
    if (_globalKeyboardHeight == 0) {
      SharedPreferences.getInstance().then((p) {
        final saved = p.getDouble('last_keyboard_height');
        if (saved != null && saved > 150) {
          _globalKeyboardHeight = saved;
        }
      });
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_syncInputActive);
    _transitionTimer?.cancel();
    _keyboardHeightSaveTimer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  bool _computeInputActive(double inset) =>
      _showEmoji || _keyboardTransitioning || _focus.hasFocus || inset > 0;

  void _syncInputActive() {
    if (!mounted) return;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final active = _computeInputActive(inset);
    if (active != _lastReportedActive) {
      _lastReportedActive = active;
      widget.onInputActiveChanged?.call(active);
    }
  }

  double _emojiPanelHeight() {
    final media = MediaQuery.of(context);
    final isLandscape = media.size.width > media.size.height;
    final minH = isLandscape ? 160.0 : 260.0;
    final maxH = isLandscape ? 220.0 : 380.0;

    if (_globalKeyboardHeight > 150 && !isLandscape) {
      return _globalKeyboardHeight.clamp(minH, maxH).toDouble();
    }

    final inputHeight = media.textScaler.scale(64).clamp(96.0, 180.0) +
        (widget.pendingMedia.isEmpty && !widget.uploadingImage ? 0 : 70) +
        (widget.replyLabel == null ? 0 : 36);
    final available = (media.size.height -
            media.viewPadding.vertical -
            kToolbarHeight -
            inputHeight -
            32)
        .clamp(minH, maxH);
    final defaultH =
        (media.size.height * 0.40).clamp(minH, available).toDouble();
    return defaultH;
  }

  void focusInput() {
    if (_showEmoji) {
      _returnToKeyboard();
      return;
    }
    _transitionTimer?.cancel();
    _keyboardTransitioning = false;
    _focus.requestFocus();
    _syncInputActive();
  }

  void _dismissInput() {
    _transitionTimer?.cancel();
    _focus.unfocus();
    if (_showEmoji || _keyboardTransitioning) {
      setState(() {
        _showEmoji = false;
        _keyboardTransitioning = false;
      });
    }
    _syncInputActive();
  }

  void _returnToKeyboard() {
    _transitionTimer?.cancel();
    final currentH = _emojiPanelHeight();
    setState(() {
      _showEmoji = false;
      _keyboardTransitioning = true;
      _transitionHeight = currentH;
    });
    _focus.requestFocus();
    _syncInputActive();
    _transitionTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted && _keyboardTransitioning) {
        setState(() => _keyboardTransitioning = false);
        _syncInputActive();
      }
    });
  }

  void _toggleEmoji() {
    if (widget.emojiGroups.isEmpty) {
      showLkError(context, '表情加载中,请稍后再试');
      return;
    }
    if (_showEmoji) {
      _returnToKeyboard();
    } else {
      _transitionTimer?.cancel();
      _keyboardTransitioning = false;
      _focus.unfocus();
      setState(() {
        _showEmoji = true;
      });
      _syncInputActive();
    }
  }

  void _pickEmoji(String code) {
    final sel = widget.controller.selection;
    final text = widget.controller.text;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    widget.controller.text = text.replaceRange(start, end, code);
    widget.controller.selection =
        TextSelection.collapsed(offset: start + code.length);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    if (inset > 150 && inset > _globalKeyboardHeight) {
      _globalKeyboardHeight = inset;
      _keyboardHeightSaveTimer?.cancel();
      final savedHeight = inset;
      _keyboardHeightSaveTimer = Timer(const Duration(milliseconds: 300), () {
        SharedPreferences.getInstance().then((p) {
          p.setDouble('last_keyboard_height', savedHeight);
        });
      });
    }
    if (_keyboardTransitioning && inset >= _transitionHeight - 1.0) {
      _keyboardTransitioning = false;
      _transitionTimer?.cancel();
    }
    if (_lastViewInset > 0 &&
        inset == 0 &&
        !_showEmoji &&
        !_keyboardTransitioning &&
        _focus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_showEmoji &&
            !_keyboardTransitioning &&
            _focus.hasFocus &&
            MediaQuery.viewInsetsOf(context).bottom == 0) {
          _focus.unfocus();
        }
      });
    }
    _lastViewInset = inset;
    final active = _computeInputActive(inset);
    if (active != _lastReportedActive) {
      _lastReportedActive = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onInputActiveChanged?.call(active);
      });
    }

    final panelH = _emojiPanelHeight();
    final double bottomSpacing;
    if (_showEmoji) {
      bottomSpacing = panelH;
    } else if (_keyboardTransitioning) {
      bottomSpacing = math.max(_transitionHeight, inset);
    } else {
      bottomSpacing = inset;
    }
    final hasBottomCover = _showEmoji || bottomSpacing > 0;

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                8,
                8,
                8,
                hasBottomCover ? 8 : bottomBarSafePadding(context, base: 8),
              ),
              child: Column(children: [
              if (widget.replyLabel != null && widget.replyLabel!.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6, left: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.replyLabel!,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: '取消回复',
                          icon: const Icon(Icons.close, size: 17),
                          onPressed: widget.onCancelReply,
                        ),
                      ],
                    ),
                  ),
                ),
              if (widget.pendingMedia.isNotEmpty || widget.uploadingImage)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var i = 0; i < widget.pendingMedia.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Stack(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: CachedNetworkImage(
                                      fadeOutDuration:
                                          AppMotion.duration(context, 1000),
                                      fadeInDuration:
                                          AppMotion.duration(context, 500),
                                      imageUrl: widget.pendingMedia[i].url,
                                      width: 56,
                                      height: 56,
                                      memCacheWidth:
                                          imageCacheDimension(context, 56),
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  Positioned(
                                    right: -8,
                                    top: -8,
                                    child: IconButton(
                                      tooltip: '移除图片',
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.cancel, size: 18),
                                      onPressed: widget.onRemoveMediaAt == null
                                          ? null
                                          : () => widget.onRemoveMediaAt!(i),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (widget.uploadingImage)
                            Container(
                              width: 56,
                              height: 56,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color:
                                    theme.colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const SizedBox.square(
                                dimension: 20,
                                child: MotionProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              Row(children: [
                IconButton(
                  tooltip: _showEmoji ? '键盘' : '表情',
                  icon: Icon(_showEmoji
                      ? Icons.keyboard_alt_outlined
                      : Icons.emoji_emotions_outlined),
                  onPressed: _toggleEmoji,
                ),
                if (widget.onPickImage != null)
                  IconButton(
                    tooltip: '添加图片',
                    icon: const Icon(Icons.image_outlined),
                    onPressed: widget.onPickImage,
                  ),
                Expanded(
                  child: TextField(
                    controller: widget.controller,
                    focusNode: _focus,
                    onTap: () {
                      if (_showEmoji) {
                        _returnToKeyboard();
                      }
                    },
                    decoration: InputDecoration(
                      hintText: widget.hintText ??
                          (widget.isVolume ? '写下本卷评论…' : '写下你的书评…'),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      filled: true,
                      fillColor: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.6),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide(
                          color: theme.colorScheme.outlineVariant
                              .withValues(alpha: 0.5),
                          width: 1,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide(
                          color: theme.colorScheme.outlineVariant
                              .withValues(alpha: 0.5),
                          width: 1,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide(
                          color: theme.colorScheme.primary,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: widget.controller,
                  builder: (context, value, _) {
                    final canPublish =
                        !widget.publishing && value.text.trim().isNotEmpty;
                    return FilledButton(
                      onPressed: canPublish ? widget.onPublish : null,
                      child: Text(widget.publishing ? '处理中…' : '发布'),
                    );
                  },
                ),
              ]),
            ]),
          ),
          ),
          LkAnimatedEmojiDock(
            showEmoji: _showEmoji,
            panelHeight: panelH,
            keyboardInset: inset,
            keyboardTransitioning: _keyboardTransitioning,
            transitionHeight: _transitionHeight,
            groups: widget.emojiGroups,
            onPick: _pickEmoji,
            backgroundColor: theme.colorScheme.surfaceContainer,
          ),
        ],
      ),
    );
  }
}
