import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/library.dart';
import '../models/resource_fields.dart';
import '../models/scrape_options.dart';
import '../services/background_scrape_service.dart';
import '../services/library_service.dart';
import '../services/preferences_service.dart';
import '../services/screenscraper_service.dart';
import '../services/staging_store.dart';
import '../services/toml_service.dart';
import '../services/translation_service.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_toast.dart';
import '../widgets/permission_dialog.dart';
import '../widgets/toml_live_panel.dart';
import '../widgets/video_preview.dart';
import 'file_browser_screen.dart';

/// 各区表头按钮（排序 / 全部删除 / 搜刮暂存 / Toml）统一样式。
const ButtonStyle _headerButtonStyle = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(0, 26)),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
  visualDensity: VisualDensity.compact,
  textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 11)),
);

/// 编辑模式工作区：对绑定库中当前平台的游戏做「搜刮 / savedeck.toml 维护」。
///
/// 布局（三区各自一行表头，统一高度与按钮样式，首张卡片顶部对齐）：
/// - 游戏卡片列（最左，平台栏由外壳提供）：表头「平台名 + 拼音排序 +
///   新增游戏」，下方竖排**正方形**封面卡片，长方形图片居中裁剪缩放保证
///   大小统一，游戏名浮在图片底部居中，点击选中；
/// - 媒体列：表头「游戏名 + 全部删除（靠右贴边）」，下方每种媒体资源一张
///   卡片（图片直接预览、视频内嵌小窗自动播放，点击卡片弹出放大查看 /
///   全屏播放），行尾带搜刮与删除按钮；
/// - 信息列：表头「搜刮暂存 + Toml」按钮，下方基本信息逐条独立卡片
///   （名称 / ROM / 开发商 / 发售日期 / 平台排序 / 简介），点击即可编辑并
///   立即写回 TOML；简介在编辑弹窗内翻译（结果回填可修改）；暂存候选后
///   按钮文字显示候选名，之后单独搜刮任一资源直接按暂存条目下载
///   （长按按钮清除暂存）。
///
/// 搜刮写回后按 ROM 路径重新解析选中项，界面即时显示最新内容，
/// 无需退出游戏再进入。
class EditWorkspace extends StatefulWidget {
  const EditWorkspace({
    super.key,
    required this.platform,
    this.filter = '',
    this.initialGameKey,
    this.onGameSelected,
    this.onSortByPinyin,
    this.onScrapeEnqueued,
  });

  final PlatformLibrary platform;

  /// 顶栏搜索词，过滤游戏列表。
  final String filter;

  /// 冷启动 / 模式切换时优先恢复选中的游戏键（uuid，退回 ROM 文件名）。
  final String? initialGameKey;

  /// 选中游戏变化时回调（外壳据此记录离开位置，供下次恢复）。
  final void Function(GameEntry? game)? onGameSelected;

  /// 按游戏名拼音首字母排序（按钮已从顶栏移到游戏卡片区域，与游戏名同行）。
  final VoidCallback? onSortByPinyin;

  /// 入队搜刮任务后的回调（外壳可提示任务中心）。
  final VoidCallback? onScrapeEnqueued;

  @override
  State<EditWorkspace> createState() => _EditWorkspaceState();
}

/// 工具列一行对应的一种媒体资源。
class _ResourceSpec {
  const _ResourceSpec(this.field, this.icon, this.pick, this.assign);

  /// 搜刮字段标识（[ResourceFields]）。
  final String field;

  /// 展示名：与详情页轮播一致的中文字段名。
  String get label => ResourceFields.labelOf(field);

  final IconData icon;
  final String? Function(GameEntry game) pick;

  /// 写回字段（删除资源时传 null 清空）。
  final void Function(GameEntry game, String? value) assign;
}

/// 展示名与详情页轮播共用同一套 [ResourceFields.labels]，一一对应。
final List<_ResourceSpec> _resourceSpecs = <_ResourceSpec>[
  _ResourceSpec(
    ResourceFields.cover,
    Icons.image_outlined,
    (g) => g.cover,
    (g, v) => g.cover = v,
  ),
  _ResourceSpec(
    ResourceFields.video,
    Icons.play_circle_outline,
    (g) => g.video,
    (g, v) => g.video = v,
  ),
  _ResourceSpec(
    'box-3D',
    Icons.view_in_ar_outlined,
    (g) => g.box3D,
    (g, v) => g.box3D = v,
  ),
  _ResourceSpec(
    'box-texture',
    Icons.filter_frames_outlined,
    (g) => g.boxTexture,
    (g, v) => g.boxTexture = v,
  ),
  _ResourceSpec(
    'support-2D',
    Icons.sports_esports_outlined,
    (g) => g.support2D,
    (g, v) => g.support2D = v,
  ),
  _ResourceSpec(
    'wheel',
    Icons.radio_button_unchecked,
    (g) => g.wheel,
    (g, v) => g.wheel = v,
  ),
  _ResourceSpec(
    'fanart',
    Icons.wallpaper,
    (g) => g.fanart,
    (g, v) => g.fanart = v,
  ),
  _ResourceSpec(
    'mixrbv',
    Icons.auto_awesome_mosaic_outlined,
    (g) => g.mixrbv,
    (g, v) => g.mixrbv = v,
  ),
];

class _EditWorkspaceState extends State<EditWorkspace> {
  GameEntry? _selected;
  bool _tomlOverlayOpen = false;

  /// 已暂存的搜刮候选（优先用 id 作键，改名 / 改 ROM 文件名后不丢失）。
  final Map<String, ScrapeCandidate> _staged = <String, ScrapeCandidate>{};

  /// 暂存键：优先用稳定的 id，没有 id 的老数据退回 ROM 文件名。
  static String _keyFor(GameEntry game) {
    final id = game.id;
    if (id != null && id.isNotEmpty) return id;
    return game.file;
  }

  /// 当前选中游戏：始终从库数据重新解析。
  ///
  /// 搜刮写回是「替换列表元素」而不是改原对象，改名还会换掉 ROM 文件名，
  /// 因此先按 id 匹配、再退回 ROM 文件名，重新解析后界面立即显示最新字段
  /// （封面 / 资源路径 / 改名后的文件名），无需退出再进入。
  GameEntry? get _current {
    final sel = _selected;
    if (sel == null) return null;
    final id = sel.id;
    if (id != null && id.isNotEmpty) {
      for (final g in widget.platform.games) {
        if (g.id == id) return g;
      }
    }
    for (final g in widget.platform.games) {
      if (g.file == sel.file) return g;
    }
    return sel;
  }

