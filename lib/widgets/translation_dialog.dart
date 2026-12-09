import 'package:flutter/material.dart';

import '../models/gamepad_binding.dart';
import '../theme.dart';
import 'console_panel.dart';
import 'gamepad_dialog.dart';

/// 翻译结果确认弹窗。
///
/// 展示原文与可直接编辑的译文，用户可选择「应用翻译」写回内容，
/// 或点「取消」放弃本次翻译。返回最终译文（已去除首尾空白），取消返回 null。
Future<String?> showTranslationResultDialog(
  BuildContext context, {
  required String original,
  required String translated,
  String title = '翻译结果',
  String? directionLabel,
  int maxLines = 6,
}) {
  return showGamepadDialog<String>(
    context: context,
    builder: (_) => _TranslationResultDialog(
      original: original,
      translated: translated,
      title: title,
      directionLabel: directionLabel,
      maxLines: maxLines,
    ),
  );
}

class _TranslationResultDialog extends StatefulWidget {
  final String original;
  final String translated;
  final String title;
  final String? directionLabel;
  final int maxLines;

  const _TranslationResultDialog({
    required this.original,
    required this.translated,
    required this.title,
    this.directionLabel,
    this.maxLines = 6,
  });

  @override
  State<_TranslationResultDialog> createState() =>
      _TranslationResultDialogState();
}

class _TranslationResultDialogState extends State<_TranslationResultDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.translated);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _apply() {
    final value = _controller.text.trim();
    if (value.isEmpty) return;
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return ConsolePanel(
      title: widget.title,
      icon: Icons.translate,
      maxWidth: 520,
      contentPadding: const EdgeInsets.fromLTRB(22, 2, 22, 14),
      actions: [
        ConsoleActionButton(
          label: '取消',
          action: GamepadAction.back,
          onTap: () => Navigator.pop(context),
        ),
        ConsoleActionButton(
          label: '应用翻译',
          action: GamepadAction.open,
          variant: ConsoleButtonVariant.primary,
          onTap: _apply,
        ),
      ],
      hints: [ConsoleHints.confirm('应用翻译'), ConsoleHints.back('取消')],
      children: [
        Row(
          children: [
            Text(
              '原文',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
            if (widget.directionLabel != null) ...[
              const Spacer(),
              Text(
                widget.directionLabel!,
                style: TextStyle(color: AppTheme.accent, fontSize: 11),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.palette.subtleFill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.border),
          ),
          child: Text(
            widget.original,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.5,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '译文（可直接修改）',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _controller,
          minLines: 1,
          maxLines: widget.maxLines,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: const InputDecoration(hintText: '翻译结果', isDense: true),
        ),
      ],
    );
  }
}
