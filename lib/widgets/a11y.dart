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
    final tint = color ??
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
      title: Text(title,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 16)),
      content: Text(
        message,
        style: TextStyle(
            color: AppTheme.textSecondary, fontSize: 13, height: 1.6),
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
      content: Text(message,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 13)),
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