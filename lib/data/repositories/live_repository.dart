import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/live_channel.dart';
import '../services/api_exception.dart';
import '../services/json_http.dart';
import '../services/m3u_live_parser.dart';

class LiveRepository extends ChangeNotifier {
  LiveRepository({
    required SharedPreferences prefs,
    JsonHttp? http,
    M3uLiveParser? parser,
    String? defaultSourceUrl,
  })  : _prefs = prefs,
        _http = http ?? JsonHttp(),
        _parser = parser ?? const M3uLiveParser(),
        _defaultSourceUrl = defaultSourceUrl ?? kDefaultLiveSourceUrl {
    _loadFavorites();
    _restoreCachedPlaylist();
  }

  static const kDefaultLiveSourceUrl =
      'http://193.123.86.190:14888/TV/iptv.php';
  static const _favKey = 'live_favorites_v1';
  static const _cacheTextKey = 'live_playlist_cache_v1';
  static const _cacheUrlKey = 'live_playlist_cache_url_v1';
  static const _sourceUrlKey = 'live_playlist_url_v1';

  final SharedPreferences _prefs;
  final JsonHttp _http;
  final M3uLiveParser _parser;
  final String _defaultSourceUrl;

  LivePlaylist _playlist = LivePlaylist.empty;
  Set<String> _favorites = {};
  bool _loading = false;
  String? _error;
  DateTime? _lastRefreshAt;

  LivePlaylist get playlist => _playlist;
  List<LiveChannel> get channels => _playlist.channels;
  List<String> get groups => _playlist.groups;
  Set<String> get favorites => _favorites;
  bool get loading => _loading;
  String? get error => _error;
  DateTime? get lastRefreshAt => _lastRefreshAt;
  bool get hasCache => _playlist.channels.isNotEmpty;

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

  Future<void> ensureLoaded({bool forceRefresh = false}) async {
    if (_loading) return;
    if (!forceRefresh && _playlist.channels.isNotEmpty) return;
    await refresh();
  }

  Future<void> refresh() async {
    if (_loading) return;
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
    } catch (e) {
      _error = e is ApiException ? e.message : '加载直播源失败：$e';
      if (_playlist.channels.isEmpty) {
        _restoreCachedPlaylist();
      }
    } finally {
      _loading = false;
      notifyListeners();
    }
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
}
