import 'package:flutter_test/flutter_test.dart';
import 'package:haokan_shipin/data/services/m3u_live_parser.dart';

void main() {
  test('parses and merges multi-line channels', () {
    const text = '''
#EXTM3U
#EXTINF:-1 tvg-logo="https://example.com/a.png" group-title="央视频道",CCTV1
http://a.example/cctv1.m3u8
#EXTINF:-1 tvg-logo="https://example.com/a.png" group-title="央视频道",CCTV1
http://b.example/cctv1.m3u8
#EXTINF:-1 group-title="卫视频道",湖南卫视
http://c.example/hunan.m3u8
''';
    final playlist = const M3uLiveParser().parse(
      text,
      sourceUrl: 'http://example.com/list.m3u',
    );
    expect(playlist.channels, hasLength(2));
    expect(playlist.groups, ['央视频道', '卫视频道']);
    final cctv1 = playlist.channels.first;
    expect(cctv1.name, 'CCTV1');
    expect(cctv1.urls, hasLength(2));
    expect(cctv1.logo, 'https://example.com/a.png');
    expect(playlist.channels[1].name, '湖南卫视');
  });

  test('merges by tvg-id across same channel names', () {
    const text = '''
#EXTM3U
#EXTINF:-1 tvg-id="CCTV1" group-title="央视",CCTV-1 综合
http://a.example/1.m3u8
#EXTINF:-1 tvg-id="CCTV1" group-title="央视",CCTV-1 综合
http://b.example/2.m3u8
#EXTINF:-1 tvg-id="hnws" group-title="卫视",湖南卫视
http://c.example/hunan.m3u8
''';
    final playlist = const M3uLiveParser().parse(
      text,
      sourceUrl: 'https://example.com/live.m3u',
    );
    expect(playlist.channels, hasLength(2));
    expect(playlist.channels.first.id, 'tvg:CCTV1');
    expect(playlist.channels.first.urls, hasLength(2));
  });
}
