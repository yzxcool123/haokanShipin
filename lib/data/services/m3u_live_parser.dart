import '../../domain/models/live_channel.dart';

/// 解析 IPTV 常用的 `#EXTM3U` 列表：同名同分组合并多线路。
class M3uLiveParser {
  const M3uLiveParser();

  LivePlaylist parse(String text, {required String sourceUrl}) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final ordered = <String>[];
    final byId = <String, _Draft>{};
    final groupOrder = <String>[];
    final seenGroups = <String>{};

    _Draft? pending;
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXTINF:')) {
        pending = _parseExtInf(line);
        continue;
      }
      if (line.startsWith('#')) continue;
      if (pending == null) continue;

      final url = line;
      final group = pending.group.isEmpty ? '未分组' : pending.group;
      final name = pending.name.isEmpty ? '未命名频道' : pending.name;
      // 优先用 tvg-id 归并多线路（m3u-auto 等同台同 id）；否则回退到 分组|名称。
      final id = pending.tvgId.isNotEmpty
          ? 'tvg:${pending.tvgId}'
          : channelIdFor(group: group, name: name);

      final existing = byId[id];
      if (existing == null) {
        byId[id] = _Draft(
          id: id,
          name: name,
          group: group,
          logo: pending.logo,
          urls: [url],
        );
        ordered.add(id);
        if (seenGroups.add(group)) groupOrder.add(group);
      } else {
        if (!existing.urls.contains(url)) {
          existing.urls.add(url);
        }
        if (existing.logo.isEmpty && pending.logo.isNotEmpty) {
          existing.logo = pending.logo;
        }
      }
      pending = null;
    }

    final channels = <LiveChannel>[
      for (final id in ordered)
        LiveChannel(
          id: byId[id]!.id,
          name: byId[id]!.name,
          group: byId[id]!.group,
          logo: byId[id]!.logo,
          urls: List.unmodifiable(byId[id]!.urls),
        ),
    ];

    return LivePlaylist(
      sourceUrl: sourceUrl,
      channels: List.unmodifiable(channels),
      groups: List.unmodifiable(groupOrder),
      fetchedAt: DateTime.now(),
    );
  }

  static String channelIdFor({required String group, required String name}) {
    return '${group.trim()}|${name.trim()}';
  }

  static _Draft _parseExtInf(String line) {
    final comma = line.indexOf(',');
    final meta = comma >= 0 ? line.substring(0, comma) : line;
    final name = comma >= 0 ? line.substring(comma + 1).trim() : '';
    return _Draft(
      id: '',
      name: name,
      group: _attr(meta, 'group-title'),
      logo: _attr(meta, 'tvg-logo'),
      tvgId: _attr(meta, 'tvg-id'),
      urls: [],
    );
  }

  static String _attr(String meta, String key) {
    final pattern = RegExp('$key="([^"]*)"', caseSensitive: false);
    final match = pattern.firstMatch(meta);
    return match?.group(1)?.trim() ?? '';
  }
}

class _Draft {
  _Draft({
    required this.id,
    required this.name,
    required this.group,
    required this.logo,
    required this.urls,
    this.tvgId = '',
  });

  final String id;
  final String name;
  final String group;
  final String tvgId;
  String logo;
  final List<String> urls;
}
