import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

Object? _decodeUtf8Json(Uint8List bytes) => jsonDecode(utf8.decode(bytes));

class LKException implements Exception {
  final int code;
  final String message;
  final bool accessRestricted;
  LKException(this.code, this.message, {this.accessRestricted = false});
  @override
  String toString() => message.isEmpty ? '请求失败(错误码 $code)' : message;
}

class LKSession {
  String securityKey = '';
  int uid = 0;
  String nickname = '';
  String avatar = '';
  bool get isLoggedIn => securityKey.isNotEmpty;

  void clear() {
    securityKey = '';
    uid = 0;
    nickname = '';
    avatar = '';
  }
}

class LKClient {
  LKClient._() : _http = http.Client();

  @visibleForTesting
  LKClient.forTesting({required http.Client httpClient}) : _http = httpClient;
  static final LKClient shared = LKClient._();

  static final followChanged =
      ValueNotifier<({int viewerUid, int targetUid, bool followed})?>(null);

  static final dynamicDeleted =
      ValueNotifier<({int viewerUid, int dynamicId, int rev})?>(null);

  static final dynamicCommentCountChanged =
      ValueNotifier<({int viewerUid, int dynamicId, int delta, int rev})?>(
          null);

  static final ValueNotifier<int> sessionRev = ValueNotifier<int>(0);

  static final ValueNotifier<int> profileRefreshRev = ValueNotifier<int>(0);

  static final ValueNotifier<int> sessionExpiredRev = ValueNotifier<int>(0);
  static Future<void> Function()? sessionExpiredHandler;

  final String base = 'https://www.lightnovel.fun/api/pc-proxy';
  final LKSession session = LKSession();
  final http.Client _http;
  bool _expiringSession = false;

  static const _responseCachePrefix = 'lk_response_cache_v1_';
  final Map<String, _CachedResponse> _memoryCache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlight = {};
  final Map<String, int> _cacheVersions = {};
  final Set<String> _validatedCacheKeys = {};
  Future<void> _cacheWriteQueue = Future<void>.value();
  Map<String, ({int savedAt, int bytes})>? _diskCacheIndex;
  static const _maxMemoryCacheEntries = 128;
  static const _maxDiskCacheEntries = 256;
  static const _maxDiskCacheBytes = 8 * 1024 * 1024;
  static const _maxDiskCacheEntryBytes = 512 * 1024;
  static const _errorCodeCatalogPath = '/api/bff/pc-error-code-list-v1';
  static const _errorCodeCatalogCacheKey = 'error_code_catalog_v1';
  static Map<int, String> _remoteErrorHints = const {};
  Future<void>? _errorCodeWarmup;

  Future<SharedPreferences> _responsePrefs() => SharedPreferences.getInstance();

  static final Map<String, String> _headers = {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36 LKFlutter/0.1',
    'Origin': 'https://www.lightnovel.fun',
    'Referer': 'https://www.lightnovel.fun/',
    if (Platform.isIOS) 'Connection': 'close',
  };

  static Map<String, String> publicReadOnlyHeaders() => Map.of(_headers);

