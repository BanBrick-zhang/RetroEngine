import 'package:flutter/material.dart';

import '../services/background_scrape_service.dart';
import '../services/screenscraper_service.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_toast.dart';
import '../widgets/log_viewer.dart';

/// 任务中心：后台搜刮的完整状态视图。
///
/// 除了进度，还能看到每一项的失败原因、单独重试、整体取消，
/// 以及清理已结束的记录——首页那条进度条只负责「有没有在跑」。
class TaskCenterScreen extends StatelessWidget {
  const TaskCenterScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context)
        .push<void>(AppPageRoute(builder: (_) => const TaskCenterScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final service = BackgroundScrapeService.instance;
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('任务中心'),
        actions: [
          AppIconButton(
            icon: Icons.receipt_long_outlined,
            label: '查看运行日志',
            onPressed: () => showAppLogSheet(context),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: AnimatedBuilder(
            animation: service,
            builder: (context, _) {
              final tasks = service.tasks.reversed.toList();
              if (tasks.isEmpty) {
                return _emptyView(context);
              }
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  _summaryCard(context, service),
                  const SizedBox(height: 12),
                  for (final task in tasks) ...[
                    _taskTile(context, service, task),
                    const SizedBox(height: 8),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _emptyView(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: GlassCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.task_alt_outlined,
                color: AppTheme.textSecondary,
                size: 36,
              ),
              const SizedBox(height: 12),
              Text(
                '暂无搜索任务',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              ),
              const SizedBox(height: 6),
              Text(
                '在游戏库中选择游戏搜刮后，进度、失败原因和重试入口都会出现在这里。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summaryCard(BuildContext context, BackgroundScrapeService service) {
    final status = service.status;
    final failed = service.failedCount;
    final canceled = service.canceledCount;
    final running = service.isRunning;
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                running
                    ? Icons.downloading_rounded
                    : Icons.check_circle_outline,
                size: 16,
                color: running ? AppTheme.accent : AppTheme.success,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  status.message.isEmpty
                      ? (running ? '正在执行…' : '队列空闲')
                      : status.message,
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 12.5),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (status.total > 0) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: status.progress,
              minHeight: 4,
              backgroundColor: AppTheme.border,
              valueColor: AlwaysStoppedAnimation<Color>(AppTheme.accent),
            ),
            const SizedBox(height: 8),
            Text(
              '进度 ${status.completed}/${status.total} · 成功 ${status.success}'
              ' · 失败 $failed${canceled > 0 ? ' · 取消 $canceled' : ''}',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11.5),
            ),
          ],
          const SizedBox(height: 10),
          _quotaRow(context),
          const SizedBox(height: 10),
          _rateLimitRow(context, service),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (running || service.isPaused)
                OutlinedButton.icon(
                  onPressed: () {
                    if (service.isPaused) {
                      service.resume();
                      AppToast.show(context, '已继续执行队列');
                    } else {
                      service.pause();
                      AppToast.show(context, '已暂停：当前任务结束后停止');
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, kMinTouchTarget),
                    foregroundColor: AppTheme.textPrimary,
                    side: BorderSide(color: AppTheme.border),
                  ),
                  icon: Icon(
                    service.isPaused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_circle_outline,
                    size: 18,
                  ),
                  label: Text(service.isPaused ? '继续' : '暂停'),
                ),
              if (running)
                OutlinedButton.icon(
                  onPressed: () {
                    service.cancelAll();
                    AppToast.show(context, '已取消排队中的任务');
                  },
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, kMinTouchTarget),
                    foregroundColor: AppTheme.danger,
                    side: BorderSide(
                      color: AppTheme.danger.withValues(alpha: 0.5),
                    ),
                  ),
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('取消全部'),
                ),
              if (failed > 0)
                FilledButton.icon(
                  onPressed: service.retryFailed,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, kMinTouchTarget),
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text('重试失败（$failed）'),
                ),
              if (service.hasFinished)
                TextButton.icon(
                  onPressed: () {
                    service.clearFinished();
                    AppToast.show(context, '已清理结束的任务');
                  },
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, kMinTouchTarget),
                    foregroundColor: AppTheme.textSecondary,
                  ),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                  label: const Text('清理已结束'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 配额展示：今日用量进度 + 每分钟上限。
  Widget _quotaRow(BuildContext context) {
    return ValueListenableBuilder<ScrapeQuota?>(
      valueListenable: ScreenscraperService.quotaNotifier,
      builder: (context, quota, _) {
        if (quota == null) {
          return Text(
            '配额：发一次请求后显示今日已用 / 上限',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
          );
        }
        final color = quota.exhausted
            ? AppTheme.danger
            : (quota.dayRatio > 0.8 ? AppTheme.warning : AppTheme.success);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.speed_rounded, size: 14, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    quota.maxRequestsPerDay > 0
                        ? '今日配额 ${quota.requestsToday}/${quota.maxRequestsPerDay}'
                              '${quota.exhausted ? '（已用尽）' : '，剩余 ${quota.remaining}'}'
                        : '今日已用 ${quota.requestsToday} 次',
                    style: TextStyle(
                      color: quota.exhausted
                          ? AppTheme.danger
                          : AppTheme.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ),
                if (quota.maxRequestsPerMin > 0)
                  Text(
                    '${quota.maxRequestsPerMin}/分钟',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
            if (quota.maxRequestsPerDay > 0) ...[
              const SizedBox(height: 5),
              LinearProgressIndicator(
                value: quota.dayRatio,
                minHeight: 3,
                backgroundColor: AppTheme.border,
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ],
          ],
        );
      },
    );
  }

  /// 请求间隔（限速）：避免批量搜刮瞬间打满每分钟配额。
  Widget _rateLimitRow(BuildContext context, BackgroundScrapeService service) {
    const options = <int>[0, 500, 1000, 2000];
    return Row(
      children: [
        Icon(Icons.timer_outlined, size: 14, color: AppTheme.textSecondary),
        const SizedBox(width: 6),
        Text(
          '任务间隔',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11.5),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Wrap(
            spacing: 6,
            children: options.map((ms) {
              final selected = service.intervalMs == ms;
              return ChoiceChip(
                label: Text(
                  ms == 0 ? '不限' : '${ms ~/ 1000}s',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: selected ? Colors.white : AppTheme.textPrimary,
                  ),
                ),
                selected: selected,
                selectedColor: AppTheme.accent,
                backgroundColor: AppTheme.subtleFill,
                side: BorderSide(
                  color: selected ? AppTheme.accent : AppTheme.border,
                ),
                visualDensity: VisualDensity.compact,
                onSelected: (_) => service.setInterval(ms),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _taskTile(
    BuildContext context,
    BackgroundScrapeService service,
    ScrapeTask task,
  ) {
    final (icon, color, stateLabel) = switch (task.state) {
      ScrapeTaskState.queued => (
        Icons.schedule_rounded,
        AppTheme.textSecondary,
        '排队中',
      ),
      ScrapeTaskState.running => (
        Icons.downloading_rounded,
        AppTheme.accent,
        '进行中',
      ),
      ScrapeTaskState.success => (
        Icons.check_circle_rounded,
        AppTheme.success,
        '已完成',
      ),
      ScrapeTaskState.failed => (Icons.error_rounded, AppTheme.danger, '失败'),
      ScrapeTaskState.canceled => (
        Icons.remove_circle_outline,
        AppTheme.textSecondary,
        '已取消',
      ),
    };

    final showProgress =
        task.isRunning && task.progress > 0 && task.progress < 1;
    return GlassCard(
      radius: 14,
      blur: 8,
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  task.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  stateLabel == '失败'
                      ? '失败：${task.error ?? task.message}'
                      : task.message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11.5, height: 1.4),
                ),
                if (showProgress) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: task.progress,
                    minHeight: 2.5,
                    backgroundColor: AppTheme.border,
                    valueColor: AlwaysStoppedAnimation<Color>(AppTheme.accent),
                  ),
                ],
              ],
            ),
          ),
          if (task.isFailed)
            AppIconButton(
              icon: Icons.refresh_rounded,
              label: '重试 ${task.name}',
              onPressed: () {
                service.retryTask(task.key);
                AppToast.show(context, '已重新排队：${task.name}');
              },
            ),
          if (task.state == ScrapeTaskState.queued || task.isRunning)
            AppIconButton(
              icon: Icons.close_rounded,
              label: '取消 ${task.name}',
              onPressed: () {
                service.cancelTask(task.key);
                AppToast.show(
                  context,
                  task.isRunning ? '将在当前步骤结束后停止' : '已取消：${task.name}',
                );
              },
            ),
        ],
      ),
    );
  }
}
