/// 掌机 / 主机风格的面板骨架。
///
/// 参考 SaveDeck 这类电视端启动器的做法：**按键提示直接印在界面上**，
/// 而不是让人去背「这个弹窗到底哪个键能按」。这里提供三件套：
///
/// - [GamepadHintBar]：底部一排「按键字形 + 说明」，仅在用手柄时出现；
/// - [ConsoleActionButton]：把按键字形嵌进按钮本身，触屏点、手柄按都行；
/// - [ConsolePanel] / [showConsoleDialog]：大尺寸面板外壳（标题栏 + 内容 +
///   底部操作区），替代居中的小 Material 对话框。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/gamepad_binding.dart';
import '../services/gamepad_binding_service.dart';
import '../services/preferences_service.dart';
import '../theme.dart';
import 'gamepad_dialog.dart';
import 'gamepad_navigation.dart';

/// 逻辑键 → 手柄上印的字。
class ConsoleKeyGlyph {
  ConsoleKeyGlyph._();

  static final Map<LogicalKeyboardKey, String> _names =
      <LogicalKeyboardKey, String>{
        LogicalKeyboardKey.gameButtonA: 'A',
        LogicalKeyboardKey.gameButtonB: 'B',
        LogicalKeyboardKey.gameButtonX: 'X',
        LogicalKeyboardKey.gameButtonY: 'Y',
        LogicalKeyboardKey.gameButtonLeft1: 'LB',
        LogicalKeyboardKey.gameButtonRight1: 'RB',
        LogicalKeyboardKey.gameButtonLeft2: 'LT',
        LogicalKeyboardKey.gameButtonRight2: 'RT',
        LogicalKeyboardKey.gameButtonThumbLeft: 'L3',
        LogicalKeyboardKey.gameButtonThumbRight: 'R3',
        LogicalKeyboardKey.gameButtonSelect: 'SELECT',
        LogicalKeyboardKey.gameButtonStart: 'START',
        LogicalKeyboardKey.gameButtonMode: 'HOME',
        LogicalKeyboardKey.arrowUp: '↑',
        LogicalKeyboardKey.arrowDown: '↓',
        LogicalKeyboardKey.arrowLeft: '←',
        LogicalKeyboardKey.arrowRight: '→',
        LogicalKeyboardKey.enter: '⏎',
        LogicalKeyboardKey.numpadEnter: '⏎',
        LogicalKeyboardKey.escape: 'ESC',
        LogicalKeyboardKey.space: 'SPACE',
        LogicalKeyboardKey.tab: 'TAB',
      };

  /// 该键是否属于手柄（决定画成圆形还是方框）。
  static bool isGamepadKey(LogicalKeyboardKey? key) =>
      key != null && GamepadPresence.gamepadKeys.contains(key);

  /// 取按键字形；未知键回落到 `keyLabel`，再不行给「?」。
  static String of(LogicalKeyboardKey? key) {
    if (key == null) return '?';
    final named = _names[key];
    if (named != null) return named;
    final label = key.keyLabel.trim();
    if (label.isNotEmpty) {
      return label.length <= 3 ? label.toUpperCase() : '?';
    }
    // 部分功能键没有可打印 label（gameButtonLeftStick1 之类），按名字兜底。
    final debug = key.debugName ?? '';
    if (debug.startsWith('gameButton')) {
      return debug.substring('gameButton'.length).toUpperCase();
    }
    return '?';
  }

  /// 按用户当前绑定取某个动作对应的按键字形。
  static String forAction(GamepadAction action) =>
      of(GamepadBindingService.instance.bindings.keyOf(action));
}

/// 一条按键提示。
@immutable
class GamepadHint {
  const GamepadHint(this.label, {this.action, this.glyph})
    : assert(action != null || glyph != null, '要么给动作，要么直接给字形');

  /// 说明文字，例如「确认」「返回」。
  final String label;

  /// 用某个手柄动作的当前绑定渲染字形（用户改键后提示会自动跟着变）。
  final GamepadAction? action;

  /// 直接指定字形，例如 `'L1'`；优先级高于 [action]。
  final String? glyph;

  String get text {
    final direct = glyph;
    if (direct != null) return direct;
    final bound = action;
    return bound == null ? '?' : ConsoleKeyGlyph.forAction(bound);
  }

  LogicalKeyboardKey? get boundKey => action == null
      ? null
      : GamepadBindingService.instance.bindings.keyOf(action!);
}

