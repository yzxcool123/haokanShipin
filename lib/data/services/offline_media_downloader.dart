import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import '../../domain/models/playable.dart';
import 'json_http.dart';
import 'm3u8_playlist.dart';

class OfflineDownloadException implements Exception {
  const OfflineDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class OfflineDownloadResult {
  const OfflineDownloadResult({
    required this.localPath,
    required this.bytes,
  });

  final String localPath;
  final int bytes;
}

class OfflineDownloadProgress {
  const OfflineDownloadProgress({
    required this.progress,
    this.receivedBytes = 0,
    this.totalBytes = 0,
  });

  final double progress;
  final int receivedBytes;
  final int totalBytes;
}

class _HlsResource {
  const _HlsResource({
    required this.uri,
    required this.name,
    this.expectedLength = 0,
  });

  final Uri uri;
  final String name;
  final int expectedLength;
}

class _HlsResumeState {
  const _HlsResumeState({
    this.bandwidth = 0,
    this.width,
    this.height,
    this.mediaCount = 0,
  });

  final int bandwidth;
  final int? width;
  final int? height;
  final int mediaCount;

  Map<String, dynamic> toJson() => {
        'bandwidth': bandwidth,
        'width': width,
        'height': height,
        'mediaCount': mediaCount,
      };

  factory _HlsResumeState.fromJson(Map<String, dynamic> json) {
    return _HlsResumeState(
      bandwidth: _asInt(json['bandwidth']),
      width: _asNullableInt(json['width']),
      height: _asNullableInt(json['height']),
      mediaCount: _asInt(json['mediaCount']),
    );
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    return int.tryParse('$value') ?? 0;
  }

  static int? _asNullableInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    return int.tryParse('$value');
  }
}

/// 将在线播放地址缓存到本地目录，支持整文件和 HLS 分片，并尽量断点续传。
class OfflineMediaDownloader {
  OfflineMediaDownloader({Dio? client}) : _dio = client ?? _createClient();

  final Dio _dio;
  static const _maxSegmentConcurrency = 4;
  static const _minSegmentConcurrency = 2;
  int _segmentConcurrency = _maxSegmentConcurrency;
  static const _hlsStateName = 'hls_state.json';

  static Dio _createClient() {
    final dio = JsonHttp.createDefaultClient();
    dio.options.connectTimeout = const Duration(seconds: 15);
    dio.options.sendTimeout = const Duration(seconds: 30);
    dio.options.receiveTimeout = const Duration(seconds: 120);
    return dio;
  }

  /// 按同时进行的任务数收缩分片并发，避免多部下时连接数过高。
  void setActiveTaskCount(int count) {
    final tasks = count < 1 ? 1 : count;
    if (tasks <= 1) {
      _segmentConcurrency = _maxSegmentConcurrency;
    } else if (tasks == 2) {
      _segmentConcurrency = 3;
    } else {
      _segmentConcurrency = _minSegmentConcurrency;
    }
  }

  /// 统计可续传的已下载字节（不含封面和未完成的临时分片）。
  Future<int> existingBytes(Directory directory) async {
    return _mediaBytes(directory);
  }

