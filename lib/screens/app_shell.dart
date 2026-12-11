import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pinyin/pinyin.dart';

import '../app_mode.dart';
import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../services/background_scrape_service.dart';
import '../services/gamepad_binding_service.dart';
import '../services/library_controller.dart';
import '../services/preferences_service.dart';
import '../services/toml_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/scrape_progress_chip.dart';
import 'edit_workspace.dart';
import 'file_browser_screen.dart';
import 'game_detail_screen.dart';
import 'settings_screen.dart';
import 'showcase_workspace.dart';
import 'task_center_screen.dart';

/// 应用主屏外壳：左侧平台栏 + 顶栏（模式切换/搜索/工具）+ 双模式工作区。
///
/// 两种模式（均为单屏布局）：
/// - [AppMode.edit] 编辑模式：搜刮、ROM 重命名、savedeck.toml 实时维护，
///   媒体资源直接在右侧工具列卡片内预览，点击可放大 / 播放；
/// - [AppMode.showcase] 展示模式：全幅封面轮播。
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final TextEditingController _search = TextEditingController();
  int _platformIndex = 0;
  String _filter = '';

  // ------------------------------------------------------------ 会话恢复
  //
  // 记住离开时的平台、选中游戏与是否停在详情页，供编辑 / 展示切换和冷启动
  // 回到离开时的界面。平台按目录匹配（重排索引不受影响），游戏按 uuid 匹配。

  /// 会话偏好是否已读取完成（读完后才允许构建工作区，避免用空键初始化）。
  bool _sessionLoaded = false;

  /// 是否已完成一次恢复（只恢复一次，之后正常跟随用户操作）。
  bool _sessionRestored = false;

  /// 当前记录的游戏键（uuid，退回 ROM 文件名）。
  String? _sessionGameKey;

  /// 待恢复的平台目录 / 详情页打开标记。
  String? _pendingPlatformDir;
  bool _pendingOpenDetail = false;

  LibrarySnapshot get _snapshot => LibraryController.instance.snapshot;

  List<PlatformLibrary> get _platforms => _snapshot.platforms;

  PlatformLibrary? get _platform {
    if (_platforms.isEmpty) return null;
    return _platformIndex.clamp(0, _platforms.length - 1) == _platformIndex
        ? _platforms[_platformIndex]
        : _platforms[_platformIndex.clamp(0, _platforms.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    LibraryController.instance.addListener(_onLibraryChanged);
    AppModeController.instance.addListener(_onModeChanged);
    _loadSession();
    if (!_snapshot.hasRoot) {
      LibraryController.instance.load();
    }
  }

  @override
  void dispose() {
    LibraryController.instance.removeListener(_onLibraryChanged);
    AppModeController.instance.removeListener(_onModeChanged);
    _search.dispose();
    super.dispose();
  }

  /// 读取上次离开时的会话状态。
  Future<void> _loadSession() async {
    _pendingPlatformDir = await PreferencesService.sessionPlatform;
    _sessionGameKey = await PreferencesService.sessionGameKey;
    _pendingOpenDetail = await PreferencesService.sessionDetailOpen;
    if (!mounted) return;
    setState(() => _sessionLoaded = true);
    _maybeRestore();
  }

  /// 会话与库都就绪后恢复平台索引；必要时重新打开详情页。
  void _maybeRestore() {
    if (_sessionRestored || !_sessionLoaded || _platforms.isEmpty) return;
    final dir = _pendingPlatformDir;
    if (dir != null && dir.isNotEmpty) {
      final idx = _platforms.indexWhere((p) => p.directory == dir);
      if (idx >= 0) _platformIndex = idx;
    }
    _sessionRestored = true;
    if (mounted) setState(() {});
    if (_pendingOpenDetail) {
      _pendingOpenDetail = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDetail());
    }
  }

  /// 冷启动回到离开时的游戏详情页。
  void _restoreDetail() {
    if (!mounted) return;
    final platform = _platform;
    final key = _sessionGameKey;
    if (platform == null || key == null || key.isEmpty) return;
    GameEntry? game;
    for (final g in platform.games) {
      final id = g.id;
      if ((id != null && id.isNotEmpty && id == key) || g.file == key) {
        game = g;
        break;
      }
    }
    if (game == null) return;
    unawaited(_openDetail(platform, game));
  }

  /// 记录当前平台目录（离开时所在平台）。
  void _persistPlatform() {
    final platform = _platform;
    unawaited(PreferencesService.setSessionPlatform(platform?.directory));
  }

  /// 记录当前游戏键。会话恢复用 ROM 路径（file）作主键——它跨扫描稳定，
  /// 裸 ROM 的随机 uuid 冷启动后会变；匹配时 id / file 二者取其一即可命中。
  void _persistGame(GameEntry? game, {bool? detailOpen}) {
    final key = game?.file;
    _sessionGameKey = key;
    unawaited(PreferencesService.setSessionGameKey(key));
    if (detailOpen != null) {
      unawaited(PreferencesService.setSessionDetailOpen(detailOpen));
    }
  }

  void _onLibraryChanged() {
    if (!mounted) return;
    if (_platformIndex >= _platforms.length) {
      _platformIndex = _platforms.isEmpty ? 0 : _platforms.length - 1;
    }
    setState(() {});
    _maybeRestore();
  }

  void _onModeChanged() {
    if (!mounted) return;
    setState(() {});
  }

  // ------------------------------------------------------------ 交互

  void _setPlatform(int index) {
    if (_platforms.isEmpty) return;
    setState(() {
      _platformIndex = index.clamp(0, _platforms.length - 1);
    });
    // 切平台后旧游戏键失效，重置为新平台首个（工作区会自动选中并回报）。
    _persistPlatform();
    _persistGame(null);
  }

  void _shiftPlatform(int delta) {
    if (_platforms.length < 2) return;
    _setPlatform((_platformIndex + delta) % _platforms.length);
  }

  /// 手柄 L1/R1（或用户重绑）切换平台。
  ///
  /// 轮播只消费左右翻页键（prevGame/nextGame），肩键不被消费，冒泡到这里
  /// 翻译成平台切换，与顶栏按钮的 (L1)/(R1) 提示一致。
  KeyEventResult _handleGamepadKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = GamepadBindingService.instance.bindings.actionOf(
      event.logicalKey,
    );
    if (action == GamepadAction.prevPlatform) {
      _shiftPlatform(-1);
      return KeyEventResult.handled;
    }
    if (action == GamepadAction.nextPlatform) {
      _shiftPlatform(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _openDetail(PlatformLibrary platform, GameEntry game) async {
    // 记录离开位置 = 该游戏 + 详情页打开；返回后取消详情页标记。
    _persistGame(game, detailOpen: true);
    unawaited(PreferencesService.setSessionPlatform(platform.directory));
    await Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => GameDetailScreen(platform: platform, game: game),
      ),
    );
    if (mounted) _persistGame(game, detailOpen: false);
  }

  Future<void> _chooseLibrary() async {
    final path = await Navigator.of(context).push(
      AppPageRoute<String>(
        builder: (_) => FileBrowserScreen(
          initialPath: _snapshot.rootPath ?? '',
          title: '绑定游戏库目录',
        ),
      ),
    );
    if (path == null || path.isEmpty) return;
    await LibraryController.instance.setRootPath(path);
  }

  void _openSettings() {
    Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => SettingsScreen(
          onLibraryChanged: (path) =>
              LibraryController.instance.load(path: path),
        ),
      ),
    );
  }

  void _openTasks() {
    Navigator.of(context)
        .push(AppPageRoute<void>(builder: (_) => const TaskCenterScreen()));
  }

  void _cancelScrape() {
    BackgroundScrapeService.instance.cancelAll();
    AppToast.show(context, '已取消排队中的任务');
  }

  void _retryScrape() {
    BackgroundScrapeService.instance.retryFailed();
    AppToast.show(context, '已重新排队失败任务');
  }

  // ------------------------------------------------------------ 布局

  /// 拼音首字母排序键：中文取拼音首字母；字母 / 数字大写化；其余排最后。
  static String _pinyinInitial(String name) {
    final t = name.trim();
    if (t.isEmpty) return '~';
    final first = t[0];
    if (ChineseHelper.isChinese(first)) {
      final py = PinyinHelper.getFirstWordPinyin(first);
      if (py.isNotEmpty) return py[0].toUpperCase();
    }
    if (_asciiLetter.hasMatch(first)) return first.toUpperCase();
    if (_asciiDigit.hasMatch(first)) return first;
    return '~';
  }

  static final RegExp _asciiLetter = RegExp('[A-Za-z]');
  static final RegExp _asciiDigit = RegExp('[0-9]');

  /// 对当前平台的游戏按「游戏名第一个字的拼音首字母」排序，
  /// 结果写入 sort 字段（001、002 …）并保存 savedeck.toml。
  Future<void> _sortByPinyin() async {
    final platform = _platform;
    if (platform == null || platform.games.isEmpty) return;
    final games = platform.games;
    // 用索引排序保证稳定性：同首字母按名称、再按原顺序。
    final order = List<int>.generate(games.length, (i) => i);
    order.sort((a, b) {
      final c = _pinyinInitial(games[a].name)
          .compareTo(_pinyinInitial(games[b].name));
      if (c != 0) return c;
      final n = games[a].name.compareTo(games[b].name);
      return n != 0 ? n : a.compareTo(b);
    });
    final sorted = <GameEntry>[for (final i in order) games[i]];
    games
      ..clear()
      ..addAll(sorted);
    for (var rank = 0; rank < games.length; rank++) {
      games[rank].sort = (rank + 1).toString().padLeft(3, '0');
    }
    await TomlService.save(platform);
    if (!mounted) return;
    setState(() {});
    AppToast.show(context, '已按拼音首字母排序并写入 sort 字段', icon: Icons.sort_by_alpha);
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    if (!snapshot.hasRoot) {
      return _EmptyShell(loading: snapshot.loading, onBind: _chooseLibrary);
    }
    if (snapshot.loading && snapshot.platforms.isEmpty) {
      return const Center(child: GlassLoader());
    }
    if (snapshot.platforms.isEmpty) {
      return _EmptyShell(
        loading: false,
        error: snapshot.error,
        onBind: _chooseLibrary,
        onRetry: () => LibraryController.instance.load(incremental: false),
      );
    }
    // 会话偏好读完前不构建工作区，避免用空初始键定位。
    if (!_sessionLoaded) {
      return const Center(child: GlassLoader());
    }
    final mode = AppModeController.instance.mode;
    final platform = _platform!;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleGamepadKey,
      child: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _PlatformRail(
              platforms: snapshot.platforms,
              index: _platformIndex,
              mode: mode,
              onSelect: _setPlatform,
              onTasks: _openTasks,
              onSettings: _openSettings,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _TopBar(
                    platform: platform,
                    mode: mode,
                    controller: _search,
                    onFilter: (v) => setState(() => _filter = v),
                    onMode: (m) => AppModeController.instance.setMode(m),
                    onOpenTasks: _openTasks,
                    onCancelScrape: _cancelScrape,
                    onRetryScrape: _retryScrape,
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOut,
                      child: mode == AppMode.edit
                          ? EditWorkspace(
                              key: const ValueKey('edit'),
                              platform: platform,
                              filter: _filter,
                              initialGameKey: _sessionGameKey,
                              onGameSelected: (g) => _persistGame(g),
                              onSortByPinyin: _sortByPinyin,
                            )
                          : ShowcaseWorkspace(
                              key: const ValueKey('showcase'),
                              platform: platform,
                              filter: _filter,
                              initialGameKey: _sessionGameKey,
                              onGameChanged: (g) => _persistGame(g),
                              onOverflow: _shiftPlatform,
                              onOpen: (game) => _openDetail(platform, game),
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
  }
}

/// 左侧平台栏：应用图标、平台列表、任务与设置入口。
class _PlatformRail extends StatelessWidget {
  const _PlatformRail({
    required this.platforms,
    required this.index,
    required this.mode,
    required this.onSelect,
    required this.onTasks,
    required this.onSettings,
  });

  final List<PlatformLibrary> platforms;
  final int index;
  final AppMode mode;
  final ValueChanged<int> onSelect;
  final VoidCallback onTasks;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 76,
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.55),
        border: Border(right: BorderSide(color: AppTheme.border)),
      ),
      child: Column(
        children: <Widget>[
          const SizedBox(height: 10),
          // 品牌字标：app 名称分双行显示，替代原 logo 图标。
          Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Retro',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: AppTheme.textPrimary,
                ),
              ),
              Text(
                'Engine',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: AppTheme.accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 2),
              itemCount: platforms.length,
              itemBuilder: (context, i) {
                final platform = platforms[i];
                return _RailItem(
                  label: platform.platform,
                  count: platform.games.length,
                  selected: i == index,
                  onTap: () => onSelect(i),
                );
              },
            ),
          ),
          Divider(height: 1, color: AppTheme.border),
          IconButton(
            tooltip: '任务中心',
            onPressed: onTasks,
            icon: Icon(
              Icons.pending_actions_outlined,
              color: AppTheme.textSecondary,
            ),
          ),
          IconButton(
            tooltip: mode == AppMode.edit ? '设置' : '设置',
            onPressed: onSettings,
            icon: Icon(Icons.settings_outlined, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final short = label.length > 4 ? label.substring(0, 4) : label;
    return Tooltip(
      message: '$label · $count 款',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          // 选中态的底色、边框与辉光收进同一个圆角矩形：旧实现底色块
          // 比边框外扩一圈，视觉上像一层与边框错位的阴影，二者重合显脏。
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            width: 60,
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: selected
                  ? AppTheme.accent.withValues(alpha: 0.14)
                  : Colors.transparent,
              border: Border.all(
                color: selected ? AppTheme.accent : Colors.transparent,
                width: 1.5,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: AppTheme.accent.withValues(alpha: 0.22),
                        blurRadius: 10,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : const [],
            ),
            child: Column(
              children: <Widget>[
                Text(
                  short,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: selected
                        ? AppTheme.textPrimary
                        : AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$count',
                  style: TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶栏：平台标题、后台任务进度、搜索与模式切换。
///
/// 两种模式的右侧控件位置完全一致（搜索框 + 模式切换贴右缘），
/// 编辑视图左侧留空给后台搜刮进度胶囊；排序按钮已移到游戏卡片区域。
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.platform,
    required this.mode,
    required this.controller,
    required this.onFilter,
    required this.onMode,
    required this.onOpenTasks,
    required this.onCancelScrape,
    required this.onRetryScrape,
  });

  final PlatformLibrary platform;
  final AppMode mode;
  final TextEditingController controller;
  final ValueChanged<String> onFilter;
  final ValueChanged<AppMode> onMode;
  final VoidCallback onOpenTasks;
  final VoidCallback onCancelScrape;
  final VoidCallback onRetryScrape;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 56,
      // 右侧留白收窄：搜索框 / 模式切换成组紧贴顶栏右缘，两种模式一致。
      padding: const EdgeInsets.fromLTRB(12, 0, 2, 0),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppTheme.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 窄屏（<560）压缩：搜索框收窄、模式切换退成纯图标、进度胶囊只留
          // 图标，避免大字号下横向溢出。
          final dense = constraints.maxWidth < 560;
          final searchWidth = dense
              ? 96.0
              : (constraints.maxWidth < 860 ? 150.0 : 220.0);
          return Row(
            children: <Widget>[
              // 编辑视图下平台名与计数移到游戏卡片列表头，顶栏左侧留空，
              // 用来放后台搜刮进度，控件全部贴屏幕右缘成组。
              if (mode != AppMode.edit) ...<Widget>[
                Expanded(
                  child: Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          platform.platform,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
                      if (!dense) ...<Widget>[
                        const SizedBox(width: 8),
                        Text(
                          '${platform.games.length} 款',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                      if (!platform.hasToml) ...<Widget>[
                        const SizedBox(width: 8),
                        Tooltip(
                          message: '该目录还没有 ${TomlService.fileName}，写盘后创建',
                          child: Icon(
                            Icons.warning_amber_rounded,
                            size: 16,
                            color: AppTheme.warning,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else
                const Spacer(),
              // 后台搜刮进度：紧贴搜索框左侧的空白处，横向排布不遮挡内容。
              ValueListenableBuilder<bool>(
                valueListenable: AppTheme.scrapeRail,
                builder: (context, enabled, _) => enabled
                    ? Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ScrapeProgressChip(
                          compact: dense,
                          onOpenTasks: onOpenTasks,
                          onCancel: onCancelScrape,
                          onRetry: onRetryScrape,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              // 搜刮成功 / 失败计数：从游戏卡片列底部迁移至此，
              // 排在进度条右侧、搜索框左侧，与顶栏其它控件统一对齐。
              const ScrapeStatusText(),
              SizedBox(
                width: searchWidth,
                // 顶栏搜索：方向键经过只亮胶囊，点击 / A 才开始输入，
                // 避免在顶栏里挪焦点就弹出键盘挡住列表。
                child: FocusEditField(
                  controller: controller,
                  onChanged: onFilter,
                  textStyle: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: '搜索游戏 / ROM',
                    hintStyle: TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                    prefixIcon: Icon(
                      Icons.search,
                      size: 16,
                      color: AppTheme.textSecondary,
                    ),
                    isDense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: BorderSide(color: AppTheme.border),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              _ModeSegment(mode: mode, onMode: onMode, compact: dense),
            ],
          );
        },
      ),
    );
  }
}

class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    required this.mode,
    required this.onMode,
    this.compact = false,
  });

  final AppMode mode;
  final ValueChanged<AppMode> onMode;

  /// 窄屏：只保留图标，靠 Tooltip 提示含义。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _ModeButton(
            label: '编辑',
            icon: Icons.edit_note_outlined,
            selected: mode == AppMode.edit,
            compact: compact,
            onTap: () => onMode(AppMode.edit),
          ),
          _ModeButton(
            label: '展示',
            icon: Icons.slideshow_outlined,
            selected: mode == AppMode.showcase,
            compact: compact,
            onTap: () => onMode(AppMode.showcase),
          ),
        ],
      ),
    );
  }
}

class _ModeButton extends StatelessWidget {
  const _ModeButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Material(
        color: selected ? AppTheme.accent.withValues(alpha: 0.22) : null,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 14,
              vertical: 7,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  icon,
                  size: 15,
                  color: selected
                      ? AppTheme.textPrimary
                      : AppTheme.textSecondary,
                ),
                if (!compact) ...<Widget>[
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w400,
                      color: selected
                          ? AppTheme.textPrimary
                          : AppTheme.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 未绑定库 / 加载失败时的引导页。
class _EmptyShell extends StatelessWidget {
  const _EmptyShell({
    required this.loading,
    required this.onBind,
    this.error,
    this.onRetry,
  });

  final bool loading;
  final String? error;
  final VoidCallback onBind;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: GlassCard(
        child: SizedBox(
          width: 420,
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.library_add_outlined,
                  size: 44,
                  color: AppTheme.accent,
                ),
                const SizedBox(height: 14),
                Text(
                  '绑定游戏库',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '选择一个包含平台子目录的游戏库根目录。\n'
                  '本工具只负责媒体搜刮、展示与 ${TomlService.fileName} 维护，不启动游戏。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: AppTheme.textSecondary,
                  ),
                ),
                if (error != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: AppTheme.danger),
                  ),
                ],
                const SizedBox(height: 20),
                loading
                    ? const GlassLoader()
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FilledButton.icon(
                            onPressed: onBind,
                            icon: const Icon(Icons.folder_open, size: 18),
                            label: const Text('选择目录并绑定'),
                          ),
                          if (onRetry != null) ...<Widget>[
                            const SizedBox(width: 10),
                            OutlinedButton.icon(
                              onPressed: onRetry,
                              icon: const Icon(Icons.refresh, size: 18),
                              label: const Text('重试'),
                            ),
                          ],
                        ],
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
