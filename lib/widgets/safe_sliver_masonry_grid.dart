import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

class SliverSafeMasonryGridParentData extends SliverMultiBoxAdaptorParentData {
  int? crossAxisIndex;

  @override
  String toString() => 'crossAxisIndex=$crossAxisIndex; ${super.toString()}';
}

class _MasonryTileLayout {
  const _MasonryTileLayout({
    required this.column,
    required this.offset,
    required this.extent,
  });

  final int column;
  final double offset;
  final double extent;

  double get bottom => offset + extent;
}

class SliverSafeMasonryGrid extends SliverMultiBoxAdaptorWidget {
  const SliverSafeMasonryGrid({
    super.key,
    required this.crossAxisCount,
    required super.delegate,
    this.mainAxisSpacing = 0,
    this.crossAxisSpacing = 0,
    this.layoutVersion = 0,
  })  : assert(crossAxisCount >= 1),
        assert(mainAxisSpacing >= 0),
        assert(crossAxisSpacing >= 0),
        assert(layoutVersion >= 0);

  final int crossAxisCount;
  final double mainAxisSpacing;
  final double crossAxisSpacing;

  final int layoutVersion;

  @override
  RenderSliverSafeMasonryGrid createRenderObject(BuildContext context) {
    final element = context as SliverMultiBoxAdaptorElement;
    return RenderSliverSafeMasonryGrid(
      childManager: element,
      crossAxisCount: crossAxisCount,
      mainAxisSpacing: mainAxisSpacing,
      crossAxisSpacing: crossAxisSpacing,
      layoutVersion: layoutVersion,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSliverSafeMasonryGrid renderObject,
  ) {
    renderObject
      ..crossAxisCount = crossAxisCount
      ..mainAxisSpacing = mainAxisSpacing
      ..crossAxisSpacing = crossAxisSpacing
      ..layoutVersion = layoutVersion;
  }
}

class RenderSliverSafeMasonryGrid extends RenderSliverMultiBoxAdaptor {
  RenderSliverSafeMasonryGrid({
    required super.childManager,
    required int crossAxisCount,
    required double mainAxisSpacing,
    required double crossAxisSpacing,
    int layoutVersion = 0,
  })  : assert(crossAxisCount >= 1),
        assert(mainAxisSpacing >= 0),
        assert(crossAxisSpacing >= 0),
        assert(layoutVersion >= 0),
        _crossAxisCount = crossAxisCount,
        _mainAxisSpacing = mainAxisSpacing,
        _crossAxisSpacing = crossAxisSpacing,
        _layoutVersion = layoutVersion;

  int get crossAxisCount => _crossAxisCount;
  int _crossAxisCount;
  set crossAxisCount(int value) {
    assert(value >= 1);
    if (_crossAxisCount == value) return;
    _crossAxisCount = value;
    markNeedsLayout();
  }

  double get mainAxisSpacing => _mainAxisSpacing;
  double _mainAxisSpacing;
  set mainAxisSpacing(double value) {
    assert(value >= 0);
    if (_mainAxisSpacing == value) return;
    _mainAxisSpacing = value;
    markNeedsLayout();
  }

  double get crossAxisSpacing => _crossAxisSpacing;
  double _crossAxisSpacing;
  set crossAxisSpacing(double value) {
    assert(value >= 0);
    if (_crossAxisSpacing == value) return;
    _crossAxisSpacing = value;
    markNeedsLayout();
  }

  int get layoutVersion => _layoutVersion;
  int _layoutVersion;
  set layoutVersion(int value) {
    if (_layoutVersion == value) return;
    _layoutVersion = value;
    markNeedsLayout();
  }

  final List<double> _tileExtents = <double>[];
  final List<_MasonryTileLayout> _tileLayouts = <_MasonryTileLayout>[];

  int? _lastCrossAxisCount;
  double? _lastCrossAxisExtent;
  double? _lastMainAxisSpacing;
  double? _lastCrossAxisSpacing;
  int? _lastLayoutVersion;
  int _lastFirstVisibleChildIndex = 0;

