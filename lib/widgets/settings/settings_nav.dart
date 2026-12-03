import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/gamepad_binding.dart';
import '../../theme.dart';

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

/// 宽屏下的左侧分组导航。
///
/// 上下留白与右侧内容列共用同一组数值（由调用方传入），两栏的首行才能
/// 真正处在同一条水平线上；[dense] 用于矮屏（横屏手机 / 分屏）压缩行距。
class SettingsGroupRail extends StatelessWidget {
  const SettingsGroupRail({
    super.key,
    required this.value,
    required this.onChanged,
    this.padding = const EdgeInsets.fromLTRB(12, 12, 4, 100),
    this.dense = false,
  });

  final SettingsGroup value;
  final ValueChanged<SettingsGroup> onChanged;

  /// 整列外边距，需与右侧内容的 padding 对齐。
  final EdgeInsetsGeometry padding;

  /// 矮屏下压缩每项高度。
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: padding,
      children: [
        for (final group in SettingsGroup.values)
          Padding(
            padding: EdgeInsets.only(bottom: dense ? 4 : 6),
            child: _RailItem(
              group: group,
              selected: group == value,
              dense: dense,
              onTap: () => onChanged(group),
            ),
          ),
      ],
    );
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.group,
    required this.selected,
    required this.onTap,
    this.dense = false,
  });

  final SettingsGroup group;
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
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _focused ? AppTheme.accent : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: Material(
        color: selected ? AppTheme.accent : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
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
class SettingsGroupStrip extends StatelessWidget {
  const SettingsGroupStrip({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final SettingsGroup value;
  final ValueChanged<SettingsGroup> onChanged;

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
                selected: group == value,
                onTap: () => onChanged(group),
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
    // 对话框一出现就取得焦点，否则收不到手柄按键。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.backspace) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    setState(() => _preview = GamepadBindings.labelOf(key));
    Navigator.of(context).pop(key);
    return KeyEventResult.handled;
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