/// 底部按键提示条。
///
/// 显示时机跟随设置里的「手柄按键提示」：`always` 常显、`off` 常隐、
/// `auto`（默认）只在检测到手柄后显示——纯键盘 / 触屏用户不需要这排占位。
class GamepadHintBar extends StatefulWidget {
  const GamepadHintBar({
    super.key,
    required this.hints,
    this.visibleOverride,
    this.alignEnd = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
  });

  final List<GamepadHint> hints;

  /// 强制显示 / 隐藏（null = 跟随设置）。
  final bool? visibleOverride;

  /// 靠右排列（面板底部没有操作按钮时更协调）。
  final bool alignEnd;

  final EdgeInsetsGeometry padding;

  @override
  State<GamepadHintBar> createState() => _GamepadHintBarState();
}

class _GamepadHintBarState extends State<GamepadHintBar> {
  String _mode = 'auto';

  @override
  void initState() {
    super.initState();
    PreferencesService.gamepadHint.then((value) {
      if (mounted) setState(() => _mode = value);
    });
  }

  bool get _visible {
    final override = widget.visibleOverride;
    if (override != null) return override;
    switch (_mode) {
      case 'always':
        return true;
      case 'off':
        return false;
      default:
        return GamepadPresence.instance.detected;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hints.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: GamepadPresence.instance,
      builder: (context, _) {
        if (!_visible) return const SizedBox.shrink();
        return Padding(
          padding: widget.padding,
          child: Wrap(
            spacing: 14,
            runSpacing: 8,
            alignment: widget.alignEnd
                ? WrapAlignment.end
                : WrapAlignment.start,
            children: [
              for (final hint in widget.hints)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConsoleKeyBadge(
                      glyph: hint.text,
                      boundKey: hint.boundKey,
                      size: 20,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      hint.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 按键字形徽章：手柄键画成彩色圆，其它键画成小方框。
class ConsoleKeyBadge extends StatelessWidget {
  const ConsoleKeyBadge({
    super.key,
    required this.glyph,
    this.boundKey,
    this.size = 22,
    this.color,
  });

  final String glyph;

  /// 对应的物理按键：用于判断是不是手柄键并取经典配色。
  final LogicalKeyboardKey? boundKey;

  final double size;

  /// 覆盖默认配色。
  final Color? color;

  Color? get _tint {
    if (color != null) return color;
    final key = boundKey;
    if (key == null) return null;
    // 经典手柄配色：A 绿、B 红、X 蓝、Y 黄，其余用中性色。
    if (key == LogicalKeyboardKey.gameButtonA) return AppTheme.success;
    if (key == LogicalKeyboardKey.gameButtonB) return AppTheme.danger;
    if (key == LogicalKeyboardKey.gameButtonX) return AppTheme.accent;
    if (key == LogicalKeyboardKey.gameButtonY) return AppTheme.warning;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final tint = _tint;
    final round = ConsoleKeyGlyph.isGamepadKey(boundKey);
    final wide = glyph.length > 2;
    return Container(
      height: size,
      constraints: wide ? null : BoxConstraints(minWidth: size),
      padding: EdgeInsets.symmetric(horizontal: wide ? size * 0.34 : 0),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tint ?? AppTheme.palette.subtleFill,
        borderRadius: BorderRadius.circular(round ? size : size * 0.34),
        border: Border.all(
          color: tint == null ? AppTheme.border : Colors.transparent,
        ),
      ),
      child: Text(
        glyph,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: wide ? size * 0.46 : size * 0.6,
          height: 1,
          fontWeight: FontWeight.w700,
          letterSpacing: wide ? 0.2 : 0,
          color: tint == null ? AppTheme.textSecondary : Colors.white,
        ),
      ),
    );
  }
}

/// 面板底部操作按钮的语义。
enum ConsoleButtonVariant {
  /// 普通动作：中性底色。
  normal,

  /// 主动作：强调色实心。
  primary,

  /// 危险动作：红色调。
  danger,

  /// 弱化动作：无边框纯文字。
  ghost,
}

/// 带按键字形的操作按钮：触屏可点，手柄可聚焦。
class ConsoleActionButton extends StatefulWidget {
  const ConsoleActionButton({
    super.key,
    required this.label,
    required this.onTap,
    this.action,
    this.glyph,
    this.icon,
    this.variant = ConsoleButtonVariant.normal,
    this.enabled = true,
    this.expand = false,
    this.autofocus = false,
    this.focusNode,
    this.tooltip,
  });

  final String label;
  final VoidCallback? onTap;

  /// 用哪个手柄动作的字形（会跟随改键）。
  final GamepadAction? action;

  /// 直接指定字形，优先级高于 [action]。
  final String? glyph;

  final IconData? icon;
  final ConsoleButtonVariant variant;
  final bool enabled;

  /// 是否撑满可用宽度（竖排操作区用）。
  final bool expand;

  final bool autofocus;
  final FocusNode? focusNode;
  final String? tooltip;

  @override
  State<ConsoleActionButton> createState() => _ConsoleActionButtonState();
}

class _ConsoleActionButtonState extends State<ConsoleActionButton> {
  bool _focused = false;

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
  }

  String? get _glyph {
    final direct = widget.glyph;
    if (direct != null) return direct;
    final action = widget.action;
    return action == null ? null : ConsoleKeyGlyph.forAction(action);
  }

  LogicalKeyboardKey? get _boundKey {
    final action = widget.action;
    return action == null
        ? null
        : GamepadBindingService.instance.bindings.keyOf(action);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled && widget.onTap != null;
    final variant = widget.variant;
    final primary = variant == ConsoleButtonVariant.primary;
    final danger = variant == ConsoleButtonVariant.danger;
    final ghost = variant == ConsoleButtonVariant.ghost;
    final glyph = _glyph;

    final fillColor = !enabled
        ? AppTheme.palette.subtleFill.withValues(alpha: 0.4)
        : primary
        ? AppTheme.accent
        : danger
        ? AppTheme.danger.withValues(alpha: 0.10)
        : ghost
        ? Colors.transparent
        : _focused
        ? AppTheme.accent.withValues(alpha: 0.12)
        : AppTheme.palette.subtleFill;

    final textColor = !enabled
        ? AppTheme.textSecondary.withValues(alpha: 0.5)
        : primary
        ? AppTheme.onAccent
        : danger
        ? AppTheme.danger
        : _focused
        ? AppTheme.textPrimary
        : AppTheme.textSecondary;

    final button = InkWell(
      onTap: enabled ? widget.onTap : null,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      canRequestFocus: enabled,
      onFocusChange: enabled ? _setFocused : null,
      borderRadius: BorderRadius.circular(12),
      focusColor: Colors.transparent,
      child: AnimatedContainer(
        duration: AppFocusRing.duration,
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: fillColor,
          borderRadius: BorderRadius.circular(12),
          border: ghost && !_focused
              ? null
              : AppFocusRing.border(
                  focused: _focused,
                  idleColor: danger
                      ? AppTheme.danger.withValues(alpha: 0.5)
                      : AppTheme.border,
                ),
        ),
        child: Row(
          mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: widget.expand
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          children: [
            if (glyph != null) ...[
              ConsoleKeyBadge(
                glyph: glyph,
                boundKey: _boundKey,
                color: primary
                    ? AppTheme.onAccent.withValues(alpha: 0.22)
                    : null,
              ),
              const SizedBox(width: 8),
            ] else if (widget.icon != null) ...[
              Icon(widget.icon, size: 17, color: textColor),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(
                widget.label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: primary || _focused
                      ? FontWeight.w600
                      : FontWeight.w500,
                  color: textColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final wrapped = widget.tooltip == null
        ? button
        : Tooltip(message: widget.tooltip!, child: button);
    return Material(color: Colors.transparent, child: wrapped);
  }
}

/// 面板内的分组标题（对应 SaveDeck 设置页的分区条）。
class ConsoleSectionHeader extends StatelessWidget {
  const ConsoleSectionHeader(
    this.title, {
    super.key,
    this.icon,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 15,
            decoration: BoxDecoration(
              color: AppTheme.accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 9),
          if (icon != null) ...[
            Icon(icon, size: 16, color: AppTheme.accent),
            const SizedBox(width: 6),
          ],
          Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: AppTheme.textPrimary,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                subtitle!,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
            ),
          ],
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 掌机风格面板外壳。
///
/// 与 Material `AlertDialog` 的区别：占屏更大、标题栏带图标与副标题、
/// 底部操作区与按键提示条分开，手柄用户一眼能看到「现在能按什么」。
class ConsolePanel extends StatelessWidget {
  const ConsolePanel({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.headerActions = const <Widget>[],
    this.children,
    this.actions = const <Widget>[],
    this.hints = const <GamepadHint>[],
    this.hintsVisibleOverride,
    this.width,
    this.maxWidth = 760,
    this.maxHeightFactor = 0.86,
    this.contentPadding = const EdgeInsets.fromLTRB(22, 4, 22, 16),
    this.scrollable = true,
    this.shrinkWrap = false,
    this.body,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 标题栏右侧动作（例如「刷新」「重新扫描」）。
  final List<Widget> headerActions;

  /// 主体内容（简单场景用这个；需要自定义滚动 / 布局时用 [body]）。
  final List<Widget>? children;

  /// 主体内容（接管布局，不再包一层滚动容器）。
  final Widget? body;

  /// 底部操作按钮（右对齐）。
  final List<Widget> actions;

  /// 底部按键提示。
  final List<GamepadHint> hints;

  final bool? hintsVisibleOverride;

  final double? width;
  final double maxWidth;

  /// 面板最高占屏幕高度的比例，超出后主体内部滚动。
  final double maxHeightFactor;

  final EdgeInsetsGeometry contentPadding;
  final bool scrollable;

  /// 内容很少时按内容收缩，不撑到最大宽度。
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final isPhone = screen.width < 640;
    final theme = Theme.of(context);
    final targetWidth =
        width ??
        (isPhone
            ? double.infinity
            : (screen.width * 0.72).clamp(420.0, maxWidth));

    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: isPhone ? 12 : 28,
          vertical: isPhone ? 12 : 32,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: isPhone ? double.infinity : maxWidth,
            maxHeight: screen.height * maxHeightFactor,
          ),
          child: Material(
            color: theme.scaffoldBackgroundColor,
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            elevation: 24,
            shadowColor: Colors.black.withValues(alpha: 0.45),
            child: Container(
              width: shrinkWrap ? null : targetWidth,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                // 用 min + Flexible：内容少时面板按内容收缩，内容多时被
                // maxHeight 卡住后由主体自己滚动，而不是永远占满 86% 屏高。
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(context),
                  Flexible(
                    child: Padding(
                      padding: contentPadding,
                      child:
                          body ??
                          (scrollable
                              ? SingleChildScrollView(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: children ?? const <Widget>[],
                                  ),
                                )
                              : Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: children ?? const <Widget>[],
                                )),
                    ),
                  ),
                  if (actions.isNotEmpty || hints.isNotEmpty)
                    Container(
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: AppTheme.border)),
                        color: AppTheme.palette.subtleFill.withValues(
                          alpha: 0.35,
                        ),
                      ),
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (actions.isNotEmpty)
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.end,
                              children: actions,
                            ),
                          if (hints.isNotEmpty)
                            GamepadHintBar(
                              hints: hints,
                              visibleOverride: hintsVisibleOverride,
                              alignEnd: actions.isEmpty,
                              padding: EdgeInsets.only(
                                top: actions.isEmpty ? 0 : 10,
                                bottom: 2,
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 18, 18, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            AppTheme.accent.withValues(alpha: 0.14),
            Colors.transparent,
          ],
        ),
      ),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: AppTheme.accent),
            ),
            const SizedBox(width: 13),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (headerActions.isNotEmpty) ...[
            const SizedBox(width: 10),
            Wrap(spacing: 8, children: headerActions),
          ],
        ],
      ),
    );
  }
}

/// 弹出一个掌机风格面板。
///
/// 复用 [showGamepadDialog] 的焦点接管：打开即把焦点交给第一个控件，方向键
/// 只在面板内移动，不会逃到背后的页面。
Future<T?> showConsoleDialog<T>({
  required BuildContext context,
  required ConsolePanel Function(BuildContext context) panel,
  bool barrierDismissible = true,
  bool autofocusFirst = true,
  bool wrapAround = true,
  Color? barrierColor,
}) {
  return showGamepadDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor ?? Colors.black.withValues(alpha: 0.62),
    autofocusFirst: autofocusFirst,
    wrapAround: wrapAround,
    builder: (dialogContext) => panel(dialogContext),
  );
}

/// 常用提示的快捷构造。
class ConsoleHints {
  ConsoleHints._();

  static GamepadHint confirm([String label = '确认']) =>
      GamepadHint(label, action: GamepadAction.open);

  static GamepadHint back([String label = '返回']) =>
      GamepadHint(label, action: GamepadAction.back);

  static GamepadHint menu([String label = '选项']) =>
      GamepadHint(label, action: GamepadAction.menu);

  static GamepadHint search([String label = '搜索']) =>
      GamepadHint(label, action: GamepadAction.search);

  static GamepadHint previous(String label, {String glyph = 'LB'}) =>
      GamepadHint(label, glyph: glyph);

  static GamepadHint next(String label, {String glyph = 'RB'}) =>
      GamepadHint(label, glyph: glyph);
}
