import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/library.dart';
import '../models/play_stats.dart';
import '../services/favorites_service.dart';
import '../services/app_log.dart';
import '../services/library_service.dart';
import '../services/playtime_service.dart';
import '../services/preferences_service.dart';
import '../services/toml_service.dart';
import '../services/version_service.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_error_view.dart';
import '../widgets/app_toast.dart';
import '../widgets/log_viewer.dart';
import '../widgets/decoded_file_image.dart';
import '../widgets/library_carousel.dart';
import '../widgets/permission_dialog.dart';
import '../widgets/side_menu.dart';
import 'account_screen.dart';
import 'career_screen.dart';
import 'cloud_save_screen.dart';
import 'file_browser_screen.dart';
import 'game_detail_screen.dart';
import 'library_edit_screen.dart';
import 'settings_screen.dart';
import 'task_center_screen.dart';

/// 游戏列表排序方式。
enum _SortMode { platform, name, releaseDate, developer, lastPlayed, playTime }

/// 通关状态筛选。
enum _CompletionFilter { all, completed, uncompleted }

/// 搜刮状态筛选（以是否已有封面作为已搜刮的近似判断）。
enum _ScrapeFilter { all, scraped, unscraped }

/// 批量操作。
enum _BatchAction { favorite, unfavorite, complete, uncomplete }

/// 游戏列表的筛选条件集合。
class _GameFilter {
  final bool favoriteOnly;
  final _CompletionFilter completion;
  final _ScrapeFilter scrape;
  final bool playedOnly;

  const _GameFilter({
    this.favoriteOnly = false,
    this.completion = _CompletionFilter.all,
    this.scrape = _ScrapeFilter.all,
    this.playedOnly = false,
  });

  /// 生效中的筛选条件数量，用于在筛选按钮上显示角标。
  int get activeCount =>
      (favoriteOnly ? 1 : 0) +
      (completion != _CompletionFilter.all ? 1 : 0) +
      (scrape != _ScrapeFilter.all ? 1 : 0) +
      (playedOnly ? 1 : 0);

  bool get isActive => activeCount > 0;

  _GameFilter copyWith({
    bool? favoriteOnly,
    _CompletionFilter? completion,
    _ScrapeFilter? scrape,
    bool? playedOnly,
  }) {
    return _GameFilter(
      favoriteOnly: favoriteOnly ?? this.favoriteOnly,
      completion: completion ?? this.completion,
      scrape: scrape ?? this.scrape,
      playedOnly: playedOnly ?? this.playedOnly,
    );
  }
}

/// 游戏库加载状态：`loading` 首次扫描中，`ready` 已有可展示数据，
/// `error` 没有任何数据且扫描失败。
enum _LibraryStatus { loading, ready, error }

class LibraryScreen extends StatefulWidget {
  final String? libraryPath;
  final VoidCallback onReload;
  final ValueChanged<String>? onLibraryChanged;

  const LibraryScreen({
    super.key,
    required this.libraryPath,
    required this.onReload,
    this.onLibraryChanged,
  });

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with WidgetsBindingObserver {
  List<PlatformLibrary> _platforms = <PlatformLibrary>[];
  int _selected = 0;

  /// 显式状态机：loading（首次扫描）→ ready（有可展示数据，含空库）/ error。
  _LibraryStatus _status = _LibraryStatus.loading;
  String? _error;

  /// 加载序号，交错触发时只应用最新一次扫描结果。
  int _loadEpoch = 0;

  /// 静默刷新是否正在进行，避免回前台时重复扫描。
  bool _refreshing = false;

  String? _boundPath;
  int _scannedDirs = 0;

  /// 顶部虚拟分类：`null` 表示当前选中的是真实平台，否则为 `recent` / `favorite`。
  /// 这两个分类始终排在平台标签之前（第一、第二个位置）。
  String? _category;

  /// 两个虚拟分类是否在顶部标签条显示（可在设置中关闭）。
  bool _showRecent = true;
  bool _showFavorite = true;

  /// 游戏列表展示模式：`list` / `grid` / `carousel`。
  String _viewMode = 'grid';

  /// 是否因缺少权限而等待用户从系统设置返回后自动继续选择目录。
  bool _pendingChoose = false;

  /// 本页上一次是否为栈顶可见路由，用于在从设置页等返回时重读界面偏好。
  bool _routeVisible = true;

  /// 当前获得焦点的卡片（手柄 / 键盘导航时更新），手柄 A 优先打开它。
  _CategoryGame? _focusedEntry;

  /// 轮播视图当前居中的页，手柄 A 在轮播模式下打开这一页对应的游戏。
  int _carouselIndex = 0;

  /// 平台标签的定位键，用于切换平台后把选中标签滚动到可视区域中央。
  List<GlobalKey> _tabKeys = <GlobalKey>[];

  /// 各游戏的累计游玩统计（gameKey -> PlayStats），用于卡片角标展示。
  ///
  /// 这里是整个库页（含轮播子组件）唯一的统计来源：轮播不再自行读取，
  /// 避免同一批数据被重复加载两次。
  final Map<String, PlayStats> _statsCache = <String, PlayStats>{};

  /// 统计加载序号，快速连续触发时只应用最新一次结果。
  int _statsEpoch = 0;

  /// 搜索框内容（实时过滤当前平台 / 分类下的游戏）。
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  /// 当前筛选条件与排序方式。
  _GameFilter _filter = const _GameFilter();
  _SortMode _sortMode = _SortMode.platform;
  bool _sortAscending = true;

  /// 批量选择模式：长按卡片进入，点按在选中 / 取消之间切换。
  bool _selecting = false;
  final Set<String> _selectedKeys = <String>{};

  /// 手柄提示策略：auto（检测到手柄才显示）/ always / off。
  String _gamepadHintMode = 'auto';

  /// 是否已经检测到手柄按键；本次会话内用户手动关闭后不再显示。
  bool _gamepadDetected = false;
  bool _gamepadHintDismissed = false;

  /// 手柄（含虚拟手柄映射）会发出的按键；键盘按键不计入。
  ///
  /// 方向键不作为判据：键盘同样会发方向键，且新版 Flutter 已移除
  /// `gameButtonDpad*` 常量，方向键在手柄上会以 arrow 键上报。
  static final Set<LogicalKeyboardKey> _gamepadKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.gameButtonB,
    LogicalKeyboardKey.gameButtonX,
    LogicalKeyboardKey.gameButtonY,
    LogicalKeyboardKey.gameButtonLeft1,
    LogicalKeyboardKey.gameButtonLeft2,
    LogicalKeyboardKey.gameButtonRight1,
    LogicalKeyboardKey.gameButtonRight2,
    LogicalKeyboardKey.gameButtonStart,
    LogicalKeyboardKey.gameButtonSelect,
  };

  /// 当前是否显示底栏手柄提示。
  bool get _shouldShowGamepadHint {
    if (_gamepadHintDismissed) return false;
    switch (_gamepadHintMode) {
      case 'always':
        return true;
      case 'off':
        return false;
      default:
        return _gamepadDetected;
    }
  }

