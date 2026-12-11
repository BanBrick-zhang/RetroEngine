import '../models/gamepad_binding.dart';

/// 手柄按键映射的读取入口。
///
/// 自定义改键功能已移除：全局统一使用 [GamepadBindings.defaults]，
/// 本服务只保留读取接口，各界面的调用方式保持不变。
class GamepadBindingService {
  GamepadBindingService._();

  static final GamepadBindingService instance = GamepadBindingService._();

  GamepadBindings get bindings => GamepadBindings.defaults;

  /// 兼容启动与测试的初始化调用：始终返回默认映射。
  Future<GamepadBindings> load({bool force = false}) async => bindings;
}
