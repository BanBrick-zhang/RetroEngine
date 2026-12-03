import 'package:flutter/material.dart';

import '../../theme.dart';

/// 详情页的「存档时间」卡片：云同步时间 + 本地存档修改时间。
///
/// 累计时长 / 启动次数 / 最近游玩已上移到详情页顶部标题行右侧，这里只保留
/// 与存档相关的两条信息，避免同一屏出现两组重复的统计。
///
/// 布局随可用宽度切换：详情页横屏时信息栏可能只有 190dp 左右，宽格式的
/// `yyyy-MM-dd HH:mm` 会被压到折行，因此窄栏改用 `MM-DD HH:mm`。
class SaveTimesCard extends StatelessWidget {
  const SaveTimesCard({
    super.key,
    required this.cloudSyncMs,
    required this.localSaveTime,
    this.showCloud = true,
  });

  /// 最近一次云同步时间（毫秒时间戳）；null 表示尚未同步。
  final int? cloudSyncMs;

  /// 本地存档最新修改时间；null 表示没有存档。
  final DateTime? localSaveTime;

  /// 是否显示「云存档」一行。详情页已把云同步时间放到顶栏同步按钮旁，
  /// 这里就只保留本地存档时间，避免同一屏重复。
  final bool showCloud;

  /// 低于该宽度改用短时间戳。
  static const double _compactBreakpoint = 252;

  @override
  Widget build(BuildContext context) {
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
              if (showCloud) ...[
                _SaveRow(
                  icon: Icons.cloud_outlined,
                  label: '云存档',
                  value: cloudLabel,
                ),
                const SizedBox(height: 6),
              ],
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