  @override
  void initState() {
    super.initState();
    BackgroundScrapeService.instance.addListener(_onScrapeTick);
    StagingStore.revision.addListener(_onStagingCleared);
    _select(_resolveInitialGame());
    // 载入本地持久化的暂存候选（开关关闭时文件已被清空，返回空表）。
    unawaited(_loadPersistedStaged());
  }

  /// 设置页一键删除全部暂存（或关闭持久化开关）后同步内存表。
  void _onStagingCleared() {
    if (!mounted) return;
    setState(_staged.clear);
  }

  /// 初始选中：优先恢复外壳传入的游戏键，否则退回列表首个。
  GameEntry? _resolveInitialGame() {
    final key = widget.initialGameKey;
    if (key != null && key.isNotEmpty) {
      for (final g in _visibleGames) {
        if (_keyFor(g) == key || g.file == key) return g;
      }
    }
    return _visibleGames.isEmpty ? null : _visibleGames.first;
  }

  /// 冷启动 / 切换平台后把持久化暂存合并进内存表。
  Future<void> _loadPersistedStaged() async {
    final persisted = await StagingStore.loadAll();
    if (!mounted || persisted.isEmpty) return;
    setState(() {
      // 内存里已有的（本次会话刚暂存）优先，持久化只补齐缺失项。
      for (final e in persisted.entries) {
        _staged.putIfAbsent(e.key, () => e.value);
      }
    });
  }

  @override
  void dispose() {
    BackgroundScrapeService.instance.removeListener(_onScrapeTick);
    StagingStore.revision.removeListener(_onStagingCleared);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant EditWorkspace old) {
    super.didUpdateWidget(old);
    if (old.platform.directory != widget.platform.directory) {
      _select(_visibleGames.isEmpty ? null : _visibleGames.first);
    } else if (_selected != null &&
        !widget.platform.games.any(
          (g) => _keyFor(g) == _keyFor(_selected!) || g.file == _selected!.file,
        )) {
      _select(_visibleGames.isEmpty ? null : _visibleGames.first);
    }
  }

  /// 搜刮写回字段后原地刷新（不重建选中项，保持浏览位置）。
  void _onScrapeTick() {
    if (mounted) setState(() {});
  }

