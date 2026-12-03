import 'package:flutter/material.dart';

import '../models/play_stats.dart';
import '../services/playtime_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/career_charts.dart';

/// 游戏生涯：汇总累计游玩时长、启动次数，并按最近游玩列出每款游戏的统计。
class CareerScreen extends StatefulWidget {
  const CareerScreen({super.key});

  @override
  State<CareerScreen> createState() => _CareerScreenState();
}

class _CareerScreenState extends State<CareerScreen> {
  PlayStatsSummary? _summary;
  List<PlayStatsEntry> _recent = <PlayStatsEntry>[];
  Map<String, int> _platformTotals = const <String, int>{};

  /// 日期（yyyy-MM-dd）-> 游戏键 -> 毫秒；本机逐日游玩明细。
  Map<String, Map<String, int>> _daily = const <String, Map<String, int>>{};
  bool _loading = true;

  /// 柱状图当前展示的天数：7 / 30。
  int _rangeDays = 7;

  /// 并排两张图表卡的目标高度。
  ///
  /// 平台数量会影响图例行数，两张卡的自然高度天然不等；这里量出较高的一张，
  /// 再用 [ConstrainedBox] 把较矮的一张垫到同样高度，同一行底部就对齐了。
  double _rowCardHeight = 0;

  /// 上次测量时的行宽：宽度变化（旋转、分屏）会让图表尺寸跟着变，需重新量。
  double _rowWidth = 0;

  final GlobalKey _platformCardKey = GlobalKey();
  final GlobalKey _calendarCardKey = GlobalKey();

  bool _rowHeightSyncScheduled = false;

