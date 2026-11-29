import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lk_client.dart';
import 'home_channels.dart';
import 'medal_catalog.dart';
import 'models.dart';
import 'reader_cache.dart';
import 'reading_session.dart';
import '../reader/reader_speech_session.dart';
import '../reader/reading_position.dart';
import '../reader/reader_typography.dart';
import '../reader/indicator_position.dart';

enum CoverBlurMode {
  all,
  brave,
  none,
}

enum DynamicFeedMode {
  anonymousFollow('匿名关注', '使用官网未登录状态的关注列表'),
  legacyMixed('旧版动态', '使用旧版动态列表，按当前登录状态加载');

  const DynamicFeedMode(this.label, this.description);
  final String label;
  final String description;
}

@immutable
class GlassConfiguration {
  const GlassConfiguration._(
    this.blur,
    this.tint,
    this.refraction,
    this.highlight,
    this.barWidth,
    this.barHeight,
    this.floatingHeight,
    this.keepVisibleOnScroll,
  );

  static const defaults = GlassConfiguration._(
    3,
    .7,
    .25,
    .74,
    252,
    60,
    18,
    false,
  );

  static const tabletDefaults = GlassConfiguration._(
    3,
    .7,
    .25,
    .74,
    360,
    60,
    18,
    false,
  );

  static GlassConfiguration defaultsFor(Size size) {
    final base = size.shortestSide >= 600 ? tabletDefaults : defaults;
    final preferredWidth =
        size.shortestSide >= 600 ? 360.0 : math.min(size.width * .78, 320.0);
    return base.copyWith(
      barWidth: math.min(preferredWidth, math.max(0.0, size.width - 32)),
      barHeight: 60,
    );
  }

  final double blur, tint, refraction, highlight;
  final double barWidth, barHeight, floatingHeight;
  final bool keepVisibleOnScroll;

  static double _v(Object? v, double d, double max) =>
      v is num && v.isFinite ? v.toDouble().clamp(0.0, max) : d;

  factory GlassConfiguration({
    Object? blur = 3,
    Object? tint = .7,
    Object? refraction = .25,
    Object? highlight = .74,
    Object? barWidth = 252,
    Object? barHeight = 60,
    Object? floatingHeight = 18,
    Object? keepVisibleOnScroll = false,
  }) =>
      GlassConfiguration._(
        _v(blur, defaults.blur, 40),
        _v(tint, defaults.tint, 1),
        _v(refraction, defaults.refraction, .25),
        _v(highlight, defaults.highlight, 1),
        _v(barWidth, defaults.barWidth, 360),
        _v(barHeight, defaults.barHeight, 72).clamp(40.0, 72.0).toDouble(),
        _v(floatingHeight, defaults.floatingHeight, 48),
        keepVisibleOnScroll is bool ? keepVisibleOnScroll : false,
      );

  GlassConfiguration copyWith({
    double? blur,
    double? tint,
    double? refraction,
    double? highlight,
    double? barWidth,
    double? barHeight,
    double? floatingHeight,
    bool? keepVisibleOnScroll,
  }) =>
      GlassConfiguration(
        blur: blur ?? this.blur,
        tint: tint ?? this.tint,
        refraction: refraction ?? this.refraction,
        highlight: highlight ?? this.highlight,
        barWidth: barWidth ?? this.barWidth,
        barHeight: barHeight ?? this.barHeight,
        floatingHeight: floatingHeight ?? this.floatingHeight,
        keepVisibleOnScroll: keepVisibleOnScroll ?? this.keepVisibleOnScroll,
      );
}

class LKStore {
  static int contentCacheEpoch = 0;

  static final ValueNotifier<ThemeMode> themeMode =
      ValueNotifier(ThemeMode.system);

  static final ValueNotifier<bool> pureBlackDark = ValueNotifier(false);

  static final ValueNotifier<int?> themeSeedColor = ValueNotifier(null);

  static final ValueNotifier<bool> liquidGlassBottomBarEnabled =
      ValueNotifier(true);

  static final ValueNotifier<bool> dailyTreasureEnabled = ValueNotifier(false);

  static Future<void> setDailyTreasureEnabled(bool enabled) async {
    dailyTreasureEnabled.value = enabled;
    final p = await SharedPreferences.getInstance();
    await p.setBool('laboratory_daily_treasure_enabled', enabled);
  }

  static final ValueNotifier<bool> allMedalsEnabled =
      ValueNotifier(allMedalsBuild);

  static Future<void> setAllMedalsEnabled(bool enabled) async {
    allMedalsEnabled.value = enabled;
    final p = await SharedPreferences.getInstance();
    await p.setBool('laboratory_all_medals_enabled', enabled);
  }

  static final glassConfiguration = ValueNotifier(GlassConfiguration.defaults);
  static const _glassKeys = <String>{
    'glass_blur',
    'glass_tint',
    'glass_refraction',
    'glass_highlight',
    'glass_bar_width',
    'glass_bar_height',
    'glass_floating_height',
    'glass_keep_visible_on_scroll',
  };
  static Set<String> _savedGlassKeys = Set.of(_glassKeys);

  static GlassConfiguration glassConfigurationFor(Size size) {
    final c = glassConfiguration.value;
    final d = GlassConfiguration.defaultsFor(size);
    return GlassConfiguration(
      blur: _savedGlassKeys.contains('glass_blur') ? c.blur : d.blur,
      tint: _savedGlassKeys.contains('glass_tint') ? c.tint : d.tint,
      refraction: _savedGlassKeys.contains('glass_refraction')
          ? c.refraction
          : d.refraction,
      highlight: _savedGlassKeys.contains('glass_highlight')
          ? c.highlight
          : d.highlight,
      barWidth:
          _savedGlassKeys.contains('glass_bar_width') ? c.barWidth : d.barWidth,
      barHeight: _savedGlassKeys.contains('glass_bar_height')
          ? c.barHeight
          : d.barHeight,
      floatingHeight: _savedGlassKeys.contains('glass_floating_height')
          ? c.floatingHeight
          : d.floatingHeight,
      keepVisibleOnScroll:
          _savedGlassKeys.contains('glass_keep_visible_on_scroll')
              ? c.keepVisibleOnScroll
              : d.keepVisibleOnScroll,
    );
  }

  static Future<void> ensureGlassDimensions(Size size) {
    if (!size.width.isFinite ||
        !size.height.isFinite ||
        size.width <= 0 ||
        size.height <= 0) {
      return _glassSaveQueue;
    }
    final missingWidth = !_savedGlassKeys.contains('glass_bar_width');
    final missingHeight = !_savedGlassKeys.contains('glass_bar_height');
    if (!missingWidth && !missingHeight) return _glassSaveQueue;
    final defaults = GlassConfiguration.defaultsFor(size);
    final current = glassConfiguration.value;
    final next = current.copyWith(
      barWidth: missingWidth ? defaults.barWidth : current.barWidth,
      barHeight: missingHeight ? defaults.barHeight : current.barHeight,
    );
    if (missingWidth) _savedGlassKeys.add('glass_bar_width');
    if (missingHeight) _savedGlassKeys.add('glass_bar_height');
    final write = _glassSaveQueue = _glassSaveQueue.then((_) async {
      final p = await SharedPreferences.getInstance();
      if (missingWidth) await p.setDouble('glass_bar_width', next.barWidth);
      if (missingHeight) await p.setDouble('glass_bar_height', next.barHeight);
    }).catchError((Object error) {
      debugPrint('Glass dimensions save failed: $error');
    });
    glassConfiguration.value = next;
    return write;
  }

