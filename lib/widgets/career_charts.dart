import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/play_stats.dart';
import '../theme.dart';

/// 近 N 天的游玩柱状图。
///
/// [secondsByDay] 的键是当天 0 点；缺失的日期按 0 处理。点击任意一列会
/// 通过 [onTapDay] 回传对应日期，供生涯页展开当日游戏明细。
class DailyPlayBars extends StatelessWidget {
  final Map<DateTime, int> secondsByDay;
  final int days;
  final ValueChanged<DateTime>? onTapDay;

  const DailyPlayBars({
    super.key,
    required this.secondsByDay,
    required this.days,
    this.onTapDay,
  });

  /// 生成从 [start] 起连续 [count] 天的 0 点日期。
  static List<DateTime> dayRange(DateTime end, int count) {
    final day = DateTime(end.year, end.month, end.day);
    return <DateTime>[
      for (var i = count - 1; i >= 0; i--)
        DateTime(day.year, day.month, day.day - i),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final dates = dayRange(today, days);
    var maxSeconds = 0;
    for (final date in dates) {
      final value = secondsByDay[date] ?? 0;
      if (value > maxSeconds) maxSeconds = value;
    }
    final total = dates.fold<int>(
      0,
      (sum, date) => sum + (secondsByDay[date] ?? 0),
    );
    if (total == 0) {
      return SizedBox(
        height: 120,
        child: Center(
          child: Text(
            '近 $days 天还没有游玩记录',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
          ),
        ),
      );
    }

    // 30 天视图标签太密，按固定间隔抽稀；7 天视图每天都标。
    final labelStep = days <= 7 ? 1 : (days <= 14 ? 2 : 5);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '单日最高 ${PlayTimeFormat.compact(maxSeconds)}',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 10.5),
            ),
            const Spacer(),
            Text(
              '合计 ${PlayTimeFormat.compact(total)}',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 10.5),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 132,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < dates.length; i++)
                Expanded(
                  child: _bar(
                    dates[i],
                    secondsByDay[dates[i]] ?? 0,
                    maxSeconds,
                    showLabel: i % labelStep == 0 || i == dates.length - 1,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _bar(
    DateTime date,
    int seconds,
    int maxSeconds, {
    required bool showLabel,
  }) {
    final today = DateTime.now();
    final isToday =
        date.year == today.year &&
        date.month == today.month &&
        date.day == today.day;
    final ratio = maxSeconds == 0 ? 0.0 : seconds / maxSeconds;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTapDay == null ? null : () => onTapDay!(date),
      child: Semantics(
        button: onTapDay != null,
        label:
            '${date.month} 月 ${date.day} 日，'
            '${PlayTimeFormat.format(seconds)}',
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final fullHeight = constraints.maxHeight;
                  // 有数据时至少留 3px，避免几分钟的游玩在图上完全消失。
                  final height = seconds <= 0
                      ? 3.0
                      : math.max(3.0, fullHeight * ratio);
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      width: days > 14 ? 6 : 12,
                      height: height,
                      decoration: BoxDecoration(
                        color: seconds <= 0
                            ? AppTheme.subtleFill
                            : isToday
                            ? AppTheme.accent
                            : AppTheme.accent.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 12,
              child: showLabel
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${date.month}/${date.day}',
                        style: TextStyle(
                          color: isToday
                              ? AppTheme.accent
                              : AppTheme.textSecondary,
                          fontSize: 9,
                          fontWeight: isToday
                              ? FontWeight.w700
                              : FontWeight.w400,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

/// 平台分布环图的一段。
class PlatformSlice {
  final String label;
  final int seconds;
  final Color color;

  const PlatformSlice({
    required this.label,
    required this.seconds,
    required this.color,
  });
}

/// 平台分布环图 + 图例。
class PlatformDonut extends StatelessWidget {
  final List<PlatformSlice> slices;

  /// 紧凑模式：环图缩小、图例放到环图下方，适合和日历并排占半行。
  final bool compact;

  const PlatformDonut({super.key, required this.slices, this.compact = false});

  static const List<Color> palette = <Color>[
    Color(0xFF6C8CFF),
    Color(0xFF54C6A8),
    Color(0xFFF0A85A),
    Color(0xFFE06C9F),
    Color(0xFF9E7BE0),
    Color(0xFF5BB9E8),
    Color(0xFFB7C46B),
    Color(0xFFC98F6A),
  ];

  static Color colorAt(int index) => palette[index % palette.length];

  @override
  Widget build(BuildContext context) {
    final total = slices.fold<int>(0, (sum, slice) => sum + slice.seconds);
    if (total <= 0) {
      return SizedBox(
        height: 120,
        child: Center(
          child: Text(
            '还没有平台分布数据',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
          ),
        ),
      );
    }

    final chartSize = compact ? 96.0 : 138.0;
    final chart = SizedBox(
      width: chartSize,
      height: chartSize,
      child: CustomPaint(
        painter: _DonutPainter(
          slices: slices,
          total: total,
          stroke: compact ? 11 : 15,
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${slices.length}',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: compact ? 17 : 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '个平台',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: compact ? 9 : 10,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final legend = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final slice in slices)
          Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 1.5 : 3),
            child: Row(
              children: [
                Container(
                  width: compact ? 6 : 8,
                  height: compact ? 6 : 8,
                  decoration: BoxDecoration(
                    color: slice.color,
                    shape: BoxShape.circle,
                  ),
                ),
                SizedBox(width: compact ? 5 : 8),
                Expanded(
                  child: Text(
                    slice.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: compact ? 10 : 12,
                    ),
                  ),
                ),
                SizedBox(width: compact ? 4 : 8),
                Text(
                  '${(slice.seconds / total * 100).round()}%',
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: compact ? 9.5 : 11,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
      ],
    );

    if (compact) {
      // 半行宽度容不下「环图 + 图例」横排，统一改成上下结构。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: chart),
          const SizedBox(height: 10),
          legend,
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 480) {
          return Row(
            children: [
              chart,
              const SizedBox(width: 20),
              Expanded(child: legend),
            ],
          );
        }
        return Column(children: [chart, const SizedBox(height: 14), legend]);
      },
    );
  }
}

class _DonutPainter extends CustomPainter {
  final List<PlatformSlice> slices;
  final int total;
  final double stroke;

  _DonutPainter({required this.slices, required this.total, this.stroke = 15});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - stroke * 0.7;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = AppTheme.subtleFill;
    canvas.drawCircle(center, radius, track);

    // 段与段之间留一点缝隙，视觉上更容易分辨相邻平台。
    const gap = 0.035;
    var start = -math.pi / 2;
    for (final slice in slices) {
      final sweep = slice.seconds / total * math.pi * 2;
      if (sweep <= gap * 2) {
        start += sweep;
        continue;
      }
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = slice.color
        ..strokeCap = StrokeCap.butt;
      canvas.drawArc(rect, start + gap, sweep - gap * 2, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) =>
      oldDelegate.total != total ||
      oldDelegate.stroke != stroke ||
      oldDelegate.slices.length != slices.length ||
      _signature(oldDelegate.slices) != _signature(slices);

  String _signature(List<PlatformSlice> value) =>
      value.map((slice) => '${slice.label}:${slice.seconds}').join('|');
}

/// 日历热力图：每列一周、每行一个固定星期，点击某天查看当天玩了什么。
class ActivityHeatmap extends StatelessWidget {
  final Map<DateTime, int> secondsByDay;
  final ValueChanged<DateTime>? onTapDay;

  /// 紧凑模式：与平台分布并排显示时压缩列数与说明文字。
  final bool compact;

  const ActivityHeatmap({
    super.key,
    required this.secondsByDay,
    this.onTapDay,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final todayStart = DateTime(today.year, today.month, today.day);

    return LayoutBuilder(
      builder: (context, constraints) {
        // 450 宽时约 26 列（半年）；并排显示只剩半行宽度，至少保留 6 列。
        final minWeeks = compact ? 6 : 10;
        final weeks = ((constraints.maxWidth - 20) / 15).floor().clamp(
          minWeeks,
          26,
        );
        // 扣掉左侧星期标签和列间距后，把剩余宽度均分给单元格。
        final cell = math.min(
          18.0,
          math.max(
            compact ? 7.0 : 9.0,
            (constraints.maxWidth - 18 - weeks * 3) / weeks,
          ),
        );
        // 从本周往回推 weeks-1 周，再把起点对齐到周一。
        final start = todayStart.subtract(
          Duration(days: todayStart.weekday - 1 + (weeks - 1) * 7),
        );

        var maxSeconds = 0;
        for (final value in secondsByDay.values) {
          if (value > maxSeconds) maxSeconds = value;
        }

        Widget cellFor(int column, int row) {
          final date = start.add(Duration(days: column * 7 + row));
          final future = date.isAfter(todayStart);
          final seconds = secondsByDay[date] ?? 0;
          final color = future
              ? Colors.transparent
              : seconds <= 0
              ? AppTheme.subtleFill.withValues(alpha: 0.55)
              : AppTheme.accent.withValues(
                  alpha: _heatAlpha(seconds, maxSeconds),
                );
          final content = Container(
            width: cell,
            height: cell,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2.5),
              border: future
                  ? null
                  : Border.all(
                      color: AppTheme.border.withValues(alpha: 0.25),
                      width: 0.5,
                    ),
            ),
          );
          if (future) return content;
          return Tooltip(
            message:
                '${date.month} 月 ${date.day} 日 · '
                '${PlayTimeFormat.format(seconds)}',
            waitDuration: const Duration(milliseconds: 500),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTapDay == null ? null : () => onTapDay!(date),
              child: Semantics(
                button: onTapDay != null,
                label:
                    '${date.month} 月 ${date.day} 日，'
                    '${PlayTimeFormat.format(seconds)}',
                child: content,
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 18,
                  child: Column(
                    children: [
                      for (var row = 0; row < 7; row++)
                        SizedBox(
                          height: cell + 3,
                          child: row.isEven
                              ? Text(
                                  const ['一', '', '三', '', '五', '', '日'][row],
                                  style: TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 8.5,
                                  ),
                                )
                              : null,
                        ),
                    ],
                  ),
                ),
                for (var column = 0; column < weeks; column++)
                  Padding(
                    padding: const EdgeInsets.only(right: 3),
                    child: Column(
                      children: [
                        for (var row = 0; row < 7; row++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: cellFor(column, row),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  '少',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 9),
                ),
                for (final alpha in const [0.28, 0.5, 0.72, 1.0])
                  Container(
                    width: 9,
                    height: 9,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.accent.withValues(alpha: alpha),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                Text(
                  '多',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 9),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  /// 四档强度：几分钟的会话也能在热力图上留下痕迹。
  double _heatAlpha(int seconds, int maxSeconds) {
    if (maxSeconds <= 0) return 0.3;
    final ratio = seconds / maxSeconds;
    if (ratio > 0.66) return 1;
    if (ratio > 0.33) return 0.72;
    if (ratio > 0.12) return 0.5;
    return 0.28;
  }
}
