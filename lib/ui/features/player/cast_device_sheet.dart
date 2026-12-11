import 'dart:async';

import 'package:dlna_dart/dlna.dart';
import 'package:dlna_dart/xmlParser.dart';
import 'package:flutter/material.dart';

import '../../../data/services/dlna_multicast_lock.dart';
import '../../../data/services/dlna_unicast_discovery.dart';

/// 弹出局域网 DLNA 设备列表，选中后返回设备。关闭时停止搜索。
Future<DLNADevice?> showDlnaDeviceSheet(BuildContext context) {
  return showModalBottomSheet<DLNADevice>(
    context: context,
    backgroundColor: const Color(0xFF1C1D22),
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => const _DlnaDeviceSheet(),
  );
}

class _DlnaDeviceSheet extends StatefulWidget {
  const _DlnaDeviceSheet();

  @override
  State<_DlnaDeviceSheet> createState() => _DlnaDeviceSheetState();
}

class _DlnaDeviceSheetState extends State<_DlnaDeviceSheet> {
  static const _accent = Color(0xFF7C9CFF);

  final DLNAManager _manager = DLNAManager();
  StreamSubscription<Map<String, DLNADevice>>? _sub;
  final DlnaUnicastDiscovery _unicast = DlnaUnicastDiscovery();
  StreamSubscription<void>? _unicastSub;

  /// 组播搜索（dlna_dart）给出的设备。
  final Map<String, DLNADevice> _multicastDevices = {};

  /// 合并后展示的设备：组播 + 单播，按 URLBase 去重。
  final Map<String, DLNADevice> _devices = {};
  String? _error;
  final bool _searching = true;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    // 单播搜索不依赖组播，先启动；即使组播启动失败也能继续找设备。
    _unicastSub = _unicast.changes.listen((_) => _rebuildDevices());
    unawaited(_unicast.start());

    await DlnaMulticastLock.acquire();
    if (!mounted) return;
    try {
      final dm = await _manager.start();
      if (!mounted) return;
      _sub = dm.devices.stream.listen((list) {
        if (!mounted) return;
        _multicastDevices
          ..clear()
          ..addAll(list);
        _rebuildDevices();
      });
      // 立即推一次已有设备。
      if (dm.deviceList.isNotEmpty) {
        _multicastDevices
          ..clear()
          ..addAll(dm.deviceList);
        _rebuildDevices();
      }
    } catch (e) {
      if (!mounted) return;
      // 单播仍在搜索，只有两边都没有结果时才算失败。
      if (_devices.isEmpty) {
        setState(() => _error = '组播搜索启动失败，正在用单播搜索…');
      }
    }
  }

  void _rebuildDevices() {
    if (!mounted) return;
    for (final device in _multicastDevices.values) {
      _unicast.rememberDeviceUrl(device.info.URLBase);
    }
    final merged = <String, DLNADevice>{..._multicastDevices};
    for (final entry in _unicast.snapshot().entries) {
      merged.putIfAbsent(entry.key, () => entry.value);
    }
    setState(() {
      _devices
        ..clear()
        ..addAll(merged);
      if (_devices.isNotEmpty) _error = null;
    });
  }

  Future<void> _stop() async {
    await _sub?.cancel();
    _sub = null;
    await _unicastSub?.cancel();
    _unicastSub = null;
    _unicast.stop();
    try {
      _manager.stop();
    } catch (_) {}
    await DlnaMulticastLock.release();
  }

  @override
  void dispose() {
    unawaited(_stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.7;
    final items = _devices.entries.toList()
      ..sort((a, b) => a.value.info.friendlyName
          .toLowerCase()
          .compareTo(b.value.info.friendlyName.toLowerCase()));

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 8, 24, 4),
              child: Text(
                '选择投屏设备',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Text(
                '请确保手机和电视连接同一 Wi-Fi',
                style: TextStyle(fontSize: 13, color: Colors.white54),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Text(
                  _error!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                ),
              ),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                child: Column(
                  children: [
                    if (_searching) ...[
                      const SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: _accent,
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        '正在搜索电视…',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ] else
                      const Text(
                        '没有找到可投屏设备',
                        style: TextStyle(color: Colors.white70),
                      ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: items.length + (_searching ? 1 : 0),
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    if (_searching && index == items.length) {
                      return const ListTile(
                        leading: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: _accent,
                          ),
                        ),
                        title: Text(
                          '继续搜索中…',
                          style: TextStyle(color: Colors.white54, fontSize: 13),
                        ),
                      );
                    }
                    final device = items[index].value;
                    final name = device.info.friendlyName.isEmpty
                        ? '未知设备'
                        : device.info.friendlyName;
                    return ListTile(
                      leading: const Icon(Icons.tv_rounded, color: _accent),
                      title: Text(name),
                      subtitle: Text(
                        device.info.URLBase,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 12,
                        ),
                      ),
                      onTap: () {
                        // 搜索器关闭时会 dispose 列表里的设备，这里拷一份独立实例。
                        final info = device.info;
                        final detached = DLNADevice(
                          DeviceInfo(
                            info.URLBase,
                            info.deviceType,
                            info.friendlyName,
                            List<dynamic>.from(info.serviceList),
                          ),
                        );
                        Navigator.pop(context, detached);
                      },
                    );
                  },
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
