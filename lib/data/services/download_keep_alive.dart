import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 有下载任务时按需保活：Android 开前台服务，iOS 仅在进入后台后启用静音音频。
class DownloadKeepAlive with WidgetsBindingObserver {
  DownloadKeepAlive();

  static const _channel = MethodChannel('haokan_shipin/download_keep_alive');

  bool _attached = false;
  bool _hasActiveTasks = false;
  bool _androidRunning = false;
  bool _iosEnabled = false;
  bool _applying = false;
  bool _applyAgain = false;
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;
  String _title = '正在缓存';
  String _text = '';
  int _progress = -1;
  int _maxProgress = 100;
  DateTime? _lastApplyAt;
  Timer? _deferredApply;

  bool get _supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  void attach() {
    if (_attached) return;
    WidgetsBinding.instance.addObserver(this);
    _lifecycle =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    _attached = true;
  }

  void detach() {
    _deferredApply?.cancel();
    _deferredApply = null;
    if (!_attached) return;
    WidgetsBinding.instance.removeObserver(this);
    _attached = false;
  }

  /// 仅在开始缓存时调用。Android 13+ 会弹出通知权限框。
  Future<bool> ensurePermission() async {
    if (!_supported || !Platform.isAndroid) return true;
    try {
      final granted =
          await _channel.invokeMethod<bool>('ensureNotificationPermission');
      return granted ?? false;
    } catch (e) {
      debugPrint('download keep alive permission failed: $e');
      return false;
    }
  }

  Future<void> sync({
    required bool hasActiveTasks,
    String filmName = '',
    int activeCount = 0,
    int downloadingCount = 0,
    int queuedCount = 0,
    int receivedBytes = 0,
    int totalBytes = 0,
    double progress = 0,
    bool force = false,
  }) async {
    _hasActiveTasks = hasActiveTasks;
    _title = activeCount > 1 ? '正在缓存（$activeCount 个任务）' : '正在缓存';
    _text = _buildText(
      filmName: filmName,
      progress: progress,
      receivedBytes: receivedBytes,
      totalBytes: totalBytes,
      downloadingCount: downloadingCount,
      queuedCount: queuedCount,
    );
    final percent = progress > 0 ? (progress * 100).floor().clamp(0, 100) : 0;
    if ((totalBytes > 0 && receivedBytes >= 0) || progress > 0) {
      _maxProgress = 100;
      _progress = percent;
    } else {
      _maxProgress = 100;
      _progress = -1;
    }
    await _apply(force: force);
  }

  Future<void> stop() async {
    _hasActiveTasks = false;
    await _apply(force: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    unawaited(_apply(force: true));
  }

  String _buildText({
    required String filmName,
    required double progress,
    required int receivedBytes,
    required int totalBytes,
    int downloadingCount = 0,
    int queuedCount = 0,
  }) {
    final percent = progress > 0 && progress < 1
        ? '${(progress * 100).floor()}%'
        : '';
    final size = totalBytes > 0 && receivedBytes > 0
        ? '${_formatBytes(receivedBytes)} / ${_formatBytes(totalBytes)}'
        : '';
    if (downloadingCount + queuedCount > 1) {
      final parts = <String>[
        if (downloadingCount > 0) '$downloadingCount 个下载中',
        if (queuedCount > 0) '另有 $queuedCount 个等待',
        if (percent.isNotEmpty) percent,
      ];
      return parts.join(' · ');
    }
    final parts = <String>[
      if (filmName.isNotEmpty) filmName,
      if (percent.isNotEmpty) percent,
      if (percent.isEmpty && size.isNotEmpty) size,
    ];
    return parts.join(' · ');
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit += 1;
    }
    final digits = value >= 10 || unit == 0 ? 0 : 1;
    return '${value.toStringAsFixed(digits)} ${units[unit]}';
  }

  bool get _inBackground {
    switch (_lifecycle) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        return true;
      case AppLifecycleState.inactive:
      case AppLifecycleState.resumed:
        return false;
    }
  }

  Future<void> _apply({bool force = false}) async {
    if (!_supported) return;
    if (_applying) {
      _applyAgain = true;
      return;
    }
    if (!force &&
        _lastApplyAt != null &&
        DateTime.now().difference(_lastApplyAt!) <
            const Duration(milliseconds: 400)) {
      _deferredApply ??= Timer(const Duration(milliseconds: 400), () {
        _deferredApply = null;
        unawaited(_apply(force: true));
      });
      return;
    }
    _deferredApply?.cancel();
    _deferredApply = null;
    _applying = true;
    try {
      do {
        _applyAgain = false;
        _lastApplyAt = DateTime.now();
        if (!_hasActiveTasks) {
          await _stopAndroid();
          await _disableIos();
          continue;
        }
        if (Platform.isAndroid) {
          await _startOrUpdateAndroid();
        } else if (Platform.isIOS) {
          // 前台看片时不启用音频保活，避免抢走播放器焦点。
          if (_inBackground) {
            await _enableIos();
          } else {
            await _disableIos();
          }
        }
      } while (_applyAgain);
    } finally {
      _applying = false;
    }
  }

  Future<void> _startOrUpdateAndroid() async {
    try {
      await _channel.invokeMethod<void>('start', {
        'title': _title,
        'text': _text,
        'progress': _progress,
        'maxProgress': _maxProgress,
      });
      _androidRunning = true;
    } catch (e) {
      debugPrint('download keep alive start failed: $e');
    }
  }

  Future<void> _stopAndroid() async {
    if (!_androidRunning && !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (e) {
      debugPrint('download keep alive stop failed: $e');
    } finally {
      _androidRunning = false;
    }
  }

  Future<void> _enableIos() async {
    if (_iosEnabled) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': true});
      _iosEnabled = true;
    } catch (e) {
      debugPrint('download keep alive ios start failed: $e');
    }
  }

  Future<void> _disableIos() async {
    if (!_iosEnabled && !Platform.isIOS) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': false});
    } catch (e) {
      debugPrint('download keep alive ios stop failed: $e');
    } finally {
      _iosEnabled = false;
    }
  }
}
