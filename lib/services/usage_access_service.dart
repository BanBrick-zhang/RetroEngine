import 'package:flutter/services.dart';

/// 「使用情况访问」权限与前台应用查询。
///
/// Android 的 [UsageStatsManager] 需要用户在系统设置里手动授予
/// 「使用情况访问权限」。拿到权限后，可以在模拟器退到后台时及时发现，
/// 从而立即结算游玩时长，而不是等用户回到应用详情页。
class UsageAccessService {
  static const MethodChannel _channel = MethodChannel(
    'com.retroengine.app/usage',
  );

  /// 是否已获得使用情况访问权限。
  static Future<bool> hasAccess() async {
    try {
      return await _channel.invokeMethod<bool>('hasAccess') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 打开系统的「使用情况访问」授权页面。
  static Future<bool> openSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 查询 [windowMs] 毫秒内最后一次进入前台的包名。
  ///
  /// 返回 `null` 表示系统没有给出数据（未授权、窗口内无事件或平台不支持）。
  static Future<String?> foregroundPackage({int windowMs = 40000}) async {
    try {
      return await _channel.invokeMethod<String>(
        'foregroundPackage',
        <String, dynamic>{'windowMs': windowMs},
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}