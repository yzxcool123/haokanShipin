import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/live_channel.dart';
import '../services/api_exception.dart';
import '../services/json_http.dart';
import '../services/live_reachability_probe.dart';
import '../services/m3u_live_parser.dart';

class LiveRepository extends ChangeNotifier {
  LiveRepository({
    required SharedPreferences prefs,
    JsonHttp? http,
    M3uLiveParser? parser,
    LiveReachabilityProbe? probe,
    String? defaultSourceUrl,
  })  : _prefs = prefs,
        _http = http ?? JsonHttp(),
        _parser = parser ?? const M3uLiveParser(),
        _probe = probe ?? LiveReachabilityProbe(),
        _defaultSourceUrl = defaultSourceUrl ?? kDefaultLiveSourceUrl {
    _loadFavorites();
    _restoreCachedPlaylist();
  }

  /// 默认直播订阅：m3u-auto 每 6 小时重建并验活的公开源。
  /// https://github.com/WangMCweijia/m3u-auto
  static const kDefaultLiveSourceUrl =
      'https://cdn.jsdelivr.net/gh/WangMCweijia/m3u-auto@main/out/live.m3u';
  static const _favKey = 'live_favorites_v1';
  static const _cacheTextKey = 'live_playlist_cache_v1';
  static const _cacheUrlKey = 'live_playlist_cache_url_v1';
  static const _sourceUrlKey = 'live_playlist_url_v1';
  static const _probeConcurrency = 6;

  final SharedPreferences _prefs;
  final JsonHttp _http;
  final M3uLiveParser _parser;
  final LiveReachabilityProbe _probe;
  final String _defaultSourceUrl;

  LivePlaylist _playlist = LivePlaylist.empty;
  Set<String> _favorites = {};
  bool _loading = false;
  String? _error;
  DateTime? _lastRefreshAt;

  final Map<String, LiveProbeResult> _probeResults = {};
  bool _probing = false;
  int _probeDone = 0;
  int _probeTotal = 0;
  int _probeGeneration = 0;
  CancelToken? _probeCancel;

  LivePlaylist get playlist => _playlist;
  List<LiveChannel> get channels => _playlist.channels;
  List<String> get groups => _playlist.groups;
  Set<String> get favorites => _favorites;
  bool get loading => _loading;
  String? get error => _error;
  DateTime? get lastRefreshAt => _lastRefreshAt;
  bool get hasCache => _playlist.channels.isNotEmpty;

  bool get probing => _probing;
  int get probeDone => _probeDone;
  int get probeTotal => _probeTotal;
  int get availableCount {
    var n = 0;
    for (final result in _probeResults.values) {
      if (result.isUp) n += 1;
    }
    return n;
  }

  int get unavailableCount {
    var n = 0;
    for (final result in _probeResults.values) {
      if (result.isDown) n += 1;
    }
    return n;
  }

  String get sourceUrl {
    final saved = _prefs.getString(_sourceUrlKey)?.trim() ?? '';
    return saved.isEmpty ? _defaultSourceUrl : saved;
  }

  Future<void> setSourceUrl(String url) async {
    final value = url.trim();
    if (value.isEmpty || value == _defaultSourceUrl) {
      await _prefs.remove(_sourceUrlKey);
    } else {
      await _prefs.setString(_sourceUrlKey, value);
    }
    notifyListeners();
  }

  bool isFavorite(String channelId) => _favorites.contains(channelId);

  Future<bool> toggleFavorite(String channelId) async {
    if (channelId.isEmpty) return false;
    final next = {..._favorites};
    final bool added;
    if (next.contains(channelId)) {
      next.remove(channelId);
      added = false;
    } else {
      next.add(channelId);
      added = true;
    }
    _favorites = next;
    notifyListeners();
    await _prefs.setStringList(_favKey, next.toList(growable: false));
    return added;
  }

  LiveChannel? findById(String id) => _playlist.findById(id);

  LiveProbeResult probeOf(String channelId) =>
      _probeResults[channelId] ?? LiveProbeResult.unknown;

  bool isUnavailable(String channelId) => probeOf(channelId).isDown;

  int bestLineIndex(String channelId, {int fallback = 0}) {
    final result = probeOf(channelId);
    if (result.isUp) return result.bestLine;
    return fallback;
  }