  static Timer? _glassSaveTimer;
  static bool _glassDirty = false;
  static void updateGlassConfiguration(GlassConfiguration value) {
    _glassDirty = true;
    _savedGlassKeys = Set.of(_glassKeys);
    glassConfiguration.value = value;
    _glassSaveTimer?.cancel();
    _glassSaveTimer = Timer(const Duration(milliseconds: 300), () {
      unawaited(flushGlassConfiguration());
    });
  }

  static Future<void> _glassSaveQueue = Future<void>.value();
  static Future<void> flushGlassConfiguration() {
    _glassSaveTimer?.cancel();
    _glassSaveTimer = null;
    if (!_glassDirty) return _glassSaveQueue;
    _glassDirty = false;
    final c = glassConfiguration.value;
    return _glassSaveQueue = _glassSaveQueue.then((_) async {
      final p = await SharedPreferences.getInstance();
      await p.setDouble('glass_blur', c.blur);
      await p.setDouble('glass_tint', c.tint);
      await p.setDouble('glass_refraction', c.refraction);
      await p.setDouble('glass_highlight', c.highlight);
      await p.setDouble('glass_bar_width', c.barWidth);
      await p.setDouble('glass_bar_height', c.barHeight);
      await p.setDouble('glass_floating_height', c.floatingHeight);
      await p.setBool('glass_keep_visible_on_scroll', c.keepVisibleOnScroll);
    }).catchError((Object error) {
      debugPrint('Glass preferences save failed: $error');
    });
  }

  static void loadGlassConfiguration(SharedPreferences p) {
    _glassSaveTimer?.cancel();
    _glassSaveTimer = null;
    _glassDirty = false;
    _savedGlassKeys = _glassKeys.where(p.containsKey).toSet();
    glassConfiguration.value = GlassConfiguration(
      blur: p.get('glass_blur') ?? GlassConfiguration.defaults.blur,
      tint: p.get('glass_tint') ?? GlassConfiguration.defaults.tint,
      refraction:
          p.get('glass_refraction') ?? GlassConfiguration.defaults.refraction,
      highlight:
          p.get('glass_highlight') ?? GlassConfiguration.defaults.highlight,
      barWidth:
          p.get('glass_bar_width') ?? GlassConfiguration.defaults.barWidth,
      barHeight:
          p.get('glass_bar_height') ?? GlassConfiguration.defaults.barHeight,
      floatingHeight: p.get('glass_floating_height') ??
          GlassConfiguration.defaults.floatingHeight,
      keepVisibleOnScroll: p.get('glass_keep_visible_on_scroll') ?? false,
    );
  }

  static final ValueNotifier<bool> dataSaverMode = ValueNotifier(false);
  static final ValueNotifier<bool> animationsEnabled = ValueNotifier(true);
  static final ValueNotifier<bool> landscapeEnabled = ValueNotifier(false);
  static final ValueNotifier<DynamicFeedMode> dynamicFeedMode =
      ValueNotifier(DynamicFeedMode.anonymousFollow);

  static DynamicFeedMode parseDynamicFeedMode(String? value) =>
      value == DynamicFeedMode.legacyMixed.name
          ? DynamicFeedMode.legacyMixed
          : DynamicFeedMode.anonymousFollow;

  static Future<void> setDynamicFeedMode(DynamicFeedMode mode) async {
    final p = await SharedPreferences.getInstance();
    if (!await p.setString('dynamic_feed_mode', mode.name)) {
      throw StateError('无法保存动态数据源设置，请重试');
    }
    dynamicFeedMode.value = mode;
  }

  static final ValueNotifier<CoverBlurMode> coverBlurMode =
      ValueNotifier(CoverBlurMode.brave);

  static final ValueNotifier<bool> nsfwBlurCover = ValueNotifier(true);

  static final ValueNotifier<bool> hideBraveBooks = ValueNotifier(true);

  static final ValueNotifier<int> gridColumnCount = ValueNotifier(0);

  static final ValueNotifier<List<String>> homeChannelOrder =
      ValueNotifier(defaultHomeChannelOrder);

  static final ValueNotifier<bool> epubDownloadEnabled = ValueNotifier(false);

  static final ValueNotifier<bool> enhancedContentStyleEnabled =
      ValueNotifier(true);

  static final ValueNotifier<bool> autoCheckUpdateEnabled = ValueNotifier(true);

  static final ValueNotifier<bool> feedListMode = ValueNotifier(false);

  static final Set<int> _braveBookIds = {14162};

  static final ValueNotifier<int> braveBookRevision = ValueNotifier(0);
  static Future<void> _braveBookWrites = Future<void>.value();
  static int _braveBookWriteEpoch = 0;
  static const _verifiedNoBraveKey = 'verified_no_brave_fingerprints_v1';
  static const _maxVerifiedNoBraveEntries = 512;
  static final Map<int, String> _verifiedNoBraveFingerprints = {};
  static Future<void> _verifiedNoBraveWrites = Future<void>.value();
  static int _verifiedNoBraveWriteEpoch = 0;
  static Timer? _verifiedNoBraveWriteTimer;

  static bool isBraveBook(int bookId) => _braveBookIds.contains(bookId);

  static bool isVerifiedNoBrave(int bookId, String fingerprint) {
    if (bookId <= 0 || fingerprint.isEmpty) return false;
    final stored = _verifiedNoBraveFingerprints[bookId];
    return stored != null && stored == fingerprint;
  }

  static void _scheduleVerifiedNoBravePersist() {
    _verifiedNoBraveWriteTimer?.cancel();
    final epoch = _verifiedNoBraveWriteEpoch;
    _verifiedNoBraveWriteTimer = Timer(const Duration(milliseconds: 600), () {
      _flushVerifiedNoBraveNow(epoch);
    });
  }

  static Future<void> _flushVerifiedNoBraveNow(int epoch) {
    if (epoch != _verifiedNoBraveWriteEpoch) return _verifiedNoBraveWrites;
    final snapshot = {
      for (final e in _verifiedNoBraveFingerprints.entries)
        e.key.toString(): e.value,
    };
    final write = _verifiedNoBraveWrites.then((_) async {
      if (epoch != _verifiedNoBraveWriteEpoch) return;
      final preferences = await SharedPreferences.getInstance();
      if (epoch != _verifiedNoBraveWriteEpoch) return;
      await preferences.setString(_verifiedNoBraveKey, jsonEncode(snapshot));
    });
    _verifiedNoBraveWrites = write.catchError((Object _) {});
    return _verifiedNoBraveWrites;
  }

  @visibleForTesting
  static Future<void> flushVerifiedNoBraveWrites() async {
    _verifiedNoBraveWriteTimer?.cancel();
    _verifiedNoBraveWriteTimer = null;
    await _flushVerifiedNoBraveNow(_verifiedNoBraveWriteEpoch);
  }

