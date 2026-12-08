import 'dart:io';

import 'package:flutter/services.dart';

/// 手机上一个可从桌面启动的应用，用于主页「已安装应用」分类。
class InstalledAppInfo {
  const InstalledAppInfo({
    required this.packageName,
    required this.label,
    this.version = '',
    this.iconPath,
  });

  final String packageName;
  final String label;
  final String version;

  /// 原生侧落盘的图标路径（PNG），取不到时为 null。
  final String? iconPath;
}

/// 读取手机已安装的第三方应用，并负责启动它们。
///
/// 图标由原生侧直接写入缓存目录后返回路径，而不是以 Base64 走通道：
/// 上百个应用的图标加起来有几百 KB，一次性塞进 MethodChannel 会明显卡顿。
class InstalledAppsService {
  InstalledAppsService._();

  static final InstalledAppsService instance = InstalledAppsService._();

  static const MethodChannel _channel = MethodChannel(
    'com.retroengine.app/launcher',
  );

  Future<List<InstalledAppInfo>>? _pending;
  List<InstalledAppInfo> _cached = const <InstalledAppInfo>[];

  /// 最近一次查询到的应用列表（未加载时为空）。
  List<InstalledAppInfo> get apps => _cached;

  /// 已安装应用列表；[refresh] 为 true 时强制重新查询（例如切回该标签）。
  Future<List<InstalledAppInfo>> load({bool refresh = false}) {
    final pending = _pending;
    if (pending != null) return pending;
    if (!refresh && _cached.isNotEmpty) {
      return Future<List<InstalledAppInfo>>.value(_cached);
    }
    final future = _fetch(refresh);
    _pending = future;
    return future;
  }

  Future<List<InstalledAppInfo>> _fetch(bool refresh) async {
    try {
      // refresh 会绕开原生侧的一分钟缓存：刚装 / 刚卸载的应用能立刻反映出来。
      // 图标编码在原生侧的后台线程完成，不会阻塞输入事件。
      final raw = await _channel.invokeMethod<List<dynamic>>('listApps', {
        'allIcons': true,
        'refresh': refresh,
      });
      final result = <InstalledAppInfo>[];
      for (final item in raw ?? const <dynamic>[]) {
        if (item is! Map) continue;
        final pkg = item['package']?.toString() ?? '';
        if (pkg.isEmpty) continue;
        final label = item['label']?.toString().trim() ?? '';
        final icon = item['iconPath']?.toString();
        result.add(
          InstalledAppInfo(
            packageName: pkg,
            label: label.isEmpty ? pkg : label,
            version: item['version']?.toString() ?? '',
            iconPath: icon != null && File(icon).existsSync() ? icon : null,
          ),
        );
      }
      result.sort(
        (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
      );
      _cached = result;
      return result;
    } on MissingPluginException {
      // 桌面调试 / widget 测试没有该通道：视为没有可展示的应用。
      _cached = const <InstalledAppInfo>[];
      return _cached;
    } on PlatformException {
      _cached = const <InstalledAppInfo>[];
      return _cached;
    } finally {
      _pending = null;
    }
  }

  /// 直接启动应用；成功返回 null，失败返回可直接展示的错误信息。
  Future<String?> launch(String packageName) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('launch', {
        'package': packageName,
        'mode': 'app',
      });
      if (res == null) return '无法启动该应用';
      if (res['success'] == false) {
        return res['message']?.toString() ?? '无法启动该应用';
      }
      return null;
    } on MissingPluginException {
      return '当前平台不支持启动应用';
    } on PlatformException catch (e) {
      return e.message ?? '无法启动该应用';
    }
  }
}