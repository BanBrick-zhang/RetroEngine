import 'package:flutter/services.dart';

/// 手柄 / 键盘可以触发的库操作。
enum GamepadAction {
  /// 打开当前焦点或当前页游戏。
  open,

  /// 添加 ROM。
  addRom,

  /// 切换到上一个平台。
  prevPlatform,

  /// 切换到下一个平台。
  nextPlatform,

  /// 打开侧边菜单（设置 / 工具入口）。
  menu,
}

extension GamepadActionInfo on GamepadAction {
  String get label {
    switch (this) {
      case GamepadAction.open:
        return '打开游戏';
      case GamepadAction.addRom:
        return '添加 ROM';
      case GamepadAction.prevPlatform:
        return '上一个平台';
      case GamepadAction.nextPlatform:
        return '下一个平台';
      case GamepadAction.menu:
        return '打开菜单';
    }
  }

  String get description {
    switch (this) {
      case GamepadAction.open:
        return '在游戏库中按下即可进入详情页';
      case GamepadAction.addRom:
        return '把 ROM 文件导入当前平台';
      case GamepadAction.prevPlatform:
        return '按顺序向前切换平台标签';
      case GamepadAction.nextPlatform:
        return '按顺序向后切换平台标签';
      case GamepadAction.menu:
        return '打开侧边菜单，进入设置与工具';
    }
  }

  String get id => name;

  static GamepadAction? fromId(String? id) {
    if (id == null) return null;
    for (final action in GamepadAction.values) {
      if (action.name == id) return action;
    }
    return null;
  }
}

/// 手柄按键映射：动作 → 物理键。
///
/// 只保存 [LogicalKeyboardKey.keyId]，跨设备读取时用
/// [LogicalKeyboardKey.findKeyByKeyId] 还原，避免直接序列化对象。
class GamepadBindings {
  const GamepadBindings(Map<GamepadAction, LogicalKeyboardKey> bindings)
      : _bindings = bindings;

  final Map<GamepadAction, LogicalKeyboardKey> _bindings;

  /// 默认映射：A 打开、X 添加、L1/R1 切平台、START 菜单。
  static const GamepadBindings defaults = GamepadBindings(<GamepadAction,
      LogicalKeyboardKey>{
    GamepadAction.open: LogicalKeyboardKey.gameButtonA,
    GamepadAction.addRom: LogicalKeyboardKey.gameButtonX,
    GamepadAction.prevPlatform: LogicalKeyboardKey.gameButtonLeft1,
    GamepadAction.nextPlatform: LogicalKeyboardKey.gameButtonRight1,
    GamepadAction.menu: LogicalKeyboardKey.gameButtonStart,
  });

  LogicalKeyboardKey keyOf(GamepadAction action) =>
      _bindings[action] ?? defaults._bindings[action]!;

  /// 某个键被绑定到的动作；同一按键只允许绑定一个动作。
  GamepadAction? actionOf(LogicalKeyboardKey key) {
    for (final action in GamepadAction.values) {
      if (keyOf(action) == key) return action;
    }
    return null;
  }

  /// 重新绑定：把 [action] 指向 [key]，并从其它动作上解绑该键。
  GamepadBindings rebind(GamepadAction action, LogicalKeyboardKey key) {
    final next = <GamepadAction, LogicalKeyboardKey>{};
    for (final item in GamepadAction.values) {
      final current = keyOf(item);
      if (item == action) {
        next[item] = key;
      } else if (current != key) {
        next[item] = current;
      } else {
        // 该键原来属于别的动作：回退到该动作的默认键，避免出现空绑定。
        next[item] = defaults.keyOf(item) == key
            ? LogicalKeyboardKey.gameButtonB
            : defaults.keyOf(item);
      }
    }
    return GamepadBindings(next);
  }

  /// 是否与默认映射一致。
  bool get isDefault {
    for (final action in GamepadAction.values) {
      if (keyOf(action) != defaults.keyOf(action)) return false;
    }
    return true;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        for (final action in GamepadAction.values)
          action.name: keyOf(action).keyId,
      };

  static GamepadBindings fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return defaults;
    final parsed = <GamepadAction, LogicalKeyboardKey>{};
    for (final action in GamepadAction.values) {
      final raw = json[action.name];
      final id = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
      final key = id == null ? null : LogicalKeyboardKey.findKeyByKeyId(id);
      parsed[action] = key ?? defaults.keyOf(action);
    }
    return GamepadBindings(parsed);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! GamepadBindings) return false;
    for (final action in GamepadAction.values) {
      if (keyOf(action) != other.keyOf(action)) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
        GamepadAction.values.map((action) => keyOf(action).keyId),
      );

  /// 便于界面展示的按键名：优先使用物理键标签（A / X / L1）。
  static String labelOf(LogicalKeyboardKey key) {
    final label = key.keyLabel;
    if (label.isNotEmpty) return label;
    return key.debugName ?? '未知按键';
  }
}