  @override
  void initState() {
    super.initState();
    PlaytimeService.instance.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    PlaytimeService.instance.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final results = await Future.wait<dynamic>([
      PlaytimeService.instance.summary(),
      PlaytimeService.instance.recent(limit: 50),
      PlaytimeService.instance.platformTotals(),
      PlaytimeService.instance.dailyActivity(),
    ]);
    if (!mounted) return;
    setState(() {
      _summary = results[0] as PlayStatsSummary;
      _recent = results[1] as List<PlayStatsEntry>;
      _platformTotals = results[2] as Map<String, int>;
      _daily = results[3] as Map<String, Map<String, int>>;
      _loading = false;
      // 平台数量变化会改变图例行数：清掉旧高度，本次构建后重新测量。
      _rowCardHeight = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('游戏生涯')),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: _loading
              ? const Center(child: GlassLoader(message: '正在统计游玩数据…'))
              : _buildBody(),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final summary = _summary;
    if (summary == null || summary.totalLaunches == 0) {
      return Center(
        child: GlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.emoji_events_outlined,
                size: 46,
                color: AppTheme.textSecondary,
              ),
              SizedBox(height: 14),
              Text(
                '还没有游玩记录',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: 8),
              Text(
                '从游戏详情页启动游戏后，\n这里会自动统计累计时长、次数与最近游玩。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  height: 1.6,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _summaryGrid(summary),
        const SizedBox(height: 18),
        _activityCard(),
        const SizedBox(height: 14),
        _platformAndCalendarRow(),
        const SizedBox(height: 18),
        const SectionTitle('最近游玩', icon: Icons.history_rounded),
        const SizedBox(height: 10),
        for (final entry in _recent) _recentTile(entry),
      ],
    );
  }

  /// 逐日活动聚合为「当天 0 点 -> 秒」。
  Map<DateTime, int> _dailySeconds() {
    final result = <DateTime, int>{};
    _daily.forEach((key, games) {
      final parsed = DateTime.tryParse(key);
      if (parsed == null) return;
      final day = DateTime(parsed.year, parsed.month, parsed.day);
      final ms = games.values.fold<int>(0, (sum, value) => sum + value);
      result[day] = (result[day] ?? 0) + ms ~/ 1000;
    });
    return result;
  }

  Widget _activityCard() {
    return _chartCard(
      icon: Icons.bar_chart_rounded,
      title: '游玩活跃度',
      subtitle: '按天统计本机游玩时长，点击柱子查看当天玩过的游戏',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _rangeChip(7, '近 7 天'),
          const SizedBox(width: 6),
          _rangeChip(30, '近 30 天'),
        ],
      ),
      child: DailyPlayBars(
        secondsByDay: _dailySeconds(),
        days: _rangeDays,
        onTapDay: _showDayDetail,
      ),
    );
  }

  Widget _rangeChip(int days, String label) {
    final selected = _rangeDays == days;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: selected ? null : () => setState(() => _rangeDays = days),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.16)
              : AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? AppTheme.accent.withValues(alpha: 0.5)
                : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? AppTheme.accent : AppTheme.textSecondary,
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  List<PlatformSlice> _platformSlices() {
    final entries =
        _platformTotals.entries.where((entry) => entry.value > 0).toList()
          ..sort((a, b) => b.value.compareTo(a.value));
    // 平台很多时只保留前 5 个，其余合并为「其他」，避免图例无限拉长。
    final slices = <PlatformSlice>[];
    var otherSeconds = 0;
    for (var i = 0; i < entries.length; i++) {
      if (i < 5) {
        slices.add(
          PlatformSlice(
            label: entries[i].key,
            seconds: entries[i].value,
            color: PlatformDonut.colorAt(i),
          ),
        );
      } else {
        otherSeconds += entries[i].value;
      }
    }
    if (otherSeconds > 0) {
      slices.add(
        PlatformSlice(
          label: '其他',
          seconds: otherSeconds,
          color: PlatformDonut.colorAt(slices.length),
        ),
      );
    }
    return slices;
  }

  /// 平台分布与游玩日历并排一行：两者都只占半屏高，比上下堆叠省空间。
  ///
  /// 两张卡的内容高度不同（平台图例行数、日历列数都会变），这里先按可用宽度
  /// 量一次较高的一张，再把另一张垫到同一高度，保证底部对齐。
  Widget _platformAndCalendarRow() {
    return LayoutBuilder(
      builder: (context, constraints) {
        if ((constraints.maxWidth - _rowWidth).abs() > 0.5) {
          _rowWidth = constraints.maxWidth;
          // 布局宽度变了，旧的测量结果失效；本次构建先回到自然高度再重新量。
          _rowCardHeight = 0;
        }
        _scheduleRowHeightSync();
        final minHeight = _rowCardHeight;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 4,
              child: ConstrainedBox(
                key: _platformCardKey,
                constraints: BoxConstraints(minHeight: minHeight),
                child: _compactChartCard(
                  icon: Icons.donut_large_rounded,
                  title: '平台分布',
                  child: PlatformDonut(
                    slices: _platformSlices(),
                    compact: true,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 6,
              child: ConstrainedBox(
                key: _calendarCardKey,
                constraints: BoxConstraints(minHeight: minHeight),
                child: _compactChartCard(
                  icon: Icons.calendar_month_rounded,
                  title: '游玩日历',
                  child: ActivityHeatmap(
                    secondsByDay: _dailySeconds(),
                    onTapDay: _showDayDetail,
                    compact: true,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 量出两张卡片中较高的一张并同步到 [_rowCardHeight]。
  ///
  /// 用 [ConstrainedBox] 只抬升较矮的一张，所以较高的那张始终保持自然高度，
  /// 内容变多时会被重新量到，不会把内容裁掉。
  void _scheduleRowHeightSync() {
    if (_rowHeightSyncScheduled) return;
    _rowHeightSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rowHeightSyncScheduled = false;
      if (!mounted) return;
      double? tallest;
      for (final key in <GlobalKey>[_platformCardKey, _calendarCardKey]) {
        final height = key.currentContext?.size?.height;
        if (height == null || height <= 0) continue;
        if (tallest == null || height > tallest) tallest = height;
      }
      final target = tallest;
      if (target == null || (target - _rowCardHeight).abs() < 0.5) return;
      setState(() => _rowCardHeight = target);
    });
  }

  /// 并排用的紧凑图表卡：只有标题，不放说明文字，尽量少占高度。
  Widget _compactChartCard({
    required IconData icon,
    required String title,
    required Widget child,
  }) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: AppTheme.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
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
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }

  Widget _chartCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget child,
    Widget? trailing,
  }) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: AppTheme.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 10.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  static String _dateKey(DateTime day) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${day.year}-${two(day.month)}-${two(day.day)}';
  }

  /// 点击某一天：展开当天玩过的游戏与各自时长。
  Future<void> _showDayDetail(DateTime day) async {
    final games = _daily[_dateKey(day)] ?? const <String, int>{};
    if (games.isEmpty) {
      AppToast.show(context, '${day.month} 月 ${day.day} 日没有游玩记录');
      return;
    }
    final keys = games.keys.toList()
      ..sort((a, b) => (games[b] ?? 0).compareTo(games[a] ?? 0));
    final stats = await PlaytimeService.instance.statsForKeys(keys);
    if (!mounted) return;
    final totalMs = games.values.fold<int>(0, (sum, value) => sum + value);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(maxHeight: maxHeight),
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
              border: Border(
                top: BorderSide(color: AppTheme.border.withValues(alpha: 0.6)),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: AppTheme.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${day.month} 月 ${day.day} 日',
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      PlayTimeFormat.format(totalMs ~/ 1000),
                      style: TextStyle(
                        color: AppTheme.accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: keys.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      color: AppTheme.border.withValues(alpha: 0.4),
                    ),
                    itemBuilder: (context, index) {
                      final key = keys[index];
                      final ms = games[key] ?? 0;
                      final name = stats[key]?.gameName ?? _nameFromKey(key);
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        child: Row(
                          children: [
                            Container(
                              width: 30,
                              height: 30,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppTheme.accent.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Icon(
                                Icons.sports_esports_rounded,
                                size: 15,
                                color: AppTheme.accent,
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppTheme.textPrimary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              PlayTimeFormat.format(ms ~/ 1000),
                              style: TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _summaryGrid(PlayStatsSummary summary) {
    final items = <_SummaryItem>[
      _SummaryItem(
        icon: Icons.timer_outlined,
        value: PlayTimeFormat.compact(summary.totalSeconds),
        label: '累计游玩',
      ),
      _SummaryItem(
        icon: Icons.play_circle_outline_rounded,
        value: '${summary.totalLaunches}',
        label: '总启动次数',
      ),
      _SummaryItem(
        icon: Icons.videogame_asset_outlined,
        value: '${summary.playedGames}',
        label: '玩过的游戏',
      ),
      _SummaryItem(
        icon: Icons.library_books_outlined,
        value: '${summary.totalGames}',
        label: '收录游戏',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final cross = constraints.maxWidth >= 560 ? 4 : 2;
        return GridView.count(
          crossAxisCount: cross,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.7,
          children: [for (final item in items) _summaryCard(item)],
        );
      },
    );
  }

  Widget _summaryCard(_SummaryItem item) {
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      radius: 16,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(item.icon, size: 20, color: AppTheme.accent),
          const SizedBox(height: 8),
          Text(
            item.value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            item.label,
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _recentTile(PlayStatsEntry entry) {
    final stats = entry.stats;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () => _toggleCompleted(entry),
        child: GlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          radius: 14,
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.schedule_rounded,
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
                      _displayName(entry),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (stats.platform != null &&
                            stats.platform!.isNotEmpty)
                          stats.platform!,
                        PlayTimeFormat.lastPlayedLabel(stats.lastPlayedAt),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                    if (stats.completed) ...[
                      const SizedBox(height: 3),
                      Text(
                        stats.completedAt == null
                            ? '已通关'
                            : '已通关 · ${_dateLabel(stats.completedAt!)}',
                        style: TextStyle(
                          color: AppTheme.success,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    PlayTimeFormat.format(stats.playSeconds),
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '启动 ${stats.playCount} 次',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 长按切换通关状态，并同步到游玩统计（随账号备份一起上传）。
  Future<void> _toggleCompleted(PlayStatsEntry entry) async {
    final next = !entry.stats.completed;
    await PlaytimeService.instance.setCompleted(entry.gameKey, next);
    if (!mounted) return;
    AppToast.show(
      context,
      next ? '已标记为通关' : '已取消通关',
      icon: next ? Icons.emoji_events_rounded : Icons.remove_circle_outline,
      color: next ? AppTheme.success : null,
    );
  }

  String _dateLabel(String iso) {
    final date = DateTime.tryParse(iso);
    if (date == null) return iso;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)}';
  }

  /// 优先展示记录的游戏名；早期数据没有名字时退回统计键解析。
  String _displayName(PlayStatsEntry entry) {
    final name = entry.stats.gameName;
    if (name != null && name.isNotEmpty) return name;
    return _nameFromKey(entry.gameKey);
  }

  /// 从统计键解析可读名称：`id:xxx` 去掉前缀，`rom:平台/文件名` 取文件名。
  String _nameFromKey(String gameKey) {
    final raw = gameKey.contains(':')
        ? gameKey.substring(gameKey.indexOf(':') + 1)
        : gameKey;
    final slash = raw.lastIndexOf('/');
    return slash >= 0 ? raw.substring(slash + 1) : raw;
  }
}

class _SummaryItem {
  final IconData icon;
  final String value;
  final String label;

  const _SummaryItem({
    required this.icon,
    required this.value,
    required this.label,
  });
}
