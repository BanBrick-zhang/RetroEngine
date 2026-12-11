import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/gamepad_binding.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';

/// 手柄按键映射功能已移除：全局固定使用默认映射，
/// 这里只保证默认动作键与读取入口行为不变。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认映射：A 确认、B 返回、X 搜索、方向键切换游戏、L/R 切换标签、START 菜单', () {
    final bindings = GamepadBindings.defaults;
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonA),
      GamepadAction.open,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonB),
      GamepadAction.back,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonX),
      GamepadAction.search,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.arrowLeft),
      GamepadAction.prevGame,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.arrowRight),
      GamepadAction.nextGame,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonLeft1),
      GamepadAction.prevPlatform,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonRight1),
      GamepadAction.nextPlatform,
    );
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonStart),
      GamepadAction.menu,
    );
  });

  test('服务始终返回默认映射，load 兼容既有调用', () async {
    final service = GamepadBindingService.instance;
    expect(identical(service.bindings, GamepadBindings.defaults), isTrue);
    expect(await service.load(force: true), GamepadBindings.defaults);
  });
}
