import 'package:flutter/material.dart';

class ListContinuation extends StatefulWidget {
  const ListContinuation(
      {super.key,
      required this.pageKey,
      required this.loading,
      required this.onLoadMore,
      this.error});
  final Object pageKey;
  final bool loading;
  final VoidCallback onLoadMore;
  final String? error;

  @override
  State<ListContinuation> createState() => _ListContinuationState();
}

class _ListContinuationState extends State<ListContinuation> {
  Object? _requestedPage;
  int _consecutiveAutoLoads = 0;

  bool _isResetPage(Object pageKey) =>
      pageKey == 0 || pageKey == 1 || pageKey == '';

  @override
  void didUpdateWidget(covariant ListContinuation oldWidget) {
    super.didUpdateWidget(oldWidget);
    final clearedError = oldWidget.error != null && widget.error == null;
    final pageReset =
        oldWidget.pageKey != widget.pageKey && _isResetPage(widget.pageKey);
    final refreshSettled = oldWidget.loading &&
        !widget.loading &&
        widget.error == null &&
        _isResetPage(widget.pageKey);
    if (clearedError || pageReset || refreshSettled) {
      _requestedPage = null;
      _consecutiveAutoLoads = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.loading &&
        widget.error == null &&
        _consecutiveAutoLoads < 3 &&
        _requestedPage != widget.pageKey) {
      _requestedPage = widget.pageKey;
      _consecutiveAutoLoads++;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.loading && widget.error == null) {
          widget.onLoadMore();
        }
      });
    }
    return Center(
        child: Padding(
      padding: const EdgeInsets.all(12),
      child: TextButton(
          onPressed: widget.loading
              ? null
              : () {
                  _consecutiveAutoLoads = 0;
                  widget.onLoadMore();
                },
          child: Text(widget.loading
              ? '正在加载…'
              : widget.error != null
                  ? '加载失败，点击重试'
                  : '继续加载')),
    ));
  }
}

class FilteredListContinuation extends StatefulWidget {
  const FilteredListContinuation({
    super.key,
    required this.message,
    required this.hasMore,
    required this.loading,
    required this.pageKey,
    required this.onLoadMore,
    this.error,
  });

  final String message;
  final bool hasMore;
  final bool loading;
  final Object pageKey;
  final VoidCallback onLoadMore;
  final String? error;

  @override
  State<FilteredListContinuation> createState() =>
      _FilteredListContinuationState();
}

class _FilteredListContinuationState extends State<FilteredListContinuation> {
  int _automaticRequests = 0;
  Object? _requestedPage;

  bool _isResetPage(Object pageKey) =>
      pageKey == 0 || pageKey == 1 || pageKey == '';

  @override
  void didUpdateWidget(covariant FilteredListContinuation oldWidget) {
    super.didUpdateWidget(oldWidget);
    final clearedError = oldWidget.error != null && widget.error == null;
    final pageReset =
        oldWidget.pageKey != widget.pageKey && _isResetPage(widget.pageKey);
    final refreshSettled = oldWidget.loading &&
        !widget.loading &&
        widget.error == null &&
        _isResetPage(widget.pageKey);
    if (clearedError || pageReset || refreshSettled) {
      _requestedPage = null;
      _automaticRequests = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hasMore &&
        !widget.loading &&
        widget.error == null &&
        _automaticRequests < 2 &&
        _requestedPage != widget.pageKey) {
      _requestedPage = widget.pageKey;
      _automaticRequests++;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.hasMore &&
            !widget.loading &&
            widget.error == null) {
          widget.onLoadMore();
        }
      });
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.message,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
          if (widget.hasMore) ...[
            const SizedBox(height: 12),
            TextButton(
              onPressed: widget.loading ? null : widget.onLoadMore,
              child: Text(widget.loading
                  ? '正在查找更多作品…'
                  : widget.error != null
                      ? '加载失败，点击重试'
                      : '继续加载'),
            ),
          ],
        ],
      ),
    );
  }
}