  Future<OfflineDownloadResult> download({
    required Playable playable,
    required Directory directory,
    required CancelToken cancelToken,
    required void Function(OfflineDownloadProgress progress) onProgress,
  }) async {
    if (playable.url.isEmpty) {
      throw const OfflineDownloadException('没有可缓存的播放地址');
    }
    await directory.create(recursive: true);
    final existing = await _mediaBytes(directory);
    if (existing > 0) {
      onProgress(OfflineDownloadProgress(progress: 0, receivedBytes: existing));
    } else {
      onProgress(const OfflineDownloadProgress(progress: 0));
    }
    if (playable.isHls) {
      return _downloadHls(
        playlistUri: Uri.parse(playable.url),
        headers: playable.headers,
        directory: directory,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }
    return _downloadProgressiveOrHls(
      playable: playable,
      directory: directory,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  Future<OfflineDownloadResult> _downloadProgressiveOrHls({
    required Playable playable,
    required Directory directory,
    required CancelToken cancelToken,
    required void Function(OfflineDownloadProgress progress) onProgress,
  }) async {
    final uri = Uri.parse(playable.url);
    final dest = File('${directory.path}/video${_extensionOf(uri, '.mp4')}');
    final temp = File('${directory.path}/download.tmp');

    if (await dest.exists() && await dest.length() > 0) {
      final header = await _readPrefix(dest, 32);
      if (_looksLikePlaylist(header)) {
        final text = _decodePlaylist(Uint8List.fromList(await dest.readAsBytes()));
        await dest.delete();
        if (await temp.exists()) await temp.delete();
        return _downloadHlsFromText(
          text: text,
          playlistUri: uri,
          headers: playable.headers,
          directory: directory,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );
      }
      if (await temp.exists()) await temp.delete();
      onProgress(
        OfflineDownloadProgress(
          progress: 1,
          receivedBytes: await dest.length(),
          totalBytes: await dest.length(),
        ),
      );
      return OfflineDownloadResult(
        localPath: dest.path,
        bytes: await dest.length(),
      );
    }

    await _downloadToFile(
      uri,
      temp,
      headers: playable.headers,
      cancelToken: cancelToken,
      resume: true,
      onReceiveProgress: (received, total) {
        final receivedBytes = received < 0 ? 0 : received;
        final totalBytes = (total != null && total > 0) ? total : 0;
        onProgress(
          OfflineDownloadProgress(
            progress: totalBytes > 0
                ? (receivedBytes / totalBytes).clamp(0.0, 0.99)
                : 0,
            receivedBytes: receivedBytes,
            totalBytes: totalBytes,
          ),
        );
      },
    );
    final header = await _readPrefix(temp, 32);
    if (_looksLikePlaylist(header)) {
      final text = _decodePlaylist(Uint8List.fromList(await temp.readAsBytes()));
      await temp.delete();
      return _downloadHlsFromText(
        text: text,
        playlistUri: uri,
        headers: playable.headers,
        directory: directory,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }
    if (await dest.exists()) {
      await dest.delete();
    }
    await temp.rename(dest.path);
    onProgress(
      OfflineDownloadProgress(
        progress: 1,
        receivedBytes: await dest.length(),
        totalBytes: await dest.length(),
      ),
    );
    return OfflineDownloadResult(
      localPath: dest.path,
      bytes: await dest.length(),
    );
  }

  Future<OfflineDownloadResult> _downloadHls({
    required Uri playlistUri,
    required Map<String, String> headers,
    required Directory directory,
    required CancelToken cancelToken,
    required void Function(OfflineDownloadProgress progress) onProgress,
  }) async {
    final text = await _getPlaylistText(
      playlistUri,
      headers: headers,
      cancelToken: cancelToken,
    );
    return _downloadHlsFromText(
      text: text,
      playlistUri: playlistUri,
      headers: headers,
      directory: directory,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  Future<OfflineDownloadResult> _downloadHlsFromText({
    required String text,
    required Uri playlistUri,
    required Map<String, String> headers,
    required Directory directory,
    required CancelToken cancelToken,
    required void Function(OfflineDownloadProgress progress) onProgress,
    int depth = 0,
    int bitrateBps = 0,
    int? variantWidth,
    int? variantHeight,
  }) async {
    final parsed = M3u8Playlist.parse(text, playlistUri);
    if (parsed.isMaster) {
      if (depth >= 2) {
        throw const OfflineDownloadException('播放列表层级过深，无法缓存');
      }
      final saved = await _readHlsState(directory);
      final variant = _pickVariant(parsed, saved);
      if (variant == null) {
        throw const OfflineDownloadException('播放列表中没有可用的清晰度');
      }
      if (saved != null && !_sameVariant(saved, variant) && saved.mediaCount > 0) {
        await _resetHlsMedia(directory);
      }
      final childText = await _getPlaylistText(
        variant.uri,
        headers: headers,
        cancelToken: cancelToken,
      );
      return _downloadHlsFromText(
        text: childText,
        playlistUri: variant.uri,
        headers: headers,
        directory: directory,
        cancelToken: cancelToken,
        onProgress: onProgress,
        depth: depth + 1,
        bitrateBps: variant.effectiveBandwidth,
        variantWidth: variant.width,
        variantHeight: variant.height,
      );
    }

    if (parsed.mediaUris.isEmpty) {
      throw const OfflineDownloadException('播放列表中没有可缓存的分片');
    }

    final saved = await _readHlsState(directory);
    if (saved != null &&
        saved.mediaCount > 0 &&
        saved.mediaCount != parsed.mediaUris.length) {
      await _resetHlsMedia(directory);
    }
    await _writeHlsState(
      directory,
      _HlsResumeState(
        bandwidth: bitrateBps,
        width: variantWidth ?? saved?.width,
        height: variantHeight ?? saved?.height,
        mediaCount: parsed.mediaUris.length,
      ),
    );

    final localNames = <String, String>{};
    var keyIndex = 0;
    var mapIndex = 0;
    var segmentIndex = 0;
    for (final item in parsed.mediaUris) {
      final key = item.uri.toString();
      if (localNames.containsKey(key)) continue;
      late final String name;
      switch (item.kind) {
        case 'key':
          name = 'key_$keyIndex.key';
          keyIndex += 1;
        case 'map':
          name = 'init_$mapIndex${_extensionOf(item.uri, '.mp4')}';
          mapIndex += 1;
        default:
          name =
              'seg_${segmentIndex.toString().padLeft(4, '0')}${_extensionOf(item.uri, '.ts')}';
          segmentIndex += 1;
      }
      localNames[key] = name;
    }

    final rangeTotal = _totalFromByteRanges(parsed.mediaUris);
    final estimatedTotal = rangeTotal > 0
        ? rangeTotal
        : _estimateFromBandwidth(
            bitsPerSec: bitrateBps,
            duration: parsed.mediaDuration,
          );
    final inflight = <String, int>{};
    var completedCount = 0;
    var completedBytes = 0;
    final pending = <_HlsResource>[];
    final seenFiles = <String>{};
    for (final item in parsed.mediaUris) {
      final key = item.uri.toString();
      final name = localNames[key];
      if (name == null || !seenFiles.add(name)) continue;
      final dest = File('${directory.path}/$name');
      final expected = _byteRangeLength(item.byteRange);
      if (await _isCompleteFile(dest, expected)) {
        completedBytes += await dest.length();
        completedCount += 1;
        continue;
      }
      if (await dest.exists()) {
        await dest.delete();
      }
      final part = File('${dest.path}.part');
      if (await part.exists()) {
        await part.delete();
      }
      pending.add(
        _HlsResource(uri: item.uri, name: name, expectedLength: expected),
      );
    }

    void emit({bool done = false}) {
      final received = completedBytes +
          inflight.values.fold<int>(0, (sum, value) => sum + value);
      var totalBytes = estimatedTotal;
      if (rangeTotal <= 0 && completedCount >= 2) {
        final predicted =
            ((completedBytes / completedCount) * (pending.length + completedCount))
                .round();
        if (predicted > 0) totalBytes = predicted;
      }
      if (totalBytes > 0 && totalBytes < received) {
        totalBytes = received;
      }
      final all = pending.length + completedCount;
      final progress = done
          ? 1.0
          : totalBytes > 0
              ? (received / totalBytes).clamp(0.0, 0.99).toDouble()
              : (all > 0
                  ? (completedCount / (all + 1)).clamp(0.0, 0.99).toDouble()
                  : 0.0);
      onProgress(
        OfflineDownloadProgress(
          progress: progress,
          receivedBytes: received,
          totalBytes: totalBytes,
        ),
      );
    }

    emit();
    await _runLimited(pending, _segmentConcurrency, (resource) async {
      _throwIfCancelled(cancelToken);
      final dest = File('${directory.path}/${resource.name}');
      final part = File('${dest.path}.part');
      inflight[resource.name] = 0;
      try {
        await _downloadToFile(
          resource.uri,
          part,
          headers: headers,
          cancelToken: cancelToken,
          expectedLength: resource.expectedLength,
          onReceiveProgress: (received, _) {
            inflight[resource.name] = received < 0 ? 0 : received;
            emit();
          },
        );
        if (resource.expectedLength > 0 &&
            await part.length() != resource.expectedLength) {
          throw const OfflineDownloadException('分片下载不完整');
        }
        if (await dest.exists()) {
          await dest.delete();
        }
        await part.rename(dest.path);
      } finally {
        inflight.remove(resource.name);
      }
      if (await dest.exists()) {
        completedBytes += await dest.length();
      }
      completedCount += 1;
      emit();
    });

    final index = File('${directory.path}/index.m3u8');
    await index.writeAsString(parsed.rewrite(localNames), flush: true);
    emit(done: true);
    return OfflineDownloadResult(
      localPath: index.path,
      bytes: await _directoryBytes(directory),
    );
  }

  M3u8Variant? _pickVariant(M3u8Playlist parsed, _HlsResumeState? saved) {
    if (saved != null && parsed.variants.isNotEmpty) {
      final exact = [
        for (final item in parsed.variants)
          if (item.effectiveBandwidth == saved.bandwidth &&
              item.width == saved.width &&
              item.height == saved.height)
            item,
      ];
      if (exact.isNotEmpty) return exact.first;
      final sameRes = [
        for (final item in parsed.variants)
          if (item.width == saved.width && item.height == saved.height) item,
      ];
      if (sameRes.isNotEmpty) {
        sameRes.sort(
          (a, b) => (a.effectiveBandwidth - saved.bandwidth)
              .abs()
              .compareTo((b.effectiveBandwidth - saved.bandwidth).abs()),
        );
        return sameRes.first;
      }
    }
    return parsed.pickPreferredVariant();
  }

  bool _sameVariant(_HlsResumeState saved, M3u8Variant variant) {
    if (saved.width != null &&
        saved.height != null &&
        (saved.width != variant.width || saved.height != variant.height)) {
      return false;
    }
    if (saved.bandwidth > 0 && saved.bandwidth != variant.effectiveBandwidth) {
      return false;
    }
    return true;
  }

  Future<_HlsResumeState?> _readHlsState(Directory directory) async {
    final file = File('${directory.path}/$_hlsStateName');
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return _HlsResumeState.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  Future<void> _writeHlsState(Directory directory, _HlsResumeState state) async {
    final file = File('${directory.path}/$_hlsStateName');
    await file.writeAsString(jsonEncode(state.toJson()), flush: true);
  }

  Future<void> _resetHlsMedia(Directory directory) async {
    if (!await directory.exists()) return;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty
          ? entity.path
          : entity.uri.pathSegments.last;
      final reset = name.startsWith('seg_') ||
          name.startsWith('key_') ||
          name.startsWith('init_') ||
          name.endsWith('.part') ||
          name == 'index.m3u8' ||
          name == _hlsStateName;
      if (!reset) continue;
      try {
        await entity.delete();
      } catch (_) {}
    }
  }

  Future<bool> _isCompleteFile(File file, int expectedLength) async {
    if (!await file.exists()) return false;
    try {
      final length = await file.length();
      if (length <= 0) return false;
      if (expectedLength > 0) return length == expectedLength;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _runLimited<T>(
    List<T> items,
    int concurrency,
    Future<void> Function(T item) worker,
  ) async {
    final pending = List<T>.from(items);
    Future<void> run() async {
      while (pending.isNotEmpty) {
        final item = pending.removeAt(0);
        await worker(item);
      }
    }

    final workers = List.generate(
      concurrency.clamp(1, items.isEmpty ? 1 : items.length),
      (_) => run(),
    );
    await Future.wait(workers);
  }

  Future<String> _getPlaylistText(
    Uri uri, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    final bytes = await _getBytes(
      uri,
      headers: headers,
      cancelToken: cancelToken,
      receiveTimeout: const Duration(seconds: 30),
    );
    if (!_looksLikePlaylist(bytes) && !_looksLikeTextPlaylist(bytes)) {
      throw const OfflineDownloadException('无法解析播放列表');
    }
    return _decodePlaylist(bytes);
  }

  Future<Uint8List> _getBytes(
    Uri uri, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    Duration? receiveTimeout,
    void Function(int received, int? total)? onReceiveProgress,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      _throwIfCancelled(cancelToken);
      try {
        final response = await _dio.get<List<int>>(
          uri.toString(),
          cancelToken: cancelToken,
          onReceiveProgress: onReceiveProgress,
          options: Options(
            method: 'GET',
            headers: _headersOf(headers),
            responseType: ResponseType.bytes,
            followRedirects: true,
            receiveTimeout: receiveTimeout,
            validateStatus: (status) => status != null && status >= 200 && status < 300,
          ),
        );
        return Uint8List.fromList(response.data ?? const <int>[]);
      } on DioException catch (e) {
        lastError = e;
        if (e.type == DioExceptionType.cancel) rethrow;
        if (attempt == 2 || !_shouldRetry(e)) {
          throw OfflineDownloadException(_messageFromDio(e));
        }
      } on OfflineDownloadException {
        rethrow;
      } catch (e) {
        lastError = e;
        if (attempt == 2) {
          throw OfflineDownloadException(_messageFromError(e));
        }
      }
    }
    throw OfflineDownloadException(_messageFromError(lastError));
  }

  Future<void> _downloadToFile(
    Uri uri,
    File file, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    void Function(int received, int? total)? onReceiveProgress,
    bool resume = false,
    int expectedLength = 0,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      _throwIfCancelled(cancelToken);
      try {
        await _downloadToFileOnce(
          uri,
          file,
          headers: headers,
          cancelToken: cancelToken,
          onReceiveProgress: onReceiveProgress,
          resume: resume,
          expectedLength: expectedLength,
        );
        return;
      } on DioException catch (e) {
        lastError = e;
        if (e.type == DioExceptionType.cancel) rethrow;
        if (attempt == 2 || !_shouldRetry(e)) {
          throw OfflineDownloadException(_messageFromDio(e));
        }
      } on OfflineDownloadException catch (e) {
        lastError = e;
        if (e.message.contains('已取消') || attempt == 2) rethrow;
      } catch (e) {
        lastError = e;
        if (attempt == 2) {
          throw OfflineDownloadException(_messageFromError(e));
        }
      }
    }
    throw OfflineDownloadException(_messageFromError(lastError));
  }

  Future<void> _downloadToFileOnce(
    Uri uri,
    File file, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    void Function(int received, int? total)? onReceiveProgress,
    required bool resume,
    required int expectedLength,
  }) async {
    var existing = 0;
    if (resume && await file.exists()) {
      existing = await file.length();
    } else if (!resume && await file.exists()) {
      await file.delete();
    }

    if (expectedLength > 0 && existing > expectedLength) {
      await file.delete();
      existing = 0;
    }
    if (expectedLength > 0 && existing == expectedLength) {
      onReceiveProgress?.call(existing, expectedLength);
      return;
    }

    final requestHeaders = {
      ..._headersOf(headers),
      if (resume && existing > 0) HttpHeaders.rangeHeader: 'bytes=$existing-',
    };
    final response = await _dio.get<ResponseBody>(
      uri.toString(),
      cancelToken: cancelToken,
      options: Options(
        headers: requestHeaders,
        responseType: ResponseType.stream,
        followRedirects: true,
        receiveTimeout: const Duration(seconds: 120),
        validateStatus: (status) =>
            status != null &&
            (status == 200 || status == 206 || status == 416),
      ),
    );

    final status = response.statusCode ?? 0;
    if (status == 416) {
      final total = _totalFromContentRange(response.headers) ?? expectedLength;
      if (total > 0 && existing == total) {
        onReceiveProgress?.call(existing, total);
        return;
      }
      if (await file.exists()) await file.delete();
      throw const OfflineDownloadException('分片下载不完整');
    }

    final contentLength = _contentLength(response.headers);
    final rangeTotal = _totalFromContentRange(response.headers);
    final total = status == 206
        ? (rangeTotal ?? (contentLength != null ? existing + contentLength : expectedLength))
        : (contentLength ?? expectedLength);

    final append = status == 206 && existing > 0;
    if (status == 206) {
      final start = _startFromContentRange(response.headers);
      if (start != null && start != existing) {
        if (await file.exists()) await file.delete();
        throw const OfflineDownloadException('分片下载不完整');
      }
    }
    if (!append) {
      existing = 0;
    }

    final raf = await file.open(mode: append ? FileMode.append : FileMode.write);
    var written = existing;
    try {
      final body = response.data;
      if (body == null) {
        throw const OfflineDownloadException('分片下载不完整');
      }
      await for (final chunk in body.stream) {
        _throwIfCancelled(cancelToken);
        if (chunk.isEmpty) continue;
        await raf.writeFrom(chunk);
        written += chunk.length;
        onReceiveProgress?.call(written, total > 0 ? total : null);
      }
      await raf.flush();
    } finally {
      await raf.close();
    }

    final length = await file.exists() ? await file.length() : 0;
    if (length <= 0) {
      throw const OfflineDownloadException('分片下载不完整');
    }
    final expected = expectedLength > 0 ? expectedLength : total;
    if (expected > 0 && length != expected) {
      if (!resume && await file.exists()) {
        await file.delete();
      }
      throw const OfflineDownloadException('分片下载不完整');
    }
  }

  Map<String, String> _headersOf(Map<String, String> headers) {
    return {
      'User-Agent': JsonHttp.defaultUa,
      'Accept': '*/*',
      ...headers,
    };
  }

  bool _shouldRetry(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return true;
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        return code == 416 || code >= 500;
      default:
        return false;
    }
  }

  void _throwIfCancelled(CancelToken cancelToken) {
    if (cancelToken.isCancelled) {
      throw const OfflineDownloadException('已取消缓存');
    }
  }

  Future<Uint8List> _readPrefix(File file, int length) async {
    final raf = await file.open();
    try {
      final size = await raf.length();
      return await raf.read(size < length ? size : length);
    } finally {
      await raf.close();
    }
  }

  bool _looksLikePlaylist(Uint8List bytes) {
    final body = _maybeGunzip(bytes);
    final start = utf8.decode(body.take(16).toList(), allowMalformed: true).trimLeft();
    return start.startsWith('#EXTM3U');
  }

  bool _looksLikeTextPlaylist(Uint8List bytes) {
    final start = utf8.decode(_maybeGunzip(bytes).take(32).toList(), allowMalformed: true);
    return start.contains('#EXT');
  }

  String _decodePlaylist(Uint8List bytes) {
    final body = _maybeGunzip(bytes);
    return utf8.decode(body);
  }

  Uint8List _maybeGunzip(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      try {
        return Uint8List.fromList(gzip.decode(bytes));
      } catch (_) {
        return bytes;
      }
    }
    return bytes;
  }

  int _byteRangeLength(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    return int.tryParse(raw.split('@').first.trim()) ?? 0;
  }

  int _totalFromByteRanges(List<M3u8MediaUri> uris) {
    var total = 0;
    for (final item in uris) {
      final length = _byteRangeLength(item.byteRange);
      if (length <= 0) return 0;
      total += length;
    }
    return total;
  }

  int _estimateFromBandwidth({
    required int bitsPerSec,
    required double duration,
  }) {
    if (bitsPerSec <= 0 || duration <= 0) return 0;
    return (bitsPerSec / 8 * duration).round();
  }

  int? _contentLength(Headers headers) {
    final value = headers.value(Headers.contentLengthHeader);
    if (value == null) return null;
    return int.tryParse(value);
  }

  int? _totalFromContentRange(Headers headers) {
    final raw = headers.value(HttpHeaders.contentRangeHeader);
    if (raw == null || raw.isEmpty) return null;
    final match = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)').firstMatch(raw);
    final total = match?.group(3);
    if (total == null || total == '*') return null;
    return int.tryParse(total);
  }

  int? _startFromContentRange(Headers headers) {
    final raw = headers.value(HttpHeaders.contentRangeHeader);
    if (raw == null || raw.isEmpty) return null;
    final match = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)').firstMatch(raw);
    final start = match?.group(1);
    if (start == null) return null;
    return int.tryParse(start);
  }

  String _extensionOf(Uri uri, String fallback) {
    final path = uri.path.toLowerCase();
    final dot = path.lastIndexOf('.');
    final slash = path.lastIndexOf('/');
    if (dot > slash && dot >= 0 && dot < path.length - 1) {
      final ext = path.substring(dot);
      if (RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext)) return ext;
    }
    return fallback;
  }

