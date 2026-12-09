import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
  // 弹窗里的方向键必须自己算：见 [moveFocusWithin]。
  if (isInDialogRoute(primary)) {
    final scope = primary.nearestScope;
    if (scope != null) return moveFocusWithin(scope, direction, from: primary);
    return false;
  }
  // 只能用遍历 API 的返回值判断成败：焦点变更要到下一个微任务才真正落地，
  // 这里同步比较 `primaryFocus` 前后值，拿到的永远是「没变」。
  return primary.focusInDirection(direction);
}

/// 焦点当前是否落在对话框 / 底部弹层这类 `PopupRoute` 里。
///
/// 页面路由（`MaterialPageRoute`）不算：它们有自己的方向键语义钩子。
bool isInDialogRoute(FocusNode node) {
  final context = node.context;
  if (context == null) return false;
  final route = ModalRoute.of(context);
  return route is PopupRoute && !route.fullscreenDialog;
}

/// 作用域内所有「真的能被选中」的控件，按阅读顺序（先上、再左）排列。
///
/// 只用 `traversalDescendants` 的树顺序不可靠：`AlertDialog` 的按钮排在
/// 内容之后却常常是第一个被拿到的候选，焦点一落上去就再也走不出来。
List<FocusNode> focusableControlsIn(FocusScopeNode scope) {
  final list = <FocusNode>[];
  for (final node in scope.descendants) {
    if (node is FocusScopeNode) continue;
    if (!node.canRequestFocus || node.skipTraversal) continue;
    if (node.context == null) continue;
    list.add(node);
  }
  list.sort(compareFocusNodesByReadingOrder);
  return list;
}

/// 阅读顺序比较：同一行按左右，否则按上下；没布局的排最后。
int compareFocusNodesByReadingOrder(FocusNode a, FocusNode b) {
  final ra = a.rect;
  final rb = b.rect;
  if (ra.isEmpty && rb.isEmpty) return 0;
  if (ra.isEmpty) return 1;
  if (rb.isEmpty) return -1;
  if (rowsOverlap(ra, rb)) return ra.left.compareTo(rb.left);
  return ra.top.compareTo(rb.top);
}

/// 两个矩形在纵向上是否有重叠（重叠即视为同一行）。
bool rowsOverlap(Rect a, Rect b) {
  final top = a.top > b.top ? a.top : b.top;
  final bottom = a.bottom < b.bottom ? a.bottom : b.bottom;
  return bottom - top > 0;
}

/// 在 [scope] 内部沿 [direction] 移动焦点，返回是否真的移动了。
///
/// 自己按几何关系挑候选，绕开 `FocusTraversalGroup` 的分隔；[wrap] 为真时
/// 走到尽头回绕到另一端，保证「一直按着能循环」，也保证焦点不会逃出弹窗。
bool moveFocusWithin(
  FocusScopeNode scope,
  TraversalDirection direction, {
  FocusNode? from,
  bool wrap = true,
}) {
  final all = focusableControlsIn(scope);
  if (all.isEmpty) return false;
  final anchor = from ?? FocusManager.instance.primaryFocus;
  // 当前持焦的控件偶尔过不了 `canRequestFocus` 这道筛（比如刚被禁用、或只是
  // 个承载焦点的容器），但它仍是方向计算的起点，得留在候选里。
  if (anchor != null &&
      anchor is! FocusScopeNode &&
      anchor.context != null &&
      !all.contains(anchor)) {
    all.add(anchor);
    all.sort(compareFocusNodesByReadingOrder);
  }
  final start = anchor == null || !all.contains(anchor) ? null : anchor;
  if (start == null) {
    final first = all.first;
    if (first.hasPrimaryFocus) return false;
    first.requestFocus();
    revealInViewport(first.context);
    return true;
  }
  // 上下键走「阅读顺序」而不是几何就近：双栏表单里按几何找「最近的下方项」
  // 会跨列乱跳——右栏最后一项直接落到按钮栏，左栏整列永远选不到，
  // 表现为「焦点只在取消和顶部来回跳」。按顺序一格一格走才能保证每项可达。
  final target = direction == TraversalDirection.up ||
          direction == TraversalDirection.down
      ? nextInReadingOrder(all, start, direction, wrap: wrap)
      : _nextByGeometry(all, start, direction, wrap: wrap);
  if (target == null || identical(target, start)) return false;
  target.requestFocus();
  revealInViewport(target.context);
  return true;
}

