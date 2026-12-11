import 'dart:async';

import 'package:flutter/material.dart';

import '../services/background_scrape_service.dart';
import '../theme.dart';

/// 顶栏里的后台搜刮进度（横向小胶囊）。
///
/// 取代原先贴在屏幕右侧的竖条：现在放在顶部搜索框左侧的空白处，横向排布，
/// 不覆盖任何内容。运行中显示进度与百分比，点到胶囊上进入任务中心；
/// 队列结束后保留约 1.5 秒再自动收起，不会一直占着顶栏。
class ScrapeProgressChip extends StatefulWidget {
  const ScrapeProgressChip({
    super.key,
    required this.onOpenTasks,
    required this.onCancel,
    required this.onRetry,
    this.compact = false,
  });

  final VoidCallback onOpenTasks;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  /// 窄屏：只留图标与状态，隐藏进度条与百分比，避免顶栏溢出。
  final bool compact;

  @override
  State<ScrapeProgressChip> createState() => _ScrapeProgressChipState();
}

class _ScrapeProgressChipState extends State<ScrapeProgressChip> {
  Timer? _hideTimer;
  bool _hidden = false;
  bool _wasRunning = false;

  @override
  void initState() {
    super.initState();
    _wasRunning = BackgroundScrapeService.instance.status.running;
    BackgroundScrapeService.instance.addListener(_onStatusChanged);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    BackgroundScrapeService.instance.removeListener(_onStatusChanged);
    super.dispose();
  }

  void _onStatusChanged() {
    if (!mounted) return;
    final running = BackgroundScrapeService.instance.status.running;
    if (running) {
      // 新一轮开始：取消收起计时，重新显示。
      _hideTimer?.cancel();
      _hideTimer = null;
      setState(() => _hidden = false);
    } else if (_wasRunning) {
      // 队列刚结束：完成提示只保留 1.5 秒。
      _hideTimer?.cancel();
      _hideTimer = Timer(const Duration(milliseconds: 1500), () {
        if (!mounted) return;
        setState(() => _hidden = true);
      });
      setState(() {});
    } else {
      setState(() {});
    }
    _wasRunning = running;
  }

  @override
  Widget build(BuildContext context) {
    final status = BackgroundScrapeService.instance.status;
    if (status.total <= 0) return const SizedBox.shrink();
    if (!status.running && _hidden) return const SizedBox.shrink();

    final running = status.running;
    final hasFailure = status.failed > 0;
    final tint = running
        ? AppTheme.accent
        : (hasFailure ? AppTheme.warning : AppTheme.success);
    final percent = (status.progress * 100).round();
    final label = running
        ? '后台搜刮 $percent%${status.currentName.isEmpty ? '' : ' · ${status.currentName}'}（点击打开任务中心）'
        : '后台搜刮完成：成功 ${status.success} · 失败 ${status.failed}（点击打开任务中心）';

    return Tooltip(
      message: label,
      child: Material(
        color: AppTheme.palette.glassFill,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: BorderSide(color: AppTheme.border.withValues(alpha: 0.6)),
        ),
        child: InkWell(
          onTap: widget.onOpenTasks,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 7 : 9,
              vertical: 5,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  running
                      ? Icons.downloading
                      : (hasFailure
                            ? Icons.error_outline
                            : Icons.check_circle_outline),
                  size: 14,
                  color: tint,
                ),
                if (!widget.compact) ...<Widget>[
                  const SizedBox(width: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: SizedBox(
                      width: 44,
                      child: LinearProgressIndicator(
                        value: running
                            ? (status.progress > 0 ? status.progress : null)
                            : 1,
                        minHeight: 3,
                        backgroundColor: AppTheme.subtleFill,
                        valueColor: AlwaysStoppedAnimation<Color>(tint),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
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
                ],
                if (running) ...<Widget>[
                  const SizedBox(width: 5),
                  _ChipAction(
                    icon: Icons.stop_circle_outlined,
                    tooltip: '取消后台搜刮',
                    color: AppTheme.danger,
                    onTap: widget.onCancel,
                  ),
                ] else if (hasFailure) ...<Widget>[
                  const SizedBox(width: 5),
                  _ChipAction(
                    icon: Icons.refresh_rounded,
                    tooltip: '重试失败任务',
                    color: AppTheme.textPrimary,
                    onTap: widget.onRetry,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 胶囊里的小图标按钮：20×20，方形圆角，不抢进度信息的视觉重心。
class _ChipAction extends StatelessWidget {
  const _ChipAction({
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
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 20,
            height: 20,
            child: Icon(icon, size: 13, color: color),
          ),
        ),
      ),
    );
  }
}

/// 顶栏里紧跟进度胶囊右侧的成功 / 失败计数提示。
///
/// 原先显示在游戏卡片列底部，现迁移到页面正上方，与进度条、搜索框统一
/// 排布：运行中显示「成功 s · 失败 f」，队列结束后自动收起。
class ScrapeStatusText extends StatelessWidget {
  const ScrapeStatusText({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: BackgroundScrapeService.instance,
      builder: (context, _) {
        final status = BackgroundScrapeService.instance.status;
        if (!status.running) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Text.rich(
            TextSpan(
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.textSecondary,
              ),
              children: <InlineSpan>[
                TextSpan(text: '成功 '),
                TextSpan(
                  text: '${status.success}',
                  style: TextStyle(color: AppTheme.success),
                ),
                TextSpan(text: ' · 失败 '),
                TextSpan(
                  text: '${status.failed}',
                  style: TextStyle(
                    color: status.failed > 0
                        ? AppTheme.warning
                        : AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
