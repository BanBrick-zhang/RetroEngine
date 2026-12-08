import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/gamepad_binding.dart';
import '../../theme.dart';
import '../gamepad_navigation.dart';

/// 设置页的分组。
///
/// 分组只决定「内容归属与导航」，不改变各卡片的持久化行为：
/// 切换分组不会丢弃已修改的设置。
enum SettingsGroup {
  library('游戏库', Icons.folder_shared_outlined, '目录、扫描与游戏库状态'),
  appearance('外观与动效', Icons.palette_outlined, '主题、字号、动效、主页面分类与选项菜单'),
  scrape('搜刮与翻译', Icons.cloud_download_outlined, 'ScreenScraper 凭据与搜刮内容'),
  advanced('高级', Icons.tune, '手柄按键映射、配置备份与恢复默认');

  const SettingsGroup(this.label, this.icon, this.description);

  final String label;
  final IconData icon;
  final String description;
}

/// 右侧设置内容区的焦点遍历策略。
///
/// 需求：选定左侧分组后，焦点只在右侧这一组设置项里上下移动，第一项再按 ↑
/// 跳到最后一项、最后一项再按 ↓ 回到第一项。默认的
/// [ReadingOrderTraversalPolicy] 走到边界就停（或按作用域的 edgeBehavior
/// 逃到页面其它地方），所以这里补上「上下回绕」。
///
/// 左右方向不在这里处理：页面把内容作用域的
/// `directionalTraversalEdgeBehavior` 设成 [TraversalEdgeBehavior.stop]，
/// 左右移动只会在内容区内部（双栏布局）生效，再也回不到左侧分组栏。
class SettingsContentTraversalPolicy extends ReadingOrderTraversalPolicy {
  SettingsContentTraversalPolicy();

  /// 复用的实例：策略本身无状态，没必要每次 build 重新分配。
  static final SettingsContentTraversalPolicy instance =
      SettingsContentTraversalPolicy();

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (super.inDirection(currentNode, direction)) return true;
    if (direction != TraversalDirection.up &&
        direction != TraversalDirection.down) {
      return false;
    }
    return _wrapVertically(currentNode, direction == TraversalDirection.up);
  }

  /// 上下越界回绕：向上一路走到第一个时落到最后一个，反方向同理。
  bool _wrapVertically(FocusNode currentNode, bool upward) {
    final scope = currentNode.nearestScope;
    if (scope == null) return false;
    final ordered = sortDescendants(scope.traversalDescendants, currentNode)
        .where(
          (node) =>
              node != currentNode &&
              node.context != null &&
              node.canRequestFocus &&
              !node.rect.isEmpty,
        )
        .toList();
    if (ordered.isEmpty) return false;
    final target = upward ? ordered.last : ordered.first;
    // 走策略自己的聚焦回调：长列表回绕时会把目标项滚动到可视区域，
    // 否则用户看到的是「按了上键什么都没发生」。
    requestFocusCallback(target, alignment: 0.5);
    return true;
  }
}

/// 分组栏的焦点控制器。
///
/// 分组条目自己的 [FocusNode] 只有条目本身持有，外部想「把焦点送回当前
/// 分组」只能通过这个控制器：设置页在右侧内容区按 B 时用得上——焦点先
/// 退回左侧分组栏，再按一次 B 才离开设置页。
class SettingsGroupFocusController {
  Object? _owner;
  void Function(SettingsGroup group)? _focus;

  /// 是否已经挂上分组栏（宽屏侧栏 / 窄屏分组条各有一份实现）。
  bool get isAttached => _focus != null;

  /// 把焦点交给 [group] 对应的条目，并保证它滚动可见。
  void focus(SettingsGroup group) => _focus?.call(group);

  void _attach(Object owner, void Function(SettingsGroup group) focus) {
    _owner = owner;
    _focus = focus;
  }

  void _detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _focus = null;
  }

  /// 页面销毁时调用，避免控制器还握着已卸载分组栏的回调。
  void dispose() {
    _owner = null;
    _focus = null;
  }
}

