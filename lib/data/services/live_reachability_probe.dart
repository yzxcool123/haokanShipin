import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'doh_resolver.dart';
import 'json_http.dart';

enum LiveReachability {
  unknown,
  up,
  down,
}

class LiveProbeResult {
  const LiveProbeResult({
    required this.status,
    this.okLines = const [],
  });

  final LiveReachability status;
  final List<int> okLines;

  static const unknown = LiveProbeResult(status: LiveReachability.unknown);

  bool get isUp => status == LiveReachability.up;
  bool get isDown => status == LiveReachability.down;

  int get bestLine => okLines.isEmpty ? 0 : okLines.first;
}

/// 探测直播 m3u8 是否真正拉得到（含跟随跳转后的连通性）。
class LiveReachabilityProbe {
  LiveReachabilityProbe({Dio? client}) : _client = client ?? _createClient();

  final Dio _client;

  static Dio _createClient() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        sendTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 5),
        headers: {
          'User-Agent': JsonHttp.defaultUa,
          'Accept': '*/*',
        },
        responseType: ResponseType.bytes,
        followRedirects: true,
        maxRedirects: 6,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.connectionFactory = DohResolver.instance.startConnect;
        client.connectionTimeout = const Duration(seconds: 3);
        return client;
      },
    );
    return dio;
  }

  Future<bool> probeUrl(String url, {CancelToken? cancelToken}) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return false;
    }
    try {
      var response = await _get(uri, cancelToken: cancelToken, withRange: true);
      // 部分源不支持 Range，再退回完整 GET（超时仍很短）。
      if ((response.statusCode ?? 0) == 416) {
        response = await _get(uri, cancelToken: cancelToken, withRange: false);
      }
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 400) return false;
      final raw = response.data ?? const <int>[];
      if (raw.isEmpty) {
        final ct = response.headers.value('content-type') ?? '';
        return ct.contains('mpegurl') || ct.contains('m3u8');
      }
      final head = utf8
          .decode(raw.take(96).toList(growable: false), allowMalformed: true)
          .trimLeft();
      if (head.startsWith('#EXT')) return true;
      final ct = response.headers.value('content-type') ?? '';
      return ct.contains('mpegurl') ||
          ct.contains('m3u8') ||
          ct.contains('octet-stream');
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Response<List<int>>> _get(
    Uri uri, {
    CancelToken? cancelToken,
    required bool withRange,
  }) {
    return _client.getUri<List<int>>(
      uri,
      cancelToken: cancelToken,
      options: Options(
        method: 'GET',
        headers: withRange ? const {'Range': 'bytes=0-2047'} : null,
        followRedirects: true,
        maxRedirects: 6,
        receiveDataWhenStatusError: true,
        responseType: ResponseType.bytes,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
  }

  /// 探测频道多线路：找到第一条可用即视为 up；全部失败为 down。
  Future<LiveProbeResult> probeChannelUrls(
    List<String> urls, {
    CancelToken? cancelToken,
  }) async {
    if (urls.isEmpty) {
      return const LiveProbeResult(status: LiveReachability.down);
    }
    final ok = <int>[];
    for (var i = 0; i < urls.length; i++) {
      final pass = await probeUrl(urls[i], cancelToken: cancelToken);
      if (pass) {
        ok.add(i);
        break;
      }
    }
    if (ok.isEmpty) {
      return const LiveProbeResult(status: LiveReachability.down);
    }
    return LiveProbeResult(status: LiveReachability.up, okLines: ok);
  }
}
