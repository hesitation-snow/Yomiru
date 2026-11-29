import 'package:flutter/foundation.dart';

@immutable
class ReaderScrollLayoutIndex {
  ReaderScrollLayoutIndex({
    required List<double> itemExtents,
    required this.leadingPadding,
  })  : itemExtents = List<double>.unmodifiable(
          itemExtents.map((value) => value.clamp(1.0, 100000.0).toDouble()),
        ),
        _prefixOffsets = _buildPrefix(itemExtents);

  final List<double> itemExtents;
  final double leadingPadding;
  final List<double> _prefixOffsets;

  static List<double> _buildPrefix(List<double> extents) {
    final result = <double>[0];
    for (final rawExtent in extents) {
      final extent = rawExtent.clamp(1.0, 100000.0).toDouble();
      result.add(result.last + extent);
    }
    return List<double>.unmodifiable(result);
  }

  int get length => itemExtents.length;
  bool get isEmpty => itemExtents.isEmpty;
  double get contentExtent => _prefixOffsets.last;
  double get scrollContentEnd => leadingPadding + contentExtent;

  double itemStart(int rawIndex) {
    if (isEmpty) return leadingPadding;
    final index = rawIndex.clamp(0, length - 1);
    return leadingPadding + _prefixOffsets[index];
  }

  double scrollOffsetForItem(int rawIndex, {double localOffset = 0}) {
    if (isEmpty) return leadingPadding;
    final index = rawIndex.clamp(0, length - 1);
    final safeLocal = localOffset.clamp(0.0, itemExtents[index]).toDouble();
    return itemStart(index) + safeLocal;
  }

  double centeredScrollOffsetForRange({
    required int rawIndex,
    required double segmentTop,
    required double segmentBottom,
    required double viewportHeight,
  }) {
    if (isEmpty || viewportHeight <= 0) return leadingPadding;
    final index = rawIndex.clamp(0, length - 1);
    final extent = itemExtents[index];
    final safeTop = segmentTop.clamp(0.0, extent).toDouble();
    final safeBottom = segmentBottom.clamp(safeTop, extent).toDouble();
    final maxSpan = viewportHeight * 0.6;
    final effectiveBottom =
        (safeBottom - safeTop) > maxSpan ? safeTop + maxSpan : safeBottom;
    final centerY = itemStart(index) + (safeTop + effectiveBottom) * 0.5;
    return centerY - viewportHeight * 0.5;
  }

  ReaderScrollLocation locate(double scrollOffset) {
    if (isEmpty) return const ReaderScrollLocation(index: 0, localOffset: 0);
    final contentOffset =
        (scrollOffset - leadingPadding).clamp(0.0, contentExtent).toDouble();
    if (contentOffset >= contentExtent) {
      return ReaderScrollLocation(
        index: length - 1,
        localOffset: itemExtents.last,
      );
    }

    var low = 0;
    var high = length - 1;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_prefixOffsets[mid + 1] <= contentOffset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return ReaderScrollLocation(
      index: low,
      localOffset: contentOffset - _prefixOffsets[low],
    );
  }
}

@immutable
class ReaderScrollLocation {
  const ReaderScrollLocation({
    required this.index,
    required this.localOffset,
  });

  final int index;
  final double localOffset;
}
