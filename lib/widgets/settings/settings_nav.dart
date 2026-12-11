import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme.dart';
import '../gamepad_navigation.dart';

/// 设置页的分组。
///
/// 分组只决定「内容归属与导航」，不改变各卡片的持久化行为：
/// 切换分组不会丢弃已修改的设置。
enum SettingsGroup {
  library('游戏库', Icons.folder_shared_outlined, '目录、扫描与游戏库状态'),
  appearance('外观与动效', Icons.palette_outlined, '主题、字号与动效'),
  scrape('搜刮与翻译', Icons.cloud_download_outlined, 'ScreenScraper 凭据与搜刮选项'),
  advanced('高级', Icons.tune, '配置备份与恢复默认');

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
  /// 聚焦时不用默认的动画版 ensureVisible：同帧里列表若有 jumpTo / 重建，
  /// 动画目标偏移会被顶掉，表现为「焦点跳到屏幕外、列表却没滚」。
  /// 这里换成 revealInViewport 的直接 jumpTo，一次到位。
  SettingsContentTraversalPolicy()
    : super(requestFocusCallback: _revealAndFocus);

  static void _revealAndFocus(
    FocusNode node, {
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    double? alignment,
    Duration? duration,
    Curve? curve,
  }) {
    node.requestFocus();
    revealInViewport(node.context);
  }

  /// 复用的实例：策略本身无状态，没必要每次 build 重新分配。
  static final SettingsContentTraversalPolicy instance =
      SettingsContentTraversalPolicy();

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (direction == TraversalDirection.up ||
        direction == TraversalDirection.down) {
      // 上下优先走自己的几何判断：双栏布局下 [ReadingOrderTraversalPolicy]
      // 会把左右两列的卡片当成同一「阅读行」，一次 ↓ 可能串到另一列去，
      // 表现为「按一下跳过两个设置项」。这里按矩形位置取真正的正下方。
      if (_moveVertically(currentNode, direction)) return true;
      if (super.inDirection(currentNode, direction)) return true;
      return _wrapVertically(currentNode, direction == TraversalDirection.up);
    }
    return super.inDirection(currentNode, direction);
  }

  /// 上下移动到「同一列里紧邻的那一项」。
  ///
  /// 判定顺序：
  /// 1. 只要竖直方向在目标一侧的候选；
  /// 2. 先看与本行横向有重叠的（同一列，双栏布局里就是本列下一张卡）；
  /// 3. 没有同列候选时才取水平距离最近的（单栏布局 / 列走到底）。
  ///
  /// 找到就用策略的聚焦回调请求焦点，长列表里顺带把目标滚进视口。
  bool _moveVertically(FocusNode currentNode, TraversalDirection direction) {
    final scope = currentNode.nearestScope;
    final base = currentNode.rect;
    if (scope == null || base.isEmpty) return false;
    final down = direction == TraversalDirection.down;
    // 用中心点比较：卡片高度不一，按边比较会把「几乎同一行」的项判错。
    final currentCenter = base.center.dy;

    FocusNode? sameColumn;
    double sameColumnScore = double.infinity;
    FocusNode? nearest;
    double nearestScore = double.infinity;

    for (final node in scope.traversalDescendants) {
      if (node == currentNode) continue;
      if (node is FocusScopeNode) continue;
      if (!node.canRequestFocus || node.context == null) continue;
      final rect = node.rect;
      if (rect.isEmpty) continue;
      final dy = rect.center.dy - currentCenter;
      if (down ? dy <= 0 : dy >= 0) continue;

      final overlap =
          math.min(rect.right, base.right) - math.max(rect.left, base.left);
      final verticalGap = down
          ? rect.top - base.bottom
          : base.top - rect.bottom;
      final horizontalGap = (rect.center.dx - base.center.dx).abs();

      // 同列：竖直距离（贴得越近越好），重叠区越大越优先。
      final columnScore = (verticalGap < 0 ? 0 : verticalGap) - overlap * 0.001;
      if (overlap > 0 && columnScore < sameColumnScore) {
        sameColumn = node;
        sameColumnScore = columnScore;
      }
      if (horizontalGap < nearestScore) {
        nearest = node;
        nearestScore = horizontalGap;
      }
    }

    final target = sameColumn ?? nearest;
    if (target == null) return false;
    requestFocusCallback(target, alignment: 0.5);
    return true;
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

/// 设置页的卡片式设置项：内容常驻展示，没有折叠 / 展开交互。
///
/// 手柄适配：
/// - 卡内任一控件（chip / 开关 / 按钮 / 滑块 / 输入框）获得焦点时，
///   整张卡描强调色边框并加辉光，一眼看出光标当前所在「卡片」；
/// - 方向键在控件之间移动、A 激活当前焦点控件、B 由页面分层逻辑
///   先退回左侧分组栏再退出设置页。
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    super.key,
    required this.title,
    required this.icon,
    this.summary,
    this.trailing,
    this.children = const <Widget>[],
  });

  final String title;
  final IconData icon;

  /// 当前值摘要，跟在标题行右侧展示（如「深空蓝 · 跟随系统」）。
  final String? summary;

  /// 标题行最右侧的常驻控件（开关等），自身可聚焦、A 键切换。
  final Widget? trailing;

  /// 卡片内容，始终可见。
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // GlassCard 自带「后代聚焦 → 整卡描边 + 辉光」的手柄选中反馈，
    // 卡片自身不占用焦点，方向键直接落在卡内控件上。
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppTheme.accent),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
              if (summary != null) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    summary!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(color: theme.hintColor, fontSize: 12),
                  ),
                ),
              ],
              if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            ],
          ),
          if (children.isNotEmpty) ...[
            const SizedBox(height: 10),
            Divider(height: 1, thickness: 1, color: AppTheme.border),
            const SizedBox(height: 12),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ],
        ],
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

