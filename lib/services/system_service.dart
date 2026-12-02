import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 系统能力（网络类型、通知栏、前后台状态）。
///
/// 只依赖已有的 `com.retroengine.app/permission` 原生通道，不额外引入插件，
/// 避免为了「仅 Wi-Fi」「通知栏结果」两个小功能增加包体积。
class SystemService {
  SystemService._();

  static const MethodChannel _channel = MethodChannel(
    'com.retroengine.app/permission',
  );

  static bool? _cachedWifi;

  /// 当前是否连接 Wi-Fi。
  ///
  /// 非 Android 平台或取不到时返回 true（退化为「不阻止同步」），
  /// [useCache] 用于在短时间内多次判断时避免频繁调用原生。
  static Future<bool> isWifi({bool useCache = true}) async {
    if (!Platform.isAndroid) return true;
    if (useCache && _cachedWifi != null) return _cachedWifi!;
    try {
      final value = await _channel.invokeMethod<bool>('isWifi');
      _cachedWifi = value ?? true;
    } catch (_) {
      _cachedWifi = true;
    }
    return _cachedWifi!;
  }

  static void clearWifiCache() => _cachedWifi = null;

  /// 在通知栏展示同步结果；返回是否成功展示。
  static Future<bool> notify({
    required String title,
    required String body,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('notify', <String, String>{
            'title': title,
            'body': body,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 应用当前是否在前台（自动同步的「仅前台」条件）。
  static bool get isForeground => _foreground;

  static bool _foreground = true;

  /// 由应用根节点在生命周期变化时调用。
  static void updateLifecycle(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
  }
}