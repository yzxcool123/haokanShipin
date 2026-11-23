import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../domain/models/offline_cache_item.dart';

class CacheStatusButton extends StatelessWidget {
  const CacheStatusButton({
    super.key,
    required this.item,
    required this.onCache,
    required this.onCancel,
    required this.onRetry,
    this.onPause,
    this.onResume,
    this.color,
    this.iconSize = 20,
    this.padding = const EdgeInsets.all(4),
    this.tooltipWhenIdle = '缓存本集',
  });

  final OfflineCacheItem? item;
  final VoidCallback onCache;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final Color? color;
  final double iconSize;
  final EdgeInsetsGeometry padding;
  final String tooltipWhenIdle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = item?.status;
    final iconColor = color ?? scheme.onSurface.withValues(alpha: 0.75);
    final accent = color ?? const Color(0xFF7C9CFF);

    if (status == OfflineCacheStatus.completed) {
      return _icon(
        icon: Icons.download_done_rounded,
        color: accent,
        tooltip: '已缓存',
        onPressed: null,
      );
    }
    if (status == OfflineCacheStatus.queued ||
        status == OfflineCacheStatus.downloading) {
      return _progressAction(
        tooltip: '暂停缓存',
        icon: Icons.pause_rounded,
        color: accent,
        progress: item?.progress ?? 0,
        spinning: status == OfflineCacheStatus.queued ||
            (item?.progress ?? 0) <= 0,
        onPressed: onPause,
      );
    }
    if (status == OfflineCacheStatus.paused) {
      return _progressAction(
        tooltip: '继续缓存',
        icon: Icons.play_arrow_rounded,
        color: accent,
        progress: item?.progress ?? 0,
        spinning: false,
        onPressed: onResume,
      );
    }
    if (status == OfflineCacheStatus.failed) {
      return _icon(
        icon: Icons.error_outline_rounded,
        color: scheme.error,
        tooltip: item?.error.isNotEmpty == true ? item!.error : '缓存失败，点击重试',
        onPressed: onRetry,
      );
    }
    return _icon(
      icon: Icons.download_outlined,
      color: iconColor,
      tooltip: tooltipWhenIdle,
      onPressed: onCache,
    );
  }

  double get _side => math.max(iconSize + 16, 36);

  Widget _progressAction({
    required String tooltip,
    required IconData icon,
    required Color color,
    required double progress,
    required bool spinning,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: padding,
      constraints: BoxConstraints.tightFor(width: _side, height: _side),
      icon: SizedBox(
        width: iconSize,
        height: iconSize,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CircularProgressIndicator(
              strokeWidth: 2.2,
              value: spinning
                  ? null
                  : (progress > 0 ? progress.clamp(0.05, 1.0) : 0),
              color: color,
              backgroundColor: color.withValues(alpha: 0.2),
            ),
            Icon(icon, size: iconSize * 0.68, color: color),
          ],
        ),
      ),
    );
  }

  Widget _icon({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: padding,
      constraints: BoxConstraints.tightFor(width: _side, height: _side),
      icon: Icon(icon, size: iconSize, color: color),
    );
  }
}
