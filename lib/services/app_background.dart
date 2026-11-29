import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class AppBackground {
  static const MethodChannel _channel =
      MethodChannel('moe.yutro.yomiru/app_lifecycle');

  @visibleForTesting
  static Future<bool> Function()? overrideMoveToBackground;

  static Future<bool> moveToBackground() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    final override = overrideMoveToBackground;
    if (override != null) {
      return await override();
    }
    try {
      final moved = await _channel.invokeMethod<bool>('moveToBackground');
      return moved == true;
    } catch (_) {
      return false;
    }
  }
}