/// 把控件滚进可视区，只在它确实露不出来时才动。
///
/// 不用 `Scrollable.ensureVisible(…, duration: …)`，也不用 `animateTo`：
/// 折叠分组展开时同一帧里还有 `AnimatedSize` 在改内容高度，带动画的目标偏移
/// 会被随后的 `beginActivity` 顶掉，实测表现为「焦点已经跳到屏幕外、列表却
/// 一点没滚」——设置页滚到底展开最后一组后就是这种情况。这里直接对最近的
/// 可滚动容器取偏移并 jumpTo，一次到位且不受同帧重建影响。
void revealInViewport(BuildContext? context) {
  if (context == null) return;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return;
  final position = Scrollable.maybeOf(context)?.position;
  if (position == null || !position.hasPixels) return;
  final viewport = RenderAbstractViewport.maybeOf(box);
  if (viewport == null) return;
  final current = position.pixels;
  // leading：把控件上沿贴到视口上沿所需的偏移；trailing：把下沿贴到
  // 视口下沿所需的偏移。trailing ≤ leading，落在两者之间就是「已经可见」。
  final leading = viewport.getOffsetToReveal(box, 0).offset;
  final trailing = viewport.getOffsetToReveal(box, 1).offset;
  final double target;
  if (current > leading + 0.5) {
    target = leading; // 控件在视口上方
  } else if (current < trailing - 0.5) {
    target = trailing; // 控件在视口下方
  } else {
    return;
  }
  final clamped =
      target.clamp(position.minScrollExtent, position.maxScrollExtent);
  if ((clamped - current).abs() < 0.5) return;
  position.jumpTo(clamped);
}

/// 按阅读顺序取上 / 下相邻的可聚焦控件。
///
/// `all` 已由 [compareFocusNodesByReadingOrder] 排好（先按行带、行内再按左右），
/// 因此「下一项」就是数组里的下一个：无论单栏、双栏还是表单里混了按钮栏，
/// 每按一次恰好前进一项，不会隔行、也不会整列跳过。
FocusNode? nextInReadingOrder(
  List<FocusNode> all,
  FocusNode from,
  TraversalDirection direction, {
  required bool wrap,
}) {
  final index = all.indexOf(from);
  final forward = direction == TraversalDirection.down;
  final next = index < 0
      ? (forward ? 0 : all.length - 1)
      : index + (forward ? 1 : -1);
  if (next < 0 || next >= all.length) {
    if (!wrap) return null;
    return forward ? all.first : all.last;
  }
  return all[next];
}

