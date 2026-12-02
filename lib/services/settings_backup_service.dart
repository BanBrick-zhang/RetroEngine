import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme_controller.dart';
import 'gamepad_binding_service.dart';
import 'preferences_service.dart';
import 'version_service.dart';

/// 设置导入 / 导出 / 恢复默认。
///
/// 只处理 [PreferencesService.exportableKeys] 中列出的「外观与行为」偏好，
/// 账号凭据、WebDAV 密码、库路径等设备相关内容一律不导出，避免泄密与
/// 换设备后路径失效。
class SettingsBackupService {
  SettingsBackupService._();

  static const int formatVersion = 1;

  /// 导出为可直接写入文件的 JSON 文本。
  static Future<String> exportJson() async {
    final prefs = await SharedPreferences.getInstance();
    final values = <String, dynamic>{};
    for (final key in PreferencesService.exportableKeys) {
      final value = prefs.get(key);
      if (value != null) values[key] = value;
    }
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'app': 'RetroEngine',
      'format': formatVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'version': await VersionService.load(),
      'settings': values,
    });
  }

  /// 把导出文本写入应用文档目录，返回文件路径。
  static Future<String> exportToFile() async {
    final json = await exportJson();
    final dir = Directory(
      p.join(await _documentsDir(), 'retroengine_exports'),
    );
    await dir.create(recursive: true);
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final file = File(p.join(dir.path, 'settings-$stamp.json'));
    await file.writeAsString(json, flush: true);
    return file.path;
  }

  /// 导入设置；返回实际写入的条目数。
  ///
  /// 无法识别的键会被忽略，类型不匹配的键也会跳过，避免一份坏配置把应用
  /// 写到无法启动的状态。
  static Future<int> importJson(String text) async {
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('配置内容不是 JSON 对象');
    }
    final settings = decoded['settings'];
    final map = settings is Map
        ? settings
        : decoded; // 兼容直接粘贴 {key: value} 的简写形式

    final prefs = await SharedPreferences.getInstance();
    var applied = 0;
    for (final key in PreferencesService.exportableKeys) {
      if (!map.containsKey(key)) continue;
      final value = map[key];
      if (value == null) continue;
      final ok = await _write(prefs, key, value);
      if (ok) applied++;
    }
    await _reloadLiveState();
    return applied;
  }

  /// 恢复默认：删除全部可导出设置的持久化值，让读取方回落到内置默认。
  ///
  /// 不删除库路径、账号与收藏等数据，避免「恢复默认」把用户的游戏库解绑。
  static Future<void> restoreDefaults() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in PreferencesService.exportableKeys) {
      await prefs.remove(key);
    }
    await _reloadLiveState();
  }

  static Future<bool> _write(
    SharedPreferences prefs,
    String key,
    Object value,
  ) async {
    try {
      if (value is bool) {
        await prefs.setBool(key, value);
        return true;
      }
      if (value is int) {
        await prefs.setInt(key, value);
        return true;
      }
      if (value is double) {
        await prefs.setDouble(key, value);
        return true;
      }
      if (value is String) {
        await prefs.setString(key, value);
        return true;
      }
      if (value is List) {
        final list = value.map((item) => item.toString()).toList();
        await prefs.setStringList(key, list);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// 让主题、动效与手柄映射立即按新配置生效，无需重启。
  static Future<void> _reloadLiveState() async {
    // 导入 / 恢复默认后主题与动效可能变化：重建主题状态会同步刷新
    // AppTheme 的静态调色板与动画开关，并通知 MaterialApp 重建。
    await ThemeController.instance.load();
    await GamepadBindingService.instance.load(force: true);
  }

  /// 应用私有文档目录：Android 上形如
  /// `/data/user/0/com.retroengine.app/app_flutter`，无需存储权限。
  static Future<String> _documentsDir() async =>
      (await getApplicationDocumentsDirectory()).path;
}