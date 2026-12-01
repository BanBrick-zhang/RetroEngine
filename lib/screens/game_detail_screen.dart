import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/emulator.dart';
import '../models/library.dart';
import '../models/play_stats.dart';
import '../models/resource_fields.dart';
import '../services/background_scrape_service.dart';
import '../services/cloud_save_service.dart';
import '../services/emulator_save_service.dart';
import '../services/emulator_service.dart';
import '../services/favorites_service.dart';
import '../services/playtime_service.dart';
import '../services/preferences_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/decoded_file_image.dart';
import '../widgets/emulator_picker.dart';
import '../widgets/game_edit_dialog.dart';
import '../widgets/video_preview.dart';

/// 游戏详情页：只负责展示，所有修改都通过右上角「编辑」弹窗完成。
///
/// 采用轮播视图：左侧展示封面、开发商、发行日期与简介，
/// 右侧依次轮播全家福、视频、Logo、卡带盒、卡带、同人图与 3D 封面；
/// 有同人图时整页以虚化同人图作为铺底。
class GameDetailScreen extends StatefulWidget {
  final PlatformLibrary platform;
  final GameEntry game;

  /// 添加 ROM 后立即弹出编辑弹窗（用于新增条目后的搜刮/补全）。
  final bool editOnOpen;

  const GameDetailScreen({
    super.key,
    required this.platform,
    required this.game,
    this.editOnOpen = false,
  });

  @override
  State<GameDetailScreen> createState() => _GameDetailScreenState();
}