/// 宽屏下的左侧分组导航。
///
/// 上下留白与右侧内容列共用同一组数值（由调用方传入），两栏的首行才能
/// 真正处在同一条水平线上；[dense] 用于矮屏（横屏手机 / 分屏）压缩行距。
class SettingsGroupRail extends StatefulWidget {
  const SettingsGroupRail({
    super.key,
    required this.value,
    required this.onChanged,
    this.controller,
    this.padding = const EdgeInsets.fromLTRB(12, 12, 4, 100),
    this.dense = false,
  });

  final SettingsGroup value;
  final ValueChanged<SettingsGroup> onChanged;

  /// 供页面把焦点送回分组栏。
  final SettingsGroupFocusController? controller;

  /// 整列外边距，需与右侧内容的 padding 对齐。
  final EdgeInsetsGeometry padding;

  /// 矮屏下压缩每项高度。
  final bool dense;

  @override
  State<SettingsGroupRail> createState() => _SettingsGroupRailState();
}

class _SettingsGroupRailState extends State<SettingsGroupRail> {
  final Map<SettingsGroup, FocusNode> _nodes = <SettingsGroup, FocusNode>{
    for (final group in SettingsGroup.values)
      group: FocusNode(debugLabel: 'settings-rail-${group.name}'),
  };

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this, _focusGroup);
  }

  @override
  void didUpdateWidget(covariant SettingsGroupRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) return;
    oldWidget.controller?._detach(this);
    widget.controller?._attach(this, _focusGroup);
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _focusGroup(SettingsGroup group) {
    if (!mounted) return;
    final node = _nodes[group];
    if (node == null) return;
    node.requestFocus();
    final context = node.context;
    // 分组多时列表可能滚出视口，先把目标条目滚进来再交焦点。
    if (context != null) {
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: const Duration(milliseconds: 120),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: widget.padding,
      children: [
        for (final group in SettingsGroup.values)
          Padding(
            padding: EdgeInsets.only(bottom: widget.dense ? 4 : 6),
            child: _RailItem(
              group: group,
              focusNode: _nodes[group]!,
              selected: group == widget.value,
              dense: widget.dense,
              onTap: () => widget.onChanged(group),
            ),
          ),
      ],
    );
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.group,
    required this.focusNode,
    required this.selected,
    required this.onTap,
    this.dense = false,
  });

  final SettingsGroup group;

  /// 由分组栏统一持有，页面才能按分组把焦点送回来。
  final FocusNode focusNode;
  final bool selected;
  final VoidCallback onTap;
  final bool dense;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final selected = widget.selected;
    final dense = widget.dense;
    final foreground = selected ? AppTheme.onAccent : AppTheme.textSecondary;
    // 手柄 / 键盘导航时描一圈强调色：选中（当前分组）与焦点（即将激活）
    // 是两种不同状态，侧栏里必须能区分开。
    return AnimatedContainer(
      duration: AppFocusRing.duration,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: AppFocusRing.border(focused: _focused),
        // 焦点项加深阴影：侧栏条目贴在一起，只换描边颜色不容易看出光标在哪。
        boxShadow: _focused ? AppFocusRing.glow() : null,
      ),
      child: Material(
        color: selected ? AppTheme.accent : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          focusNode: widget.focusNode,
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onTap,
          onFocusChange: (value) {
            if (_focused == value) return;
            setState(() => _focused = value);
          },
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: dense ? 8 : 11,
            ),
            child: Row(
              children: [
                Icon(group.icon, size: 18, color: foreground),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    group.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected
                          ? AppTheme.onAccent
                          : AppTheme.textPrimary,
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 窄屏下的横向分组条，避免 360dp 宽度下侧栏挤占正文。
class SettingsGroupStrip extends StatefulWidget {
  const SettingsGroupStrip({
    super.key,
    required this.value,
    required this.onChanged,
    this.controller,
  });

  final SettingsGroup value;
  final ValueChanged<SettingsGroup> onChanged;

  /// 供页面把焦点送回分组条。
  final SettingsGroupFocusController? controller;

  @override
  State<SettingsGroupStrip> createState() => _SettingsGroupStripState();
}

class _SettingsGroupStripState extends State<SettingsGroupStrip> {
  final Map<SettingsGroup, FocusNode> _nodes = <SettingsGroup, FocusNode>{
    for (final group in SettingsGroup.values)
      group: FocusNode(debugLabel: 'settings-strip-${group.name}'),
  };

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this, _focusGroup);
  }

  @override
  void didUpdateWidget(covariant SettingsGroupStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) return;
    oldWidget.controller?._detach(this);
    widget.controller?._attach(this, _focusGroup);
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _focusGroup(SettingsGroup group) {
    if (!mounted) return;
    final node = _nodes[group];
    if (node == null) return;
    node.requestFocus();
    final context = node.context;
    if (context != null) {
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: const Duration(milliseconds: 120),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          for (final group in SettingsGroup.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: GlassChip(
                label: group.label,
                focusNode: _nodes[group],
                selected: group == widget.value,
                onTap: () => widget.onChanged(group),
              ),
            ),
        ],
      ),
    );
  }
}

