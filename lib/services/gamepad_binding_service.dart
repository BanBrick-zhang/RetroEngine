import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/gamepad_binding.dart';
import 'preferences_service.dart';

/// 手柄按键映射的读写与变更通知。
///
/// 读取一次后缓存在内存里，设置页修改后立即生效：游戏库页面订阅本服务，
/// 重新读取 [bindings] 即可用新按键响应，无需重启应用。
class GamepadBindingService extends ChangeNotifier {
  GamepadBindingService._();

  static final GamepadBindingService instance = GamepadBindingService._();

  GamepadBindings _bindings = GamepadBindings.defaults;
  GamepadBindings get bindings => _bindings;

  bool _loaded = false;

  Future<GamepadBindings> load({bool force = false}) async {
    if (_loaded && !force) return _bindings;
    final raw = await PreferencesService.gamepadBindings;
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _bindings = GamepadBindings.fromJson(decoded);
        }
      } catch (_) {
        _bindings = GamepadBindings.defaults;
      }
    }
    _loaded = true;
    return _bindings;
  }

  /// 保存映射并通知订阅方；保存失败时抛给调用方展示。
  Future<void> save(GamepadBindings bindings) async {
    await PreferencesService.setGamepadBindings(jsonEncode(bindings.toJson()));
    _bindings = bindings;
    _loaded = true;
    notifyListeners();
  }

  /// 恢复默认映射。
  Future<void> reset() => save(GamepadBindings.defaults);
}