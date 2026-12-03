import 'package:uuid/uuid.dart';

import 'preferences_service.dart';

/// 本机设备标识。
///
/// 首次使用时生成并持久化，之后不会因登录 / 退出账号而变化。
/// 单独抽出来是为了让游玩统计也能给数据打上设备归属，而不必依赖
/// [DeviceService]（它会连带引入账号与模拟器服务）。
class DeviceIdentity {
  const DeviceIdentity._();

  static String? _cached;

  /// 读取本机设备 ID；不存在时生成并写入。
  static Future<String> ensureId() async {
    final cached = _cached;
    if (cached != null && cached.isNotEmpty) return cached;
    final stored = await PreferencesService.deviceId;
    if (stored != null && stored.trim().isNotEmpty) {
      _cached = stored.trim();
      return _cached!;
    }
    final id = const Uuid().v4();
    await PreferencesService.setDeviceId(id);
    _cached = id;
    return id;
  }

  /// 同步已知值（[DeviceService] 改名 / 同步后回填）。
  static void prime(String id) {
    if (id.trim().isEmpty) return;
    _cached = id.trim();
  }
}