  static Future<void> markBookVerifiedNoBrave(
      int bookId, String fingerprint) async {
    if (bookId <= 0 || fingerprint.isEmpty || _braveBookIds.contains(bookId)) {
      return;
    }
    if (_verifiedNoBraveFingerprints[bookId] == fingerprint) return;
    _verifiedNoBraveFingerprints.remove(bookId);
    _verifiedNoBraveFingerprints[bookId] = fingerprint;
    while (_verifiedNoBraveFingerprints.length > _maxVerifiedNoBraveEntries) {
      _verifiedNoBraveFingerprints
          .remove(_verifiedNoBraveFingerprints.keys.first);
    }
    _scheduleVerifiedNoBravePersist();
  }

  static Future<void> markBookBrave(int bookId) => markBooksBrave([bookId]);

  static Future<void> markBooksBrave(Iterable<int> bookIds) async {
    var changed = false;
    var removedVerified = false;
    for (final id in bookIds) {
      if (id > 0 && _braveBookIds.add(id)) changed = true;
      if (id > 0 && _verifiedNoBraveFingerprints.remove(id) != null) {
        removedVerified = true;
      }
    }
    setBraveBookChecker(isBraveBook);
    if (removedVerified) {
      _scheduleVerifiedNoBravePersist();
    }
    if (!changed) return;
    braveBookRevision.value++;
    final epoch = _braveBookWriteEpoch;
    final write = _braveBookWrites.then((_) async {
      if (epoch != _braveBookWriteEpoch) return;
      final preferences = await SharedPreferences.getInstance();
      if (epoch != _braveBookWriteEpoch) return;
      await preferences.setStringList('known_brave_book_ids',
          _braveBookIds.map((id) => id.toString()).toList(growable: false));
    });
    _braveBookWrites = write.catchError((Object _) {});
    await _braveBookWrites;
  }

  @visibleForTesting
  static void resetBraveBookIdsForTesting([Set<int>? seed]) {
    ++_braveBookWriteEpoch;
    ++_verifiedNoBraveWriteEpoch;
    _verifiedNoBraveWriteTimer?.cancel();
    _verifiedNoBraveWriteTimer = null;
    _verifiedNoBraveFingerprints.clear();
    _braveBookIds
      ..clear()
      ..addAll((seed ?? {14162}).where((id) => id > 0));
    setBraveBookChecker(isBraveBook);
    braveBookRevision.value++;
  }

  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static const _sessionInvalidatedKey = 'session_invalidated_v1';
  static Future<void> _sessionWrites = Future<void>.value();
  static int _sessionGeneration = 0;

  static Future<void> _queueSessionWrite(Future<void> Function() action) {
    final operation = _sessionWrites.then((_) => action());
    _sessionWrites = operation.catchError((Object _) {});
    return operation;
  }

  static Future<void> load() {
    final generation = _sessionGeneration;
    return _queueSessionWrite(() => _load(generation));
  }

