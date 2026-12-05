import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/gamepad_binding.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 手柄 A 键必须映射到「打开当前游戏」，改键后立即生效且能持久化。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await GamepadBindingService.instance.load(force: true);
  });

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
    expect(bindings.isDefault, isTrue);
  });

  test('改键后 A 从「打开」解绑，新键生效并落盘', () async {
    final service = GamepadBindingService.instance;
    var notified = 0;
    service.addListener(() => notified++);

    // 把「打开」改到 B 键：A 必须同时解绑，避免一个键触发两个动作。
    await service.save(
      service.bindings.rebind(
        GamepadAction.open,
        LogicalKeyboardKey.gameButtonB,
      ),
    );

    expect(notified, 1);
    expect(
      service.bindings.actionOf(LogicalKeyboardKey.gameButtonB),
      GamepadAction.open,
    );
    expect(service.bindings.actionOf(LogicalKeyboardKey.gameButtonA), isNull);
    expect(service.bindings.isDefault, isFalse);

    // 重启后（缓存失效）仍读到改后的映射。
    final restored = await GamepadBindingService.instance.load(force: true);
    expect(
      restored.actionOf(LogicalKeyboardKey.gameButtonB),
      GamepadAction.open,
    );
  });

  test('损坏或空旷的配置回落到默认映射而不是崩溃', () async {
    await PreferencesService.setGamepadBindings('not-json');
    final bindings = await GamepadBindingService.instance.load(force: true);
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonA),
      GamepadAction.open,
    );

    expect(GamepadBindings.fromJson(null).isDefault, isTrue);
    expect(GamepadBindings.fromJson(<String, dynamic>{}).isDefault, isTrue);
    // 未知键与非法值被忽略，未知动作沿用默认。
    final partial = GamepadBindings.fromJson(<String, dynamic>{
      'open': 'not-a-key-id',
      'unknown': 1,
    });
    expect(partial.keyOf(GamepadAction.open), LogicalKeyboardKey.gameButtonA);
  });

  test('重置恢复默认映射', () async {
    final service = GamepadBindingService.instance;
    await service.save(
      service.bindings.rebind(
        GamepadAction.menu,
        LogicalKeyboardKey.gameButtonY,
      ),
    );
    expect(service.bindings.isDefault, isFalse);

    await service.reset();
    expect(service.bindings.isDefault, isTrue);
    expect(
      jsonDecode((await PreferencesService.gamepadBindings)!) is Map,
      isTrue,
    );
  });
}