class _GameDetailScreenState extends State<GameDetailScreen>
    with WidgetsBindingObserver {
  late GameEntry _game = widget.game;

  /// 详情页需要展示的字段（来自设置页「游戏详情页设置」）。
  Set<String> _detailFields = <String>{...ResourceFields.defaults};

  /// 库中数据是否发生变化，退出时回传给游戏库以触发刷新。
  bool _changed = false;
  bool _deleted = false;

  /// 当前平台的默认模拟器（未配置时为 null）。
  EmulatorConfig? _emulator;
  bool _launching = false;

  /// 已发起启动，等待从模拟器返回时给出提示。
  bool _awaitingReturn = false;

  /// 当前游戏的游玩统计。
  PlayStats _stats = const PlayStats();

  /// 本次启动是否由本页开启了游玩会话（用于返回时结算）。
  bool _sessionStartedHere = false;

  /// 与当前游戏相关的本地存档最新修改时间（取所有同步目录中的最大值）。
  DateTime? _localSaveTime;

  /// 最近一次云同步时间（取所有同步目录的 lastSyncMs 最大值）。
  int? _cloudSyncMs;

  /// 是否正在执行云存档同步。
  bool _syncing = false;

  /// 已解析的媒体资源（封面 / 同人图 / 视频）绝对路径与轮播项列表。
  ///
  /// 每条资源都要 `File.existsSync()` 校验一次；放在数据变化时集中解析，
  /// build 只读缓存，避免每次重建都做同步磁盘查询。
  String? _coverPath;
  String? _fanartPath;
  String? _videoPath;
  List<_MediaItem> _mediaItems = const <_MediaItem>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resolveMedia();
    _loadSettings();
    _loadEmulator();
    _loadStats();
    _loadSaveInfo();
    PlaytimeService.instance.addListener(_onStatsChanged);
    BackgroundScrapeService.instance.addListener(_onBackgroundScrape);
    if (widget.editOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openEditor());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PlaytimeService.instance.removeListener(_onStatsChanged);
    BackgroundScrapeService.instance.removeListener(_onBackgroundScrape);
    super.dispose();
  }

  void _onStatsChanged() {
    if (mounted) _loadStats();
  }

  Future<void> _loadStats() async {
    final key = PlaytimeService.gameKeyOf(widget.platform, _game);
    final stats = await PlaytimeService.instance.statsFor(key);
    if (!mounted) return;
    setState(() => _stats = stats);
  }

  Future<void> _loadSaveInfo() async {
    final folders = (await PreferencesService.cloudSaveFolders)
        .where((f) => f.enabled)
        .toList();
    if (folders.isEmpty) return;
    DateTime? latestLocal;
    int? latestSync;
    for (final folder in folders) {
      final modified = await EmulatorSaveService.latestModified(folder);
      if (modified != null &&
          (latestLocal == null || modified.isAfter(latestLocal))) {
        latestLocal = modified;
      }
      final sync = folder.lastSyncMs;
      if (sync != null && (latestSync == null || sync > latestSync)) {
        latestSync = sync;
      }
    }
    if (!mounted) return;
    setState(() {
      _localSaveTime = latestLocal;
      _cloudSyncMs = latestSync;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 回到前台时按稳定标识重新解析当前条目，避免继续展示旧对象。
    _refreshGameFromLibrary();
    // 无论是否由本页拉起模拟器，回到前台都重新读取存档时间：
    // 用户可能刚在模拟器（或文件管理器）里存过档，之前只在
    // _awaitingReturn 分支里刷新，其它路径返回时仍显示旧时间。
    _loadSaveInfo();
    // 从模拟器回到应用时详情页仍在栈顶：结算本次会话并提示已经返回。
    if (!_awaitingReturn) return;
    _awaitingReturn = false;
    if (_sessionStartedHere) {
      _sessionStartedHere = false;
      PlaytimeService.instance.endSession();
    }
    if (mounted) {
      AppToast.show(context, '已返回游戏详情',
          icon: Icons.arrow_back_rounded);
    }
  }

  /// 按稳定标识（优先 UUID，其次 ROM 相对路径）从游戏库重新解析当前条目。
  ///
  /// 游戏库的静默刷新只就地更新平台对象，所以这里需要主动比对一次；
  /// 找不到对应条目时保留当前数据，避免误判为已删除。
  void _refreshGameFromLibrary() {
    if (!mounted) return;
    final games = widget.platform.games;
    final id = _game.id;
    var index = -1;
    if (id != null && id.isNotEmpty) {
      index = games.indexWhere((g) => g.id == id);
    }
    if (index < 0) index = games.indexWhere((g) => g.file == _game.file);
    if (index < 0) return;
    final latest = games[index];
    final changed = latest.name != _game.name ||
        latest.file != _game.file ||
        latest.cover != _game.cover;
    setState(() {
      _game = latest;
      _resolveMedia();
      if (changed) _changed = true;
    });
  }

  Future<void> _loadEmulator() async {
    final config = await EmulatorService.instance.configFor(
      widget.platform.platform,
    );
    if (!mounted) return;
    setState(() => _emulator = config);
  }

  Future<void> _loadSettings() async {
    final fields = await PreferencesService.detailFields;
    if (!mounted) return;
    setState(() => _detailFields = fields);
  }

  /// 后台搜刮会直接改写 platform.games，这里同步最新的条目内容。
  void _syncFromLibrary() {
    final games = widget.platform.games;
    var index = -1;
    final id = _game.id;
    // 改名会同时改变 ROM 文件名，因此优先用稳定的 UUID 定位。
    if (id != null && id.isNotEmpty) {
      index = games.indexWhere((g) => g.id == id);
    }
    if (index < 0) index = games.indexWhere((g) => g.file == _game.file);
    if (index < 0) {
      _deleted = true;
      return;
    }
    _game = games[index];
    // 条目内容（含媒体相对路径）可能已变化，重新校验并刷新媒体缓存。
    // 只在保存 / 搜刮回调时执行，与构建频率无关。
    _resolveMedia();
  }

  /// 解析当前游戏的媒体资源，供 build 直接读取。
  ///
  /// 路径拼装与存在性校验都涉及磁盘 IO，只在初始化 / 编辑保存 / 后台搜刮
  /// 同步等数据变化时执行一次，避免构建期反复 `File.existsSync()`。
  void _resolveMedia() {
    final dir = widget.platform.directory;
    String? existing(String? relative) {
      if (relative == null || relative.isEmpty) return null;
      final path = p.join(dir, relative);
      return File(path).existsSync() ? path : null;
    }

    _coverPath = existing(_game.cover);
    _fanartPath = existing(_game.fanart);
    _videoPath = existing(_game.video);

    final items = <_MediaItem>[];
    // 全家福固定第一个展示，视频固定第二个。
    final mixrbv = existing(_game.mixrbv);
    if (mixrbv != null) {
      items.add(_MediaItem(
          label: ResourceFields.labelOf('mixrbv'), path: mixrbv));
    }
    final video = _videoPath;
    if (video != null) {
      items.add(_MediaItem(label: '游戏视频', path: video, isVideo: true));
    }
    const order = <String>[
      'wheel',
      'box-texture',
      'support-2D',
      'fanart',
      'box-3D',
    ];
    for (final tag in order) {
      final path = existing(_resourcePathOf(tag));
      if (path == null) continue;
      items.add(_MediaItem(label: ResourceFields.labelOf(tag), path: path));
    }
    _mediaItems = items;
  }

  void _onBackgroundScrape() {
    if (!mounted) return;
    final previous = _game;
    setState(() {
      _syncFromLibrary();
      if (_game.name != previous.name ||
          _game.file != previous.file ||
          _game.cover != previous.cover) {
        _changed = true;
      }
    });
  }

  /// 启动游戏：未配置模拟器时先弹出选择框，配置完成后再启动。
  Future<void> _launchGame() async {
    if (_launching || _deleted) return;
    setState(() => _launching = true);
    try {
      while (true) {
        try {
          final outcome = await EmulatorService.instance.launchGame(
            platform: widget.platform,
            game: _game,
          );
          if (!mounted) return;
          final config = outcome.config;
          setState(() => _emulator = config);
          _awaitingReturn = true;
          // 成功拉起模拟器后开始计时；仅打开主界面（未加载 ROM）也计入，
          // 因为用户确实进入了该游戏对应的模拟器。
          await PlaytimeService.instance
              .startSession(widget.platform, _game);
          _sessionStartedHere = true;
          if (!mounted) return;
          final appOnly = config.mode == LaunchMode.app;
          AppToast.show(
            context,
            appOnly
                ? '已打开 ${config.label}'
                : outcome.direct
                    ? '正在通过 ${config.label} 启动…'
                    : '${config.label} 无法直接加载 ROM，已打开主界面',
            icon: outcome.direct && !appOnly
                ? Icons.play_arrow_rounded
                : Icons.info_outline_rounded,
          );
          return;
        } on EmulatorNotConfiguredException {
          final result = await showEmulatorPicker(
            context,
            platformName: widget.platform.platform,
            initial: _emulator,
          );
          if (result == null || result.config == null) return;
          await EmulatorService.instance.saveConfig(
            widget.platform.platform,
            result.config,
          );
          if (!mounted) return;
          setState(() => _emulator = result.config);
          // 让用户看到已保存的配置，再重试启动。
        }
      }
    } on EmulatorException catch (e) {
      if (mounted) {
        AppToast.show(context, e.message, icon: Icons.error_outline);
      }
    } finally {
      if (mounted) setState(() => _launching = false);
    }
  }

  /// 切换通关标记；通关记录会随账号备份同步到云端。
  Future<void> _toggleCompleted() async {
    final key = PlaytimeService.gameKeyOf(widget.platform, _game);
    final completed = await PlaytimeService.instance.setCompleted(
      key,
      !_stats.completed,
    );
    if (!mounted) return;
    setState(() => _stats = completed);
    AppToast.show(
      context,
      completed.completed ? '已标记为通关' : '已取消通关',
      icon: completed.completed
          ? Icons.emoji_events_rounded
          : Icons.remove_circle_outline,
      color: completed.completed ? AppTheme.success : null,
    );
  }

  /// 详情页的云图标：只同步属于当前游戏的存档文件。
  ///
  /// 之前直接调用 syncAll()，在「保留本地 / 保留云端」这类策略下会按时间
  /// 较新的那端覆盖另一端，可能连带改掉其他游戏的存档。匹配不到本游戏的
  /// 文件时不做任何写入，改为弹窗让用户显式确认是否要同步全部。
  Future<void> _syncSaves() async {
    setState(() => _syncing = true);
    try {
      final r = await CloudSaveService.instance.syncGame(gameName: _game.name);
      if (!mounted) return;
      AppToast.show(context, r.message);
      await _loadSaveInfo();
      if (r.matched == 0 && r.failed == 0) {
        setState(() => _syncing = false);
        await _offerSyncAll();
        return;
      }
    } catch (e) {
      if (mounted) AppToast.show(context, '同步失败：$e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  /// 兜底：本游戏匹配不到存档时，显式确认后再同步全部目录。
  ///
  /// 全量同步会处理所有已启用目录，包括其他游戏的存档，因此必须让用户
  /// 自己确认，而不是在详情页默默执行。
  Future<void> _offerSyncAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('同步全部存档？'),
        content: const Text(
          '没有找到与当前游戏匹配的存档文件（有些模拟器以标题 ID 命名存档）。\n\n'
          '「同步全部」会处理所有已启用的存档目录，包括其他游戏的文件；'
          '若冲突策略是按时间较新的一端覆盖，可能影响其他游戏的本地或云端存档。',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('同步全部'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _syncing = true);
    try {
      final r = await CloudSaveService.instance.syncAll();
      if (!mounted) return;
      AppToast.show(context, r.message);
      await _loadSaveInfo();
    } catch (e) {
      if (mounted) AppToast.show(context, '同步失败：$e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  /// AppBar 主操作：启动游戏。文字 + 图标，视觉权重明显高于其它入口。
  Widget _launchAction() {
    return Padding(
      padding: const EdgeInsets.only(left: 4, right: 2),
      child: FilledButton.icon(
        onPressed: _launching || _deleted ? null : _launchGame,
        icon: _launching
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.play_arrow_rounded, size: 18),
        label: const Text('启动'),
        style: FilledButton.styleFrom(
          backgroundColor: AppTheme.accent,
          foregroundColor: AppTheme.onAccent,
          disabledBackgroundColor: AppTheme.subtleFill,
          disabledForegroundColor: AppTheme.textSecondary,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: const Size(0, 36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
    );
  }

  /// 溢出菜单：原 AppBar 上其余四个图标全部收进这里。
  Widget _moreActionMenu() {
    final key = FavoritesService.gameKeyOf(widget.platform, _game);
    return PopupMenuButton<_DetailAction>(
      tooltip: '更多操作',
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: _handleDetailAction,
      itemBuilder: (context) {
        final favorite = FavoritesService.instance.isFavorite(key);
        return <PopupMenuEntry<_DetailAction>>[
          PopupMenuItem<_DetailAction>(
            value: _DetailAction.favorite,
            child: _menuRow(
              favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              favorite ? '取消收藏' : '收藏',
              favorite ? AppTheme.danger : null,
            ),
          ),
          PopupMenuItem<_DetailAction>(
            value: _DetailAction.completed,
            child: _menuRow(
              _stats.completed ? Icons.emoji_events : Icons.emoji_events_outlined,
              _stats.completed ? '取消通关标记' : '标记为已通关',
              _stats.completed ? AppTheme.success : null,
            ),
          ),
          PopupMenuItem<_DetailAction>(
            value: _DetailAction.sync,
            enabled: !_syncing,
            child: _menuRow(
              Icons.cloud_sync_outlined,
              _syncing ? '正在同步存档…' : '同步本游戏存档',
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<_DetailAction>(
            value: _DetailAction.edit,
            child: _menuRow(Icons.edit_outlined, '编辑游戏'),
          ),
        ];
      },
    );
  }

  Widget _menuRow(IconData icon, String label, [Color? color]) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color ?? AppTheme.accent),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }

  Future<void> _handleDetailAction(_DetailAction action) async {
    switch (action) {
      case _DetailAction.favorite:
        final key = FavoritesService.gameKeyOf(widget.platform, _game);
        final added = await FavoritesService.instance.toggle(key);
        if (!mounted) return;
        AppToast.show(
          context,
          added ? '已收藏' : '已取消收藏',
          icon: added ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          color: added ? AppTheme.danger : null,
        );
        break;
      case _DetailAction.completed:
        await _toggleCompleted();
        break;
      case _DetailAction.sync:
        await _syncSaves();
        break;
      case _DetailAction.edit:
        await _openEditor();
        break;
    }
  }

  /// 信息栏中的启动按钮，下方附带当前默认模拟器名称。
  Widget _launchButton() {
    final emulator = _emulator;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: _launching ? null : _launchGame,
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.accent,
            foregroundColor: AppTheme.onAccent,
            padding: const EdgeInsets.symmetric(vertical: 11),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          icon: _launching
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.play_arrow_rounded, size: 19),
          label: Text(_launching ? '正在启动…' : '启动游戏',
              style: const TextStyle(fontSize: 13.5)),
        ),
        const SizedBox(height: 5),
        Text(
          emulator == null
              ? '尚未设置默认模拟器，启动时会提示选择'
              : '默认模拟器：${emulator.label}${emulator.core == null ? '' : ' · ${emulator.core}'}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  /// 游玩统计卡片：累计时长、启动次数、最近游玩。
  Widget _playStatsCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: _statsColumn(),
    );
  }

  Widget _statsColumn() {
    final hasRecord = _stats.playCount > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _statsTopRow(),
        const SizedBox(height: 8),
        _statCell(
          Icons.history_rounded,
          hasRecord
              ? PlayTimeFormat.lastPlayedLabel(_stats.lastPlayedAt)
              : '尚未游玩',
          '最近游玩',
        ),
        const SizedBox(height: 8),
        _saveInfoRows(),
      ],
    );
  }

  Widget _statCell(IconData icon, String value, String label) {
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
                maxLines: 2,
                softWrap: true,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 12.5,
                  height: 1.15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(label,
                  style: TextStyle(
                      color: AppTheme.textSecondary, fontSize: 11)),
            ],
          ),
        ),
      ],
    );
  }


  Widget _statsTopRow() => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: _statCell(Icons.schedule_rounded,
                PlayTimeFormat.format(_stats.playSeconds), '累计时长'),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 1,
            child: _statCell(Icons.play_circle_outline_rounded,
                '${_stats.playCount} 次', '启动次数'),
          ),
        ],
      );

  Widget _saveRowsContent(String cloudLabel, String localLabel) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(height: 14, color: AppTheme.border),
        _saveRow(Icons.cloud_outlined, '云存档', cloudLabel),
        const SizedBox(height: 6),
        _saveRow(Icons.save_outlined, '本地存档', localLabel),
      ],
    );
  }

  Widget _saveInfoRows() {
    final cloudLabel = _cloudSyncMs == null
        ? '尚未同步'
        : _formatDateTime(
            DateTime.fromMillisecondsSinceEpoch(_cloudSyncMs!));
    final localLabel = _localSaveTime == null
        ? '暂无本地存档'
        : _formatDateTime(_localSaveTime!);
    return _saveRowsContent(cloudLabel, localLabel);
  }

  String _formatDateTime(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  Widget _saveRow(IconData i, String l, String v) => Row(children: [
        Icon(i, size: 14, color: AppTheme.accent),
        const SizedBox(width: 6),
        Text(l, style: TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
        const Spacer(),
        Flexible(child: Text(v, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 11, fontWeight: FontWeight.w600))),
      ]);

  Future<void> _openEditor() async {
    if (_deleted) return;
    final outcome = await GameEditDialog.show(
      context,
      platform: widget.platform,
      game: _game,
    );
    if (!mounted) return;
    if (outcome == GameEditOutcome.deleted) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _syncFromLibrary();
      if (outcome == GameEditOutcome.saved) _changed = true;
    });
  }

  /// 整页虚化铺底：有同人图时放大、重度高斯模糊并压暗，保证前景可读；
  /// 没有同人图时返回 null，由页面回退到默认背景。
  Widget? _fanartBackdrop() {
    final path = _fanartPath;
    if (path == null) return null;
    final screen = MediaQuery.sizeOf(context);
    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Transform.scale(
            scale: 1.2,
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
              // 高斯模糊会抹掉细节，按半分辨率解码即可，省下大量内存。
              child: DecodedFileImage(
                path,
                displayWidth: screen.width / 2,
                displayHeight: screen.height / 2,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) =>
                    ColoredBox(color: AppTheme.background),
              ),
            ),
          ),
          // 压暗 + 浅色蒙版，统一前景卡片的可读性。
          DecoratedBox(
            decoration: BoxDecoration(
              color: AppTheme.background.withValues(alpha: 0.78),
            ),
          ),
        ],
      ),
    );
  }

  String? _resourcePathOf(String tag) {
    switch (tag) {
      case 'wheel':
        return _game.wheel;
      case 'box-texture':
        return _game.boxTexture;
      case 'box-3D':
        return _game.box3D;
      case 'support-2D':
        return _game.support2D;
      case 'fanart':
        return _game.fanart;
      case 'mixrbv':
        return _game.mixrbv;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    // 用可用高度判断工具栏是否收窄（分屏、手机横屏都适用），
    // 不再单独依赖 orientation。
    final compactToolbar = MediaQuery.sizeOf(context).height < 480;
    // 铺底只在这里构造一次，避免重复创建整页模糊层。
    final backdrop = _fanartBackdrop();
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: compactToolbar ? 48 : kToolbarHeight,
          leading: IconButton(
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).pop(_changed),
          ),
          title: Text(
            _game.name.isEmpty ? _game.file : _game.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          // 360dp 竖屏放不下 5 个图标：只保留「启动」主按钮，
          // 收藏 / 通关 / 同步 / 编辑收进右侧溢出菜单。
          actions: [
            _launchAction(),
            _moreActionMenu(),
            const SizedBox(width: 4),
          ],
        ),
        body: Stack(
          children: [
            // 有同人图时整页虚化铺底；无图时沿用默认背景。
            if (backdrop != null) backdrop,
            Positioned.fill(child: _carouselBody()),
          ],
        ),
      ),
    );
  }

  /// 名称下方小字：开发商 · 发售日期（按详情页设置过滤）。
  String _metaLine() {
    final parts = <String>[];
    final dev = _game.developer;
    final date = _game.releaseDate;
    if (_detailFields.contains(ResourceFields.developer) &&
        dev != null &&
        dev.isNotEmpty) {
      parts.add(dev);
    }
    if (_detailFields.contains(ResourceFields.releaseDate) &&
        date != null &&
        date.isNotEmpty) {
      parts.add(date);
    }
    return parts.join(' · ');
  }

  Widget _placeholderBox() => Container(
        color: AppTheme.subtleFill,
        child: Center(
          child: Icon(Icons.image_outlined,
              size: 24, color: AppTheme.textSecondary),
        ),
      );

  // ---------------------------------------------------------------------------
  // 轮播视图
  // ---------------------------------------------------------------------------

  /// 响应式主视图：按**可用宽度**选择布局，而不是只看 orientation。
  ///
  /// * `< 600`：手机竖屏 —— 封面 + 「信息 / 媒体」两个 Tab。
  ///   原先固定 240 高的信息区在大字号下会把媒体区挤到只剩一条缝，
  ///   改成 Tab 后两块内容各自占满，互不挤压。
  /// * `600 ~ 900`：平板竖屏 / 手机横屏 —— 左右分栏，信息栏独立滚动。
  /// * `>= 900`：平板横屏、电视等大屏 —— 分栏加宽。
  Widget _carouselBody() {
    final items = _mediaItems;
    final size = MediaQuery.sizeOf(context);
    if (size.width < 600) return _compactBody(items, size);

    final infoWidth =
        (size.width * (size.width >= 900 ? 0.3 : 0.36)).clamp(260.0, 380.0);
    final coverHeight = ((size.height - 110) * 0.42).clamp(96.0, 220.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
      child: Column(
        children: [
          _progressBar(),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: infoWidth,
                  child: _carouselInfoPanel(coverHeight: coverHeight),
                ),
                const SizedBox(width: 16),
                Expanded(child: _MediaCarousel(items: items)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 窄屏：封面信息卡 + Tab（信息 / 媒体）。
  Widget _compactBody(List<_MediaItem> items, Size size) {
    final coverHeight = (size.height * 0.2).clamp(96.0, 190.0);
    return DefaultTabController(
      length: 2,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          children: [
            _progressBar(),
            // 封面区高度封顶并可滚动：字号放大后不会把下面的 Tab 顶掉。
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: size.height * 0.42),
              child: SingleChildScrollView(
                child: GlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _coverSection(coverHeight: coverHeight),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: GlassCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    TabBar(
                      labelColor: AppTheme.accent,
                      unselectedLabelColor: AppTheme.textSecondary,
                      indicatorColor: AppTheme.accent,
                      indicatorSize: TabBarIndicatorSize.label,
                      dividerColor: AppTheme.border,
                      labelStyle: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600),
                      unselectedLabelStyle: const TextStyle(fontSize: 13),
                      tabs: [
                        const Tab(text: '信息'),
                        Tab(text: '媒体（${items.length}）'),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          _infoTab(),
                          Padding(
                            padding: const EdgeInsets.all(10),
                            child: _MediaCarousel(items: items),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _carouselInfoPanel({required double coverHeight}) {
    final description = (_game.description ?? '').trim();
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._coverSection(coverHeight: coverHeight),
            ..._detailSection(description),
          ],
        ),
      ),
    );
  }

  /// 封面 / 名称 / 元信息 / 启动按钮：分栏与窄屏共用。
  List<Widget> _coverSection({required double coverHeight}) {
    final cover = _coverPath;
    return [
      if (_detailFields.contains(ResourceFields.cover)) ...[
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: coverHeight,
            width: double.infinity,
            child: cover != null
                ? LayoutBuilder(
                    builder: (context, constraints) => DecodedFileImage(
                      cover,
                      displayWidth: constraints.maxWidth,
                      displayHeight: coverHeight,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => _placeholderBox(),
                    ),
                  )
                : _placeholderBox(),
          ),
        ),
        const SizedBox(height: 12),
      ],
      SizedBox(
        width: double.infinity,
        child: Text(
          _game.name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              height: 1.25),
        ),
      ),
      if (_metaLine().isNotEmpty) ...[
        const SizedBox(height: 3),
        SizedBox(
          width: double.infinity,
          child: Text(
            _metaLine(),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: AppTheme.textSecondary, fontSize: 12, height: 1.2),
          ),
        ),
      ],
      const SizedBox(height: 10),
      _launchButton(),
    ];
  }

  /// 游玩统计 / 简介 / 文件信息。
  List<Widget> _detailSection(String description) {
    return [
      const SizedBox(height: 10),
      _playStatsCard(),
      if (_detailFields.contains(ResourceFields.description) &&
          description.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('游戏简介',
            style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        SelectableText(
          description,
          style: TextStyle(
              color: AppTheme.textSecondary, fontSize: 13, height: 1.7),
        ),
      ],
      const SizedBox(height: 12),
      Text(
        '${widget.platform.platform} · ${_game.file}',
        style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
      ),
    ];
  }

  Widget _infoTab() {
    final description = (_game.description ?? '').trim();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _detailSection(description),
      ),
    );
  }

  // 轮播内容的顺序见 [_resolveMedia]：全家福 → 视频 → Logo → 卡带盒 →
  // 卡带 → 同人图 → 3D 封面。轮播用于浏览库中已有的全部媒体，
  // 不按「详情页设置」过滤；左侧信息栏仍按设置勾选展示。

  // ---------------------------------------------------------------------------
  // 后台搜刮进度
  // ---------------------------------------------------------------------------

  Widget _progressBar() {
    final service = BackgroundScrapeService.instance;
    if (!service.isRunning) return const SizedBox.shrink();
    final key = '${widget.platform.directory}/${_game.file}';
    final snapshot = service.status;
    final state = snapshot.statuses[key];
    if (state == null) return const SizedBox.shrink();
    final progress = snapshot.progresses[key] ?? 0;
    final failed = state.startsWith('失败');
    final done = state == '已完成';
    if (done) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(failed ? Icons.error_outline : Icons.download,
                    size: 15,
                    color: failed ? AppTheme.danger : AppTheme.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: failed ? AppTheme.danger : AppTheme.textPrimary,
                        fontSize: 12),
                  ),
                ),
              ],
            ),
            if (!failed) ...[
              const SizedBox(height: 7),
              LinearProgressIndicator(
                value: progress > 0 ? progress : null,
                minHeight: 3,
                backgroundColor: AppTheme.border,
                valueColor:
                    AlwaysStoppedAnimation<Color>(AppTheme.accent),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 轮播中的一项媒体资源。
class _MediaItem {
  final String label;
  final String path;
  final bool isVideo;

  const _MediaItem({
    required this.label,
    required this.path,
    this.isVideo = false,
  });
}

/// 媒体轮播：一次展示一项，带左右箭头与页码指示。
class _MediaCarousel extends StatefulWidget {
  final List<_MediaItem> items;

  const _MediaCarousel({required this.items});

  @override
  State<_MediaCarousel> createState() => _MediaCarouselState();
}

class _MediaCarouselState extends State<_MediaCarousel> {
  final PageController _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _MediaCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.items, widget.items)) return;

    // 条目被删除后重新解析列表：优先停留在原来那一项（按路径匹配），
    // 否则把页码夹回合法范围，避免停在已被删除的项上。
    final oldPath =
        _index < oldWidget.items.length ? oldWidget.items[_index].path : null;
    var next =
        oldPath == null ? -1 : widget.items.indexWhere((it) => it.path == oldPath);
    if (next < 0) next = _index;
    final maxIndex = widget.items.isEmpty ? 0 : widget.items.length - 1;
    if (next > maxIndex) next = maxIndex;
    _index = next;

    // PageController 的页位置不会随条目数自动收缩：条目减少而页仍停在
    // 越界位置时，PageView 会显示空白。下一帧（列表重建后）跳回合法页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      if (_controller.page?.round() == _index) return;
      _controller.jumpToPage(_index);
    });
  }

  void _jump(int delta) {
    if (widget.items.length <= 1) return;
    final next = (_index + delta) % widget.items.length;
    final target = next < 0 ? next + widget.items.length : next;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return GlassCard(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.photo_library_outlined,
                  size: 42, color: AppTheme.textSecondary),
              const SizedBox(height: 12),
              Text('暂无媒体资源',
                  style:
                      TextStyle(color: AppTheme.textPrimary, fontSize: 14)),
              const SizedBox(height: 6),
              Text(
                '点击右上角编辑按钮可搜刮 Logo、卡带盒、卡带、全家福等资源。',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: AppTheme.textSecondary, fontSize: 12, height: 1.45),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              PageView.builder(
                controller: _controller,
                itemCount: widget.items.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: _MediaPage(
                    item: widget.items[i],
                    index: i,
                    total: widget.items.length,
                  ),
                ),
              ),
              if (widget.items.length > 1) ...[
                Positioned(
                  left: 8,
                  top: 0,
                  bottom: 0,
                  child: Center(child: _arrow(Icons.chevron_left, -1)),
                ),
                Positioned(
                  right: 8,
                  top: 0,
                  bottom: 0,
                  child: Center(child: _arrow(Icons.chevron_right, 1)),
                ),
              ],
            ],
          ),
        ),
        if (widget.items.length > 1) ...[
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < widget.items.length; i++)
                GestureDetector(
                  onTap: () => _controller.animateToPage(
                    i,
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOut,
                  ),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: i == _index ? 18 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: i == _index ? AppTheme.accent : AppTheme.border,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _arrow(IconData icon, int delta) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.86),
        shape: BoxShape.circle,
        border: Border.all(color: AppTheme.border),
      ),
      child: IconButton(
        tooltip: delta > 0 ? '下一张' : '上一张',
        iconSize: 20,
        color: AppTheme.textPrimary,
        icon: Icon(icon),
        onPressed: () => _jump(delta),
      ),
    );
  }
}

class _MediaPage extends StatelessWidget {
  final _MediaItem item;
  final int index;
  final int total;

  const _MediaPage({
    required this.item,
    required this.index,
    required this.total,
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.all(10),
      child: Column(
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                // 与外层毛玻璃卡片同为白色，取消原来的灰色窗口底。
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder: (context, constraints) => item.isVideo
                    ? Center(
                        child: VideoPreview(
                          path: item.path,
                          placeholderHeight: 160,
                        ),
                      )
                    // 高清媒体图按展示区域解码，避免原图整张进内存。
                    : DecodedFileImage(
                        item.path,
                        displayWidth: constraints.maxWidth,
                        displayHeight: constraints.maxHeight,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Center(
                          child: Icon(Icons.broken_image_outlined,
                              size: 32, color: AppTheme.textSecondary),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(item.label,
                  style: TextStyle(
                      color: AppTheme.textPrimary, fontSize: 12)),
              const SizedBox(width: 8),
              Text('${index + 1} / $total',
                  style: TextStyle(
                      color: AppTheme.textSecondary, fontSize: 11)),
            ],
          ),
        ],
      ),
    );
  }
}
/// 详情页溢出菜单中的操作。
enum _DetailAction { favorite, completed, sync, edit }
