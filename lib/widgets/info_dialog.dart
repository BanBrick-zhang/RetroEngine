import 'package:flutter/material.dart';

import '../models/gamepad_binding.dart';
import '../theme.dart';
import 'console_panel.dart';
import 'gamepad_dialog.dart';

/// 统一的轻量提示弹窗：图标 + 标题 + 说明 + 可选操作。
///
/// 用 [ConsolePanel] 而不是 Material `AlertDialog`：手柄用户能直接在底部看到
/// 「A 确认 / B 关闭」，不必猜哪个键能退出。
Future<void> showInfoDialog(
  BuildContext context, {
  required IconData icon,
  required String title,
  required String message,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  return showGamepadDialog<void>(
    context: context,
    builder: (context) => ConsolePanel(
      title: title,
      icon: icon,
      shrinkWrap: true,
      maxWidth: 460,
      contentPadding: const EdgeInsets.fromLTRB(22, 2, 22, 14),
      scrollable: false,
      body: Text(
        message,
        style: TextStyle(
          color: AppTheme.textSecondary,
          fontSize: 13.5,
          height: 1.65,
        ),
      ),
      actions: [
        ConsoleActionButton(
          label: '关闭',
          action: GamepadAction.back,
          onTap: () => Navigator.of(context).pop(),
        ),
        if (actionLabel != null)
          ConsoleActionButton(
            label: actionLabel,
            action: GamepadAction.open,
            variant: ConsoleButtonVariant.primary,
            onTap: () {
              Navigator.of(context).pop();
              onAction?.call();
            },
          ),
      ],
      hints: [
        if (actionLabel != null) ConsoleHints.confirm(actionLabel),
        ConsoleHints.back('关闭'),
      ],
    ),
  );
}
