import 'package:flutter/material.dart';

import '../models/play_stats.dart';
import '../services/playtime_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';

/// 游戏生涯：汇总累计游玩时长、启动次数，并按最近游玩列出每款游戏的统计。
class CareerScreen extends StatefulWidget {
  const CareerScreen({super.key});

  @override
  State<CareerScreen> createState() => _CareerScreenState();
}

class _CareerScreenState extends State<CareerScreen> {
  PlayStatsSummary? _summary;
  List<PlayStatsEntry> _recent = <PlayStatsEntry>[];
  bool _loading = true;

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
    ]);
    if (!mounted) return;
    setState(() {
      _summary = results[0] as PlayStatsSummary;
      _recent = results[1] as List<PlayStatsEntry>;
      _loading = false;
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
              Icon(Icons.emoji_events_outlined,
                  size: 46, color: AppTheme.textSecondary),
              SizedBox(height: 14),
              Text('还没有游玩记录',
                  style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600)),
              SizedBox(height: 8),
              Text(
                '从游戏详情页启动游戏后，\n这里会自动统计累计时长、次数与最近游玩。',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: AppTheme.textSecondary, fontSize: 12, height: 1.6),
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
        const SectionTitle('最近游玩', icon: Icons.history_rounded),
        const SizedBox(height: 10),
        for (final entry in _recent) _recentTile(entry),
      ],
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
          Text(item.label,
              style: TextStyle(
                  color: AppTheme.textSecondary, fontSize: 11)),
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
              child: Icon(Icons.schedule_rounded,
                  size: 18, color: AppTheme.accent),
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
                        color: AppTheme.textSecondary, fontSize: 11),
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
                          fontWeight: FontWeight.w600),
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
                      color: AppTheme.textSecondary, fontSize: 11),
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
    final gameKey = entry.gameKey;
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
