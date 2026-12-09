import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/emulator.dart';
import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/play_stats.dart';
import '../models/resource_fields.dart';
import '../models/save_snapshot.dart';
import '../services/background_scrape_service.dart';
import '../services/cloud_save_service.dart';
import '../services/dual_screen_service.dart';
import '../services/emulator_preflight.dart';
import '../services/emulator_save_service.dart';
import '../services/emulator_service.dart';
import '../services/favorites_service.dart';
import '../services/game_emulator_service.dart';
import '../services/gamepad_binding_service.dart';
import '../services/library_controller.dart';
import '../services/playtime_service.dart';
import '../services/preferences_service.dart';
import '../services/usage_access_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/decoded_file_image.dart';
import '../widgets/emulator_picker.dart';
import '../widgets/game_edit_dialog.dart';
import '../widgets/gamepad_dialog.dart';
import '../widgets/gamepad_navigation.dart';
import '../widgets/video_preview.dart';
import 'save_binding_screen.dart';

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

  /// 顶栏「通关标记」按钮：内容区按 ↑ 走到头时的焦点落点。
  ///
  /// 落在这里，按 ← 是返回、按 → 是「更多」菜单，顶栏按钮都能走到。
  final FocusNode _chromeFocus = FocusNode(debugLabel: 'detail-chrome');

  /// 「开始游戏」按钮：进页面后的默认焦点。
  ///
  /// 详情页的唯一主操作就是启动游戏，手柄进来直接按 A 就能玩，
  /// 不必先按方向键找按钮。
  final FocusNode _playFocus = FocusNode(debugLabel: 'detail-play');

  /// 平台对象始终来自 [LibraryController] 的最新快照：重新扫描后平台与游戏
  /// 都会是新对象，本页随之重新指向新对象，不会停留在旧数据上。
  late PlatformLibrary _platform = widget.platform;

  /// 库中数据是否发生变化，退出时回传给游戏库以触发刷新。
  bool _changed = false;
  bool _deleted = false;

  /// 当前平台的默认模拟器（未配置时为 null）。
  EmulatorConfig? _emulator;

  /// 本游戏的专属覆盖（模拟器 / 核心 / 启动参数），为空表示沿用平台默认。
  GameEmulatorOverride? _override;

  bool _launching = false;

  /// 已发起启动，等待从模拟器返回时给出提示。
  bool _awaitingReturn = false;

  /// 当前游戏的游玩统计。
  PlayStats _stats = const PlayStats();

  /// 当前游戏是否已收藏（与库页面卡片上的收藏状态保持一致）。
  bool _favorite = false;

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
    // 先用缓存里的统计填一次：顶栏的通关标记不必等异步读取就能显示正确状态。
    final key = PlaytimeService.gameKeyOf(_platform, _game);
    _stats = PlaytimeService.instance.cachedStatsFor(key) ?? _stats;
    _favorite = FavoritesService.instance.isFavorite(key);
    DualScreenService.instance.active.addListener(_onSecondaryActiveChanged);
    _resolveMedia();
    _loadOverride();
    _loadEmulator();
    _loadStats();
    _loadSaveInfo();
    PlaytimeService.instance.addListener(_onStatsChanged);
    BackgroundScrapeService.instance.addListener(_onBackgroundScrape);
    LibraryController.instance.addListener(_onLibraryChanged);
    _onLibraryChanged();
    if (widget.editOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openEditor());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DualScreenService.instance.active.removeListener(_onSecondaryActiveChanged);
    // 只有仍持有副屏内容权时才会真正清空，返回游戏库后库页面已重新接管。
    DualScreenService.instance.release(this);
    PlaytimeService.instance.removeListener(_onStatsChanged);
    BackgroundScrapeService.instance.removeListener(_onBackgroundScrape);
    LibraryController.instance.removeListener(_onLibraryChanged);
    _chromeFocus.dispose();
    _playFocus.dispose();
    super.dispose();
  }

  void _onStatsChanged() {
    if (mounted) _loadStats();
  }

  /// 快照更新后按「目录 + UUID/文件名」重新定位本页展示的游戏。
  void _onLibraryChanged() {
    final snapshot = LibraryController.instance.snapshot;
    final platform =
        snapshot.platformOf(_platform.directory) ??
        snapshot.platformOf(widget.platform.directory);
    if (platform == null) return;
    final game = snapshot.gameOf(
      platform.directory,
      id: _game.id,
      file: _game.file,
    );
    if (game == null) return;
    if (identical(platform, _platform) && identical(game, _game)) return;
    _platform = platform;
    if (!mounted) {
      _game = game;
      return;
    }
    setState(() => _game = game);
    _resolveMedia();
  }

  /// 就地修改数据后统一标记：本页退出时回传「有变更」，并让订阅方重绘。
  void _markChanged() {
    _changed = true;
    LibraryController.instance.markChanged();
  }

  Future<void> _loadStats() async {
    final key = PlaytimeService.gameKeyOf(_platform, _game);
    final stats = await PlaytimeService.instance.statsFor(key);
    if (!mounted) return;
    setState(() {
      _stats = stats;
      _favorite = FavoritesService.instance.isFavorite(key);
    });
  }

  /// 收藏 / 取消收藏，与溢出菜单外的图标按钮对应。
  Future<void> _toggleFavorite() async {
    final key = FavoritesService.gameKeyOf(_platform, _game);
    final added = await FavoritesService.instance.toggle(key);
    if (!mounted) return;
    setState(() => _favorite = added);
    AppToast.show(
      context,
      added ? '已收藏' : '已取消收藏',
      icon: added ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      color: added ? AppTheme.danger : null,
    );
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
    // 回到应用时再存一个快照，形成「启动前 / 启动后」对照，方便对比和回滚。
    unawaited(
      CloudSaveService.instance.snapshotForGame(
        _game.name,
        source: SnapshotSource.afterLaunch,
        gameKey: PlaytimeService.gameKeyOf(_platform, _game),
        note: '游玩「${_game.name}」后自动备份',
      ),
    );
    if (mounted) {
      AppToast.show(context, '已返回游戏详情', icon: Icons.arrow_back_rounded);
    }
  }

  /// 按稳定标识（优先 UUID，其次 ROM 相对路径）从游戏库重新解析当前条目。
  ///
  /// 游戏库的静默刷新只就地更新平台对象，所以这里需要主动比对一次；
  /// 找不到对应条目时保留当前数据，避免误判为已删除。
  void _refreshGameFromLibrary() {
    if (!mounted) return;
    final games = _platform.games;
    final id = _game.id;
    var index = -1;
    if (id != null && id.isNotEmpty) {
      index = games.indexWhere((g) => g.id == id);
    }
    if (index < 0) index = games.indexWhere((g) => g.file == _game.file);
    if (index < 0) return;
    final latest = games[index];
    final changed =
        latest.name != _game.name ||
        latest.file != _game.file ||
        latest.cover != _game.cover;
    setState(() {
      _game = latest;
      _resolveMedia();
      if (changed) _markChanged();
    });
  }

  Future<void> _loadEmulator() async {
    // 展示的必须是「实际会启动的配置」：平台默认叠加本游戏的覆盖。
    final config = await EmulatorService.instance.resolveConfig(
      platformName: _platform.platform,
      override: _override,
    );
    if (!mounted) return;
    setState(() => _emulator = config);
  }

  Future<void> _loadOverride() async {
    final override = await GameEmulatorService.instance.load(
      GameEmulatorService.keyOf(_platform, _game),
    );
    if (!mounted) return;
    setState(() => _override = override);
  }

  /// 启动前检查：ROM、核心、BIOS、存储权限与模拟器安装状态。
  Future<LaunchDiagnostics> _runPreflight(EmulatorConfig? config) {
    final romPath = p.join(_platform.directory, _game.file);
    return EmulatorPreflight.run(
      platformName: _platform.platform,
      config: config,
      romPath: romPath,
    );
  }

  /// 后台搜刮会直接改写 platform.games，这里同步最新的条目内容。
  void _syncFromLibrary() {
    final games = _platform.games;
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
    final dir = _platform.directory;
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
      items.add(
        _MediaItem(label: ResourceFields.labelOf('mixrbv'), path: mixrbv),
      );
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
    _publishSecondary();
  }

  /// 双屏异显开关 / 副屏接入状态变化：主屏需要切换成「只显示左侧信息」的布局。
  void _onSecondaryActiveChanged() {
    if (!mounted) return;
    setState(() {});
    _publishSecondary();
  }

  /// 把右侧媒体轮播整体投放到副屏。
  ///
  /// 副屏跑在独立引擎里，这里只传可序列化的资源路径，由副屏自己解码渲染。
  void _publishSecondary() {
    DualScreenService.instance.claim(
      this,
      SecondaryPanel.gameMedia(
        title: _game.name.isEmpty ? _game.file : _game.name,
        subtitle: _metaLine(),
        media: _mediaItems
            .map(
              (item) => SecondaryMediaItem(
                label: item.label,
                path: item.path,
                isVideo: item.isVideo,
              ),
            )
            .toList(growable: false),
      ),
    );
  }

  void _onBackgroundScrape() {
    if (!mounted) return;
    final previous = _game;
    setState(() {
      _syncFromLibrary();
      if (_game.name != previous.name ||
          _game.file != previous.file ||
          _game.cover != previous.cover) {
        _markChanged();
      }
    });
  }

  /// 启动游戏：未配置模拟器时先弹出选择框，配置完成后再启动。
  ///
  /// 启动前会跑一遍依赖检查（ROM / 核心 / BIOS / 存储权限 / 模拟器安装），
  /// 启动后按原生层回执给出成功或失败原因，而不是静默打开主界面。
  Future<void> _launchGame() async {
    if (_launching || _deleted) return;
    // 启动前先给本游戏的存档做个快照：模拟器崩溃/覆盖存档时可以回滚。
    // 不 await，避免拖慢启动。
    unawaited(
      CloudSaveService.instance.snapshotForGame(
        _game.name,
        source: SnapshotSource.beforeLaunch,
        gameKey: PlaytimeService.gameKeyOf(_platform, _game),
        note: '启动「${_game.name}」前自动备份',
      ),
    );
    setState(() => _launching = true);
    try {
      while (true) {
        final config = await EmulatorService.instance.resolveConfig(
          platformName: _platform.platform,
          override: _override,
        );
        if (config == null) {
          final result = await showEmulatorPicker(
            context,
            platformName: _platform.platform,
            initial: _emulator,
          );
          if (result == null || result.config == null) return;
          await EmulatorService.instance.saveConfig(
            _platform.platform,
            result.config,
          );
          if (!mounted) return;
          setState(() => _emulator = result.config);
          // 让用户看到已保存的配置，再重试启动。
          continue;
        }

        final diagnostics = await _runPreflight(config);
        if (!mounted) return;
        if (diagnostics.blocked) {
          final proceed = await _showPreflightDialog(diagnostics);
          if (proceed != true) return;
        }

        final outcome = await EmulatorService.instance.launchGame(
          platform: _platform,
          game: _game,
          override: _override,
        );
        if (!mounted) return;
        setState(() => _emulator = outcome.config);
        if (!outcome.success) {
          await _showLaunchResult(outcome, diagnostics);
          return;
        }
        _awaitingReturn = true;
        // 成功拉起模拟器后开始计时；仅打开主界面（未加载 ROM）也计入，
        // 因为用户确实进入了该游戏对应的模拟器。把模拟器包名传下去，
        // 拿到「使用情况访问」权限后即可在用户切走时立即结算。
        await PlaytimeService.instance.startSession(
          _platform,
          _game,
          emulatorPackage: outcome.config.packageName,
        );
        _sessionStartedHere = true;
        if (!mounted) return;
        unawaited(_maybePromptUsageAccess());
        AppToast.show(
          context,
          outcome.direct
              ? '正在通过 ${outcome.config.label} 启动…'
              : outcome.message.isEmpty
              ? '${outcome.config.label} 未直接加载游戏，已打开主界面'
              : outcome.message,
          icon: outcome.direct
              ? Icons.play_arrow_rounded
              : Icons.info_outline_rounded,
        );
        return;
      }
    } on EmulatorException catch (e) {
      if (mounted) {
        AppToast.show(context, e.message, icon: Icons.error_outline);
      }
    } finally {
      if (mounted) setState(() => _launching = false);
    }
  }

  /// 首次启动游戏时提示授予「使用情况访问」权限。
  ///
  /// 有了该权限，模拟器退到后台（回桌面 / 切其它应用）时可以立即结算时长，
  /// 而不是等到用户回到详情页；没有权限则退回原来的结算方式。
  Future<void> _maybePromptUsageAccess() async {
    if (!mounted || !Platform.isAndroid) return;
    if (await PreferencesService.playtimeUsagePrompted) return;
    if (await UsageAccessService.hasAccess()) {
      await PreferencesService.setPlaytimeUsagePrompted(true);
      return;
    }
    await PreferencesService.setPlaytimeUsagePrompted(true);
    if (!mounted) return;
    final go = await showGamepadDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('让时长统计更准确'),
        content: const Text(
          '开启「使用情况访问」权限后，切到桌面或其它应用时会立即停止计时，'
          '避免游玩时长被多算。\n\n'
          '该权限仅用于判断前台应用是否为模拟器，不会读取或上传你的使用记录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('暂不开启'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('去开启'),
          ),
        ],
      ),
    );
    if (go == true) {
      await UsageAccessService.openSettings();
    }
  }

  /// 启动前检查未通过时的确认框；返回 true 表示仍然启动。
  Future<bool?> _showPreflightDialog(LaunchDiagnostics diagnostics) {
    return showGamepadDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('启动前检查未通过'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final check in diagnostics.checks) _checkRow(check),
                const SizedBox(height: 8),
                Text(
                  '可以修复后重试；也可以仍然启动（通常会停在模拟器主界面）。',
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _copyText(diagnostics.toText(), '诊断信息已复制'),
            icon: const Icon(Icons.copy_all_outlined, size: 15),
            label: const Text('复制诊断'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('仍然启动'),
          ),
        ],
      ),
    );
  }

  /// 启动失败 / 只打开主界面时的结果说明。
  Future<void> _showLaunchResult(
    EmulatorLaunchOutcome outcome,
    LaunchDiagnostics diagnostics,
  ) {
    return showGamepadDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Row(
          children: [
            Icon(
              outcome.success ? Icons.info_outline : Icons.error_outline,
              size: 20,
              color: outcome.success ? AppTheme.warning : AppTheme.danger,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(outcome.reasonLabel)),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (outcome.message.isNotEmpty)
                  Text(
                    outcome.message,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 12.5,
                      height: 1.5,
                    ),
                  ),
                const SizedBox(height: 10),
                for (final check in diagnostics.checks) _checkRow(check),
              ],
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _copyText(
              '${outcome.toDiagnosticText()}\n\n${diagnostics.toText()}',
              '诊断信息已复制',
            ),
            icon: const Icon(Icons.copy_all_outlined, size: 15),
            label: const Text('复制诊断'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _checkRow(LaunchCheck check) {
    late final IconData icon;
    late final Color color;
    switch (check.status) {
      case LaunchCheckStatus.ok:
        icon = Icons.check_circle_outline;
        color = AppTheme.success;
      case LaunchCheckStatus.warn:
        icon = Icons.warning_amber_rounded;
        color = AppTheme.warning;
      case LaunchCheckStatus.fail:
        icon = Icons.cancel_outlined;
        color = AppTheme.danger;
      case LaunchCheckStatus.unknown:
        icon = Icons.help_outline;
        color = AppTheme.textSecondary;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  check.label,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  check.detail,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                    height: 1.45,
                  ),
                ),
                if (check.hint != null)
                  Text(
                    check.hint!,
                    style: TextStyle(color: color, fontSize: 10.5),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _copyText(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppToast.show(context, message, icon: Icons.copy_all_outlined);
  }

  /// 切换通关标记；通关记录会随账号备份同步到云端。
  Future<void> _toggleCompleted() async {
    final key = PlaytimeService.gameKeyOf(_platform, _game);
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

  /// 打开「游戏 → 存档文件」映射：自动匹配失败时由用户手动指定。
  Future<void> _openSaveBinding() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SaveBindingScreen(platform: _platform, game: _game),
      ),
    );
    await _loadSaveInfo();
  }

  /// 详情页的云图标：只同步属于当前游戏的存档文件。
  ///
  /// 之前直接调用 syncAll()，在「保留本地 / 保留云端」这类策略下会按时间
  /// 较新的那端覆盖另一端，可能连带改掉其他游戏的存档。匹配不到本游戏的
  /// 文件时不做任何写入，改为弹窗让用户显式确认是否要同步全部。
  Future<void> _syncSaves() async {
    setState(() => _syncing = true);
    try {
      final r = await CloudSaveService.instance.syncGame(
        gameName: _game.name,
        gameKey: PlaytimeService.gameKeyOf(_platform, _game),
      );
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
    final confirmed = await showGamepadDialog<bool>(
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

  /// 顶栏右上角的通关标记：紧挨标题行右侧的「最近游玩」统计。
  ///
  /// 原先和信息栏里的收藏、同步挤在同一行，占地方且不显眼；
  /// 通关属于「这款游戏玩到哪了」的状态，和游玩统计放在一起更顺手。
  Widget _completedAction(bool overImage) {
    final active = _stats.completed;
    final idleColor = overImage ? Colors.white : AppTheme.textSecondary;
    return Tooltip(
      message: active ? '取消通关标记' : '标记为已通关',
      child: FocusGlow(
        radius: 10,
        child: InkWell(
          // 内容区按 ↑ 走到头之后的落点：顶栏最靠右的可用按钮，
          // 再按 ← / → 就能走到返回与「更多」菜单。
          focusNode: _chromeFocus,
          onTap: _toggleCompleted,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: kDetailHeaderChipHeight,
            height: kDetailHeaderChipHeight,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: active
                  ? AppTheme.success.withValues(alpha: 0.2)
                  : overImage
                  ? Colors.black.withValues(alpha: 0.34)
                  : AppTheme.subtleFill,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: active
                    ? AppTheme.success.withValues(alpha: 0.6)
                    : overImage
                    ? Colors.white.withValues(alpha: 0.22)
                    : AppTheme.border,
              ),
            ),
            child: Icon(
              active ? Icons.emoji_events : Icons.emoji_events_outlined,
              size: 18,
              color: active ? AppTheme.success : idleColor,
            ),
          ),
        ),
      ),
    );
  }

  /// 收藏按钮右侧的云存档同步按钮：与收藏 / 启动按钮等高。
  ///
  /// 长按提示里带云端与本地存档时间，点一下即同步本游戏存档。
  static String _saveTimeText(int? ms) {
    if (ms == null) return '无记录';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }

  /// 溢出菜单：存档映射、诊断与编辑等低频操作收进这里。
  Widget _moreActionMenu(bool overImage) {
    return FocusGlow(
      radius: 24,
      child: PopupMenuButton<_DetailAction>(
        tooltip: '更多操作',
        icon: Icon(
          Icons.more_vert_rounded,
          color: overImage ? Colors.white : null,
          shadows: overImage
              ? const <Shadow>[Shadow(color: Color(0x99000000), blurRadius: 6)]
              : null,
        ),
        onSelected: _handleDetailAction,
        itemBuilder: (context) {
          return <PopupMenuEntry<_DetailAction>>[
            PopupMenuItem<_DetailAction>(
              value: _DetailAction.binding,
              child: _menuRow(Icons.rule_folder_outlined, '存档映射…'),
            ),
            PopupMenuItem<_DetailAction>(
              value: _DetailAction.edit,
              child: _menuRow(Icons.edit_outlined, '编辑游戏'),
            ),
          ];
        },
      ),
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
      case _DetailAction.binding:
        await _openSaveBinding();
        break;
      case _DetailAction.edit:
        await _openEditor();
        break;
    }
  }

  /// 信息栏底部的一行操作：启动 + 收藏 + 云存档同步。
  ///
  /// 三个按钮共用同一个 [_actionButton]，尺寸与聚焦样式完全一致，只有图标
  /// 颜色随语义变化；[labelled] 为 true 时等宽排开并显示文字（双屏右栏用），
  /// 否则只留图标——窄信息栏放不下文字。
  ///
  /// 注意 [labelled] 必须同时决定「排布方式」与「是否带文字」：只带文字不换
  /// 排布的话，两个图标按钮会按文字宽度撑开，窄信息栏里（单屏横屏左栏只有
  /// 170dp 左右）直接横向溢出。
  ///
  /// 通关标记已移到顶栏标题行右侧（贴着「最近游玩」统计）。
  Widget _actionRow({bool labelled = false}) {
    String? caption(String label) => labelled ? label : null;
    final launch = _actionButton(
      focusNode: _playFocus,
      icon: Icons.play_arrow_rounded,
      label: caption('开始游戏'),
      color: AppTheme.accent,
      // 「开始游戏」是唯一的主操作：三个按钮尺寸完全一致，只靠强调色
      // 实心底与反色图标区分主次（见 [_actionButton]）。
      primary: true,
      wide: !labelled,
      busy: _launching,
      enabled: !_deleted,
      onTap: _launchGame,
      tooltip: '开始游戏',
    );
    final favorite = _actionButton(
      icon: _favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      label: caption(_favorite ? '已收藏' : '收藏'),
      color: _favorite ? AppTheme.danger : AppTheme.textSecondary,
      activeColor: _favorite ? AppTheme.danger : null,
      wide: !labelled,
      onTap: _toggleFavorite,
      tooltip: _favorite ? '取消收藏' : '收藏',
    );
    final sync = _actionButton(
      icon: Icons.cloud_sync_outlined,
      label: caption('同步存档'),
      color: AppTheme.accent,
      wide: !labelled,
      busy: _syncing,
      enabled: !_syncing,
      onTap: _syncSaves,
      tooltip:
          '同步本游戏存档\n'
          '云端：${_saveTimeText(_cloudSyncMs)}\n'
          '本地：${_saveTimeText(_localSaveTime?.millisecondsSinceEpoch)}',
    );

    if (labelled) {
      // 左右各留出光晕的扩散空间：卡片会裁剪子内容，按钮贴边时
      // 最左 / 最右两个的焦点光晕会被裁掉一条。
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Expanded(child: FocusGlow(radius: 10, child: launch)),
            const SizedBox(width: 10),
            Expanded(child: FocusGlow(radius: 10, child: favorite)),
            const SizedBox(width: 10),
            Expanded(child: FocusGlow(radius: 10, child: sync)),
          ],
        ),
      );
    }
    // 图标态（单屏信息栏 / 双屏左栏）：三个按钮等宽等高、铺满整行，
    // 只有「开始游戏」用强调色实心底区分主次——统一规格后这一行视觉上
    // 是一条整齐的操作栏，不再是「一大两小」的错落尺寸。
    //
    // 内缩 12：信息栏卡片的圆角裁剪会把贴边按钮的焦点光晕切掉，
    // 留出这段间距后最左 / 最右两枚的光圈才是完整的。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(child: FocusGlow(radius: 11, child: launch)),
          const SizedBox(width: 8),
          Expanded(child: FocusGlow(radius: 10, child: favorite)),
          const SizedBox(width: 8),
          Expanded(child: FocusGlow(radius: 10, child: sync)),
        ],
      ),
    );
  }

  /// 详情页操作按钮：启动 / 收藏 / 云同步三者共用。
  ///
  /// 聚焦效果统一由外层 [FocusGlow] 画强调色描边 + 光晕，因此手柄移动焦点时
  /// 三个按钮的表现一模一样。
  ///
  /// - [label] 非空时在图标右侧显示文字（等宽布局下使用）；
  /// - [primary] 主操作（开始游戏）：强调色实心底 + 反色图标，尺寸与其它按钮一致；
  /// - [wide] 由父级 Expanded 撑满可用宽度（按钮不再固定成方块）。
  Widget _actionButton({
    required IconData icon,
    required Color color,
    String? label,
    Color? activeColor,
    bool busy = false,
    bool enabled = true,
    bool primary = false,
    bool wide = false,
    VoidCallback? onTap,
    String? tooltip,
    FocusNode? focusNode,
  }) {
    final interactive = enabled && !busy && onTap != null;
    // 主操作是实心强调色底，图标必须用反色才不会糊在一起。
    final foreground = !interactive
        ? AppTheme.textSecondary
        : (primary ? AppTheme.onAccent : color);
    final button = InkWell(
      focusNode: focusNode,
      onTap: interactive ? onTap : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        // 三个按钮统一规格：主次只靠颜色（实心强调色 / 次要底色）区分，
        // 尺寸不再做差异化，横向排开时是一条齐平的操作栏。
        height: kDetailActionHeight,
        width: label == null && !wide ? kDetailActionHeight : null,
        padding: label == null
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: primary
              ? AppTheme.accent
              : activeColor != null
              ? activeColor.withValues(alpha: 0.16)
              : AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: primary
                ? AppTheme.accent
                : activeColor != null
                ? activeColor.withValues(alpha: 0.55)
                : AppTheme.border,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy)
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: foreground,
                ),
              )
            else
              Icon(icon, size: 20, color: foreground),
            if (label != null) ...[
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip, child: button);
  }

  /// 顶部标题行右侧的游玩统计：累计时长 / 启动次数 / 最近游玩。
  ///
  /// 按标题行可用宽度自动降级：宽屏三项并列，中等宽度只留「时长 + 次数」，
  /// 再窄就隐藏，保证游戏名不会被统计挤成省略号。数值用紧凑格式，
  /// 完整文案放在 Tooltip 里。
  Widget? _headerStats(double maxWidth, {bool overImage = false}) {
    // 图片背景上每项都带半透明底，宽度会比纯文字大一些，门槛同步放宽。
    if (maxWidth < (overImage ? 220 : 240)) return null;
    final stats = _stats;
    final played = stats.playCount > 0;
    final recentLabel = PlayTimeFormat.lastPlayedLabel(
      played ? stats.lastPlayedAt : null,
    ).replaceAll('游玩', '');
    final items = <Widget>[
      _HeaderStat(
        icon: Icons.schedule_rounded,
        value: PlayTimeFormat.compact(stats.playSeconds),
        tooltip: '累计时长：${PlayTimeFormat.format(stats.playSeconds)}',
        overImage: overImage,
      ),
      _HeaderStat(
        icon: Icons.play_circle_outline_rounded,
        value: '${stats.playCount} 次',
        tooltip: '启动次数：${stats.playCount} 次',
        overImage: overImage,
      ),
      if (maxWidth >= (overImage ? 400 : 420))
        _HeaderStat(
          icon: Icons.history_rounded,
          value: recentLabel,
          tooltip: '最近游玩：$recentLabel',
          overImage: overImage,
        ),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          items[i],
        ],
      ],
    );
  }

  Future<void> _openEditor() async {
    if (_deleted) return;
    final outcome = await GameEditDialog.show(
      context,
      platform: _platform,
      game: _game,
    );
    if (!mounted) return;
    if (outcome == GameEditOutcome.deleted) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _syncFromLibrary();
      if (outcome == GameEditOutcome.saved) _markChanged();
    });
    if (outcome == GameEditOutcome.saved) {
      // 编辑弹窗里可以单独指定本游戏的启动模拟器，回来后重新解析实际配置，
      // 否则点「启动」仍会按旧的平台默认值拉起。
      await _loadOverride();
      await _loadEmulator();
    }
  }

  /// 整页虚化铺底：有同人图时放大、按设置的模糊度虚化，保证前景可读；
  /// 没有同人图时返回 null，由页面回退到默认背景。
  ///
  /// 模糊度来自设置页（0–100%，0 即原图），用 notifier 驱动，
  /// 改完返回详情页立刻生效，不必重新进入。
  Widget? _fanartBackdrop() {
    final path = _fanartPath;
    if (path == null) return null;
    final screen = MediaQuery.sizeOf(context);
    // 顶部压暗区要盖住状态栏 + 工具栏，标题与统计才在亮色同人图上也清晰。
    final headerHeight = MediaQuery.paddingOf(context).top + 116;
    return Positioned.fill(
      child: ValueListenableBuilder<double>(
        valueListenable: AppTheme.detailBlur,
        builder: (context, percent, _) {
          final sigma = AppTheme.detailBlurSigma(percent);
          final blurred = sigma > 0.01;
          // 高斯模糊会抹掉细节，模糊时按半分辨率解码省内存；
          // 0%（原图）时按屏幕分辨率解码，否则会明显发糊。
          final image = DecodedFileImage(
            path,
            displayWidth: screen.width * (blurred ? 0.5 : 1),
            displayHeight: screen.height * (blurred ? 0.5 : 1),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) =>
                ColoredBox(color: AppTheme.background),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              Transform.scale(
                // 放大一点再裁切，虚化边缘不会露出底色；不模糊时保持原尺寸。
                scale: blurred ? 1.2 : 1.0,
                child: blurred
                    ? ImageFiltered(
                        imageFilter: ImageFilter.blur(
                          sigmaX: sigma,
                          sigmaY: sigma,
                          tileMode: TileMode.clamp,
                        ),
                        child: image,
                      )
                    : image,
              ),
              // 同人图可能很亮、细节很杂，整页先压暗一层保证前景可读。
              ColoredBox(color: Colors.black.withValues(alpha: 0.3)),
              // 顶部再叠一层更深的渐变：返回按钮、游戏名与游玩统计在图上更醒目。
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: headerHeight,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.55),
                        Colors.black.withValues(alpha: 0.16),
                        Colors.black.withValues(alpha: 0),
                      ],
                      stops: const <double>[0.0, 0.6, 1.0],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 左上角返回按钮：有同人图铺底时加半透明圆底 + 白图标，避免和背景糊在一起。
  Widget _backButton(bool overImage) {
    if (!overImage) {
      return FocusGlow(
        radius: 24,
        child: IconButton(
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(_changed),
        ),
      );
    }
    return Center(
      child: FocusGlow(
        radius: 19,
        child: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).pop(_changed),
          style: IconButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.black.withValues(alpha: 0.38),
            shape: const CircleBorder(),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.22)),
            padding: EdgeInsets.zero,
            fixedSize: const Size(38, 38),
            minimumSize: const Size(38, 38),
          ),
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
        ),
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
    // 设置页可以随时切换「详情页背景」，监听 notifier 让本页立即跟随。
    return ValueListenableBuilder<bool>(
      valueListenable: AppTheme.detailFanartBackdrop,
      builder: (context, showFanart, _) => _buildPage(showFanart),
    );
  }

  Widget _buildPage(bool showFanart) {
    // 用可用高度判断工具栏是否收窄（分屏、手机横屏都适用），
    // 不再单独依赖 orientation。
    final compactToolbar = MediaQuery.sizeOf(context).height < 480;
    // 铺底只在这里构造一次，避免重复创建整页模糊层。
    final backdrop = showFanart ? _fanartBackdrop() : null;
    final overImage = backdrop != null;
    // 同人图铺底后顶部是深色渐变，状态栏图标改用浅色才看得清。
    final overlayStyle = overImage
        ? SystemUiOverlayStyle.light
        : AppTheme.isDark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_changed);
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
        ),
        // 铺底层放在 Scaffold 外面：状态栏区域也由它填满，整屏不再留白边。
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (backdrop != null) backdrop,
            Scaffold(
              backgroundColor: overImage
                  ? Colors.transparent
                  : AppTheme.background,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                scrolledUnderElevation: 0,
                // 标题字号收小、工具栏同步压矮：长游戏名更不容易被截断，
                // 顶部这一行也不会显得过高占地方。
                toolbarHeight: compactToolbar ? 44 : 52,
                leading: _backButton(overImage),
                title: LayoutBuilder(
                  builder: (context, constraints) => Row(
                    children: [
                      Expanded(
                        child: Text(
                          _game.name.isEmpty ? _game.file : _game.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: overImage
                                ? Colors.white
                                : AppTheme.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            // 图片背景上给标题加一点投影，浅色同人图也不糊。
                            shadows: overImage
                                ? const <Shadow>[
                                    Shadow(
                                      color: Color(0x99000000),
                                      blurRadius: 6,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                      ),
                      // 游玩统计靠右贴着标题行（在溢出菜单左侧），按可用宽度简化。
                      if (_headerStats(
                            constraints.maxWidth,
                            overImage: overImage,
                          )
                          case final stats?) ...[
                        const SizedBox(width: 10),
                        stats,
                      ],
                    ],
                  ),
                ),
                // 通关标记紧挨标题行右侧的游玩统计；映射 / 编辑收进溢出菜单。
                // 云存档同步与收藏已移到信息栏底部的一行操作里。
                actions: [
                  _completedAction(overImage),
                  _moreActionMenu(overImage),
                  const SizedBox(width: 4),
                ],
              ),
              // 手柄：进页面后焦点落在详情内容上，方向键 / A 键可直接操作。
              // 手柄作用域只包 body：包住 AppBar 会让第一下 ↓ 落到返回按钮上。
              // 顶栏（返回 / 通关 / 更多）由 chromeFocusNode 承接 —— 内容区
              // 按 ↑ 走到顶后焦点交给「更多」，再按 ← 依次是通关、返回。
              body: GamepadPageScope(
                chromeFocusNode: _chromeFocus,
                // 进页面默认停在「开始游戏」上：手柄按 A 直接启动。
                initialFocusNode: _playFocus,
                child: Stack(
                  children: [Positioned.fill(child: _carouselBody())],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 名称下方小字：开发商 · 发售日期。
  String _metaLine() {
    final parts = <String>[];
    final dev = _game.developer;
    final date = _game.releaseDate;
    if (dev != null && dev.isNotEmpty) parts.add(dev);
    if (date != null && date.isNotEmpty) parts.add(date);
    return parts.join(' · ');
  }

  Widget _placeholderBox() => Container(
    color: AppTheme.subtleFill,
    child: Center(
      child: Icon(
        Icons.image_outlined,
        size: 24,
        color: AppTheme.textSecondary,
      ),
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
  ///
  /// 横屏时高度紧张、宽度富余，因此信息栏进一步收窄、留白压到最小，
  /// 把横向空间让给右侧媒体轮播；默认模拟器与 ROM 路径已移入
  /// 「编辑游戏」，信息栏只保留封面 / 名称 / 启动 / 统计 / 简介。
  Widget _carouselBody() {
    final items = _mediaItems;
    final size = MediaQuery.sizeOf(context);
    if (size.width < 600) return _compactBody(items, size);
    // 双屏异显：媒体轮播交给副屏，主屏只保留「单一屏幕详情界面左侧」的信息栏。
    if (DualScreenService.instance.active.value)
      return _secondarySplitBody(size);

    final landscape = size.width > size.height;
    final infoWidth = landscape
        ? (size.width * 0.24).clamp(196.0, 280.0)
        : (size.width * (size.width >= 900 ? 0.3 : 0.36)).clamp(260.0, 380.0);
    final coverHeight = landscape
        ? ((size.height - 150) * 0.46).clamp(72.0, 190.0)
        : ((size.height - 110) * 0.42).clamp(96.0, 220.0);
    return Padding(
      padding: landscape
          ? const EdgeInsets.fromLTRB(10, 4, 12, 10)
          : const EdgeInsets.fromLTRB(18, 8, 18, 16),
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

  /// 双屏模式下的主屏内容：媒体轮播已经交给副屏，这里把腾出来的空间用满。
  ///
  /// 原先只把信息栏居中、限制在 520 宽，两侧留出大片空白，横屏下浪费了将近
  /// 一半屏幕。现在横屏做「封面 + 信息」双栏：封面按比例铺满左栏，名称 /
  /// 元信息 / 操作 / 简介占据右栏整宽；竖屏则上下排列，同样铺满。
  Widget _secondarySplitBody(Size size) {
    final landscape = size.width > size.height;
    final description = (_game.description ?? '').trim();
    final content = landscape
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: (size.width * 0.34).clamp(260.0, 520.0),
                child: GlassCard(
                  padding: const EdgeInsets.all(14),
                  highlightFocus: false,
                  child: _secondaryCoverPane(),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: GlassCard(
                  padding: const EdgeInsets.all(18),
                  highlightFocus: false,
                  child: _secondaryInfoPane(description),
                ),
              ),
            ],
          )
        : Column(
            children: [
              SizedBox(
                height: (size.height * 0.3).clamp(140.0, 260.0),
                child: GlassCard(
                  padding: const EdgeInsets.all(14),
                  highlightFocus: false,
                  child: _secondaryCoverPane(),
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: GlassCard(
                  padding: const EdgeInsets.all(16),
                  highlightFocus: false,
                  child: _secondaryInfoPane(description),
                ),
              ),
            ],
          );
    return Padding(
      padding: landscape
          ? const EdgeInsets.fromLTRB(16, 4, 16, 12)
          : const EdgeInsets.fromLTRB(18, 8, 18, 16),
      child: Column(
        children: [
          _progressBar(),
          Expanded(child: content),
        ],
      ),
    );
  }

  /// 双屏左栏封面：按容器高度等比铺满，不拉伸。
  Widget _secondaryCoverPane() {
    final cover = _coverPath;
    if (cover == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: _placeholderBox(),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) => DecodedFileImage(
        cover,
        displayWidth: constraints.maxWidth,
        displayHeight: constraints.maxHeight,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => _placeholderBox(),
      ),
    );
  }

  /// 双屏右栏信息：名称 / 开发商 / 发售日期 / 操作 / 简介，左对齐占满整栏。
  Widget _secondaryInfoPane(String description) {
    final dev = _game.developer;
    final date = _game.releaseDate;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _game.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              height: 1.25,
            ),
          ),
          if (dev != null && dev.isNotEmpty) _secondaryMetaLine('开发商', dev),
          if (date != null && date.isNotEmpty) _secondaryMetaLine('发售日期', date),
          const SizedBox(height: 16),
          // 三个按钮等宽、都带文字，视觉上完全一致。
          _actionRow(labelled: true),
          ..._detailSection(description),
        ],
      ),
    );
  }

  /// 双屏右栏的「标签 + 值」元信息行。
  Widget _secondaryMetaLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 56,
            child: Text(
              label,
              style: TextStyle(
                color: AppTheme.textSecondary.withValues(alpha: 0.8),
                fontSize: 12,
                height: 1.25,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 13,
                height: 1.25,
              ),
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
                  // 里面的启动 / 收藏 / 同步按钮各自带焦点环，卡片不再重复点亮。
                  highlightFocus: false,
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
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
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
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏分栏时信息栏只有 190~280dp：同步收窄内边距与标题字号，
        // 把行宽留给文字，避免短句被折成多行、撑高整栏。
        final dense = constraints.maxWidth < 240;
        return GlassCard(
          padding: EdgeInsets.all(dense ? 11 : 14),
          // 面板自身只当容器：焦点环由里面的按钮自己画，否则内外会套两圈。
          highlightFocus: false,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ..._coverSection(coverHeight: coverHeight, dense: dense),
                ..._detailSection(description, dense: dense),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 封面 / 名称 / 元信息 / 启动按钮：分栏与窄屏共用。
  List<Widget> _coverSection({
    required double coverHeight,
    bool dense = false,
  }) {
    final cover = _coverPath;
    return [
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
      SizedBox(height: dense ? 9 : 12),
      SizedBox(
        width: double.infinity,
        child: Text(
          _game.name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: dense ? 14 : 15.5,
            fontWeight: FontWeight.w700,
            height: 1.25,
          ),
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
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.2,
            ),
          ),
        ),
      ],
      SizedBox(height: dense ? 8 : 10),
      _actionRow(),
    ];
  }

  /// 简介（本地存档时间卡片已移除：同步时间改在信息栏的云同步按钮里）。
  List<Widget> _detailSection(String description, {bool dense = false}) {
    if (description.isEmpty) return const <Widget>[];
    return [
      SizedBox(height: dense ? 12 : 16),
      Text(
        '游戏简介',
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: dense ? 12.5 : 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 6),
      SelectableText(
        description,
        style: TextStyle(
          color: AppTheme.textSecondary,
          fontSize: dense ? 12.5 : 13,
          height: 1.65,
        ),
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
    final key = '${_platform.directory}/${_game.file}';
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
                Icon(
                  failed ? Icons.error_outline : Icons.download,
                  size: 15,
                  color: failed ? AppTheme.danger : AppTheme.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: failed ? AppTheme.danger : AppTheme.textPrimary,
                      fontSize: 12,
                    ),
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
                valueColor: AlwaysStoppedAnimation<Color>(AppTheme.accent),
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

  /// 媒体区自己的焦点节点：手柄要在「信息栏」和「媒体资源」之间来回走，
  /// 所以这里必须是一个可聚焦节点，而不是只能摸的 PageView。
  final FocusNode _focusNode = FocusNode(debugLabel: 'media-carousel');

  /// 翻页箭头不参与手柄遍历，避免方向键停在两个小箭头上。
  final FocusNode _arrowFocus = FocusNode(
    debugLabel: 'media-arrow',
    skipTraversal: true,
    canRequestFocus: false,
  );
  int _index = 0;

  @override
  void dispose() {
    _arrowFocus.dispose();
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 手柄：左右翻页，A 看大图。
  ///
  /// 翻到头之后不再吃掉左右键，把它交还给焦点遍历，
  /// 这样从媒体区还能继续走到左侧信息栏或顶栏。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bindings = GamepadBindingService.instance.bindings;
    final key = event.logicalKey;
    final prev =
        key == bindings.keyOf(GamepadAction.prevGame) ||
        key == LogicalKeyboardKey.arrowLeft;
    final next =
        key == bindings.keyOf(GamepadAction.nextGame) ||
        key == LogicalKeyboardKey.arrowRight;
    if (prev || next) {
      if (widget.items.length <= 1) return KeyEventResult.ignored;
      final target = prev ? _index - 1 : _index + 1;
      if (target < 0 || target >= widget.items.length) {
        return KeyEventResult.ignored;
      }
      _jump(prev ? -1 : 1);
      return KeyEventResult.handled;
    }
    final open =
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.gameButtonA;
    if (open) {
      if (widget.items.isEmpty) return KeyEventResult.ignored;
      _openViewer(widget.items[_index.clamp(0, widget.items.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 全屏查看当前媒体：手柄 A 打开，A / B / 点击任意处关闭。
  void _openViewer(_MediaItem item) {
    if (item.isVideo) return;
    showGamepadDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.9),
      builder: (_) => _MediaViewer(item: item),
    );
  }

  @override
  void didUpdateWidget(covariant _MediaCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.items, widget.items)) return;

    // 条目被删除后重新解析列表：优先停留在原来那一项（按路径匹配），
    // 否则把页码夹回合法范围，避免停在已被删除的项上。
    final oldPath = _index < oldWidget.items.length
        ? oldWidget.items[_index].path
        : null;
    var next = oldPath == null
        ? -1
        : widget.items.indexWhere((it) => it.path == oldPath);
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
              Icon(
                Icons.photo_library_outlined,
                size: 42,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                '暂无媒体资源',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              ),
              const SizedBox(height: 6),
              Text(
                '点击右上角编辑按钮可搜刮 Logo、卡带盒、卡带、全家福等资源。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 不再额外占用底部空间放页码标志点：资源区直接铺满，与右侧简介区等高。
    return FocusGlow(
      radius: 14,
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        child: Stack(
          children: [
            PageView.builder(
              controller: _controller,
              itemCount: widget.items.length,
              onPageChanged: (i) => _index = i,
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
                left: 0,
                top: 0,
                bottom: 0,
                child: Center(child: _arrow(Icons.chevron_left, -1)),
              ),
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                child: Center(child: _arrow(Icons.chevron_right, 1)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 左右翻页箭头：无底色的小箭头，低透明度，需要时才被注意到。
  Widget _arrow(IconData icon, int delta) {
    return IconButton(
      tooltip: delta > 0 ? '下一张' : '上一张',
      // 箭头只服务手指：手柄翻页由媒体区的焦点节点统一处理，
      // 否则方向键会先落在这两个小箭头上，看起来像「卡住」。
      focusNode: _arrowFocus,
      iconSize: 18,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 26, height: 44),
      color: AppTheme.textSecondary.withValues(alpha: 0.38),
      highlightColor: AppTheme.accent.withValues(alpha: 0.08),
      splashColor: Colors.transparent,
      icon: Icon(icon),
      onPressed: () => _jump(delta),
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
                          child: Icon(
                            Icons.broken_image_outlined,
                            size: 32,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                item.label,
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
              ),
              const SizedBox(width: 8),
              Text(
                '${index + 1} / $total',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 媒体全屏查看：手柄 A / B、Esc 或点击任意处关闭。
class _MediaViewer extends StatelessWidget {
  const _MediaViewer({required this.item});

  final _MediaItem item;

  KeyEventResult _onKey(BuildContext context, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bindings = GamepadBindingService.instance.bindings;
    final key = event.logicalKey;
    final close =
        key == bindings.keyOf(GamepadAction.back) ||
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.gameButtonB ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select;
    if (!close) return KeyEventResult.ignored;
    Navigator.of(context).maybePop();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) => _onKey(context, event),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        child: Center(
          child: InteractiveViewer(
            maxScale: 4,
            child: DecodedFileImage(
              item.path,
              displayWidth: MediaQuery.sizeOf(context).width,
              displayHeight: MediaQuery.sizeOf(context).height,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Icon(
                Icons.broken_image_outlined,
                size: 48,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶栏统计项与「通关标记」按钮的统一高度。
///
/// 两者高度不一致会让整行统计高低不齐，这里抽成常量统一约束。
const double kDetailHeaderChipHeight = 34;

/// 信息栏操作行的按钮高度（开始游戏 / 收藏 / 同步）。
///
/// 三个按钮统一规格，主次只靠颜色区分：开始游戏是强调色实心底，收藏与
/// 同步是次要底色。
const double kDetailActionHeight = 40;

/// 详情页溢出菜单中的操作。
///
/// 存档同步已提到顶栏图标按钮；「复制启动诊断」移到
/// 设置 → 高级 → 启动诊断，可对最近启动过的游戏复制诊断信息。
enum _DetailAction { binding, edit }

/// 标题行右侧的一项统计：图标 + 紧凑数值，完整说明放在 Tooltip 里。
class _HeaderStat extends StatelessWidget {
  const _HeaderStat({
    required this.icon,
    required this.value,
    required this.tooltip,
    this.overImage = false,
  });

  final IconData icon;
  final String value;
  final String tooltip;

  /// 同人图铺底时用白字 + 半透明深色药丸底，避免和背景糊在一起。
  final bool overImage;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: overImage ? Colors.white : AppTheme.accent),
        const SizedBox(width: 4),
        Text(
          value,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: TextStyle(
            color: overImage ? Colors.white : AppTheme.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            shadows: overImage
                ? const <Shadow>[
                    Shadow(color: Color(0x99000000), blurRadius: 6),
                  ]
                : null,
          ),
        ),
      ],
    );
    return Tooltip(
      message: tooltip,
      child: Container(
        // 与右侧「通关标记」按钮共用同一高度，顶栏四项统计不再高低不齐。
        height: kDetailHeaderChipHeight,
        alignment: Alignment.center,
        padding: EdgeInsets.symmetric(horizontal: overImage ? 7 : 2),
        decoration: overImage
            ? BoxDecoration(
                color: Colors.black.withValues(alpha: 0.34),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
              )
            : null,
        child: content,
      ),
    );
  }
}
