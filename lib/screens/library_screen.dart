import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/play_stats.dart';

import '../services/dual_screen_service.dart';
import '../services/favorites_service.dart';
import '../services/game_query.dart';
import '../services/gamepad_binding_service.dart';
import '../services/installed_apps_service.dart';
import '../services/library_controller.dart';
import '../services/library_service.dart';
import '../services/playtime_service.dart';
import '../services/preferences_service.dart';
import '../services/toml_service.dart';
import '../services/version_service.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_error_view.dart';
import '../widgets/app_toast.dart';
import '../widgets/gamepad_navigation.dart';
import '../widgets/log_viewer.dart';
import '../widgets/library/game_card.dart';
import '../widgets/library/grid_focus_policy.dart';
import '../widgets/library_carousel.dart';
import '../widgets/library_skeleton.dart';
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

/// 筛选面板里的游玩状态选项（与 [GamePlayedFilter] 一一对应）。
const Map<GamePlayedFilter, String> _playedFilterLabels =
    <GamePlayedFilter, String>{
      GamePlayedFilter.all: '全部',
      GamePlayedFilter.played: '有游玩记录',
      GamePlayedFilter.unplayed: '未游玩',
      GamePlayedFilter.recent: '最近 7 天',
    };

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

  /// 已应用到界面的快照版本，避免同一 revision 重复 setState。
  int _appliedRevision = -1;

  /// 静默刷新是否正在进行，避免回前台时重复扫描。
  bool _refreshing = false;

  String? _boundPath;
  int _scannedDirs = 0;

  /// 顶部虚拟分类：`null` 表示当前选中的是真实平台，否则为 `recent` / `favorite`。
  /// 这两个分类始终排在平台标签之前（第一、第二个位置）。
  String? _category;

  /// 虚拟分类是否在顶部标签条显示（可在设置中关闭）。
  bool _showRecent = true;
  bool _showFavorite = true;
  bool _showApps = true;

  /// 手机已安装的可启动应用（惰性加载，切换「应用」分类时刷新）。
  List<InstalledAppInfo> _installedApps = const <InstalledAppInfo>[];
  bool _appsLoaded = false;

  /// 虚拟分类「已安装应用」使用的平台目录标识（不是真实路径）。
  static const String _appsDirectory = '@installed-apps';

  /// 「选项」菜单是否常驻页面左侧（仅显示图标，点击直接进入对应界面）。
  bool _pinnedMenu = false;

  /// 游戏列表展示模式：`list` / `grid` / `carousel`。
  String _viewMode = 'grid';

  /// 网格视图每行卡片数：0 表示按屏幕宽度自动计算（设置页可改）。
  int _gridColumns = 0;

  /// 是否因缺少权限而等待用户从系统设置返回后自动继续选择目录。
  bool _pendingChoose = false;

  /// 本页上一次是否为栈顶可见路由，用于在从设置页等返回时重读界面偏好。
  bool _routeVisible = true;

  /// 当前获得焦点的卡片（手柄 / 键盘导航时更新），手柄 A 优先打开它。
  _CategoryGame? _focusedEntry;

  /// 轮播视图当前居中的页，手柄 A 在轮播模式下打开这一页对应的游戏。
  int _carouselIndex = 0;

  /// 切到新标签时轮播是否从最后一页开始（从后往前滑动绕过来时为 true）。
  bool _carouselStartAtEnd = false;

  /// 轮播翻页控制器：手柄的「切换上一款 / 下一款」由本页统一解析后驱动，
  /// 这样焦点停在标题栏按钮（±1 款）上时同样能翻页。
  final LibraryCarouselController _carouselController =
      LibraryCarouselController();

  /// 平台标签的定位键，用于切换平台后把选中标签滚动到可视区域中央。
  List<GlobalKey> _tabKeys = <GlobalKey>[];

  /// 分类标签（最近游玩 / 收藏 / 应用）的定位键。
  ///
  /// 标签条里分类标签排在平台标签前面，只给平台标签建键的话，从最后一个
  /// 平台向前绕回分类标签时找不到落点，标签条就不会跟着滚过去（肉眼看
  /// 是「标签条没跟到选中的那个」）。
  final GlobalKey _recentTabKey = GlobalKey(debugLabel: 'tab-recent');
  final GlobalKey _favoriteTabKey = GlobalKey(debugLabel: 'tab-favorite');
  final GlobalKey _appsTabKey = GlobalKey(debugLabel: 'tab-apps');

  /// 各游戏的累计游玩统计（gameKey -> PlayStats），用于卡片角标展示。
  ///
  /// 这里是整个库页（含轮播子组件）唯一的统计来源：轮播不再自行读取，
  /// 避免同一批数据被重复加载两次。
  final Map<String, PlayStats> _statsCache = <String, PlayStats>{};

  /// 统计加载序号，快速连续触发时只应用最新一次结果。
  int _statsEpoch = 0;

  /// 派生列表缓存：轮播切页 / 背景同步 / 搜索计数会反复读取同一批结果。
  ///
  /// 每次都对整库重新拼 gameKey、匹配搜索词并构造对象，在千级游戏库上
  /// 会直接掉帧；这里按「快照 revision + 收藏 / 统计版本 + 筛选条件」缓存。
  final Map<String, List<_CategoryGame>> _derivedCache =
      <String, List<_CategoryGame>>{};

  /// 收藏 / 统计 / 已安装应用变化时自增，使全部派生缓存失效。
  int _derivedEpoch = 0;

  void _invalidateDerived() {
    _derivedEpoch++;
    _derivedCache.clear();
  }

  String _derivedKey(String kind, [String extra = '']) =>
      '$kind|${LibraryController.instance.snapshot.revision}|'
      '$_derivedEpoch|$extra';

  /// 「当前视图可见游戏」的缓存键：随分类 / 平台 / 搜索 / 筛选变化。
  String _visibleKey() => _derivedKey(
    'visible',
    '$_category|$_selected|$_query|${identityHashCode(_filter)}',
  );

  List<_CategoryGame> _cachedGames(
    String key,
    List<_CategoryGame> Function() build,
  ) {
    final hit = _derivedCache[key];
    if (hit != null) return hit;
    // 状态变化频率远低于构建频率：超限时整体清空即可，无需 LRU。
    if (_derivedCache.length > 32) _derivedCache.clear();
    final value = List<_CategoryGame>.unmodifiable(build());
    _derivedCache[key] = value;
    return value;
  }

  /// 当前搜索词（由顶部搜索按钮的弹窗写入，实时过滤当前平台 / 分类）。
  String _query = '';

  /// 当前筛选条件。
  GameQueryFilter _filter = const GameQueryFilter();

  /// 筛选面板可选项（年份 / 类型 / 平台），整库变化时重建。
  GameFacets _facets = const GameFacets(
    years: <int>[],
    genres: <String>[],
    platforms: <String>[],
  );

  /// 手柄提示策略：auto（检测到手柄才显示）/ always / off。
  String _gamepadHintMode = 'auto';

  /// 手柄按键映射：设置页修改后立即生效。
  GamepadBindings _bindings = GamepadBindings.defaults;

  /// 是否已经检测到手柄按键。提示只受设置页的开关控制，底栏不再单独提供
  /// 「关闭」按钮，避免误触后无法恢复。
  bool _gamepadDetected = false;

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

  /// 当前是否显示底栏手柄提示（仅由设置页的开关决定）。
  bool get _shouldShowGamepadHint {
    switch (_gamepadHintMode) {
      case 'always':
        return true;
      case 'off':
        return false;
      default:
        return _gamepadDetected;
    }
  }

  /// 库页根焦点：必须是 [FocusScopeNode]。
  ///
  /// 普通 [FocusNode] 会被方向键遍历当成候选，而它的矩形是整个页面，导致
  /// 从卡片往左右移动时「吸」回根节点——焦点高亮随之消失，看起来就是
  /// 「网格视图里选不中游戏卡片」。作用域节点不参与命中，只作为遍历起点。
  late final FocusScopeNode _gamepadFocus;

  /// 顶栏的「筛选」按钮。
  ///
  /// 落在筛选上，按 ← 是搜索、按 → 是切换视图，顶栏所有按钮都能碰到。
  final FocusNode _toolbarFocus = FocusNode(debugLabel: 'toolbar-entry');

  /// 顶栏「搜索」按钮：X 键的落点。
  ///
  /// 需求是「X 只把焦点送到右上角的搜索 / 筛选 / 视图切换按钮处」，
  /// 落在最左侧的搜索上，← / → 就能把三个按钮都走一遍。
  final FocusNode _searchFocus = FocusNode(debugLabel: 'toolbar-search');

  /// 顶栏按钮组的宿主节点（自身不可聚焦）。
  ///
  /// 只用来判定「焦点是不是还在工具栏里」——按键要冒泡到工具栏这一层
  /// 才能被 [_handleToolbarKey] 接住，退出工具栏时也据此还原焦点。
  final FocusNode _toolbarHostFocus = FocusNode(
    debugLabel: 'toolbar-host',
    skipTraversal: true,
    canRequestFocus: false,
  );

  /// 左侧常驻选项栏的宿主节点（自身不可聚焦）。
  ///
  /// 用来判定焦点是否被锁在选项栏内：方向键在栏内上下移动，
  /// 但不管怎么按都不会移出栏外，只有 B 键能把焦点还回内容区。
  final FocusNode _railHostFocus = FocusNode(
    debugLabel: 'side-menu-rail-host',
    skipTraversal: true,
    canRequestFocus: false,
  );

  /// 视图切换按钮的焦点节点。
  ///
  /// 必须显式持有：切换布局会让整个内容区重建，如果按钮用自动生成的节点，
  /// 重建后焦点会掉回路由作用域，手柄就「按一下 A 之后方向键全失灵」。
  /// 保持同一个节点，切换后焦点仍停在按钮上，← / ↓ 能继续走回内容区。
  final FocusNode _viewModeFocus = FocusNode(debugLabel: 'view-mode');

  /// 是否已排入「把焦点交给内容区第一款游戏」的帧尾任务。
  ///
  /// 只是在 build 里排队一次，避免每帧重复调度。
  bool _cardFocusScheduled = false;

  /// 主界面「连按两次 B 退出」：第一次按下后置位，超时自动复位。
  bool _exitArmed = false;
  Timer? _exitTimer;

  /// 常驻选项栏的第一项：按 START 时焦点落到这里。
  final FocusNode _railFocus = FocusNode(debugLabel: 'side-menu-rail-first');

  /// 进入常驻选项栏之前持有焦点的那张卡片：按 B 时原样还回去，
  /// 免得「START → B」把选中的游戏跳回列表第一张。
  FocusNode? _lastCardNode;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gamepadFocus = FocusScopeNode(debugLabel: 'gamepad');
    PlaytimeService.instance.addListener(_loadStats);
    FavoritesService.instance.addListener(_onFavoritesChanged);
    LibraryController.instance.addListener(_onLibraryChanged);
    GamepadBindingService.instance.addListener(_onBindingsChanged);
    // 设置页切换「背景随卡片同人图变化」后，回到主界面立即按新开关重算背景。
    AppTheme.carouselBackdropFollow.addListener(_scheduleBackdropSync);
    _loadBindings();
    _loadCategoryVisibility();
    _loadViewMode();
    _loadGridColumns();
    _loadGamepadHint();
    // 主界面是副屏的默认内容来源：先接管内容权，焦点卡片变化时再推送。
    DualScreenService.instance.claim(this, null);
    _load();
    // 启动时库页要等「存储权限检查」结束才挂载，那时路由作用域早已拿走焦点，
    // FocusScope 的 autofocus 不会再生效：表现就是启动后手柄完全没反应，
    // 必须先点一下屏幕。这里在首帧后主动把焦点收进库页。
    _restoreGamepadFocus();
    // 十字键被手柄报成轴（AXIS_HAT_X/Y）时没有任何 KeyEvent，页面里的
    // 方向键语义收不到，只能通过这个钩子接住。见 [GamepadDirectionHooks]。
    GamepadDirectionHooks.add(_handleAxisDirection);
  }

  /// 把输入焦点收回库页作用域。
  ///
  /// 冷启动、从详情页 / 设置页返回、从模拟器或其它应用回到前台时，焦点都可能
  /// 落在路由作用域上。此时按键事件只会被系统 Shortcuts 当成作用域遍历，
  /// 页面的 [_handleGamepadKey] 根本收不到，用户看到的就是「手柄失灵，点一下
  /// 屏幕才恢复」。统一用这个方法在首帧后补一次焦点。
  ///
  /// 帧尾补一次、返回动画结束后再补一次：从详情页 pop 回来时，本页的
  /// `isCurrent` 在转场结束前可能仍是 false，只有帧尾这一次尝试会落空，
  /// 于是「回到主界面后方向键又失灵、副屏也停在品牌页」。
  void _restoreGamepadFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _claimGamepadFocus());
    Timer(const Duration(milliseconds: 320), _claimGamepadFocus);
  }

  /// [_restoreGamepadFocus] 的单次尝试：幂等，已经持焦时什么都不做。
  void _claimGamepadFocus() {
    if (!mounted) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!_gamepadFocus.hasFocus) {
      _gamepadFocus.requestFocus();
      _scheduleInitialCardFocus();
    }
    // 焦点变化后再按「此刻停在哪儿」投放一次副屏内容：焦点已经落回某张
    // 卡片时，副屏立刻显示它的简介与视频，而不是停在品牌页。
    _restoreSecondary();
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
    _loadGridColumns();
    _loadGamepadHint();
    // 静默刷新数据，避免返回设置页后整屏闪一次扫描动画。
    _refreshIfAccessible();
    // 从详情页 / 设置页返回：重新接管副屏，恢复焦点游戏的简介与视频。
    _restoreSecondary();
    // 从其它页面返回后重新把焦点收回库页。
    _restoreGamepadFocus();
  }

  /// 读取手柄映射（设置页可重新绑定，保存后立即生效）。
  Future<void> _loadBindings() async {
    await GamepadBindingService.instance.load();
    if (!mounted) return;
    final bindings = GamepadBindingService.instance.bindings;
    if (bindings == _bindings) return;
    setState(() => _bindings = bindings);
  }

  void _onBindingsChanged() {
    final bindings = GamepadBindingService.instance.bindings;
    if (!mounted || bindings == _bindings) return;
    setState(() => _bindings = bindings);
  }

  /// 读取「手柄按键提示」策略（设置页可改为自动 / 始终 / 关闭）。
  Future<void> _loadGamepadHint() async {
    final mode = await PreferencesService.gamepadHint;
    if (!mounted || mode == _gamepadHintMode) return;
    setState(() => _gamepadHintMode = mode);
  }

  /// 读取「最近游玩 / 收藏」分类的显隐与「选项」菜单常驻设置。
  Future<void> _loadCategoryVisibility() async {
    final recent = await PreferencesService.showRecentCategory;
    final favorite = await PreferencesService.showFavoriteCategory;
    final apps = await PreferencesService.showAppsCategory;
    final pinned = await PreferencesService.pinnedSideMenu;
    if (!mounted) return;
    setState(() {
      _showRecent = recent;
      _showFavorite = favorite;
      _showApps = apps;
      _pinnedMenu = pinned;
      // 关闭了当前正在浏览的分类时，回到平台视图。
      if (_category == 'recent' && !recent) _category = null;
      if (_category == 'favorite' && !favorite) _category = null;
      if (_category == 'apps' && !apps) _category = null;
    });
    if (apps && !_appsLoaded) _loadInstalledApps();
  }

  /// 读取手机已安装的应用；[refresh] 用于重新进入该分类时发现新装 / 卸载。
  Future<void> _loadInstalledApps({bool refresh = false}) async {
    final apps = await InstalledAppsService.instance.load(refresh: refresh);
    if (!mounted) return;
    _invalidateDerived();
    setState(() {
      _installedApps = apps;
      _appsLoaded = true;
    });
  }

  /// 把已安装应用包装成一个虚拟平台，复用网格 / 轮播的展示逻辑。
  List<_CategoryGame> _appsGames() {
    if (_installedApps.isEmpty) return const <_CategoryGame>[];
    return _cachedGames(_derivedKey('apps'), () {
      final platform = PlatformLibrary(
        directory: _appsDirectory,
        platform: '已安装应用',
        games: <GameEntry>[
          for (final app in _installedApps)
            GameEntry(
              name: app.label,
              file: app.packageName,
              cover: app.iconPath,
              developer: app.packageName,
            ),
        ],
      );
      return <_CategoryGame>[
        for (final game in platform.games) _CategoryGame(platform, game),
      ];
    });
  }

  void _onFavoritesChanged() {
    // 收藏变化会影响「收藏」分类与搜索 / 筛选结果的收藏标记。
    _invalidateDerived();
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
      _invalidateDerived();
      setState(_statsCache.clear);
      return;
    }
    final epoch = ++_statsEpoch;
    final updated = await PlaytimeService.instance.statsForKeys(keys);
    if (!mounted || epoch != _statsEpoch) return;
    // 统计变化会影响「最近游玩」、通关筛选与卡片时长角标。
    _invalidateDerived();
    setState(
      () => _statsCache
        ..clear()
        ..addAll(updated),
    );
  }

  int _playSecondsOf(PlatformLibrary platform, GameEntry game) {
    final key = PlaytimeService.gameKeyOf(platform, game);
    return _statsCache[key]?.playSeconds ?? 0;
  }

  /// 收藏分类：聚合所有平台中被收藏的游戏。
  List<_CategoryGame> _favoriteGames() {
    return _cachedGames(_derivedKey('favorite'), () {
      final result = <_CategoryGame>[];
      final keys = FavoritesService.instance.keys;
      for (final platform in _platforms) {
        for (final game in platform.games) {
          if (keys.contains(FavoritesService.gameKeyOf(platform, game))) {
            result.add(_CategoryGame(platform, game));
          }
        }
      }
      return result;
    });
  }

  /// 最近游玩分类：取有游玩记录的游戏，按最近游玩时间倒序，最多 30 款。
  List<_CategoryGame> _recentGames() {
    return _cachedGames(_derivedKey('recent'), () {
      final entries = <_CategoryGame>[];
      for (final platform in _platforms) {
        for (final game in platform.games) {
          final stats = _statsCache[PlaytimeService.gameKeyOf(platform, game)];
          if (stats != null && stats.playCount > 0) {
            entries.add(_CategoryGame(platform, game));
          }
        }
      }
      entries.sort((a, b) {
        final ta =
            _statsCache[a.key]?.lastPlayedAt?.millisecondsSinceEpoch ?? 0;
        final tb =
            _statsCache[b.key]?.lastPlayedAt?.millisecondsSinceEpoch ?? 0;
        return tb.compareTo(ta);
      });
      return entries.take(30).toList();
    });
  }

  /// 读取网格每行卡片数（0 为自动）。
  Future<void> _loadGridColumns() async {
    final columns = await PreferencesService.gridColumns;
    if (!mounted || columns == _gridColumns) return;
    setState(() => _gridColumns = columns);
  }

  Future<void> _loadViewMode() async {
    final mode = await PreferencesService.libraryViewMode;
    if (!mounted) return;
    // 旧版本可能保存过已被移除的 `list`：统一回退为网格视图。
    setState(() => _viewMode = mode == 'carousel' ? 'carousel' : 'grid');
  }

  Future<void> _setViewMode(String mode) async {
    setState(() {
      _viewMode = mode;
      // 切换布局后旧卡片已销毁，焦点记录随之失效。
      _focusedEntry = null;
      _carouselIndex = 0;
    });
    // 两种视图的副屏策略不同（轮播不自动投放居中卡片），切换后立刻同步，
    // 免得上一种视图的内容和视频继续留在副屏上。
    _restoreSecondary();
    // 按 A 切换后焦点还停在切换按钮上，旧卡片也随旧视图一起销毁了。先退出
    // 按钮，帧尾再交给新视图的第一款游戏：一次按键切完就能继续用方向键选
    // 游戏，不必再按 ↑ 或摸一下屏幕。触摸点击不抢焦点。
    if (_viewModeFocus.hasFocus) {
      _gamepadFocus.requestFocus();
      _scheduleInitialCardFocus();
    }
    await PreferencesService.setLibraryViewMode(mode);
  }

  IconData get _viewModeIcon => _viewMode == 'carousel'
      ? Icons.view_carousel_outlined
      : Icons.grid_view_outlined;

  // ---------------------------------------------------------------------------
  // 搜索 / 筛选
  // ---------------------------------------------------------------------------

  /// 对一组游戏应用搜索词与筛选条件。
  ///
  /// 网格 / 轮播 / 虚拟分类全部走这里，保证各视图看到同一批结果。
  List<_CategoryGame> _decorateGames(Iterable<_CategoryGame> source) {
    final terms = splitQueryTerms(_query);
    final favoriteKeys = FavoritesService.instance.keys;
    final matched = <(_CategoryGame, GameQueryItem)>[];

    for (final entry in source) {
      final game = entry.game;
      if (!matchesQuery(game, entry.platform.platform, terms)) continue;

      final key = entry.key;
      final stats = _statsCache[key];
      final item = GameQueryItem(
        game: game,
        platformName: entry.platform.platform,
        key: key,
        favorite: favoriteKeys.contains(key),
        completed: stats?.completed ?? false,
        playCount: stats?.playCount ?? 0,
        playSeconds: stats?.playSeconds ?? 0,
        lastPlayedAt: stats?.lastPlayedAt,
      );
      if (!matchesFilter(item, _filter)) continue;
      matched.add((entry, item));
    }

    // 顺序跟随 TOML / 目录扫描，不再提供额外排序。
    return matched.map((pair) => pair.$1).toList();
  }

  /// 顶部搜索按钮：弹出搜索框，输入即时过滤下方卡片。
  Future<void> _openSearchDialog() async {
    final controller = TextEditingController(text: _query);
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final matchedCount = _matchCount(_query);
            return _dismissOnBack(
              dialogContext,
              AlertDialog(
                backgroundColor: AppTheme.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
                titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                contentPadding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                title: Text(
                  '搜索游戏',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                content: SizedBox(
                  width: 360,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: controller,
                        textInputAction: TextInputAction.search,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 13.5,
                        ),
                        onChanged: (value) {
                          // 弹窗外的列表立即按新关键词过滤，弹窗内的
                          // 命中数量提示同步刷新。
                          setState(() => _query = value);
                          setDialogState(() {});
                        },
                        onSubmitted: (_) =>
                            Navigator.of(dialogContext).maybePop(),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '名称 / 文件名 / 开发商 / 平台',
                          hintStyle: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 12.5,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 18,
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: '清除搜索',
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: kMinTouchTarget,
                                    minHeight: kMinTouchTarget,
                                  ),
                                  onPressed: () {
                                    controller.clear();
                                    setState(() => _query = '');
                                    setDialogState(() {});
                                  },
                                ),
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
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
                            borderSide: BorderSide(
                              color: AppTheme.accent,
                              width: 1.2,
                            ),
                          ),
                          filled: true,
                          fillColor: AppTheme.subtleFill,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _query.isEmpty
                            ? '支持拼音首字母，例如「kdyx」可匹配「口袋妖怪」'
                            : '匹配到 $matchedCount 个游戏',
                        style: TextStyle(
                          color: _query.isEmpty
                              ? AppTheme.textSecondary
                              : AppTheme.accent,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () {
                      controller.clear();
                      setState(() => _query = '');
                      setDialogState(() {});
                    },
                    child: const Text('清除'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('完成'),
                  ),
                ],
              ),
            );
          },
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  /// 让弹窗 / 底部面板响应手柄「返回」与「搜索」键（以及键盘 Esc）。
  ///
  /// 弹窗是独立路由，库页的按键处理收不到事件；不额外包一层的话，手柄用户
  /// 打开搜索框后只能靠触屏退出。
  Widget _dismissOnBack(BuildContext context, Widget child) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        SingleActivator(_bindings.keyOf(GamepadAction.back)): () =>
            Navigator.of(context).maybePop(),
        SingleActivator(_bindings.keyOf(GamepadAction.search)): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: child,
    );
  }

  /// 搜索词命中的游戏数量，用于搜索框内的即时提示。
  int _matchCount(String query) {
    final terms = splitQueryTerms(query);
    return _visibleGames()
        .where((item) => matchesQuery(item.game, item.platform.platform, terms))
        .length;
  }

  /// 工具条上的小图标按钮（带可选角标）。
  Widget _toolbarIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    int badge = 0,
    bool active = false,
    FocusNode? focusNode,
  }) {
    return Tooltip(
      message: tooltip,
      child: FocusGlow(
        radius: 10,
        child: InkWell(
          focusNode: focusNode,
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  icon,
                  size: 19,
                  color: (badge > 0 || active)
                      ? AppTheme.accent
                      : AppTheme.textPrimary,
                ),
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
                          color: AppTheme.onAccent,
                          fontSize: 11,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterButton() {
    return _toolbarIcon(
      // ↑ 从内容区跳到顶栏时的落点。落在筛选上，按 ← 是搜索、
      // 按 → 是视图切换，顶栏三个按钮都能走到。
      focusNode: _toolbarFocus,
      icon: Icons.filter_alt_outlined,
      tooltip: _filter.isActive ? '筛选（${_filter.activeCount} 项生效）' : '筛选',
      badge: _filter.activeCount,
      onTap: _openFilterSheet,
    );
  }

  /// 视图切换按钮：手柄按一次 A 就直接换布局。
  ///
  /// 早期用 PopupMenuButton，手柄得先按 A 打开菜单、再按一次 A 选中，
  /// 而且菜单关闭后焦点会掉回路由作用域（方向键随即失灵）。改成一个普通
  /// 按钮后，一次按键完成切换，焦点也留在同一个节点上。
  Widget _viewModeButton() {
    final carousel = _viewMode == 'carousel';
    return _toolbarIcon(
      icon: _viewModeIcon,
      tooltip: carousel ? '切换为网格视图' : '切换为轮播图视图',
      active: carousel,
      focusNode: _viewModeFocus,
      onTap: () => _setViewMode(carousel ? 'grid' : 'carousel'),
    );
  }

  /// 顶部搜索按钮：弹出搜索框，输入即时过滤下方卡片。
  Widget _searchButton() {
    return _toolbarIcon(
      // X 键的落点：进顶栏后从搜索开始，← / → 就能走遍三个按钮。
      focusNode: _searchFocus,
      icon: Icons.search_rounded,
      tooltip: _query.isEmpty ? '搜索' : '搜索：$_query',
      active: _query.isNotEmpty,
      onTap: _openSearchDialog,
    );
  }

  Future<void> _openFilterSheet() async {
    var draft = _filter;
    final applied = await showModalBottomSheet<GameQueryFilter>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          Widget section(String title, List<Widget> chips) {
            if (chips.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: chips),
                ],
              ),
            );
          }

          Widget choice(String label, bool selected, VoidCallback onTap) =>
              GlassChip(label: label, selected: selected, onTap: onTap);

          /// 多选筛选项：点一次加入、再点一次移除。
          Widget multiChip(
            String label,
            Set<String> current,
            void Function(Set<String>) update,
          ) {
            final selected = current.contains(label);
            return GlassChip(
              label: label,
              selected: selected,
              onTap: () => setSheetState(() {
                final next = Set<String>.from(current);
                if (!next.remove(label)) next.add(label);
                update(next);
              }),
            );
          }

          updatePlatforms(Set<String> next) =>
              draft = draft.copyWith(platforms: next);
          updateYears(Set<String> next) => draft = draft.copyWith(
            years: next.map(int.tryParse).whereType<int>().toSet(),
          );
          updateGenres(Set<String> next) =>
              draft = draft.copyWith(genres: next);

          return _dismissOnBack(
            sheetContext,
            SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.82,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '筛选',
                              style: TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => setSheetState(
                              () => draft = const GameQueryFilter(),
                            ),
                            child: const Text('重置'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (_facets.platforms.length > 1)
                        section('平台', [
                          choice(
                            '全部',
                            draft.platforms.isEmpty,
                            () => setSheetState(
                              () => updatePlatforms(<String>{}),
                            ),
                          ),
                          for (final platform in _facets.platforms)
                            multiChip(
                              platform,
                              draft.platforms,
                              updatePlatforms,
                            ),
                        ]),
                      if (_facets.years.isNotEmpty)
                        section('年份', [
                          choice(
                            '全部',
                            draft.years.isEmpty,
                            () => setSheetState(() => updateYears(<String>{})),
                          ),
                          for (final year in _facets.years)
                            multiChip(
                              '$year',
                              draft.years.map((y) => '$y').toSet(),
                              updateYears,
                            ),
                        ]),
                      if (_facets.genres.isNotEmpty)
                        section('类型', [
                          choice(
                            '全部',
                            draft.genres.isEmpty,
                            () => setSheetState(() => updateGenres(<String>{})),
                          ),
                          for (final genre in _facets.genres)
                            multiChip(genre, draft.genres, updateGenres),
                        ]),
                      section('收藏', [
                        choice(
                          '全部',
                          !draft.favoriteOnly,
                          () => setSheetState(
                            () => draft = draft.copyWith(favoriteOnly: false),
                          ),
                        ),
                        choice(
                          '仅收藏',
                          draft.favoriteOnly,
                          () => setSheetState(
                            () => draft = draft.copyWith(favoriteOnly: true),
                          ),
                        ),
                      ]),
                      section('通关', [
                        choice(
                          '全部',
                          !draft.completedOnly && !draft.uncompletedOnly,
                          () => setSheetState(
                            () => draft = draft.copyWith(
                              completedOnly: false,
                              uncompletedOnly: false,
                            ),
                          ),
                        ),
                        choice(
                          '已通关',
                          draft.completedOnly,
                          () => setSheetState(
                            () => draft = draft.copyWith(completedOnly: true),
                          ),
                        ),
                        choice(
                          '未通关',
                          draft.uncompletedOnly,
                          () => setSheetState(
                            () => draft = draft.copyWith(uncompletedOnly: true),
                          ),
                        ),
                      ]),
                      section('游玩状态', [
                        for (final entry in _playedFilterLabels.entries)
                          choice(
                            entry.value,
                            draft.played == entry.key,
                            () => setSheetState(
                              () => draft = draft.copyWith(played: entry.key),
                            ),
                          ),
                      ]),
                      section('搜刮', [
                        choice(
                          '全部',
                          draft.scraped == null,
                          () => setSheetState(
                            () => draft = draft.copyWith(clearScraped: true),
                          ),
                        ),
                        choice(
                          '已搜刮',
                          draft.scraped == true,
                          () => setSheetState(
                            () => draft = draft.copyWith(scraped: true),
                          ),
                        ),
                        choice(
                          '待搜刮',
                          draft.scraped == false,
                          () => setSheetState(
                            () => draft = draft.copyWith(scraped: false),
                          ),
                        ),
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
              ),
            ),
          );
        },
      ),
    );
    if (!mounted || applied == null) return;
    setState(() => _filter = applied);
  }

  /// 当前视图能否使用轮播。
  ///
  /// 轮播按「一款一页」展示，无法表达过滤后的稀疏结果，因此有搜索或
  /// 筛选时统一回退为网格；平台视图与「最近游玩 / 收藏」分类共用该判断。
  bool get _canUseCarousel =>
      _viewMode == 'carousel' && _query.trim().isEmpty && !_filter.isActive;

  /// 当前视图（平台或虚拟分类）经搜索 / 筛选后的游戏。
  ///
  /// 轮播翻页 / 背景同步 / 搜索计数都会调用这里，结果按当前状态缓存，
  /// 避免一次翻页就把整库重新过滤一遍。
  List<_CategoryGame> _visibleGames() {
    return _cachedGames(_visibleKey(), () {
      if (_category == null) {
        if (_platforms.isEmpty) return <_CategoryGame>[];
        final platform = _platforms[_selected];
        return _decorateGames(
          platform.games.map((game) => _CategoryGame(platform, game)),
        );
      }
      final source = switch (_category) {
        'favorite' => _favoriteGames(),
        'apps' => _appsGames(),
        _ => _recentGames(),
      };
      return _decorateGames(source);
    });
  }

  @override
  void dispose() {
    GamepadDirectionHooks.remove(_handleAxisDirection);
    WidgetsBinding.instance.removeObserver(this);
    DualScreenService.instance.release(this);
    PlaytimeService.instance.removeListener(_loadStats);
    FavoritesService.instance.removeListener(_onFavoritesChanged);
    LibraryController.instance.removeListener(_onLibraryChanged);
    GamepadBindingService.instance.removeListener(_onBindingsChanged);
    AppTheme.carouselBackdropFollow.removeListener(_scheduleBackdropSync);
    // 离开主界面时把轮播同人图背景收回去，避免影响其他页面。
    AppTheme.carouselBackdrop.value = null;
    _exitTimer?.cancel();
    _gamepadFocus.dispose();
    _toolbarFocus.dispose();
    _searchFocus.dispose();
    _toolbarHostFocus.dispose();
    _viewModeFocus.dispose();
    _railFocus.dispose();
    _railHostFocus.dispose();
    super.dispose();
  }

  /// 手柄按键：A 确认、B 返回、X 搜索、←/→ 切换游戏、L/R 切换标签、
  /// START 打开选项菜单。
  ///
  /// 已处理的按键返回 `KeyEventResult.handled`，阻止事件继续冒泡到 `Shortcuts`
  /// （默认把 A / Enter 映射成 ActivateIntent），避免一次按键既打开游戏又触发
  /// 卡片自身的点击。
  KeyEventResult _handleGamepadKey(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 只有真正的手柄按键才把底栏提示「点亮」，键盘操作不占用底栏空间。
    if (!_gamepadDetected &&
        (_gamepadKeys.contains(key) || _bindings.actionOf(key) != null)) {
      setState(() => _gamepadDetected = true);
    }

    // 先用用户自定义映射判定，再回落键盘别名（Enter / Esc / Q / E / `/`）。
    final action = _bindings.actionOf(key);
    // 焦点停在左侧选项栏里：这里只放行「上下移动 / A / B / START」，
    // 其余按键（L/R 切标签、X 去顶栏……）一律吞掉，保证焦点不会离开选项栏。
    if (_isRailNode(FocusManager.instance.primaryFocus)) {
      if (action == GamepadAction.back ||
          key == LogicalKeyboardKey.escape) {
        return _handleBack();
      }
      if (action == GamepadAction.open || key == LogicalKeyboardKey.enter) {
        // 交给选项栏图标自己响应 ActivateIntent。
        return KeyEventResult.ignored;
      }
      if (action == GamepadAction.menu) {
        _focusPinnedMenu();
        return KeyEventResult.handled;
      }
      final railDirection = _directionOf(key);
      if (railDirection != null) {
        return _handleDirection(railDirection)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    // 除 B / Esc 之外的任何按键都会打断「连按两次 B 退出」的预备状态。
    if (action != GamepadAction.back && key != LogicalKeyboardKey.escape) {
      _disarmExit();
    }
    switch (action) {
      case GamepadAction.open:
        return _openFocusedGame();
      case GamepadAction.back:
        return _handleBack();
      case GamepadAction.search:
        // X 只负责把焦点送到右上角的搜索 / 筛选 / 视图切换按钮，不弹窗；
        // 到了那里再按 A 才会打开搜索框。
        _focusToolbarSearch();
        return KeyEventResult.handled;
      case GamepadAction.prevGame:
        // 焦点停在顶栏按钮 / 标签上时，左右键先交给焦点遍历（在按钮之间
        // 移动），否则用户一旦走进工具栏就再也横移不了，只能靠 B 退回。
        return _handleDirection(TraversalDirection.left)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      case GamepadAction.nextGame:
        return _handleDirection(TraversalDirection.right)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      // L / R 走的是「顶部标签条」的顺序：最近游玩 → 收藏 → 已安装应用 →
      // 各平台。以前直接按平台取模，导致这两个键永远到不了分类标签。
      case GamepadAction.prevPlatform:
        _switchTab(-1, refocus: true);
        return KeyEventResult.handled;
      case GamepadAction.nextPlatform:
        _switchTab(1, refocus: true);
        return KeyEventResult.handled;
      case GamepadAction.menu:
        // 选项栏已经常驻在左侧：START 只把焦点送进去，不再弹一次同样的菜单。
        if (_pinnedMenu) {
          _focusPinnedMenu();
          return KeyEventResult.handled;
        }
        _openSideMenu();
        return KeyEventResult.handled;
      case null:
        break;
    }

    // 方向键（含用户把其它键重绑成方向的情况）：与原生「轴」输入共用同一套
    // 语义，见 [_handleDirection]。
    final direction = _directionOf(key);
    if (direction != null) {
      return _handleDirection(direction)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter) {
      // Enter 也是卡片 / 按钮的默认激活键：子级持有焦点时交给它自己处理。
      if (_childHasFocus) return KeyEventResult.ignored;
      return _openFocusedGame();
    }
    if (key == LogicalKeyboardKey.escape) return _handleBack();
    if (key == LogicalKeyboardKey.slash) {
      _openSearchDialog();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyQ) {
      _switchPlatform(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyE) {
      _switchPlatform(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 把焦点落到内容区的第一个条目（轮播优先），返回是否已接管这次方向键。
  ///
  /// 内容区「没有任何控件被选中」时（刚启动、刚返回、卡片节点被重建、路由
  /// 作用域持焦），方向键的语义是空的：↑ 会被顶栏接走、←/→ 在空选区里空转，
  /// 用户看到的就是「上下左右完全没反应」。所以进到这个状态先补一次焦点，
  /// 而不是依赖 `nextFocus()`——后者在焦点本来就停在作用域上时可能退化成
  /// 「聚焦作用域自己」，同样看着像没反应。
  bool _focusFirstInContent() {
    if (!mounted) return false;
    // 轮播自己持有一个可聚焦节点（debugLabel 为 `carousel`），它同样是本页
    // 作用域的遍历后代，所以网格 / 轮播两种视图用同一条路径就能落到正确落点。
    if (focusFirstControlIn(_gamepadFocus)) return true;
    if (!_gamepadFocus.hasFocus) {
      _gamepadFocus.requestFocus();
    }
    return false;
  }

  /// 方向键语义，键盘方向键 / 手柄十字键 / 原生「轴」事件共用。
  ///
  /// 返回 true 表示已消费：←/→ 切换游戏、↑ 在内容区内部移动。
  /// 返回 false 时事件继续冒泡，由 [moveFocusInDirection] 做默认遍历。
  bool _handleDirection(TraversalDirection direction) {
    final primary = FocusManager.instance.primaryFocus;
    // 焦点被锁在左侧选项栏里：↑/↓ 在栏内移动，走到头也不外溢；
    // ←/→ 同样不外溢（栏是单列，横移没有意义）。只有 B 能离开。
    if (_isRailNode(primary)) {
      if ((direction == TraversalDirection.up ||
              direction == TraversalDirection.down) &&
          primary != null) {
        primary.focusInDirection(direction);
      }
      return true;
    }
    // 焦点在顶栏工具栏里：↑ 到头（无操作）、↓ 回内容区、←/→ 在按钮间移动。
    if (_isToolbarNode(primary)) {
      switch (direction) {
        case TraversalDirection.up:
          return true;
        case TraversalDirection.down:
          _returnFocusToContent();
          return true;
        case TraversalDirection.left:
        case TraversalDirection.right:
          // 返回 false：交给默认的焦点遍历（工具栏自己的遍历分组内横移），
          // 走到头也找不到候选，焦点自然留在工具栏里。
          return false;
      }
    }
    // 内容区还没有选中项：先用这一下方向键把焦点补进内容区，避免「按了没反应」。
    if (primary is FocusScopeNode) {
      final focused = _focusFirstInContent();
      // 轮播视图没有「逐张可停留的卡片焦点」：只补焦点不翻页的话，焦点落到轮播
      // 节点上、画面仍停在第一张，用户会觉得左右键完全没反应（正是「打开 app 后
      // 轮播左右键切不了卡」的现象）。所以轮播模式下，这一下方向键在补完焦点后
      // 直接翻一页；网格模式保持「先选中第一张」不变。
      if (focused &&
          _canUseCarousel &&
          (direction == TraversalDirection.left ||
              direction == TraversalDirection.right)) {
        _stepGame(direction == TraversalDirection.left ? -1 : 1);
      }
      return focused;
    }
    switch (direction) {
      case TraversalDirection.left:
      case TraversalDirection.right:
        final delta = direction == TraversalDirection.left ? -1 : 1;
        // 轮播没有「逐张可停留的卡片焦点」，居中页本身就是选中项：
        // 只要轮播可用就直接翻页，不再要求焦点恰好落在轮播节点上。
        //
        // 之前这里先看 `_focusOnChrome`：换平台时轮播会随 key 重建，旧焦点
        // 节点随组件销毁、焦点掉回页面作用域或干脆停在一个已失效的节点上，
        // 于是左右键被当成「在按钮之间横移」，看起来就是「切不了上一款 /
        // 下一款」——必须先切一次网格视图（那里会显式补焦点）才恢复。
        if (_canUseCarousel && _carouselController.isAttached) {
          // 焦点确实停在顶栏 / 侧栏按钮上时，仍先让它在按钮间移动；
          // 移动不了（走到头）就落回内容区翻页，保证这次按键不会凭空消失。
          final primary = FocusManager.instance.primaryFocus;
          if (_isChromeNode(primary)) {
            if (primary!.focusInDirection(direction)) return true;
            _focusFirstInContent();
          }
          return _stepGame(delta) == KeyEventResult.handled;
        }
        // 网格视图：焦点停在顶栏按钮 / 标签 / 侧栏上时，左右键交给焦点遍历，
        // 否则用户一旦走进工具栏就再也横移不了。
        if (_focusOnChrome) return false;
        return _stepGame(delta) == KeyEventResult.handled;
      case TraversalDirection.up:
        // ↑：只在内容区内部往上走（网格的上一行）。
        //
        // 这里刻意不再「走到头就跳顶栏」：需求是方向键只能操控游戏卡片，
        // 顶栏属于另一个入口（X 键聚焦），否则焦点会在卡片 / 顶栏之间乱跳。
        // 走到最上面一行后返回 false，交给默认遍历；内容区外没有候选，
        // 于是这次按键什么也不做，焦点稳定停在卡片上。
        if (primary == null || identical(primary, _gamepadFocus)) return false;
        primary.focusInDirection(TraversalDirection.up);
        return true;
      case TraversalDirection.down:
        return false;
    }
  }

  /// 上下左右四个方向键（手柄方向键与键盘方向键是同一组逻辑键）。
  static TraversalDirection? _directionOf(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowUp) return TraversalDirection.up;
    if (key == LogicalKeyboardKey.arrowDown) return TraversalDirection.down;
    if (key == LogicalKeyboardKey.arrowLeft) return TraversalDirection.left;
    if (key == LogicalKeyboardKey.arrowRight) return TraversalDirection.right;
    return null;
  }

  /// 原生「轴」方向（十字键被报成 hat 的手柄）：没有 KeyEvent，只能从这里进来。
  ///
  /// 只在库页处于栈顶时消费，被设置页 / 对话框盖住时把方向留给它们。
  bool _handleAxisDirection(TraversalDirection direction) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    return _handleDirection(direction);
  }

  /// 焦点是否停在「页面控件」上（顶栏的搜索 / 筛选 / 视图切换、标签条、
  /// 侧栏菜单……）。
  ///
  /// 这类控件参与方向键遍历，左右键应该移动焦点；而页面根节点、轮播与网格
  /// 卡片上，左右键的语义是「切换游戏」。
  bool get _focusOnChrome {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    // 作用域持焦（内容区还没有任何控件被选中）不算「停在 chrome 上」，
    // 否则左右键会被直接让给默认遍历，在空的内容区里什么也移动不了。
    if (primary is FocusScopeNode) return false;
    if (primary.debugLabel == 'carousel') return false;
    if (_focusedEntry != null) return false;
    return true;
  }

  /// 焦点是否真的停在顶栏 / 侧栏的按钮上（只认内容区作用域之外的节点）。
  ///
  /// 比 [_focusOnChrome] 更严格：换平台 / 分类时视图整块重建，焦点可能短暂
  /// 停在一个已被销毁、父链为空的旧节点上。那种节点既不是 chrome、也不在
  /// 内容区作用域里，[_focusOnChrome] 会把它当 chrome，于是左右键被让给焦点
  /// 遍历，结果什么都不会发生——「轮播里左右键切不了游戏」。
  bool _isChromeNode(FocusNode? node) {
    if (node == null || node is FocusScopeNode) return false;
    if (node.debugLabel == 'carousel') return false;
    if (_isToolbarNode(node) || _isRailNode(node)) {
      return true;
    }
    for (var cursor = node.parent; cursor != null; cursor = cursor.parent) {
      if (identical(cursor, _gamepadFocus)) return false;
      if (identical(cursor, _toolbarHostFocus) ||
          identical(cursor, _railHostFocus)) {
        return true;
      }
    }
    // 父链断掉（节点已销毁 / 从未挂上焦点树）：按内容区处理，
    // 交给翻页逻辑，而不是让这次按键消失。
    return node.parent != null;
  }

  /// 焦点是否停在左侧常驻选项栏内（含栏内图标按钮及其子节点）。
  bool _isRailNode(FocusNode? node) {
    if (node == null || node is FocusScopeNode) return false;
    for (FocusNode? cursor = node; cursor != null; cursor = cursor.parent) {
      if (identical(cursor, _railHostFocus)) return true;
    }
    return false;
  }

  /// 焦点是否停在顶栏工具栏内（搜索 / 筛选 / 视图切换）。
  bool _isToolbarNode(FocusNode? node) {
    if (node == null || node is FocusScopeNode) return false;
    if (identical(node, _searchFocus) ||
        identical(node, _toolbarFocus) ||
        identical(node, _viewModeFocus)) {
      return true;
    }
    for (FocusNode? cursor = node; cursor != null; cursor = cursor.parent) {
      if (identical(cursor, _toolbarHostFocus)) return true;
    }
    return false;
  }

  /// X：把焦点送到顶栏最左侧的搜索按钮（不打开搜索框）。
  ///
  /// 先记下当前卡片，之后按 B 才能原地还回去；从选项栏里按 X 不会走到这里
  /// （[_handleGamepadKey] 已经保证选项栏内焦点不外溢）。
  void _focusToolbarSearch() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null &&
        !identical(primary, _gamepadFocus) &&
        !_isRailNode(primary) &&
        !_isToolbarNode(primary)) {
      _lastCardNode = primary;
    }
    if (_searchFocus.context != null) {
      _searchFocus.requestFocus();
    }
  }

  /// 顶栏工具栏的按键：在 toolbar 内部横向移动、↓/B 回到内容区。
  ///
  /// 工具栏在 body 的焦点作用域之外，页面的 [_handleGamepadKey] 收不到这里的
  /// 事件，所以在工具栏外层补一层转发；↑ 到头不动作，保证焦点不会往上飞出屏幕。
  KeyEventResult _handleToolbarKey(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final action = _bindings.actionOf(key);
    if (action == GamepadAction.back || key == LogicalKeyboardKey.escape) {
      _returnFocusToContent();
      return KeyEventResult.handled;
    }
    if (action == GamepadAction.search ||
        key == LogicalKeyboardKey.slash) {
      // 已经在工具栏里：X 把焦点定位到搜索按钮，重复按下不会打开弹窗。
      _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (action == GamepadAction.menu) {
      _focusPinnedMenu();
      return KeyEventResult.handled;
    }
    // A / Enter 交给按钮自己（ActivateIntent）。
    if (action == GamepadAction.open || key == LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    final direction = _directionOf(key);
    if (direction == null) return KeyEventResult.ignored;
    return _handleDirection(direction)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// A / Enter：打开当前焦点卡片、轮播居中页，或当前视图的第一款游戏。
  KeyEventResult _openFocusedGame() {
    final primary = FocusManager.instance.primaryFocus;
    // 焦点在网格卡片（_focusedEntry 有值）或轮播上时，A 打开游戏本身；
    // 焦点停在工具栏按钮 / 平台标签上时，A 等价于「按下」：触发该控件的
    // ActivateIntent，而不是越过它去打开一款游戏。
    if (_focusOnChrome) {
      final context = primary?.context;
      if (context != null) {
        Actions.maybeInvoke(context, const ActivateIntent());
        return KeyEventResult.handled;
      }
    }
    final target = _gamepadTarget();
    if (target == null) return KeyEventResult.ignored;
    _openGame(target.platform, target.game);
    return KeyEventResult.handled;
  }

  /// B / Esc：逐级「退回」——先清搜索词，再清筛选，最后把焦点收回库页根节点。
  ///
  /// 库页本身是首页，没有上一级页面可退，所以返回语义落在「撤销当前临时状态」上。
  KeyEventResult _handleBack() {
    // 焦点在常驻选项栏 / 顶栏工具栏里：B 的第一语义是「退出这块区域」，
    // 把焦点还给进入前那张卡片，而不是顺手清掉搜索词或筛选项。
    if (_isRailNode(FocusManager.instance.primaryFocus) ||
        _isToolbarNode(FocusManager.instance.primaryFocus)) {
      _returnFocusToContent();
      return KeyEventResult.handled;
    }
    if (_query.isNotEmpty) {
      setState(() => _query = '');
      return KeyEventResult.handled;
    }
    if (_filter.isActive) {
      setState(() => _filter = const GameQueryFilter());
      return KeyEventResult.handled;
    }
    // 焦点在常驻选项栏里（START 送进去的）：B 只负责把焦点还给原来那张卡片，
    // 不打乱轮播位置、也不清掉当前选中，避免「START 再 B」后跳回第一款。
    if (_lastCardNode != null) {
      _returnFocusToContent();
      return KeyEventResult.handled;
    }
    // 焦点在顶栏 / 标签条等其它控件上：B 把焦点收回页面根作用域，
    // 之后方向键重新回到「切换游戏」的语义。
    //
    // 收回焦点后不再直接返回：主界面最外层按 B 的语义始终是「退出应用」，
    // 所以在同一次按键里就把退出预备态点起来。否则焦点刚好在 chrome 上时，
    // 用户要连按三次 B 才会看到提示。
    if (_focusOnChrome) {
      _gamepadFocus.requestFocus();
      _scheduleInitialCardFocus();
      return _handleExitRequest();
    }
    // 已经在主界面最外层：B 变成「退出应用」。需要连按两次，第一次只提示，
    // 避免误触直接把应用关掉。
    //
    // 「轮播翻页 / 网格选中」属于库页的临时状态，顺手收回即可；但退出预备态
    // 必须在同一次按键里就绪 —— 否则停在第二页时用户要按三次 B 才看到提示。
    if (_focusedEntry != null || _carouselIndex != 0) {
      if (_focusedEntry != null) {
        setState(() => _focusedEntry = null);
      }
      _carouselIndex = 0;
      // 焦点回到根节点后，方向键重新回到「切换游戏」的语义。
      _gamepadFocus.requestFocus();
      _scheduleInitialCardFocus();
    }
    return _handleExitRequest();
  }

  /// 主界面连按 B 退出：第一次提醒，2 秒内再按一次才真正退出。
  KeyEventResult _handleExitRequest() {
    if (_exitArmed) {
      _exitArmed = false;
      _exitTimer?.cancel();
      _exitTimer = null;
      AppToast.dismiss();
      // 副屏是独立任务里的另一个 Activity，只 finish 主界面会让下屏留在屏幕上，
      // 所以交给原生统一收尾（关副屏 → 结束主界面任务栈）。
      unawaited(DualScreenService.instance.quitApp());
      return KeyEventResult.handled;
    }
    _exitArmed = true;
    _exitTimer?.cancel();
    _exitTimer = Timer(const Duration(seconds: 2), () {
      _exitArmed = false;
      _exitTimer = null;
    });
    AppToast.show(
      context,
      '再按一次 B 键退出应用',
      icon: Icons.power_settings_new_rounded,
      duration: const Duration(seconds: 2),
    );
    return KeyEventResult.handled;
  }

  /// 取消「连按两次 B 退出」的预备状态。
  ///
  /// 只要中间按下了别的键就不再算连按，避免第一次提示后隔了一会儿误触 B
  /// 直接把应用关掉。
  void _disarmExit() {
    if (!_exitArmed) return;
    _exitArmed = false;
    _exitTimer?.cancel();
    _exitTimer = null;
    AppToast.dismiss();
  }

  /// START：焦点送进常驻选项栏的第一项，并记住原来的卡片以便 B 退回。
  void _focusPinnedMenu() {
    final primary = FocusManager.instance.primaryFocus;
    // 只记住内容区的节点：焦点本来就在选项栏 / 顶栏里时再按 START，
    // 不能把它们自己记成「返回目标」，否则 B 会在两块区域之间来回跳。
    if (primary != null &&
        !identical(primary, _gamepadFocus) &&
        !_isRailNode(primary) &&
        !_isToolbarNode(primary)) {
      _lastCardNode = primary;
    }
    if (_railFocus.context != null) {
      _railFocus.requestFocus();
    }
  }

  /// 把焦点从顶栏 / 选项栏还回内容区：优先回到进入前那张卡片。
  void _returnFocusToContent() {
    final previous = _lastCardNode;
    _lastCardNode = null;
    // 只在目标仍挂在树上、且确实属于内容区时才原样还回去；
    // 节点已随视图重建销毁时退回「内容区第一个可聚焦项」。
    if (previous != null &&
        previous.context != null &&
        !_isRailNode(previous) &&
        !_isToolbarNode(previous)) {
      previous.requestFocus();
      return;
    }
    if (_gamepadFocus.nextFocus()) return;
    _gamepadFocus.requestFocus();
    _scheduleInitialCardFocus();
  }

  /// 切标签后把焦点送回内容区。
  ///
  /// 换平台 / 分类时轮播与网格都会整块重建，旧焦点节点随之销毁，焦点可能
  /// 掉回页面作用域、或停在一个已经失效的节点上；此时左右键会退化成「在
  /// 按钮之间横移」，看起来就是「切不了上一款 / 下一款」。
  /// 与视图切换（[_setViewMode]）保持一致，用按键触发切换后显式补一次落点。
  void _claimContentFocus() {
    if (!mounted) return;
    _gamepadFocus.requestFocus();
    _scheduleInitialCardFocus();
  }

  /// ←/→：切换上一款 / 下一款游戏。
  ///
  /// 轮播模式下由轮播自己消费按键；网格模式则按方向移动焦点，效果同上。
  KeyEventResult _stepGame(int delta) {
    if (_status == _LibraryStatus.loading) return KeyEventResult.ignored;
    if (_visibleGames().isEmpty) return KeyEventResult.ignored;
    if (_canUseCarousel && _carouselController.isAttached) {
      _carouselController.jump(delta);
      return KeyEventResult.handled;
    }
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return KeyEventResult.ignored;
    // 焦点还停在作用域上（刚进页面 / 刚按 B 收起卡片 / 路由作用域持焦）：
    // 先把焦点交给网格里的第一张卡片。否则从作用域出发的左右移动找不到
    // 候选，表现为「网格视图里按左右键没反应」。
    if (current is FocusScopeNode) {
      return _focusFirstInContent()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    current.focusInDirection(
      delta < 0 ? TraversalDirection.left : TraversalDirection.right,
    );
    return KeyEventResult.handled;
  }

  void _switchPlatform(int delta) {
    if (_platforms.isEmpty || _status == _LibraryStatus.loading) return;
    setState(() {
      _category = null;
      _selected = (_selected + delta) % _platforms.length;
      if (_selected < 0) _selected += _platforms.length;
      _carouselIndex = 0;
      _carouselStartAtEnd = false;
      _focusedEntry = null;
    });
    _centerSelectedTab();
    _claimContentFocus();
  }

  /// 顶部标签的实际显示顺序：最近游玩 → 收藏 → 已安装应用 → 各平台。
  int get _tabCount =>
      (_showRecent ? 1 : 0) +
      (_showFavorite ? 1 : 0) +
      (_showApps ? 1 : 0) +
      _platforms.length;

  /// 当前标签在顶部标签条中的位置（分类标签与平台标签统一编号）。
  int get _currentTabIndex {
    var index = 0;
    if (_showRecent) {
      if (_category == 'recent') return index;
      index++;
    }
    if (_showFavorite) {
      if (_category == 'favorite') return index;
      index++;
    }
    if (_showApps) {
      if (_category == 'apps') return index;
      index++;
    }
    final platformCount = _platforms.isEmpty ? 0 : _platforms.length;
    return index +
        _selected.clamp(0, platformCount == 0 ? 0 : platformCount - 1);
  }

  /// 点按分类标签（最近游玩 / 收藏 / 应用）：切换分类并让标签条跟上选中项。
  void _onCategoryTap(String category) {
    if (_category == category) {
      setState(() => _focusedEntry = null);
      _centerSelectedTab();
      return;
    }
    setState(() {
      _category = category;
      _carouselIndex = 0;
      _carouselStartAtEnd = false;
      _focusedEntry = null;
    });
    _centerSelectedTab();
    // 进入应用分类时重查一次，刚装 / 刚卸载的应用可以及时同步。
    if (category == 'apps') _loadInstalledApps(refresh: true);
    // 副屏跟着切到新分类的第一款游戏（分类没有内容时回到品牌页）。
    _syncSecondaryToFocus();
  }

/// 按顶部标签条的顺序左右切换：分类标签与平台标签之间顺序过渡并循环。
  ///
  /// 此前滑动只按平台取模，导致从「最近游玩 / 收藏」滑动时直接跳到第一个平台，
  /// 从第一个平台向前滑动又绕回最后一个平台，无法回到分类标签。
  void _switchTab(int delta, {bool fromEnd = false, bool refocus = false}) {
    if (_platforms.isEmpty || _status == _LibraryStatus.loading) return;
    final count = _tabCount;
    if (count == 0) return;
    var target = (_currentTabIndex + delta) % count;
    if (target < 0) target += count;

    var cursor = target;
    String? category;
    if (_showRecent && cursor == 0) {
      category = 'recent';
    } else {
      if (_showRecent) cursor--;
      if (_showFavorite && cursor == 0) {
        category = 'favorite';
      } else {
        if (_showFavorite) cursor--;
        if (_showApps && cursor == 0) {
          category = 'apps';
        } else {
          if (_showApps) cursor--;
          category = null;
        }
      }
    }

    final nextPlatform = cursor.clamp(0, _platforms.length - 1);
    // 只有一个标签时（例如只装了一个平台且关闭了分类），滑动绕回自身：
    // 直接返回，避免无意义的整页重建造成闪烁。
    if (category == _category &&
        (category != null || nextPlatform == _selected)) {
      return;
    }

    setState(() {
      _category = category;
      if (category == null) _selected = nextPlatform;
      _carouselIndex = 0;
      _carouselStartAtEnd = fromEnd;
      _focusedEntry = null;
    });
    // 分类标签也排在标签条里，切换后同样要把它滚进可视区域。
    _centerSelectedTab();
    // 按键切标签后补一次内容区落点：旧视图的焦点节点已随重建销毁。
    if (refocus) _claimContentFocus();
    if (category == null) _hintPlatformOnce(_selected);
    // 新标签下还没有任何焦点事件，副屏先显示该标签第一款游戏，
    // 避免切平台后副屏停留在上一个平台的内容上。
    _syncSecondaryToFocus();
  }

  /// 轮播在首 / 尾页继续滑动：按标签条顺序切换，并从对应端点开始展示。
  void _handleCarouselOverflow(int delta) {
    if (delta == 0) return;
    _switchTab(delta, fromEnd: delta < 0);
  }

  /// 是否有子级控件（卡片、按钮等）持有焦点。
  bool get _childHasFocus {
    final primary = FocusManager.instance.primaryFocus;
    return primary != null && primary != _gamepadFocus;
  }

  /// 把焦点交给内容区的第一项（网格第一张卡 / 轮播）——只在「谁都没选中」时做。
  ///
  /// 启动时焦点作用域自己拿到焦点，但作用域里没有任何子节点持有焦点，方向键
  /// 找不到候选，表现为「不摸一下屏幕手柄就没反应」。这里在内容就绪后主动
  /// 往作用域里走一步，让第一款游戏立即处于选中态；按 B 退回卡片时也走这里。
  void _scheduleInitialCardFocus() {
    if (_cardFocusScheduled) return;
    _cardFocusScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cardFocusScheduled = false;
      if (!mounted) return;
      if (_status != _LibraryStatus.ready) return;
      if (_visibleGames().isEmpty) return;
      final primary = FocusManager.instance.primaryFocus;
      // 焦点已经落在卡片 / 按钮 / 弹窗上时不要抢回来。
      //
      // 注意要把「任何作用域节点」都算作空闲：冷启动时真正持焦的往往是
      // 路由自己的 FocusScope（既不是本页作用域，也不是 rootScope），只认
      // 这两个节点会导致启动后一次都不给卡片焦点，方向键自然全都落空。
      // 作用域永远代表「没有任何具体控件被选中」，让位给它没有副作用。
      final idle = primary == null || primary is FocusScopeNode;
      if (!idle) return;
      _gamepadFocus.nextFocus();
      // 焦点已经落到卡片上，但卡片的 onFocusChange 在这一帧结束前不一定
      // 来得及把内容投到副屏；帧尾再补一次，避免副屏停在品牌页。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncSecondaryToFocus();
      });
    });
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

    // 轮播模式下「当前页」才是要用 A 打开的那一款（平台与分类一致）。
    final visible = _visibleGames();
    if (visible.isEmpty) return null;
    if (_canUseCarousel) {
      return visible[_carouselIndex.clamp(0, visible.length - 1)];
    }
    return visible.first;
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
      // 焦点回到卡片上，「从选项栏退回」的落点标记就过期了。
      _lastCardNode = null;
      _focusedEntry = _CategoryGame(platform, game);
      _publishSecondaryFor(platform, game);
      return;
    }
    if (_focusedEntry != null && identical(_focusedEntry!.game, game)) {
      _focusedEntry = null;
    }
    // 焦点可能只是挪到了另一张卡片 / 顶栏 / 选项栏：等这一帧结束后再看
    // 有没有别的卡片接手，没接手才切成品牌页。
    _scheduleSecondaryIdleCheck();
  }

  /// 两张卡片交替聚焦时，每次失焦都会排一次「空闲检查」。
  ///
  /// 只保留一次，避免方向键快速移动卡片时在帧尾反复投放。
  bool _secondaryIdleScheduled = false;

  /// 双屏异显：把卡片对应的游戏投放到副屏。
  ///
  /// 轮播与网格共用同一份投放内容（封面 / 简介 / 视频 / 统计），保证「上屏
  /// 看到哪款，下屏就是哪款」。副屏是否需要播放视频由面板自身决定。
  void _publishSecondaryFor(PlatformLibrary platform, GameEntry game) {
    final facts = <String>[];
    final genre = game.genre;
    if (genre != null && genre.isNotEmpty) facts.add(genre);
    final platformName = platform.platform;
    if (platformName.isNotEmpty) facts.add(platformName);
    final seconds = _playSecondsOf(platform, game);
    if (seconds > 0) {
      facts.add('已游玩 ${PlayTimeFormat.compact(seconds)}');
    }
    final meta = <String>[];
    final developer = game.developer;
    if (developer != null && developer.isNotEmpty) meta.add(developer);
    final date = game.releaseDate;
    if (date != null && date.isNotEmpty) meta.add(date);

    DualScreenService.instance.claim(
      this,
      SecondaryPanel.gameBrief(
        title: game.name.isEmpty ? game.file : game.name,
        subtitle: meta.join(' · '),
        body: game.description ?? '',
        coverPath: _coverPathOf(platform, game),
        videoPath: _videoPathOf(platform, game),
        facts: facts,
      ),
    );
  }

  /// 主界面重新成为可见路由时恢复副屏内容（详情页 / 设置页会先接管）。
  void _restoreSecondary() => _syncSecondaryToFocus();

  /// 按「上屏此刻停在哪儿」决定副屏内容。
  ///
  /// - 轮播视图：永远是居中的那一页（还没按左右键时就是切换平台后的第一款）；
  /// - 网格视图：焦点锁定的那张卡片；
  /// - 都没有（焦点在顶栏 / 选项栏 / 页面上没有任何控件被选中）：品牌页。
  void _syncSecondaryToFocus() {
    if (!_isVisible) return;
    final games = _visibleGames();
    if (_canUseCarousel) {
      if (games.isEmpty) {
        _publishSecondaryBrand();
        return;
      }
      final current = games[_carouselIndex.clamp(0, games.length - 1)];
      _publishSecondaryFor(current.platform, current.game);
      return;
    }
    final focused = _focusedEntry;
    if (focused != null) {
      // 列表可能已经刷过新（重扫 / 收藏变化），按稳定标识重新解析一次。
      final resolved = _resolveFocusedEntry(focused) ?? focused;
      _publishSecondaryFor(resolved.platform, resolved.game);
      return;
    }
    _publishSecondaryBrand();
  }

  /// 副屏品牌页：没有锁定任何游戏卡片时居中显示 logo 与应用名。
  void _publishSecondaryBrand() {
    DualScreenService.instance.claim(this, const SecondaryPanel.brand());
  }

  /// 帧尾检查：焦点离开卡片后是否还有别的卡片接手，没有则切到品牌页。
  void _scheduleSecondaryIdleCheck() {
    if (_secondaryIdleScheduled) return;
    _secondaryIdleScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _secondaryIdleScheduled = false;
      if (!mounted || !_isVisible) return;
      // 已经有别的卡片接手焦点 / 停在轮播上：副屏内容由它们负责。
      if (_focusedEntry != null) return;
      if (_canUseCarousel) return;
      // 焦点还在主界面这一屏上（顶栏搜索 / 筛选、侧栏菜单……）时也算
      // 「没有锁定游戏卡片」，就该显示品牌页；只有焦点跑到别的路由
      //（详情页、对话框）时才别抢投放权。
      final primary = FocusManager.instance.primaryFocus;
      if (!_isFocusOnThisScreen(primary)) return;
      _publishSecondaryBrand();
    });
  }

  /// 焦点是否还留在主界面这一屏。
  ///
  /// 页面作用域 [FocusScope] 只包内容区，顶栏与侧栏的控件不在其中，
  /// 所以这里按 Widget 树判断：控件仍是本屏的后代就算「在本屏」，
  /// 详情页 / 对话框这些新路由上的控件则不算。
  bool _isFocusOnThisScreen(FocusNode? node) {
    final nodeContext = node?.context;
    if (node == null || nodeContext == null) return true;
    if (nodeContext is! Element) return true;
    final self = context as Element?;
    if (self == null) return true;
    var inside = false;
    nodeContext.visitAncestorElements((element) {
      if (identical(element, self)) {
        inside = true;
        return false;
      }
      return true;
    });
    return inside;
  }

  /// 解析游戏视频的绝对路径，缺失时返回 null。
  String? _videoPathOf(PlatformLibrary platform, GameEntry game) {
    final relative = game.video;
    if (relative == null || relative.isEmpty) return null;
    final path = p.join(platform.directory, relative);
    return _fileExists(path) ? path : null;
  }

  /// 把当前选中的标签（分类标签或平台标签）滚动到可视区域中央。
  void _centerSelectedTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _selectedTabKey?.currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    });
  }

  /// 当前选中标签对应的定位键（分类标签优先于平台标签）。
  GlobalKey? get _selectedTabKey {
    switch (_category) {
      case 'recent':
        return _recentTabKey;
      case 'favorite':
        return _favoriteTabKey;
      case 'apps':
        return _appsTabKey;
    }
    if (_selected < 0 || _selected >= _tabKeys.length) return null;
    return _tabKeys[_selected];
  }

  /// 本页是否是当前可见路由。详情页等覆盖在本页之上时不刷新，
  /// 避免重复全量重扫并与上层页面争抢平台对象。
  bool get _isVisible =>
      mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_pendingChoose) {
      _pendingChoose = false;
      _resumeChooseLibrary();
    } else if (_isVisible) {
      _refreshIfAccessible();
    }
    // 从模拟器 / 其它应用回到前台：恢复被系统丢掉的焦点，让手柄立即生效。
    // 放在分支之外，权限流程失败等路径也能把焦点收回来。
    _restoreGamepadFocus();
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

  /// 控制器发布新快照后，把快照映射成本页状态。
  ///
  /// 页面不再自行扫描磁盘：所有扫描都由 [LibraryController] 完成，
  /// 详情页、设置页与库页读到的是同一份快照，不会出现「持有旧平台对象」。
  void _onLibraryChanged() {
    final snapshot = LibraryController.instance.snapshot;
    if (snapshot.revision == _appliedRevision) return;
    _appliedRevision = snapshot.revision;
    if (!mounted) return;
    // 重新扫描后封面 / 同人图可能被新增或删除，路径缓存需要整体失效。
    _fileExistsCache.clear();
    final wasLoading = _status == _LibraryStatus.loading;
    setState(() {
      _boundPath = snapshot.rootPath;
      _scannedDirs = snapshot.scannedDirs;
      _applyPlatforms(snapshot.platforms);
      if (snapshot.loading && _platforms.isEmpty) {
        _status = _LibraryStatus.loading;
      } else if (snapshot.error != null && snapshot.platforms.isEmpty) {
        _error = snapshot.error;
        _status = _LibraryStatus.error;
      } else if (!snapshot.loading) {
        // 成功的刷新（含静默刷新）必须清掉历史错误，
        // 否则一次瞬时失败会让后续刷新一直停在错误页。
        _error = null;
        _status = _LibraryStatus.ready;
      }
    });
    if (snapshot.loading) return;
    _refreshing = false;
    if (wasLoading) {
      _centerSelectedTab();
      // 冷启动时第一次补焦点跑在扫描完成之前，帧尾那次会因为「还没数据」
      // 直接返回，于是焦点一直停在页面作用域上。库刚就绪时再补一次，
      // 让首帧之后焦点就落在卡片 / 轮播上，第一下左右键即可翻页。
      _scheduleInitialCardFocus();
    }
    _loadStats();
    // 数据就绪后先投放当前视图的第一款游戏，副屏不必等到焦点变化才出内容。
    // 仅在库页可见时投放，避免后台刷新把详情页 / 设置页的内容抢回来。
    if (_isVisible) _restoreSecondary();
  }

  Future<void> _load({bool silent = false}) async {
    // 静默刷新期间避免并发扫描；显式刷新由控制器内部的 epoch 兜底。
    if (silent && (_refreshing || _status == _LibraryStatus.loading)) return;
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
      final path = (stored != null && stored.isNotEmpty)
          ? stored
          : widget.libraryPath;
      await LibraryController.instance.load(path: path, silent: silent);
    } finally {
      if (silent) _refreshing = false;
    }
  }

  /// 应用扫描结果：保持当前选中的平台，重建标签定位键与筛选项。
  ///
  /// 平台对象由快照提供（每次扫描都是新对象），因此这里只做「按目录保持选中」。
  /// 已聚焦的卡片若在新快照中仍存在，则重新指向新对象，避免手柄打开旧数据。
  void _applyPlatforms(List<PlatformLibrary> platforms) {
    final selectedDirectory = _selected >= 0 && _selected < _platforms.length
        ? _platforms[_selected].directory
        : null;

    _platforms = List<PlatformLibrary>.of(platforms);

    if (selectedDirectory != null) {
      final index = _platforms.indexWhere(
        (p) => p.directory == selectedDirectory,
      );
      if (index >= 0) _selected = index;
    }
    if (_selected >= _platforms.length) _selected = 0;

    if (_tabKeys.length != _platforms.length) {
      _tabKeys = List<GlobalKey>.generate(
        _platforms.length,
        (_) => GlobalKey(debugLabel: 'platform-tab'),
      );
    }

    // 聚焦项重新指向新快照中的同名对象；已消失则清空，防止打开陈旧游戏。
    final focused = _focusedEntry;
    if (focused != null) {
      _CategoryGame? next;
      for (final platform in _platforms) {
        if (platform.directory != focused.platform.directory) continue;
        for (final game in platform.games) {
          final focusId = focused.game.id;
          final sameId =
              game.id != null &&
              game.id!.isNotEmpty &&
              focusId != null &&
              focusId.isNotEmpty &&
              game.id == focusId;
          if (sameId || game.file == focused.game.file) {
            next = _CategoryGame(platform, game);
            break;
          }
        }
      }
      _focusedEntry = next;
    }

    // 重建筛选面板可选项（年份 / 类型 / 平台）。
    _facets = GameFacets.collect(
      _platforms.expand(
        (platform) => platform.games.map((game) => (platform.platform, game)),
      ),
    );
  }

  /// 该游戏的同人图绝对路径；没有 / 文件缺失时返回 null。
  ///
  /// 主界面背景跟随轮播时用：同人图存在才换背景，否则回落到用户背景图。
  String? _fanartPathOf(PlatformLibrary platform, GameEntry game) {
    final relative = game.fanart;
    if (relative == null || relative.isEmpty) return null;
    final path = p.join(platform.directory, relative);
    return _fileExists(path) ? path : null;
  }

  /// 封面 / 同人图存在性缓存。
  ///
  /// 网格每帧都会为可见卡片解析路径，每张都 `existsSync` 一遍在
  /// 存储卡上会产生明显的同步 I/O；路径级缓存让重复帧只剩 map 查找。
  final Map<String, bool> _fileExistsCache = <String, bool>{};

  bool _fileExists(String path) {
    final cached = _fileExistsCache[path];
    if (cached != null) return cached;
    // 条目数远小于图片数量上限，超限时整体清空即可，无需 LRU。
    if (_fileExistsCache.length > 4096) _fileExistsCache.clear();
    final exists = File(path).existsSync();
    _fileExistsCache[path] = exists;
    return exists;
  }

  bool _backdropSyncScheduled = false;

  /// 轮播切换 / 视图切换后同步主界面背景，落到帧尾再写通知，
  /// 避免在 build 期间触发祖先重建。
  void _scheduleBackdropSync() {
    if (_backdropSyncScheduled) return;
    _backdropSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _backdropSyncScheduled = false;
      if (!mounted) return;
      _syncBackdropWithView();
    });
  }

  /// 轮播视图下背景跟随中间卡片：取当前页游戏的同人图，其余情况清空。
  void _syncBackdropWithView() {
    String? path;
    // 设置里关掉「背景随卡片同人图变化」后一律清空，回落到用户背景 / 默认背景。
    if (AppTheme.carouselBackdropFollow.value &&
        _status == _LibraryStatus.ready &&
        _platforms.isNotEmpty &&
        _canUseCarousel) {
      final games = _visibleGames();
      if (games.isNotEmpty) {
        final item = games[_carouselIndex.clamp(0, games.length - 1)];
        path = _fanartPathOf(item.platform, item.game);
      }
    }
    if (AppTheme.carouselBackdrop.value != path) {
      AppTheme.carouselBackdrop.value = path;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 高度紧张（手机横屏、分屏）时收紧顶栏，与方向无关。
    final compact = MediaQuery.sizeOf(context).height < 480;
    // 视图 / 标签 / 搜索条件变化都可能改变「当前展示的游戏」，统一在帧尾同步背景。
    _scheduleBackdropSync();
    // 内容就绪后把手柄焦点落到第一款游戏：启动即能用手柄，无需先摸屏。
    if (_status == _LibraryStatus.ready) _scheduleInitialCardFocus();
    final scaffold = Scaffold(
      backgroundColor: Colors.transparent,
      appBar: _libraryAppBar(compact),
      // 底栏只承担手柄按键提示，显示时机由设置页统一控制。
      bottomNavigationBar: _buildGamepadHint(),
      // 作用域只包 body：顶栏按钮的「进入」由页面显式处理（见 _handleGamepadKey
      // 的 ↑ 分支），因为方向键遍历只在「最近的 FocusScope」内找候选，
      // 把顶栏也包进来会让第一下 ↓ 落到最靠上的顶栏按钮，而不是内容区。
      body: FocusScope(
        node: _gamepadFocus,
        autofocus: true,
        onKeyEvent: (_, event) => _handleGamepadKey(event),
        // 背景由主界面外壳统一提供（可能是默认光斑，也可能是用户自定义图片），
        // 这里不再自己铺一层，否则会盖住自定义背景图。
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _status == _LibraryStatus.loading
                  ? const LibrarySkeleton()
                  : _status == _LibraryStatus.error
                  ? _errorView()
                  : _platforms.isEmpty
                  ? _emptyView()
                  : Column(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            // 左右滑动按标签条顺序切换（含最近游玩 / 收藏）；
                            // 页面内容横向自滑动由轮播自身处理。
                            behavior: HitTestBehavior.translucent,
                            onHorizontalDragEnd: (details) {
                              final velocity = details.primaryVelocity ?? 0;
                              if (velocity.abs() < 140) return;
                              _switchTab(velocity < 0 ? 1 : -1);
                            },
                            child: AnimatedSwitcher(
                              // 轮播是整屏重绘的重组件：交叉淡入会让新旧两个
                              // 轮播同时存在（两张封面叠在一起），切换分类时
                              // 看起来是「闪一下」，因此轮播模式直接瞬时切换。
                              duration: _canUseCarousel
                                  ? Duration.zero
                                  : const Duration(milliseconds: 280),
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
                                      begin: 0.985,
                                      end: 1.0,
                                    ).animate(curved),
                                    child: child,
                                  ),
                                );
                              },
                              child: KeyedSubtree(
                                key: ValueKey<String>(
                                  _category == null
                                      ? 'platform-view-${_platforms[_selected].directory}'
                                      : 'category-view-$_category',
                                ),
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
          ],
        ),
      ),
    );
    if (!_pinnedMenu) return scaffold;
    // 常驻选项栏铺满整屏高度：不再被顶部标签行压住，标签行排在它右侧。
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SafeArea(
          right: false,
          // 选项栏和页面作用域是兄弟节点，按键不会冒泡到 _gamepadFocus 上：
          // 这里补一个纯转发节点（自身不可聚焦、不参与遍历），让 B / START
          // 在选项栏里同样生效，否则「START 进选项栏后再按 B 出不来」。
          child: Focus(
            focusNode: _railHostFocus,
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, KeyEvent event) => _handleGamepadKey(event),
            // 再套一层独立遍历分组，把选项栏变成方向键遍历的「硬边界」：
            // focusInDirection 只会在焦点自身所属的 FocusTraversalGroup 内找
            // 候选，顶栏 / 内容区够不到这里的图标按钮——于是「上下左右只能到
            // 顶栏，进选项栏只能靠 START」成为结构性保证，不再依赖屏幕几何
            // （横屏 / 窄屏时旧实现从顶栏按 ← 会顺着几何关系滑进左侧选项栏）。
            // START 用 _railFocus.requestFocus() 直接送进来，不受分组边界影响；
            // 进来后 ↑/↓ 仍能在选项栏内部上下移动。
            child: FocusTraversalGroup(
              child: _sideMenuRail(),
            ),
          ),
        ),
        Expanded(child: scaffold),
      ],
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
              child: KeyedSubtree(
                key: _recentTabKey,
                child: GlassChip(
                  label: '最近游玩 ($recentCount)',
                  icon: Icons.history_rounded,
                  showCheck: false,
                  canRequestFocus: false,
                  selected: _category == 'recent',
                  onTap: () => _onCategoryTap('recent'),
                ),
              ),
            ),
          if (_showFavorite)
            Padding(
              padding: EdgeInsets.only(left: _showRecent ? 6 : 4),
              child: KeyedSubtree(
                key: _favoriteTabKey,
                child: GlassChip(
                  label: '收藏 ($favoriteCount)',
                  icon: Icons.favorite_border_rounded,
                  showCheck: false,
                  canRequestFocus: false,
                  selected: _category == 'favorite',
                  onTap: () => _onCategoryTap('favorite'),
                ),
              ),
            ),
          if (_showApps)
            Padding(
              padding: EdgeInsets.only(
                left: (_showRecent || _showFavorite) ? 6 : 4,
              ),
              child: KeyedSubtree(
                key: _appsTabKey,
                child: GlassChip(
                  label: '应用 (${_installedApps.length})',
                  icon: Icons.apps_rounded,
                  showCheck: false,
                  canRequestFocus: false,
                  selected: _category == 'apps',
                  onTap: () => _onCategoryTap('apps'),
                ),
              ),
            ),
          for (var index = 0; index < _platforms.length; index++)
            Padding(
              padding: EdgeInsets.only(
                left:
                    (index == 0 && !_showRecent && !_showFavorite && !_showApps)
                    ? 4
                    : 6,
              ),
              child: Center(
                child: KeyedSubtree(
                  key: index < _tabKeys.length ? _tabKeys[index] : null,
                  child: GlassChip(
                    label:
                        '${_platforms[index].platform} (${_platforms[index].games.length})',
                    // 平台状态收敛到标签上的图标：内容区不再压提示条，
                    // 保证各标签下的轮播卡片尺寸完全一致。
                    icon: _platforms[index].loadError != null
                        ? Icons.error_outline
                        : (_platforms[index].hasToml
                              ? null
                              : Icons.auto_awesome_outlined),
                    // 选中只靠强调色区分，不加对勾：标签行空间紧张，
                    // 加对勾会让整行左右跳动、宽度也会变化。
                    showCheck: false,
                    // 平台标签只由 L/R 键切换，不参与方向键遍历。
                    canRequestFocus: false,
                    selected: _category == null && index == _selected,
                    onTap: () {
                      setState(() {
                        _category = null;
                        _selected = index;
                        _carouselIndex = 0;
                        _focusedEntry = null;
                      });
                      _centerSelectedTab();
                      _hintPlatformOnce(index);
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 顶部栏：平台标签条与搜索 / 筛选 / 视图按钮同处一行。
  PreferredSizeWidget _libraryAppBar(bool compact) {
    return AppBar(
      toolbarHeight: compact ? 48 : kToolbarHeight,
      titleSpacing: 0,
      // 选项菜单常驻左侧时由图标栏承担入口，不再显示弹窗按钮。
      leading: _pinnedMenu
          ? null
          : IconButton(
              icon: const Icon(Icons.menu_rounded),
              tooltip: '选项',
              onPressed: _openSideMenu,
            ),
      // 顶部栏由平台标签条独占，当前平台与其后所有平台横向排列；
      // 搜索 / 筛选 / 视图按钮紧随其后，与平台图标同一行。
      title: _platformStrip(),
      actions: [_toolbarCluster()],
    );
  }

  /// 右上角的「搜索 / 筛选 / 视图切换」按钮组。
  ///
  /// 三个按钮包在同一个遍历分组 + 一层按键转发里：
  /// - X 键把焦点送进来（落在搜索上）；
  /// - ←/→ 只在三个按钮之间移动，到头为止，不会滑进标签条；
  /// - ↓ / B 回到内容区，↑ 到头不动作。
  Widget _toolbarCluster() {
    return Focus(
      focusNode: _toolbarHostFocus,
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, KeyEvent event) => _handleToolbarKey(event),
      child: FocusTraversalGroup(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _searchButton(),
            _filterButton(),
            _viewModeButton(),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }

  Widget _buildGamepadHint() {
    // 没有手柄（或设置中已关闭提示）时完全不占底栏空间。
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
          Text(
            key,
            style: TextStyle(
              color: AppTheme.accent,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 4),
          // 半区最宽只有屏宽的一半，窄屏 + 大字号时标签会顶破行宽；
          // 用 Flexible 让文字自己收窄省略，绝不溢出。
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
          ),
        ],
      ),
    );

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(14, 2, 14, 8),
      // 纯说明性内容不参与点击。左右两半各占一半宽度：左侧贴左、右侧贴右，
      // 把提示平均分到屏幕两端，而不是全部挤在中间。放不下时在各自的半区
      // 内换行，不横向滚动（横滑会连带整页手势冲突）。关闭提示统一在
      // 「设置 → 手柄」中操作。
      child: IgnorePointer(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                alignment: WrapAlignment.start,
                children: [
                  chip('A', '确认'),
                  chip('B', '返回'),
                  chip('X', '顶栏'),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [
                  chip('← / →', '切换游戏'),
                  chip('L / R', '切换标签'),
                  chip('START', '选项'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 「选项」菜单的主菜单项：账号、游戏生涯、云存档、游戏库、任务中心。
  static const List<SideMenuAction> _sideMenuActions = <SideMenuAction>[
    SideMenuAction(
      id: 'account',
      label: '账号',
      subtitle: '登录、设置同步、设备与冲突记录',
      icon: Icons.person_outline,
    ),
    SideMenuAction(
      id: 'career',
      label: '游戏生涯',
      subtitle: '游玩时长与通关统计',
      icon: Icons.emoji_events_outlined,
    ),
    SideMenuAction(
      id: 'cloud',
      label: '云存档',
      subtitle: 'WebDAV 跨设备同步存档',
      icon: Icons.cloud_outlined,
    ),
    SideMenuAction(
      id: 'library',
      label: '游戏库',
      subtitle: '目录、平台与列表顺序',
      icon: Icons.folder_special_outlined,
    ),
    SideMenuAction(
      id: 'tasks',
      label: '任务中心',
      subtitle: '后台搜刮进度、失败原因与重试',
      icon: Icons.task_alt_outlined,
    ),
  ];

  /// 「选项」菜单底部固定项。
  ///
  /// 顺序即显示顺序：设置在上、关于压在最下侧，与需求「关于位于最下侧」一致。
  static const List<SideMenuAction> _sideMenuFooterActions = <SideMenuAction>[
    SideMenuAction(
      id: 'settings',
      label: '设置',
      subtitle: '目录、搜刮与界面偏好',
      icon: Icons.settings_outlined,
    ),
    SideMenuAction(
      id: 'about',
      label: '关于',
      subtitle: '版本信息与开源说明',
      icon: Icons.info_outline,
    ),
  ];

  /// 左上角「选项」菜单：主菜单项按序排列，「设置」与「关于」固定在底部。
  Future<void> _openSideMenu() async {
    final selected = await showSideMenu(
      context,
      subtitle: null,
      actions: _sideMenuActions,
      footerActions: _sideMenuFooterActions,
    );
    if (!mounted || selected == null) return;
    await _openMenuAction(selected);
  }

  /// 常驻左侧的「选项」栏：只显示图标，点击直接进入对应界面。
  ///
  /// 图标顺序与弹窗菜单一致，中间的分隔线区分「设置 / 关于」，关于在最下侧。
  Widget _sideMenuRail() {
    // 图标按钮按可用高度自适应：七个入口 + 一条分隔线必须一屏放下，
    // 不再依赖滚动（矮屏 / 横屏下滑动既不好触发，也容易和页面手势冲突）。
    final count = _sideMenuActions.length + _sideMenuFooterActions.length;

    Widget item(SideMenuAction action, double size) {
      // 所有入口（含底部的「设置」「关于」）统一用同一个前景色：
      // 之前「设置」单独套强调色，在侧栏里看起来偏浅，与其他图标不成套。
      final Color foreground = AppTheme.textSecondary;
      return IconButton(
        tooltip: action.label,
        // 第一项作为 START 的落点：焦点直接从卡片跳到这里。
        focusNode: identical(action, _sideMenuActions.first) ? _railFocus : null,
        // Material 3 下 IconButton 会按主题把点击区撑到至少 48 高，
        // 七个入口在矮屏就放不下；这里固定尺寸并关掉 tap target 外扩，
        // 尺寸完全由外层按剩余高度均分决定。
        style: IconButton.styleFrom(
          foregroundColor: foreground,
          minimumSize: const Size(0, 0),
          fixedSize: Size(42, size),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        iconSize: (size * 0.52).clamp(14.0, 20.0),
        icon: Icon(action.icon),
        onPressed: () => _openMenuAction(action.id),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 0, 6),
      child: Container(
        key: const ValueKey('side-menu-rail'),
        width: 46,
        decoration: BoxDecoration(
          color: AppTheme.palette.glassFill,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.border),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            const verticalPadding = 8.0;
            const dividerHeight = 11.0;
            // 每项高度从剩余空间里均分：上限 38（原有尺寸），下限 22；
            // 只有在比 173px 还矮的极端情况下才会触底。
            final available =
                constraints.maxHeight - verticalPadding - dividerHeight;
            final size = (available / count).clamp(22.0, 38.0);
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final action in _sideMenuActions) item(action, size),
                  SizedBox(
                    height: dividerHeight,
                    child: Divider(
                      indent: 11,
                      endIndent: 11,
                      color: AppTheme.border,
                    ),
                  ),
                  for (final action in _sideMenuFooterActions)
                    item(action, size),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// 执行「选项」菜单项（弹窗与常驻左侧图标栏共用）。
  Future<void> _openMenuAction(String selected) async {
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
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Text(
              '本地优先的复古游戏库与模拟器启动器：'
              '游戏数据以 retroengine.toml 保存，可在多设备间同步。',
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.5,
              ),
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
                      style: TextStyle(color: AppTheme.accent, fontSize: 12),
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
                      '在「设置」中绑定 SaveDeck 游戏库总目录，\n即可自动识别各平台 ROM 与 retroengine.toml。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 13,
                        height: 1.6,
                      ),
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
    // 平台页与「最近游玩 / 收藏」共用同一块内容区域，不能再在顶部叠状态提示：
    // 提示条高度不固定，会把轮播卡片挤小，导致切标签时卡片大小跳变。
    // 平台状态改由标签条图标 + 首次选中时的轻提示表达（见 [_hintPlatformOnce]）。
    return KeyedSubtree(
      // 切换平台时换一棵子树（轮播从头开始）；网格的滚动位置由
      // 各自的 PageStorageKey 记录，回到该平台时仍停在原处。
      key: ValueKey('platform-body-${platform.directory}'),
      child: platform.games.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.videogame_asset_off_outlined,
                    size: 44,
                    color: AppTheme.textSecondary,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    platform.hasToml ? '该平台还没有游戏' : '未识别到 ROM 文件',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _addRom,
                    style: FilledButton.styleFrom(
                      foregroundColor: AppTheme.textPrimary,
                      backgroundColor: AppTheme.subtleFill,
                    ),
                    child: const Text('添加 ROM'),
                  ),
                ],
              ),
            )
          : _gamesView(platform),
    );
  }

  /// 本次运行中已经提示过的平台目录：同一平台只轻提示一次，不反复打扰。
  final Set<String> _hintedPlatforms = <String>{};

  /// 选中平台时的一次性说明：提示条移出内容区后，用它保住原来的信息量。
  void _hintPlatformOnce(int index) {
    if (index < 0 || index >= _platforms.length) return;
    final platform = _platforms[index];
    if (!_hintedPlatforms.add(platform.directory)) return;
    final error = platform.loadError;
    if (error != null && error.isNotEmpty) {
      _showMessage('配置读取失败：$error');
      return;
    }
    if (!platform.hasToml && platform.games.isNotEmpty) {
      _showMessage('尚未建立 retroengine.toml，点击游戏搜刮后自动生成');
    }
  }

  /// 搜索 / 筛选后无结果时的空态，提供一键清除。
  Widget _noMatchView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 44,
            color: AppTheme.textSecondary,
          ),
          const SizedBox(height: 12),
          Text(
            '没有符合条件的游戏',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Text(
            _query.isEmpty ? '试试放宽筛选条件' : '换个关键词，或清除搜索与筛选',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () {
              setState(() {
                _query = '';
                _filter = const GameQueryFilter();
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
    // 应用列表需要走一次原生查询，首次进入先给个加载态，避免闪一下空态。
    if (category == 'apps' && !_appsLoaded) {
      return Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 2.4,
            color: AppTheme.accent,
          ),
        ),
      );
    }
    final source = switch (category) {
      'favorite' => _favoriteGames(),
      'apps' => _appsGames(),
      _ => _recentGames(),
    };
    if (source.isEmpty) {
      final (icon, title, hint) = switch (category) {
        'favorite' => (
          Icons.favorite_border_rounded,
          '还没有收藏游戏',
          '在游戏详情页点击爱心即可收藏',
        ),
        'apps' => (Icons.apps_rounded, '没有找到可启动的应用', '这里只显示带桌面入口的第三方应用'),
        _ => (Icons.history_rounded, '还没有游玩记录', '启动游戏后会自动出现在这里'),
      };
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: AppTheme.textSecondary),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ],
        ),
      );
    }

    final games = _decorateGames(source);
    if (games.isEmpty) return _noMatchView();
    // 与平台视图保持一致：轮播模式下「最近游玩 / 收藏」也用轮播展示。
    if (_canUseCarousel) return _carouselView(games);

    return FocusTraversalGroup(
      // 方向键按「正上方 / 正下方」对齐移动，见 [GridTraversalPolicy]。
      policy: const GridTraversalPolicy(),
      child: GridView.builder(
        // 滚动位置按分类分别记住：从详情页 / 设置页返回时不会被重置到顶部。
        key: PageStorageKey<String>('grid-category-$category'),
        padding: EdgeInsets.fromLTRB(12, 6, 12, AppTheme.bottomNavClearance + 12),
        gridDelegate: _gridDelegate(context),
        itemCount: games.length,
        itemBuilder: (context, index) {
          final item = games[index];
          return _gameCard(
            item.platform,
            item.game,
            index: index,
            total: games.length,
            onTap: () => _openGame(item.platform, item.game),
          );
        },
      ),
    );
  }

  /// 按当前视图模式渲染游戏列表（搜索 / 筛选 / 排序在此统一生效）。
  ///
  /// 与 [_visibleGames] 共用同一份缓存：同一状态下反复 build 不再重算整库。
  Widget _gamesView(PlatformLibrary platform) {
    final games = _cachedGames(
      _visibleKey(),
      () => _decorateGames(
        platform.games.map((game) => _CategoryGame(platform, game)),
      ),
    );
    if (games.isEmpty) return _noMatchView();

    // 有搜索或筛选时轮播无法表达稀疏结果，回退为网格。
    if (_canUseCarousel) return _carouselView(games);

    return FocusTraversalGroup(
      // 方向键按「正上方 / 正下方」对齐移动，见 [GridTraversalPolicy]。
      policy: const GridTraversalPolicy(),
      child: GridView.builder(
        // 每个平台各自记住滚动位置：从详情页返回、或本页因数据刷新重建时，
        // 仍停留在原来的位置，不会跳回顶部。
        key: PageStorageKey<String>('grid-platform-${platform.directory}'),
        padding: EdgeInsets.fromLTRB(12, 0, 12, AppTheme.bottomNavClearance + 12),
        gridDelegate: _gridDelegate(context),
        itemCount: games.length,
        itemBuilder: (context, index) {
          final item = games[index];
          return _gameCard(
            item.platform,
            item.game,
            index: index,
            total: games.length,
            onTap: () => _openGame(item.platform, item.game),
          );
        },
      ),
    );
  }

  /// 上次构建轮播条目时使用的游戏列表，用于复用同一份 entries。
  ///
  /// 轮播内部按「列表是否是同一个对象」缓存首字母条等派生数据，
  /// 每次 build 都新建列表会让这些缓存全部失效。
  List<_CategoryGame>? _carouselGames;
  List<CarouselEntry> _carouselEntries = const <CarouselEntry>[];

  List<CarouselEntry> _carouselEntriesFor(List<_CategoryGame> games) {
    if (identical(_carouselGames, games)) return _carouselEntries;
    _carouselGames = games;
    _carouselEntries = <CarouselEntry>[
      for (final item in games)
        CarouselEntry(platform: item.platform, game: item.game),
    ];
    return _carouselEntries;
  }

  /// 用轮播渲染当前列表：平台视图与「最近游玩 / 收藏」共用，保证观感一致。
  Widget _carouselView(List<_CategoryGame> games) {
    final entries = _carouselEntriesFor(games);
    final viewKey = _category == null
        ? 'platform-${_platforms[_selected].directory}'
        : 'category-$_category';
    return LibraryCarousel(
      // 标签 + 起始端点一起作为标识：换标签或从末尾绕回来时重建，
      // 保证新列表一定从期望的一页开始，而不是沿用上一个列表的偏移。
      key: ValueKey<String>(
        '$viewKey#${_carouselStartAtEnd ? 'end' : 'start'}',
      ),
      entries: entries,
      initialIndex: _carouselStartAtEnd && entries.isNotEmpty
          ? entries.length - 1
          : 0,
      // 在首 / 尾页继续滑动时切换到相邻标签，实现跨平台连续翻页。
      onOverflow: _handleCarouselOverflow,
      // 复用本页已加载的统计，轮播不再重复读取同一批数据。
      stats: _statsCache,
      bindings: _bindings,
      controller: _carouselController,
      onOpen: (entry) => _openGame(entry.platform, entry.game),
      onIndexChanged: (index) {
        _carouselIndex = index;
        // 轮到新卡片就换背景（该游戏的同人图），帧尾统一处理。
        _scheduleBackdropSync();
        // 副屏跟着换成当前页那款游戏，内容与网格视图完全一致。
        // 翻页回调可能发生在布局阶段，投放推迟到帧尾执行。
        if (index >= 0 && index < games.length) {
          final current = games[index];
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_canUseCarousel) return;
            _publishSecondaryFor(current.platform, current.game);
          });
        }
      },
    );
  }

  /// 网格卡片是正方形（宽 / 高 == 1）。
  ///
  /// 游戏名、开发商与发售日期叠在封面内侧底部，卡片高度不再额外加一条
  /// 文字区，同一屏就能放下两行以上；各平台封面统一按 `cover` 裁切填满
  /// 正方形，既不变形也不留白，切换标签时卡片尺寸也不会忽大忽小。
  static const double _gridCoverAspect = 1.0;

  /// 网格布局：按可用宽度决定列数，卡片尺寸在所有平台标签下完全一致。
  ///
  /// 卡片高度只由宽度换算（正方形），与文字行数 / 字号无关，因此
  /// 「最近游玩 / 收藏」混排各平台封面时也不会出现高低不齐。
  SliverGridDelegate _gridDelegate(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final autoCount = width >= 1400
        ? 7
        : width >= 1100
        ? 6
        : width >= 860
        ? 5
        : width >= 640
        ? 4
        : width >= 420
        ? 3
        : 2;
    // 设置页可以固定每行数量（4×2 / 5×3 / 6×3），但不能小到看不清：
    // 按 96 的最小卡片宽度反推上限，窄屏选了 6 列也只会用放得下的列数。
    final maxByWidth = (width / 96).floor().clamp(2, 8);
    final count = _gridColumns > 0
        ? _gridColumns.clamp(2, maxByWidth)
        : autoCount;
    const padding = 12.0;
    const spacing = 10.0;
    final tileWidth = (width - padding * 2 - spacing * (count - 1)) / count;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: count,
      mainAxisExtent: tileWidth / _gridCoverAspect,
      crossAxisSpacing: spacing,
      mainAxisSpacing: spacing,
    );
  }

  /// 解析封面文件路径，缺失时返回 null。
  String? _coverPathOf(PlatformLibrary platform, GameEntry game) {
    final relative = game.cover;
    if (relative == null || relative.isEmpty) return null;
    // 应用分类的封面是原生侧写好的图标绝对路径，不需要拼平台目录。
    if (platform.directory == _appsDirectory) {
      return _fileExists(relative) ? relative : null;
    }
    final path = p.join(platform.directory, relative);
    return _fileExists(path) ? path : null;
  }

  Widget _gameCard(
    PlatformLibrary platform,
    GameEntry game, {
    required VoidCallback onTap,
    int index = 0,
    int total = 0,
  }) {
    // 焦点跟随滚动：网格一屏放不下时，方向键把焦点移到屏外的卡片上会
    // 自动滚回来，手柄不会「按着按着焦点就没了」。
    return FocusScrollAnchor(
      child: GameGridCard(
        platform: platform,
        game: game,
        coverPath: _coverPathOf(platform, game),
        playSeconds: _playSecondsOf(platform, game),
        index: index,
        total: total,
        onTap: onTap,
        onFocusChange: (focused) => _onGameFocus(platform, game, focused),
      ),
    );
  }

  Future<void> _openGame(PlatformLibrary platform, GameEntry game) async {
    // 应用分类没有详情页：点卡片直接启动对应 App。
    if (platform.directory == _appsDirectory) {
      final error = await InstalledAppsService.instance.launch(game.file);
      if (!mounted || error == null) return;
      AppToast.show(context, error);
      return;
    }
    final result = await Navigator.of(context).push<bool>(
      AppPageRoute(
        builder: (_) => GameDetailScreen(platform: platform, game: game),
      ),
    );
    // 详情页的修改已就地写回并调用 markChanged，无需整库重扫。
    if (result == true) await _loadStats();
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
            'nes',
            'fc',
            'sfc',
            'snes',
            'gb',
            'gbc',
            'gba',
            'n64',
            'nds',
            '3ds',
            'zip',
            '7z',
            'iso',
            'bin',
            'cue',
            'chd',
            'pbp',
            'cso',
            'md',
            'gen',
            'sms',
            'gg',
            'pce',
            'gcm',
            'rvz',
            'a26',
            'vpk',
            'wbfs',
            'gdi',
            'fds',
          ],
        ),
      ),
    );
    if (romPath == null) return;

    final targetPlatform = await _selectPlatform(romPath);
    if (targetPlatform == null) return;

    final relative = await LibraryService.copyRomToPlatform(
      romPath,
      targetPlatform,
    );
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
      if (result == true) await _loadStats();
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
              child: Text(
                '选择目标平台',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _platforms.length,
                itemBuilder: (context, index) {
                  final platform = _platforms[index];
                  final recommend =
                      platform.platform.toUpperCase() == guessed?.toUpperCase();
                  return ListTile(
                    leading: Icon(
                      Icons.folder_outlined,
                      color: AppTheme.accent,
                    ),
                    title: Text(
                      platform.platform,
                      style: TextStyle(color: AppTheme.textPrimary),
                    ),
                    subtitle: recommend
                        ? Text(
                            '根据扩展名推荐',
                            style: TextStyle(
                              color: AppTheme.success,
                              fontSize: 11,
                            ),
                          )
                        : Text(
                            '${platform.games.length} 款游戏',
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 11,
                            ),
                          ),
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

  /// 与 [PlaytimeService] 一致的统计键，只算一次。
  ///
  /// 过滤、排序、卡片角标都会反复用到它，避免每次重新拼字符串。
  late final String key = PlaytimeService.gameKeyOf(platform, game);

  _CategoryGame(this.platform, this.game);
}
