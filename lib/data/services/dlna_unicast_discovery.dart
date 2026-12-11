import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dlna_dart/dlna.dart';
import 'package:dlna_dart/xmlParser.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 单播 SSDP 搜索，作为 dlna_dart 组播搜索的补充。
///
/// iOS 没有组播权限（com.apple.developer.networking.multicast）时，发往
/// 239.255.255.250 的组播不一定能送达；直接把 M-SEARCH 单播到局域网主机的
/// 1900 端口不需要这个权限，设备会用单播回应到本 socket。
///
/// 扫描范围：
/// - 本机每个 IPv4 网卡所在的 /24；
/// - 以前发现过的设备 IP（优先探测），以及这些 IP 所在的 /24（最多 2 个）。
/// 不会盲目扫所有私网网段。
class DlnaUnicastDiscovery {
  DlnaUnicastDiscovery();

  static const _prefsKey = 'dlna_known_device_ips_v1';
  static const _maxKnownIps = 16;
  static const _maxExtraSubnets = 2;

  /// 每批发送的目标数和批间隔：约 20 × 4 / 0.08s ≈ 1000 包/秒以内，实际更低。
  static const _batchSize = 20;
  static const _batchGap = Duration(milliseconds: 80);

  /// 一轮全量扫描结束后，到下一轮开始的间隔。
  static const _sweepGap = Duration(seconds: 6);

  /// 已知设备单独探测的间隔（远小于 dlna_dart 的 120 秒超时）。
  static const _knownProbeGap = Duration(seconds: 15);

  /// 多久没再收到某个 LOCATION 的回应，就认为它离线。
  static const aliveWindow = Duration(seconds: 180);

  static const _sts = [
    'ssdp:all',
    'urn:schemas-upnp-org:device:MediaRenderer:1',
  ];

  final StreamController<void> _changes = StreamController.broadcast();

  /// 设备列表有变化（新增、刷新）时触发，内容通过 [snapshot] 读取。
  Stream<void> get changes => _changes.stream;

  /// key: LOCATION
  final Map<String, _UnicastEntry> _entries = {};
  final Map<String, Future<DeviceInfo?>> _descCache = {};
  final List<String> _knownIps = [];

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _socketSub;
  Timer? _expiryTimer;
  Set<String> _lastVisibleKeys = {};
  bool _running = false;
  int _generation = 0;

  bool get isRunning => _running;

  /// 当前仍在 [aliveWindow] 内的设备，key 为 URLBase（与 dlna_dart 一致）。
  Map<String, DLNADevice> snapshot() {
    final now = DateTime.now();
    final out = <String, DLNADevice>{};
    for (final e in _entries.values) {
      if (now.difference(e.lastSeen) > aliveWindow) continue;
      out.putIfAbsent(e.device.info.URLBase, () => e.device);
    }
    return out;
  }