  static Future<void> _load(int generation) async {
    final preferencesFuture = SharedPreferences.getInstance();
    final secureKeyFuture = (() async {
      try {
        return (await _secure.read(key: 'security_key') ?? '', true);
      } catch (_) {
        return ('', false);
      }
    })();
    final p = await preferencesFuture;
    var (securityKey, secureStorageReady) = await secureKeyFuture;
    final invalidated = p.getBool(_sessionInvalidatedKey) ?? false;
    if (invalidated) {
      securityKey = '';
    }
    if (secureStorageReady && !invalidated) {
      if (securityKey.isEmpty) {
        final legacyKey = p.getString('security_key') ?? '';
        if (legacyKey.isNotEmpty) {
          try {
            await _secure.write(key: 'security_key', value: legacyKey);
            securityKey = legacyKey;
          } catch (_) {
            secureStorageReady = false;
          }
        }
      }
    }
    if (secureStorageReady && p.containsKey('security_key')) {
      await p.remove('security_key');
    }
    if (generation == _sessionGeneration) {
      final hasCredentials = !invalidated && securityKey.isNotEmpty;
      LKClient.shared.session
        ..securityKey = hasCredentials ? securityKey : ''
        ..uid = hasCredentials ? (p.getInt('uid') ?? 0) : 0
        ..nickname = hasCredentials ? (p.getString('nickname') ?? '') : ''
        ..avatar = hasCredentials ? (p.getString('avatar') ?? '') : '';
    }
    themeMode.value = _parseTheme(p.getString('theme_mode'));
    pureBlackDark.value = p.getBool('pure_black_dark') ?? false;
    themeSeedColor.value = p.getInt('theme_seed_color');
    liquidGlassBottomBarEnabled.value =
        p.getBool('liquid_glass_bottom_bar_enabled') ?? true;
    dailyTreasureEnabled.value =
        p.getBool('laboratory_daily_treasure_enabled') ?? false;
    allMedalsEnabled.value =
        p.getBool('laboratory_all_medals_enabled') ?? allMedalsBuild;
    loadGlassConfiguration(p);
    dataSaverMode.value = p.getBool('data_saver_mode') ?? false;
    animationsEnabled.value = p.getBool('animations_enabled') ?? true;
    landscapeEnabled.value = p.getBool('landscape_enabled') ?? false;
    dynamicFeedMode.value =
        parseDynamicFeedMode(p.getString('dynamic_feed_mode'));
    final savedBlurMode = p.getString('cover_blur_mode');
    if (savedBlurMode != null) {
      coverBlurMode.value = switch (savedBlurMode) {
        'all' => CoverBlurMode.all,
        'brave' => CoverBlurMode.brave,
        'none' => CoverBlurMode.none,
        _ => CoverBlurMode.brave,
      };
    } else {
      final legacyNsfw = p.getBool('nsfw_blur_cover') ?? true;
      coverBlurMode.value =
          legacyNsfw ? CoverBlurMode.brave : CoverBlurMode.none;
    }
    nsfwBlurCover.value = coverBlurMode.value != CoverBlurMode.none;
    hideBraveBooks.value = p.getBool('hide_brave_books') ?? true;
    gridColumnCount.value = p.getInt('grid_column_count') ?? 0;
    homeChannelOrder.value =
        normalizeHomeChannelOrder(p.getStringList('home_channel_order'));
    epubDownloadEnabled.value = p.getBool('epub_download_enabled') ?? false;
    enhancedContentStyleEnabled.value =
        p.getBool('reader_enhanced_content_style') ?? true;
    autoCheckUpdateEnabled.value =
        p.getBool('auto_check_update_enabled') ?? true;
    feedListMode.value = p.getBool('feed_list') ?? false;
    setBraveBookChecker(isBraveBook);
    final storedBraveIds = p.getStringList('known_brave_book_ids');
    if (storedBraveIds != null) {
      final before = _braveBookIds.length;
      _braveBookIds.addAll(storedBraveIds
          .map(int.tryParse)
          .whereType<int>()
          .where((id) => id > 0));
      if (_braveBookIds.length != before) braveBookRevision.value++;
    }
    final storedVerified = p.getString(_verifiedNoBraveKey);
    if (storedVerified != null && storedVerified.isNotEmpty) {
      try {
        final decoded = jsonDecode(storedVerified);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final id = int.tryParse(entry.key.toString());
            final fp = entry.value is String ? entry.value as String : '';
            if (id != null &&
                id > 0 &&
                fp.isNotEmpty &&
                !_braveBookIds.contains(id)) {
              _verifiedNoBraveFingerprints[id] = fp;
            }
          }
        }
      } catch (_) {}
    }
  }

  static Future<void> _removeAccountCaches(
      SharedPreferences p, int cacheUid) async {
    if (cacheUid <= 0) return;
    await p.remove(_profileCacheKey(cacheUid));
    await p.remove(_medalCacheKey(cacheUid));
    await p.remove('welfare_home_cache_v1_$cacheUid');
    final accountPageCaches = p
        .getKeys()
        .where((key) =>
            (key.startsWith(_pageCachePrefix) &&
                key.contains('_u${cacheUid}_')) ||
            key.startsWith('medal_shop_cache_v1_${cacheUid}_'))
        .toList(growable: false);
    await Future.wait(accountPageCaches.map(p.remove));
  }

  static Future<void> save() {
    final s = LKClient.shared.session;
    final key = s.securityKey;
    final uid = s.uid;
    final nickname = s.nickname;
    final avatar = s.avatar;
    _sessionGeneration++;
    return _queueSessionWrite(() async {
      final p = await SharedPreferences.getInstance();
      final previousUid = p.getInt('uid') ?? 0;
      if (!await p.setBool(_sessionInvalidatedKey, true)) {
        throw StateError('会话状态保存失败');
      }
      if (key.isEmpty) {
        await _secure.delete(key: 'security_key');
      } else {
        await _secure.write(key: 'security_key', value: key);
      }
      ++contentCacheEpoch;
      if (key.isNotEmpty) {
        LKReadingSession.shared.reset();
        await LKClient.shared.clearResponseCache();
        await ReaderContentCache.clear();
        if (previousUid > 0 && previousUid != uid) {
          await _removeAccountCaches(p, previousUid);
          await SpeechAudioCache.clearAccountDir('uid:$previousUid');
        }
      }
      if (p.containsKey('security_key')) {
        await p.remove('security_key');
      }
      await p.setInt('uid', uid);
      await p.setString('nickname', nickname);
      await p.setString('avatar', avatar);
      if (key.isNotEmpty && !await p.setBool(_sessionInvalidatedKey, false)) {
        throw StateError('会话状态保存失败');
      }
    });
  }

  static Future<void> setThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    final p = await SharedPreferences.getInstance();
    await p.setString('theme_mode', mode.name);
  }

  static Future<void> setLiquidGlassBottomBarEnabled(bool enabled) async {
    liquidGlassBottomBarEnabled.value = enabled;
    final p = await SharedPreferences.getInstance();
    await p.setBool('liquid_glass_bottom_bar_enabled', enabled);
  }

  static Future<void> setPureBlackDark(bool enabled) async {
    pureBlackDark.value = enabled;
    final p = await SharedPreferences.getInstance();
    await p.setBool('pure_black_dark', enabled);
  }

  static Future<void> setThemeSeedColor(int? color) async {
    themeSeedColor.value = color;
    final p = await SharedPreferences.getInstance();
    if (color == null) {
      await p.remove('theme_seed_color');
    } else {
      await p.setInt('theme_seed_color', color);
    }
  }

  static Future<void> setAnimationsEnabled(bool enabled) async {
    animationsEnabled.value = enabled;
    final p = await SharedPreferences.getInstance();
    await p.setBool('animations_enabled', enabled);
  }

  static Future<void> setLandscapeEnabled(bool enabled) async {
    landscapeEnabled.value = enabled;
    final p = await SharedPreferences.getInstance();
    await p.setBool('landscape_enabled', enabled);
  }

  static Future<void> setDataSaverMode(bool enable) async {
    if (dataSaverMode.value == enable) return;
    dataSaverMode.value = enable;
    final p = await SharedPreferences.getInstance();
    await p.setBool('data_saver_mode', enable);
  }

  static Future<void> setCoverBlurMode(CoverBlurMode mode) async {
    if (coverBlurMode.value == mode) return;
    coverBlurMode.value = mode;
    nsfwBlurCover.value = mode != CoverBlurMode.none;
    final p = await SharedPreferences.getInstance();
    await p.setString('cover_blur_mode', mode.name);
    await p.setBool('nsfw_blur_cover', mode != CoverBlurMode.none);
  }

  static Future<void> setNsfwBlurCover(bool enable) async {
    await setCoverBlurMode(enable ? CoverBlurMode.brave : CoverBlurMode.none);
  }

  static Future<void> setHideBraveBooks(bool enable) async {
    if (hideBraveBooks.value == enable) return;
    hideBraveBooks.value = enable;
    final p = await SharedPreferences.getInstance();
    await p.setBool('hide_brave_books', enable);
  }

  static Future<void> setGridColumnCount(int count) async {
    final sanitized = count.clamp(0, 6);
    if (gridColumnCount.value == sanitized) return;
    gridColumnCount.value = sanitized;
    final p = await SharedPreferences.getInstance();
    await p.setInt('grid_column_count', sanitized);
  }

  static Future<void> setHomeChannelOrder(List<String> order) async {
    final normalized = normalizeHomeChannelOrder(order);
    homeChannelOrder.value = normalized;
    final p = await SharedPreferences.getInstance();
    await p.setStringList('home_channel_order', normalized);
  }

  static Future<void> setEpubDownloadEnabled(bool enable) async {
    if (epubDownloadEnabled.value == enable) return;
    epubDownloadEnabled.value = enable;
    final p = await SharedPreferences.getInstance();
    await p.setBool('epub_download_enabled', enable);
  }

  static Future<void> setEnhancedContentStyleEnabled(bool enable) async {
    if (enhancedContentStyleEnabled.value == enable) return;
    enhancedContentStyleEnabled.value = enable;
    final p = await SharedPreferences.getInstance();
    await p.setBool('reader_enhanced_content_style', enable);
  }

  static Future<void> setAutoCheckUpdateEnabled(bool enable) async {
    if (autoCheckUpdateEnabled.value == enable) return;
    autoCheckUpdateEnabled.value = enable;
    final p = await SharedPreferences.getInstance();
    await p.setBool('auto_check_update_enabled', enable);
  }

  static Future<void> clear({String? expectedSecurityKey, int? expectedUid}) {
    final session = LKClient.shared.session;
    if ((expectedSecurityKey != null &&
            session.securityKey != expectedSecurityKey) ||
        (expectedUid != null && session.uid != expectedUid)) {
      return Future<void>.value();
    }
    final oldUid = session.uid;
    _sessionGeneration++;
    session.clear();
    LKClient.sessionRev.value++;
    LKReadingSession.shared.reset();
    final readerCacheClear = ReaderContentCache.clear();
    final responseCacheClear = LKClient.shared.clearResponseCache();
    return _queueSessionWrite(() async {
      final p = await SharedPreferences.getInstance();
      if (!await p.setBool(_sessionInvalidatedKey, true)) {
        throw StateError('退出状态保存失败');
      }
      final cacheUid = oldUid > 0 ? oldUid : (p.getInt('uid') ?? 0);
      try {
        await _secure.delete(key: 'security_key');
      } catch (_) {
      }
      ++contentCacheEpoch;
      await p.remove('security_key');
      await p.remove('uid');
      await p.remove('nickname');
      await p.remove('avatar');
      await _removeAccountCaches(p, cacheUid);
      if (cacheUid > 0) {
        await SpeechAudioCache.clearAccountDir('uid:$cacheUid');
      }
      await responseCacheClear;
      await readerCacheClear;
    });
  }

  static int _globalMedalsEpoch = 0;
  static Future<void> _globalMedalsWriteQueue = Future<void>.value();

  static Future<void> _queueGlobalMedalsWrite(Future<void> Function() action) {
    final next = _globalMedalsWriteQueue.then((_) => action());
    _globalMedalsWriteQueue = next.catchError((Object _) {});
    return next;
  }

  static Future<void> clearContentCaches() async {
    ++contentCacheEpoch;
    ++_globalMedalsEpoch;
    _globalMedalsWriteTimer?.cancel();
    _globalMedalsWriteTimer = null;
    _globalMedalsMemory = null;
    _globalMedalsLoad = null;
    ++_verifiedNoBraveWriteEpoch;
    _verifiedNoBraveFingerprints.clear();
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs
        .getKeys()
        .where((key) =>
            key == _globalMedalsKey ||
            key == _verifiedNoBraveKey ||
            key.startsWith('home_recommend_v2') ||
            key.startsWith('section_latest_') ||
            key.startsWith('my_profile_cache_') ||
            key.startsWith('my_medals_cache_') ||
            key.startsWith('welfare_home_cache_v1_') ||
            key.startsWith('medal_shop_cache_v1_') ||
            key.startsWith(_pageCachePrefix))
        .toList(growable: false);
    final removed = await Future.wait(keys.map(prefs.remove));
    if (removed.any((success) => !success)) throw StateError('部分页面缓存未清除');
  }

  static Future<int> contentCacheSizeBytes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().where((key) =>
          key == _globalMedalsKey ||
          key.startsWith('home_recommend_v2') ||
          key.startsWith('section_latest_') ||
          key.startsWith('my_profile_cache_') ||
          key.startsWith('my_medals_cache_') ||
          key.startsWith('welfare_home_cache_v1_') ||
          key.startsWith('medal_shop_cache_v1_') ||
          key.startsWith(_pageCachePrefix));
      var total = 0;
      for (final key in keys) {
        final value = prefs.get(key);
        if (value is String) total += utf8.encode(value).length;
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  static String _medalCacheKey(int uid) => 'my_medals_cache_$uid';
  static String _profileCacheKey(int uid) => 'my_profile_cache_$uid';
  static const _globalMedalsKey = 'global_user_medals_cache_v1';
  static const _pageCachePrefix = 'page_cache_v1_';
  static Map<int, List<LKMedal>>? _globalMedalsMemory;
  static Future<Map<int, List<LKMedal>>>? _globalMedalsLoad;
  static Timer? _globalMedalsWriteTimer;
  static const _localShelfKey = 'local_shelf_books_v1';
  static final ValueNotifier<int> localShelfRev = ValueNotifier<int>(0);

  static String pageCacheKey({
    required String kind,
    required int uid,
    required String variant,
  }) {
    return [
      _pageCachePrefix,
      kind,
      '_u',
      uid.toString(),
      '_',
      Uri.encodeComponent(variant),
    ].join();
  }

  static Future<List<LKBook>?> cachedBooksPage(String key) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((item) => LKBook.fromJson(Map<String, dynamic>.from(item)))
          .where((book) => book.bookId > 0)
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  static Future<void> cacheBooksPage(String key, List<LKBook> books) async {
    final epoch = contentCacheEpoch;
    final generation = _sessionGeneration;
    try {
      final data =
          books.take(100).map((book) => book.toJson()).toList(growable: false);
      final prefs = await SharedPreferences.getInstance();
      if (epoch != contentCacheEpoch || generation != _sessionGeneration) {
        return;
      }
      await prefs.setString(key, jsonEncode(data));
    } catch (_) {
    }
  }

  static Future<List<LKDynamicItem>?> cachedDynamicPage(String key) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map(
              (item) => LKDynamicItem.fromJson(Map<String, dynamic>.from(item)))
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  static const String _recentTopicTagsKey = 'lk_recent_topic_tags_v1';

  static Future<List<LKTopicTag>> readRecentTopicTags() async {
    try {
      final raw =
          (await SharedPreferences.getInstance()).getString(_recentTopicTagsKey);
      if (raw == null || raw.isEmpty) return const [];
      return LKTopicTag.parseList(jsonDecode(raw));
    } catch (_) {
      return const [];
    }
  }

  static Future<void> recordRecentTopicTag(LKTopicTag tag) async {
    if (!tag.isUsable) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = await readRecentTopicTags();
      final updated = <LKTopicTag>[
        tag,
        ...current.where((item) => !item.matches(tag)),
      ].take(8).toList(growable: false);
      await prefs.setString(
        _recentTopicTagsKey,
        jsonEncode(
          updated.map((item) => item.toPublishJson()).toList(growable: false),
        ),
      );
    } catch (_) {
    }
  }

  static Future<void> cacheDynamicPage(
      String key, List<LKDynamicItem> items) async {
    final epoch = contentCacheEpoch;
    final generation = _sessionGeneration;
    try {
      final data =
          items.take(100).map(_dynamicCacheJson).toList(growable: false);
      final prefs = await SharedPreferences.getInstance();
      if (epoch != contentCacheEpoch || generation != _sessionGeneration) {
        return;
      }
      await prefs.setString(key, jsonEncode(data));
    } catch (_) {
    }
  }

  static Future<void> removeDynamicFromCachedPages(int dynamicId) async {
    if (dynamicId <= 0) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      const prefix = '${_pageCachePrefix}dynamic_feed_';
      final keys =
          prefs.getKeys().where((key) => key.startsWith(prefix)).toList();
      for (final key in keys) {
        final raw = prefs.getString(key);
        if (raw == null || raw.isEmpty) continue;
        final decoded = jsonDecode(raw);
        if (decoded is! List) continue;
        final filtered = decoded.where((item) {
          if (item is! Map) return true;
          final rawId = item['dynamic_id'];
          final id =
              rawId is num ? rawId.toInt() : int.tryParse('${rawId ?? ''}') ?? 0;
          return id != dynamicId;
        }).toList(growable: false);
        if (filtered.length == decoded.length) continue;
        if (filtered.isEmpty) {
          await prefs.remove(key);
        } else {
          await prefs.setString(key, jsonEncode(filtered));
        }
      }
    } catch (_) {
    }
  }

  static Map<String, dynamic> _dynamicCacheJson(LKDynamicItem item) => {
        'dynamic_id': item.dynamicId,
        'author_uid': item.authorUid,
        'target_type': item.targetType,
        'event_type': item.eventType,
        'nickname': item.nickname,
        'avatar': item.avatar,
        'author': {
          'uid': item.authorUid,
          'nickname': item.nickname,
          'avatar': item.avatar,
          'medals': item.authorMedals
              .map((medal) => {
                    'medal_id': medal.medalId,
                    'name': medal.name,
                    'image': medal.image,
                    'equipped': medal.equipped,
                  })
              .toList(growable: false),
        },
        'title': item.title,
        'summary': item.summary,
        'stats': {
          'like_count': item.likeCount,
          'comment_count': item.commentCount,
          'favorite_count': item.favoriteCount,
        },
        'interaction_state': {
          'liked': item.liked,
          'favorited': item.favorited,
          'read': item.read,
        },
        'read': item.read,
        'feed_time': item.time,
        'target_brief': {
          'book_id': item.bookId,
          'title': item.bookTitle,
          'cover_url': item.bookCover,
        },
        'media': item.media
            .map((media) => {
                  'url': media.url,
                  'width': media.width,
                  'height': media.height,
                  'res_id': media.resId,
                  'res_url': media.resUrl,
                  'res_path': media.resPath,
                  'stored_url': media.storedUrl,
                  'source_url': media.sourceUrl,
                })
            .toList(growable: false),
        'topic_tags': item.topicTags
            .map((tag) => tag.toPublishJson())
            .toList(growable: false),
        'poll': item.poll == null
            ? null
            : {
                'poll_id': item.poll!.pollId,
                'title': item.poll!.title,
                'description': item.poll!.description,
                'deadline_at': item.poll!.deadlineAt,
                'participant_count': item.poll!.participantCount,
                'ended': item.poll!.ended,
                'viewer_voted': item.poll!.voted,
                'allow_multiple': item.poll!.multiple,
                'options': item.poll!.options
                    .map((option) => {
                          'option_id': option.id,
                          'text': option.text,
                          'image': option.image,
                          'vote_count': option.voteCount,
                          'percent': option.percent,
                          'voted': option.selected,
                        })
                    .toList(growable: false),
              },
      };

  static Future<void>? _localShelfQueue;

  static Future<T> _queueLocalShelf<T>(Future<T> Function() action) {
    final previous = _localShelfQueue;
    final done = Completer<void>();
    _localShelfQueue = done.future;
    return () async {
      if (previous != null) await previous;
      try {
        return await action();
      } finally {
        if (identical(_localShelfQueue, done.future)) _localShelfQueue = null;
        done.complete();
      }
    }();
  }

  static Future<List<LKBook>> localShelf() async {
    final raw =
        (await SharedPreferences.getInstance()).getString(_localShelfKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => LKBook.fromJson(Map<String, dynamic>.from(e)))
          .where((book) => book.bookId > 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> isLocalShelf(int bookId) async {
    if (bookId <= 0) return false;
    final books = await localShelf();
    return books.any((book) => book.bookId == bookId);
  }

  static Future<void> setLocalShelf(LKBook book, bool added) {
    if (book.bookId <= 0) return Future<void>.value();
    return _queueLocalShelf(() async {
      final books = (await localShelf()).toList();
      books.removeWhere((item) => item.bookId == book.bookId);
      if (added) books.insert(0, book);
      final saved = await (await SharedPreferences.getInstance()).setString(
          _localShelfKey, jsonEncode(books.map((e) => e.toJson()).toList()));
      if (!saved) throw StateError('本机书架保存失败');
      localShelfRev.value++;
    });
  }

  static Future<LKMyProfile?> cachedMyProfile(int uid) async {
    if (uid <= 0) return null;
    final raw = (await SharedPreferences.getInstance())
        .getString(_profileCacheKey(uid));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final profile = LKMyProfile.fromJson(Map<String, dynamic>.from(decoded));
      return profile.uid == uid ? profile : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> cacheMyProfile(int uid, LKMyProfile profile) async {
    if (uid <= 0 || profile.uid != uid) return;
    final data = <String, dynamic>{
      'uid': profile.uid,
      'nickname': profile.nickname,
      'avatar': profile.avatar,
      'signature': profile.signature,
      'level_name': profile.levelName,
      'level': profile.level,
      'exp': profile.exp,
      'next_exp': profile.nextExp,
      'coin': profile.coin,
      'isBrave': profile.isBrave,
      'followers': profile.followersCount,
      'following': profile.followingCount,
      'post_count': profile.postCount,
      'bookshelf_count': profile.bookshelfCount,
      'history_count': profile.historyCount,
      'medals': profile.medals
          .take(5)
          .map((medal) => {
                'medal_id': medal.medalId,
                'name': medal.name,
                'image': medal.image,
                'equipped': medal.equipped,
              })
          .toList(),
    };
    final generation = _sessionGeneration;
    await _queueSessionWrite(() async {
      if (generation != _sessionGeneration) return;
      final prefs = await SharedPreferences.getInstance();
      if (generation != _sessionGeneration) return;
      await prefs.setString(_profileCacheKey(uid), jsonEncode(data));
    });
  }

  static Future<List<LKMedal>?> cachedMedals(int uid) async {
    if (uid <= 0) return null;
    final raw =
        (await SharedPreferences.getInstance()).getString(_medalCacheKey(uid));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((e) => LKMedal.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> cacheMedals(int uid, List<LKMedal> medals,
      {bool Function()? isCurrent}) async {
    if (uid <= 0 || (isCurrent != null && !isCurrent())) return;
    final data = medals
        .map((medal) => {
              'medal_id': medal.medalId,
              'name': medal.name,
              'image': medal.image,
              'equipped': medal.equipped,
            })
        .toList();
    final generation = _sessionGeneration;
    await _queueSessionWrite(() async {
      if (generation != _sessionGeneration ||
          (isCurrent != null && !isCurrent())) {
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      if (generation != _sessionGeneration ||
          (isCurrent != null && !isCurrent())) {
        return;
      }
      await prefs.setString(_medalCacheKey(uid), jsonEncode(data));
      if (generation != _sessionGeneration ||
          (isCurrent != null && !isCurrent())) {
        return;
      }
      await cacheGlobalMedals({uid: medals});
    });
  }

  static Future<Map<int, List<LKMedal>>> cachedGlobalMedals() async {
    final memory = _globalMedalsMemory;
    if (memory != null) return Map<int, List<LKMedal>>.from(memory);
    return _globalMedalsLoad ??= _loadGlobalMedals().whenComplete(() {
      _globalMedalsLoad = null;
    });
  }

  static Future<Map<int, List<LKMedal>>> _loadGlobalMedals() async {
    final epoch = _globalMedalsEpoch;
    final raw =
        (await SharedPreferences.getInstance()).getString(_globalMedalsKey);
    if (epoch != _globalMedalsEpoch) return {};
    if (raw == null || raw.isEmpty) {
      _globalMedalsMemory = <int, List<LKMedal>>{};
      return {};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        _globalMedalsMemory = <int, List<LKMedal>>{};
        return {};
      }
      final result = <int, List<LKMedal>>{};
      for (final entry in decoded.entries) {
        final uid = int.tryParse(entry.key.toString());
        final list = entry.value;
        if (uid == null || uid <= 0 || list is! List) continue;
        final medals = list
            .whereType<Map>()
            .map((e) => LKMedal.fromJson(Map<String, dynamic>.from(e)))
            .where((e) => e.image.isNotEmpty)
            .take(5)
            .toList();
        if (medals.isNotEmpty) result[uid] = medals;
      }
      if (epoch != _globalMedalsEpoch) return {};
      _globalMedalsMemory = result;
      return Map<int, List<LKMedal>>.from(result);
    } catch (_) {
      if (epoch == _globalMedalsEpoch) {
        _globalMedalsMemory = <int, List<LKMedal>>{};
      }
      return {};
    }
  }

  static Future<void> cacheGlobalMedals(
      Map<int, List<LKMedal>> incoming) async {
    final updates = incoming.entries
        .where((entry) => entry.key > 0 && entry.value.isNotEmpty)
        .toList();
    if (updates.isEmpty) return;
    final epoch = _globalMedalsEpoch;
    await _queueGlobalMedalsWrite(() async {
      if (epoch != _globalMedalsEpoch) return;
      try {
        final base = _globalMedalsMemory ?? await cachedGlobalMedals();
        if (epoch != _globalMedalsEpoch) return;
        final merged = Map<int, List<LKMedal>>.from(base);
        for (final entry in updates) {
          merged.remove(entry.key);
          merged[entry.key] = entry.value.take(5).toList();
        }
        final keys = merged.keys.toList();
        if (keys.length > 500) {
          for (final key in keys.take(keys.length - 500)) {
            merged.remove(key);
          }
        }
        if (epoch != _globalMedalsEpoch) return;
        _globalMedalsMemory = merged;
        _globalMedalsWriteTimer?.cancel();
        _globalMedalsWriteTimer = Timer(
          const Duration(milliseconds: 600),
          () => unawaited(_persistGlobalMedals(epoch: epoch)),
        );
      } catch (_) {
      }
    });
  }

  static Future<void> _persistGlobalMedals({int? epoch}) async {
    final expectedEpoch = epoch ?? _globalMedalsEpoch;
    if (expectedEpoch != _globalMedalsEpoch) return;
    final memory = _globalMedalsMemory;
    if (memory == null) return;
    final encoded = <String, dynamic>{
      for (final entry in memory.entries)
        '${entry.key}': entry.value
            .take(5)
            .map((medal) => {
                  'medal_id': medal.medalId,
                  'name': medal.name,
                  'image': medal.image,
                  'equipped': medal.equipped,
                })
            .toList(),
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      if (expectedEpoch != _globalMedalsEpoch) return;
      await prefs.setString(_globalMedalsKey, jsonEncode(encoded));
    } catch (_) {
    }
  }

  static ThemeMode _parseTheme(String? s) => switch (s) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
}

class ReaderPrefs {
  static Future<SharedPreferences> _p() => SharedPreferences.getInstance();

  static Future<ReaderSettings> loadAll() async {
    final prefs = await _p();
    final autoMargin = prefs.getBool('r_auto_margin') ?? true;
    final customMargins = prefs.getBool('r_custom_margins') ?? (!autoMargin);
    final typography = ReaderTypography(
      lineHeight: prefs.getDouble('r_lh') ?? 1.7,
      paragraphSpacing: prefs.getDouble('r_para_spacing') ?? 12.0,
      letterSpacing: prefs.getDouble('r_letter_spacing') ?? 0.3,
      wordSpacing: prefs.getDouble('r_word_spacing') ?? 0.0,
      firstLineIndentChars: prefs.getDouble('r_indent') ?? 0.0,
      justify: prefs.getBool('r_justify') ?? false,
      weight: ReaderFontWeight.parse(prefs.getString('r_font_weight'),
          legacyBold: prefs.getBool('r_bold') ?? false),
      autoMargin: autoMargin,
      marginHorizontal:
          prefs.getDouble('r_margin_h') ?? (prefs.getDouble('r_ml') ?? 20.0),
      customMargins: customMargins,
      marginTop: prefs.getDouble('r_mt') ?? 56.0,
      marginBottom: prefs.getDouble('r_mb') ?? 70.0,
      marginLeft: prefs.getDouble('r_ml') ?? 20.0,
      marginRight: prefs.getDouble('r_mr') ?? 20.0,
      columnMode: ReaderColumnMode.values.firstWhere(
        (m) => m.name == prefs.getString('r_col_mode'),
        orElse: () => ReaderColumnMode.auto,
      ),
    );
    final customTextColor = prefs.containsKey('r_text_color')
        ? (prefs.getInt('r_text_color') == -1
            ? null
            : prefs.getInt('r_text_color'))
        : null;
    return ReaderSettings(
      fontSize: prefs.getDouble('r_font') ?? 17,
      typography: typography,
      textColor: customTextColor,
      bgPreset: prefs.getInt('r_bg') ?? -1,
      bgFollowSystem: prefs.getBool('r_bg_sys') ?? false,
      keepScreenOn: prefs.getBool('r_keep_on') ?? false,
      hideStatusBar: prefs.getBool('r_hide_bar') ?? true,
      tapTurnPage: prefs.getBool('r_tap_turn') ?? false,
      volumeTurnPage: prefs.getBool('r_vol_turn') ?? false,
      showIndicators: prefs.getBool('r_ind') ?? true,
      indicatorPosition: const IndicatorPosition().copyWith(
          top: prefs.getDouble('r_ind_top'),
          bottom: prefs.getDouble('r_ind_bottom'),
          side: prefs.getDouble('r_ind_side'),
          titleAlignment: prefs.getDouble('r_ind_align'),
          topFontSize: prefs.getDouble('r_ind_top_size') ??
              prefs.getDouble('r_ind_size'),
          bottomFontSize: prefs.getDouble('r_ind_bot_size') ??
              prefs.getDouble('r_ind_size')),
      traditional: prefs.getBool('r_trad') ?? false,
      simplified: prefs.getBool('r_simp') ?? false,
      pagedMode: prefs.getBool('r_paged') ?? false,
    );
  }

  static Future<void> saveTypography(ReaderTypography t) async {
    final prefs = await _p();
    await Future.wait([
      prefs.setDouble('r_lh', t.lineHeight),
      prefs.setDouble('r_para_spacing', t.paragraphSpacing),
      prefs.setDouble('r_letter_spacing', t.letterSpacing),
      prefs.setDouble('r_word_spacing', t.wordSpacing),
      prefs.setDouble('r_indent', t.firstLineIndentChars),
      prefs.setBool('r_justify', t.justify),
      prefs.setBool('r_bold', t.bold),
      prefs.setString('r_font_weight', t.weight.name),
      prefs.setBool('r_auto_margin', t.autoMargin),
      prefs.setDouble('r_margin_h', t.marginHorizontal),
      prefs.setBool('r_custom_margins', t.customMargins),
      prefs.setDouble('r_mt', t.marginTop),
      prefs.setDouble('r_mb', t.marginBottom),
      prefs.setDouble('r_ml', t.marginLeft),
      prefs.setDouble('r_mr', t.marginRight),
      prefs.setString('r_col_mode', t.columnMode.name),
    ]);
  }

  static Future<double> fontSize() async =>
      (await _p()).getDouble('r_font') ?? 17;
  static Future<void> setFontSize(double v) async =>
      (await _p()).setDouble('r_font', v);

  static Future<double> lineHeight() async =>
      (await _p()).getDouble('r_lh') ?? 1.7;
  static Future<void> setLineHeight(double v) async =>
      (await _p()).setDouble('r_lh', v);

  static Future<int> bgPreset() async => (await _p()).getInt('r_bg') ?? -1;
  static Future<void> setBgPreset(int v) async =>
      (await _p()).setInt('r_bg', v);

  static const String _keyTextColor = 'r_text_color';

  static Future<int?> textColor() async {
    final p = await _p();
    if (!p.containsKey(_keyTextColor)) return null;
    final val = p.getInt(_keyTextColor);
    if (val == null || val == -1) return null;
    return val;
  }

  static Future<void> setTextColor(int? v) async {
    final p = await _p();
    if (v == null || v == -1) {
      await p.remove(_keyTextColor);
    } else {
      await p.setInt(_keyTextColor, v);
    }
  }

  static Future<bool> bgFollowSystem() async =>
      (await _p()).getBool('r_bg_sys') ?? false;
  static Future<void> setBgFollowSystem(bool v) async =>
      (await _p()).setBool('r_bg_sys', v);

  static Future<bool> keepScreenOn() async =>
      (await _p()).getBool('r_keep_on') ?? false;
  static Future<void> setKeepScreenOn(bool v) async =>
      (await _p()).setBool('r_keep_on', v);

  static Future<bool> hideStatusBar() async =>
      (await _p()).getBool('r_hide_bar') ?? true;
  static Future<void> setHideStatusBar(bool v) async =>
      (await _p()).setBool('r_hide_bar', v);

  static Future<bool> tapTurnPage() async =>
      (await _p()).getBool('r_tap_turn') ?? false;
  static Future<void> setTapTurnPage(bool v) async =>
      (await _p()).setBool('r_tap_turn', v);

  static Future<bool> volumeTurnPage() async =>
      (await _p()).getBool('r_vol_turn') ?? false;
  static Future<void> setVolumeTurnPage(bool v) async =>
      (await _p()).setBool('r_vol_turn', v);

  static Future<bool> autoMargin() async =>
      (await _p()).getBool('r_auto_margin') ?? true;
  static Future<void> setAutoMargin(bool v) async =>
      (await _p()).setBool('r_auto_margin', v);

  static Future<double> marginTop() async =>
      (await _p()).getDouble('r_mt') ?? 56;
  static Future<void> setMarginTop(double v) async =>
      (await _p()).setDouble('r_mt', v);
  static Future<double> marginBottom() async =>
      (await _p()).getDouble('r_mb') ?? 70;
  static Future<void> setMarginBottom(double v) async =>
      (await _p()).setDouble('r_mb', v);
  static Future<double> marginLeft() async =>
      (await _p()).getDouble('r_ml') ?? 20;
  static Future<void> setMarginLeft(double v) async =>
      (await _p()).setDouble('r_ml', v);
  static Future<double> marginRight() async =>
      (await _p()).getDouble('r_mr') ?? 20;
  static Future<void> setMarginRight(double v) async =>
      (await _p()).setDouble('r_mr', v);

  static Future<void> saveIndicatorPosition(IndicatorPosition value) async {
    final prefs = await _p();
    final v = value.copyWith();
    await Future.wait([
      prefs.setDouble('r_ind_top', v.top),
      prefs.setDouble('r_ind_bottom', v.bottom),
      prefs.setDouble('r_ind_side', v.side),
      prefs.setDouble('r_ind_align', v.titleAlignment),
      prefs.setDouble('r_ind_top_size', v.topFontSize),
      prefs.setDouble('r_ind_bot_size', v.bottomFontSize),
    ]);
  }

  static Future<bool> showIndicators() async =>
      (await _p()).getBool('r_ind') ?? true;
  static Future<void> setShowIndicators(bool v) async =>
      (await _p()).setBool('r_ind', v);

  static Future<bool> traditional() async =>
      (await _p()).getBool('r_trad') ?? false;
  static Future<void> setTraditional(bool v) async =>
      (await _p()).setBool('r_trad', v);

  static Future<bool> simplified() async =>
      (await _p()).getBool('r_simp') ?? false;
  static Future<void> setSimplified(bool v) async =>
      (await _p()).setBool('r_simp', v);

  static Future<bool> pagedMode() async =>
      (await _p()).getBool('r_paged') ?? false;
  static Future<void> setPagedMode(bool v) async =>
      (await _p()).setBool('r_paged', v);

  static Future<bool> feedListMode() async =>
      (await _p()).getBool('feed_list') ?? false;
  static Future<void> setFeedListMode(bool v) async {
    LKStore.feedListMode.value = v;
    await (await _p()).setBool('feed_list', v);
  }

  static Future<int> gridColumnCount() async =>
      (await _p()).getInt('grid_column_count') ?? 0;
  static Future<void> setGridColumnCount(int v) async =>
      LKStore.setGridColumnCount(v);

  static Future<double> readPosFrac(int chapterId) async =>
      (await _p()).getDouble('r_pos_$chapterId') ?? 0;
  static Future<void> setReadPosFrac(int chapterId, double frac) async =>
      (await _p()).setDouble('r_pos_$chapterId', frac.clamp(0.0, 1.0));

  static Future<ReadingPosition?> readPosition(int chapterId) async {
    final raw = (await _p()).getString('r_pos_v2_$chapterId');
    if (raw == null || raw.isEmpty) return null;
    try {
      return ReadingPosition.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static Future<void> setPosition(
      int chapterId, ReadingPosition position) async {
    await (await _p())
        .setString('r_pos_v2_$chapterId', jsonEncode(position.toJson()));
  }
}

class ReaderSettings {
  final double fontSize;
  final ReaderTypography typography;
  final int? textColor;
  final int bgPreset;
  final bool bgFollowSystem;
  final bool keepScreenOn;
  final bool hideStatusBar;
  final bool tapTurnPage;
  final bool showIndicators;
  final IndicatorPosition indicatorPosition;
  final bool traditional;
  final bool simplified;
  final bool pagedMode;
  final bool volumeTurnPage;

  double get lineHeight => typography.lineHeight;
  bool get autoMargin => typography.autoMargin;
  double get marginTop => typography.marginTop;
  double get marginBottom => typography.marginBottom;
  double get marginLeft => typography.marginLeft;
  double get marginRight => typography.marginRight;

  ReaderSettings({
    this.volumeTurnPage = false,
    required this.fontSize,
    ReaderTypography? typography,
    this.textColor,
    double? lineHeight,
    bool? autoMargin,
    double? marginTop,
    double? marginBottom,
    double? marginLeft,
    double? marginRight,
    required this.bgPreset,
    required this.bgFollowSystem,
    required this.keepScreenOn,
    required this.hideStatusBar,
    required this.tapTurnPage,
    required this.showIndicators,
    this.indicatorPosition = const IndicatorPosition(),
    required this.traditional,
    required this.simplified,
    required this.pagedMode,
  }) : typography = typography ??
            ReaderTypography(
              lineHeight: lineHeight ?? 1.70,
              autoMargin: autoMargin ?? true,
              marginTop: marginTop ?? 56.0,
              marginBottom: marginBottom ?? 70.0,
              marginLeft: marginLeft ?? 20.0,
              marginRight: marginRight ?? 20.0,
            );
}