  double _stride = 0;
  int Function(int) _getCrossAxisIndex = (int index) => index;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! SliverSafeMasonryGridParentData) {
      child.parentData = SliverSafeMasonryGridParentData();
    }
  }

  SliverSafeMasonryGridParentData _getParentData(RenderObject child) {
    return child.parentData as SliverSafeMasonryGridParentData;
  }

  @override
  double childCrossAxisPosition(RenderBox child) {
    final crossAxisIndex = _getParentData(child).crossAxisIndex ?? 0;
    return _getCrossAxisIndex(crossAxisIndex) * _stride;
  }

  int _shortestColumn(List<double> colNextOffsets) {
    var bestCol = 0;
    var bestValue = colNextOffsets[0];
    for (var i = 1; i < colNextOffsets.length; i++) {
      if (colNextOffsets[i] < bestValue - precisionErrorTolerance) {
        bestValue = colNextOffsets[i];
        bestCol = i;
      }
    }
    return bestCol;
  }

  void _recomputeLayouts(int columnCount) {
    _tileLayouts.clear();
    final colNextOffsets = List<double>.filled(columnCount, 0.0);
    for (final extent in _tileExtents) {
      final col = _shortestColumn(colNextOffsets);
      final offset = colNextOffsets[col];
      final layout = _MasonryTileLayout(
        column: col,
        offset: offset,
        extent: extent,
      );
      _tileLayouts.add(layout);
      colNextOffsets[col] = offset + extent + _mainAxisSpacing;
    }
  }

  void _applyLayout(RenderBox child, _MasonryTileLayout layout) {
    final parentData = _getParentData(child);
    parentData.layoutOffset = layout.offset;
    parentData.crossAxisIndex = layout.column;
  }

  double _maxBottomWithSpacingBefore(int exclusiveEndIndex) {
    if (exclusiveEndIndex <= 0 || _tileLayouts.isEmpty) return 0.0;
    final limit = math.min(exclusiveEndIndex, _tileLayouts.length);
    var maxVal = 0.0;
    for (var i = 0; i < limit; i++) {
      final end = _tileLayouts[i].bottom + _mainAxisSpacing;
      if (end > maxVal) maxVal = end;
    }
    return maxVal;
  }

  @override
  void performLayout() {
    childManager.didStartLayout();
    childManager.setDidUnderflow(false);

    final crossAxisCount = _crossAxisCount;
    _getCrossAxisIndex =
        axisDirectionIsReversed(constraints.crossAxisDirection)
            ? (int index) => crossAxisCount - index - 1
            : (int index) => index;

    _stride = (constraints.crossAxisExtent + _crossAxisSpacing) / crossAxisCount;
    final childCrossAxisExtent = math.max(0.0, _stride - _crossAxisSpacing);
    final childConstraints = constraints.asBoxConstraints(
      crossAxisExtent: childCrossAxisExtent,
    );

    final geometryChanged = _lastCrossAxisCount != null &&
        (_lastCrossAxisCount != crossAxisCount ||
            (_lastCrossAxisExtent! - constraints.crossAxisExtent).abs() >
                precisionErrorTolerance ||
            _lastMainAxisSpacing != _mainAxisSpacing ||
            _lastCrossAxisSpacing != _crossAxisSpacing);
    final versionChanged =
        _lastLayoutVersion != null && _lastLayoutVersion != _layoutVersion;

    if (geometryChanged) {
      final anchorIndex = versionChanged ? 0 : _lastFirstVisibleChildIndex;
      _tileExtents.clear();
      _tileLayouts.clear();
      if (childCount > 0) {
        collectGarbage(0, childCount);
      }
      _lastCrossAxisCount = crossAxisCount;
      _lastCrossAxisExtent = constraints.crossAxisExtent;
      _lastMainAxisSpacing = _mainAxisSpacing;
      _lastCrossAxisSpacing = _crossAxisSpacing;
      _lastLayoutVersion = _layoutVersion;

      if (anchorIndex > 0 &&
          constraints.scrollOffset > precisionErrorTolerance) {
        final colNextOffsets = List<double>.filled(crossAxisCount, 0.0);
        if (addInitialChild()) {
          var child = firstChild!;
          child.layout(childConstraints, parentUsesSize: true);
          var idx = 0;
          while (true) {
            final extent = paintExtentOf(child);
            _tileExtents.add(extent);
            final col = _shortestColumn(colNextOffsets);
            final offset = colNextOffsets[col];
            final layout = _MasonryTileLayout(
              column: col,
              offset: offset,
              extent: extent,
            );
            _tileLayouts.add(layout);
            _applyLayout(child, layout);
            colNextOffsets[col] = offset + extent + _mainAxisSpacing;

            if (idx >= anchorIndex) break;
            final next = insertAndLayoutChild(
              childConstraints,
              after: child,
              parentUsesSize: true,
            );
            if (next == null) break;
            child = next;
            idx += 1;
          }
        }

        if (_tileLayouts.isEmpty) {
          geometry = SliverGeometry.zero;
          childManager.didFinishLayout();
          return;
        }

        final clampedAnchor = math.min(anchorIndex, _tileLayouts.length - 1);
        final targetOffset = _tileLayouts[clampedAnchor].offset;
        final minKeepOffset =
            math.max(0.0, targetOffset + constraints.cacheOrigin);
        var leadingGarbage = 0;
        var c = firstChild;
        while (c != null && c != lastChild) {
          final cIdx = indexOf(c);
          if (_tileLayouts[cIdx].bottom + _mainAxisSpacing < minKeepOffset) {
            leadingGarbage += 1;
            c = childAfter(c);
          } else {
            break;
          }
        }
        if (leadingGarbage > 0) {
          collectGarbage(leadingGarbage, 0);
        }

        if ((targetOffset - constraints.scrollOffset).abs() >
            precisionErrorTolerance) {
          geometry = SliverGeometry(
            scrollOffsetCorrection: targetOffset - constraints.scrollOffset,
          );
          childManager.didFinishLayout();
          return;
        }
      }
    } else if (versionChanged) {
      _tileExtents.clear();
      _tileLayouts.clear();
      if (childCount > 0) {
        collectGarbage(0, childCount);
      }
      _lastLayoutVersion = _layoutVersion;
    } else if (_lastCrossAxisCount == null) {
      _lastCrossAxisCount = crossAxisCount;
      _lastCrossAxisExtent = constraints.crossAxisExtent;
      _lastMainAxisSpacing = _mainAxisSpacing;
      _lastCrossAxisSpacing = _crossAxisSpacing;
      _lastLayoutVersion = _layoutVersion;
    }

    final targetStartScrollOffset =
        constraints.scrollOffset + constraints.cacheOrigin;
    final targetEndScrollOffset =
        targetStartScrollOffset + constraints.remainingCacheExtent;

    if (firstChild != null &&
        (childScrollOffset(firstChild!) == null ||
            indexOf(firstChild!) >= _tileLayouts.length)) {
      _tileExtents.clear();
      _tileLayouts.clear();
      if (childCount > 0) {
        collectGarbage(0, childCount);
      }
    }

    if (firstChild == null) {
      if (_tileLayouts.isEmpty) {
        if (!addInitialChild()) {
          geometry = SliverGeometry.zero;
          childManager.didFinishLayout();
          return;
        }
      } else {
        var startIdx = _tileLayouts.length - 1;
        for (var i = 0; i < _tileLayouts.length; i++) {
          if (_tileLayouts[i].bottom + _mainAxisSpacing >=
              targetStartScrollOffset) {
            startIdx = i;
            break;
          }
        }
        if (!addInitialChild(
          index: startIdx,
          layoutOffset: _tileLayouts[startIdx].offset,
        )) {
          _tileExtents.clear();
          _tileLayouts.clear();
          if (!addInitialChild()) {
            geometry = SliverGeometry.zero;
            childManager.didFinishLayout();
            return;
          }
        }
      }
    }

    var layoutsDirty = false;

    while (indexOf(firstChild!) > 0) {
      final firstIdx = indexOf(firstChild!);
      final needEarlier = targetStartScrollOffset <= precisionErrorTolerance ||
          _maxBottomWithSpacingBefore(firstIdx) >= targetStartScrollOffset;
      if (!needEarlier) break;
      final leading = insertAndLayoutLeadingChild(
        childConstraints,
        parentUsesSize: true,
      );
      if (leading == null) break;
      final idx = indexOf(leading);
      final extent = paintExtentOf(leading);
      if (idx < _tileExtents.length) {
        if ((_tileExtents[idx] - extent).abs() > precisionErrorTolerance) {
          _tileExtents[idx] = extent;
          _recomputeLayouts(crossAxisCount);
          layoutsDirty = true;
        }
      } else {
        while (_tileExtents.length < idx) {
          _tileExtents.add(0.0);
        }
        _tileExtents.add(extent);
        _recomputeLayouts(crossAxisCount);
        layoutsDirty = true;
      }
    }

    final colBottoms = List<double>.filled(crossAxisCount, 0.0);
    final colNextOffsets = List<double>.filled(crossAxisCount, 0.0);
    void seedColumnStateUpTo(int exclusiveEnd) {
      colBottoms.fillRange(0, crossAxisCount, 0.0);
      colNextOffsets.fillRange(0, crossAxisCount, 0.0);
      for (var i = 0; i < exclusiveEnd && i < _tileLayouts.length; i++) {
        final l = _tileLayouts[i];
        colBottoms[l.column] = l.bottom;
        colNextOffsets[l.column] = l.bottom + _mainAxisSpacing;
      }
    }

    var child = firstChild!;
    var idx = indexOf(child);
    seedColumnStateUpTo(idx);
    var reachedEnd = false;
    late RenderBox lastNeededChild;

    while (true) {
      child.layout(childConstraints, parentUsesSize: true);
      final extent = paintExtentOf(child);
      if (idx < _tileExtents.length) {
        if ((_tileExtents[idx] - extent).abs() > precisionErrorTolerance) {
          _tileExtents[idx] = extent;
          _recomputeLayouts(crossAxisCount);
          seedColumnStateUpTo(idx);
          layoutsDirty = true;
        } else if (idx >= _tileLayouts.length) {
          _recomputeLayouts(crossAxisCount);
          seedColumnStateUpTo(idx);
          layoutsDirty = true;
        }
      } else {
        while (_tileExtents.length < idx) {
          _tileExtents.add(0.0);
        }
        final col = _shortestColumn(colNextOffsets);
        final offset = colNextOffsets[col];
        _tileExtents.add(extent);
        if (_tileLayouts.length != idx) {
          _recomputeLayouts(crossAxisCount);
          seedColumnStateUpTo(idx);
          layoutsDirty = true;
        } else {
          _tileLayouts.add(_MasonryTileLayout(
            column: col,
            offset: offset,
            extent: extent,
          ));
        }
      }

      final layout = _tileLayouts[idx];
      colBottoms[layout.column] = layout.bottom;
      colNextOffsets[layout.column] = layout.bottom + _mainAxisSpacing;
      _applyLayout(child, layout);
      lastNeededChild = child;

      if (colBottoms.every((b) => b >= targetEndScrollOffset)) {
        break;
      }

      final existingNext = childAfter(child);
      RenderBox? nextChild;
      if (existingNext != null && indexOf(existingNext) == idx + 1) {
        nextChild = existingNext;
      } else {
        nextChild = insertAndLayoutChild(
          childConstraints,
          after: child,
          parentUsesSize: true,
        );
      }
      if (nextChild == null) {
        reachedEnd = true;
        if (_tileExtents.length > idx + 1) {
          _tileExtents.removeRange(idx + 1, _tileExtents.length);
        }
        if (_tileLayouts.length > idx + 1) {
          _tileLayouts.removeRange(idx + 1, _tileLayouts.length);
        }
        break;
      }
      child = nextChild;
      idx += 1;
    }

    if (layoutsDirty) {
      RenderBox? walk = firstChild;
      while (walk != null) {
        final wIdx = indexOf(walk);
        if (wIdx < _tileLayouts.length) {
          _applyLayout(walk, _tileLayouts[wIdx]);
        }
        if (walk == lastNeededChild) break;
        walk = childAfter(walk);
      }
    }

    var trailingGarbage = 0;
    var tailWalk = childAfter(lastNeededChild);
    while (tailWalk != null) {
      trailingGarbage += 1;
      tailWalk = childAfter(tailWalk);
    }

    var leadingGarbage = 0;
    var leadWalk = firstChild;
    while (leadWalk != null && leadWalk != lastNeededChild) {
      final lIdx = indexOf(leadWalk);
      if (_tileLayouts[lIdx].bottom + _mainAxisSpacing <
          targetStartScrollOffset) {
        leadingGarbage += 1;
        leadWalk = childAfter(leadWalk);
      } else {
        break;
      }
    }

    if (leadingGarbage > 0 || trailingGarbage > 0) {
      collectGarbage(leadingGarbage, trailingGarbage);
    }
    assert(debugAssertChildListIsNonEmptyAndContiguous());

    var anchorCandidate = indexOf(firstChild!);
    RenderBox? scan = firstChild;
    while (scan != null) {
      final sIdx = indexOf(scan);
      if (_tileLayouts[sIdx].bottom >= constraints.scrollOffset) {
        anchorCandidate = sIdx;
        break;
      }
      scan = childAfter(scan);
    }
    _lastFirstVisibleChildIndex = anchorCandidate;

    final firstIdx = indexOf(firstChild!);
    final lastIdx = indexOf(lastChild!);
    var minKeptOffset = double.infinity;
    scan = firstChild;
    while (scan != null) {
      final sOffset = _tileLayouts[indexOf(scan)].offset;
      if (sOffset < minKeptOffset) minKeptOffset = sOffset;
      scan = childAfter(scan);
    }
    final leadingScrollOffset =
        firstIdx == 0 ? 0.0 : (minKeptOffset.isFinite ? minKeptOffset : 0.0);
    final endScrollOffset =
        math.max(leadingScrollOffset, colBottoms.reduce(math.max));

    final double estimatedMaxScrollOffset;
    if (reachedEnd) {
      estimatedMaxScrollOffset = endScrollOffset;
    } else {
      final rawEstimate = childManager.estimateMaxScrollOffset(
        constraints,
        firstIndex: firstIdx,
        lastIndex: lastIdx,
        leadingScrollOffset: leadingScrollOffset,
        trailingScrollOffset: endScrollOffset,
      );
      estimatedMaxScrollOffset = math.max(endScrollOffset, rawEstimate);
    }

    final paintExtent = calculatePaintOffset(
      constraints,
      from: leadingScrollOffset,
      to: endScrollOffset,
    );
    final cacheExtent = calculateCacheOffset(
      constraints,
      from: leadingScrollOffset,
      to: endScrollOffset,
    );
    final targetEndScrollOffsetForPaint =
        constraints.scrollOffset + constraints.remainingPaintExtent;

    geometry = SliverGeometry(
      scrollExtent: estimatedMaxScrollOffset,
      paintExtent: paintExtent,
      cacheExtent: cacheExtent,
      maxPaintExtent: estimatedMaxScrollOffset,
      hasVisualOverflow: endScrollOffset > targetEndScrollOffsetForPaint ||
          constraints.scrollOffset > 0.0,
    );

    if (reachedEnd || estimatedMaxScrollOffset == endScrollOffset) {
      childManager.setDidUnderflow(true);
    }
    childManager.didFinishLayout();
  }
}
