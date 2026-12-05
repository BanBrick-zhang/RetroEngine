import 'package:flutter/material.dart';

import '../theme.dart';

/// 应用 Logo 资源（与 Android 启动图标同源）。
const String kAppIconAsset = 'img/RetroEngine.png';

/// 「选项」菜单中的一项。
class SideMenuAction {
  final String id;
  final String label;
  final String subtitle;
  final IconData icon;

  /// 所属分组标题（如「库工具」「同步」「设置」「关于」）。
  ///
  /// 相邻条目分组不同时，会在条目上方插入一条分组小标题，
  /// 让扁平列表变成有层级的功能分区。
  final String? group;

  const SideMenuAction({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.icon,
    this.group,
  });
}

/// 从左侧滑出的「选项」菜单，点击返回所选项的 [SideMenuAction.id]。
///
/// [footerActions] 固定在菜单底部（例如「关于」「设置」），不随列表滚动。
/// 横屏覆盖约 1/4 屏宽，竖屏按约 1/4 屏面积取宽度，保证菜单项可点击。
Future<String?> showSideMenu(
  BuildContext context, {
  required List<SideMenuAction> actions,
  List<SideMenuAction> footerActions = const <SideMenuAction>[],
  String title = 'RetroEngine',
  String? subtitle,
}) {
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '选项',
    barrierColor: Colors.black.withValues(alpha: 0.2),
    transitionDuration: const Duration(milliseconds: 240),
    pageBuilder: (context, animation, secondary) => _SideMenu(
      actions: actions,
      footerActions: footerActions,
      title: title,
      subtitle: subtitle ?? '',
    ),
    transitionBuilder: (context, animation, secondary, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(-0.12, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _SideMenu extends StatefulWidget {
  final List<SideMenuAction> actions;
  final List<SideMenuAction> footerActions;
  final String title;
  final String subtitle;

  const _SideMenu({
    required this.actions,
    required this.footerActions,
    required this.title,
    required this.subtitle,
  });

  @override
  State<_SideMenu> createState() => _SideMenuState();
}

class _SideMenuState extends State<_SideMenu>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    // 菜单项依次淡入，形成轻量的错峰动画。
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    )..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    // 按可用宽度取断点，而不是只看方向：宽屏占 1/4，窄屏占一半左右。
    final wide = size.width >= 600;
    final width = (wide ? size.width * 0.25 : size.width * 0.52).clamp(
      wide ? 230.0 : 200.0,
      340.0,
    );

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 0, 10),
        child: SizedBox(
          width: width,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            // 面板必须完全不透明：半透明 + 背景模糊会让库页顶部的标签
            // 透出来，在标题下方形成两条色带（看起来像多余的下划线）。
            child: Container(
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: AppTheme.isDark
                      ? AppTheme.border
                      : AppTheme.border.withValues(alpha: 0.7),
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 28,
                    offset: const Offset(4, 8),
                  ),
                ],
              ),
              // 必须补一层 Material：`showGeneralDialog` 的内容不经过
              // `Material`，Text 会继承 `WidgetsApp` 的兜底样式（黄色双下划线，
              // 用于提示「文本没有 Material 祖先」）。之前只有列表项与底部
              // 按钮各自包了 Material，标题区没有，于是标题下方多出两条黄线。
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
                        itemCount: widget.actions.length,
                        itemBuilder: (context, index) => _item(index),
                      ),
                    ),
                    if (widget.footerActions.isNotEmpty) _footer(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              image: const DecorationImage(
                image: AssetImage(kAppIconAsset),
                fit: BoxFit.cover,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: AppTheme.accent.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (widget.subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    widget.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 固定在底部的入口（关于 / 设置），左右等宽排列。
  Widget _footer() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
          child: Row(
            children: [
              for (var i = 0; i < widget.footerActions.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: _footerItem(widget.footerActions[i])),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _footerItem(SideMenuAction action) {
    return FocusGlow(
      radius: 12,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => Navigator.of(context).pop(action.id),
          child: Ink(
            decoration: BoxDecoration(
              color: AppTheme.accent.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.border.withValues(alpha: 0.6)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(action.icon, size: 16, color: AppTheme.accent),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    action.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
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

  Widget _item(int index) {
    final action = widget.actions[index];
    final start = (0.12 + index * 0.1).clamp(0.0, 0.7);
    final animation = CurvedAnimation(
      parent: _controller,
      curve: Interval(start, 1, curve: Curves.easeOutCubic),
    );
    final showGroupHeader =
        action.group != null &&
        (index == 0 || widget.actions[index - 1].group != action.group);
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.12),
          end: Offset.zero,
        ).animate(animation),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showGroupHeader)
              Padding(
                padding: EdgeInsets.fromLTRB(12, index == 0 ? 0 : 10, 12, 6),
                child: Text(
                  action.group!,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.0,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: FocusGlow(
                radius: 14,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => Navigator.of(context).pop(action.id),
                    child: Ink(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: AppTheme.accent.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              action.icon,
                              size: 18,
                              color: AppTheme.accent,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  action.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  action.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right,
                            size: 18,
                            color: AppTheme.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
