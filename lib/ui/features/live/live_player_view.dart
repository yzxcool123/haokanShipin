import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../data/repositories/live_repository.dart';
import '../../../domain/models/live_channel.dart';
import '../../core/widgets/cover_image.dart';

class LivePlayerView extends StatefulWidget {
  const LivePlayerView({
    super.key,
    required this.repository,
    required this.args,
  });

  final LiveRepository repository;
  final LivePlayerArgs args;

  @override
  State<LivePlayerView> createState() => _LivePlayerViewState();
}

class _LivePlayerViewState extends State<LivePlayerView>
    with WidgetsBindingObserver {
  static const _accent = Color(0xFF7C9CFF);
  static const _liveRed = Color(0xFFFF5A6A);
  static const _hideAfter = Duration(seconds: 4);

  VideoPlayerController? _controller;
  Timer? _hideTimer;
  Timer? _failTimer;

  late LiveChannel _channel;
  late List<LiveChannel> _playlist;
  int _lineIndex = 0;
  int _loadSeq = 0;
  int _failoverTried = 0;

  bool _panelVisible = true;
  bool _loading = true;
  bool _switching = false;
  String? _error;
  bool _channelSheetOpen = false;
  bool _fullscreen = false;
  bool _leaving = false;
  bool _systemUiRestored = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    // 仅隐藏状态栏，保留底部手势条 inset，避免返回直播 Tab 时 NavigationBar 高度跳动。
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: const [SystemUiOverlay.bottom],
    );
    WakelockPlus.enable();
    widget.repository.addListener(_onRepoChanged);
    _playlist = widget.repository.channels;
    final found = widget.repository.findById(widget.args.channelId);
    if (found == null) {
      _channel = LiveChannel(
        id: widget.args.channelId,
        name: '未知频道',
        group: '',
        urls: const [],
      );
      _error = '频道不存在或列表已更新';
      _loading = false;
    } else {
      _channel = found;
      final preferred = widget.repository.bestLineIndex(
        found.id,
        fallback: widget.args.initialLine,
      );
      _lineIndex = preferred.clamp(
        0,
        (found.urls.length - 1).clamp(0, 9999),
      );
      unawaited(_playCurrent(autoFailover: true));
    }
    _scheduleHide();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.repository.removeListener(_onRepoChanged);
    _hideTimer?.cancel();
    _failTimer?.cancel();
    _disposeController();
    WakelockPlus.disable();
    unawaited(_restoreSystemUi());
    super.dispose();
  }

  Future<void> _restoreSystemUi() async {
    if (_systemUiRestored) return;
    _systemUiRestored = true;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  }

  Future<void> _applyPlayerSystemUi({required bool fullscreen}) async {
    // 始终保留 bottom overlay，保证 MediaQuery.padding.bottom 不被清零。
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: const [SystemUiOverlay.bottom],
    );
    if (fullscreen) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    await _applyPlayerSystemUi(fullscreen: next);
    if (!mounted) return;
    setState(() => _fullscreen = next);
    _showPanel();
  }

  Future<void> _leavePlayer() async {
    if (_leaving) return;
    _leaving = true;
    // 先恢复系统栏 inset，再 pop，避免直播 Tab 的底部导航先按「无手势条高度」布局再跳变。
    await _restoreSystemUi();
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _onBack() async {
    if (_fullscreen) {
      await _toggleFullscreen();
      return;
    }
    await _leavePlayer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      controller.pause();
    } else if (state == AppLifecycleState.resumed) {
      controller.play();
    }
  }

  void _onRepoChanged() {
    final next = widget.repository.channels;
    if (next.isEmpty) return;
    _playlist = next;
    final updated = widget.repository.findById(_channel.id);
    if (updated != null) {
      _channel = updated;
      if (_lineIndex >= updated.urls.length) {
        _lineIndex = 0;
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _disposeController() async {
    final controller = _controller;
    _controller = null;
    if (controller == null) return;
    controller.removeListener(_onVideoUpdated);
    await controller.dispose();
  }

  void _onVideoUpdated() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    final value = controller.value;
    if (value.hasError) {
      unawaited(_handlePlaybackFailure(value.errorDescription));
      return;
    }
    if (value.isInitialized && _loading && (value.isPlaying || value.isBuffering)) {
      setState(() {
        _loading = false;
        _switching = false;
        _error = null;
      });
    }
  }

  Future<void> _playCurrent({required bool autoFailover}) async {
    final urls = _channel.urls;
    if (urls.isEmpty) {
      setState(() {
        _loading = false;
        _switching = false;
        _error = '该频道没有可用线路';
      });
      return;
    }

    final seq = ++_loadSeq;
    _failTimer?.cancel();
    if (!autoFailover) {
      _failoverTried = 0;
    }
    setState(() {
      _loading = true;
      _switching = true;
      _error = null;
    });

    await _disposeController();
    if (!mounted || seq != _loadSeq) return;

    final url = urls[_lineIndex.clamp(0, urls.length - 1)];
    final controller = VideoPlayerController.networkUrl(
      Uri.parse(url),
      formatHint: VideoFormat.hls,
      httpHeaders: const {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
      },
    );
    _controller = controller;
    controller.addListener(_onVideoUpdated);

    try {
      await controller.initialize();
      if (!mounted || seq != _loadSeq) {
        await controller.dispose();
        return;
      }
      await controller.setLooping(true);
      await controller.play();
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _switching = false;
        _error = null;
      });
      _scheduleHide();
      // 直播流可能“初始化成功”但很快报错，留一个兜底超时。
      _failTimer = Timer(const Duration(seconds: 12), () {
        if (!mounted || seq != _loadSeq) return;
        final c = _controller;
        if (c == null) return;
        if (!c.value.isPlaying && c.value.hasError) {
          unawaited(_handlePlaybackFailure(c.value.errorDescription));
        }
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      await _handlePlaybackFailure('$e', autoFailover: autoFailover);
    }
  }

  Future<void> _handlePlaybackFailure(
    String? detail, {
    bool autoFailover = true,
  }) async {
    if (!mounted) return;
    final urls = _channel.urls;
    if (autoFailover && urls.length > 1 && _failoverTried < urls.length - 1) {
      _failoverTried += 1;
      _lineIndex = (_lineIndex + 1) % urls.length;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('线路失败，正在切换到 ${_channel.lineLabel(_lineIndex)}'),
            duration: const Duration(milliseconds: 1400),
          ),
        );
      }
      await _playCurrent(autoFailover: true);
      return;
    }
    setState(() {
      _loading = false;
      _switching = false;
      _error = detail == null || detail.isEmpty
          ? '播放失败，可尝试切换线路'
          : '播放失败：$detail';
    });
    _showPanel(restartTimer: false);
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_panelVisible || _channelSheetOpen || _error != null) return;
    final playing = _controller?.value.isPlaying ?? false;
    if (!playing && !_loading) return;
    _hideTimer = Timer(_hideAfter, () {
      if (!mounted || _channelSheetOpen) return;
      setState(() => _panelVisible = false);
    });
  }

  void _showPanel({bool restartTimer = true}) {
    setState(() => _panelVisible = true);
    if (restartTimer) _scheduleHide();
  }

  void _togglePanel() {
    if (_panelVisible) {
      _hideTimer?.cancel();
      setState(() => _panelVisible = false);
    } else {
      _showPanel();
    }
  }

  Future<void> _switchChannel(LiveChannel channel, {int line = 0}) async {
    if (channel.id == _channel.id && line == _lineIndex) {
      _showPanel();
      return;
    }
    _failoverTried = 0;
    setState(() {
      _channel = channel;
      _lineIndex = line.clamp(0, (channel.urls.length - 1).clamp(0, 9999));
    });
    await _playCurrent(autoFailover: true);
  }

  Future<void> _changeLine(int index) async {
    if (index == _lineIndex) return;
    _failoverTried = 0;
    setState(() => _lineIndex = index);
    await _playCurrent(autoFailover: false);
  }

  int get _currentIndex {
    final i = _playlist.indexWhere((c) => c.id == _channel.id);
    return i < 0 ? 0 : i;
  }

  Future<void> _playRelative(int delta) async {
    if (_playlist.isEmpty) return;
    final next = (_currentIndex + delta) % _playlist.length;
    final index = next < 0 ? next + _playlist.length : next;
    await _switchChannel(_playlist[index]);
  }

  Future<void> _toggleFavorite() async {
    final added = await widget.repository.toggleFavorite(_channel.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(added ? '已收藏 ${_channel.name}' : '已取消收藏'),
        duration: const Duration(milliseconds: 1200),
      ),
    );
    setState(() {});
  }

  Future<void> _openChannelSheet() async {
    _hideTimer?.cancel();
    setState(() {
      _channelSheetOpen = true;
      _panelVisible = true;
    });
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF121318),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return _ChannelSheet(
          channels: _playlist,
          currentId: _channel.id,
          isFavorite: widget.repository.isFavorite,
          accent: _accent,
          onSelect: (channel) {
            Navigator.of(context).pop();
            unawaited(_switchChannel(channel));
          },
        );
      },
    );
    if (!mounted) return;
    setState(() => _channelSheetOpen = false);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final favorite = widget.repository.isFavorite(_channel.id);
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        unawaited(_onBack());
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _togglePanel,
              child: Center(child: _buildVideo()),
            ),
            if (_loading || _switching)
              const Center(
                child: CircularProgressIndicator(color: Colors.white70),
              ),
            if (_error != null && !_loading)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton(
                            onPressed: () =>
                                _playCurrent(autoFailover: false),
                            child: const Text('重试当前线路'),
                          ),
                          if (_channel.urls.length > 1)
                            OutlinedButton(
                              onPressed: () {
                                final next =
                                    (_lineIndex + 1) % _channel.urls.length;
                                unawaited(_changeLine(next));
                              },
                              child: const Text('换一条线路'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            IgnorePointer(
              ignoring: !_panelVisible,
              child: AnimatedOpacity(
                opacity: _panelVisible ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: _buildOverlay(
                  favorite: favorite,
                  landscape: landscape,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVideo() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.expand();
    }
    return FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: controller.value.size.width,
        height: controller.value.size.height,
        child: VideoPlayer(controller),
      ),
    );
  }

  Widget _buildOverlay({required bool favorite, required bool landscape}) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Stack(
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xCC000000),
                Color(0x00000000),
                Color(0x00000000),
                Color(0xD9000000),
              ],
              stops: [0, 0.22, 0.62, 1],
            ),
          ),
          child: SizedBox.expand(),
        ),
        Positioned(
          top: topInset + 4,
          left: 4,
          right: 4,
          child: Row(
            children: [
              IconButton(
                onPressed: () => unawaited(_onBack()),
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            _channel.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _liveRed.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: _liveRed.withValues(alpha: 0.45),
                            ),
                          ),
                          child: const Text(
                            'LIVE',
                            style: TextStyle(
                              color: _liveRed,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.7,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_channel.group.isNotEmpty)
                      Text(
                        '${_channel.group} · ${_channel.lineLabel(_lineIndex)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: favorite ? '取消收藏' : '收藏',
                onPressed: _toggleFavorite,
                icon: Icon(
                  favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                  color: favorite ? const Color(0xFFFFC857) : Colors.white,
                ),
              ),
              IconButton(
                tooltip: _fullscreen ? '退出全屏' : '全屏',
                onPressed: () => unawaited(_toggleFullscreen()),
                icon: Icon(
                  _fullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: MediaQuery.paddingOf(context).bottom + (landscape ? 12 : 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_channel.urls.length > 1) ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < _channel.urls.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text('线路 ${i + 1}'),
                          selected: i == _lineIndex,
                          onSelected: (_) => unawaited(_changeLine(i)),
                          showCheckmark: false,
                          selectedColor: _accent.withValues(alpha: 0.3),
                          backgroundColor: Colors.white10,
                          labelStyle: TextStyle(
                            color: i == _lineIndex ? _accent : Colors.white70,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                          side: BorderSide(
                            color: i == _lineIndex
                                ? _accent.withValues(alpha: 0.6)
                                : Colors.white12,
                          ),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Row(
                children: [
                  _RoundAction(
                    icon: Icons.skip_previous_rounded,
                    label: '上一台',
                    onTap: () => unawaited(_playRelative(-1)),
                  ),
                  const SizedBox(width: 10),
                  _RoundAction(
                    icon: Icons.skip_next_rounded,
                    label: '下一台',
                    onTap: () => unawaited(_playRelative(1)),
                  ),
                  const Spacer(),
                  FilledButton.tonalIcon(
                    onPressed: _openChannelSheet,
                    icon: const Icon(Icons.list_alt_rounded),
                    label: const Text('频道列表'),
                    style: FilledButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.white12,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RoundAction extends StatelessWidget {
  const _RoundAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white12,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChannelSheet extends StatefulWidget {
  const _ChannelSheet({
    required this.channels,
    required this.currentId,
    required this.isFavorite,
    required this.accent,
    required this.onSelect,
  });

  final List<LiveChannel> channels;
  final String currentId;
  final bool Function(String id) isFavorite;
  final Color accent;
  final ValueChanged<LiveChannel> onSelect;

  @override
  State<_ChannelSheet> createState() => _ChannelSheetState();
}

class _ChannelSheetState extends State<_ChannelSheet> {
  late final TextEditingController _controller;
  String _keyword = '';

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = widget.channels.where((c) {
      if (_keyword.isEmpty) return true;
      return '${c.name} ${c.group}'.toLowerCase().contains(_keyword);
    }).toList(growable: false);

    final height = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(
                children: [
                  const Text(
                    '频道列表',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${filtered.length} / ${widget.channels.length}',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: TextField(
                controller: _controller,
                onChanged: (v) => setState(() => _keyword = v.trim().toLowerCase()),
                decoration: InputDecoration(
                  hintText: '在当前列表中搜索',
                  prefixIcon: const Icon(Icons.search_rounded),
                  isDense: true,
                  filled: true,
                  fillColor: const Color(0xFF1A1B21),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('没有匹配频道'))
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final channel = filtered[index];
                        final selected = channel.id == widget.currentId;
                        return ListTile(
                          selected: selected,
                          selectedTileColor:
                              widget.accent.withValues(alpha: 0.12),
                          leading: _MiniLogo(channel: channel, accent: widget.accent),
                          title: Text(
                            channel.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight:
                                  selected ? FontWeight.w800 : FontWeight.w600,
                              color: selected ? widget.accent : Colors.white,
                            ),
                          ),
                          subtitle: Text(
                            '${channel.group} · ${channel.lineCount} 线',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: widget.isFavorite(channel.id)
                              ? const Icon(
                                  Icons.star_rounded,
                                  color: Color(0xFFFFC857),
                                  size: 20,
                                )
                              : null,
                          onTap: () => widget.onSelect(channel),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniLogo extends StatelessWidget {
  const _MiniLogo({required this.channel, required this.accent});

  final LiveChannel channel;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: const Color(0xFF22232B),
      ),
      clipBehavior: Clip.antiAlias,
      child: channel.hasLogo
          ? CoverImage(url: channel.logo, fit: BoxFit.contain, cacheWidth: 80)
          : Center(
              child: Text(
                _initial(channel.name),
                style: TextStyle(
                  color: accent,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
    );
  }
}

String _initial(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'L';
  return String.fromCharCode(trimmed.runes.first);
}