  Map<String, dynamic> authed([Map<String, dynamic> extra = const {}]) {
    final b = Map<String, dynamic>.from(extra);
    if (session.securityKey.isNotEmpty) b['security_key'] = session.securityKey;
    return b;
  }

  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body,
      {String? accessErrorMessage,
      String? cacheKey,
      bool forceRefresh = false,
      bool allowCachedFallback = true,
      Duration requestTimeout = const Duration(seconds: 30)}) async {
    if (cacheKey != null) {
      _cacheVersions.putIfAbsent(cacheKey, () => 0);
      if (forceRefresh) {
        _cacheVersions[cacheKey] = _cacheVersions[cacheKey]! + 1;
        _validatedCacheKeys.remove(cacheKey);
        _inFlight.remove(cacheKey);
      }
    }
    final cacheVersion = cacheKey == null ? 0 : (_cacheVersions[cacheKey] ?? 0);
    final shouldReadDiskCache = cacheKey != null &&
        !forceRefresh &&
        (_validatedCacheKeys.contains(cacheKey) || allowCachedFallback);
    final cachedCandidate = shouldReadDiskCache
        ? await _readCached(cacheKey, expectedVersion: cacheVersion)
        : null;
    final cached =
        cacheKey == null || (_cacheVersions[cacheKey] ?? 0) == cacheVersion
            ? cachedCandidate
            : null;
    if (cached != null &&
        !forceRefresh &&
        _validatedCacheKeys.contains(cacheKey)) {
      return cached.data;
    }
    final requestSecurityKey = (body['security_key'] ?? '').toString();

    Map<String, dynamic>? validCachedFallback() {
      if (cached == null ||
          forceRefresh ||
          !allowCachedFallback ||
          cacheKey == null ||
          (_cacheVersions[cacheKey] ?? 0) != cacheVersion) {
        return null;
      }
      return cached.data;
    }

    Future<Map<String, dynamic>> fetch() async {
      late final http.Response resp;
      try {
        resp = await _http
            .post(Uri.parse('$base$path'),
                headers: _headers, body: jsonEncode(body))
            .timeout(requestTimeout);
      } on TimeoutException {
        final fallback = validCachedFallback();
        if (fallback != null) {
          return fallback;
        }
        throw LKException(-1, '连接超时，请检查网络后重试');
      } catch (_) {
        final fallback = validCachedFallback();
        if (fallback != null) {
          return fallback;
        }
        throw LKException(-1, '连接失败，请检查网络后重试');
      }
      if (resp.statusCode >= 400) {
        debugPrint('LKHTTP status=${resp.statusCode} path=$path');
        if (resp.statusCode >= 500) {
          final fallback = validCachedFallback();
          if (fallback != null) {
            return fallback;
          }
        }
        if (resp.statusCode == 401) {
          await expireSessionIfCurrent(requestSecurityKey);
        }
        throw LKException(resp.statusCode, '网络异常(HTTP ${resp.statusCode})');
      }
      final Object? obj;
      try {
        obj = resp.bodyBytes.length > 65536
            ? await compute(_decodeUtf8Json, resp.bodyBytes)
            : jsonDecode(utf8.decode(resp.bodyBytes));
      } catch (_) {
        throw LKException(-1, '响应解析失败');
      }
      if (obj is! Map<String, dynamic>) throw LKException(-1, '响应格式错误');
      final code = (obj['code'] as num?)?.toInt() ?? -1;
      if (code != 0) {
        final msg = _extractMessage([
          obj['message'],
          obj['msg'],
          obj['error'],
          obj['data'],
        ]);
        if (code == 8) await expireSessionIfCurrent(requestSecurityKey);
        throw LKException(code, msg.isNotEmpty ? msg : _codeHint(code));
      }
      final data = obj['data'];
      if (data is Map<String, dynamic>) {
        if (cacheKey != null) _writeCached(cacheKey, data, cacheVersion);
        return data;
      }
      if (accessErrorMessage != null) {
        throw LKException(403, accessErrorMessage, accessRestricted: true);
      }
      throw LKException(-1, '响应格式错误');
    }

    if (cacheKey != null) {
      final running = forceRefresh ? null : _inFlight[cacheKey];
      if (running != null) return running;
      final request = fetch();
      _inFlight[cacheKey] = request;
      try {
        return await request;
      } finally {
        if (identical(_inFlight[cacheKey], request)) {
          _inFlight.remove(cacheKey);
        }
      }
    }
    return fetch();
  }

  Future<void> warmErrorCodeHints({bool forceRefresh = false}) {
    final running = _errorCodeWarmup;
    if (running != null) return running;
    final future = () async {
      try {
        final data = await post(
          _errorCodeCatalogPath,
          const {},
          cacheKey: _errorCodeCatalogCacheKey,
          forceRefresh: forceRefresh,
          requestTimeout: const Duration(seconds: 12),
        );
        final parsed = parseErrorCodeCatalog(data);
        if (parsed.isNotEmpty) _remoteErrorHints = parsed;
      } catch (_) {
      }
    }();
    _errorCodeWarmup = future;
    return future.whenComplete(() {
      if (identical(_errorCodeWarmup, future)) _errorCodeWarmup = null;
    });
  }

  @visibleForTesting
  static Map<int, String> parseErrorCodeCatalog(Map<String, dynamic> data) {
    final result = <int, String>{};
    final list = data['list'];
    if (list is List) {
      for (final raw in list.whereType<Map>()) {
        final codeValue = raw['code'];
        final code = codeValue is num
            ? codeValue.toInt()
            : int.tryParse(codeValue?.toString() ?? '');
        final message = raw['message']?.toString().trim() ?? '';
        if (code != null && message.isNotEmpty) result[code] = message;
      }
    }
    if (result.isNotEmpty) return result;

    for (final entry in data.entries) {
      final code = int.tryParse(entry.key);
      final value = entry.value;
      final message = value is Map
          ? value['message']?.toString().trim() ?? ''
          : value?.toString().trim() ?? '';
      if (code != null && message.isNotEmpty) result[code] = message;
    }
    return result;
  }

  Future<void> expireSessionIfCurrent(String expectedSecurityKey) async {
    if (expectedSecurityKey.isEmpty ||
        session.securityKey != expectedSecurityKey ||
        _expiringSession) {
      return;
    }
    _expiringSession = true;
    try {
      try {
        await sessionExpiredHandler?.call();
      } catch (_) {
      }
      if (session.securityKey == expectedSecurityKey) {
        session.clear();
        sessionRev.value++;
      }
      sessionExpiredRev.value++;
    } finally {
      _expiringSession = false;
    }
  }

  Future<_CachedResponse?> _readCached(String key,
      {int? expectedVersion}) async {
    if (expectedVersion != null &&
        (_cacheVersions[key] ?? 0) != expectedVersion) {
      return null;
    }
    final memory = _memoryCache.remove(key);
    if (memory != null) {
      _memoryCache[key] = memory;
      return memory;
    }
    try {
      final raw =
          (await _responsePrefs()).getString('$_responseCachePrefix$key');
      if (expectedVersion != null &&
          (_cacheVersions[key] ?? 0) != expectedVersion) {
        return null;
      }
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final savedAt = (decoded['saved_at'] as num?)?.toInt() ?? 0;
      final data = decoded['data'];
      if (savedAt <= 0 || data is! Map) return null;
      final cached = _CachedResponse(savedAt, Map<String, dynamic>.from(data));
      _rememberCached(key, cached);
      return cached;
    } catch (_) {
      return null;
    }
  }

  void _writeCached(
      String key, Map<String, dynamic> data, int expectedVersion) {
    if ((_cacheVersions[key] ?? 0) != expectedVersion) return;
    final savedAt = DateTime.now().millisecondsSinceEpoch;
    final cached = _CachedResponse(savedAt, Map<String, dynamic>.from(data));
    _validatedCacheKeys.add(key);
    _rememberCached(key, cached);
    unawaited(_persistCached(key, cached, expectedVersion));
  }

  void _rememberCached(String key, _CachedResponse cached) {
    if (!_memoryCache.containsKey(key) &&
        _memoryCache.length >= _maxMemoryCacheEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    _memoryCache[key] = cached;
  }

  Future<void> invalidateCacheKey(String key) async {
    _cacheVersions[key] = (_cacheVersions[key] ?? 0) + 1;
    _memoryCache.remove(key);
    _inFlight.remove(key);
    _validatedCacheKeys.remove(key);
    try {
      await _queueCacheWrite(() async {
        final prefs = await _responsePrefs();
        final storedKey = '$_responseCachePrefix$key';
        if (prefs.containsKey(storedKey)) {
          await prefs.remove(storedKey);
        }
        _diskCacheIndex?.remove(storedKey);
      });
    } catch (_) {
    }
  }

  Future<void> invalidateCachePrefix(String keyPrefix) async {
    final affectedKeys = <String>{
      ..._memoryCache.keys.where((key) => key.startsWith(keyPrefix)),
      ..._inFlight.keys.where((key) => key.startsWith(keyPrefix)),
      ..._cacheVersions.keys.where((key) => key.startsWith(keyPrefix)),
    };
    for (final key in affectedKeys) {
      _cacheVersions[key] = (_cacheVersions[key] ?? 0) + 1;
    }
    _memoryCache.removeWhere((key, _) => key.startsWith(keyPrefix));
    _inFlight.removeWhere((key, _) => key.startsWith(keyPrefix));
    _validatedCacheKeys.removeWhere((key) => key.startsWith(keyPrefix));
    try {
      await _queueCacheWrite(() async {
        final prefs = await _responsePrefs();
        final storedPrefix = '$_responseCachePrefix$keyPrefix';
        final keys =
            prefs.getKeys().where((key) => key.startsWith(storedPrefix));
        for (final key in keys) {
          await prefs.remove(key);
          _diskCacheIndex?.remove(key);
        }
      });
    } catch (_) {
    }
  }

  Future<void> clearResponseCache({bool throwOnError = false}) async {
    final affectedKeys = <String>{
      ..._memoryCache.keys,
      ..._inFlight.keys,
      ..._cacheVersions.keys,
    };
    for (final key in affectedKeys) {
      _cacheVersions[key] = (_cacheVersions[key] ?? 0) + 1;
    }
    _memoryCache.clear();
    _inFlight.clear();
    _validatedCacheKeys.clear();
    try {
      await _queueCacheWrite(() async {
        final prefs = await _responsePrefs();
        final keys = prefs
            .getKeys()
            .where((key) => key.startsWith(_responseCachePrefix))
            .toList(growable: false);
        final removed = await Future.wait(keys.map(prefs.remove));
        _diskCacheIndex = {};
        if (removed.any((ok) => !ok)) {
          throw StateError('部分网络响应缓存未清除');
        }
      });
    } catch (_) {
      if (throwOnError) rethrow;
    }
  }

  Future<int> responseCacheSizeBytes() async {
    try {
      final prefs = await _responsePrefs();
      var total = 0;
      for (final key in prefs
          .getKeys()
          .where((key) => key.startsWith(_responseCachePrefix))) {
        final value = prefs.getString(key);
        if (value != null) total += utf8.encode(value).length;
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _persistCached(
      String key, _CachedResponse cached, int expectedVersion) async {
    try {
      await _queueCacheWrite(() async {
        if ((_cacheVersions[key] ?? 0) != expectedVersion) return;
        final prefs = await _responsePrefs();
        final index = await _readDiskCacheIndex(prefs);
        final storedKey = '$_responseCachePrefix$key';
        final raw = jsonEncode({
          'saved_at': cached.savedAt,
          'data': cached.data,
        });
        final bytes = utf8.encode(raw).length;
        if (bytes > _maxDiskCacheEntryBytes) {
          await prefs.remove(storedKey);
          index.remove(storedKey);
          return;
        }
        if ((_cacheVersions[key] ?? 0) != expectedVersion) return;
        await prefs.setString(storedKey, raw);
        index[storedKey] = (savedAt: cached.savedAt, bytes: bytes);
        if ((_cacheVersions[key] ?? 0) != expectedVersion) {
          await prefs.remove(storedKey);
          index.remove(storedKey);
        }
        await _pruneDiskCache(prefs, index);
      });
    } catch (_) {
    }
  }

  Future<void> _queueCacheWrite(Future<void> Function() action) {
    final next = _cacheWriteQueue.then((_) => action());
    _cacheWriteQueue = next.catchError((Object _) {});
    return next;
  }

  static final RegExp _savedAtHeaderRe =
      RegExp(r'^\{"saved_at":(\d+),"data":\{');

  Future<Map<String, ({int savedAt, int bytes})>> _readDiskCacheIndex(
      SharedPreferences prefs) async {
    final existing = _diskCacheIndex;
    if (existing != null) return existing;
    final index = <String, ({int savedAt, int bytes})>{};
    for (final key in prefs
        .getKeys()
        .where((key) => key.startsWith(_responseCachePrefix))) {
      final raw = prefs.getString(key) ?? '';
      var savedAt = 0;
      final headerMatch = _savedAtHeaderRe.firstMatch(raw);
      if (headerMatch != null) {
        savedAt = int.tryParse(headerMatch.group(1) ?? '') ?? 0;
      } else {
        try {
          final value = jsonDecode(raw);
          if (value is Map && value['data'] is Map) {
            savedAt = (value['saved_at'] as num?)?.toInt() ?? 0;
          }
        } catch (_) {}
      }
      index[key] = (savedAt: savedAt, bytes: utf8.encode(raw).length);
    }
    return _diskCacheIndex = index;
  }

  Future<void> _pruneDiskCache(SharedPreferences prefs,
      Map<String, ({int savedAt, int bytes})> index) async {
    var totalBytes =
        index.values.fold<int>(0, (sum, entry) => sum + entry.bytes);
    final oldestFirst = index.keys.toList()
      ..sort((a, b) => index[a]!.savedAt.compareTo(index[b]!.savedAt));
    for (final key in oldestFirst) {
      final entry = index[key]!;
      if (entry.savedAt > 0 &&
          entry.bytes <= _maxDiskCacheEntryBytes &&
          index.length <= _maxDiskCacheEntries &&
          totalBytes <= _maxDiskCacheBytes) {
        continue;
      }
      await prefs.remove(key);
      index.remove(key);
      totalBytes -= entry.bytes;
    }
  }

  Future<void> trimResponseCache() async {
    try {
      await _queueCacheWrite(() async {
        final prefs = await _responsePrefs();
        await _pruneDiskCache(prefs, await _readDiskCacheIndex(prefs));
      });
    } catch (_) {
    }
  }

  @visibleForTesting
  Future<void> flushResponseCache() => _cacheWriteQueue;

  Future<void> postVoid(String path, Map<String, dynamic> body) async {
    await post(path, body);
  }

  static String _extractMessage(dynamic data) {
    if (data is String && data.trim().isNotEmpty) return data.trim();
    if (data is List) {
      for (final value in data) {
        final message = _extractMessage(value);
        if (message.isNotEmpty) return message;
      }
    }
    if (data is Map<String, dynamic>) {
      final m = data['message'];
      if (m is String && m.isNotEmpty) return m;
      for (final v in data.values) {
        if (v is List && v.isNotEmpty && v.first is String) {
          return v.first as String;
        }
        if (v is String && v.isNotEmpty) return v;
      }
    }
    return '';
  }

  static String _codeHint(int code) =>
      _remoteErrorHints[code] ??
      switch (code) {
        2 => '密码错误，请重新输入',
        3 => '参数错误，请检查输入内容',
        6 => '权限不足，无法执行此操作',
        8 => '登录状态已失效，请重新登录',
        403 => '没有权限执行此操作',
        404 => '内容不存在或已删除',
        429 => '操作太频繁，请稍后再试',
        500 => '服务器开小差了，请稍后再试',
        1001 => '用户不存在',
        _ => '请求失败(错误码 $code)',
      };

  static int clampPageSize(int n) => n < 1 ? 1 : (n > 50 ? 50 : n);

  Future<String> uploadAvatar(String filePath, String md5Hex) async {
    final key = session.securityKey;
    if (key.isEmpty) throw LKException(8, '未登录');
    final req = http.MultipartRequest(
        'POST', Uri.parse('$base/api/bff/upload-my-avatar-v1'));
    req.headers.addAll({
      'User-Agent': _headers['User-Agent']!,
      'Origin': _headers['Origin']!,
      'Referer': _headers['Referer']!,
    });
    req.fields['security_key'] = key;
    req.fields['scene'] = 'user_avatar';
    req.fields['md5'] = md5Hex;
    req.files.add(await http.MultipartFile.fromPath('file', filePath));
    late final http.StreamedResponse resp;
    late final List<int> bytes;
    try {
      resp = await _http.send(req).timeout(const Duration(seconds: 40));
      bytes = await resp.stream.toBytes().timeout(const Duration(seconds: 40));
    } on TimeoutException {
      throw LKException(-1, '上传超时，请检查网络后重试');
    } catch (_) {
      throw LKException(-1, '上传失败，请检查网络后重试');
    }
    if (resp.statusCode >= 400) {
      if (resp.statusCode == 401) await expireSessionIfCurrent(key);
      throw LKException(resp.statusCode, '网络异常(HTTP ${resp.statusCode})');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw LKException(-1, '响应解析失败');
    }
    if (decoded is! Map<String, dynamic>) throw LKException(-1, '响应格式错误');
    final code = (decoded['code'] as num?)?.toInt() ?? -1;
    if (code != 0) {
      if (code == 8) await expireSessionIfCurrent(key);
      final dataMsg = _extractMessage(decoded['data']);
      final topMsg = _extractMessage(decoded['message'] ?? decoded['msg']);
      final message = dataMsg.isNotEmpty ? dataMsg : topMsg;
      throw LKException(code, message.isEmpty ? _codeHint(code) : message);
    }
    final d = decoded['data'] is Map<String, dynamic>
        ? decoded['data'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return (d['url'] as String?) ?? (d['avatar'] as String?) ?? '';
  }

  Future<Map<String, dynamic>> uploadMultipart(
      String path, String filePath, Map<String, String> fields) async {
    final key = session.securityKey;
    if (key.isEmpty) throw LKException(8, '未登录');
    final req = http.MultipartRequest('POST', Uri.parse('$base$path'));
    req.headers.addAll({
      'Accept': 'application/json',
      'User-Agent': _headers['User-Agent']!,
      'Origin': _headers['Origin']!,
      'Referer': _headers['Referer']!,
    });
    req.fields['security_key'] = key;
    req.fields.addAll(fields);
    req.files.add(await http.MultipartFile.fromPath('file', filePath));
    late final http.StreamedResponse resp;
    late final List<int> bytes;
    try {
      resp = await _http.send(req).timeout(const Duration(seconds: 40));
      bytes = await resp.stream.toBytes().timeout(const Duration(seconds: 40));
    } on TimeoutException {
      throw LKException(-1, '上传超时，请检查网络后重试');
    } catch (_) {
      throw LKException(-1, '上传失败，请检查网络后重试');
    }
    if (resp.statusCode >= 400) {
      if (resp.statusCode == 401) await expireSessionIfCurrent(key);
      throw LKException(resp.statusCode, '网络异常(HTTP ${resp.statusCode})');
    }
    final Object? obj;
    try {
      obj = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw LKException(-1, '响应解析失败');
    }
    if (obj is! Map<String, dynamic>) throw LKException(-1, '响应格式错误');
    final code = (obj['code'] as num?)?.toInt() ?? -1;
    if (code != 0) {
      final dataMsg = _extractMessage(obj['data']);
      final topMsg = _extractMessage(obj['message'] ?? obj['msg']);
      final message = dataMsg.isNotEmpty ? dataMsg : topMsg;
      if (code == 8) await expireSessionIfCurrent(key);
      throw LKException(code, message.isEmpty ? _codeHint(code) : message);
    }
    final data = obj['data'];
    if (data is Map<String, dynamic>) return data;
    throw LKException(-1, '响应格式错误');
  }
}

class _CachedResponse {
  final int savedAt;
  final Map<String, dynamic> data;

  const _CachedResponse(this.savedAt, this.data);
}