  Future<void> ensureLoaded({bool forceRefresh = false}) async {
    if (_loading) return;
    final cachedUrl = _prefs.getString(_cacheUrlKey) ?? '';
    final sourceChanged =
        cachedUrl.isNotEmpty && cachedUrl.trim() != sourceUrl.trim();
    if (forceRefresh || _playlist.channels.isEmpty || sourceChanged) {
      await refresh();
      return;
    }
    if (!_probing && _probeResults.isEmpty) {
      unawaited(_startProbe());
    }
  }

  Future<void> refresh() async {
    if (_loading) return;
    _cancelProbe();
    _loading = true;
    _error = null;
    notifyListeners();

    final url = sourceUrl;
    try {
      final uri = Uri.tryParse(url);
      if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
        throw ApiException('直播源地址无效');
      }
      final bytes = await _http.getBytes(
        uri,
        timeout: const Duration(seconds: 25),
      );
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (text.isEmpty) {
        throw ApiException('直播源返回为空');
      }
      if (!text.contains('#EXTM3U') && !text.contains('#EXTINF:')) {
        throw ApiException('直播源不是有效的 M3U 列表');
      }
      final parsed = _parser.parse(text, sourceUrl: url);
      if (parsed.channels.isEmpty) {
        throw ApiException('直播源没有解析到频道');
      }
      _playlist = parsed;
      _lastRefreshAt = DateTime.now();
      await _prefs.setString(_cacheTextKey, text);
      await _prefs.setString(_cacheUrlKey, url);
      _error = null;
      _probeResults.clear();
      _probeDone = 0;
      _probeTotal = 0;
    } catch (e) {
      _error = e is ApiException ? e.message : '加载直播源失败：$e';
      if (_playlist.channels.isEmpty) {
        _restoreCachedPlaylist();
      }
    } finally {
      _loading = false;
      notifyListeners();
      if (_playlist.channels.isNotEmpty) {
        unawaited(_startProbe());
      }
    }
  }

  Future<void> _startProbe() async {
    final channels = _playlist.channels;
    if (channels.isEmpty) return;

    _cancelProbe();
    final generation = ++_probeGeneration;
    final cancel = CancelToken();
    _probeCancel = cancel;
    _probing = true;
    _probeDone = 0;
    _probeTotal = channels.length;
    // 保留旧结果会在刷新时清掉；首次探测从 unknown 开始。
    for (final channel in channels) {
      _probeResults.putIfAbsent(channel.id, () => LiveProbeResult.unknown);
    }
    notifyListeners();

    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        if (generation != _probeGeneration || cancel.isCancelled) return;
        final index = nextIndex++;
        if (index >= channels.length) return;
        final channel = channels[index];
        try {
          final result = await _probe.probeChannelUrls(
            channel.urls,
            cancelToken: cancel,
          );
          if (generation != _probeGeneration || cancel.isCancelled) return;
          _probeResults[channel.id] = result;
        } on DioException catch (e) {
          if (CancelToken.isCancel(e)) return;
          if (generation != _probeGeneration) return;
          _probeResults[channel.id] =
              const LiveProbeResult(status: LiveReachability.down);
        } catch (_) {
          if (generation != _probeGeneration || cancel.isCancelled) return;
          _probeResults[channel.id] =
              const LiveProbeResult(status: LiveReachability.down);
        }
        _probeDone += 1;
        // 降噪：每完成若干个或结束时刷新一次 UI。
        if (_probeDone == _probeTotal ||
            _probeDone % 3 == 0 ||
            _probeDone <= 6) {
          notifyListeners();
        }
      }
    }

    final workers = List.generate(
      _probeConcurrency.clamp(1, channels.length),
      (_) => worker(),
    );
    await Future.wait(workers);
    if (generation != _probeGeneration) return;
    _probing = false;
    _probeCancel = null;
    notifyListeners();
  }

  void _cancelProbe() {
    _probeGeneration += 1;
    _probeCancel?.cancel('probe-cancelled');
    _probeCancel = null;
    _probing = false;
  }

  void _loadFavorites() {
    final raw = _prefs.getStringList(_favKey) ?? const [];
    _favorites = raw.toSet();
  }

  void _restoreCachedPlaylist() {
    final text = _prefs.getString(_cacheTextKey);
    if (text == null || text.trim().isEmpty) return;
    final url = _prefs.getString(_cacheUrlKey) ?? sourceUrl;
    try {
      final parsed = _parser.parse(text, sourceUrl: url);
      if (parsed.channels.isEmpty) return;
      _playlist = parsed;
    } catch (_) {
      // 忽略损坏缓存。
    }
  }

  @override
  void dispose() {
    _cancelProbe();
    super.dispose();
  }
}
