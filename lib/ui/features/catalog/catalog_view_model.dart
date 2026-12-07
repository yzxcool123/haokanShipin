import 'package:flutter/foundation.dart';

import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/source_repository.dart';
import '../../../domain/models/category.dart';
import '../../../domain/models/media_source.dart';
import '../../../domain/models/vod_item.dart';

/// 单个分类页的列表状态。Widget 可销毁复用，数据留在 ViewModel。
class CategoryPaneState {
  List<VodItem> items = const [];
  bool loading = false;
  bool refreshing = false;
  bool loadingMore = false;
  String? error;
  int page = 1;
  int pageCount = 1;
  int generation = 0;
}

class CatalogViewModel extends ChangeNotifier {
  CatalogViewModel({
    required CatalogRepository catalogRepository,
    required SourceRepository sourceRepository,
  })  : _catalogRepository = catalogRepository,
        _sourceRepository = sourceRepository {
    _sourceFingerprint = _fingerprint(_sourceRepository.current);
    _sourceRepository.addListener(_onSourceChanged);
    _restoreSelectedCategory();
  }

  final CatalogRepository _catalogRepository;
  final SourceRepository _sourceRepository;
  String? _sourceFingerprint;
  int _bootstrapGeneration = 0;
  bool _disposed = false;

  /// categoryId -> 状态；`null` 表示「推荐」。
  final Map<String?, CategoryPaneState> _panes = {};

  List<VodCategory> categories = const [];
  String? selectedCategoryId;
  bool bootstrapping = false;
  String? bootstrapError;

  MediaSource? get source => _sourceRepository.current;

  String get sourceDisplayName {
    final current = source;
    if (current == null) return '未选择源';
    return _sourceRepository.displayNameOf(current);
  }

  bool get isCurrentUnavailable {
    final current = source;
    if (current == null) return false;
    return _sourceRepository.availabilityOf(current.key) ==
        SourceAvailability.unavailable;
  }

  /// PageView 页数：推荐 + 各分类。
  int get pageCount => 1 + categories.length;

  String? categoryIdAt(int index) {
    if (index <= 0) return null;
    final i = index - 1;
    if (i < 0 || i >= categories.length) return null;
    return categories[i].id;
  }

  int indexOfCategory(String? categoryId) {
    if (categoryId == null) return 0;
    final i = categories.indexWhere((c) => c.id == categoryId);
    return i < 0 ? 0 : i + 1;
  }

  CategoryPaneState paneOf(String? categoryId) {
    return _panes.putIfAbsent(categoryId, CategoryPaneState.new);
  }

  /// 当前选中分类是否在刷新（顶部细进度条）。
  bool get refreshing {
    final pane = _panes[selectedCategoryId];
    return pane != null && pane.refreshing && pane.items.isNotEmpty;
  }

  /// 冷启动 / 切源：拉分类栏，并确保选中分类有数据。
  Future<void> load({bool reset = true}) async {
    final generation = ++_bootstrapGeneration;
    final sourceKey = source?.key;
    var categoryId = selectedCategoryId;

    if (reset) {
      bootstrapError = null;
      var shownCache = false;
      if (sourceKey != null) {
        final cachedCats = _catalogRepository.cachedCategories(sourceKey);
        if (cachedCats != null && cachedCats.isNotEmpty) {
          categories = cachedCats;
          if (_dropInvalidCategory()) {
            categoryId = selectedCategoryId;
          }
        }
        final pane = paneOf(categoryId);
        final cachedPage = _catalogRepository.cachedFirstPage(
          sourceKey: sourceKey,
          categoryId: categoryId,
        );
        if (cachedPage != null && cachedPage.list.isNotEmpty) {
          pane.items = cachedPage.list;
          pane.page = cachedPage.page;
          pane.pageCount = cachedPage.pageCount;
          pane.error = null;
          shownCache = true;
        }
      }
      bootstrapping = !shownCache && categories.isEmpty;
      final pane = paneOf(categoryId);
      if (!shownCache && pane.items.isEmpty) {
        pane.loading = true;
      }
      pane.refreshing = true;
      _notify();
    }

    try {
      if (reset) {
        try {
          final cats = await _catalogRepository.categories();
          if (_isBootstrapStale(generation)) return;
          categories = cats;
          if (sourceKey != null && cats.isNotEmpty) {
            await _catalogRepository.saveCategories(sourceKey, cats);
          }
          if (_dropInvalidCategory()) {
            categoryId = selectedCategoryId;
          }
        } catch (_) {
          if (_isBootstrapStale(generation)) return;
          if (categories.isEmpty) categories = const [];
        }
      }
      bootstrapping = false;
      _notify();
      await _loadPane(categoryId, reset: true);
      if (_isBootstrapStale(generation)) return;
      _prefetchNeighbors(categoryId);
    } catch (e) {
      if (_isBootstrapStale(generation)) return;
      if (categories.isEmpty && paneOf(categoryId).items.isEmpty) {
        bootstrapError = e.toString();
      }
    }
    if (_isBootstrapStale(generation)) return;
    bootstrapping = false;
    _notify();
  }

  /// 只更新选中 tab（滑动过程中），不发请求。
  void highlightCategory(String? id) {
    if (selectedCategoryId == id) return;
    selectedCategoryId = id;
    _notify();
  }

  /// 点 tab / 滑停后：记住选择，加载当前页，预取相邻页。
  Future<void> selectCategory(
    String? id, {
    bool persist = true,
    bool load = true,
  }) async {
    if (selectedCategoryId != id) {
      selectedCategoryId = id;
      _notify();
    }
    if (persist) {
      final sourceKey = source?.key;
      if (sourceKey != null) {
        await _catalogRepository.saveSelectedCategoryId(sourceKey, id);
      }
    }
    if (!load) return;
    await ensureLoaded(id);
    _prefetchNeighbors(id);
  }

