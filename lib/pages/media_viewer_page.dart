import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;

import '../services/app_motion.dart';
import '../services/illustration_cache_manager.dart';
import '../services/illustration_identity.dart';
import '../widgets/common.dart';
import '../widgets/content_state_view.dart';

class MediaViewerPage extends StatefulWidget {
  final String url;
  final List<String>? urls;
  final BaseCacheManager? cacheManager;

  const MediaViewerPage({
    super.key,
    required this.url,
    this.urls,
    this.cacheManager,
  });

  @override
  State<MediaViewerPage> createState() => _MediaViewerPageState();
}

class _MediaViewerPageState extends State<MediaViewerPage>
    with SingleTickerProviderStateMixin {
  static const double _minScale = 1.0;
  static const double _maxScale = 6.0;
  static const double _elasticMinScale = 0.72;
  static const double _elasticMaxScale = 6.8;
  static const double _zoomedThreshold = 1.01;
  static const double _snapToOneThreshold = 1.03;
  static const double _doubleTapScale = 2.5;
  static const double _minPinchStartSpan = 24.0;

  bool _saving = false;
  late final List<String> _urls;
  late final PageController _pages;
  late final AnimationController _animController;
  VoidCallback? _animTick;
  final Map<int, TransformationController> _transforms = {};
  int _index = 0;
  bool _zoomed = false;
  bool _pinchSessionActive = false;
  bool _showChrome = true;
  double _dragOffsetY = 0;
  final Map<int, int> _retryCounts = <int, int>{};

  final Map<int, Offset> _activePointers = <int, Offset>{};
  bool _suppressNextTap = false;
  Offset _doubleTapPosition = Offset.zero;
  Matrix4 _pinchStartMatrix = Matrix4.identity();
  Offset _pinchStartFocal = Offset.zero;
  double _pinchStartSpan = _minPinchStartSpan;

  int? _panPointerId;
  Offset _panLastPos = Offset.zero;
  double _panTotalDistance = 0;
  bool _didPanZoomed = false;
  VelocityTracker? _panVelocityTracker;

  Matrix4? _trackpadStartMatrix;
  Offset _trackpadStartFocal = Offset.zero;

  @override
  void initState() {
    super.initState();
    _urls = List.unmodifiable(
        widget.urls?.isNotEmpty == true ? widget.urls! : [widget.url]);
    _index = _urls.indexOf(widget.url).clamp(0, _urls.length - 1);
    _pages = PageController(initialPage: _index);
    _animController = AnimationController.unbounded(vsync: this);
  }

  @override
  void dispose() {
    _stopAnimation();
    _animController.dispose();
    _pages.dispose();
    for (final controller in _transforms.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _stopAnimation() {
    final tick = _animTick;
    if (tick != null) {
      _animController.removeListener(tick);
      _animTick = null;
    }
    if (_animController.isAnimating) {
      _animController.stop();
    }
  }

  double _matrixScale(Matrix4 m) =>
      math.sqrt(m.storage[0] * m.storage[0] + m.storage[1] * m.storage[1]);

  double _applyElasticScale(double rawScale) {
    if (rawScale < _minScale) {
      return (_minScale - (_minScale - rawScale) * 0.35)
          .clamp(_elasticMinScale, _minScale);
    }
    if (rawScale > _maxScale) {
      return (_maxScale + (rawScale - _maxScale) * 0.25)
          .clamp(_maxScale, _elasticMaxScale);
    }
    return rawScale;
  }

  Matrix4 _buildClampedMatrix({
    required double scale,
    required double tx,
    required double ty,
    required Size viewport,
  }) {
    final double clampedTx;
    final double clampedTy;
    if (viewport.isEmpty) {
      clampedTx = tx;
      clampedTy = ty;
    } else if (scale >= _minScale) {
      clampedTx = tx.clamp(viewport.width * (1.0 - scale), 0.0);
      clampedTy = ty.clamp(viewport.height * (1.0 - scale), 0.0);
    } else {
      final centerTx = viewport.width * (1.0 - scale) / 2.0;
      final centerTy = viewport.height * (1.0 - scale) / 2.0;
      clampedTx = centerTx + (tx - centerTx) * 0.35;
      clampedTy = centerTy + (ty - centerTy) * 0.35;
    }
    return Matrix4.identity()
      ..translateByDouble(clampedTx, clampedTy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  ({Offset focal, double span}) _computePointerGeometry() {
    var sum = Offset.zero;
    for (final pos in _activePointers.values) {
      sum += pos;
    }
    final focal = sum / _activePointers.length.toDouble();
    var radiusSum = 0.0;
    for (final pos in _activePointers.values) {
      radiusSum += (pos - focal).distance;
    }
    final span = 2.0 * (radiusSum / _activePointers.length.toDouble());
    return (focal: focal, span: span);
  }

  void _snapshotPinch(TransformationController controller) {
    final geom = _computePointerGeometry();
    _pinchStartMatrix = controller.value.clone();
    _pinchStartFocal = geom.focal;
    _pinchStartSpan = math.max(geom.span, _minPinchStartSpan);
  }

  void _updateZoomedFlag(double scale) {
    final zoomed = scale > _zoomedThreshold;
    if (zoomed != _zoomed) {
      setState(() => _zoomed = zoomed);
    }
  }

  void _applyFocalScale({
    required TransformationController controller,
    required Matrix4 baseMatrix,
    required Offset baseFocal,
    required Offset targetFocal,
    required double rawScale,
    required Size viewport,
    bool clampStrict = false,
  }) {
    final baseScale = _matrixScale(baseMatrix);
    final baseTx = baseMatrix.storage[12];
    final baseTy = baseMatrix.storage[13];
    final scale = clampStrict
        ? rawScale.clamp(_minScale, _maxScale)
        : _applyElasticScale(rawScale);
    final sceneFocalX = (baseFocal.dx - baseTx) / baseScale;
    final sceneFocalY = (baseFocal.dy - baseTy) / baseScale;
    final tx = targetFocal.dx - sceneFocalX * scale;
    final ty = targetFocal.dy - sceneFocalY * scale;
    controller.value = _buildClampedMatrix(
      scale: scale,
      tx: tx,
      ty: ty,
      viewport: viewport,
    );
    _updateZoomedFlag(scale);
  }

  void _animateMatrixTo(
    TransformationController controller,
    Matrix4 target, {
    int milliseconds = 180,
  }) {
    _stopAnimation();
    final duration = AppMotion.duration(context, milliseconds);
    if (duration == Duration.zero) {
      controller.value = target;
      return;
    }
    final tween = Matrix4Tween(begin: controller.value.clone(), end: target);
    void tick() {
      final t = Curves.easeOutCubic.transform(
        _animController.value.clamp(0.0, 1.0),
      );
      controller.value = tween.lerp(t);
    }

    _animTick = tick;
    _animController.value = 0.0;
    _animController.addListener(tick);
    _animController.animateTo(1.0, duration: duration).whenComplete(() {
      if (_animTick == tick) {
        _animController.removeListener(tick);
        _animTick = null;
      }
    });
  }

  void _startPanFling(
    TransformationController controller,
    Offset velocity,
    Size viewport,
  ) {
    if (AppMotion.isDisabled(context) ||
        !velocity.isFinite ||
        velocity.distance < 120.0) {
      return;
    }
    _stopAnimation();
    final scale = _matrixScale(controller.value);
    final startTx = controller.value.storage[12];
    final startTy = controller.value.storage[13];
    final speed = velocity.distance.clamp(0.0, 3200.0);
    final dir = velocity / velocity.distance;
    final sim = FrictionSimulation(0.008, 0.0, speed);

    void tick() {
      final dist = _animController.value;
      final next = _buildClampedMatrix(
        scale: scale,
        tx: startTx + dir.dx * dist,
        ty: startTy + dir.dy * dist,
        viewport: viewport,
      );
      final prevTx = controller.value.storage[12];
      final prevTy = controller.value.storage[13];
      controller.value = next;
      if (dist > 1.0 &&
          (next.storage[12] - prevTx).abs() < 0.05 &&
          (next.storage[13] - prevTy).abs() < 0.05) {
        _stopAnimation();
      }
    }

    _animTick = tick;
    _animController.addListener(tick);
    _animController.animateWith(sim).whenComplete(() {
      if (_animTick == tick) {
        _animController.removeListener(tick);
        _animTick = null;
      }
    });
  }

  void _settleTransform(
    TransformationController controller,
    Size viewport, {
    Offset? flingVelocity,
  }) {
    final scale = _matrixScale(controller.value);
    if (scale <= _snapToOneThreshold) {
      if (_zoomed) {
        setState(() => _zoomed = false);
      }
      if (!controller.value.isIdentity()) {
        _animateMatrixTo(controller, Matrix4.identity());
      }
      return;
    }
    if (scale > _maxScale) {
      final baseTx = controller.value.storage[12];
      final baseTy = controller.value.storage[13];
      final pivot = viewport.isEmpty
          ? Offset.zero
          : Offset(viewport.width / 2.0, viewport.height / 2.0);
      final scenePivotX = (pivot.dx - baseTx) / scale;
      final scenePivotY = (pivot.dy - baseTy) / scale;
      final target = _buildClampedMatrix(
        scale: _maxScale,
        tx: pivot.dx - scenePivotX * _maxScale,
        ty: pivot.dy - scenePivotY * _maxScale,
        viewport: viewport,
      );
      _updateZoomedFlag(_maxScale);
      _animateMatrixTo(controller, target);
      return;
    }
    controller.value = _buildClampedMatrix(
      scale: scale,
      tx: controller.value.storage[12],
      ty: controller.value.storage[13],
      viewport: viewport,
    );
    if (flingVelocity != null) {
      _startPanFling(controller, flingVelocity, viewport);
    }
  }

  void _handlePointerDown(
    int pageIndex,
    PointerDownEvent event,
    TransformationController controller,
  ) {
    if (pageIndex != _index) return;
    _stopAnimation();
    if (_activePointers.isEmpty) {
      _suppressNextTap = false;
      _didPanZoomed = false;
      _panTotalDistance = 0;
    }
    _activePointers[event.pointer] = event.localPosition;
    if (_activePointers.length == 1) {
      _panPointerId = event.pointer;
      _panLastPos = event.localPosition;
      _panVelocityTracker = VelocityTracker.withKind(event.kind)
        ..addPosition(event.timeStamp, event.localPosition);
      return;
    }

    _suppressNextTap = true;
    _panPointerId = null;
    _panVelocityTracker = null;
    if (_pages.hasClients &&
        _pages.position.haveDimensions &&
        _pages.page != null &&
        (_pages.page! - _index).abs() > 0.0001) {
      _pages.jumpToPage(_index);
    }
    if (!_pinchSessionActive || _dragOffsetY != 0) {
      setState(() {
        _pinchSessionActive = true;
        _dragOffsetY = 0;
      });
    }
    _snapshotPinch(controller);
  }

  void _handlePointerMove(
    int pageIndex,
    PointerMoveEvent event,
    TransformationController controller,
    Size viewport,
  ) {
    if (pageIndex != _index || !_activePointers.containsKey(event.pointer)) {
      return;
    }
    _activePointers[event.pointer] = event.localPosition;
    if (_activePointers.length >= 2) {
      final geom = _computePointerGeometry();
      final baseScale = _matrixScale(_pinchStartMatrix);
      final rawScale = baseScale * (geom.span / _pinchStartSpan);
      _applyFocalScale(
        controller: controller,
        baseMatrix: _pinchStartMatrix,
        baseFocal: _pinchStartFocal,
        targetFocal: geom.focal,
        rawScale: rawScale,
        viewport: viewport,
      );
      return;
    }

    final currentScale = _matrixScale(controller.value);
    if (currentScale <= _zoomedThreshold || _panPointerId != event.pointer) {
      return;
    }
    final delta = event.localPosition - _panLastPos;
    _panLastPos = event.localPosition;
    _panTotalDistance += delta.distance;
    if (_panTotalDistance > 6.0) {
      _suppressNextTap = true;
      _didPanZoomed = true;
    }
    _panVelocityTracker?.addPosition(event.timeStamp, event.localPosition);
    controller.value = _buildClampedMatrix(
      scale: currentScale,
      tx: controller.value.storage[12] + delta.dx,
      ty: controller.value.storage[13] + delta.dy,
      viewport: viewport,
    );
  }

  void _handlePointerEnd(
    int pointer,
    PointerDeviceKind kind,
    Duration timeStamp,
    TransformationController controller,
    Size viewport, {
    required bool cancelled,
  }) {
    if (_activePointers.remove(pointer) == null) return;
    if (_activePointers.length >= 2) {
      _snapshotPinch(controller);
      return;
    }
    if (_activePointers.length == 1) {
      final remaining = _activePointers.entries.first;
      _panPointerId = remaining.key;
      _panLastPos = remaining.value;
      _panTotalDistance = 0;
      _didPanZoomed = false;
      _panVelocityTracker = VelocityTracker.withKind(kind)
        ..addPosition(timeStamp, remaining.value);
      return;
    }

    final flingVelocity = (!cancelled && _didPanZoomed && _panVelocityTracker != null)
        ? _panVelocityTracker!.getVelocity().pixelsPerSecond
        : null;
    _panPointerId = null;
    _panVelocityTracker = null;
    _didPanZoomed = false;
    if (_pinchSessionActive) {
      setState(() => _pinchSessionActive = false);
    }
    _settleTransform(controller, viewport, flingVelocity: flingVelocity);
  }

  void _handlePointerSignal(
    int pageIndex,
    PointerSignalEvent event,
    TransformationController controller,
    Size viewport,
  ) {
    if (pageIndex != _index ||
        event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0) {
      return;
    }
    _stopAnimation();
    final baseScale = _matrixScale(controller.value);
    final factor = math.exp(-event.scrollDelta.dy / 220.0);
    final rawScale = (baseScale * factor).clamp(_minScale, _maxScale);
    if (rawScale <= _snapToOneThreshold && factor < 1.0) {
      controller.value = Matrix4.identity();
      _updateZoomedFlag(_minScale);
      return;
    }
    _applyFocalScale(
      controller: controller,
      baseMatrix: controller.value,
      baseFocal: event.localPosition,
      targetFocal: event.localPosition,
      rawScale: rawScale,
      viewport: viewport,
      clampStrict: true,
    );
  }

  Widget _image(int index) {
    final url = _urls[index];
    final retry = _retryCounts[index] ?? 0;
    final controller =
        _transforms.putIfAbsent(index, TransformationController.new);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) => _handlePointerDown(index, event, controller),
          onPointerMove: (event) =>
              _handlePointerMove(index, event, controller, viewport),
          onPointerUp: (event) => _handlePointerEnd(
            event.pointer,
            event.kind,
            event.timeStamp,
            controller,
            viewport,
            cancelled: false,
          ),
          onPointerCancel: (event) => _handlePointerEnd(
            event.pointer,
            event.kind,
            event.timeStamp,
            controller,
            viewport,
            cancelled: true,
          ),
          onPointerSignal: (event) =>
              _handlePointerSignal(index, event, controller, viewport),
          onPointerPanZoomStart: (event) {
            if (index != _index) return;
            _stopAnimation();
            _trackpadStartMatrix = controller.value.clone();
            _trackpadStartFocal = event.localPosition;
            if (!_pinchSessionActive) {
              setState(() => _pinchSessionActive = true);
            }
          },
          onPointerPanZoomUpdate: (event) {
            if (index != _index || _trackpadStartMatrix == null) return;
            final start = _trackpadStartMatrix!;
            _applyFocalScale(
              controller: controller,
              baseMatrix: start,
              baseFocal: _trackpadStartFocal,
              targetFocal: event.localPosition + event.localPan,
              rawScale: _matrixScale(start) * event.scale,
              viewport: viewport,
            );
          },
          onPointerPanZoomEnd: (_) {
            _trackpadStartMatrix = null;
            if (_pinchSessionActive) {
              setState(() => _pinchSessionActive = false);
            }
            _settleTransform(controller, viewport);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              if (_suppressNextTap) return;
              setState(() => _showChrome = !_showChrome);
            },
            onDoubleTapDown: (details) =>
                _doubleTapPosition = details.localPosition,
            onDoubleTap: () {
              _stopAnimation();
              _suppressNextTap = false;
              final zoomed =
                  _matrixScale(controller.value) > _zoomedThreshold;
              controller.value = zoomed
                  ? Matrix4.identity()
                  : _buildClampedMatrix(
                      scale: _doubleTapScale,
                      tx: -_doubleTapPosition.dx * (_doubleTapScale - 1.0),
                      ty: -_doubleTapPosition.dy * (_doubleTapScale - 1.0),
                      viewport: viewport,
                    );
              setState(() => _zoomed = !zoomed);
            },
            child: InteractiveViewer(
              transformationController: controller,
              minScale: _minScale,
              maxScale: _maxScale,
              panEnabled: false,
              scaleEnabled: false,
              child: Center(
                  child: CachedNetworkImage(
                key: ValueKey('$url:$retry'),
                fadeOutDuration: AppMotion.duration(context, 150),
                fadeInDuration: AppMotion.duration(context, 150),
                cacheManager: widget.cacheManager,
                cacheKey: widget.cacheManager is IllustrationCacheManager
                    ? illustrationCacheKey(url)
                    : null,
                imageUrl: url,
                fit: BoxFit.contain,
                progressIndicatorBuilder: (_, __, ___) => const ContentStateView(
                    message: '正在加载图片…', loading: true, color: Colors.white70),
                errorWidget: (_, __, ___) => ContentStateView(
                    message: '图片加载失败',
                    color: Colors.white70,
                    icon: Icons.broken_image_outlined,
                    onRetry: () async {
                      await CachedNetworkImage.evictFromCache(url,
                          cacheManager: widget.cacheManager,
                          cacheKey: widget.cacheManager is IllustrationCacheManager
                              ? illustrationCacheKey(url)
                              : null);
                      if (mounted) {
                        setState(() => _retryCounts[index] = retry + 1);
                      }
                    }),
              )),
            ),
          ),
        );
      },
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final url = _urls[_index];
    try {
      List<int>? bytes;
      if (widget.cacheManager is IllustrationCacheManager) {
        final file = await widget.cacheManager!.getSingleFile(url);
        bytes = await file.readAsBytes();
      } else {
        final manager = widget.cacheManager ?? DefaultCacheManager();
        final fileInfo = await manager.getFileFromCache(url);
        if (fileInfo != null && fileInfo.file.existsSync()) {
          bytes = await fileInfo.file.readAsBytes();
        }
      }
      if (bytes == null) {
        final response = await http.get(Uri.parse(url), headers: const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 LKFlutter',
        }).timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          throw Exception('下载失败 HTTP ${response.statusCode}');
        }
        bytes = response.bodyBytes;
      }
      await Gal.putImageBytes(
        Uint8List.fromList(bytes),
        name: 'yomiru_${DateTime.now().millisecondsSinceEpoch}',
        album: 'Yomiru',
      );
      if (!mounted) return;
      showFloatingPrompt(context, '已保存到相册');
    } catch (e) {
      if (mounted) {
        showFloatingPrompt(context, '保存失败: $e');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final fadeDuration = AppMotion.duration(context, 180);
    final dragProgress = (_dragOffsetY.abs() / 260).clamp(0.0, 1.0);
    final bgAlpha = (1.0 - dragProgress * 0.55).clamp(0.25, 1.0);
    final interactionLocked = _zoomed || _pinchSessionActive;
    return Scaffold(
      backgroundColor: Colors.black.withValues(alpha: bgAlpha),
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragUpdate: interactionLocked
                  ? null
                  : (details) {
                      if (_pinchSessionActive || _activePointers.length >= 2) {
                        return;
                      }
                      setState(() => _dragOffsetY += details.delta.dy);
                    },
              onVerticalDragEnd: interactionLocked
                  ? null
                  : (details) {
                      if (_pinchSessionActive || _activePointers.length >= 2) {
                        if (_dragOffsetY != 0) {
                          setState(() => _dragOffsetY = 0);
                        }
                        return;
                      }
                      final velocity = details.velocity.pixelsPerSecond.dy;
                      if (_dragOffsetY.abs() > 110 || velocity.abs() > 700) {
                        Navigator.pop(context);
                      } else {
                        setState(() => _dragOffsetY = 0);
                      }
                    },
              onVerticalDragCancel: () {
                if (_dragOffsetY != 0) setState(() => _dragOffsetY = 0);
              },
              child: Transform.translate(
                offset: Offset(0, _dragOffsetY),
                child: PageView.builder(
                    controller: _pages,
                    itemCount: _urls.length,
                    physics: interactionLocked
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    onPageChanged: (index) {
                      _stopAnimation();
                      _activePointers.clear();
                      _panPointerId = null;
                      _panVelocityTracker = null;
                      _didPanZoomed = false;
                      _suppressNextTap = false;
                      _trackpadStartMatrix = null;
                      setState(() {
                        for (final controller in _transforms.values) {
                          controller.value = Matrix4.identity();
                        }
                        _index = index;
                        _zoomed = false;
                        _pinchSessionActive = false;
                        _dragOffsetY = 0;
                      });
                    },
                    itemBuilder: (_, index) => _image(index)),
              ),
            ),
          ),
          if (_urls.length > 1)
            Positioned(
              top: top + 18,
              left: 70,
              right: 70,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _showChrome ? 1 : 0,
                  duration: fadeDuration,
                  child: Text(
                    '${_index + 1} / ${_urls.length}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ),
          Positioned(
            top: top + 4,
            left: 8,
            child: IgnorePointer(
              ignoring: !_showChrome,
              child: AnimatedOpacity(
                opacity: _showChrome ? 1 : 0,
                duration: fadeDuration,
                child: IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
            ),
          ),
          Positioned(
            top: top + 4,
            right: 8,
            child: IgnorePointer(
              ignoring: !_showChrome,
              child: AnimatedOpacity(
                opacity: _showChrome ? 1 : 0,
                duration: fadeDuration,
                child: IconButton(
                  tooltip: _saving ? '保存中' : '保存到相册',
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: MotionProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.download_rounded, color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
