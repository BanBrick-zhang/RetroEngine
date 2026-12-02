import 'package:flutter/material.dart';

import '../../models/play_stats.dart';
import '../../theme.dart';

/// 详情页的「游玩统计 + 存档时间」卡片。
///
/// 纯展示组件：数据由详情页从 [PlaytimeService] 与云存档服务批量取好再传入，
/// 卡片自身不做任何异步查询。
///
/// 布局随可用宽度切换：详情页横屏时信息栏可能只有 190dp 左右，
/// 此时两列统计会互相挤压、数值被迫换行，因此窄栏改为「标签 + 数值」
/// 单行排布；同时时间戳换成更短的 `MM-DD HH:mm`，保证不溢出。
class PlayStatsCard extends StatelessWidget {
  const PlayStatsCard({
    super.key,
    required this.stats,
    required this.cloudSyncMs,
    required this.localSaveTime,
  });

  final PlayStats stats;

  /// 最近一次云同步时间（毫秒时间戳）；null 表示尚未同步。
  final int? cloudSyncMs;

  /// 本地存档最新修改时间；null 表示没有存档。
  final DateTime? localSaveTime;

  /// 低于该宽度改用单行紧凑排布。
  static const double _compactBreakpoint = 252;

  @override
  Widget build(BuildContext context) {
    final hasRecord = stats.playCount > 0;
    final recent = hasRecord
        ? PlayTimeFormat.lastPlayedLabel(stats.lastPlayedAt)
        : '尚未游玩';

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < _compactBreakpoint;
        final cloudLabel = cloudSyncMs == null
            ? '尚未同步'
            : _formatDateTime(
                DateTime.fromMillisecondsSinceEpoch(cloudSyncMs!),
                compact: compact,
              );
        final localLabel = localSaveTime == null
            ? '暂无本地存档'
            : _formatDateTime(localSaveTime!, compact: compact);

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (compact) ...[
                _StatRow(
                  icon: Icons.schedule_rounded,
                  label: '累计时长',
                  value: PlayTimeFormat.format(stats.playSeconds),
                ),
                const SizedBox(height: 7),
                _StatRow(
                  icon: Icons.play_circle_outline_rounded,
                  label: '启动次数',
                  value: '${stats.playCount} 次',
                ),
                const SizedBox(height: 7),
                _StatRow(
                  icon: Icons.history_rounded,
                  label: '最近游玩',
                  value: recent,
                ),
              ] else ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: _StatCell(
                        icon: Icons.schedule_rounded,
                        value: PlayTimeFormat.format(stats.playSeconds),
                        label: '累计时长',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _StatCell(
                        icon: Icons.play_circle_outline_rounded,
                        value: '${stats.playCount} 次',
                        label: '启动次数',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _StatCell(
                  icon: Icons.history_rounded,
                  value: recent,
                  label: '最近游玩',
                ),
              ],
              const SizedBox(height: 8),
              Divider(height: 14, color: AppTheme.border),
              _SaveRow(
                icon: Icons.cloud_outlined,
                label: '云存档',
                value: cloudLabel,
              ),
              const SizedBox(height: 6),
              _SaveRow(
                icon: Icons.save_outlined,
                label: '本地存档',
                value: localLabel,
              ),
            ],
          ),
        );
      },
    );
  }

  static String _formatDateTime(DateTime t, {bool compact = false}) {
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(t.hour)}:${two(t.minute)}';
    if (compact) return '${two(t.month)}-${two(t.day)} $time';
    return '${t.year}-${two(t.month)}-${two(t.day)} $time';
  }
}

/// 窄栏统计行：标签在左、数值在右，各占一行不换行。
class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 14, color: AppTheme.accent),
        const SizedBox(width: 6),
        Text(
          label,
          maxLines: 1,
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            textAlign: TextAlign.right,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({
    required this.icon,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: AppTheme.accent),
        const SizedBox(width: 6),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 12.5,
                  height: 1.15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SaveRow extends StatelessWidget {
  const _SaveRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 14, color: AppTheme.accent),
        const SizedBox(width: 6),
        Text(
          label,
          maxLines: 1,
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
        const SizedBox(width: 8),
        // 用 Expanded 占满剩余空间并右对齐，避免 Spacer + Flexible
        // 在窄栏里把时间戳挤成省略号或折行。
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            textAlign: TextAlign.right,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}