  /// 仅在尚无数据且未在加载时拉取第一页。
  Future<void> ensureLoaded(String? categoryId) {
    final pane = paneOf(categoryId);
    if (pane.items.isNotEmpty || pane.loading || pane.refreshing) {
      return Future.value();
    }
    return _loadPane(categoryId, reset: true);
  }

  /// 下拉刷新某一分类页。
  Future<void> refreshCategory(String? categoryId) {
    return _loadPane(categoryId, reset: true);
  }

  Future<void> loadMore(String? categoryId) async {
    if (categoryId != selectedCategoryId) return;
    final pane = paneOf(categoryId);
    if (pane.loading ||
        pane.refreshing ||
        pane.loadingMore ||
        pane.page >= pane.pageCount ||
        _disposed) {
      return;
    }
    pane.loadingMore = true;
    _notify();
    final generation = ++pane.generation;
    try {
      final next = pane.page + 1;
      final result = await _catalogRepository.list(
        page: next,
        categoryId: categoryId,
      );
      if (_isPaneStale(categoryId, generation)) return;
      pane.items = [...pane.items, ...result.list];
      pane.page = result.page;
      pane.pageCount = result.pageCount;
    } catch (e) {
      if (_isPaneStale(categoryId, generation)) return;
      pane.error = e.toString();
    }
    if (_isPaneStale(categoryId, generation)) return;
    pane.loadingMore = false;
    _notify();
  }

  Future<void> _loadPane(String? categoryId, {required bool reset}) async {
    final pane = paneOf(categoryId);
    final generation = ++pane.generation;
    final sourceKey = source?.key;

    if (reset) {
      pane.error = null;
      pane.page = 1;
      var shownCache = pane.items.isNotEmpty;
      if (!shownCache && sourceKey != null) {
        final cachedPage = _catalogRepository.cachedFirstPage(
          sourceKey: sourceKey,
          categoryId: categoryId,
        );
        if (cachedPage != null && cachedPage.list.isNotEmpty) {
          pane.items = cachedPage.list;
          pane.page = cachedPage.page;
          pane.pageCount = cachedPage.pageCount;
          shownCache = true;
        } else {
          pane.items = const [];
        }
      } else if (!shownCache) {
        pane.items = const [];
      }
      pane.loading = !shownCache;
      pane.refreshing = true;
      _notify();
    }

    try {
      final result = await _catalogRepository.list(
        page: 1,
        categoryId: categoryId,
      );
      if (_isPaneStale(categoryId, generation)) return;
      pane.items = result.list;
      pane.page = result.page;
      pane.pageCount = result.pageCount;
      pane.error = null;
      if (sourceKey != null) {
        await _catalogRepository.saveFirstPage(
          sourceKey: sourceKey,
          categoryId: categoryId,
          page: result,
        );
      }
    } catch (e) {
      if (_isPaneStale(categoryId, generation)) return;
      if (pane.items.isEmpty) {
        pane.error = e.toString();
      }
    }
    if (_isPaneStale(categoryId, generation)) return;
    pane.loading = false;
    pane.refreshing = false;
    _notify();
  }

  void _prefetchNeighbors(String? categoryId) {
    final index = indexOfCategory(categoryId);
    if (index > 0) {
      final left = categoryIdAt(index - 1);
      final leftPane = paneOf(left);
      if (leftPane.items.isEmpty && !leftPane.loading && !leftPane.refreshing) {
        _loadPane(left, reset: true);
      }
    }
    if (index + 1 < pageCount) {
      final right = categoryIdAt(index + 1);
      final rightPane = paneOf(right);
      if (rightPane.items.isEmpty &&
          !rightPane.loading &&
          !rightPane.refreshing) {
        _loadPane(right, reset: true);
      }
    }
  }

  void _onSourceChanged() {
    if (_disposed) return;
    final fingerprint = _fingerprint(_sourceRepository.current);
    if (fingerprint == _sourceFingerprint) {
      // 可用性更新只刷新标题，不重新拉首页列表。
      _notify();
      return;
    }
    _sourceFingerprint = fingerprint;
    _bootstrapGeneration++;
    for (final pane in _panes.values) {
      pane.generation++;
    }
    _panes.clear();
    categories = const [];
    bootstrapError = null;
    bootstrapping = true;
    _restoreSelectedCategory();
    _notify();
    load();
  }

  void _restoreSelectedCategory() {
    final sourceKey = source?.key;
    if (sourceKey == null) {
      selectedCategoryId = null;
      return;
    }
    selectedCategoryId = _catalogRepository.selectedCategoryId(sourceKey);
  }

  /// 若记住的分类在当前源中已不存在，则回到「推荐」。
  bool _dropInvalidCategory() {
    final id = selectedCategoryId;
    if (id == null || categories.isEmpty) return false;
    if (categories.any((item) => item.id == id)) return false;
    selectedCategoryId = null;
    final sourceKey = source?.key;
    if (sourceKey != null) {
      _catalogRepository.saveSelectedCategoryId(sourceKey, null);
    }
    return true;
  }

  String _fingerprint(MediaSource? source) {
    if (source == null) return '';
    return '${source.key}|${source.api}|${source.type}';
  }

  bool _isBootstrapStale(int generation) =>
      _disposed || generation != _bootstrapGeneration;

  bool _isPaneStale(String? categoryId, int generation) {
    if (_disposed) return true;
    final pane = _panes[categoryId];
    if (pane == null) return true;
    return pane.generation != generation;
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _bootstrapGeneration++;
    for (final pane in _panes.values) {
      pane.generation++;
    }
    _sourceRepository.removeListener(_onSourceChanged);
    super.dispose();
  }
}