  List<GameEntry> get _visibleGames {
    final query = widget.filter.trim().toLowerCase();
    final games = widget.platform.games;
    if (query.isEmpty) return games;
    return games
        .where(
          (g) =>
              g.name.toLowerCase().contains(query) ||
              g.file.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  void _select(GameEntry? game) {
    _selected = game;
  }

  /// 用户主动选中：记录并上报外壳（外壳仅写偏好，不触发 setState，安全）。
  void _selectByUser(GameEntry? game) {
    _select(game);
    widget.onGameSelected?.call(game);
  }

  // ---------------------------------------------------------------- 操作

  /// 单字段编辑写盘后就地刷新。
  void _savedField() {
    if (mounted) setState(() {});
  }

  /// 只搜刮一种媒体资源字段。
  ///
  /// 该游戏已暂存候选时直接按候选下载（不再按名称搜索）；
  /// 未暂存则回退到自动匹配（按游戏名搜索）。
  void _scrapeField(GameEntry game, _ResourceSpec spec) {
    final options = ScrapeOptions.of(<String>[spec.field]);
    final staged = _staged[_keyFor(game)];
    if (staged != null) {
      BackgroundScrapeService.instance.enqueueCandidate(
        platform: widget.platform,
        game: game,
        candidate: staged,
        options: options,
        systemId: PlatformCatalog.ssIdFor(widget.platform.platform),
        // 只补单个资源，不动游戏名。
        renameGame: false,
      );
      widget.onScrapeEnqueued?.call();
      AppToast.show(
        context,
        '按暂存条目「${staged.name}」搜刮${spec.label}',
        icon: Icons.push_pin_outlined,
      );
      return;
    }
    BackgroundScrapeService.instance.enqueue(<ScrapeJob>[
      ScrapeJob(platform: widget.platform, game: game, options: options),
    ]);
    widget.onScrapeEnqueued?.call();
    AppToast.show(
      context,
      '已加入搜刮队列：${game.name} · ${spec.label}',
      icon: Icons.image_search_outlined,
    );
  }

  /// 搜索并暂存候选；选定后写回 [GameEntry] 的资源字段以外不动盘。
  Future<void> _stageCandidate(GameEntry game) async {
    final candidate = await _StagingDialog.show(
      context,
      platform: widget.platform,
      initialQuery: game.name,
    );
    if (!mounted || candidate == null) return;
    final key = _keyFor(game);
    setState(() => _staged[key] = candidate);
    unawaited(StagingStore.save(key, candidate));
    AppToast.show(
      context,
      '已暂存「${candidate.name}」，'
      '后续单独搜刮资源将直接使用该条目',
      icon: Icons.push_pin_outlined,
    );
    // 选定暂存条目后自动补拉完整详情：开发商 / 发售日期 / 简介写回并保存。
    unawaited(_applyStagedInfo(game, candidate));
  }

  /// 用暂存候选的完整详情回填游戏的开发商、发售日期与简介并保存 TOML。
  ///
  /// 搜索接口只返回部分字段，这里通过 `jeuInfos.php` 补拉详情；补拉失败时
  /// 退回搜索接口已有的字段，不影响暂存本身。
  Future<void> _applyStagedInfo(
    GameEntry game,
    ScrapeCandidate candidate,
  ) async {
    var detail = candidate;
    if (!candidate.detailed) {
      try {
        final service = await ScreenscraperService.fromSettings();
        final fetched = await service.fetchByGameId(
          candidate.gameId,
          systemId: PlatformCatalog.ssIdFor(widget.platform.platform),
        );
        if (fetched != null) detail = fetched;
      } catch (_) {
        // 补拉失败退回搜索接口字段。
      }
    }
    if (!mounted) return;
    final developer = detail.developer?.trim() ?? '';
    final releaseDate = detail.releaseDate?.trim() ?? '';
    final description = detail.description?.trim() ?? '';
    if (developer.isEmpty && releaseDate.isEmpty && description.isEmpty) {
      AppToast.show(
        context,
        '未获取到「${candidate.name}」的开发商 / 发售日期 / 简介',
        icon: Icons.info_outline,
      );
      return;
    }
    // 列表元素可能在刷新后被替换，按 key 重新解析目标游戏。
    final target = widget.platform.games.firstWhere(
      (g) => _keyFor(g) == _keyFor(game),
      orElse: () => game,
    );
    if (developer.isNotEmpty) target.developer = developer;
    if (releaseDate.isNotEmpty) target.releaseDate = releaseDate;
    if (description.isNotEmpty) target.description = description;
    // 暂存槽同步升级为完整详情候选，后续资源搜刮直接复用。
    final stagedKey = _keyFor(target);
    _staged[stagedKey] = detail;
    unawaited(StagingStore.save(stagedKey, detail));
    try {
      await TomlService.save(widget.platform);
    } catch (e) {
      if (!mounted) return;
      AppToast.show(context, '信息保存失败：$e', icon: Icons.error_outline);
      return;
    }
    if (!mounted) return;
    setState(() {});
    AppToast.show(
      context,
      '已自动获取并保存：开发商 / 发售日期 / 简介',
      icon: Icons.auto_awesome,
    );
  }

  void _clearStaged(GameEntry game) {
    final key = _keyFor(game);
    setState(() => _staged.remove(key));
    unawaited(StagingStore.remove(key));
  }

  /// 新增游戏：选择 ROM 复制进平台目录并登记到 savedeck.toml，
  /// 流程与设置 → 游戏库管理中的「导入 ROM」一致。
  Future<void> _addRom() async {
    final access = await ensureStorageAccessPrompt(
      context,
      isMounted: () => mounted,
    );
    if (!mounted || access != StorageAccessPrompt.granted) return;
    final romPath = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: widget.platform.directory,
          mode: FileBrowserMode.file,
          title: '选择要新增的 ROM',
          extensions: LibraryService.romExtensions,
        ),
      ),
    );
    if (romPath == null || !mounted) return;
    final platform = widget.platform;
    try {
      final relative = await LibraryService.copyRomToPlatform(
        romPath,
        platform,
      );
      if (platform.games.any((game) => game.file == relative)) {
        if (mounted) {
          AppToast.show(
            context,
            '该平台已存在此 ROM，无需重复添加',
            icon: Icons.info_outline,
          );
        }
        return;
      }
      final generateId = await PreferencesService.autoId;
      platform.games.add(
        GameEntry(
          name: LibraryService.gameNameFromRom(romPath),
          file: relative,
          id: generateId ? LibraryService.newId() : null,
        ),
      );
      await TomlService.save(platform);
      if (!mounted) return;
      setState(() {});
      AppToast.show(context, '已新增 ${p.basename(romPath)}', icon: Icons.check);
    } catch (e) {
      if (mounted) {
        AppToast.show(context, '新增失败：$e', icon: Icons.error_outline);
      }
    }
  }

  /// 危险操作二次确认弹窗。
  Future<bool> _confirmDanger({
    required String title,
    required String message,
    String confirmLabel = '删除',
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 380,
          child: Text(
            message,
            style: const TextStyle(fontSize: 13, height: 1.5),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 删除资源对应的磁盘文件（不存在 / 失败静默忽略，字段照常清空）。
  void _deleteResourceFile(GameEntry game, _ResourceSpec spec) {
    final rel = spec.pick(game);
    if (rel == null || rel.isEmpty) return;
    final full = p.isAbsolute(rel)
        ? rel
        : p.join(widget.platform.directory, rel);
    try {
      final file = File(full);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }

  /// 删除单项媒体资源：磁盘文件 + TOML 字段，二次确认后执行。
  Future<void> _deleteResource(GameEntry game, _ResourceSpec spec) async {
    final confirmed = await _confirmDanger(
      title: '删除${spec.label}',
      message:
          '将删除「${game.name}」的${spec.label}及其磁盘文件，'
          '并清空 savedeck.toml 对应字段。此操作不可撤销。',
    );
    if (!confirmed || !mounted) return;
    _deleteResourceFile(game, spec);
    spec.assign(game, null);
    await TomlService.save(widget.platform);
    _savedField();
    if (mounted) {
      AppToast.show(context, '已删除${spec.label}', icon: Icons.delete_outline);
    }
  }

  /// 删除该游戏的全部媒体资源，二次确认后执行。
  Future<void> _deleteAllResources(GameEntry game) async {
    final held = _resourceSpecs.where((spec) {
      final v = spec.pick(game);
      return v != null && v.isNotEmpty;
    }).toList();
    if (held.isEmpty) {
      AppToast.show(context, '该游戏没有已获取的媒体资源', icon: Icons.info_outline);
      return;
    }
    final confirmed = await _confirmDanger(
      title: '删除全部媒体资源',
      message:
          '将删除「${game.name}」的 ${held.length} 项媒体资源'
          '（${held.map((e) => e.label).join('、')}），包含磁盘文件，'
          '并清空 savedeck.toml 对应字段。此操作不可撤销。',
      confirmLabel: '全部删除',
    );
    if (!confirmed || !mounted) return;
    for (final spec in held) {
      _deleteResourceFile(game, spec);
      spec.assign(game, null);
    }
    await TomlService.save(widget.platform);
    _savedField();
    if (mounted) {
      AppToast.show(
        context,
        '已删除全部媒体资源（${held.length} 项）',
        icon: Icons.delete_outline,
      );
    }
  }

  /// 点击资源卡片：图片弹出放大查看，视频弹出全屏播放。
  void _showMediaPreview({
    required String path,
    required bool isVideo,
    required String label,
  }) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) =>
          _MediaPreviewDialog(path: path, isVideo: isVideo, label: label),
    );
  }

  // ---------------------------------------------------------------- 布局

  @override
  Widget build(BuildContext context) {
    final games = _visibleGames;
    final game = _current;
    // 正方形小卡片：列宽即卡片边长，比旧 3:4 竖卡明显收窄。
    final cardWidth = MediaQuery.sizeOf(context).width < 760 ? 112.0 : 140.0;
    return Stack(
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              width: cardWidth,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _GameCardColumn(
                  platform: widget.platform,
                  games: games,
                  selected: game,
                  onSelect: (g) => setState(() => _selectByUser(g)),
                  onSort: widget.onSortByPinyin,
                  onAddRom: _addRom,
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: _ToolColumn(
                key: ValueKey('${widget.platform.directory}/${game?.file}'),
                platform: widget.platform,
                game: game,
                staged: game == null ? null : _staged[_keyFor(game)],
                onScrapeField: _scrapeField,
                onSavedField: _savedField,
                onDeleteField: _deleteResource,
                onDeleteAll: _deleteAllResources,
                onStage: game == null ? null : () => _stageCandidate(game),
                onClearStaged: game == null ? null : () => _clearStaged(game),
                onPreview: _showMediaPreview,
                onOpenToml: () => setState(() => _tomlOverlayOpen = true),
              ),
            ),
          ],
        ),
        if (_tomlOverlayOpen)
          _TomlOverlay(
            platform: widget.platform,
            game: game,
            onClose: () => setState(() => _tomlOverlayOpen = false),
          ),
      ],
    );
  }
}

