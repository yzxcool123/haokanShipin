class MediaSource {
  const MediaSource({
    required this.key,
    required this.name,
    required this.type,
    required this.api,
    this.searchable = true,
    this.custom = false,
  });

  final String key;
  final String name;
  final int type;
  final String api;
  final bool searchable;
  final bool custom;

  bool get isCms => type == 1;

  bool get isHuangguo {
    final keyLower = key.toLowerCase();
    final apiLower = api.toLowerCase();
    return keyLower.contains('huangguo') ||
        name.contains('黄果') ||
        apiLower.contains('huangguo');
  }

  bool get isSupported => isCms || isHuangguo;

  bool get isAdultMarked => name.startsWith('🔞');

  bool get isHealthyMarked => name.startsWith('🔵');

  bool get isStarMarked {
    final normalized = name.replaceAll('\uFE0F', '').trimRight();
    return normalized.endsWith('⭐') || normalized.endsWith('★');
  }

  bool get isHealthyPreferred =>
      isHealthyMarked && isStarMarked && isSupported;

  /// 健康模式的默认源：360资源。
  bool get isHealthyDefault {
    final normalized = name.replaceAll('\uFE0F', '');
    if (normalized.contains('360资源')) return true;
    return api.toLowerCase().contains('360zy.com');
  }

  bool get isVisibleInHealthyMode => !isAdultMarked && !isHuangguo;

  factory MediaSource.fromJson(
    Map<String, dynamic> json, {
    bool custom = false,
  }) {
    return MediaSource(
      key: '${json['key']}',
      name: '${json['name'] ?? json['key']}',
      type: int.tryParse('${json['type'] ?? 1}') ?? 1,
      api: '${json['api'] ?? ''}',
      searchable: json['searchable'] != 0 && json['searchable'] != false,
      custom: custom,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'type': type,
        'api': api,
        'searchable': searchable ? 1 : 0,
      };

  MediaSource copyWith({String? name, String? api}) {
    return MediaSource(
      key: key,
      name: name ?? this.name,
      type: type,
      api: api ?? this.api,
      searchable: searchable,
      custom: custom,
    );
  }
}
