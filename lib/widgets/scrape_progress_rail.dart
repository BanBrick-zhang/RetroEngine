import 'package:flutter/material.dart';

import '../services/background_scrape_service.dart';
import '../theme.dart';

/// 主界面右侧的后台任务进度条（竖排、悬浮）。
///
/// 与常驻选项栏同一套观感：圆角玻璃面板浮在内容之上，纵向排列图标、
/// 竖向进度条和百分比。整条可点进任务中心，运行中额外给出「取消」、
/// 失败时给出「重试」，不必先进入任务中心。
class ScrapeProgressRail extends StatelessWidget {
  const ScrapeProgressRail({
    super.key,
    required this.status,
    required this.onOpenTasks,
    required this.onCancel,
    required this.onRetry,
  });

  final ScrapeStatus status;
  final VoidCallback onOpenTasks;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final running = status.running;
    final hasFailure = status.failed > 0;
    final tint = running
        ? AppTheme.accent
        : (hasFailure ? AppTheme.warning : AppTheme.success);
    final percent = (status.progress * 100).round();
    final label = running
        ? '后台搜刮 $percent%${status.currentName.isEmpty ? '' : ' · ${status.currentName}'}（点击打开任务中心）'
        : '后台搜刮完成：成功 ${status.success} · 失败 ${status.failed}（点击打开任务中心）';

    return SafeArea(
      left: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 6, 6, 6),
        child: Center(
          child: SizedBox(
            width: 46,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 竖向进度条长度跟着可用高度伸缩，矮屏（横屏 / 分屏）也不会撑破。
                final barLength = (constraints.maxHeight - 132).clamp(
                  34.0,
                  120.0,
                );
                return Material(
                  color: AppTheme.palette.glassFill,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: AppTheme.border.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Tooltip(
                    message: label,
                    child: InkWell(
                      onTap: onOpenTasks,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              running
                                  ? Icons.downloading
                                  : (hasFailure
                                        ? Icons.error_outline
                                        : Icons.check_circle_outline),
                              size: 18,
                              color: tint,
                            ),
                            const SizedBox(height: 8),
                            // 转 90° 的线性进度条：自下而上填充，形成竖排效果。
                            RotatedBox(
                              quarterTurns: 3,
                              child: SizedBox(
                                width: barLength,
                                child: LinearProgressIndicator(
                                  value: running
                                      ? (status.progress > 0
                                            ? status.progress
                                            : null)
                                      : 1,
                                  minHeight: 4,
                                  backgroundColor: AppTheme.subtleFill,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    tint,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              running
                                  ? '$percent%'
                                  : '${status.success}/${status.success + status.failed}',
                              style: TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (running)
                              _RailAction(
                                icon: Icons.stop_circle_outlined,
                                tooltip: '取消后台搜刮',
                                color: AppTheme.danger,
                                onTap: onCancel,
                              )
                            else if (hasFailure)
                              _RailAction(
                                icon: Icons.refresh_rounded,
                                tooltip: '重试失败任务',
                                color: AppTheme.textPrimary,
                                onTap: onRetry,
                              ),
                            const SizedBox(height: 4),
                            _RailAction(
                              icon: Icons.chevron_right,
                              tooltip: '打开任务中心',
                              color: AppTheme.textSecondary,
                              onTap: onOpenTasks,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 竖条里的小图标按钮：24×24，方形圆角，不抢进度信息的视觉重心。
class _RailAction extends StatelessWidget {
  const _RailAction({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(7),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 24,
            height: 24,
            child: Icon(icon, size: 15, color: color),
          ),
        ),
      ),
    );
  }
}