/// 按键捕获对话框：按下任意键即返回该 [LogicalKeyboardKey]。
///
/// Esc / Backspace 视为取消；捕获期间不把按键继续传递给下层页面，
/// 避免「重新绑定 A」时顺手触发了库页的打开动作。
class GamepadRebindDialog extends StatefulWidget {
  const GamepadRebindDialog({super.key, required this.action});

  final GamepadAction action;

  @override
  State<GamepadRebindDialog> createState() => _GamepadRebindDialogState();
}

class _GamepadRebindDialogState extends State<GamepadRebindDialog> {
  final FocusNode _focusNode = FocusNode();
  String? _preview;

  @override
  void initState() {
    super.initState();
    // 十字键被手柄报成轴（`AXIS_HAT_X/Y`）时不会产生任何 KeyEvent，只监听
    // 按键的对话框永远收不到方向键：用户按 ←/→ 想绑定「上一款 / 下一款」，
    // 界面却一直停在「请按下目标按键」，看起来就是「方向键无法识别」。
    // 这里把轴方向也接住，并映射回方向键本身（与键盘方向键等价）。
    GamepadDirectionHooks.add(_handleAxisDirection);
    // 对话框一出现就取得焦点，否则收不到手柄按键。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    GamepadDirectionHooks.remove(_handleAxisDirection);
    _focusNode.dispose();
    super.dispose();
  }

  /// 轴方向 → 方向键。返回 true 表示已消费，轴事件不再落到下层页面
  /// （否则对话框还在等待按键，背后的轮播就先翻页了）。
  bool _handleAxisDirection(TraversalDirection direction) {
    if (!mounted) return false;
    _commit(switch (direction) {
      TraversalDirection.up => LogicalKeyboardKey.arrowUp,
      TraversalDirection.down => LogicalKeyboardKey.arrowDown,
      TraversalDirection.left => LogicalKeyboardKey.arrowLeft,
      TraversalDirection.right => LogicalKeyboardKey.arrowRight,
    });
    return true;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.backspace) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    _commit(key);
    return KeyEventResult.handled;
  }

  /// 记下预览文案并把按键交回给设置页。
  void _commit(LogicalKeyboardKey key) {
    setState(() => _preview = GamepadBindings.labelOf(key));
    Navigator.of(context).pop(key);
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      // 捕获阶段就拦下按键：既保证一定能收到，也不会漏给下层库页。
      onKeyEvent: _onKey,
      child: AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '重新绑定「${widget.action.label}」',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sports_esports_outlined,
              size: 44,
              color: AppTheme.accent,
            ),
            const SizedBox(height: 12),
            Text(
              _preview == null ? '请按下手柄或键盘上的目标按键' : '已捕获：$_preview',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '按 Esc 或返回键取消',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
        actionsAlignment: MainAxisAlignment.center,
      ),
    );
  }
}