  late final FocusNode _gamepadFocus;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gamepadFocus = FocusNode(debugLabel: 'gamepad');
    PlaytimeService.instance.addListener(_loadStats);
    FavoritesService.instance.addListener(_onFavoritesChanged);
    _loadCategoryVisibility();
    _loadViewMode();
    _loadGamepadHint();
    _load();
  }

  /// 本页重新成为栈顶可见路由（例如从设置页返回）时重读界面偏好。
  ///
  /// 「最近 / 收藏」显隐与视图模式此前只在 initState 读取，若期间因
  /// 目录变更导致本页被重建，重建时读到的是当时的旧值，返回后
  /// `_openSettings` 的补读又因为旧 State 已销毁而跳过，用户就会觉得
  /// 设置改完必须重启才生效。这里以路由可见性变化兜底，任何返回路径都能生效。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.of(context)?.isCurrent ?? true;
    if (visible == _routeVisible) return;
    _routeVisible = visible;
    if (!visible) return;
    _loadCategoryVisibility();
    _loadViewMode();
    _loadGamepadHint();
    // 静默刷新数据，避免返回设置页后整屏闪一次扫描动画。
    _refreshIfAccessible();
  }

  /// 读取「手柄按键提示」策略（设置页可改为自动 / 始终 / 关闭）。
  Future<void> _loadGamepadHint() async {
    final mode = await PreferencesService.gamepadHint;
    if (!mounted || mode == _gamepadHintMode) return;
    setState(() => _gamepadHintMode = mode);
  }

  /// 读取「最近游玩 / 收藏」分类的显隐设置。
  Future<void> _loadCategoryVisibility() async {
    final recent = await PreferencesService.showRecentCategory;
    final favorite = await PreferencesService.showFavoriteCategory;
    if (!mounted) return;
    setState(() {
      _showRecent = recent;
      _showFavorite = favorite;
      // 关闭了当前正在浏览的分类时，回到平台视图。
      if (_category == 'recent' && !recent) _category = null;
      if (_category == 'favorite' && !favorite) _category = null;
    });
  }

  void _onFavoritesChanged() {
    if (mounted) setState(() {});
  }

  /// 读取当前库内全部游戏的累计游玩统计，供网格 / 列表卡片展示时长角标。
  ///
  /// 一次 [PlaytimeService.statsForKeys] 批量取回整库统计，不再逐款串行 await。
  Future<void> _loadStats() async {
    final keys = <String>[
      for (final platform in _platforms)
        for (final game in platform.games)
          PlaytimeService.gameKeyOf(platform, game),
    ];
    if (keys.isEmpty) {
      if (!mounted || _statsCache.isEmpty) return;
      setState(_statsCache.clear);
      return;
    }
    final epoch = ++_statsEpoch;
    final updated = await PlaytimeService.instance.statsForKeys(keys);
    if (!mounted || epoch != _statsEpoch) return;
    setState(() => _statsCache
      ..clear()
      ..addAll(updated));
  }

  int _playSecondsOf(PlatformLibrary platform, GameEntry game) {
    final key = PlaytimeService.gameKeyOf(platform, game);
    return _statsCache[key]?.playSeconds ?? 0;
  }

  /// 收藏分类：聚合所有平台中被收藏的游戏。
  List<_CategoryGame> _favoriteGames() {
    final result = <_CategoryGame>[];
    final keys = FavoritesService.instance.keys;
    for (final platform in _platforms) {
      for (final game in platform.games) {
        final key = FavoritesService.gameKeyOf(platform, game);
        if (keys.contains(key)) result.add(_CategoryGame(platform, game));
      }
    }
    return result;
  }

  /// 最近游玩分类：取有游玩记录的游戏，按最近游玩时间倒序，最多 30 款。
  List<_CategoryGame> _recentGames() {
    final entries = <_CategoryGame>[];
    for (final platform in _platforms) {
      for (final game in platform.games) {
        final key = PlaytimeService.gameKeyOf(platform, game);
        final stats = _statsCache[key];
        if (stats != null && stats.playCount > 0) {
          entries.add(_CategoryGame(platform, game));
        }
      }
    }
    entries.sort((a, b) {
      final ta = _statsCache[PlaytimeService.gameKeyOf(a.platform, a.game)]
              ?.lastPlayedAt
              ?.millisecondsSinceEpoch ??
          0;
      final tb = _statsCache[PlaytimeService.gameKeyOf(b.platform, b.game)]
              ?.lastPlayedAt
              ?.millisecondsSinceEpoch ??
          0;
      return tb.compareTo(ta);
    });
    return entries.take(30).toList();
  }

  Future<void> _loadViewMode() async {
    final mode = await PreferencesService.libraryViewMode;
    if (!mounted) return;
    setState(() => _viewMode = mode);
  }

  Future<void> _setViewMode(String mode) async {
    setState(() {
      _viewMode = mode;
      // 切换布局后旧卡片已销毁，焦点记录随之失效。
      _focusedEntry = null;
      _carouselIndex = 0;
    });
    await PreferencesService.setLibraryViewMode(mode);
  }

  IconData get _viewModeIcon {
    switch (_viewMode) {
      case 'list':
        return Icons.view_list_outlined;
      case 'carousel':
        return Icons.view_carousel_outlined;
      default:
        return Icons.grid_view_outlined;
    }
  }

  // ---------------------------------------------------------------------------
  // 搜索 / 筛选 / 排序
  // ---------------------------------------------------------------------------

  static String _displayName(GameEntry game) =>
      game.name.isEmpty ? game.file : game.name;

  /// 排序方式的中文名。
  String get _sortLabel {
    switch (_sortMode) {
      case _SortMode.platform:
        return '默认顺序';
      case _SortMode.name:
        return '名称';
      case _SortMode.releaseDate:
        return '发售日期';
      case _SortMode.developer:
        return '开发商';
      case _SortMode.lastPlayed:
        return '最近游玩';
      case _SortMode.playTime:
        return '累计时长';
    }
  }

  /// 对一组游戏应用搜索词、筛选条件与排序。
  ///
  /// 网格 / 列表 / 轮播 / 虚拟分类全部走这里，保证四个视图看到同一批结果。
  List<_CategoryGame> _decorateGames(Iterable<_CategoryGame> source) {
    final query = _query.trim().toLowerCase();
    final favoriteKeys = FavoritesService.instance.keys;
    final result = <_CategoryGame>[];

    for (final entry in source) {
      final game = entry.game;
      final key = PlaytimeService.gameKeyOf(entry.platform, game);

      if (query.isNotEmpty) {
        final haystack = <String>[
          game.name,
          game.file,
          game.developer ?? '',
          game.releaseDate ?? '',
          game.id ?? '',
          entry.platform.platform,
        ].join(' ').toLowerCase();
        if (!haystack.contains(query)) continue;
      }

      if (_filter.favoriteOnly && !favoriteKeys.contains(key)) continue;

      final stats = _statsCache[key];
      final completed = stats?.completed ?? false;
      if (_filter.completion == _CompletionFilter.completed && !completed) {
        continue;
      }
      if (_filter.completion == _CompletionFilter.uncompleted && completed) {
        continue;
      }

      final scraped = game.cover != null && game.cover!.isNotEmpty;
      if (_filter.scrape == _ScrapeFilter.scraped && !scraped) continue;
      if (_filter.scrape == _ScrapeFilter.unscraped && scraped) continue;

      if (_filter.playedOnly && (stats == null || stats.playCount == 0)) {
        continue;
      }

      result.add(entry);
    }

    // 默认顺序跟随 TOML / 目录扫描；选择降序时直接反转该顺序。
    if (_sortMode == _SortMode.platform) {
      return _sortAscending ? result : result.reversed.toList();
    }
    result.sort(_compareGames);
    return result;
  }

  int _compareGames(_CategoryGame a, _CategoryGame b) {
    final keyA = PlaytimeService.gameKeyOf(a.platform, a.game);
    final keyB = PlaytimeService.gameKeyOf(b.platform, b.game);
    int base;

    switch (_sortMode) {
      case _SortMode.platform:
        // 默认顺序由 TOML / 目录扫描决定，不重排。
        return 0;
      case _SortMode.name:
        base = _displayName(a.game)
            .toLowerCase()
            .compareTo(_displayName(b.game).toLowerCase());
        break;
      case _SortMode.releaseDate:
        base = (a.game.releaseDate ?? '')
            .compareTo(b.game.releaseDate ?? '');
        break;
      case _SortMode.developer:
        base =
            (a.game.developer ?? '').compareTo(b.game.developer ?? '');
        break;
      case _SortMode.lastPlayed:
        base = (_statsCache[keyA]?.lastPlayedAt?.millisecondsSinceEpoch ?? 0)
            .compareTo(
                _statsCache[keyB]?.lastPlayedAt?.millisecondsSinceEpoch ?? 0);
        break;
      case _SortMode.playTime:
        base = (_statsCache[keyA]?.playSeconds ?? 0)
            .compareTo(_statsCache[keyB]?.playSeconds ?? 0);
        break;
    }

    if (base == 0) {
      // 主键相同的条目按名称兜底，保持顺序稳定可预期。
      base = _displayName(a.game)
          .toLowerCase()
          .compareTo(_displayName(b.game).toLowerCase());
    }
    return _sortAscending ? base : -base;
  }

  /// 搜索 / 筛选 / 排序工具条，位于 AppBar 下方，始终可见。
  Widget _libraryToolbar(bool compact) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, compact ? 2 : 4, 12, compact ? 2 : 6),
      child: Row(
        children: [
          Expanded(child: _searchField(compact)),
          const SizedBox(width: 8),
          _filterButton(),
          const SizedBox(width: 4),
          _sortButton(),
          const SizedBox(width: 4),
          _toolbarIcon(
            icon: Icons.checklist_rounded,
            tooltip: _selecting ? '退出批量选择' : '批量选择（也可长按游戏卡片）',
            onTap: _startSelection,
            active: _selecting,
          ),
        ],
      ),
    );
  }

  /// 工具条上的「批量选择」：进入时不预选任何游戏，点按卡片即可勾选；
  /// 已在选择模式时再次点击等价于退出。
  void _startSelection() {
    if (_selecting) {
      _exitSelection();
      return;
    }
    setState(() {
      _selecting = true;
      _selectedKeys.clear();
    });
  }

  Widget _searchField(bool compact) {
    // 高度随字号放大，避免大字体下输入框把文字裁掉。
    final scale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    return SizedBox(
      height: (compact ? 34 : 38) + (scale - 1) * 22,
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜索游戏名称、文件或开发商',
          hintStyle:
              TextStyle(color: AppTheme.textSecondary, fontSize: 12.5),
          prefixIcon: const Icon(Icons.search_rounded, size: 18),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 34, minHeight: 34),
          contentPadding:
              EdgeInsets.symmetric(vertical: compact ? 5 : 8),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: '清除搜索',
                  icon: const Icon(Icons.close_rounded, size: 16),
                  constraints: const BoxConstraints(
                      minWidth: kMinTouchTarget, minHeight: kMinTouchTarget),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                ),
          suffixIconConstraints:
              const BoxConstraints(minWidth: 34, minHeight: 34),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: AppTheme.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: AppTheme.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: AppTheme.accent, width: 1.2),
          ),
        ),
        onChanged: (value) => setState(() => _query = value),
      ),
    );
  }

  /// 工具条上的小图标按钮（带可选角标）。
  Widget _toolbarIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    int badge = 0,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(
          width: 38,
          height: 38,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon,
                  size: 19,
                  color: (badge > 0 || active)
                      ? AppTheme.accent
                      : AppTheme.textPrimary),
              if (badge > 0)
                Positioned(
                  right: 4,
                  top: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(minWidth: 14),
                    decoration: BoxDecoration(
                      color: AppTheme.accent,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      '$badge',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: AppTheme.onAccent, fontSize: 11, height: 1.4),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterButton() {
    return _toolbarIcon(
      icon: Icons.filter_alt_outlined,
      tooltip: _filter.isActive ? '筛选（${_filter.activeCount} 项生效）' : '筛选',
      badge: _filter.activeCount,
      onTap: _openFilterSheet,
    );
  }

  Widget _sortButton() {
    return PopupMenuButton<String>(
      tooltip: '排序：$_sortLabel（${_sortAscending ? '升序' : '降序'}）',
      icon: const Icon(Icons.sort_rounded, size: 20),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 210),
      onSelected: (value) {
        if (value == 'direction') {
          setState(() => _sortAscending = !_sortAscending);
          return;
        }
        setState(() => _sortMode = _SortMode.values.byName(value));
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        for (final mode in _SortMode.values)
          PopupMenuItem<String>(
            value: mode.name,
            child: Row(
              children: [
                Icon(
                  mode == _sortMode
                      ? Icons.check_circle_rounded
                      : Icons.circle_outlined,
                  size: 16,
                  color: mode == _sortMode
                      ? AppTheme.accent
                      : AppTheme.textSecondary,
                ),
                const SizedBox(width: 10),
                Text(
                  switch (mode) {
                    _SortMode.platform => '默认顺序',
                    _SortMode.name => '名称',
                    _SortMode.releaseDate => '发售日期',
                    _SortMode.developer => '开发商',
                    _SortMode.lastPlayed => '最近游玩',
                    _SortMode.playTime => '累计时长',
                  },
                ),
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'direction',
          child: Row(
            children: [
              Icon(
                _sortAscending
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded,
                size: 16,
                color: AppTheme.accent,
              ),
              const SizedBox(width: 10),
              Text(_sortAscending ? '改为降序' : '改为升序'),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openFilterSheet() async {
    var draft = _filter;
    final applied = await showModalBottomSheet<_GameFilter>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          Widget section(String title, List<Widget> chips) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: chips),
                ],
              ),
            );
          }

          Widget choice(String label, bool selected, VoidCallback onTap) {
            return GlassChip(label: label, selected: selected, onTap: onTap);
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('筛选',
                            style: TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: 16,
                                fontWeight: FontWeight.w600)),
                      ),
                      TextButton(
                        onPressed: () =>
                            setSheetState(() => draft = const _GameFilter()),
                        child: const Text('重置'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  section('收藏', [
                    choice('全部', !draft.favoriteOnly,
                        () => setSheetState(
                            () => draft = draft.copyWith(favoriteOnly: false))),
                    choice('仅收藏', draft.favoriteOnly,
                        () => setSheetState(
                            () => draft = draft.copyWith(favoriteOnly: true))),
                  ]),
                  section('通关', [
                    choice('全部', draft.completion == _CompletionFilter.all,
                        () => setSheetState(() => draft = draft.copyWith(
                            completion: _CompletionFilter.all))),
                    choice('已通关', draft.completion == _CompletionFilter.completed,
                        () => setSheetState(() => draft = draft.copyWith(
                            completion: _CompletionFilter.completed))),
                    choice(
                        '未通关',
                        draft.completion == _CompletionFilter.uncompleted,
                        () => setSheetState(() => draft = draft.copyWith(
                            completion: _CompletionFilter.uncompleted))),
                  ]),
                  section('搜刮', [
                    choice('全部', draft.scrape == _ScrapeFilter.all,
                        () => setSheetState(() =>
                            draft = draft.copyWith(scrape: _ScrapeFilter.all))),
                    choice('已搜刮', draft.scrape == _ScrapeFilter.scraped,
                        () => setSheetState(() => draft =
                            draft.copyWith(scrape: _ScrapeFilter.scraped))),
                    choice('待搜刮', draft.scrape == _ScrapeFilter.unscraped,
                        () => setSheetState(() => draft =
                            draft.copyWith(scrape: _ScrapeFilter.unscraped))),
                  ]),
                  section('游玩记录', [
                    choice('全部', !draft.playedOnly,
                        () => setSheetState(
                            () => draft = draft.copyWith(playedOnly: false))),
                    choice('有游玩记录', draft.playedOnly,
                        () => setSheetState(
                            () => draft = draft.copyWith(playedOnly: true))),
                  ]),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () =>
                          Navigator.of(sheetContext).pop(draft),
                      child: const Text('应用筛选'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!mounted || applied == null) return;
    setState(() => _filter = applied);
  }

  // ---------------------------------------------------------------------------
  // 批量选择
  // ---------------------------------------------------------------------------

  void _enterSelection(PlatformLibrary platform, GameEntry game) {
    setState(() {
      _selecting = true;
      _selectedKeys
        ..clear()
        ..add(PlaytimeService.gameKeyOf(platform, game));
    });
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selectedKeys.clear();
    });
  }

  void _onGameTap(PlatformLibrary platform, GameEntry game) {
    if (!_selecting) {
      _openGame(platform, game);
      return;
    }
    _toggleSelection(platform, game);
  }

  void _onGameLongPress(PlatformLibrary platform, GameEntry game) {
    if (_selecting) {
      _toggleSelection(platform, game);
      return;
    }
    _enterSelection(platform, game);
  }

  void _toggleSelection(PlatformLibrary platform, GameEntry game) {
    final key = PlaytimeService.gameKeyOf(platform, game);
    setState(() {
      if (!_selectedKeys.add(key)) _selectedKeys.remove(key);
    });
    if (_selectedKeys.isEmpty) {
      setState(() => _selecting = false);
    }
  }

  /// 当前可见（已过滤 + 已排序）的游戏，用于全选。
  List<_CategoryGame> _visibleGames() {
    if (_category != null) {
      return _decorateGames(
          _category == 'favorite' ? _favoriteGames() : _recentGames());
    }
    if (_platforms.isEmpty) return const <_CategoryGame>[];
    final platform = _platforms[_selected];
    return _decorateGames(
        platform.games.map((game) => _CategoryGame(platform, game)));
  }

  void _selectAllVisible() {
    setState(() {
      _selectedKeys
        ..clear()
        ..addAll(_visibleGames()
            .map((e) => PlaytimeService.gameKeyOf(e.platform, e.game)));
    });
  }

  /// 按 gameKey 在当前数据中重新解析选中的条目。
  List<_CategoryGame> _selectedGames() {
    final result = <_CategoryGame>[];
    for (final platform in _platforms) {
      for (final game in platform.games) {
        if (_selectedKeys.contains(PlaytimeService.gameKeyOf(platform, game))) {
          result.add(_CategoryGame(platform, game));
        }
      }
    }
    return result;
  }

  Future<void> _applyBatch(_BatchAction action) async {
    final items = _selectedGames();
    if (items.isEmpty) {
      _showMessage('请先选择游戏');
      return;
    }
    final keys = <String>[
      for (final item in items)
        PlaytimeService.gameKeyOf(item.platform, item.game),
    ];
    switch (action) {
      case _BatchAction.favorite:
        await FavoritesService.instance.setMany(keys, true);
        break;
      case _BatchAction.unfavorite:
        await FavoritesService.instance.setMany(keys, false);
        break;
      case _BatchAction.complete:
        await PlaytimeService.instance.setCompletedMany(keys, true);
        break;
      case _BatchAction.uncomplete:
        await PlaytimeService.instance.setCompletedMany(keys, false);
        break;
    }
    if (!mounted) return;
    _showMessage(switch (action) {
      _BatchAction.favorite => '已收藏 ${keys.length} 款游戏',
      _BatchAction.unfavorite => '已取消收藏 ${keys.length} 款游戏',
      _BatchAction.complete => '已标记 ${keys.length} 款游戏为通关',
      _BatchAction.uncomplete => '已取消 ${keys.length} 款游戏的通关标记',
    });
    _exitSelection();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PlaytimeService.instance.removeListener(_loadStats);
    FavoritesService.instance.removeListener(_onFavoritesChanged);
    _searchController.dispose();
    _gamepadFocus.dispose();
    super.dispose();
  }

  /// 手柄按键：A 打开当前项、X 添加 ROM、L/R 切换平台、START 次级菜单。
  ///
  /// 已处理的按键返回 `KeyEventResult.handled`，阻止事件继续冒泡到 `Shortcuts`
  /// （默认把 A / Enter 映射成 ActivateIntent），避免一次按键既打开游戏又触发
  /// 卡片自身的点击。
  KeyEventResult _handleGamepadKey(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 只有真正的手柄按键才把底栏提示「点亮」，键盘操作不占用底栏空间。
    if (!_gamepadDetected && _gamepadKeys.contains(key)) {
      setState(() => _gamepadDetected = true);
    }
    if (key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.enter) {
      // Enter 也是卡片 / 按钮的默认激活键：子级持有焦点时交给它自己处理。
      if (key == LogicalKeyboardKey.enter && _childHasFocus) {
        return KeyEventResult.ignored;
      }
      final target = _gamepadTarget();
      if (target == null) return KeyEventResult.ignored;
      // 批量选择模式下 A 键改为勾选 / 取消勾选当前项。
      if (_selecting) {
        _toggleSelection(target.platform, target.game);
      } else {
        _openGame(target.platform, target.game);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.gameButtonX ||
        key == LogicalKeyboardKey.keyX) {
      if (_platforms.isNotEmpty) _addRom();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.gameButtonLeft1 ||
        key == LogicalKeyboardKey.gameButtonLeft2 ||
        key == LogicalKeyboardKey.keyQ) {
      _switchPlatform(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.gameButtonRight1 ||
        key == LogicalKeyboardKey.gameButtonRight2 ||
        key == LogicalKeyboardKey.keyE) {
      _switchPlatform(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.gameButtonStart ||
        key == LogicalKeyboardKey.escape) {
      // 批量选择时 START / Esc 直接退出选择，而不是弹次级菜单。
      if (_selecting) {
        _exitSelection();
      } else {
        _openSideMenu();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _switchPlatform(int delta) {
    if (_platforms.isEmpty || _status == _LibraryStatus.loading) return;
    setState(() {
      _category = null;
      _selected = (_selected + delta) % _platforms.length;
      if (_selected < 0) _selected += _platforms.length;
      _carouselIndex = 0;
      _focusedEntry = null;
      _selecting = false;
      _selectedKeys.clear();
    });
    _centerSelectedTab();
  }

  /// 是否有子级控件（卡片、按钮等）持有焦点。
  bool get _childHasFocus {
    final primary = FocusManager.instance.primaryFocus;
    return primary != null && primary != _gamepadFocus;
  }

  /// 手柄 A 的打开目标：当前焦点卡片 → 轮播当前页 → 当前视图的第一款。
  ///
  /// 焦点卡片会按稳定标识（UUID / ROM 文件名）重新解析，避免打开已被删除的旧条目。
  _CategoryGame? _gamepadTarget() {
    if (_status == _LibraryStatus.loading) return null;

    final focused = _focusedEntry;
    if (focused != null) {
      final resolved = _resolveFocusedEntry(focused);
      if (resolved != null) return resolved;
      _focusedEntry = null;
    }

    if (_category != null) {
      final items = _category == 'favorite' ? _favoriteGames() : _recentGames();
      return items.isEmpty ? null : items.first;
    }

    if (_platforms.isEmpty) return null;
    final platform = _platforms[_selected];
    if (platform.games.isEmpty) return null;
    if (_viewMode == 'carousel') {
      final index = _carouselIndex.clamp(0, platform.games.length - 1);
      return _CategoryGame(platform, platform.games[index]);
    }
    return _CategoryGame(platform, platform.games.first);
  }

  /// 按目录 + UUID（其次 ROM 文件名）在最新数据中重新解析焦点条目。
  _CategoryGame? _resolveFocusedEntry(_CategoryGame entry) {
    PlatformLibrary? platform;
    for (final candidate in _platforms) {
      if (candidate.directory == entry.platform.directory) {
        platform = candidate;
        break;
      }
    }
    if (platform == null) return null;
    final games = platform.games;
    final id = entry.game.id;
    if (id != null && id.isNotEmpty) {
      for (final game in games) {
        if (game.id == id) return _CategoryGame(platform, game);
      }
    }
    for (final game in games) {
      if (game.file == entry.game.file) return _CategoryGame(platform, game);
    }
    return null;
  }

  /// 卡片焦点变化：记录 / 清理当前焦点条目，供手柄 A 使用。
  void _onGameFocus(PlatformLibrary platform, GameEntry game, bool focused) {
    if (focused) {
      _focusedEntry = _CategoryGame(platform, game);
      return;
    }
    if (_focusedEntry != null && identical(_focusedEntry!.game, game)) {
      _focusedEntry = null;
    }
  }

  /// 把当前选中的平台标签滚动到可视区域中央，避免长标签条下看不到选中项。
  void _centerSelectedTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_selected < 0 || _selected >= _tabKeys.length) return;
      final target = _tabKeys[_selected].currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    });
  }

  /// 本页是否是当前可见路由。详情页等覆盖在本页之上时不刷新，
  /// 避免重复全量重扫并与上层页面争抢平台对象。
  bool get _isVisible => mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_pendingChoose) {
      _pendingChoose = false;
      _resumeChooseLibrary();
      return;
    }
    if (!_isVisible) return;
    _refreshIfAccessible();
  }

  /// 授权返回后：已授权则自动继续打开目录选择器，否则提示一次。
  Future<void> _resumeChooseLibrary() async {
    if (!mounted) return;
    if (!await LibraryService.hasStorageAccess()) {
      if (mounted) _showMessage('尚未开启“所有文件访问权限”，请重试');
      return;
    }
    if (mounted) await _chooseLibrary();
  }

  /// 从系统设置返回或切回前台时，若已可访问则静默刷新列表。
  Future<void> _refreshIfAccessible() async {
    if (!await LibraryService.hasStorageAccess()) return;
    if (!_isVisible) return;
    await _load(silent: true);
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryPath != widget.libraryPath) _load();
  }

  Future<void> _load({bool silent = false}) async {
    // 静默刷新期间避免并发扫描；显式刷新会顶替旧扫描（见 _loadEpoch）。
    if (silent && (_refreshing || _status == _LibraryStatus.loading)) return;
    final epoch = ++_loadEpoch;
    if (silent) _refreshing = true;
    if (!silent) {
      setState(() {
        _status = _LibraryStatus.loading;
        _error = null;
      });
    }
    try {
      // 以本地持久化为准，避免主页面状态尚未同步时误判为未绑定。
      final stored = await PreferencesService.libraryPath;
      final path =
          (stored != null && stored.isNotEmpty) ? stored : widget.libraryPath;
      if (!mounted || epoch != _loadEpoch) return;
      setState(() => _boundPath = path);

      if (path == null || path.isEmpty) {
        setState(() {
          _platforms = const <PlatformLibrary>[];
          _tabKeys = <GlobalKey>[];
          _selected = 0;
          _scannedDirs = 0;
          _status = _LibraryStatus.ready;
          _error = null;
        });
        return;
      }

      final platforms = await LibraryService.loadLibrary(path);
      final dir = Directory(path);
      final dirs = await dir.exists()
          ? (await dir.list().toList()).whereType<Directory>().length
          : 0;
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _applyPlatforms(platforms);
        _scannedDirs = dirs;
        _status = _LibraryStatus.ready;
        // 成功的刷新（含静默刷新）必须清掉历史错误，
        // 否则一次瞬时失败会让后续刷新一直停在错误页。
        _error = null;
      });
      _centerSelectedTab();
      _loadStats();
    } catch (e, stack) {
      AppLogService.instance.error('游戏库', e, stackTrace: stack);
      if (!mounted || epoch != _loadEpoch) return;
      // 静默刷新失败时保留现有数据，不打断用户浏览。
      if (silent && _platforms.isNotEmpty) return;
      setState(() {
        _error = e
            .toString()
            .replaceFirst(RegExp(r'^Exception:\s*'), '');
        _status = _LibraryStatus.error;
      });
    } finally {
      if (silent) _refreshing = false;
    }
  }

  /// 应用扫描结果。
  ///
  /// 按目录就地更新已有 [PlatformLibrary]，不整体替换对象图：
  /// 详情页等上层页面可能仍持有平台对象，替换会让它读到陈旧数据。
  void _applyPlatforms(List<PlatformLibrary> platforms) {
    final previous = _platforms;
    final selectedDirectory = _selected >= 0 && _selected < previous.length
        ? previous[_selected].directory
        : null;

    if (previous.isNotEmpty) {
      final byDirectory = <String, PlatformLibrary>{
        for (final platform in previous) platform.directory: platform,
      };
      final merged = <PlatformLibrary>[];
      for (final next in platforms) {
        final existing = byDirectory.remove(next.directory);
        if (existing == null) {
          merged.add(next);
          continue;
        }
        existing
          ..platform = next.platform
          ..formatVersion = next.formatVersion
          ..sort = next.sort
          ..launch = next.launch
          ..games = next.games
          ..extras = next.extras
          ..gamesInlineEmpty = next.gamesInlineEmpty
          ..tomlModified = next.tomlModified
          ..hasToml = next.hasToml
          ..loadError = next.loadError;
        merged.add(existing);
      }
      _platforms = merged;
    } else {
      _platforms = platforms;
    }

    // 按目录保持当前选中的平台，避免排序变化后跳转到别的平台。
    if (selectedDirectory != null) {
      final index =
          _platforms.indexWhere((p) => p.directory == selectedDirectory);
      if (index >= 0) _selected = index;
    }
    if (_selected >= _platforms.length) _selected = 0;
    if (_tabKeys.length != _platforms.length) {
      _tabKeys = List<GlobalKey>.generate(
        _platforms.length,
        (_) => GlobalKey(debugLabel: 'platform-tab'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // 高度紧张（手机横屏、分屏）时收窄工具栏，与方向无关。
    final compact = MediaQuery.sizeOf(context).height < 480;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: _selecting
          ? _selectionAppBar(compact)
          : AppBar(
              toolbarHeight: compact ? 48 : kToolbarHeight,
              titleSpacing: 0,
              leading: IconButton(
                icon: const Icon(Icons.menu_rounded),
                tooltip: '次级菜单',
                onPressed: _openSideMenu,
              ),
              // 顶部栏由平台标签条独占，当前平台与其后所有平台横向排列。
              title: _platformStrip(),
              actions: [
                PopupMenuButton<String>(
                  tooltip: '切换视图',
                  icon: Icon(_viewModeIcon),
                  onSelected: _setViewMode,
                  itemBuilder: (context) => <PopupMenuEntry<String>>[
                    _viewMenuItem('list', Icons.view_list_outlined, '列表视图'),
                    _viewMenuItem('grid', Icons.grid_view_outlined, '网格视图'),
                    _viewMenuItem(
                        'carousel', Icons.view_carousel_outlined, '轮播图视图'),
                  ],
                ),
              ],
            ),
      // 按键提示占用独立底栏，浮动按钮会自动排在其上方，避免互相遮挡。
      bottomNavigationBar: _buildGamepadHint(),
      body: Focus(
        focusNode: _gamepadFocus,
        autofocus: true,
        onKeyEvent: (_, event) => _handleGamepadKey(event),
        child: AppTheme.backdrop(
          child: _status == _LibraryStatus.loading
              ? const Center(child: GlassLoader(message: '正在扫描游戏库…'))
              : _status == _LibraryStatus.error
                  ? _errorView()
                  : _platforms.isEmpty
                      ? _emptyView()
                      : Column(
                          children: [
                            _libraryToolbar(compact),
                            Expanded(
                              child: GestureDetector(
                                // 左右滑动切换平台；页面内容横向自滑动由轮播自身处理。
                                behavior: HitTestBehavior.translucent,
                                onHorizontalDragEnd: (details) {
                                  final velocity =
                                      details.primaryVelocity ?? 0;
                                  if (velocity.abs() < 140) return;
                                  _switchPlatform(velocity < 0 ? 1 : -1);
                                },
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 280),
                                  switchInCurve: Curves.easeOutCubic,
                                  switchOutCurve: Curves.easeInCubic,
                                  layoutBuilder: (current, previous) => Stack(
                                    fit: StackFit.expand,
                                    children: <Widget>[
                                      ...previous,
                                      if (current != null) current,
                                    ],
                                  ),
                                  transitionBuilder: (child, animation) {
                                    final curved = CurvedAnimation(
                                      parent: animation,
                                      curve: Curves.easeOutCubic,
                                      reverseCurve: Curves.easeInCubic,
                                    );
                                    return FadeTransition(
                                      opacity: curved,
                                      child: ScaleTransition(
                                        scale: Tween<double>(
                                                begin: 0.985, end: 1.0)
                                            .animate(curved),
                                        child: child,
                                      ),
                                    );
                                  },
                                  child: KeyedSubtree(
                                    key: ValueKey<String>(_category == null
                                        ? 'platform-view-${_platforms[_selected].directory}'
                                        : 'category-view-$_category'),
                                    child: _category == null
                                        ? _libraryView()
                                        : _categoryView(_category!),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
        ),
      ),
    );
  }

  /// 批量选择模式下的顶部栏：退出、全选、批量操作入口。
  PreferredSizeWidget _selectionAppBar(bool compact) {
    return AppBar(
      toolbarHeight: compact ? 48 : kToolbarHeight,
      title: Text(
        _selectedKeys.isEmpty ? '点按游戏卡片进行勾选' : '已选 ${_selectedKeys.length} 项',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      leading: IconButton(
        icon: const Icon(Icons.close_rounded),
        tooltip: '退出批量选择',
        onPressed: _exitSelection,
      ),
      actions: [
        IconButton(
          tooltip: '全选当前列表',
          icon: const Icon(Icons.select_all_rounded),
          onPressed: _selectAllVisible,
        ),
        PopupMenuButton<_BatchAction>(
          tooltip: '批量操作',
          icon: const Icon(Icons.more_vert_rounded),
          onSelected: _applyBatch,
          itemBuilder: (context) => <PopupMenuEntry<_BatchAction>>[
            PopupMenuItem<_BatchAction>(
              value: _BatchAction.favorite,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.favorite_rounded, color: AppTheme.danger),
                title: Text('收藏所选游戏'),
              ),
            ),
            PopupMenuItem<_BatchAction>(
              value: _BatchAction.unfavorite,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading:
                    Icon(Icons.favorite_border_rounded, color: AppTheme.accent),
                title: Text('取消收藏'),
              ),
            ),
            PopupMenuItem<_BatchAction>(
              value: _BatchAction.complete,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.emoji_events, color: AppTheme.success),
                title: Text('标记为已通关'),
              ),
            ),
            PopupMenuItem<_BatchAction>(
              value: _BatchAction.uncomplete,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.emoji_events_outlined,
                    color: AppTheme.accent),
                title: Text('取消通关标记'),
              ),
            ),
          ],
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  PopupMenuItem<String> _viewMenuItem(
      String value, IconData icon, String label) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppTheme.accent),
          const SizedBox(width: 10),
          Text(label),
        ],
      ),
    );
  }

  /// AppBar 内的标签条：最前面是「最近游玩 / 收藏」虚拟分类（可在设置关闭），
  /// 其后是各平台标签，横向排列、可滚动或点按切换。
  Widget _platformStrip() {
    if (_platforms.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          '未绑定游戏库',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      );
    }

    final recentCount = _recentGames().length;
    final favoriteCount = _favoriteGames().length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(right: 8),
      child: Row(
        children: [
          if (_showRecent)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: GlassChip(
                label: '最近游玩 ($recentCount)',
                icon: Icons.history_rounded,
                selected: _category == 'recent',
                onTap: () => setState(() {
                  _category = 'recent';
                  _focusedEntry = null;
                  _selecting = false;
                  _selectedKeys.clear();
                }),
              ),
            ),
          if (_showFavorite)
            Padding(
              padding: EdgeInsets.only(left: _showRecent ? 6 : 4),
              child: GlassChip(
                label: '收藏 ($favoriteCount)',
                icon: Icons.favorite_border_rounded,
                selected: _category == 'favorite',
                onTap: () => setState(() {
                  _category = 'favorite';
                  _focusedEntry = null;
                  _selecting = false;
                  _selectedKeys.clear();
                }),
              ),
            ),
          for (var index = 0; index < _platforms.length; index++)
            Padding(
              padding: EdgeInsets.only(
                  left: (index == 0 && !_showRecent && !_showFavorite) ? 4 : 6),
              child: Center(
                child: KeyedSubtree(
                  key: index < _tabKeys.length ? _tabKeys[index] : null,
                  child: GlassChip(
                    label:
                        '${_platforms[index].platform} (${_platforms[index].games.length})',
                    icon: _platforms[index].hasToml
                        ? null
                        : Icons.auto_awesome_outlined,
                    selected: _category == null && index == _selected,
                    onTap: () {
                      setState(() {
                        _category = null;
                        _selected = index;
                        _carouselIndex = 0;
                        _focusedEntry = null;
                        _selecting = false;
                        _selectedKeys.clear();
                      });
                      _centerSelectedTab();
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 底部手柄按键指示：左侧 A/X，右侧 L/R 与 START。
  Widget _buildGamepadHint() {
    // 没有手柄（或用户关闭提示）时完全不占底栏空间。
    if (!_shouldShowGamepadHint) return const SizedBox.shrink();

    Widget chip(String key, String label) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: AppTheme.palette.glassFill,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppTheme.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(key,
                  style: TextStyle(
                      color: AppTheme.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w700)),
              const SizedBox(width: 4),
              Text(label,
                  style: TextStyle(
                      color: AppTheme.textSecondary, fontSize: 11)),
            ],
          ),
        );

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 2, 12, 8),
      child: Row(
        children: [
          Expanded(
            // 纯说明性内容不参与点击；窄屏放不下时横向滚动，而不是溢出报错。
            child: IgnorePointer(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    chip('A', _selecting ? '勾选' : '打开'),
                    const SizedBox(width: 6),
                    chip('X', '添加'),
                    const SizedBox(width: 6),
                    chip('L', '切换平台'),
                    const SizedBox(width: 6),
                    chip('R', '切换平台'),
                    const SizedBox(width: 6),
                    chip('START', _selecting ? '退出选择' : '菜单'),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          // 允许临时收起：本次会话内不再显示，设置页可永久关闭。
          Semantics(
            button: true,
            label: '隐藏手柄按键提示',
            child: Material(
              color: Colors.transparent,
              child: InkResponse(
                onTap: () => setState(() => _gamepadHintDismissed = true),
                radius: 18,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(Icons.close_rounded,
                      size: 16, color: AppTheme.textSecondary),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 左上角次级菜单：按「库工具 / 同步 / 设置 / 关于」分组，
  /// 账号、云存档不再淹没在扁平列表里。
  Future<void> _openSideMenu() async {
    final selected = await showSideMenu(
      context,
      subtitle: null,
      actions: const <SideMenuAction>[
        SideMenuAction(
          id: 'library',
          group: '库工具',
          label: '游戏库管理',
          subtitle: '目录、平台与列表顺序',
          icon: Icons.folder_special_outlined,
        ),
        SideMenuAction(
          id: 'career',
          group: '库工具',
          label: '游戏生涯',
          subtitle: '游玩时长与通关统计',
          icon: Icons.emoji_events_outlined,
        ),
        SideMenuAction(
          id: 'tasks',
          group: '库工具',
          label: '任务中心',
          subtitle: '后台搜刮进度、失败原因与重试',
          icon: Icons.task_alt_outlined,
        ),
        SideMenuAction(
          id: 'cloud',
          group: '同步',
          label: '云存档',
          subtitle: 'WebDAV 跨设备同步存档',
          icon: Icons.cloud_outlined,
        ),
        SideMenuAction(
          id: 'account',
          group: '同步',
          label: '账号',
          subtitle: 'WebDAV 登录与数据备份',
          icon: Icons.person_outline,
        ),
        SideMenuAction(
          id: 'settings',
          group: '设置',
          label: '设置',
          subtitle: '目录、搜刮与界面偏好',
          icon: Icons.settings_outlined,
        ),
        SideMenuAction(
          id: 'about',
          group: '关于',
          label: '关于本应用',
          subtitle: '版本信息与开源说明',
          icon: Icons.info_outline,
        ),
      ],
    );
    if (!mounted || selected == null) return;
    switch (selected) {
      case 'library':
        await Navigator.of(context).push<void>(
          AppPageRoute<void>(
            settings: const RouteSettings(name: 'library-edit'),
            builder: (_) => LibraryEditScreen(
              onChanged: (path) {
                if (widget.onLibraryChanged != null) {
                  widget.onLibraryChanged!(path);
                } else {
                  widget.onReload();
                }
              },
            ),
          ),
        );
        break;
      case 'career':
        await Navigator.of(context).push<void>(
          AppPageRoute<void>(
            settings: const RouteSettings(name: 'career'),
            builder: (_) => const CareerScreen(),
          ),
        );
        break;
      case 'tasks':
        await TaskCenterScreen.open(context);
        break;
      case 'cloud':
        await Navigator.of(context).push<void>(
          AppPageRoute<void>(
            settings: const RouteSettings(name: 'cloud-save'),
            builder: (_) => const CloudSaveScreen(),
          ),
        );
        break;
      case 'account':
        await Navigator.of(context).push<void>(
          AppPageRoute<void>(
            settings: const RouteSettings(name: 'account'),
            builder: (_) => const AccountScreen(),
          ),
        );
        break;
      case 'settings':
        await _openSettings();
        break;
      case 'about':
        await _showAboutDialog();
        break;
    }
  }

  Future<void> _showAboutDialog() async {
    final version = await VersionService.load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('关于'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'RetroEngine',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '版本 $version',
              style: TextStyle(
                  color: AppTheme.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Text(
              '本地优先的复古游戏库与模拟器启动器：'
              '游戏数据以 savedeck.toml 保存，可在多设备间同步。',
              style: TextStyle(
                  color: AppTheme.textSecondary, fontSize: 12, height: 1.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      AppPageRoute<void>(
        settings: const RouteSettings(name: 'settings'),
        builder: (_) => SettingsScreen(
          // 复用库页自身的刷新链路，目录变更 / 手动重新扫描都立即生效。
          onLibraryChanged: (path) {
            if (widget.onLibraryChanged != null) {
              widget.onLibraryChanged!(path);
            } else {
              widget.onReload();
            }
          },
        ),
      ),
    );
    // 返回后由 didChangeDependencies 依路由可见性重读界面偏好并静默刷新数据；
    // 若本页因目录变更已被重建，新 State 的 initState 会完成同样的读取。
  }

  void _showMessage(String message) {
    if (!mounted) return;
    AppToast.show(context, message);
  }

  Widget _emptyView() {
    final bound = _boundPath != null && _boundPath!.isNotEmpty;
    // 横屏高度有限，内容可滚动以防卡片被裁切。
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - 48).clamp(0.0, double.infinity),
          ),
          child: Center(
            child: GlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
              radius: 18,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    bound
                        ? Icons.search_off_outlined
                        : Icons.folder_off_outlined,
                    size: 48,
                    color: AppTheme.textSecondary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    bound ? '未识别到游戏 ROM' : '还没有绑定游戏库',
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (bound) ...[
                    Text(
                      '当前目录：$_boundPath',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: AppTheme.accent, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '扫描到 $_scannedDirs 个子目录，未发现可识别的 ROM。\n'
                      '请确认选择的是游戏库总目录（其下应包含 FC、GBA 等平台文件夹）。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 12,
                        height: 1.6,
                      ),
                    ),
                  ] else
                    Text(
                      '在「设置」中绑定 SaveDeck 游戏库总目录，\n即可自动识别各平台 ROM 与 savedeck.toml。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                          height: 1.6),
                    ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: _chooseLibrary,
                    icon: const Icon(Icons.folder_open, size: 18),
                    label: Text(bound ? '重新选择目录' : '选择游戏库目录'),
                  ),
                  if (bound) ...[
                    const SizedBox(height: 6),
                    TextButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('重新扫描'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _chooseLibrary() async {
    // Android 11+ 无“所有文件访问权限”时文件浏览器读不到共享存储，先引导授权；
    // 用户从系统设置返回后自动继续选择目录。
    final access = await ensureStorageAccessPrompt(
      context,
      isMounted: () => mounted,
    );
    if (!mounted) return;
    if (access == StorageAccessPrompt.openedSettings) {
      _pendingChoose = true;
      return;
    }
    if (access != StorageAccessPrompt.granted) return;

    final root = _boundPath ?? await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(initialPath: root, title: '选择游戏库总目录'),
      ),
    );
    if (path == null || !mounted) return;

    // 1. 先持久化路径：用户去系统设置授权后返回，无需再次选择目录。
    await PreferencesService.setLibraryPath(path);
    if (!mounted) return;
    setState(() => _boundPath = path);

    // 2. 在页面仍然挂载时完成权限校验与授权引导。
    //    必须在通知父级之前完成——通知父级会让本页面按新 key 重建、旧 State
    //    被销毁，导致授权对话框丢失（Android 13 上选完目录不弹引导的根因）。
    final outcome = await ensureDirectoryAccess(
      context,
      path,
      isMounted: () => mounted,
    );
    if (!mounted) return;

    if (outcome == DirectoryAccessOutcome.awaitingSettings) {
      _showMessage('目录已保存，开启“所有文件访问权限”后返回应用会自动读取');
    }

    // 3. 再通知父级刷新；父级重建后会以新目录重新扫描。
    if (widget.onLibraryChanged != null) {
      widget.onLibraryChanged!(path);
    } else {
      widget.onReload();
      await _load();
    }
  }

  Widget _errorView() => AppErrorView(
        title: '游戏库加载失败',
        message: '请确认「所有文件访问权限」已开启，或到设置中重新选择游戏库目录。',
        detail: _error,
        onRetry: _load,
        onViewLogs: () => showAppLogSheet(context),
      );

  Widget _libraryView() {
    final platform = _platforms[_selected];
    final compact = MediaQuery.sizeOf(context).height < 480;
    return Column(
      children: [
        SizedBox(height: compact ? 2 : 6),
        // 平台名称与排序统一在设置的「游戏库管理」中维护，这里只保留状态提示。
        if (platform.loadError != null)
          _statusBanner(
            icon: Icons.error_outline,
            color: AppTheme.danger,
            text: '配置读取失败：${platform.loadError}',
            compact: compact,
          ),
        if (!platform.hasToml)
          _statusBanner(
            icon: Icons.info_outline,
            color: AppTheme.accent,
            text: '尚未建立 savedeck.toml，点击游戏搜刮后自动生成',
            compact: compact,
          ),
        SizedBox(height: compact ? 2 : 6),
        Expanded(
          // 切换平台时重置滚动位置，避免沿用上一个平台的偏移。
          child: KeyedSubtree(
            key: ValueKey('platform-body-${platform.directory}'),
            child: platform.games.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.videogame_asset_off_outlined,
                            size: 44, color: AppTheme.textSecondary),
                        const SizedBox(height: 12),
                        Text(
                          platform.hasToml ? '该平台还没有游戏' : '未识别到 ROM 文件',
                          style: TextStyle(
                              color: AppTheme.textSecondary, fontSize: 13),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          onPressed: _addRom,
                          style: FilledButton.styleFrom(
                              foregroundColor: AppTheme.textPrimary,
                              backgroundColor: AppTheme.subtleFill),
                          child: const Text('添加 ROM'),
                        ),
                      ],
                    ),
                  )
                : _gamesView(platform),
          ),
        ),
      ],
    );
  }

  /// 内容区顶部的单行状态提示。
  Widget _statusBanner({
    required IconData icon,
    required Color color,
    required String text,
    required bool compact,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, compact ? 2 : 4, 16, 0),
      child: GlassCard(
        padding:
            EdgeInsets.symmetric(horizontal: 12, vertical: compact ? 5 : 8),
        radius: 12,
        child: Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: AppTheme.textSecondary, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 搜索 / 筛选后无结果时的空态，提供一键清除。
  Widget _noMatchView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off_rounded,
              size: 44, color: AppTheme.textSecondary),
          const SizedBox(height: 12),
          Text(
            '没有符合条件的游戏',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Text(
            _query.isEmpty ? '试试放宽筛选条件' : '换个关键词，或清除搜索与筛选',
            style: TextStyle(
                color: AppTheme.textSecondary, fontSize: 12, height: 1.45),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () {
              _searchController.clear();
              setState(() {
                _query = '';
                _filter = const _GameFilter();
              });
            },
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('清除搜索与筛选'),
          ),
        ],
      ),
    );
  }

  /// 虚拟分类（最近游玩 / 收藏）的内容视图：聚合跨平台游戏，统一用网格或列表。
  Widget _categoryView(String category) {
    final source =
        category == 'favorite' ? _favoriteGames() : _recentGames();
    if (source.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              category == 'favorite'
                  ? Icons.favorite_border_rounded
                  : Icons.history_rounded,
              size: 44,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(height: 12),
            Text(
              category == 'favorite' ? '还没有收藏游戏' : '还没有游玩记录',
              style: TextStyle(
                  color: AppTheme.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Text(
              category == 'favorite'
                  ? '在游戏详情页点击爱心即可收藏'
                  : '启动游戏后会自动出现在这里',
              style: TextStyle(
                  color: AppTheme.textSecondary, fontSize: 12, height: 1.45),
            ),
          ],
        ),
      );
    }

    final games = _decorateGames(source);
    if (games.isEmpty) return _noMatchView();

    if (_viewMode == 'list') {
      return ListView.separated(
        padding: EdgeInsets.fromLTRB(
            12, 6, 12, AppTheme.bottomNavClearance + 12),
        itemCount: games.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final item = games[index];
          return _gameRow(item.platform, item.game,
              onTap: () => _onGameTap(item.platform, item.game),
              onLongPress: () => _onGameLongPress(item.platform, item.game));
        },
      );
    }

    // 分类视图不使用轮播（轮播是单平台组件），网格与轮播模式都回退为网格。
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
          12, 6, 12, AppTheme.bottomNavClearance + 12),
      gridDelegate: _gridDelegate(context),
      itemCount: games.length,
      itemBuilder: (context, index) {
        final item = games[index];
        return _gameCard(item.platform, item.game,
            onTap: () => _onGameTap(item.platform, item.game),
            onLongPress: () => _onGameLongPress(item.platform, item.game));
      },
    );
  }

  /// 按当前视图模式渲染游戏列表（搜索 / 筛选 / 排序在此统一生效）。
  Widget _gamesView(PlatformLibrary platform) {
    final games = _decorateGames(
        platform.games.map((game) => _CategoryGame(platform, game)));

    // 轮播是单平台组件，无法承载过滤结果；有搜索或筛选时回退为网格。
    final canUseCarousel = _viewMode == 'carousel' &&
        _query.trim().isEmpty &&
        !_filter.isActive;

    if (canUseCarousel) {
      return LibraryCarousel(
        platform: platform,
        // 复用本页已加载的统计，轮播不再重复读取同一批数据。
        stats: _statsCache,
        onOpen: (game) => _openGame(platform, game),
        onIndexChanged: (index) => _carouselIndex = index,
      );
    }
    if (games.isEmpty) return _noMatchView();

    if (_viewMode == 'list') {
      return ListView.separated(
        padding: EdgeInsets.fromLTRB(
            12, 0, 12, AppTheme.bottomNavClearance + 12),
        itemCount: games.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final item = games[index];
          return _gameRow(item.platform, item.game,
              onTap: () => _onGameTap(item.platform, item.game),
              onLongPress: () => _onGameLongPress(item.platform, item.game));
        },
      );
    }

    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
          12, 0, 12, AppTheme.bottomNavClearance + 12),
      gridDelegate: _gridDelegate(context),
      itemCount: games.length,
      itemBuilder: (context, index) {
        final item = games[index];
        return _gameCard(item.platform, item.game,
            onTap: () => _onGameTap(item.platform, item.game),
            onLongPress: () => _onGameLongPress(item.platform, item.game));
      },
    );
  }

  bool _isSelected(PlatformLibrary platform, GameEntry game) =>
      _selectedKeys.contains(PlaytimeService.gameKeyOf(platform, game));

  /// 网格断点：按宽度选择卡片密度，并按当前字号放大卡片高度，
  /// 避免大字号下封面把标题挤掉、或在电视上信息过小。
  SliverGridDelegate _gridDelegate(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final extent = width >= 900 ? 250.0 : (width >= 600 ? 215.0 : 200.0);
    final scale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.8);
    return SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: extent,
      mainAxisExtent: 238 + (scale - 1) * 70,
      crossAxisSpacing: 10,
      mainAxisSpacing: 10,
    );
  }

  /// 批量选择模式的选中角标。
  Widget _selectionBadge(bool selected) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: selected ? AppTheme.accent : Colors.black.withValues(alpha: 0.35),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
      ),
      child: Icon(
        // 形状（对勾 / 空心圈）已能区分选中态，颜色只作辅助。
        selected ? Icons.check_rounded : Icons.circle_outlined,
        size: 14,
        color: selected ? AppTheme.onAccent : Colors.white,
      ),
    );
  }

  Widget _gameRow(PlatformLibrary platform, GameEntry game,
      {required VoidCallback onTap, VoidCallback? onLongPress}) {
    final name = game.name.isEmpty ? game.file : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    final cover = _coverPathOf(platform, game);
    final selected = _isSelected(platform, game);

    return GlassCard(
      onTap: onTap,
      onLongPress: onLongPress,
      borderColor: selected ? AppTheme.accent : null,
      onFocusChange: (focused) => _onGameFocus(platform, game, focused),
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 46,
              height: 60,
              child: cover != null
                  ? DecodedFileImage(
                      cover,
                      displayWidth: 46,
                      displayHeight: 60,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => _coverPlaceholder(),
                    )
                  : _coverPlaceholder(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (developer != null && developer.isNotEmpty) developer,
                    if (releaseDate != null && releaseDate.isNotEmpty)
                      releaseDate,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: AppTheme.textSecondary, fontSize: 11),
                ),
                const SizedBox(height: 6),
                Text(
                  game.file,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: AppTheme.textSecondary, fontSize: 11),
                ),
                if (_playSecondsOf(platform, game) > 0) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.schedule_rounded,
                          size: 13, color: AppTheme.accent),
                      const SizedBox(width: 4),
                      Text(
                        '累计 ${PlayTimeFormat.compact(_playSecondsOf(platform, game))}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: AppTheme.textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (_selecting)
            _selectionBadge(selected)
          else
            Icon(Icons.chevron_right,
                size: 18, color: AppTheme.textSecondary),
        ],
      ),
    );
  }

  /// 解析封面文件路径，缺失时返回 null。
  String? _coverPathOf(PlatformLibrary platform, GameEntry game) {
    final relative = game.cover;
    if (relative == null || relative.isEmpty) return null;
    final path = p.join(platform.directory, relative);
    return File(path).existsSync() ? path : null;
  }

  Widget _gameCard(PlatformLibrary platform, GameEntry game,
      {required VoidCallback onTap, VoidCallback? onLongPress}) {
    final name = game.name.isEmpty ? game.file : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    final cover = _coverPathOf(platform, game);
    final selected = _isSelected(platform, game);

    return GlassCard(
      onTap: onTap,
      onLongPress: onLongPress,
      borderColor: selected ? AppTheme.accent : null,
      onFocusChange: (focused) => _onGameFocus(platform, game, focused),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            // 用实际约束计算解码尺寸：网格封面只按卡片大小解码，
            // 不再把高分辨率盒图整张读入内存。
            child: LayoutBuilder(
              builder: (context, constraints) => ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: double.infinity,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      cover != null
                          ? DecodedFileImage(
                              cover,
                              displayWidth: constraints.maxWidth,
                              displayHeight: constraints.maxHeight,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) =>
                                  _coverPlaceholder(),
                            )
                          : _coverPlaceholder(),
                      if (cover == null)
                        const Positioned(
                          left: 8,
                          top: 8,
                          child: _Badge(text: '待搜刮'),
                        ),
                      if (!_selecting)
                        Positioned(
                          left: 6,
                          bottom: 6,
                          child: _FavoriteButton(
                              platform: platform, game: game),
                        ),
                      if (_selecting)
                        Positioned(
                          right: 6,
                          top: 6,
                          child: _selectionBadge(selected),
                        )
                      else if (_playSecondsOf(platform, game) > 0)
                        Positioned(
                          right: 6,
                          top: 6,
                          child: _PlaytimePill(
                            seconds: _playSecondsOf(platform, game),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 3),
          Text(
            [
              if (developer != null && developer.isNotEmpty) developer,
              if (releaseDate != null && releaseDate.isNotEmpty) releaseDate,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style:
                TextStyle(color: AppTheme.textSecondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _coverPlaceholder() => Container(
        color: AppTheme.subtleFill,
        child: Center(
          child: Icon(Icons.gamepad_outlined,
              size: 32, color: AppTheme.textSecondary),
        ),
      );

  Future<void> _openGame(PlatformLibrary platform, GameEntry game) async {
    final result = await Navigator.of(context).push<bool>(
      AppPageRoute(builder: (_) => GameDetailScreen(platform: platform, game: game)),
    );
    if (result == true) await _load();
  }

  Future<void> _addRom() async {
    if (_platforms.isEmpty) return;
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final romPath = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: root,
          mode: FileBrowserMode.file,
          title: '选择 ROM 文件',
          extensions: const <String>[
            'nes', 'fc', 'sfc', 'snes', 'gb', 'gbc', 'gba', 'n64', 'nds', '3ds',
            'zip', '7z', 'iso', 'bin', 'cue', 'chd', 'pbp', 'cso', 'md', 'gen',
            'sms', 'gg', 'pce', 'gcm', 'rvz', 'a26', 'vpk', 'wbfs', 'gdi', 'fds',
          ],
        ),
      ),
    );
    if (romPath == null) return;

    final targetPlatform = await _selectPlatform(romPath);
    if (targetPlatform == null) return;

    final relative = await LibraryService.copyRomToPlatform(romPath, targetPlatform);
    final generateId = await PreferencesService.autoId;
    final entry = GameEntry(
      name: LibraryService.gameNameFromRom(romPath),
      file: relative,
      id: generateId ? LibraryService.newId() : null,
    );
    targetPlatform.games.add(entry);
    await TomlService.save(targetPlatform);
    await _load();

    if (mounted) {
      final result = await Navigator.of(context).push<bool>(
        AppPageRoute(
          builder: (_) => GameDetailScreen(
            platform: targetPlatform,
            game: entry,
            editOnOpen: true,
          ),
        ),
      );
      if (result == true) await _load();
    }
  }

  Future<PlatformLibrary?> _selectPlatform(String romPath) async {
    final guessed = PlatformCatalog.byExtension(romPath)?.name;
    return showModalBottomSheet<PlatformLibrary>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.all(16),
              child: Text('选择目标平台',
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _platforms.length,
                itemBuilder: (context, index) {
                  final platform = _platforms[index];
                  final recommend = platform.platform.toUpperCase() == guessed?.toUpperCase();
                  return ListTile(
                    leading: Icon(Icons.folder_outlined, color: AppTheme.accent),
                    title: Text(platform.platform,
                        style: TextStyle(color: AppTheme.textPrimary)),
                    subtitle: recommend
                        ? Text('根据扩展名推荐',
                            style: TextStyle(color: AppTheme.success, fontSize: 11))
                        : Text('${platform.games.length} 款游戏',
                            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
                    onTap: () => Navigator.pop(context, platform),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 虚拟分类（最近游玩 / 收藏）中的一条游戏，连同其所属平台一起携带。
class _CategoryGame {
  final PlatformLibrary platform;
  final GameEntry game;

  const _CategoryGame(this.platform, this.game);
}

/// 封面左上角的角标。
class _Badge extends StatelessWidget {
  final String text;

  const _Badge({required this.text});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.accent,
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(text,
            style: TextStyle(color: AppTheme.onAccent, fontSize: 11)),
      ),
    );
  }
}

/// 网格卡片封面上的收藏爱心按钮，点击切换收藏并即时刷新。
class _FavoriteButton extends StatelessWidget {
  final PlatformLibrary platform;
  final GameEntry game;

  const _FavoriteButton({required this.platform, required this.game});

  @override
  Widget build(BuildContext context) {
    final service = FavoritesService.instance;
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final key = FavoritesService.gameKeyOf(platform, game);
        final favorite = service.isFavorite(key);
        return Material(
          color: Colors.black.withValues(alpha: 0.36),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => service.toggle(key),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Icon(
                favorite ? Icons.favorite : Icons.favorite_border,
                size: 15,
                color: favorite ? const Color(0xFFE06A6A) : Colors.white,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 网格卡片封面上的累计游玩时长角标。
class _PlaytimePill extends StatelessWidget {
  final int seconds;

  const _PlaytimePill({required this.seconds});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.schedule_rounded, size: 11, color: Colors.white),
          const SizedBox(width: 3),
          Text(
            PlayTimeFormat.compact(seconds),
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
