import 'package:flutter/material.dart';

import '../theme.dart';
import 'gamepad_dialog.dart';

/// 无障碍最小触控面积（Material / WCAG 2.5.5 均要求 48dp）。
const double kMinTouchTarget = 48;

/// 带语义标签、且触控面积不小于 [kMinTouchTarget] 的图标按钮。
///
/// 项目中所有「只有图标没有文字」的按钮都应使用它：
/// * [label] 会同时作为 tooltip 与屏幕阅读器朗读的语义标签；
/// * 外层 [SizedBox] 固定 48×48，避免紧凑布局里被压到 32dp 而误触。
class AppIconButton extends StatelessWidget {
  const AppIconButton({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.color,
    this.iconSize = 20,
    this.selected = false,
    this.tooltip,
  });

  final IconData icon;

  /// 语义标签（必填），描述按钮作用而不是图标外观。
  final String label;
  final VoidCallback? onPressed;
  final Color? color;
  final double iconSize;

  /// 选中态（如收藏、筛选开关），仅影响着色。
  final bool selected;

  /// 自定义 tooltip 文案；默认与 [label] 相同。
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final tint =
        color ??
        (selected
            ? AppTheme.accent
            : (enabled ? AppTheme.textSecondary : AppTheme.textSecondary));
    return SizedBox(
      width: kMinTouchTarget,
      height: kMinTouchTarget,
      child: IconButton(
        tooltip: tooltip ?? label,
        onPressed: onPressed,
        iconSize: iconSize,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(
          minWidth: kMinTouchTarget,
          minHeight: kMinTouchTarget,
        ),
        color: tint,
        disabledColor: AppTheme.textSecondary.withValues(alpha: 0.4),
        icon: Icon(icon),
      ),
    );
  }
}

/// 破坏性操作的二次确认。
///
/// 与普通 `showDialog` 的区别：确认按钮使用危险色、默认焦点落在「取消」上，
/// 避免手柄 / 键盘用户误按确认键。
Future<bool> confirmDestructive(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '继续',
  String cancelLabel = '取消',
}) async {
  final result = await showGamepadDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(
        title,
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 16),
      ),
      content: Text(
        message,
        style: TextStyle(
          color: AppTheme.textSecondary,
          fontSize: 13,
          height: 1.6,
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(confirmLabel, style: TextStyle(color: AppTheme.danger)),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 输入弹窗的键盘暗色遮罩。
///
/// 用法：`Stack(children: [const Positioned.fill(child: KeyboardScrim()), 弹窗])`。
/// 键盘收起时完全透明；键盘弹出后在弹窗背后叠加一层更深的暗色遮罩，
/// 让画面只剩「顶部的输入框 + 底部的键盘」是亮的，避免其余内容干扰输入。
class KeyboardScrim extends StatelessWidget {
  const KeyboardScrim({super.key, this.maxAlpha = 0.6});

  /// 键盘弹出后遮罩的最大不透明度。
  final double maxAlpha;

  /// 软键盘的最小判定高度（逻辑像素）。
  ///
  /// 掌机 / 全面屏设备的半透明系统导航栏也会贡献 viewInsets.bottom（通常
  /// ≤48），按「>0」判定会让弹窗一打开就套上暗色遮罩、内容被压暗到看不清。
  /// 真正的软键盘远高过这个值，用阈值把两者区分开。
  static const double keyboardMinHeight = 120;

  /// 当前键盘是否弹出（遮罩与压暗共用同一判定）。
  static bool isVisible(BuildContext context) =>
      (MediaQuery.maybeViewInsetsOf(context)?.bottom ?? 0) > keyboardMinHeight;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        color: Colors.black.withValues(
          alpha: isVisible(context) ? maxAlpha : 0.0,
        ),
      ),
    );
  }
}

/// 键盘弹出时压暗非输入内容（标题、说明、按钮等），聚焦输入区。
///
/// 仅降低视觉亮度，按钮依然可点，收起键盘后自动恢复。
class KeyboardDimmed extends StatelessWidget {
  const KeyboardDimmed({super.key, required this.child, this.dimOpacity = 0.7});

  final Widget child;

  /// 键盘弹出时的透明度。不能压得太狠：标题 / 按钮文字是用户输入时
  /// 对照语义用的，压到看不清反而没法正常填写。
  final double dimOpacity;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 160),
      opacity: KeyboardScrim.isVisible(context) ? dimOpacity : 1.0,
      child: child,
    );
  }
}

/// 在底部弹出一条可撤销提示。
///
/// 只在能够真正还原的操作上使用（例如移除同步目录、恢复备份前的快照）。
void showUndoBar(
  BuildContext context, {
  required String message,
  required VoidCallback onUndo,
  Duration duration = const Duration(seconds: 8),
  String actionLabel = '撤销',
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        message,
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
      ),
      backgroundColor: AppTheme.surface,
      behavior: SnackBarBehavior.floating,
      duration: duration,
      action: SnackBarAction(
        label: actionLabel,
        textColor: AppTheme.accent,
        onPressed: onUndo,
      ),
    ),
  );
}
