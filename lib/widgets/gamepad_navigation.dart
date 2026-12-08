import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/gamepad_binding.dart';
import '../services/gamepad_axis_service.dart';
import '../services/gamepad_binding_service.dart';

/// 方向移动的唯一入口：键盘方向键、手柄方向键、原生「轴」事件都走这里。
///
/// 返回焦点是否真的移动了。**没移动时调用方不能消费按键**：方向键在部分页面
/// 带额外语义（主界面 ← / → 切换游戏），吞掉会让按键彻底失效。
bool moveFocusInDirection(TraversalDirection direction) {
  final manager = FocusManager.instance;
  final primary = manager.primaryFocus;
  // 还没有任何控件拿到焦点（冷启动、从后台回来）：先沉到第一个控件。
  if (primary == null) return focusFirstControlIn(manager.rootScope);
  if (primary is FocusScopeNode) {
    // 作用域本身不参与方向遍历，`focusInDirection` 以它为起点算出来的候选
    // 往往还是它自己：事件被消费掉，画面却一动不动。直接沉到第一个控件。
    if (focusFirstControlIn(primary)) return true;
    return focusFirstControlIn(manager.rootScope);
  }
  // 只能用遍历 API 的返回值判断成败：焦点变更要到下一个微任务才真正落地，
  // 这里同步比较 `primaryFocus` 前后值，拿到的永远是「没变」。
  return primary.focusInDirection(direction);
}

/// 页面级「方向键语义」钩子。
///
/// 十字键被手柄报成 `AXIS_HAT_X/Y` 时只有 [GamepadAxisService] 的方向事件，
/// 不会产生任何 KeyEvent，于是页面里针对方向键写的逻辑（轮播左右翻页、主界面
/// ← / → 切换游戏、↑ 把焦点交给顶栏）全部收不到事件——表现就是「选项栏、
/// 设置页里方向键好用，一回到主界面就完全没反应」。
///
/// 页面把方向键语义注册到这里，轴事件会像按键一样先交给页面；页面返回 true
/// 表示已消费，没消费才做默认的方向遍历。
class GamepadDirectionHooks {
  GamepadDirectionHooks._();

  static final List<GamepadDirectionHandler> _handlers =
      <GamepadDirectionHandler>[];

  /// 注册一个页面级方向处理函数（重复注册无副作用）。
  static void add(GamepadDirectionHandler handler) {
    if (!_handlers.contains(handler)) _handlers.add(handler);
  }

  /// 注销（页面 `dispose` 时调用）。
  static void remove(GamepadDirectionHandler handler) {
    _handlers.remove(handler);
  }

  /// 从最后注册的页面开始询问，第一个消费掉方向事件的生效。
  static bool dispatch(TraversalDirection direction) {
    for (var i = _handlers.length - 1; i >= 0; i--) {
      if (_handlers[i](direction)) return true;
    }
    return false;
  }
}

/// 页面级方向处理函数，返回是否已消费该方向。
typedef GamepadDirectionHandler = bool Function(TraversalDirection direction);