FocusNode? _nextByGeometry(
  List<FocusNode> all,
  FocusNode from,
  TraversalDirection direction, {
  required bool wrap,
}) {
  FocusNode? best;
  var bestScore = double.infinity;
  final a = from.rect;
  for (final candidate in all) {
    if (identical(candidate, from)) continue;
    final b = candidate.rect;
    if (a.isEmpty || b.isEmpty) continue;
    final double along;
    final double across;
    switch (direction) {
      case TraversalDirection.up:
        if (b.center.dy >= a.center.dy) continue;
        along = a.center.dy - b.center.dy;
        across = (b.center.dx - a.center.dx).abs();
      case TraversalDirection.down:
        if (b.center.dy <= a.center.dy) continue;
        along = b.center.dy - a.center.dy;
        across = (b.center.dx - a.center.dx).abs();
      case TraversalDirection.left:
        if (b.center.dx >= a.center.dx) continue;
        along = a.center.dx - b.center.dx;
        across = (b.center.dy - a.center.dy).abs();
      case TraversalDirection.right:
        if (b.center.dx <= a.center.dx) continue;
        along = b.center.dx - a.center.dx;
        across = (b.center.dy - a.center.dy).abs();
    }
    final score = along + across * 2;
    if (score < bestScore) {
      bestScore = score;
      best = candidate;
    }
  }
  if (best != null || !wrap) return best;
  switch (direction) {
    case TraversalDirection.up:
    case TraversalDirection.left:
      return all.last;
    case TraversalDirection.down:
    case TraversalDirection.right:
      return all.first;
  }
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
/// 分支把焦点带出来。这里按阅读顺序找第一个真实控件，结果确定。
bool focusFirstControlIn(FocusScopeNode scope) {
  // 按阅读顺序挑：弹窗里树顺序的第一个往往是底部按钮栏，焦点落上去就是死路。
  for (final FocusNode node in focusableControlsIn(scope)) {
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
/// 全局「是否出现过手柄」状态。
///
/// 手柄提示条（见 `console_panel.dart`）要不要占用屏幕底部空间，取决于用户
/// 是不是真在用柄。Android 在手柄拔出时不会给任何回调，所以一旦检测到就长期
/// 保留——拔掉头柄后提示突然消失，比一直显示更容易让人困惑。
///
/// 库页原本自己维护了一份同样的标记，但弹窗 / 设置页拿不到，这里上移成全局。
class GamepadPresence extends ChangeNotifier {
  GamepadPresence._();

  static final GamepadPresence instance = GamepadPresence._();

  /// 手柄（含虚拟手柄映射）会发出的按键；纯键盘按键不计入。
  ///
  /// 方向键不作为判据：键盘同样会发方向键，且新版 Flutter 已移除
  /// `gameButtonDpad*` 常量，手柄方向键会以 arrow 键上报。
  static final Set<LogicalKeyboardKey> gamepadKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.gameButtonB,
    LogicalKeyboardKey.gameButtonX,
    LogicalKeyboardKey.gameButtonY,
    LogicalKeyboardKey.gameButtonLeft1,
    LogicalKeyboardKey.gameButtonLeft2,
    LogicalKeyboardKey.gameButtonRight1,
    LogicalKeyboardKey.gameButtonRight2,
    LogicalKeyboardKey.gameButtonSelect,
    LogicalKeyboardKey.gameButtonStart,
    LogicalKeyboardKey.gameButtonMode,
    LogicalKeyboardKey.gameButtonThumbLeft,
    LogicalKeyboardKey.gameButtonThumbRight,
  };

  bool _detected = false;

  bool get detected => _detected;

  /// 原生轴（十字键 / 摇杆）输入一定来自手柄或映射工具。
  void markDetected() {
    if (_detected) return;
    _detected = true;
    notifyListeners();
  }

  /// 由全局按键处理调用：只有真正的手柄按键（或用户自定义的绑定键）才算。
  void observe(LogicalKeyboardKey key) {
    if (_detected) return;
    if (!gamepadKeys.contains(key) &&
        GamepadBindingService.instance.bindings.actionOf(key) == null) {
      return;
    }
    markDetected();
  }
}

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

/// 方向输入的来源通道：手柄十字键可能同时走键盘事件与原生轴事件。
enum _DirectionSource { key, axis }

class _GamepadNavigationHandlerState extends State<GamepadNavigationHandler> {
  /// 原生「轴」方向输入（见 [GamepadAxisService]）。
  StreamSubscription<TraversalDirection>? _axisSubscription;

  /// 最近一次处理过的方向、时间与来源，用于合并「同一次按键的两条通道」。
  ///
  /// 不少手柄会把十字键**同时**报成 `KEYCODE_DPAD_*`（KeyEvent）和
  /// `AXIS_HAT_*`（MotionEvent），两边各走一条链路进 Flutter。同一方向
  /// 隔几毫秒来两次，焦点就会一格变两格——「按一下跳过两个栏目」。
  ///
  /// 只合并**不同通道**的紧邻重复：同一条通道自己连发（按住方向键的连按、
  /// 轴的长按重复）必须照常逐格移动，否则快速连按会丢键。窗口取得很短
  /// （一帧左右），两条通道的同一物理按键基本都落在这个范围内。
  TraversalDirection? _lastDirection;
  _DirectionSource? _lastDirectionSource;
  int _lastDirectionAtMs = 0;

  bool _isEchoFromOtherChannel(
    TraversalDirection direction,
    _DirectionSource source,
  ) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final echo =
        _lastDirection == direction &&
        _lastDirectionSource != null &&
        _lastDirectionSource != source &&
        now - _lastDirectionAtMs <= 24;
    _lastDirection = direction;
    _lastDirectionSource = source;
    _lastDirectionAtMs = now;
    return echo;
  }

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
    GamepadPresence.instance.markDetected();
    // 轴输入不经过键盘，框架不会自动切到「传统高亮」，焦点框得手动点亮，
    // 否则方向键明明动了、用户却看不见选中的是哪一项。
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    // 同一次按键已经由 KeyEvent 那条路走过：这次只吞掉，不再移动第二格。
    if (_isEchoFromOtherChannel(direction, _DirectionSource.axis)) return;
    // 先把方向交给当前页面：轴事件不是 KeyEvent，页面的方向键逻辑收不到，
    // 只有真的没人处理时才退回默认遍历。
    if (GamepadDirectionHooks.dispatch(direction)) return;
    moveFocusInDirection(direction);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final bindings = GamepadBindingService.instance.bindings;
    GamepadPresence.instance.observe(key);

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
      // 原生「轴」已经报过这次方向：这里必须把手伸出的事件吞掉（返回
      // handled），不能只是不移动——否则事件继续冒泡到 WidgetsApp 默认的
      // Shortcuts，又走一次 DirectionalFocusIntent，照样跳两格。
      if (_isEchoFromOtherChannel(direction, _DirectionSource.key)) {
        return KeyEventResult.handled;
      }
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
    this.initialFocusNode,
    this.contentFocusNode,
    this.sequentialVertical = false,
  });

  final Widget child;

  /// 上下键是否按「整页阅读顺序」逐项移动。
  ///
  /// 默认的框架 `focusInDirection` 按几何就近选目标，在长列表 + 折叠分组里
  /// 容易跨列乱跳：设置页把最后一组展开后按 ↓，焦点会跳到上方的卡片标题，
  /// 跟随焦点的自动滚动顺势把列表拉回顶部，刚展开的内容直接被滚出屏幕、
  /// 再也回不去。开启本选项后 ↑/↓ 一格一项、顺序稳定，滚动只向下推进。
  final bool sequentialVertical;

  /// 进入页面是否自动把焦点交给页面内容。
  final bool autofocus;

  /// 进页面后的默认落点（例如详情页的「开始游戏」按钮）。
  ///
  /// 传了这个节点时，帧尾优先把焦点交给它，而不是把焦点留在作用域上；
  /// 节点还没挂上（首帧骨架 / 内容仍在加载）时会自动重试几帧。
  final FocusNode? initialFocusNode;

  /// 内容区的焦点作用域。
  ///
  /// 页面刚进来时焦点停在本作用域根节点上，此时按 ↑/↓ 需要知道「进哪一栏」。
  /// 不指定的话只能按整页阅读顺序取第一项，而设置页的分组栏排在内容列左边，
  /// 结果第一下永远落在分组栏上、进不去设置项。
  final FocusScopeNode? contentFocusNode;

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
    if (widget.initialFocusNode != null) {
      // 默认落点要等布局完成、节点挂上焦点树之后才能 requestFocus。
      // 内容首帧可能还是骨架 / 加载态，所以给几帧重试。
      WidgetsBinding.instance.addPostFrameCallback((_) => _claimInitial(4));
    }
  }

  /// 把焦点交给 [GamepadPageScope.initialFocusNode]；节点还没挂上时下一帧再试。
  void _claimInitial(int attempts) {
    if (!mounted || !widget.autofocus) return;
    if (_route != null && !_route!.isCurrent) return;
    final target = widget.initialFocusNode;
    if (target != null && target.context != null) {
      // 已经有具体控件持焦（用户抢先操作过 / 从其它页面返回）就不再抢回来；
      // 焦点还在某个作用域上（刚 push 进来时的路由作用域、本页作用域）
      // 说明还没有「当前选中项」，这时才把焦点交给默认落点。
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary is! FocusScopeNode) return;
      target.requestFocus();
      return;
    }
    if (attempts <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _claimInitial(attempts - 1),
    );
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
    if (direction != TraversalDirection.up &&
        direction != TraversalDirection.down) {
      return false;
    }
    if (widget.sequentialVertical) {
      return _moveSequential(direction);
    }
    if (direction != TraversalDirection.up) return false;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    if (!identical(primary, _node) &&
        primary.focusInDirection(TraversalDirection.up)) {
      return true;
    }
    return _focusChrome();
  }

  /// 按阅读顺序逐项移动焦点，走到两端回绕（一直按着能循环）。
  ///
  /// 候选集合限定在焦点当前所在的子作用域里：设置页的分组栏和内容列同属
  /// 页面作用域，若按整页顺序走，↑/↓ 会在左右两栏之间来回跳，刚展开的
  /// 底部卡片会被反向带到列表顶部。内容列有自己的 FocusScope，分组栏没有，
  /// 所以焦点在分组栏时退回框架的几何遍历（竖排单列，本来就选得对）。
  bool _moveSequential(TraversalDirection direction) {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || identical(primary, _node)) {
      final entry = widget.contentFocusNode ?? _node;
      return moveFocusWithin(entry, direction, wrap: true);
    }
    final scope = primary.enclosingScope;
    if (scope == null || identical(scope, _node)) {
      if (primary.focusInDirection(direction)) return true;
      return direction == TraversalDirection.up && _focusChrome();
    }
    if (moveFocusWithin(scope, direction, from: primary, wrap: true)) {
      return true;
    }
    if (primary.focusInDirection(direction)) return true;
    return direction == TraversalDirection.up && _focusChrome();
  }

  bool _focusChrome() {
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

    // ↑ / ↓：默认 ↑ 走到内容区顶部后继续按交给顶栏落点；
    // 开启 sequentialVertical 时整页按阅读顺序逐项移动。
    final vertical = key == LogicalKeyboardKey.arrowUp
        ? TraversalDirection.up
        : key == LogicalKeyboardKey.arrowDown
            ? TraversalDirection.down
            : null;
    if (vertical != null && widget.sequentialVertical) {
      return _moveSequential(vertical)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (vertical == TraversalDirection.up) {
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null) return KeyEventResult.ignored;
      if (!identical(primary, _node) &&
          primary.focusInDirection(TraversalDirection.up)) {
        return KeyEventResult.handled;
      }
      return _focusChrome()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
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
