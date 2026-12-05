import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/gamepad_binding.dart';
import '../services/gamepad_binding_service.dart';

/// 全局手柄导航兜底。
///
/// 必须挂在 `MaterialApp.builder` 里：它包住 Navigator，所有路由（详情页、
/// 设置页、工具页……）都在它的焦点子树内，按键事件从当前焦点向上冒泡时
/// 一定会经过这里。
///
/// - 返回键（默认 B，可在设置里重绑）/ Esc：退出当前页面，遵守页面的
///   `PopScope`，因此详情页「有改动才提示」之类逻辑不会被绕过。
/// - 确认键（默认 A）：页面上还没有任何控件被选中时，先把焦点交给第一个
///   可聚焦控件，避免「按 A 没反应」。
///
/// 页面自己已经处理过的按键（例如主界面用 B 收起焦点）不会走到这里。
class GamepadNavigationHandler extends StatefulWidget {
  const GamepadNavigationHandler({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<GamepadNavigationHandler> createState() =>
      _GamepadNavigationHandlerState();
}

class _GamepadNavigationHandlerState extends State<GamepadNavigationHandler> {
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final bindings = GamepadBindingService.instance.bindings;

    final isBack =
        key == bindings.keyOf(GamepadAction.back) ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack;
    if (isBack) {
      final navigator = widget.navigatorKey.currentState;
      // 主页没有上一级，保持不消费，让页面自己的逻辑（收起焦点等）生效。
      if (navigator == null || !navigator.canPop()) {
        return KeyEventResult.ignored;
      }
      navigator.maybePop();
      return KeyEventResult.handled;
    }

    final isOpen =
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.gameButtonA;
    if (isOpen) {
      final primary = FocusManager.instance.primaryFocus;
      // 焦点还停在路由作用域上，说明页面上没有任何可聚焦控件被选中。
      if (primary is FocusScopeNode && primary.nextFocus()) {
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: widget.child,
    );
  }
}

/// 页面级手柄支持。
///
/// 包在页面内容（通常是 Scaffold 的 body）外层：
/// - 进入页面后焦点先落在页面内容上，方向键直接可用，不会先跑去顶部的
///   返回按钮；
/// - 还没有选中具体控件时按 A，焦点交给页内第一个可聚焦控件。
class GamepadPageScope extends StatefulWidget {
  const GamepadPageScope({
    super.key,
    required this.child,
    this.autofocus = true,
    this.chromeFocusNode,
  });

  final Widget child;

  /// 进入页面是否自动把焦点交给页面内容。
  final bool autofocus;

  /// 顶栏（AppBar）里某个控件的焦点节点。
  ///
  /// 作用域只包 body：把顶栏也包进来会让第一下 ↓ 落到最靠上的顶栏按钮上
  /// （默认遍历从页面根节点出发时取「最靠上」的候选），内容区反而进不去。
  /// 代价是内容区按 ↑ 走到头之后遍历找不到顶栏，所以这里显式给一个落点：
  /// 内容区按 ↑ 走到顶投影时，焦点交给它，顶栏按钮也就能用手柄选中了。
  final FocusNode? chromeFocusNode;

  @override
  State<GamepadPageScope> createState() => _GamepadPageScopeState();
}

class _GamepadPageScopeState extends State<GamepadPageScope> {
  /// 必须是 [FocusScopeNode]：普通 [FocusNode] 会作为方向键遍历的候选参与
  /// 命中，而它的矩形覆盖整个页面，左右 / 上下移动会「吸」回这个根节点，
  /// 表现为方向键在页面里乱跳、永远进不到具体的设置项或卡片。
  final FocusScopeNode _node = FocusScopeNode(debugLabel: 'gamepad-page');

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bindings = GamepadBindingService.instance.bindings;
    final key = event.logicalKey;

    // ↑ 走到内容区顶部后继续按：把焦点交给顶栏落点。
    if (key == LogicalKeyboardKey.arrowUp) {
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null) return KeyEventResult.ignored;
      if (!identical(primary, _node) &&
          primary.focusInDirection(TraversalDirection.up)) {
        return KeyEventResult.handled;
      }
      final chrome = widget.chromeFocusNode;
      if (chrome == null || chrome.context == null) {
        return KeyEventResult.ignored;
      }
      chrome.requestFocus();
      return KeyEventResult.handled;
    }

    final isOpen =
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.gameButtonA;
    if (!isOpen) return KeyEventResult.ignored;
    // 已经选中了具体控件：不消费，交给控件自己的 ActivateIntent。
    if (!_node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (_node.nextFocus()) return KeyEventResult.handled;
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      node: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      child: widget.child,
    );
  }
}