/// 把焦点交给 [scope] 里第一个真正可聚焦的控件，返回是否成功。
///
/// 不能用 `FocusScopeNode.nextFocus()`：作用域「自己持有焦点、但还没有
/// focusedChild」时它直接返回 false——这恰好就是冷启动后的状态，于是兜底
/// 看起来生效了、实际一步都没走，方向键从此再无反应，而 A 键仍能靠别的
/// 分支把焦点带出来。这里按遍历顺序找第一个真实控件，结果确定。
bool focusFirstControlIn(FocusScopeNode scope) {
  for (final FocusNode node in scope.traversalDescendants) {
    if (node is FocusScopeNode) continue;
    if (!node.canRequestFocus || node.context == null) continue;
    node.requestFocus();
    // 请求发出就返回，不能再用 `node.hasFocus` 确认：`requestFocus()` 的效果
    // 在微任务里才生效，这里同步读一定是 false，循环会继续往下走，焦点被
    // 一路推到作用域里最后一个控件上（于是「第一下方向键」直接跳到底部）。
    return true;
  }
  return false;
}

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
  /// 原生「轴」方向输入（见 [GamepadAxisService]）。
  StreamSubscription<TraversalDirection>? _axisSubscription;

  @override
  void initState() {
    super.initState();
    GamepadAxisService.instance.bind();
    _axisSubscription = GamepadAxisService.instance.directions.listen(
      _onAxisDirection,
    );
  }

  @override
  void dispose() {
    _axisSubscription?.cancel();
    super.dispose();
  }

  /// 手柄把十字键报成轴（hat / 摇杆轴）时不会产生任何 KeyEvent，只能由原生
  /// 读轴后送到这里，语义与键盘方向键完全一致。
  void _onAxisDirection(TraversalDirection direction) {
    // 轴输入不经过键盘，框架不会自动切到「传统高亮」，焦点框得手动点亮，
    // 否则方向键明明动了、用户却看不见选中的是哪一项。
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    // 先把方向交给当前页面：轴事件不是 KeyEvent，页面的方向键逻辑收不到，
    // 只有真的没人处理时才退回默认遍历。
    if (GamepadDirectionHooks.dispatch(direction)) return;
    moveFocusInDirection(direction);
  }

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
      if (primary is FocusScopeNode && focusFirstControlIn(primary)) {
        return KeyEventResult.handled;
      }
    }

    // 方向键：焦点停在作用域上（页面上还没有控件被选中）时，方向键遍历拿
    // 作用域当起点找不到候选，表现为「刚打开应用时只有方向键没反应，摸一下
    // 屏幕就好了」。这里统一兜底，并且只在焦点真的移动时才消费按键。
    final direction = _directionOf(key);
    if (direction != null) {
      // 手柄方向键同样是方向输入，得亮起焦点框，否则明明动了却看不见选中的
      // 是哪一项（键盘输入时框架会自动切传统高亮，手柄按键不一定）。
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      // 与原生「轴」输入保持一致：先让当前页面自己的方向键语义生效
      // （库页的轮播翻页 / 网格移动、详情页的横向切换……）。
      //
      // 页面的方向键处理挂在内容区 FocusScope 的 onKeyEvent 上，只有焦点位于
      // 该作用域内部时才会被调用。焦点一旦被顶栏 / 侧栏 / 路由作用域拿走
      // （刚启动、刚返回、卡片被重建），页面就再也收不到方向键——这正是
      // 「上下左右完全没反应，A / START 却正常」的根源。改成全局分发后，
      // 只要库页还在栈顶，方向键就一定能落到它的语义里。
      if (GamepadDirectionHooks.dispatch(direction)) {
        return KeyEventResult.handled;
      }
      if (moveFocusInDirection(direction)) {
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// 上下左右四个方向键（手柄方向键与键盘方向键是同一组逻辑键）。
  static TraversalDirection? _directionOf(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowUp) return TraversalDirection.up;
    if (key == LogicalKeyboardKey.arrowDown) return TraversalDirection.down;
    if (key == LogicalKeyboardKey.arrowLeft) return TraversalDirection.left;
    if (key == LogicalKeyboardKey.arrowRight) return TraversalDirection.right;
    return null;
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

class _GamepadPageScopeState extends State<GamepadPageScope>
    with WidgetsBindingObserver {
  /// 必须是 [FocusScopeNode]：普通 [FocusNode] 会作为方向键遍历的候选参与
  /// 命中，而它的矩形覆盖整个页面，左右 / 上下移动会「吸」回这个根节点，
  /// 表现为方向键在页面里乱跳、永远进不到具体的设置项或卡片。
  final FocusScopeNode _node = FocusScopeNode(debugLabel: 'gamepad-page');

  /// 当前页面路由，用于判断页面是否还在栈顶（顶上有对话框时不抢焦点）。
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 十字键被报成轴的手柄没有 KeyEvent，页面自己的方向语义要靠这个钩子补上。
    GamepadDirectionHooks.add(_handleAxisDirection);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    GamepadDirectionHooks.remove(_handleAxisDirection);
    WidgetsBinding.instance.removeObserver(this);
    _node.dispose();
    super.dispose();
  }

  /// 轴方向（`AXIS_HAT_X/Y`）与方向键同语义：内容区顶部再按 ↑ 交给顶栏。
  bool _handleAxisDirection(TraversalDirection direction) {
    if (!mounted) return false;
    if (_route != null && !_route!.isCurrent) return false;
    if (direction != TraversalDirection.up) return false;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    if (!identical(primary, _node) &&
        primary.focusInDirection(TraversalDirection.up)) {
      return true;
    }
    final chrome = widget.chromeFocusNode;
    if (chrome == null || chrome.context == null) return false;
    chrome.requestFocus();
    return true;
  }

  /// 回到前台后把焦点收回页面内容。
  ///
  /// 从模拟器 / 系统设置等其它应用返回时，路由作用域常常重新变成「唯一焦点」，
  /// 页面的 [_onKey] 收不到任何按键，用户看到的就是「手柄失灵，得先点一下
  /// 屏幕」。这里在 resumed 后补一次焦点，冷启动与返回前台都能覆盖。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!mounted || !widget.autofocus) return;
    // 页面上面还压着对话框 / 其它路由时，焦点归它们，不抢回来。
    if (_route != null && !_route!.isCurrent) return;
    if (widget.chromeFocusNode?.hasFocus ?? false) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _node.hasFocus) return;
      _node.requestFocus();
    });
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
