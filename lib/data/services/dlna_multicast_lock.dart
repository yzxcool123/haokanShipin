import 'dart:io';

import 'package:flutter/services.dart';

/// Android 需要 MulticastLock，否则部分机型收不到 SSDP 组播。
/// iOS 无对应锁，调用为 no-op。
class DlnaMulticastLock {
  DlnaMulticastLock._();

  static const _channel = MethodChannel('haokan_shipin/dlna_multicast');
  static int _refs = 0;

  static Future<void> acquire() async {
    if (!Platform.isAndroid) return;
    _refs++;
    if (_refs != 1) return;
    try {
      await _channel.invokeMethod<void>('acquire');
    } catch (_) {
      _refs = 0;
    }
  }

  static Future<void> release() async {
    if (!Platform.isAndroid) return;
    if (_refs <= 0) return;
    _refs--;
    if (_refs != 0) return;
    try {
      await _channel.invokeMethod<void>('release');
    } catch (_) {}
  }
}