  Future<int> _directoryBytes(Directory directory) async {
    var total = 0;
    if (!await directory.exists()) return 0;
    await for (final entity in directory.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
    return total;
  }

  Future<int> _mediaBytes(Directory directory) async {
    var total = 0;
    if (!await directory.exists()) return 0;
    await for (final entity in directory.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty
          ? entity.path
          : entity.uri.pathSegments.last;
      if (name == _hlsStateName ||
          name.endsWith('.part') ||
          name == 'cover.jpg' ||
          name.startsWith('cover.')) {
        continue;
      }
      try {
        total += await entity.length();
      } catch (_) {}
    }
    return total;
  }

  String _messageFromDio(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '下载超时，请稍后重试';
      case DioExceptionType.connectionError:
        return '网络连接失败，请检查网络后重试';
      case DioExceptionType.badCertificate:
        return '安全证书校验失败';
      case DioExceptionType.badResponse:
        return '缓存失败，服务器返回 ${e.response?.statusCode ?? '异常'}';
      case DioExceptionType.cancel:
        return '已取消缓存';
      case DioExceptionType.unknown:
        final message = e.message ?? e.error?.toString() ?? '';
        if (message.toLowerCase().contains('timeout') ||
            message.contains('timed out')) {
          return '下载超时，请稍后重试';
        }
        if (message.toLowerCase().contains('space') ||
            message.contains('No space')) {
          return '存储空间不足';
        }
        return '缓存失败，请稍后重试';
    }
  }

  String _messageFromError(Object? error) {
    final message = '$error';
    if (message.contains('已取消')) return '已取消缓存';
    if (message.toLowerCase().contains('space') || message.contains('No space')) {
      return '存储空间不足';
    }
    return '缓存失败，请稍后重试';
  }
}
