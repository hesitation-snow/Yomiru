import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../api/store.dart';
import 'background_work_queue.dart';

class YomiruAvatarCache {
  static final CacheManager manager = CacheManager(
    Config(
      'yomiru_avatar_cache',
      stalePeriod: const Duration(hours: 12),
      maxNrOfCacheObjects: 500,
    ),
  );

  static ImageProvider provider(String url) =>
      ResizeImage(CachedNetworkImageProvider(url, cacheManager: manager),
          width: 128, height: 128, policy: ResizeImagePolicy.fit);

  static ImageProvider? providerOrNull(String url) {
    if (LKStore.dataSaverMode.value || url.trim().isEmpty) return null;
    return provider(url);
  }

  static void precache(BuildContext context, Iterable<String> urls) {
    if (LKStore.dataSaverMode.value) return;
    final unique = urls
        .map((url) => url.trim())
        .where((url) => url.isNotEmpty)
        .toSet()
        .take(16);
    SmallImagePreloads.precache(context, unique, provider, 'avatar');
  }
}

class YomiruMedalCache {
  static final CacheManager manager = CacheManager(
    Config(
      'yomiru_medal_cache',
      stalePeriod: const Duration(days: 7),
      maxNrOfCacheObjects: 1000,
    ),
  );

  static ImageProvider provider(String url) =>
      ResizeImage(CachedNetworkImageProvider(url, cacheManager: manager),
          width: 128, height: 128, policy: ResizeImagePolicy.fit);

  static ImageProvider? providerOrNull(String url) {
    if (LKStore.dataSaverMode.value || url.trim().isEmpty) return null;
    return provider(url);
  }

  static void precache(BuildContext context, Iterable<String> urls) {
    if (LKStore.dataSaverMode.value) return;
    final unique = urls
        .map((url) => url.trim())
        .where((url) => url.isNotEmpty)
        .toSet()
        .take(60);
    SmallImagePreloads.precache(context, unique, provider, 'medal');
  }
}

class SmallImagePreloads {
  static final _queue = BackgroundWorkQueue(concurrency: 3);
  static final _pending = <String>{};
  static int _generation = 0;
  static bool _paused = false;

  static void precache(BuildContext context, Iterable<String> urls,
      ImageProvider Function(String) provider, String kind) {
    if (_paused || !context.mounted || LKStore.dataSaverMode.value) return;
    final generation = _generation;
    bool current() =>
        !_paused &&
        generation == _generation &&
        context.mounted &&
        !LKStore.dataSaverMode.value;
    for (final url in urls) {
      final key = '$kind|$url';
      if (!_pending.add(key)) continue;
      unawaited(_queue
          .run<void>(() async {
            await precacheImage(provider(url), context, onError: (_, __) {});
          }, isCurrent: current)
          .catchError((_) {})
          .whenComplete(() {
            _pending.remove(key);
          }));
    }
  }

  static Future<void> clear() async {
    _paused = true;
    _generation++;
    try {
      await _queue.whenIdle.timeout(const Duration(seconds: 20));
      await Future.wait([
        YomiruAvatarCache.manager.emptyCache(),
        YomiruMedalCache.manager.emptyCache(),
      ]);
    } finally {
      _paused = false;
    }
  }
}