  Future<void> start() async {
    if (_running) return;
    _running = true;
    final gen = ++_generation;
    await _loadKnownIps();
    if (!_isCurrent(gen)) return;
    try {
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      if (!_isCurrent(gen)) {
        socket.close();
        return;
      }
      _socket = socket;
      // 定期检查是否有设备超过存活窗口，及时从列表移除。
      _expiryTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        if (!_isCurrent(gen)) return;
        final keys = snapshot().keys.toSet();
        if (keys.length != _lastVisibleKeys.length ||
            !keys.containsAll(_lastVisibleKeys)) {
          _lastVisibleKeys = keys;
          _notify();
        }
      });
      _socketSub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        while (true) {
          final d = socket.receive();
          if (d == null) break;
          unawaited(_onDatagram(d, gen));
        }
      }, onError: (_) {});
    } catch (_) {
      return;
    }
    unawaited(_knownLoop(gen));
    unawaited(_sweepLoop(gen));
  }

  void stop() {
    _running = false;
    _generation++;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _socketSub?.cancel();
    _socketSub = null;
    _socket?.close();
    _socket = null;
    for (final e in _entries.values) {
      e.device.dispose();
    }
    _entries.clear();
    _descCache.clear();
    if (!_changes.isClosed) _changes.close();
  }

  bool _isCurrent(int gen) => _running && gen == _generation;

  // ---------------------------------------------------------------------------
  // 发送
  // ---------------------------------------------------------------------------

  Future<void> _knownLoop(int gen) async {
    while (_isCurrent(gen)) {
      final targets = <String>{
        ..._knownIps,
        for (final e in _entries.values)
          if (e.ip != null) e.ip!,
      };
      await _sendTo(targets.toList(), gen, repeat: 2);
      await Future<void>.delayed(_knownProbeGap);
    }
  }

  Future<void> _sweepLoop(int gen) async {
    while (_isCurrent(gen)) {
      final targets = await _buildSweepTargets();
      if (!_isCurrent(gen)) return;
      await _sendTo(targets, gen, repeat: 1);
      await Future<void>.delayed(_sweepGap);
    }
  }

  Future<void> _sendTo(
    List<String> targets,
    int gen, {
    required int repeat,
  }) async {
    for (var r = 0; r < repeat; r++) {
      for (var i = 0; i < targets.length; i += _batchSize) {
        if (!_isCurrent(gen)) return;
        final socket = _socket;
        if (socket == null) return;
        final end =
            (i + _batchSize) < targets.length ? i + _batchSize : targets.length;
        for (var j = i; j < end; j++) {
          final ip = targets[j];
          final addr = InternetAddress.tryParse(ip);
          if (addr == null) continue;
          for (final st in _sts) {
            try {
              socket.send(_mSearch(st), addr, 1900);
            } catch (_) {}
          }
        }
        await Future<void>.delayed(_batchGap);
      }
    }
  }

  static List<int> _mSearch(String st) => utf8.encode(
        'M-SEARCH * HTTP/1.1\r\n'
        'HOST: 239.255.255.250:1900\r\n'
        'MAN: "ssdp:discover"\r\n'
        'MX: 1\r\n'
        'ST: $st\r\n\r\n',
      );

  /// 生成本轮要扫的 IP：已知设备 IP 在前，然后本机各网卡 /24，最后已知设备所在的其它 /24。
  Future<List<String>> _buildSweepTargets() async {
    final localIps = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        if (_skipInterface(iface.name)) continue;
        for (final a in iface.addresses) {
          if (a.type != InternetAddressType.IPv4) continue;
          if (!_isPrivate(a.address)) continue;
          localIps.add(a.address);
        }
      }
    } catch (_) {}

    final selfIps = localIps.toSet();
    final ordered = <String>[];
    final seen = <String>{...selfIps};

    void add(String ip) {
      if (seen.add(ip)) ordered.add(ip);
    }

    for (final ip in _knownIps) {
      add(ip);
    }
    for (final e in _entries.values) {
      final ip = e.ip;
      if (ip != null) add(ip);
    }

    final localSubnets = <String>{};
    for (final ip in localIps) {
      final s = subnet24(ip);
      if (s != null) localSubnets.add(s);
    }
    for (final subnet in localSubnets) {
      for (final ip in hostsOf24(subnet)) {
        add(ip);
      }
    }

    final extra = <String>[];
    for (final ip in _knownIps) {
      final s = subnet24(ip);
      if (s == null || localSubnets.contains(s) || extra.contains(s)) continue;
      if (!_isPrivate(ip)) continue;
      extra.add(s);
      if (extra.length >= _maxExtraSubnets) break;
    }
    for (final subnet in extra) {
      for (final ip in hostsOf24(subnet)) {
        add(ip);
      }
    }
    return ordered;
  }

  static bool _skipInterface(String name) {
    final n = name.toLowerCase();
    // 蜂窝网络、VPN 隧道、点对点接口不扫。
    return n.startsWith('pdp_ip') ||
        n.startsWith('rmnet') ||
        n.startsWith('ccmni') ||
        n.startsWith('utun') ||
        n.startsWith('tun') ||
        n.startsWith('ppp') ||
        n.startsWith('ipsec');
  }

  static bool _isPrivate(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((e) => e == null)) return false;
    if (p[0] == 10) return true;
    if (p[0] == 192 && p[1] == 168) return true;
    if (p[0] == 172 && p[1]! >= 16 && p[1]! <= 31) return true;
    return false;
  }

  static String? subnet24(String ip) {
    final p = ip.split('.');
    if (p.length != 4) return null;
    return '${p[0]}.${p[1]}.${p[2]}';
  }

  static List<String> hostsOf24(String subnet) =>
      [for (var i = 1; i <= 254; i++) '$subnet.$i'];

  // ---------------------------------------------------------------------------
  // 接收
  // ---------------------------------------------------------------------------

  Future<void> _onDatagram(Datagram d, int gen) async {
    if (!_isCurrent(gen)) return;
    final text = utf8.decode(d.data, allowMalformed: true).trim();
    final headers = _parseSsdpHeaders(text);
    if (headers == null) return;
    if ((headers['NTS'] ?? '').toLowerCase() == 'ssdp:byebye') return;
    final loc = headers['LOCATION'] ?? '';
    if (loc.isEmpty) return;
    final uri = Uri.tryParse(loc);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return;

    final now = DateTime.now();
    final existing = _entries[loc];
    if (existing != null) {
      final wasExpired = now.difference(existing.lastSeen) > aliveWindow;
      existing.lastSeen = now;
      if (wasExpired) _notify();
      return;
    }
    if (_descCache.containsKey(loc)) {
      await _descCache[loc];
      return;
    }
    final future = _fetchDescription(uri);
    _descCache[loc] = future;
    final info = await future;
    if (info == null) {
      // 拉取失败，下次收到回应时再试。
      _descCache.remove(loc);
      return;
    }
    if (!_isCurrent(gen)) return;
    if (_entries.containsKey(loc)) return;
    _entries[loc] = _UnicastEntry(
      device: DLNADevice(info),
      ip: _ipv4OrNull(d.address.address) ?? _ipv4OrNull(uri.host),
      lastSeen: DateTime.now(),
    );
    _notify();
    final ip = _entries[loc]!.ip;
    if (ip != null) unawaited(_rememberIp(ip));
  }

  static Map<String, String>? _parseSsdpHeaders(String message) {
    final lines = message.split('\n');
    if (lines.isEmpty) return null;
    final first = lines.first.trim().toUpperCase();
    // 只处理搜索回应和设备主动通告，忽略别人发的 M-SEARCH。
    if (!(first.startsWith('HTTP/1.1') ||
        first.startsWith('HTTP/1.0') ||
        first.startsWith('NOTIFY'))) {
      return null;
    }
    final headers = <String, String>{};
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      headers[line.substring(0, idx).trim().toUpperCase()] =
          line.substring(idx + 1).trim();
    }
    return headers;
  }

  static Future<DeviceInfo?> _fetchDescription(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
      req.persistentConnection = false;
      final res = await req.close().timeout(const Duration(seconds: 4));
      if (res.statusCode != HttpStatus.ok) return null;
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 4));
      return DeviceInfoParser(body).parse(uri);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String? _ipv4OrNull(String host) {
    final a = InternetAddress.tryParse(host);
    if (a == null || a.type != InternetAddressType.IPv4) return null;
    return a.address;
  }

  void _notify() {
    _lastVisibleKeys = snapshot().keys.toSet();
    if (!_changes.isClosed) _changes.add(null);
  }

  // ---------------------------------------------------------------------------
  // 记住发现过的设备 IP
  // ---------------------------------------------------------------------------

  Future<void> _loadKnownIps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_prefsKey) ?? const [];
      _knownIps
        ..clear()
        ..addAll(list.where((ip) => _ipv4OrNull(ip) != null));
    } catch (_) {}
  }

  /// 组播搜索发现的设备也记下来，下次优先单播探测。
  void rememberDeviceUrl(String urlBase) {
    final host = Uri.tryParse(urlBase)?.host;
    if (host == null) return;
    final ip = _ipv4OrNull(host);
    if (ip != null) unawaited(_rememberIp(ip));
  }

  Future<void> _rememberIp(String ip) async {
    if (!_isPrivate(ip)) return;
    if (_knownIps.isNotEmpty && _knownIps.first == ip) return;
    _knownIps.remove(ip);
    _knownIps.insert(0, ip);
    if (_knownIps.length > _maxKnownIps) {
      _knownIps.removeRange(_maxKnownIps, _knownIps.length);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefsKey, List<String>.from(_knownIps));
    } catch (_) {}
  }
}

class _UnicastEntry {
  _UnicastEntry({
    required this.device,
    required this.ip,
    required this.lastSeen,
  });

  final DLNADevice device;
  final String? ip;
  DateTime lastSeen;
}
