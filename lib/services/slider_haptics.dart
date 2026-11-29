import 'dart:async';

import 'package:flutter/services.dart';

class SliderHapticFeedback {
  int? _lastNotch;

  int _computeNotch(
    double value, {
    required double min,
    required double max,
    int? divisions,
    int continuousNotches = 25,
  }) {
    final span = max - min;
    if (span <= 0) return 0;
    final steps =
        (divisions != null && divisions > 0) ? divisions : continuousNotches;
    return (((value - min) / span).clamp(0.0, 1.0) * steps).round();
  }

  void sync(
    double value, {
    required double min,
    required double max,
    int? divisions,
    int continuousNotches = 25,
  }) {
    _lastNotch = _computeNotch(
      value,
      min: min,
      max: max,
      divisions: divisions,
      continuousNotches: continuousNotches,
    );
  }

  void onChanged(
    double value, {
    required double min,
    required double max,
    int? divisions,
    int continuousNotches = 25,
  }) {
    final notch = _computeNotch(
      value,
      min: min,
      max: max,
      divisions: divisions,
      continuousNotches: continuousNotches,
    );
    if (_lastNotch == notch) return;
    _lastNotch = notch;
    unawaited(HapticFeedback.selectionClick());
  }

  void reset() => _lastNotch = null;

  static void tick() {
    unawaited(HapticFeedback.selectionClick());
  }
}
