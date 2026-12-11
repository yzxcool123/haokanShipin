import 'dart:async';

import 'package:dlna_dart/dlna.dart';
import 'package:dlna_dart/xmlParser.dart';
import 'package:flutter/foundation.dart';

import '../../domain/models/playable.dart';
import 'play_url_kind.dart';

enum DlnaCastUnsupportedReason {
  local,
  webpage,
  emptyUrl,
}

class DlnaCastUnsupported implements Exception {
  DlnaCastUnsupported(this.reason, this.message);
  final DlnaCastUnsupportedReason reason;
  final String message;

  @override
  String toString() => message;
}

/// 检查当前片源是否适合第一期直推投屏。
DlnaCastUnsupportedReason? dlnaCastUnsupportedReason(Playable playable) {
  final url = playable.url.trim();
  if (url.isEmpty) return DlnaCastUnsupportedReason.emptyUrl;
  if (playable.isLocal) return DlnaCastUnsupportedReason.local;
  if (shouldExplainWebpagePlayUrl(
    url: url,
    isLocal: false,
    isHuangguo: isHuangguoSource(
      sourceKey: playable.sourceKey,
      sourceName: playable.sourceName,
    ),
    lineName: playable.lineName,
    allowLineNameHint: true,
    allowLikelyWebpage: true,
  )) {
    return DlnaCastUnsupportedReason.webpage;
  }
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return DlnaCastUnsupportedReason.local;
  }
  return null;
}

String dlnaCastUnsupportedMessage(DlnaCastUnsupportedReason reason) {
  switch (reason) {
    case DlnaCastUnsupportedReason.local:
      return '当前是本地缓存，电视无法直接播放，请使用在线地址投屏';
    case DlnaCastUnsupportedReason.webpage:
      return '这条线路是网页地址，无法投屏，请换其他线路';
    case DlnaCastUnsupportedReason.emptyUrl:
      return '没有可投屏的播放地址';
  }
}

PlayType _playTypeFor(Playable playable) {
  final lower = playable.url.toLowerCase();
  if (playable.isHls || lower.contains('.m3u8')) return VideoMime.hls;
  if (lower.contains('.mp4')) return VideoMime.mp4;
  if (lower.contains('.mkv')) return VideoMime.xMatroska;
  if (lower.contains('.avi')) return VideoMime.avi;
  if (lower.contains('.flv')) return VideoMime.flv;
  if (lower.contains('.ts')) return VideoMime.ts;
  if (lower.contains('.mov')) return VideoMime.quicktime;
  return VideoMime.any;
}

/// 管理一台电视上的投屏会话：推流、遥控、进度轮询。
class DlnaCastSession extends ChangeNotifier {
  DlnaCastSession(this.device) : deviceName = device.info.friendlyName;

  final DLNADevice device;
  final String deviceName;

  StreamSubscription<PositionParser>? _posSub;
  bool _disposed = false;
  bool _playing = false;
  bool _busy = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String _title = '';

  bool get playing => _playing;
  bool get busy => _busy;
  Duration get position => _position;
  Duration get duration => _duration;
  String get title => _title;

  Map<String, String> _lastHeaders = const {};

  bool get lastPushHadHeaders => _lastHeaders.isNotEmpty;

  Future<void> push(
    Playable playable, {
    Duration startAt = Duration.zero,
  }) async {
    final reason = dlnaCastUnsupportedReason(playable);
    if (reason != null) {
      throw DlnaCastUnsupported(reason, dlnaCastUnsupportedMessage(reason));
    }
    _busy = true;
    notifyListeners();
    try {
      final url = playable.url.trim();
      _title = playable.title.isNotEmpty
          ? playable.title
          : (playable.episodeTitle.isNotEmpty
              ? playable.episodeTitle
              : playable.name);
      _lastHeaders = Map<String, String>.from(playable.headers);
      await device.setUrl(
        url,
        title: _title,
        type: _playTypeFor(playable),
      );
      await device.play();
      _playing = true;
      if (startAt > const Duration(seconds: 3)) {
        // 部分电视要先 Play 再 Seek 才生效。
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await device.seek(PositionParser.toStr(startAt.inSeconds));
        _position = startAt;
      } else {
        _position = Duration.zero;
      }
      _ensurePolling();
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _ensurePolling() {
    device.positionPoller.start();
    _posSub ??= device.currPosition.stream.listen((pos) {
      if (_disposed) return;
      final nextPos = Duration(seconds: pos.RelTimeInt);
      final nextDur = Duration(seconds: pos.TrackDurationInt);
      final changed = nextPos != _position || nextDur != _duration;
      _position = nextPos;
      if (nextDur > Duration.zero) _duration = nextDur;
      if (changed) notifyListeners();
    });
  }

  Future<void> togglePlay() async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      if (_playing) {
        await device.pause();
        _playing = false;
      } else {
        await device.play();
        _playing = true;
      }
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> play() async {
    if (_busy || _playing) return;
    _busy = true;
    notifyListeners();
    try {
      await device.play();
      _playing = true;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> pause() async {
    if (_busy || !_playing) return;
    _busy = true;
    notifyListeners();
    try {
      await device.pause();
      _playing = false;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> seek(Duration target) async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      final seconds = target.inSeconds.clamp(0, 24 * 3600);
      await device.seek(PositionParser.toStr(seconds));
      _position = Duration(seconds: seconds);
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> seekRelative(Duration delta) async {
    final duration = _duration;
    var target = _position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (duration > Duration.zero && target > duration) target = duration;
    await seek(target);
  }

  /// 停止电视播放，不释放设备对象（设备仍由搜索器管理）。
  Future<Duration> stopCast() async {
    final last = _position;
    try {
      await device.stop();
    } catch (_) {}
    _playing = false;
    await _posSub?.cancel();
    _posSub = null;
    try {
      device.positionPoller.stop();
    } catch (_) {}
    return last;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_posSub?.cancel());
    _posSub = null;
    try {
      device.dispose();
    } catch (_) {}
    super.dispose();
  }
}
