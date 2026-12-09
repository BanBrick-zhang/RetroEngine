import 'package:flutter/material.dart';

import 'gamepad_navigation.dart';

/// 让对话框可被手柄操作的包装层。
///
/// 直接用 `showDialog` 弹出的对话框在手柄下往往是「看得见、点不动」的：
///
/// 1. 弹窗刚打开时焦点停在路由自己的 `FocusScope` 上，没有任何一行被选中；
/// 2. 内容是异步加载的（模拟器列表要问原生），首帧根本没有可聚焦控件；
/// 3. 底层页面注册的方向钩子还在链表里，触屏设备上高亮模式又一直是 touch，
///    页面里「不是 traditional 就不聚焦」的判断永远不成立——方向事件被页面
///    吞掉，焦点留在背景，看起来就是「焦点进不去弹窗」。
///
/// 这里把整个弹窗包进一个作用域：
///
/// - 打开即把焦点交给弹窗内**几何位置最靠前**的控件（内容异步加载时逐帧重试）；
/// - 注册到 [GamepadDirectionHooks] 末位，键盘方向键与原生轴事件都先由它接管，
///   用 [moveFocusWithin] 按几何关系决定下一站、到边回绕，既不被
///   `AlertDialog` 按钮栏的 `FocusTraversalGroup` 困住，也不会逃到背景页面；
/// - 强制传统高亮模式，保证焦点框可见。
class GamepadDialogScope extends StatefulWidget {
  const GamepadDialogScope({
    super.key,
    required this.child,
    this.autofocusFirst = true,
    this.wrapAround = true,
  });

  final Widget child;

  /// 打开时是否自动把焦点交给弹窗内的第一个控件。
  final bool autofocusFirst;

  /// 方向键走到尽头时是否回绕到另一端。
  final bool wrapAround;

  @override
  State<GamepadDialogScope> createState() => _GamepadDialogScopeState();
}

class _GamepadDialogScopeState extends State<GamepadDialogScope> {
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'gamepad-dialog');

  /// 弹窗内容是异步加载的（模拟器列表要问原生），首帧可能一个控件都没有，
  /// 因此分几帧重试；一旦用户或内容自己把焦点挪走就不再干预。
  static const int _maxClaimAttempts = 24;
  int _claimAttempts = 0;
  bool _claimed = false;

  @override
  void initState() {
    super.initState();
    GamepadDirectionHooks.add(_handleDirection);
    // 手柄输入一律按传统（键盘）模式画焦点环，否则在触屏设备上焦点不可见。
    // 必须留到帧末：改高亮策略会通知一批 InkResponse 重建，在 build 期间调用
    // 就是「setState() called during build」。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      if (widget.autofocusFirst) _claim();
    });
  }

  @override
  void dispose() {
    GamepadDirectionHooks.remove(_handleDirection);
    _scope.dispose();
    super.dispose();
  }

  /// 焦点是否落在本弹窗内。
  bool get _ownsFocus {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    return primary == _scope || _scope.descendants.contains(primary);
  }

  /// 弹窗内所有真实可聚焦控件，按阅读顺序（先上后左）排列。
  List<FocusNode> _candidates() => focusableControlsIn(_scope);

  static bool _insideEditable(FocusNode? node) {
    final context = node?.context;
    if (context == null) return false;
    // 文本框的焦点节点是 EditableText 的子节点，只能沿元素树往上找。
    return context.widget is EditableText ||
        context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// 接管弹窗内的方向键（键盘与原生轴两条通道都会走到这里）。
  ///
  /// 走不动也照样消费：让事件冒泡出去只会把焦点丢到弹窗背后的页面上。
  bool _handleDirection(TraversalDirection direction) {
    if (_scope.context == null || !_ownsFocus) return false;
    // 文本框里左右键是移光标、上下键是翻历史，交回框架自己处理。
    if (_insideEditable(FocusManager.instance.primaryFocus)) return false;
    moveFocusWithin(_scope, direction, wrap: widget.wrapAround);
    return true;
  }

  /// 把焦点交给弹窗里第一个控件；内容还没建好时逐帧重试。
  void _claim() {
    if (!mounted || _claimed) return;
    final primary = FocusManager.instance.primaryFocus;
    // 用户已经自己选中了某个控件（例如列表加载完自己抢焦点），别抢回来。
    if (primary != null && primary != _scope && _scope.descendants.contains(primary)) {
      _claimed = true;
      return;
    }
    final all = _candidates();
    if (all.isEmpty) {
      if (_claimAttempts < _maxClaimAttempts) {
        _claimAttempts++;
        WidgetsBinding.instance.addPostFrameCallback((_) => _claim());
      }
      return;
    }
    _claimed = true;
    all.first.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      node: _scope,
      autofocus: true,
      child: widget.child,
    );
  }
}

/// 弹出可被手柄操作的对话框。
///
/// 与 [showDialog] 行为一致，只是内容外面套了一层 [GamepadDialogScope]。
Future<T?> showGamepadDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  bool autofocusFirst = true,
  bool wrapAround = true,
}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel: barrierLabel,
    useSafeArea: useSafeArea,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    builder: (dialogContext) => GamepadDialogScope(
      autofocusFirst: autofocusFirst,
      wrapAround: wrapAround,
      child: Builder(builder: builder),
    ),
  );
}
