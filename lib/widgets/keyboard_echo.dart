import 'package:flutter/material.dart';

import '../theme.dart';

/// 软键盘回声条：键盘弹出时，把当前聚焦输入框里的内容镜像到屏幕最上方。
///
/// 解决的问题：搜索 / 编辑游戏 / 手动搜刮等页面里，输入框经常被输入法挡住，
/// 看不到正在输入或删除的内容。这里用一层悬浮条把「正在编辑的文本 + 光标 /
/// 选区」显示在最顶部，键盘收起后自动消失，不改动任何页面原有的输入框。
class KeyboardEchoHost extends StatefulWidget {
  const KeyboardEchoHost({super.key, required this.child});

  final Widget child;

  @override
  State<KeyboardEchoHost> createState() => _KeyboardEchoHostState();
}

class _KeyboardEchoHostState extends State<KeyboardEchoHost> {
  TextEditingController? _controller;

  /// 当前输入框是否为密码框：密码不镜像，避免明文泄露到顶部。
  bool _obscured = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_syncFromFocus);
    // 首帧后补一次：某些页面在 initState 里就 autofocus。
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncFromFocus());
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_syncFromFocus);
    _controller?.removeListener(_onTextChanged);
    super.dispose();
  }

  /// 从当前焦点反查 `EditableText`（所有 TextField / TextFormField 的底座）。
  EditableText? _focusedEditable() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return null;
    final widget = context.widget;
    if (widget is EditableText) return widget;
    return context.findAncestorWidgetOfExactType<EditableText>();
  }

  void _syncFromFocus() {
    if (!mounted) return;
    final editable = _focusedEditable();
    final controller = editable?.controller;
    final obscured = editable?.obscureText ?? false;
    if (identical(controller, _controller) && obscured == _obscured) {
      // 同一输入框的焦点变化也会影响光标显示，刷新一次即可。
      setState(() {});
      return;
    }
    _controller?.removeListener(_onTextChanged);
    _controller = controller;
    _obscured = obscured;
    _controller?.addListener(_onTextChanged);
    setState(() {});
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    // 依赖 MediaQuery：键盘弹出 / 收起时 viewInsets 变化会自动重建。
    final insets = MediaQuery.viewInsetsOf(context);
    final padding = MediaQuery.paddingOf(context);
    final controller = _controller;
    final show = controller != null && !_obscured && insets.bottom > 0;

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (show)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _bar(controller, padding.top),
          ),
      ],
    );
  }

  Widget _bar(TextEditingController controller, double topInset) {
    final text = controller.text;
    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: EdgeInsets.fromLTRB(10, topInset + 6, 10, 0),
        child: Container(
          key: const ValueKey('keyboard-echo-bar'),
          padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppTheme.accent.withValues(alpha: 0.6),
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 16, color: AppTheme.accent),
              const SizedBox(width: 8),
              Expanded(
                child: text.isEmpty
                    ? Text(
                        '正在输入…',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                        ),
                      )
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        // 反向滚动：长文本始终露出结尾（光标所在处）。
                        reverse: true,
                        child: Text.rich(_echoSpan(controller)),
                      ),
              ),
              // 这里刻意不用 IconButton + tooltip：回声条挂在 Navigator 之上
              // （MaterialApp.builder 内），没有 Overlay 祖先，Tooltip 会直接断言
              // 「No Overlay widget found」。用 InkResponse + Semantics 自建按钮，
              // 语义标签与点击面积都不丢。
              Semantics(
                button: true,
                label: '收起键盘',
                child: InkResponse(
                  onTap: _dismissKeyboard,
                  radius: 18,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      Icons.keyboard_hide_outlined,
                      size: 18,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 文本 + 光标 / 选区的富文本：光标位置画一条竖线，选区加底色。
  TextSpan _echoSpan(TextEditingController controller) {
    final text = controller.text;
    final selection = controller.selection;
    final style = TextStyle(
      color: AppTheme.textPrimary,
      fontSize: 14,
      height: 1.3,
    );
    if (!selection.isValid) return TextSpan(text: text, style: style);

    final start = selection.start.clamp(0, text.length);
    final end = selection.end.clamp(0, text.length);
    if (start == end) {
      return TextSpan(
        style: style,
        children: <InlineSpan>[
          TextSpan(text: text.substring(0, start)),
          TextSpan(
            text: '\u258F',
            style: TextStyle(color: AppTheme.accent),
          ),
          TextSpan(text: text.substring(start)),
        ],
      );
    }
    return TextSpan(
      style: style,
      children: <InlineSpan>[
        TextSpan(text: text.substring(0, start)),
        TextSpan(
          text: text.substring(start, end),
          style: TextStyle(
            color: AppTheme.onAccent,
            backgroundColor: AppTheme.accent,
          ),
        ),
        TextSpan(text: text.substring(end)),
      ],
    );
  }
}