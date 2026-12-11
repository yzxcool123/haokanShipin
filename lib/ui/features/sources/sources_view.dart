import 'package:flutter/material.dart';

import '../../../domain/models/media_source.dart';
import 'sources_view_model.dart';

class SourcesView extends StatefulWidget {
  const SourcesView({super.key, required this.viewModel});

  final SourcesViewModel viewModel;

  @override
  State<SourcesView> createState() => _SourcesViewState();
}

class _SourcesViewState extends State<SourcesView>
    with SingleTickerProviderStateMixin {
  static const _listTopPadding = 8.0;
  static const _estimatedItemHeight = 88.0;
  static const _maxLayoutAttempts = 12;

  late final TabController _tabController;
  final _scrollController = ScrollController();
  final _selectedItemKey = GlobalKey();

  /// 进入页面后只自动定位一次；成功、放弃或用户手动滚动/切 tab 后不再拉回。
  bool _locateSettled = false;
  bool _locateScheduled = false;
  bool _programmaticScroll = false;
  bool _programmaticTabChange = false;
  String? _pendingListId;
  int _layoutAttempts = 0;

  SourcesViewModel get viewModel => widget.viewModel;

  @override
  void initState() {
    super.initState();
    viewModel.addListener(_onViewModelChanged);

    final lists = viewModel.lists;
    final currentKey = viewModel.current?.key;
    final targetListId = currentKey == null
        ? viewModel.activeListId
        : (viewModel.listIdContaining(currentKey) ?? viewModel.activeListId);
    final initial = lists.indexWhere((item) => item.id == targetListId);
    _tabController = TabController(
      length: lists.length,
      vsync: this,
      initialIndex: initial < 0 ? 0 : initial,
    );
    _tabController.addListener(_onTabChanged);

    if (targetListId != viewModel.activeListId) {
      _startListSwitch(targetListId);
    }
    _scheduleLocate();
  }

  void _onViewModelChanged() {
    if (_locateSettled) return;
    _scheduleLocate();
  }

  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    final lists = viewModel.lists;
    if (_tabController.index < 0 || _tabController.index >= lists.length) {
      return;
    }
    final id = lists[_tabController.index].id;
    final programmatic = _programmaticTabChange;
    _programmaticTabChange = false;
    if (!programmatic && !_locateSettled) {
      _locateSettled = true;
    }
    if (id == viewModel.activeListId) return;
    viewModel.selectList(id);
  }

  void _startListSwitch(String listId) {
    if (_pendingListId == listId) return;
    _pendingListId = listId;
    final index = viewModel.lists.indexWhere((item) => item.id == listId);
    if (index >= 0 &&
        _tabController.index != index &&
        !_tabController.indexIsChanging) {
      _programmaticTabChange = true;
      _tabController.animateTo(index);
    }
    viewModel.selectList(listId).whenComplete(() {
      if (!mounted) return;
      if (viewModel.activeListId != listId) {
        _pendingListId = null;
      }
      if (!_locateSettled) _scheduleLocate();
    });
  }

  void _scheduleLocate() {
    if (_locateSettled || _locateScheduled) return;
    _locateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _locateScheduled = false;
      _tryLocateSelected();
    });
  }

  void _tryLocateSelected() {
    if (!mounted || _locateSettled) return;

    final current = viewModel.current;
    if (current == null) {
      // 列表仍在加载时再等一轮；确认找不到则保持默认位置。
      if (viewModel.refreshing || _pendingListId != null) return;
      _locateSettled = true;
      return;
    }

    final targetListId = viewModel.listIdContaining(current.key);
    if (targetListId != null && targetListId != viewModel.activeListId) {
      _startListSwitch(targetListId);
      return;
    }
    if (_pendingListId != null && viewModel.activeListId == _pendingListId) {
      _pendingListId = null;
    }

    final index =
        viewModel.sources.indexWhere((item) => item.key == current.key);
    if (index < 0) {
      if (viewModel.refreshing || _pendingListId != null) return;
      _locateSettled = true;
      return;
    }

    if (!_scrollController.hasClients) {
      _retryLayoutOrGiveUp();
      return;
    }

    final itemContext = _selectedItemKey.currentContext;
    if (itemContext == null) {
      final position = _scrollController.position;
      final estimatedOffset = _listTopPadding +
          index * _estimatedItemHeight -
          (position.viewportDimension - _estimatedItemHeight) / 2;
      final target = estimatedOffset.clamp(0.0, position.maxScrollExtent);
      if ((position.pixels - target).abs() > 1) {
        _programmaticScroll = true;
        _scrollController.jumpTo(target);
        _programmaticScroll = false;
      }
      _retryLayoutOrGiveUp();
      return;
    }

    _programmaticScroll = true;
    Scrollable.ensureVisible(
      itemContext,
      alignment: 0.5,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    ).whenComplete(() {
      _programmaticScroll = false;
    });
    _locateSettled = true;
  }

  void _retryLayoutOrGiveUp() {
    _layoutAttempts += 1;
    if (_layoutAttempts >= _maxLayoutAttempts) {
      _locateSettled = true;
      return;
    }
    _scheduleLocate();
  }

  @override
  void dispose() {
    viewModel.removeListener(_onViewModelChanged);
    _tabController
      ..removeListener(_onTabChanged)
      ..dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _addSource(BuildContext context) async {
    final nameController = TextEditingController();
    final apiController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('添加采集源'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                decoration: const InputDecoration(labelText: '名称'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: apiController,
                decoration: const InputDecoration(
                  labelText: '接口地址',
                  hintText: 'https://example.com/api.php/provide/vod/',
                ),
                keyboardType: TextInputType.url,
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('添加')),
          ],
        );
      },
    );
    if (confirmed == true) {
      await viewModel.addCustom(
          name: nameController.text, api: apiController.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final currentKey = viewModel.current?.key;
        final syncListId = _pendingListId ?? viewModel.activeListId;
        final activeIndex =
            viewModel.lists.indexWhere((item) => item.id == syncListId);
        if (activeIndex >= 0 &&
            !_tabController.indexIsChanging &&
            _tabController.index != activeIndex) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _tabController.index == activeIndex) return;
            _programmaticTabChange = true;
            _tabController.animateTo(activeIndex);
          });
        }
        if (viewModel.message != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final message = viewModel.message;
            if (message == null || !context.mounted) return;
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(message)));
            viewModel.message = null;
          });
        }
        return Scaffold(
          appBar: AppBar(
            title: const Row(
              children: [
                Text('数据源'),
                SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '部分链接可能需挂🪜访问',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: Colors.white54,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            bottom: TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                for (final list in viewModel.lists) Tab(text: list.name),
              ],
            ),
            actions: [
              IconButton(
                tooltip: '刷新当前源列表并检测可用性与延迟',
                onPressed:
                    viewModel.refreshing ? null : viewModel.refreshRemote,
                icon: viewModel.refreshing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () => _addSource(context),
            icon: const Icon(Icons.add),
            label: const Text('添加源'),
          ),
          body: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (_locateSettled || _programmaticScroll) return false;
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _locateSettled = true;
              }
              return false;
            },
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
              itemCount: viewModel.sources.length,
              itemBuilder: (context, index) {
                final source = viewModel.sources[index];
                return _SourceTile(
                  key: source.key == currentKey ? _selectedItemKey : null,
                  source: source,
                  title: viewModel.displayNameOf(source),
                  unavailable: viewModel.isUnavailable(source),
                  probing: viewModel.isProbing(source),
                  latencyMs: viewModel.latencyMsOf(source),
                  selected: source.key == currentKey,
                  onTap: () => viewModel.select(source),
                  onDelete: source.custom
                      ? () => viewModel.removeCustom(source)
                      : null,
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    super.key,
    required this.source,
    required this.title,
    required this.unavailable,
    required this.probing,
    required this.latencyMs,
    required this.selected,
    required this.onTap,
    this.onDelete,
  });

  final MediaSource source;
  final String title;
  final bool unavailable;
  final bool probing;
  final int? latencyMs;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  String? get _latencyLabel {
    if (probing) return '检测中';
    if (unavailable || latencyMs == null) return null;
    final ms = latencyMs!;
    if (ms >= 1000) {
      final seconds = ms / 1000;
      final text = seconds >= 10
          ? seconds.toStringAsFixed(0)
          : seconds.toStringAsFixed(1);
      return '$text s';
    }
    return '$ms ms';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = source.isSupported
        ? (source.isHuangguo ? '黄果接口 · 需签名' : '采集站 JSON')
        : '当前版本暂不支持该爬虫源';
    final titleColor =
        unavailable ? scheme.onSurface.withValues(alpha: 0.55) : null;
    final latency = _latencyLabel;
    final latencyColor = probing
        ? scheme.onSurface.withValues(alpha: 0.55)
        : _latencyColor(scheme);
    return ListTile(
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        color: selected ? scheme.primary : null,
      ),
      title: Text(title,
          style: titleColor == null ? null : TextStyle(color: titleColor)),
      subtitle: Text('$subtitle\n${source.api}',
          maxLines: 2, overflow: TextOverflow.ellipsis),
      isThreeLine: true,
      enabled: source.isSupported,
      selected: selected,
      onTap: source.isSupported ? onTap : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (latency != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                latency,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: latencyColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (onDelete != null)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: onDelete,
            ),
        ],
      ),
    );
  }

  Color? _latencyColor(ColorScheme scheme) {
    final ms = latencyMs;
    if (ms == null) return scheme.onSurface.withValues(alpha: 0.7);
    if (ms < 500) return const Color(0xFF7DDEA0);
    if (ms < 1500) return scheme.onSurface.withValues(alpha: 0.75);
    return const Color(0xFFE6B067);
  }
}
