/// 判断播放地址是视频直链还是网页，只用于失败提示，不解析网页取流。
enum PlayUrlKind {
  media,
  webpage,
  webpageMaybe,
  unknown,
}

const kWebpagePlayLineMessage = '这条线路是网页地址，不是可播放的视频地址，请换其他线路试试';

const _mediaExtensions = [
  '.m3u8',
  '.m3u',
  '.mp4',
  '.mkv',
  '.mov',
  '.avi',
  '.flv',
  '.webm',
  '.m4v',
  '.mpd',
  '.ts',
];

const _webpageExtensions = [
  '.html',
  '.htm',
  '.shtml',
];

/// 可能是网页，也可能是输出直链的接口，失败后再当网页提示。
const _maybeWebpageExtensions = [
  '.php',
  '.asp',
  '.aspx',
  '.jsp',
];

const _webpageHosts = [
  'iqiyi.com',
  'iq.com',
  'youku.com',
  'v.qq.com',
  'mgtv.com',
  'bilibili.com',
  'b23.tv',
  'tv.sohu.com',
  'film.sohu.com',
  'le.com',
  'tudou.com',
  'acfun.cn',
  'ixigua.com',
  'miguvideo.com',
  '1905.com',
];

bool isHuangguoSource({String? sourceKey, String? sourceName}) {
  final key = (sourceKey ?? '').toLowerCase();
  final name = sourceName ?? '';
  return key.contains('huangguo') || name.contains('黄果');
}

PlayUrlKind classifyPlayUrl(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return PlayUrlKind.unknown;

  final uri = Uri.tryParse(raw);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return PlayUrlKind.unknown;
  }

  final path = uri.path.toLowerCase().replaceAll(RegExp(r'/+$'), '');
  if (_hasExtension(path, _mediaExtensions)) {
    return PlayUrlKind.media;
  }
  if (_hasExtension(path, _webpageExtensions) || _isWebpageHost(uri.host)) {
    return PlayUrlKind.webpage;
  }
  if (_hasExtension(path, _maybeWebpageExtensions)) {
    return PlayUrlKind.webpageMaybe;
  }
  return PlayUrlKind.unknown;
}

bool shouldExplainWebpagePlayUrl({
  required String url,
  bool isLocal = false,
  bool isHuangguo = false,
  String? lineName,
  bool allowLineNameHint = false,
  bool allowLikelyWebpage = false,
}) {
  if (isLocal || isHuangguo) return false;
  final kind = classifyPlayUrl(url);
  if (kind == PlayUrlKind.media) return false;
  if (kind == PlayUrlKind.webpage) return true;
  if (kind == PlayUrlKind.webpageMaybe) return allowLikelyWebpage;
  return allowLineNameHint && _lineNameSuggestsWebpage(lineName);
}

String playbackFailureMessage({
  required String url,
  bool isLocal = false,
  bool isHuangguo = false,
  String? lineName,
  Object? error,
}) {
  if (error is StateError && error.message == 'local-missing') {
    return '本地文件已丢失，请重新缓存或从已下载中删除';
  }
  if (shouldExplainWebpagePlayUrl(
    url: url,
    isLocal: isLocal,
    isHuangguo: isHuangguo,
    lineName: lineName,
    allowLineNameHint: true,
    allowLikelyWebpage: true,
  )) {
    return kWebpagePlayLineMessage;
  }
  return '播放失败，请稍后重试';
}

bool _lineNameSuggestsWebpage(String? lineName) {
  final line = (lineName ?? '').toLowerCase();
  if (line.isEmpty) return false;
  if (line.contains('m3u8') || line.contains('mp4')) return false;
  return line.contains('yun') ||
      line.contains('iframe') ||
      line.contains('html') ||
      line.contains('parse') ||
      line.contains('jiexi');
}

bool _hasExtension(String path, List<String> extensions) {
  for (final ext in extensions) {
    if (path.endsWith(ext)) return true;
    if (path.contains('$ext/')) return true;
  }
  return false;
}

bool _isWebpageHost(String host) {
  final value = host.toLowerCase();
  if (value.isEmpty) return false;
  for (final candidate in _webpageHosts) {
    if (value == candidate || value.endsWith('.$candidate')) return true;
  }
  return false;
}