/// 游戏卡片列：窄向竖排卡片（封面 + 名称），搜刮进度提示已迁移至顶栏。
///
/// 有状态：冷启动或从展示视图切回编辑视图时，首次构建即把选中的
/// 游戏卡片滚动到可视区中部（卡片是等高的正方形缩略图，可直接按
/// 索引算出偏移量，无需逐项 GlobalKey）。
class _GameCardColumn extends StatefulWidget {
  const _GameCardColumn({
    required this.platform,
    required this.games,
    required this.selected,
    required this.onSelect,
    required this.onSort,
    required this.onAddRom,
  });

  final PlatformLibrary platform;
  final List<GameEntry> games;
  final GameEntry? selected;
  final ValueChanged<GameEntry> onSelect;
  final VoidCallback? onSort;
  final VoidCallback? onAddRom;

  @override
  State<_GameCardColumn> createState() => _GameCardColumnState();
}

class _GameCardColumnState extends State<_GameCardColumn> {
  ScrollController? _scrollController;

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  /// 选中卡片在列表中的下标；未选中或找不到返回 -1。
  int get _selectedIndex {
    final games = widget.games;
    final selected = widget.selected;
    if (selected == null || games.isEmpty) return -1;
    for (var i = 0; i < games.length; i++) {
      if (games[i] == selected || identical(games[i], selected)) return i;
    }
    return -1;
  }

  /// 首次构建时按选中下标计算初始偏移，让卡片大致居中。
  double _initialOffset(double itemExtent, double viewportHeight) {
    final index = _selectedIndex;
    if (index <= 0) return 0;
    final games = widget.games;
    final offset = 6 + index * itemExtent - (viewportHeight - itemExtent) / 2;
    if (offset <= 0) return 0;
    final max = 6 + games.length * itemExtent + 4 - viewportHeight;
    return max <= 0 ? 0 : (offset > max ? max : offset);
  }

