import 'package:flutter/material.dart';

import '../models/library.dart';
import '../services/storage_analysis_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';

/// 存储分析：按平台 / 游戏统计 ROM、媒体与存档占用，并支持清理应用缓存。
class StorageAnalysisScreen extends StatefulWidget {
  /// 当前已加载的平台数据，避免进入页面时再做一次全量扫描。
  final List<PlatformLibrary> libraries;

  const StorageAnalysisScreen({super.key, required this.libraries});

  @override
  State<StorageAnalysisScreen> createState() => _StorageAnalysisScreenState();
}

class _StorageAnalysisScreenState extends State<StorageAnalysisScreen> {
  StorageReport? _report;
  bool _loading = true;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _analyze();
  }

  Future<void> _analyze() async {
    // initState 里首次调用时 _loading 已为 true，避免在构建前触发 setState。
    if (!_loading && mounted) setState(() => _loading = true);
    final report = await StorageAnalysisService.analyze(widget.libraries);
    if (!mounted) return;
    setState(() {
      _report = report;
      _loading = false;
    });
  }

  Future<void> _clearCache(CacheEntry entry) async {
    if (_clearing) return;
    final confirmed = await _confirm(
      '清理${entry.label}',
      '将删除 ${formatBytes(entry.bytes)} 的缓存文件。\n'
          '${entry.id == 'index' ? '下次打开游戏库会重新扫描目录（可能稍慢）。' : '缩略图会在下次浏览时自动重新生成。'}',
    );
    if (confirmed != true) return;
    setState(() => _clearing = true);
    final freed = await StorageAnalysisService.clearCache(entry.id);
    if (!mounted) return;
    _toast('已释放 ${formatBytes(freed)}');
    await _analyze();
    if (mounted) setState(() => _clearing = false);
  }

  Future<void> _clearAll() async {
    if (_clearing) return;
    final report = _report;
    if (report == null || report.cacheBytes == 0) {
      _toast('暂无可清理的缓存');
      return;
    }
    final confirmed = await _confirm(
      '清理全部缓存',
      '将释放 ${formatBytes(report.cacheBytes)}。\n游戏存档与媒体文件不会被删除。',
    );
    if (confirmed != true) return;
    setState(() => _clearing = true);
    final freed = await StorageAnalysisService.clearAllCaches();
    if (!mounted) return;
    _toast('已释放 ${formatBytes(freed)}');
    await _analyze();
    if (mounted) setState(() => _clearing = false);
  }

  Future<bool?> _confirm(String title, String content) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
  }

  void _toast(String message) {
    if (!mounted) return;
    AppToast.show(context, message);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('存储分析')),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: _loading
              ? const Center(child: GlassLoader(message: '正在统计存储占用…'))
              : _buildBody(),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final report = _report;
    if (report == null || report.platforms.isEmpty) {
      return Center(
        child: GlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.pie_chart_outline_rounded,
                size: 46,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 14),
              Text(
                '还没有可统计的数据',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '绑定游戏库并识别到 ROM 后，\n这里会显示各平台与游戏的占用情况。',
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

    return RefreshIndicator(
      onRefresh: _analyze,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          _summary(report),
          const SizedBox(height: 18),
          const SectionTitle('缓存', icon: Icons.cleaning_services_outlined),
          const SizedBox(height: 10),
          _cacheSection(report),
          const SizedBox(height: 18),
          const SectionTitle('按平台', icon: Icons.devices_other_rounded),
          const SizedBox(height: 10),
          for (final platform in report.sortedPlatforms) ...[
            _platformTile(platform),
            const SizedBox(height: 8),
          ],
          if (report.games.isNotEmpty) ...[
            const SizedBox(height: 10),
            const SectionTitle('占用最大的游戏', icon: Icons.album_outlined),
            const SizedBox(height: 10),
            for (final game in report.games.take(50)) ...[
              _gameTile(game, report.libraryBytes),
              const SizedBox(height: 6),
            ],
          ],
        ],
      ),
    );
  }

  Widget _summary(StorageReport report) {
    final items = <_Metric>[
      _Metric(Icons.storage_rounded, formatBytes(report.totalBytes), '总占用'),
      _Metric(
        Icons.sports_esports_outlined,
        formatBytes(report.romBytes),
        'ROM',
      ),
      _Metric(Icons.image_outlined, formatBytes(report.mediaBytes), '媒体'),
      _Metric(Icons.save_outlined, formatBytes(report.saveBytes), '存档'),
      _Metric(
        Icons.cleaning_services_outlined,
        formatBytes(report.cacheBytes),
        '可清理缓存',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final cross = constraints.maxWidth >= 760
            ? 5
            : (constraints.maxWidth >= 520 ? 3 : 2);
        return GridView.count(
          crossAxisCount: cross,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.75,
          children: [for (final item in items) _metricCard(item)],
        );
      },
    );
  }

  Widget _metricCard(_Metric item) {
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
              fontSize: 18,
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

  Widget _cacheSection(StorageReport report) {
    final total = report.cacheBytes;
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      radius: 16,
      child: Column(
        children: [
          for (final entry in report.caches) ...[
            Row(
              children: [
                Icon(
                  Icons.folder_zip_outlined,
                  size: 18,
                  color: AppTheme.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        entry.label,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  formatBytes(entry.bytes),
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: _clearing || !entry.clearable || entry.bytes == 0
                      ? null
                      : () => _clearCache(entry),
                  child: const Text('清理'),
                ),
              ],
            ),
            if (entry != report.caches.last) const Divider(height: 14),
          ],
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _clearing || total == 0 ? null : _clearAll,
              icon: _clearing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_sweep_outlined, size: 18),
              label: Text(
                total == 0 ? '暂无可清理缓存' : '清理全部缓存（${formatBytes(total)}）',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _platformTile(PlatformStorage platform) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      radius: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  platform.platform,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                formatBytes(platform.totalBytes),
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _segmentedBar(platform),
          const SizedBox(height: 8),
          Text(
            '${platform.gameCount} 款游戏 · '
            'ROM ${formatBytes(platform.romBytes)} · '
            '媒体 ${formatBytes(platform.mediaBytes)} · '
            '存档 ${formatBytes(platform.saveBytes)}',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
          ),
          if (platform.otherBytes > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '其它 ${formatBytes(platform.otherBytes)}',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }

  /// 三色占比条：ROM / 媒体 / 存档（其余为其它文件）。
  Widget _segmentedBar(PlatformStorage platform) {
    final total = platform.totalBytes;
    if (total <= 0) {
      return Container(
        height: 6,
        decoration: BoxDecoration(
          color: AppTheme.border,
          borderRadius: BorderRadius.circular(3),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        height: 6,
        child: Row(
          children: [
            if (platform.romBytes > 0)
              Expanded(
                flex: platform.romBytes,
                child: ColoredBox(color: AppTheme.accent),
              ),
            if (platform.mediaBytes > 0)
              Expanded(
                flex: platform.mediaBytes,
                child: ColoredBox(
                  color: AppTheme.accent.withValues(alpha: 0.6),
                ),
              ),
            if (platform.saveBytes > 0)
              Expanded(
                flex: platform.saveBytes,
                child: ColoredBox(color: AppTheme.success),
              ),
            if (platform.otherBytes > 0)
              Expanded(
                flex: platform.otherBytes,
                child: ColoredBox(color: AppTheme.border),
              ),
          ],
        ),
      ),
    );
  }

  Widget _gameTile(GameStorage game, int libraryBytes) {
    final ratio = libraryBytes <= 0 ? 0.0 : game.totalBytes / libraryBytes;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      radius: 14,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  game.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${game.platform} · ROM ${formatBytes(game.romBytes)}'
                  '${game.mediaBytes > 0 ? ' · 媒体 ${formatBytes(game.mediaBytes)}' : ''}'
                  '${game.saveBytes > 0 ? ' · 存档 ${formatBytes(game.saveBytes)}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
                const SizedBox(height: 4),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: ratio.clamp(0.0, 1.0),
                    minHeight: 3,
                    backgroundColor: AppTheme.border,
                    color: AppTheme.accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            formatBytes(game.totalBytes),
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _Metric {
  final IconData icon;
  final String value;
  final String label;

  const _Metric(this.icon, this.value, this.label);
}
