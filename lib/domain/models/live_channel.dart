class LiveChannel {
  const LiveChannel({
    required this.id,
    required this.name,
    required this.group,
    required this.urls,
    this.logo = '',
  });

  final String id;
  final String name;
  final String group;
  final List<String> urls;
  final String logo;

  String get key => id;

  bool get hasLogo => logo.trim().isNotEmpty;

  int get lineCount => urls.length;

  String lineLabel(int index) {
    if (urls.isEmpty) return '无线路';
    final i = index.clamp(0, urls.length - 1);
    if (urls.length == 1) return '线路 1';
    return '线路 ${i + 1}';
  }

  LiveChannel copyWith({
    String? id,
    String? name,
    String? group,
    List<String>? urls,
    String? logo,
  }) {
    return LiveChannel(
      id: id ?? this.id,
      name: name ?? this.name,
      group: group ?? this.group,
      urls: urls ?? this.urls,
      logo: logo ?? this.logo,
    );
  }
}

class LivePlaylist {
  const LivePlaylist({
    required this.sourceUrl,
    required this.channels,
    required this.groups,
    this.fetchedAt,
  });

  final String sourceUrl;
  final List<LiveChannel> channels;
  final List<String> groups;
  final DateTime? fetchedAt;

  static const empty = LivePlaylist(
    sourceUrl: '',
    channels: [],
    groups: [],
  );

  bool get isEmpty => channels.isEmpty;

  LiveChannel? findById(String id) {
    for (final channel in channels) {
      if (channel.id == id) return channel;
    }
    return null;
  }
}

class LivePlayerArgs {
  const LivePlayerArgs({
    required this.channelId,
    this.initialLine = 0,
  });

  final String channelId;
  final int initialLine;
}
