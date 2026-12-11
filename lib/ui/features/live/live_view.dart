import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../domain/models/live_channel.dart';
import '../../core/widgets/cover_image.dart';
import '../../core/widgets/status_views.dart';
import 'live_view_model.dart';

class LiveView extends StatefulWidget {
  const LiveView({super.key, required this.viewModel});

  final LiveViewModel viewModel;

  @override
  State<LiveView> createState() => _LiveViewState();
}

class _LiveViewState extends State<LiveView> {
  final _searchController = TextEditingController();
  final _groupScrollController = ScrollController();

  static const _accent = Color(0xFF7C9CFF);
  static const _liveRed = Color(0xFFFF5A6A);

  @override
  void initState() {
    super.initState();
    widget.viewModel.load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _groupScrollController.dispose();
    super.dispose();
  }

  Future<void> _openChannel(LiveChannel channel) async {
    FocusScope.of(context).unfocus();
    final initialLine =
        widget.viewModel.repository.bestLineIndex(channel.id);
    await context.push(
      '/live/player',
      extra: LivePlayerArgs(
        channelId: channel.id,
        initialLine: initialLine,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (context, _) {
        final vm = widget.viewModel;
        return GestureDetector(
          onTap: () => FocusScope.of(context).unfocus(),
          child: Scaffold(
            body: SafeArea(
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Header(
                    accent: _accent,
                    liveRed: _liveRed,
                    channelCount: vm.channelCount,
                    favoriteCount: vm.favoriteCount,
                    availableCount: vm.availableCount,
                    unavailableCount: vm.unavailableCount,
                    probing: vm.probing,
                    probeDone: vm.probeDone,
                    probeTotal: vm.probeTotal,
                    refreshing: vm.refreshing,
                    onRefresh: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await vm.refresh();
                      if (!mounted) return;
                      final err = vm.softError ?? vm.error;
                      if (err != null) {
                        messenger.showSnackBar(SnackBar(content: Text(err)));
                      } else {
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text('已更新，共 ${vm.channelCount} 个频道，正在检测可用性'),
                          ),
                        );
                      }
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: TextField(
                      controller: _searchController,
                      onChanged: vm.onKeywordChanged,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: '搜索频道名或分组',
                        prefixIcon: const Icon(Icons.search_rounded),
                        isDense: true,
                        filled: true,
                        fillColor: const Color(0xFF1A1B21),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 40,
                    child: ListView.separated(
                      controller: _groupScrollController,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: vm.groupTabs.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final tab = vm.groupTabs[index];
                        final selected = tab == vm.selectedGroup;
                        final label = tab == LiveViewModel.favGroup
                            ? '★ ${LiveViewModel.favGroup}'
                            : tab;
                        return ChoiceChip(
                          label: Text(label),
                          selected: selected,
                          onSelected: (_) => vm.selectGroup(tab),
                          showCheckmark: false,
                          selectedColor: _accent.withValues(alpha: 0.28),
                          backgroundColor: const Color(0xFF1A1B21),
                          labelStyle: TextStyle(
                            color: selected ? _accent : Colors.white70,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            fontSize: 13,
                          ),
                          side: BorderSide(
                            color: selected
                                ? _accent.withValues(alpha: 0.55)
                                : Colors.white10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(child: _buildBody(vm)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody(LiveViewModel vm) {
    if (vm.loading) {
      return const LoadingView(label: '正在拉取直播频道…');
    }
    if (vm.error != null) {
      return ErrorView(message: vm.error!, onRetry: vm.refresh);
    }
    final channels = vm.visibleChannels;
    if (channels.isEmpty) {
      final message = vm.selectedGroup == LiveViewModel.favGroup
          ? '还没有收藏频道，点列表右侧星星收藏'
          : (vm.keyword.trim().isEmpty ? '暂无频道' : '没有匹配的频道');
      return EmptyView(message: message);
    }

    return RefreshIndicator(
      color: _accent,
      onRefresh: vm.refresh,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: channels.length,
        itemBuilder: (context, index) {
          final channel = channels[index];
          final showGroupHeader = vm.selectedGroup == LiveViewModel.allGroup &&
              (index == 0 || channels[index - 1].group != channel.group);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showGroupHeader)
                Padding(
                  padding: EdgeInsets.fromLTRB(8, index == 0 ? 4 : 14, 8, 8),
                  child: Text(
                    channel.group,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              _ChannelTile(
                channel: channel,
                favorite: vm.isFavorite(channel),
                unavailable: vm.isUnavailable(channel),
                accent: _accent,
                onTap: () => _openChannel(channel),
                onToggleFavorite: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final added = await vm.toggleFavorite(channel);
                  if (!mounted) return;
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(added ? '已收藏 ${channel.name}' : '已取消收藏'),
                      duration: const Duration(milliseconds: 1200),
                    ),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.accent,
    required this.liveRed,
    required this.channelCount,
    required this.favoriteCount,
    required this.availableCount,
    required this.unavailableCount,
    required this.probing,
    required this.probeDone,
    required this.probeTotal,
    required this.refreshing,
    required this.onRefresh,
  });

  final Color accent;
  final Color liveRed;
  final int channelCount;
  final int favoriteCount;
  final int availableCount;
  final int unavailableCount;
  final bool probing;
  final int probeDone;
  final int probeTotal;
  final bool refreshing;
  final Future<void> Function() onRefresh;

  String get _subtitle {
    if (channelCount <= 0) return '拉取频道列表后即可观看';
    if (probing) {
      return '$channelCount 个频道 · 检测中 $probeDone/$probeTotal · 可用 $availableCount';
    }
    if (unavailableCount > 0 || availableCount > 0) {
      return '$channelCount 个频道 · 可用 $availableCount · 不可用 $unavailableCount · 收藏 $favoriteCount';
    }
    return '$channelCount 个频道 · 收藏 $favoriteCount';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  liveRed.withValues(alpha: 0.9),
                  accent.withValues(alpha: 0.85),
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: liveRed.withValues(alpha: 0.25),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: const Icon(Icons.live_tv_rounded, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Text(
                      '直播',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                      ),
                    ),
                    SizedBox(width: 8),
                    _LiveBadge(),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  _subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 6),
                // 始终占位，避免检测开始/结束时整页跳动。
                SizedBox(
                  height: 3,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: probing && probeTotal > 0
                          ? probeDone / probeTotal
                          : 0,
                      minHeight: 3,
                      backgroundColor:
                          probing ? Colors.white10 : Colors.transparent,
                      color: probing ? accent : Colors.transparent,
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '刷新列表',
            onPressed: refreshing ? null : onRefresh,
            icon: refreshing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
    );
  }
}

class _LiveBadge extends StatefulWidget {
  const _LiveBadge();

  @override
  State<_LiveBadge> createState() => _LiveBadgeState();
}

class _LiveBadgeState extends State<_LiveBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFFFF5A6A).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: const Color(0xFFFF5A6A).withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: Tween(begin: 0.35, end: 1.0).animate(_controller),
            child: Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Color(0xFFFF5A6A),
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 5),
          const Text(
            'LIVE',
            style: TextStyle(
              color: Color(0xFFFF5A6A),
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChannelTile extends StatelessWidget {
  const _ChannelTile({
    required this.channel,
    required this.favorite,
    required this.unavailable,
    required this.accent,
    required this.onTap,
    required this.onToggleFavorite,
  });

  final LiveChannel channel;
  final bool favorite;
  final bool unavailable;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final titleColor = unavailable ? Colors.white54 : Colors.white;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: unavailable ? const Color(0xFF13141A) : const Color(0xFF16171C),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Opacity(
            opacity: unavailable ? 0.78 : 1,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
              child: Row(
                children: [
                  _Logo(channel: channel, accent: accent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                channel.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: titleColor,
                                ),
                              ),
                            ),
                            if (unavailable) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFF5A6A)
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: const Color(0xFFFF5A6A)
                                        .withValues(alpha: 0.35),
                                  ),
                                ),
                                child: const Text(
                                  '不可用',
                                  style: TextStyle(
                                    color: Color(0xFFFF8A95),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                channel.group,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12.5,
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
                                color: accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${channel.lineCount} 线',
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: favorite ? '取消收藏' : '收藏',
                    onPressed: onToggleFavorite,
                    icon: Icon(
                      favorite
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color:
                          favorite ? const Color(0xFFFFC857) : Colors.white38,
                    ),
                  ),
                  Icon(
                    Icons.play_circle_fill_rounded,
                    color: unavailable ? Colors.white12 : Colors.white24,
                    size: 26,
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.channel, required this.accent});

  final LiveChannel channel;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: const Color(0xFF22232B),
        border: Border.all(color: Colors.white10),
      ),
      clipBehavior: Clip.antiAlias,
      child: channel.hasLogo
          ? CoverImage(
              url: channel.logo,
              fit: BoxFit.contain,
              cacheWidth: 96,
            )
          : Center(
              child: Text(
                _initial(channel.name),
                style: TextStyle(
                  color: accent,
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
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