  @override
  Widget build(BuildContext context) {
    final games = widget.games;
    final selected = widget.selected;
    final platform = widget.platform;
    final onSelect = widget.onSelect;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 表头行：平台名 + 拼音排序 + 新增游戏，只占一行，与其它表头等高。
        // 高度压到 30：表头只做标识，把纵向空间尽量留给下方卡片。
        SizedBox(
          height: 30,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 0, 0),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    platform.platform,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                if (!platform.hasToml) ...<Widget>[
                  Tooltip(
                    message: '该目录还没有 ${TomlService.fileName}，写盘后创建',
                    child: Icon(
                      Icons.warning_amber_rounded,
                      size: 13,
                      color: AppTheme.warning,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                // 拼音排序：写 sort 字段并保存 TOML。
                Tooltip(
                  message: '按游戏名拼音首字母排序并写入 sort 字段',
                  child: OutlinedButton(
                    onPressed: widget.onSort,
                    style: _headerButtonStyle,
                    child: Icon(Icons.sort_by_alpha, size: 13),
                  ),
                ),
                const SizedBox(width: 4),
                // 新增游戏：选择 ROM 加入本平台。
                Tooltip(
                  message: '选择游戏 ROM 加入本平台',
                  child: OutlinedButton(
                    onPressed: widget.onAddRom,
                    style: _headerButtonStyle,
                    child: Icon(Icons.add, size: 13),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: games.isEmpty
              ? Center(
                  child: Text(
                    '没有匹配的游戏',
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    // 卡片为正方形（边长 = 列宽 - 左右内边距 16），
                    // 加上上下各 3 的间隙即等高的 itemExtent。
                    final itemExtent = constraints.maxWidth - 10;
                    // 仅首次构建时定位到选中卡片，之后由用户自由滚动。
                    _scrollController ??= ScrollController(
                      initialScrollOffset: _initialOffset(
                        itemExtent,
                        constraints.maxHeight,
                      ),
                    );
                    return ListView.builder(
                      controller: _scrollController,
                      itemExtent: itemExtent,
                      // 顶部留白与媒体 / 信息列内容起点一致（40 表头 + 6 间距）。
                      padding: const EdgeInsets.only(top: 6, bottom: 4),
                      itemCount: games.length,
                      itemBuilder: (context, i) {
                        final game = games[i];
                        return _GameCard(
                          platform: platform,
                          game: game,
                          selected: game == selected,
                          onTap: () => onSelect(game),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// 正方形游戏卡片：封面铺满（长方形图居中裁剪缩放），游戏名浮在图片
/// 底部居中，无其它信息与按钮。
class _GameCard extends StatelessWidget {
  const _GameCard({
    required this.platform,
    required this.game,
    required this.selected,
    required this.onTap,
  });

  final PlatformLibrary platform;
  final GameEntry game;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cover = game.cover;
    final coverPath = (cover == null || cover.isEmpty)
        ? null
        : p.isAbsolute(cover)
        ? cover
        : p.join(platform.directory, cover);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 3, 8, 3),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppTheme.accent : AppTheme.border,
            width: selected ? 1.6 : 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.12)
              : AppTheme.surface.withValues(alpha: 0.45),
          child: InkWell(
            onTap: onTap,
            child: AspectRatio(
              aspectRatio: 1,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  coverPath == null
                      ? Container(
                          color: AppTheme.surface,
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.videogame_asset_outlined,
                            size: 26,
                            color: AppTheme.textSecondary,
                          ),
                        )
                      : Image.file(
                          File(coverPath),
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: AppTheme.surface,
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.broken_image_outlined,
                              size: 26,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                  // 游戏名浮在图片上：底部渐变压暗，文字居中白字保证可读。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Colors.black.withValues(alpha: 0),
                            Colors.black.withValues(alpha: 0.72),
                          ],
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(6, 12, 6, 5),
                        child: Text(
                          game.name,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 工具列：顶部一行（游戏名 / 元信息 / 操作按钮）+ 左媒体资源卡片、右基本信息两栏。
class _ToolColumn extends StatelessWidget {
  const _ToolColumn({
    super.key,
    required this.platform,
    required this.game,
    required this.staged,
    required this.onScrapeField,
    required this.onSavedField,
    required this.onDeleteField,
    required this.onDeleteAll,
    required this.onStage,
    required this.onClearStaged,
    required this.onPreview,
    required this.onOpenToml,
  });

  final PlatformLibrary platform;
  final GameEntry? game;

  /// 当前游戏已暂存的候选（未暂存为 null）。
  final ScrapeCandidate? staged;

  final void Function(GameEntry game, _ResourceSpec spec) onScrapeField;

  /// 信息卡片单字段编辑写盘后的刷新回调。
  final VoidCallback onSavedField;

  /// 删除单项 / 全部媒体资源（内部均带二次确认）。
  final void Function(GameEntry game, _ResourceSpec spec) onDeleteField;
  final void Function(GameEntry game) onDeleteAll;

  final VoidCallback? onStage;
  final VoidCallback? onClearStaged;
  final void Function({
    required String path,
    required bool isVideo,
    required String label,
  })
  onPreview;
  final VoidCallback onOpenToml;

  @override
  Widget build(BuildContext context) {
    final entry = game;
    if (entry == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.touch_app_outlined,
              size: 40,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(height: 10),
            Text(
              '从左侧列表选择一个游戏',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ],
        ),
      );
    }
    // 窄屏（<860）退回单栏：信息卡挪到资源卡片上方。
    final twoColumn = MediaQuery.sizeOf(context).width >= 860;
    final hasAnyResource = _resourceSpecs.any((spec) {
      final v = spec.pick(entry);
      return v != null && v.isNotEmpty;
    });
    // 各区表头统一 30 高：游戏卡片列 / 媒体列 / 信息列首张卡片顶部对齐。
    // 媒体列表头：游戏名（Expanded 占满按钮之外的整行宽度，尽量显示更长
    // 名称，长按 / 悬停 Tooltip 看全名）+ 全部删除（靠右贴边）。
    final mediaHeader = SizedBox(
      height: 30,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Tooltip(
              message: entry.name,
              child: Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          OutlinedButton.icon(
            onPressed: hasAnyResource ? () => onDeleteAll(entry) : null,
            style: _headerButtonStyle,
            icon: const Icon(Icons.delete_sweep_outlined, size: 13),
            label: const Text('全部删除'),
          ),
        ],
      ),
    );
    // 信息列表头：暂存候选（已暂存时显示候选名，长按清除）+ TOML 内容。
    final stagedName = staged?.name;
    final infoHeader = SizedBox(
      height: 30,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Tooltip(
              message: staged == null
                  ? '搜索并暂存 ScreenScraper 候选'
                  : '已暂存「$stagedName」：点击重新选择，长按清除',
              child: OutlinedButton.icon(
                onPressed: onStage,
                onLongPress: staged == null ? null : onClearStaged,
                style: _headerButtonStyle,
                icon: Icon(
                  staged == null ? Icons.push_pin_outlined : Icons.push_pin,
                  size: 13,
                ),
                // 暂存按钮加长：占满剩余宽度，暂存后显示候选名。
                label: Text(
                  stagedName ?? '搜刮暂存',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          // TOML 按钮缩短：只留「Toml」短文本。
          OutlinedButton.icon(
            onPressed: onOpenToml,
            style: _headerButtonStyle,
            icon: const Icon(Icons.description_outlined, size: 13),
            label: const Text('Toml'),
          ),
        ],
      ),
    );
    final mediaCards = <Widget>[
      for (final spec in _resourceSpecs)
        _MediaToolCard(
          spec: spec,
          game: entry,
          platformDir: platform.directory,
          onScrape: () => onScrapeField(entry, spec),
          onDelete: () => onDeleteField(entry, spec),
          onPreview: onPreview,
        ),
    ];
    final infoColumn = _InfoColumn(
      game: entry,
      platform: platform,
      onSavedField: onSavedField,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: twoColumn
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 左：媒体表头 + 资源卡片（视频内嵌小窗自动播放）。
                Expanded(
                  flex: 7,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      mediaHeader,
                      const SizedBox(height: 6),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.only(bottom: 12, right: 2),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: mediaCards,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // 右：信息表头 + 基本信息卡片。
                SizedBox(
                  width: 260,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      infoHeader,
                      const SizedBox(height: 6),
                      Expanded(child: infoColumn),
                    ],
                  ),
                ),
              ],
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  infoHeader,
                  const SizedBox(height: 6),
                  infoColumn,
                  const SizedBox(height: 10),
                  mediaHeader,
                  const SizedBox(height: 6),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: mediaCards,
                  ),
                ],
              ),
            ),
    );
  }
}

/// 一种媒体资源的展示卡片（不折叠，直接可见）：
/// 左侧预览（图片直接显示 / 视频内嵌小窗自动播放），右侧资源名、存储路径
/// 与单独搜刮按钮。点击预览区弹出放大查看 / 全屏播放。
class _MediaToolCard extends StatelessWidget {
  const _MediaToolCard({
    required this.spec,
    required this.game,
    required this.platformDir,
    required this.onScrape,
    required this.onDelete,
    required this.onPreview,
  });

  final _ResourceSpec spec;
  final GameEntry game;
  final String platformDir;
  final VoidCallback onScrape;
  final VoidCallback onDelete;
  final void Function({
    required String path,
    required bool isVideo,
    required String label,
  })
  onPreview;

  static const Set<String> _videoExts = <String>{
    '.mp4',
    '.webm',
    '.avi',
    '.mov',
    '.mkv',
  };

  @override
  Widget build(BuildContext context) {
    final rel = spec.pick(game);
    final has = rel != null && rel.isNotEmpty;
    final full = has
        ? (p.isAbsolute(rel) ? rel : p.join(platformDir, rel))
        : null;
    final isVideo = has && _videoExts.contains(p.extension(rel).toLowerCase());
    final media = full;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            // 点击卡片 → 图片放大查看 / 视频全屏播放。
            onTap: media == null
                ? null
                : () => onPreview(
                    path: media,
                    isVideo: isVideo,
                    label: spec.label,
                  ),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // 左侧：图片预览（居中裁剪）/ 视频内嵌小窗 / 未获取图标。
                  Tooltip(
                    message: has ? (isVideo ? '点击全屏播放' : '点击放大查看') : '尚未获取该资源',
                    child: Container(
                      width: 92,
                      height: 68,
                      decoration: BoxDecoration(
                        color: AppTheme.background.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: !has
                          ? Center(
                              child: Icon(
                                spec.icon,
                                size: 22,
                                color: AppTheme.textSecondary,
                              ),
                            )
                          : isVideo
                          ? VideoPreview(
                              key: ValueKey(full),
                              path: full,
                              placeholderHeight: 68,
                            )
                          : Image.file(
                              File(media!),
                              width: 92,
                              height: 68,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Center(
                                child: Icon(
                                  Icons.broken_image_outlined,
                                  size: 22,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              spec.icon,
                              size: 14,
                              color: has
                                  ? AppTheme.accent
                                  : AppTheme.textSecondary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              spec.label,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            if (!has) ...<Widget>[
                              const SizedBox(width: 6),
                              Text(
                                '未获取',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ],
                            const Spacer(),
                            // 右侧：单独搜刮该资源（统一尺寸纯图标按钮）。
                            Tooltip(
                              message: '搜刮${spec.label}',
                              child: SizedBox(
                                width: 30,
                                height: 28,
                                child: FilledButton.tonal(
                                  onPressed: onScrape,
                                  style: FilledButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    minimumSize: const Size(30, 28),
                                    maximumSize: const Size(30, 28),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Icon(
                                    Icons.cloud_download_outlined,
                                    size: 15,
                                  ),
                                ),
                              ),
                            ),
                            if (has) ...<Widget>[
                              const SizedBox(width: 4),
                              // 删除该资源（磁盘文件 + TOML 字段，二次确认）。
                              Tooltip(
                                message: '删除${spec.label}',
                                child: SizedBox(
                                  width: 30,
                                  height: 28,
                                  child: FilledButton.tonal(
                                    onPressed: onDelete,
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Colors.redAccent
                                          .withValues(alpha: 0.14),
                                      foregroundColor: Colors.redAccent,
                                      padding: EdgeInsets.zero,
                                      minimumSize: const Size(30, 28),
                                      maximumSize: const Size(30, 28),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    child: const Icon(
                                      Icons.delete_outline,
                                      size: 15,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        // 右侧：资源存储路径。
                        Text(
                          has ? (full ?? '') : '尚未获取该资源，可点击右上角图标单独搜刮',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 右侧基本信息栏：每条信息一张独立卡片，点击即可编辑并立即写回
/// TOML；简介额外支持翻译。底部为候选暂存区。
class _InfoColumn extends StatelessWidget {
  const _InfoColumn({
    required this.game,
    required this.platform,
    required this.onSavedField,
  });

  final GameEntry game;
  final PlatformLibrary platform;
  final VoidCallback onSavedField;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12, left: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _infoCard(
            context,
            label: '游戏名称',
            icon: Icons.badge_outlined,
            value: game.name,
            // 改名需要额外询问是否同步 ROM 文件名 / 媒体目录。
            onOpen: () => _editName(context),
          ),
          _infoCard(
            context,
            label: 'ROM 文件',
            icon: Icons.sd_card_outlined,
            value: p.basename(game.file),
            subtitle: game.file,
            editable: false,
          ),
          _infoCard(
            context,
            label: '开发商',
            icon: Icons.business_outlined,
            value: _or(game.developer),
            onEdit: (v) => game.developer = v.isEmpty ? null : v,
          ),
          _infoCard(
            context,
            label: '发售日期',
            icon: Icons.event_outlined,
            value: _or(game.releaseDate),
            onEdit: (v) => game.releaseDate = v.isEmpty ? null : v,
          ),
          _infoCard(
            context,
            label: '平台排序',
            icon: Icons.format_list_numbered,
            value: _or(game.sort),
            onEdit: (v) => game.sort = v.isEmpty ? null : v,
          ),
          _infoCard(
            context,
            label: '简介',
            icon: Icons.article_outlined,
            value: _or(game.description, empty: '（暂无简介）'),
            multiline: true,
            translatable: true,
            onEdit: (v) => game.description = v.isEmpty ? null : v,
          ),
        ],
      ),
    );
  }

  static String _or(String? value, {String empty = '（未设置）'}) =>
      (value ?? '').trim().isEmpty ? empty : value!.trim();

  /// 单条信息卡片：点击弹出编辑框，保存后立即写回 TOML。
  Widget _infoCard(
    BuildContext context, {
    required String label,
    required IconData icon,
    required String value,
    String? subtitle,
    bool editable = true,
    bool multiline = false,
    bool translatable = false,
    void Function(String value)? onEdit,
    VoidCallback? onOpen,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppTheme.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: !editable
                ? null
                : (onOpen ??
                      () => _editField(
                        context,
                        label: label,
                        value: value,
                        multiline: multiline,
                        translatable: translatable,
                        onEdit: onEdit,
                      )),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(icon, size: 15, color: AppTheme.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          value,
                          maxLines: multiline ? 6 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.45,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                        if (subtitle != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                fontFamily: 'monospace',
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (editable)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.edit_outlined,
                        size: 14,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 弹出编辑框 → 保存字段 → 写盘 → 就地刷新。
  Future<void> _editField(
    BuildContext context, {
    required String label,
    required String value,
    required bool multiline,
    required bool translatable,
    void Function(String value)? onEdit,
  }) async {
    final initial = value.startsWith('（') ? '' : value;
    final result = await _FieldEditDialog.show(
      context,
      label: label,
      initialValue: initial,
      multiline: multiline,
      translatable: translatable,
    );
    if (result == null || !context.mounted) return;
    onEdit?.call(result);
    await TomlService.save(platform);
    onSavedField();
    if (context.mounted) {
      AppToast.show(context, '已保存「$label」', icon: Icons.check);
    }
  }

  /// 改游戏名称：保存前询问是否同步重命名 ROM 文件、媒体目录与资源路径。
  ///
  /// 勾选同步时走 [LibraryService.syncGameName]：ROM 文件改名、`media/<旧名>`
  /// 目录改名，并修正封面 / 视频 / 各资源字段里的路径；不勾选则只改名称。
  Future<void> _editName(BuildContext context) async {
    final result = await _FieldEditDialog.show(
      context,
      label: '游戏名称',
      initialValue: game.name,
      multiline: false,
      translatable: false,
    );
    if (result == null || !context.mounted) return;
    final newName = result.trim();
    if (newName.isEmpty || newName == game.name.trim()) return;
    final sync = await _SyncRenameDialog.show(context, newName: newName);
    if (sync == null || !context.mounted) return;

    try {
      final updated = sync
          ? await LibraryService.syncGameName(platform, game, newName)
          : game.copyWith(name: newName);
      final index = platform.games.indexOf(game);
      if (index >= 0) platform.games[index] = updated;
      await TomlService.save(platform);
      onSavedField();
      if (!context.mounted) return;
      AppToast.show(
        context,
        sync ? '已改名并同步 ROM / 媒体资源' : '已保存「游戏名称」',
        icon: sync ? Icons.drive_file_rename_outline : Icons.check,
      );
    } catch (e) {
      if (context.mounted) {
        AppToast.show(context, '改名失败：$e', icon: Icons.error_outline);
      }
    }
  }
}

/// 改名同步确认：返回 true = 同步重命名 ROM 文件 / 媒体目录 / 资源路径，
/// false = 只改名称，null = 取消。
class _SyncRenameDialog extends StatefulWidget {
  const _SyncRenameDialog({required this.newName});

  final String newName;

  static Future<bool?> show(BuildContext context, {required String newName}) {
    return showDialog<bool>(
      context: context,
      builder: (_) => _SyncRenameDialog(newName: newName),
    );
  }

  @override
  State<_SyncRenameDialog> createState() => _SyncRenameDialogState();
}

class _SyncRenameDialogState extends State<_SyncRenameDialog> {
  bool _sync = true;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('更改游戏名称'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              widget.newName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            CheckboxListTile(
              value: _sync,
              onChanged: (v) => setState(() => _sync = v ?? false),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
              title: Text(
                '同步重命名 ROM 文件、媒体目录与资源路径',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_sync),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 单条信息字段编辑弹窗：文本编辑；[translatable]（简介）额外提供
/// 「翻译」按钮（自动方向：中文 → 英文 / 英文 → 中文），固定在弹窗
/// 左下角，样式大小与取消 / 保存一致；结果直接回填输入框，可继续修改
/// 后再保存；长内容不会溢出弹窗。
///
/// 键盘不默认弹出，点击输入框后才弹；弹出时叠加暗色遮罩聚焦输入。
class _FieldEditDialog extends StatefulWidget {
  const _FieldEditDialog({
    required this.label,
    required this.initialValue,
    required this.multiline,
    required this.translatable,
  });

  final String label;
  final String initialValue;
  final bool multiline;
  final bool translatable;

  static Future<String?> show(
    BuildContext context, {
    required String label,
    required String initialValue,
    required bool multiline,
    required bool translatable,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _FieldEditDialog(
        label: label,
        initialValue: initialValue,
        multiline: multiline,
        translatable: translatable,
      ),
    );
  }

  @override
  State<_FieldEditDialog> createState() => _FieldEditDialogState();
}

class _FieldEditDialogState extends State<_FieldEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );
  bool _translating = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 自动方向翻译：原文含中文 → 英文，否则 → 中文；结果确认后才回填。
  Future<void> _translate() async {
    final source = _controller.text.trim();
    if (source.isEmpty) {
      setState(() => _error = '请先输入要翻译的内容');
      return;
    }
    setState(() {
      _translating = true;
      _error = null;
    });
    try {
      final toEnglish = TranslationService.containsChinese(source);
      final translated = await TranslationService.translate(
        source,
        target: toEnglish
            ? TranslationService.english
            : TranslationService.chinese,
      );
      if (!mounted) return;
      // 翻译结果直接回填输入框，可继续修改后再保存。
      _controller.value = TextEditingValue(
        text: translated,
        selection: TextSelection.collapsed(offset: translated.length),
      );
      setState(() => _translating = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _translating = false;
        _error = '翻译失败：$e';
      });
    }
  }

  void _save() {
    final value = widget.multiline
        ? _controller.text.trim()
        : _controller.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    // 键盘不再默认弹出（点击输入框后才弹）；弹出后叠加暗色遮罩，
    // 除顶部输入框与底部键盘外其余背景压暗，避免干扰输入。
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: KeyboardScrim()),
        AlertDialog(
          title: KeyboardDimmed(child: Text('编辑${widget.label}')),
          content: ConstrainedBox(
            // 长简介不溢出弹窗：整体限高 60% 屏高，内容超出时滚动查看。
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.6,
            ),
            child: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // 聚焦 / 点击后才进入编辑并弹输入法；B / Esc 先收键盘。
                    FocusEditField(
                      controller: _controller,
                      label: widget.label,
                      maxLines: widget.multiline ? 10 : 1,
                      keyboardType: widget.multiline
                          ? TextInputType.multiline
                          : null,
                      onSubmitted: widget.multiline ? null : (_) => _save(),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          _error!,
                          style: const TextStyle(color: Colors.redAccent),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // AlertDialog 的 actions 由 OverflowBar 排版（非 Flex），
          // 直接放 Spacer 会触发「Incorrect use of ParentDataWidget」，
          // 整块按钮区在 release 包里渲染成灰色色块、弹窗看起来一片空白。
          // 因此把这一行包进 Row：Spacer 由 Row 负责，翻译仍固定在最左。
          actions: <Widget>[
            Row(
              children: <Widget>[
                // 翻译按钮固定在弹窗左下角，样式大小与取消 / 保存一致；
                // 结果回填输入框后可继续修改。
                if (widget.translatable)
                  TextButton.icon(
                    onPressed: _translating ? null : _translate,
                    icon: _translating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.translate, size: 15),
                    label: Text(_translating ? '翻译中…' : '翻译'),
                  ),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(onPressed: _save, child: const Text('保存')),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// 资源放大 / 视频播放浮层：图片可双指缩放拖动，视频全屏自动播放。
class _MediaPreviewDialog extends StatelessWidget {
  const _MediaPreviewDialog({
    required this.path,
    required this.isVideo,
    required this.label,
  });

  final String path;
  final bool isVideo;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.black,
      insetPadding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 2),
            child: Row(
              children: <Widget>[
                Icon(
                  isVideo ? Icons.play_circle_outline : Icons.image_outlined,
                  size: 16,
                  color: Colors.white70,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$label · ${p.basename(path)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.white70,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ],
            ),
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: isVideo
                  ? AspectRatio(
                      aspectRatio: 16 / 9,
                      child: VideoPreview(
                        key: ValueKey(path),
                        path: path,
                        placeholderHeight: 300,
                      ),
                    )
                  : InteractiveViewer(
                      maxScale: 8,
                      child: Image.file(
                        File(path),
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Padding(
                          padding: const EdgeInsets.all(40),
                          child: const Icon(
                            Icons.broken_image_outlined,
                            size: 48,
                            color: Colors.white54,
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 候选暂存搜索弹窗：输入名称 → ScreenScraper 搜索 → 选定一条返回。
///
/// 只负责「选定」，不写任何字段；选定结果由调用方暂存，
/// 之后单独搜刮资源直接按该条目下载，免再按名称搜索。
class _StagingDialog extends StatefulWidget {
  const _StagingDialog({required this.platform, required this.initialQuery});

  final PlatformLibrary platform;
  final String initialQuery;

  static Future<ScrapeCandidate?> show(
    BuildContext context, {
    required PlatformLibrary platform,
    required String initialQuery,
  }) {
    return showDialog<ScrapeCandidate>(
      context: context,
      builder: (_) =>
          _StagingDialog(platform: platform, initialQuery: initialQuery),
    );
  }

  @override
  State<_StagingDialog> createState() => _StagingDialogState();
}

class _StagingDialogState extends State<_StagingDialog> {
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );
  List<ScrapeCandidate> _candidates = const <ScrapeCandidate>[];
  bool _busy = false;
  bool _translating = false;
  String? _error;
  bool _searched = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// 只翻译、不搜索：结果直接回填左侧输入框（可继续手改），不再弹二级
  /// 确认框。ScreenScraper 对英文原名命中率显著更高。
  Future<void> _translate() async {
    final query = _query.text.trim();
    if (query.isEmpty || _busy || _translating) return;
    setState(() {
      _translating = true;
      _error = null;
    });
    try {
      final toEnglish = TranslationService.containsChinese(query);
      final translated = await TranslationService.translate(
        query,
        target: toEnglish
            ? TranslationService.english
            : TranslationService.chinese,
      );
      if (!mounted) return;
      final text = translated.trim();
      setState(() {
        _translating = false;
        if (text.isNotEmpty) {
          _query.text = text;
          _query.selection = TextSelection.collapsed(offset: text.length);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _translating = false;
        _error = '翻译失败：$e';
      });
    }
  }

  /// 候选无封面 / 网络图加载失败时的占位块。
  Widget _coverFallback() => Container(
    color: AppTheme.accent.withValues(alpha: 0.12),
    alignment: Alignment.center,
    child: Icon(
      Icons.sports_esports_outlined,
      size: 22,
      color: AppTheme.textSecondary,
    ),
  );

  Future<void> _search() async {
    final query = _query.text.trim();
    if (query.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = await ScreenscraperService.fromSettings();
      final results = await service.searchByName(
        query,
        PlatformCatalog.ssIdFor(widget.platform.platform),
      );
      if (!mounted) return;
      setState(() {
        _candidates = results;
        _searched = true;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '搜索失败：$e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // 弹窗尺寸跟随窗口：掌机横屏（640×360）下也不会撑出屏幕。
    final media = MediaQuery.sizeOf(context);
    final width = (media.width - 96).clamp(300.0, 760.0);
    final height = (media.height - 190).clamp(180.0, 460.0);
    // 窄弹窗里左栏再收窄一点，把宽度留给结果缩略图。
    final leftWidth = width < 470 ? 168.0 : 240.0;
    // 键盘弹出时叠加暗色遮罩，避免背景内容干扰输入（键盘不默认弹出）。
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: KeyboardScrim()),
        AlertDialog(
          title: const KeyboardDimmed(child: Text('搜索并暂存候选')),
          contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          content: SizedBox(
            width: width,
            height: height,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 左：翻译 + 搜索。没有任何说明文字，译文直接回填到输入框里。
                SizedBox(width: leftWidth, child: _leftPane()),
                const SizedBox(width: 10),
                VerticalDivider(width: 1, color: AppTheme.border),
                const SizedBox(width: 10),
                // 右：结果区，缩略图 + 名称，点一下就选定。
                Expanded(child: _rightPane()),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ],
        ),
      ],
    );
  }

  /// 左功能区：名称输入 + 翻译 / 搜索两个按钮（同一行）。
  Widget _leftPane() {
    final disabled = _busy || _translating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FocusEditField(
          controller: _query,
          label: '游戏名称',
          onSubmitted: (_) => _search(),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: disabled ? null : _translate,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(fontSize: 12),
                ),
                icon: _translating
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.translate, size: 14),
                label: const Text('翻译'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed: _busy ? null : _search,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(fontSize: 12),
                ),
                icon: const Icon(Icons.search, size: 14),
                label: const Text('搜索'),
              ),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _error!,
            style: const TextStyle(
              fontSize: 11.5,
              color: Colors.redAccent,
              height: 1.4,
            ),
          ),
        ],
        const Spacer(),
      ],
    );
  }

  /// 右功能区：全部搜索结果的缩略图 + 名称，点击即选定并关闭。
  Widget _rightPane() {
    if (_busy) return const Center(child: CircularProgressIndicator());
    if (!_searched || _candidates.isEmpty) {
      return Center(
        child: Icon(
          _searched ? Icons.search_off : Icons.image_search_outlined,
          size: 34,
          color: AppTheme.textSecondary.withValues(alpha: 0.45),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.only(bottom: 10, right: 2),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 118,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.6,
      ),
      itemCount: _candidates.length,
      itemBuilder: (context, i) {
        final c = _candidates[i];
        final cover = c.coverUrl ?? '';
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => Navigator.of(context).pop(c),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: cover.isEmpty
                      ? _coverFallback()
                      : Image.network(
                          cover,
                          fit: BoxFit.cover,
                          errorBuilder: (context, e, st) => _coverFallback(),
                          loadingBuilder: (context, child, progress) =>
                              progress == null ? child : _coverFallback(),
                        ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                c.name,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// TOML 内容浮层：在工具区内打开完整的 toml 卡片 + 媒体资源列。
class _TomlOverlay extends StatefulWidget {
  const _TomlOverlay({
    required this.platform,
    required this.game,
    required this.onClose,
  });

  final PlatformLibrary platform;
  final GameEntry? game;
  final VoidCallback onClose;

  @override
  State<_TomlOverlay> createState() => _TomlOverlayState();
}

class _TomlOverlayState extends State<_TomlOverlay> {
  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: AppTheme.background.withValues(alpha: 0.96),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
              child: Row(
                children: <Widget>[
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Expanded(
              child: TomlLivePanel(
                platform: widget.platform,
                selectedGame: widget.game,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
