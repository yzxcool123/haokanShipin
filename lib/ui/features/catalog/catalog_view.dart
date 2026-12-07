import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../domain/models/vod_item.dart';
import '../../core/widgets/cover_hero.dart';
import '../../core/widgets/cover_image.dart';
import '../../core/widgets/status_views.dart';
import '../../core/widgets/vod_card.dart';
import 'catalog_view_model.dart';

class CatalogView extends StatefulWidget {
  const CatalogView({super.key, required this.viewModel});

  final CatalogViewModel viewModel;

  @override
  State<CatalogView> createState() => _CatalogViewState();
}

class _CatalogViewState extends State<CatalogView> {
  final _categoryScrollController = ScrollController();
  final _recommendKey = GlobalKey();
  final _categoryKeys = <String, GlobalKey>{};
  PageController? _pageController;
  String? _centeredToken;
  bool _animateNextCenter = false;
  bool _pageAnimating = false;
  bool _selectionFromPage = false;
  int? _lastSyncedIndex;
  String? _lastSourceKey;
  int _lastCategoryCount = -1;

  @override
  void initState() {
    super.initState();
    widget.viewModel.addListener(_onViewModelChanged);
    widget.viewModel.load();
    _syncPageController(jump: true);
  }

  @override
  void didUpdateWidget(covariant CatalogView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      oldWidget.viewModel.removeListener(_onViewModelChanged);
      widget.viewModel.addListener(_onViewModelChanged);
      _centeredToken = null;
      _lastSyncedIndex = null;
      _lastSourceKey = null;
      _lastCategoryCount = -1;
      _syncPageController(jump: true);
    }
  }

  @override
  void dispose() {
    widget.viewModel.removeListener(_onViewModelChanged);
    _pageController?.dispose();
    _categoryScrollController.dispose();
    super.dispose();
  }

  void _onViewModelChanged() {
    _syncPageController(jump: false);
  }

  void _syncPageController({required bool jump}) {
    final vm = widget.viewModel;
    final count = vm.pageCount;
    if (count <= 0) return;

    final sourceKey = vm.source?.key;
    final selectedIndex =
        vm.indexOfCategory(vm.selectedCategoryId).clamp(0, count - 1);
    final sourceChanged = sourceKey != _lastSourceKey;
    final countChanged = count != _lastCategoryCount;
    _lastSourceKey = sourceKey;
    _lastCategoryCount = count;

    final controller = _pageController;
    if (controller == null || countChanged || sourceChanged) {
      controller?.dispose();
      _pageController = PageController(initialPage: selectedIndex);
      _lastSyncedIndex = selectedIndex;
      if (mounted) setState(() {});
      return;
    }

    if (_pageAnimating || _selectionFromPage) {
      _lastSyncedIndex = selectedIndex;
      return;
    }
    if (_lastSyncedIndex == selectedIndex) return;
    if (controller.hasClients) {
      final current = controller.page?.round() ?? controller.initialPage;
      if (current == selectedIndex) {
        _lastSyncedIndex = selectedIndex;
        return;
      }
    }

    // 切源 / 无效分类回退等外部变更：无动画对齐到选中页。
    _lastSyncedIndex = selectedIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pageController != controller) return;
      if (controller.hasClients) {
        controller.jumpToPage(selectedIndex);
      }
    });
  }

  GlobalKey _keyFor(String? categoryId) {
    if (categoryId == null) return _recommendKey;
    return _categoryKeys.putIfAbsent(categoryId, GlobalKey.new);
  }

  void _maybeCenterSelected(CatalogViewModel vm) {
    if (vm.categories.isEmpty) return;
    final token = '${vm.source?.key ?? ''}|${vm.selectedCategoryId ?? ''}';
    if (token == _centeredToken) return;
    _centeredToken = token;
    final animate = _animateNextCenter;
    _animateNextCenter = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _centerSelected(vm.selectedCategoryId, animate: animate);
    });
  }

  void _centerSelected(String? selectedId,
      {required bool animate, int attempt = 0}) {
    if (!mounted) return;
    final itemContext = _keyFor(selectedId).currentContext;
    if (itemContext == null || !_categoryScrollController.hasClients) {
      if (attempt < 8) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _centerSelected(selectedId, animate: animate, attempt: attempt + 1);
        });
      }
      return;
    }
    Scrollable.ensureVisible(
      itemContext,
      alignment: 0.5,
      duration: animate ? const Duration(milliseconds: 280) : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _onSelectCategory(String? id) async {
    final vm = widget.viewModel;
    if (vm.selectedCategoryId == id) {
      _centerSelected(id, animate: true);
      return;
    }
    _animateNextCenter = true;
    final index = vm.indexOfCategory(id);
    final controller = _pageController;
    if (controller != null && controller.hasClients) {
      _pageAnimating = true;
      _lastSyncedIndex = index;
      vm.highlightCategory(id);
      await controller.animateToPage(
        index,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
      if (!mounted) return;
      _pageAnimating = false;
    }
    await vm.selectCategory(id);
  }

  void _onPageChanged(int index) {
    final vm = widget.viewModel;
    final id = vm.categoryIdAt(index);
    _lastSyncedIndex = index;
    if (vm.selectedCategoryId == id) return;
    _animateNextCenter = true;
    // 滑动过程只高亮 tab，等 ScrollEnd 再加载，避免快滑连发请求。
    _selectionFromPage = true;
    vm.highlightCategory(id);
    _selectionFromPage = false;
  }

  void _onPageScrollEnd() {
    final controller = _pageController;
    if (controller == null || !controller.hasClients) return;
    final page = controller.page;
    if (page == null) return;
    if ((page - page.round()).abs() > 0.01) return;
    final id = widget.viewModel.categoryIdAt(page.round());
    widget.viewModel.selectCategory(id);
  }

  void _openDetail(VodItem item) {
    openDetail(
      context,
      CoverHeroInfo(
        sourceKey: item.sourceKey,
        id: item.id,
        name: item.name,
        pic: item.pic,
        remarks: item.remarks,
        typeName: item.typeName,
        scope: 'catalog',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vm = widget.viewModel;
    return Scaffold(
      appBar: AppBar(
        title: const Text('影视'),
        actions: [
          ListenableBuilder(
            listenable: vm,
            builder: (context, _) {
              final sourceStyle = vm.isCurrentUnavailable
                  ? TextStyle(
                      color: Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.55),
                    )
                  : null;
              return TextButton(
                onPressed: () => context.push('/sources'),
                child: Text(
                  vm.sourceDisplayName,
                  overflow: TextOverflow.ellipsis,
                  style: sourceStyle,
                ),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          ListenableBuilder(
            listenable: vm,
            builder: (context, _) {
              _maybeCenterSelected(vm);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 2,
                    child: vm.refreshing
                        ? const LinearProgressIndicator(minHeight: 2)
                        : null,
                  ),
                  if (vm.categories.isNotEmpty) _categoryBar(vm),
                ],
              );
            },
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: vm,
              builder: (context, _) {
                if (vm.bootstrapping && vm.categories.isEmpty) {
                  return const LoadingView();
                }
                if (vm.bootstrapError != null &&
                    vm.categories.isEmpty &&
                    vm.paneOf(null).items.isEmpty) {
                  return ErrorView(
                    message: vm.bootstrapError!,
                    onRetry: vm.load,
                  );
                }
                final controller = _pageController;
                if (controller == null) {
                  return const LoadingView();
                }
                return NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    if (notification.depth == 0 &&
                        notification is ScrollEndNotification) {
                      _onPageScrollEnd();
                    }
                    return false;
                  },
                  child: PageView.custom(
                    controller: controller,
                    allowImplicitScrolling: true,
                    padEnds: false,
                    onPageChanged: _onPageChanged,
                    childrenDelegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final categoryId = vm.categoryIdAt(index);
                        return _CatalogPane(
                          key: ValueKey('pane_${categoryId ?? 'recommend'}'),
                          viewModel: vm,
                          categoryId: categoryId,
                          onOpen: _openDetail,
                        );
                      },
                      childCount: vm.pageCount,
                      addAutomaticKeepAlives: false,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _categoryBar(CatalogViewModel vm) {
    return SizedBox(
      height: 48,
      child: SingleChildScrollView(
        controller: _categoryScrollController,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            _CategoryTab(
              key: _keyFor(null),
              label: '推荐',
              selected: vm.selectedCategoryId == null,
              onTap: () => _onSelectCategory(null),
            ),
            for (final category in vm.categories)
              _CategoryTab(
                key: _keyFor(category.id),
                label: category.name,
                selected: vm.selectedCategoryId == category.id,
                onTap: () => _onSelectCategory(category.id),
              ),
          ],
        ),
      ),
    );
  }
}

class _CatalogPane extends StatefulWidget {
  const _CatalogPane({
    super.key,
    required this.viewModel,
    required this.categoryId,
    required this.onOpen,
  });

  final CatalogViewModel viewModel;
  final String? categoryId;
  final void Function(VodItem item) onOpen;

  @override
  State<_CatalogPane> createState() => _CatalogPaneState();
}

class _CatalogPaneState extends State<_CatalogPane> {
  late List<VodItem> _items;
  late bool _loading;
  late bool _loadingMore;
  String? _error;

  @override
  void initState() {
    super.initState();
    _copy(widget.viewModel.paneOf(widget.categoryId));
    widget.viewModel.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant _CatalogPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel ||
        oldWidget.categoryId != widget.categoryId) {
      oldWidget.viewModel.removeListener(_onChanged);
      _copy(widget.viewModel.paneOf(widget.categoryId));
      widget.viewModel.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    widget.viewModel.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final pane = widget.viewModel.paneOf(widget.categoryId);
    if (identical(_items, pane.items) &&
        _loading == pane.loading &&
        _loadingMore == pane.loadingMore &&
        _error == pane.error) {
      return;
    }
    setState(() => _copy(pane));
  }

  void _copy(CategoryPaneState pane) {
    _items = pane.items;
    _loading = pane.loading;
    _loadingMore = pane.loadingMore;
    _error = pane.error;
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollUpdateNotification ||
        notification is OverscrollNotification) {
      final metrics = notification.metrics;
      if (metrics.extentAfter < 600) {
        widget.viewModel.loadMore(widget.categoryId);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _items.isEmpty) {
      return const LoadingView();
    }
    if (_error != null && _items.isEmpty) {
      return ErrorView(
        message: _error!,
        onRetry: () => widget.viewModel.refreshCategory(widget.categoryId),
      );
    }
    if (_items.isEmpty) {
      return const EmptyView(message: '当前源没有列表数据');
    }
    final cacheWidth = CoverImage.cacheWidthForGrid(context);
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: RefreshIndicator(
        onRefresh: () => widget.viewModel.refreshCategory(widget.categoryId),
        child: GridView.builder(
          key: PageStorageKey<String>(
            'catalog_grid_${widget.viewModel.source?.key ?? ''}_${widget.categoryId ?? 'recommend'}',
          ),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          addAutomaticKeepAlives: false,
          addSemanticIndexes: false,
          cacheExtent: 400,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 12,
            crossAxisSpacing: 10,
            childAspectRatio: 0.58,
          ),
          itemCount: _items.length + (_loadingMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _items.length) {
              return const Center(child: CircularProgressIndicator());
            }
            final item = _items[index];
            return VodCard(
              key: ValueKey('${item.sourceKey}_${item.id}'),
              item: item,
              cacheWidth: cacheWidth,
              heroScope: 'catalog',
              onTap: () => widget.onOpen(item),
            );
          },
        ),
      ),
    );
  }
}

class _CategoryTab extends StatelessWidget {
  const _CategoryTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Center(
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            style: TextStyle(
              fontSize: selected ? 18 : 15,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
              height: 1.2,
              color: onSurface.withValues(alpha: selected ? 1 : 0.55),
            ),
            child: Text(label),
          ),
        ),
      ),
    );
  }
}
