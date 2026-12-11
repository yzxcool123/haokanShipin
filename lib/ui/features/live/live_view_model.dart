import 'package:flutter/foundation.dart';

import '../../../data/repositories/live_repository.dart';
import '../../../data/services/live_reachability_probe.dart';
import '../../../domain/models/live_channel.dart';

class LiveViewModel extends ChangeNotifier {
  LiveViewModel({required LiveRepository repository}) : _repository = repository {
    _repository.addListener(_onRepoChanged);
  }

  static const allGroup = '全部';
  static const favGroup = '收藏';

  final LiveRepository _repository;

  String _selectedGroup = allGroup;
  String _keyword = '';

  LiveRepository get repository => _repository;

  bool get loading => _repository.loading && !_repository.hasCache;
  bool get refreshing => _repository.loading && _repository.hasCache;
  String? get error =>
      _repository.channels.isEmpty ? _repository.error : null;
  String? get softError =>
      _repository.channels.isNotEmpty ? _repository.error : null;

  bool get probing => _repository.probing;
  int get probeDone => _repository.probeDone;
  int get probeTotal => _repository.probeTotal;
  int get availableCount => _repository.availableCount;
  int get unavailableCount => _repository.unavailableCount;

  String get selectedGroup => _selectedGroup;
  String get keyword => _keyword;

  List<String> get groupTabs {
    final tabs = <String>[allGroup, favGroup, ..._repository.groups];
    return tabs;
  }

  List<LiveChannel> get visibleChannels {
    final keyword = _keyword.trim().toLowerCase();
    Iterable<LiveChannel> list = _repository.channels;

    if (_selectedGroup == favGroup) {
      list = list.where((c) => _repository.isFavorite(c.id));
    } else if (_selectedGroup != allGroup) {
      list = list.where((c) => c.group == _selectedGroup);
    }

    if (keyword.isNotEmpty) {
      list = list.where((c) {
        final hay = '${c.name} ${c.group}'.toLowerCase();
        return hay.contains(keyword);
      });
    }
    return List.unmodifiable(list.toList(growable: false));
  }

  int get favoriteCount => _repository.favorites.length;

  int get channelCount => _repository.channels.length;

  LiveProbeResult probeOf(LiveChannel channel) =>
      _repository.probeOf(channel.id);

  bool isUnavailable(LiveChannel channel) =>
      _repository.isUnavailable(channel.id);

  Future<void> load() => _repository.ensureLoaded();

  Future<void> refresh() => _repository.refresh();

  void selectGroup(String group) {
    if (_selectedGroup == group) return;
    _selectedGroup = group;
    notifyListeners();
  }

  void onKeywordChanged(String value) {
    if (_keyword == value) return;
    _keyword = value;
    notifyListeners();
  }

  Future<bool> toggleFavorite(LiveChannel channel) {
    return _repository.toggleFavorite(channel.id);
  }

  bool isFavorite(LiveChannel channel) => _repository.isFavorite(channel.id);

  void _onRepoChanged() => notifyListeners();

  @override
  void dispose() {
    _repository.removeListener(_onRepoChanged);
    super.dispose();
  }
}
