import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/resource_fields.dart';
import '../services/audio_preferences.dart';
import '../services/dual_screen_service.dart';
import '../services/emulator_preflight.dart';
import '../services/emulator_service.dart';
import '../services/favorites_service.dart';
import '../services/game_emulator_service.dart';
import '../services/gamepad_binding_service.dart';
import '../services/library_controller.dart';
import '../services/library_service.dart';
import '../services/playtime_service.dart';
import '../services/preferences_service.dart';
import '../services/screenscraper_service.dart';
import '../services/settings_backup_service.dart';
import '../services/usage_access_service.dart';
import '../theme.dart';
import '../theme_controller.dart';
import '../widgets/accent_color_picker.dart';
import '../widgets/app_toast.dart';
import '../widgets/console_panel.dart';
import '../widgets/gamepad_navigation.dart';
import '../widgets/permission_dialog.dart';
import '../widgets/settings/settings_nav.dart';
import 'file_browser_screen.dart';
import 'library_edit_screen.dart';
import 'storage_analysis_screen.dart';

class SettingsScreen extends StatefulWidget {
  final ValueChanged<String> onLibraryChanged;

  const SettingsScreen({super.key, required this.onLibraryChanged});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  /// 顶栏「恢复默认设置」按钮：内容区按 ↑ 走到头时的焦点落点。
  final FocusNode _chromeFocus = FocusNode(debugLabel: 'settings-chrome');

  final _devIdController = TextEditingController();
  final _devPasswordController = TextEditingController();
  final _userController = TextEditingController();
  final _passwordController = TextEditingController();
  final _translateKeyController = TextEditingController();
  String? _libraryPath;
  String? _language;
  Set<String> _scrapeFields = <String>{...ResourceFields.defaults};
  bool _autoId = true;
  bool _renameRom = true;
  bool _renameMedia = true;
  bool _showRecentCategory = true;
  bool _showFavoriteCategory = true;

  /// 主页面是否显示「已安装应用」分类。
  bool _showAppsCategory = true;

  /// 网格视图每行卡片数：0 表示按屏幕宽度自动计算。
  int _gridColumns = 0;

  /// 主页面「选项」菜单是否常驻左侧（仅图标）。
  bool _pinnedSideMenu = false;

  /// 主界面右侧是否显示后台任务进度竖条。
  bool _scrapeRail = true;

  /// 双屏异显开关（副屏内容由 [DualScreenService] 统一派发）。
  bool _dualScreen = false;

  /// 系统检测到的屏幕数量（含主屏），用于提示是否插了副屏。
  int _screenCount = 1;

  /// 按键音开关（手柄 / 键盘导航反馈音）。
  bool _uiSounds = AudioPreferences.instance.uiSounds.value;

  /// 媒体资源声音开关（简介视频、媒体轮播视频是否出声）。
  bool _mediaSound = AudioPreferences.instance.mediaSound.value;

  MotionLevel _motion = MotionLevel.full;
  GamepadBindings _bindings = GamepadBindings.defaults;
  String _gamepadHint = 'auto';
  bool _obscure = true;
  bool _obscureDev = true;
  bool _testing = false;
  int _videoDelay = 2;

  /// 主界面自定义背景图的绝对路径；null 表示使用默认背景。
  String? _backgroundImage;

  /// 自定义背景图模糊度（0–100 百分比，0 即原图）。
  double _backgroundBlur = 60;

  /// 游戏详情页同人图背景模糊度（0–100 百分比，0 即原图）。
  double _detailBlur = 60;

  /// 游戏详情页是否用同人图铺底。
  bool _detailFanartBackdrop = true;

  /// 轮播视图下背景是否跟随中间卡片的同人图。
  bool _carouselFollowBackdrop = true;

  /// 轮播视图卡片大小（占可用区域的百分比，60–100）。
  double _carouselCardScale = 100;

  /// 配置备份的手动导出目录；null 表示使用应用默认目录。
  String? _exportDir;

  /// 短于该秒数的会话不计入统计（0 表示全部计入）。
  int _playtimeMinSeconds = PlaytimeService.defaultMinSessionSeconds;

  /// 单次会话的计时上限（分钟）。
  int _playtimeMaxMinutes = PlaytimeService.defaultMaxSessionSeconds ~/ 60;

  /// 启动诊断只保留最近启动的这几款游戏：新启动的进来，最早的一条自动被顶掉。
  static const int _diagnosticLimit = 4;

  /// 启动诊断卡片的候选列表缓存，按游戏库 revision 失效。
  Future<List<_DiagnosticTarget>>? _diagnosticTargetsFuture;
  int _diagnosticTargetsRevision = -1;

  /// 是否已获得「使用情况访问」权限（用于切走时立即结算时长）。
  bool _usageAccess = false;

  /// 当前分组，默认落在「游戏库」——首次配置完向导后回来最常看的状态。
  SettingsGroup _group = SettingsGroup.library;

  /// 设置卡片列表的滚动控制：切换分组时回到顶部，
  /// 否则从「高级」这类短分组切回长分组会停在上一次的滚动位置。
  final ScrollController _scrollController = ScrollController();

  /// 右侧设置项所在的焦点作用域。
  ///
  /// 独立成一个作用域只为一件事：切换分组后能确定地聚焦「第一个设置项」。
  /// 以前靠 [FocusNode.focusInDirection] 按几何位置找，命中的是离分组条目
  /// 最近的那一项——也就是用户看到的「焦点跳到右边第二个/第三个选项」。
  final FocusScopeNode _contentScope = FocusScopeNode(
    debugLabel: 'settings-content',
    // 作用域边界停住：选定左侧分组后，焦点只在右侧这一组设置项里移动，
    // 上下越界由 SettingsContentTraversalPolicy 回绕到首 / 尾项，不会被
    // parentScope 语义甩到左侧分组栏或顶栏上去。
    directionalTraversalEdgeBehavior: TraversalEdgeBehavior.stop,
  );

  /// 把焦点送回左侧分组栏（按 B 时从设置项退回分组栏）。
  final SettingsGroupFocusController _groupFocus =
      SettingsGroupFocusController();

  /// 是否因缺少权限而等待用户从系统设置返回后自动继续选择目录。
  bool _pendingPick = false;

  /// 为「导出目录」授权跳转系统设置后，返回时自动继续选择。
  bool _pendingPickExport = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _initDualScreen();
  }

  /// 双屏异显：读取开关与屏幕数量，并在进入设置页时接管副屏内容。
  void _initDualScreen() {
    final service = DualScreenService.instance;
    _dualScreen = service.enabled.value;
    _screenCount = service.displayCount.value;
    service.displayCount.addListener(_onDisplayCountChanged);
    service.error.addListener(_onDisplayCountChanged);
    service.errorCode.addListener(_onDisplayCountChanged);
    service.active.addListener(_onDisplayCountChanged);
    service.displays.addListener(_onDisplayCountChanged);
    service.claim(
      this,
      const SecondaryPanel.settingsDetail(
        title: '设置',
        subtitle: '选择一个设置项',
        body: '在主屏聚焦或展开某个设置项后，副屏会同步显示该项的说明与当前值。',
      ),
    );
    service.refreshDisplays().then((_) {
      if (mounted) setState(() => _screenCount = service.displayCount.value);
    });
  }

  /// 插拔副屏时更新卡片上的状态提示。
  void _onDisplayCountChanged() {
    if (!mounted) return;
    final service = DualScreenService.instance;
    setState(() {
      _screenCount = service.displayCount.value;
      _dualScreen = service.enabled.value;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DualScreenService.instance.displayCount.removeListener(
      _onDisplayCountChanged,
    );
    DualScreenService.instance.error.removeListener(_onDisplayCountChanged);
    DualScreenService.instance.errorCode.removeListener(_onDisplayCountChanged);
    DualScreenService.instance.active.removeListener(_onDisplayCountChanged);
    DualScreenService.instance.displays.removeListener(_onDisplayCountChanged);
    DualScreenService.instance.release(this);
    _devIdController.dispose();
    _devPasswordController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _translateKeyController.dispose();
    _scrollController.dispose();
    _contentScope.dispose();
    _groupFocus.dispose();
    _chromeFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 从系统「使用情况访问」页面返回时刷新授权状态。
    _refreshUsageAccess();
    if (_pendingPick) {
      _pendingPick = false;
      _resumePickLibrary();
      return;
    }
    if (_pendingPickExport) {
      _pendingPickExport = false;
      _pickExportDir(resumed: true);
    }
  }

  /// 授权返回后：已授权则自动继续打开目录选择器，否则提示一次。
  Future<void> _resumePickLibrary() async {
    if (!mounted) return;
    if (!await LibraryService.hasStorageAccess()) {
      if (mounted) _showMessage('尚未开启“所有文件访问权限”，请重试');
      return;
    }
    if (mounted) await _pickLibrary();
  }

  /// 刷新「使用情况访问」授权状态（从系统设置返回后调用）。
  Future<void> _refreshUsageAccess() async {
    final granted = await UsageAccessService.hasAccess();
    if (!mounted || granted == _usageAccess) return;
    setState(() => _usageAccess = granted);
  }

  /// 跳转系统「使用情况访问」授权页。
  Future<void> _openUsageAccessSettings() async {
    final opened = await UsageAccessService.openSettings();
    if (!opened && mounted) {
      _showMessage('无法打开系统设置，请手动进入「设置 - 应用 - 特殊权限」');
    }
  }

  Future<void> _load() async {
    final path = await PreferencesService.libraryPath;
    final devId = await PreferencesService.ssDevId;
    final devPassword = await PreferencesService.ssDevPassword;
    final user = await PreferencesService.ssUsername;
    final password = await PreferencesService.ssPassword;
    final language = await PreferencesService.language;
    final scrapeFields = await PreferencesService.scrapeFields;
    final autoId = await PreferencesService.autoId;
    final renameRom = await PreferencesService.renameRomOnSave;
    final renameMedia = await PreferencesService.renameMediaOnSave;
    final showRecent = await PreferencesService.showRecentCategory;
    final showFavorite = await PreferencesService.showFavoriteCategory;
    final showApps = await PreferencesService.showAppsCategory;
    final gridColumns = await PreferencesService.gridColumns;
    final pinnedSideMenu = await PreferencesService.pinnedSideMenu;
    final scrapeRail = await PreferencesService.scrapeRailVisible;
    final motion = MotionLevel.fromId(await PreferencesService.motionLevel);
    final bindings = await GamepadBindingService.instance.load();
    final gamepadHint = await PreferencesService.gamepadHint;
    final translateKey = await PreferencesService.translateKey;
    final videoDelay = await PreferencesService.videoAutoPlayDelay;
    final backgroundImage = await PreferencesService.backgroundImage;
    final backgroundBlur = await PreferencesService.backgroundImageBlur;
    final detailBlur = await PreferencesService.gameDetailBlur;
    final detailFanart = await PreferencesService.gameDetailFanartBackdrop;
    final carouselFollow = await PreferencesService.carouselFollowBackdrop;
    final carouselCardScale = await PreferencesService.carouselCardScale;
    final exportDir = await PreferencesService.backupExportDir;
    final playtimeMin = await PreferencesService.playtimeMinSessionSeconds;
    final playtimeMax = await PreferencesService.playtimeMaxSessionMinutes;
    final usageAccess = await UsageAccessService.hasAccess();
    if (!mounted) return;
    // 偏好是权威值：以它为准，避免全局状态与设置页展示不一致。
    ThemeController.instance.motionLevel = motion;
    AppTheme.motionScale.value = motion.scale;
    AppTheme.reduceMotion.value = motion.disablesAnimation;
    AppTheme.backgroundMotion.value = motion == MotionLevel.full;
    setState(() {
      _libraryPath = path;
      _devIdController.text = devId;
      _devPasswordController.text = devPassword;
      _userController.text = user ?? '';
      _passwordController.text = password;
      _translateKeyController.text = translateKey;
      _language = language;
      _scrapeFields = scrapeFields;
      _autoId = autoId;
      _renameRom = renameRom;
      _renameMedia = renameMedia;
      _showRecentCategory = showRecent;
      _showFavoriteCategory = showFavorite;
      _showAppsCategory = showApps;
      _gridColumns = gridColumns;
      _pinnedSideMenu = pinnedSideMenu;
      _scrapeRail = scrapeRail;
      _motion = motion;
      _bindings = bindings;
      _gamepadHint = gamepadHint;
      _videoDelay = videoDelay;
      _backgroundImage = backgroundImage;
      _backgroundBlur = backgroundBlur;
      _detailBlur = detailBlur;
      _detailFanartBackdrop = detailFanart;
      _carouselFollowBackdrop = carouselFollow;
      _carouselCardScale = carouselCardScale;
      _exportDir = exportDir;
      _playtimeMinSeconds = playtimeMin;
      _playtimeMaxMinutes = playtimeMax;
      _usageAccess = usageAccess;
    });
    // 背景图与模糊度是全局状态，由主界面 / 详情页背景直接监听，改完立即生效。
    AppTheme.backgroundImage.value = backgroundImage;
    AppTheme.backgroundBlur.value = backgroundBlur;
    AppTheme.detailBlur.value = detailBlur;
    AppTheme.detailFanartBackdrop.value = detailFanart;
    AppTheme.carouselBackdropFollow.value = carouselFollow;
    AppTheme.carouselCardScale.value = carouselCardScale;
    AppTheme.scrapeRail.value = scrapeRail;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    // 横屏 / 分屏下高度紧张：压矮工具栏与各处留白，避免一屏只露出半张卡片。
    final dense = screen.height < 520;
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        toolbarHeight: dense ? 48 : kToolbarHeight,
        // 「恢复默认设置」已移入「高级」分组，顶栏不再放该按钮。
        // 返回按钮兼作内容区按 ↑ 走到头时的焦点落点，因此必须能手柄聚焦。
        leading: IconButton(
          focusNode: _chromeFocus,
          icon: const BackButtonIcon(),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => Navigator.maybePop(context),
        ),
        title: const Text('设置'),
      ),
      // 手柄：进页面后焦点直接落在设置列表上，方向键可用、A 键选中当前项。
      // 作用域只包 body（包住顶栏会让第一下 ↓ 落到返回按钮上），
      // 顶栏由 chromeFocusNode 承接。
      // B 键分层返回：先从右侧设置项退回左侧分组栏，再退出设置页。
      // 这个 Focus 不参与拖拽走查，只做按键兜底，事件从设置项冒泡上来
      // 时先经过它，因此能抢在全局「返回上一页」之前把焦点送回分组栏。
      body: GamepadPageScope(
        chromeFocusNode: _chromeFocus,
        // 长分组 + 折叠卡片：上下键按整页顺序逐项走并回绕，滚动只向下推进，
        // 避免展开底部卡片后被反向滚动拉回顶部。
        sequentialVertical: true,
        contentFocusNode: _contentScope,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _handlePageKey,
          child: SafeArea(
            child: AppTheme.backdrop(
              child: Column(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        // 宽屏（平板 / 横屏）用左侧分组栏，窄屏用横向分组条，
                        // 360dp 竖屏下不牺牲正文宽度。
                        final wide = constraints.maxWidth >= 700;
                        // 更宽的主屏（双屏掌机的主屏通常是这类分辨率）把设置项排成两栏：
                        // 单列长列表会让内容全挤在左侧、右侧大片留空，滚动距离也翻倍。
                        final twoColumn = constraints.maxWidth >= 1060;
                        // 左右两栏共用同一组上下留白，首行才能对齐在同一水平线上；
                        // 侧栏再往下补 4dp，让选项文字与卡片标题的文字基线对齐。
                        final topInset = dense ? 8.0 : 14.0;
                        final bottomInset = dense ? 16.0 : 32.0;
                        if (!wide) {
                          return _contentList(
                            showStrip: true,
                            topInset: topInset,
                            bottomInset: bottomInset,
                          );
                        }
                        return Row(
                          // 两栏等高：侧栏的选中底色一直铺到页面底部，与内容列等长。
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: dense ? 168 : 196,
                              child: SettingsGroupRail(
                                value: _group,
                                controller: _groupFocus,
                                // 手柄 / 点击选中分组后，焦点顺势进入右侧设置项。
                                onChanged: (value) =>
                                    _selectGroup(value, focusContent: true),
                                dense: dense,
                                padding: EdgeInsets.fromLTRB(
                                  12,
                                  topInset + 4,
                                  8,
                                  bottomInset,
                                ),
                              ),
                            ),
                            Expanded(
                              child: _contentList(
                                showStrip: false,
                                topInset: topInset,
                                bottomInset: bottomInset,
                                twoColumn: twoColumn,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  // 手柄按键提示：跟随设置里的「手柄按键提示」显隐，
                  // 纯触屏 / 键盘用户不会看到这一排占位。
                  const GamepadHintBar(
                    padding: EdgeInsets.fromLTRB(20, 0, 20, 10),
                    hints: [
                      GamepadHint('切换分组', glyph: '↑↓'),
                      GamepadHint('进入 / 修改', action: GamepadAction.open),
                      GamepadHint('返回上一页', action: GamepadAction.back),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _contentList({
    required bool showStrip,
    required double topInset,
    required double bottomInset,
    bool twoColumn = false,
  }) {
    final cards = _groupCards();
    return ListView(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(16, topInset, 16, bottomInset),
      children: [
        if (showStrip)
          SettingsGroupStrip(
            value: _group,
            controller: _groupFocus,
            onChanged: (value) => _selectGroup(value, focusContent: true),
          ),
        // 设置项收进独立作用域，和分组条 / 分组栏隔开：
        // 落点、B 键回退都以「右侧设置项」为边界，不会误判到分组条上。
        // 遍历策略换成「上下回绕」：第一项再按 ↑ 落到最后一项，最后一项
        // 再按 ↓ 回到第一项，焦点始终留在这一组设置项里。
        FocusTraversalGroup(
          policy: SettingsContentTraversalPolicy.instance,
          child: FocusScope(
            node: _contentScope,
            // 作用域节点自己不参与方向键命中：它的矩形覆盖整个内容区，
            // 一旦成为候选，从分组栏按方向键会「进」到作用域节点上而不是
            // 第一个设置项（焦点看起来像消失了）。
            skipTraversal: true,
            // 普通宽度：一行一张卡片，左右边缘始终对齐；
            // 超宽主屏：拆成两栏，避免单列长列表把屏幕右侧整片留空。
            child: twoColumn
                ? _twoColumnCards(cards)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < cards.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        cards[i],
                      ],
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  /// 超宽屏双栏：卡片按奇偶分到左右两列，一屏能看更多设置项。
  ///
  /// 两列共用同一个滚动容器（外层 ListView），所以仍然是整体滚动；
  /// 方向键按几何关系在列间左右移动，落点与单列时一致。
  Widget _twoColumnCards(List<Widget> cards) {
    final left = <Widget>[];
    final right = <Widget>[];
    for (var i = 0; i < cards.length; i++) {
      final column = i.isEven ? left : right;
      if (column.isNotEmpty) column.add(const SizedBox(height: 10));
      column.add(cards[i]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: left,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: right,
          ),
        ),
      ],
    );
  }

  /// 页面级按键兜底：B 先从右侧设置项退回左侧分组栏。
  ///
  /// 返回 true 表示已消费，事件不会再冒泡到全局的「返回上一页」。
  /// 焦点已经在分组栏（或页面上没有任何控件）时保持不消费，
  /// 由全局处理器正常退出设置页。
  KeyEventResult _handlePageKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final bindings = GamepadBindingService.instance.bindings;
    final isBack =
        key == bindings.keyOf(GamepadAction.back) ||
        key == LogicalKeyboardKey.escape;
    if (!isBack) return KeyEventResult.ignored;
    // 只有焦点确实落在「设置项」上才做这层回退。
    if (!_contentScope.hasFocus) return KeyEventResult.ignored;
    if (!_groupFocus.isAttached) return KeyEventResult.ignored;
    _groupFocus.focus(_group);
    return KeyEventResult.handled;
  }

  /// 切换设置分组：回到列表顶部，避免从短分组切回长分组时停在中间。
  ///
  /// [focusContent] 用于「用户在左侧分组栏按 A / 点击选中分组」的场景：把手柄
  /// 焦点顺势送进右侧该分组的第一个设置项，否则焦点留在分组栏上，方向键只会
  /// 在顶部几个分组之间打转，看起来就是「进不去这一级的设置项」。
  void _selectGroup(SettingsGroup value, {bool focusContent = false}) {
    if (value == _group) {
      if (focusContent) _focusContentPane();
      return;
    }
    setState(() => _group = value);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (focusContent) _focusContentPane();
  }

  /// 帧尾把焦点从分组栏送进内容区。
  ///
  /// 取「内容区阅读顺序上的第一个设置项」，而不是按几何方向找最近的
  /// 那个：分组条目与设置卡片在纵向上并排，方向键命中哪一张取决于两栏的
  /// 行高差，结果经常是右边第二个 / 第三个选项。
  void _focusContentPane() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final scopeContext = _contentScope.context;
      if (scopeContext == null) return;
      // ignoreCurrentFocus 是关键：作用域里还留着上一次的落点，
      // 不忽略它的话「第一个」会变成「旧落点的下一个」。
      final policy =
          FocusTraversalGroup.maybeOf(scopeContext) ??
          ReadingOrderTraversalPolicy();
      final first = policy.findFirstFocus(
        _contentScope,
        ignoreCurrentFocus: true,
      );
      first?.requestFocus();
    });
  }

  /// 当前分组的设置项：一个子项一行，全部整行、默认折叠。
  ///
  /// 外观与可读性原来是一张超长卡片，展开后一屏放不下十几项；拆成一行一项后
  /// 折叠状态就能一眼看到全部入口，展开也只影响自己那一行。
  List<Widget> _groupCards() {
    final cards = switch (_group) {
      SettingsGroup.library => <Widget>[
        _libraryCard(),
        _storageCard(),
        _playtimeCard(),
      ],
      SettingsGroup.appearance => <Widget>[
        _themeModeCard(),
        _accentCard(),
        _fontSizeCard(),
        _gridColumnsCard(),
        _gamepadHintCard(),
        _categoriesCard(),
        _sideMenuCard(),
        _scrapeRailCard(),
        _carouselBackdropCard(),
        _carouselCardScaleCard(),
        _mainBackgroundCard(),
        _detailBackdropCard(),
        _motionCard(),
        _dualScreenCard(),
        _audioCard(),
      ],
      SettingsGroup.scrape => <Widget>[
        _accountCard(),
        _translateCard(),
        _optionsCard(),
      ],
      SettingsGroup.advanced => <Widget>[
        _backupCard(),
        _gamepadCard(),
        _diagnosticsCard(),
        _resetCard(),
      ],
    };
    // 每张卡片都是「焦点跟随滚动」的锚点：方向键把焦点移到折叠行时，若它
    // 已经被滚出可视区就自动滚回来，长分组里不会出现「焦点跑到屏幕外」。
    return <Widget>[for (final card in cards) FocusScrollAnchor(child: card)];
  }

  /// 游戏库相关设置。默认折叠：分组里两张卡片都展开时一屏放不下，
  /// 需要滚动才能看全，折叠后首屏能同时看到两个入口。
  Widget _libraryCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-library'),
      title: '游戏库',
      icon: Icons.folder_shared_outlined,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            _libraryPath ?? '尚未绑定游戏库总目录',
            style: TextStyle(
              color: _libraryPath == null
                  ? AppTheme.textSecondary
                  : AppTheme.textPrimary,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _pickLibrary,
              icon: const Icon(Icons.folder_open, size: 16),
              label: const Text('选择目录'),
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
            ),
            const SizedBox(width: 10),
            TextButton.icon(
              onPressed: _libraryPath == null ? null : _rescanLibrary,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('重新扫描'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Material(
          color: AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _libraryPath == null ? null : _openLibraryEdit,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(Icons.tune, size: 18, color: AppTheme.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '平台与排序',
                          style: TextStyle(
                            color: _libraryPath == null
                                ? AppTheme.textSecondary
                                : AppTheme.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '重命名、排序、添加平台、导入 ROM',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppTheme.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 游玩统计：最短计入时长、单次计时上限与「使用情况访问」授权。
  ///
  /// 计时以模拟器实际前台时间为准：阈值决定多短的会话算误启动、
  /// 多长的会话视为忘记退出；授权后切到桌面 / 其它应用会立即结算。
  Widget _playtimeCard() {
    const minOptions = <int, String>{
      0: '全部计入',
      3: '3 秒',
      5: '5 秒',
      10: '10 秒',
      30: '30 秒',
    };
    const maxOptions = <int, String>{
      120: '2 小时',
      240: '4 小时',
      480: '8 小时',
      720: '12 小时',
      1440: '24 小时',
    };
    final maxLabel =
        maxOptions[_playtimeMaxMinutes] ??
        '${(_playtimeMaxMinutes / 60).toStringAsFixed(1)} 小时';
    return GlassExpansionCard(
      key: const ValueKey('settings-playtime'),
      title: '游玩统计',
      icon: Icons.timer_outlined,
      summary: '最短 $_playtimeMinSeconds 秒 · 上限 $maxLabel',
      children: [
        Text(
          '最短计入时长',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in minOptions.entries)
              GlassChip(
                label: option.value,
                selected: _playtimeMinSeconds == option.key,
                onTap: () {
                  setState(() => _playtimeMinSeconds = option.key);
                  PreferencesService.setPlaytimeMinSessionSeconds(option.key);
                  PlaytimeService.instance.reloadLimits();
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '短于该时长的会话视为误启动，不计入游玩时长',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
        const SizedBox(height: 14),
        Text(
          '单次计时上限',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in maxOptions.entries)
              GlassChip(
                label: option.value,
                selected: _playtimeMaxMinutes == option.key,
                onTap: () {
                  setState(() => _playtimeMaxMinutes = option.key);
                  PreferencesService.setPlaytimeMaxSessionMinutes(option.key);
                  PlaytimeService.instance.reloadLimits();
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '超过上限自动结算，避免忘记退出导致时长虚高',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(
                _usageAccess
                    ? Icons.verified_outlined
                    : Icons.info_outline_rounded,
                size: 16,
                color: _usageAccess ? AppTheme.accent : AppTheme.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '使用情况访问',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _usageAccess
                          ? '已授权：切到桌面或其它应用时立即停止计时'
                          : '未授权：需回到应用后才结算，切走后可能多算',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _usageAccess ? null : _openUsageAccessSettings,
                child: Text(_usageAccess ? '已开启' : '去开启'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 存储分析：统计 ROM / 媒体 / 存档占用，并可清理应用缓存。
  /// 原先位于「选项 → 库工具」，现移入设置中的游戏库分组。
  Widget _storageCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-storage'),
      title: '存储分析',
      icon: Icons.pie_chart_outline_rounded,
      children: [
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _openStorageAnalysis,
              icon: const Icon(Icons.pie_chart_outline_rounded, size: 16),
              label: const Text('打开存储分析'),
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openStorageAnalysis() async {
    // 复用 LibraryController 已加载的平台数据，避免进入页面时全量重扫。
    final libraries = LibraryController.instance.snapshot.platforms;
    if (libraries.isEmpty) {
      _showMessage('请先绑定游戏库');
      return;
    }
    await Navigator.of(context).push<void>(
      AppPageRoute<void>(
        settings: const RouteSettings(name: 'storage-analysis'),
        builder: (_) => StorageAnalysisScreen(libraries: libraries),
      ),
    );
  }

  Future<void> _openLibraryEdit() async {
    await Navigator.of(context).push<void>(
      // 平台 / 模拟器变更后同样回传，让游戏库页无需重进立即刷新。
      AppPageRoute(
        builder: (_) => LibraryEditScreen(onChanged: widget.onLibraryChanged),
      ),
    );
    if (mounted) await _load();
  }

  /// 明暗主题：整行折叠项，折叠时右侧显示当前模式。
  Widget _themeModeCard() {
    final controller = ThemeController.instance;
    return GlassExpansionCard(
      key: const ValueKey('settings-theme-mode'),
      title: '明暗主题',
      icon: Icons.brightness_6_outlined,
      summary: controller.mode.label,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in AppThemeMode.values)
              GlassChip(
                label: mode.label,
                selected: controller.mode == mode,
                onTap: () async {
                  // 等调色板应用完成再重建，避免先用旧颜色画一帧。
                  await controller.setMode(mode);
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
      ],
    );
  }

  /// 主题色：预设色 + 色盘自选，折叠时显示当前色名。
  Widget _accentCard() {
    final controller = ThemeController.instance;
    return GlassExpansionCard(
      key: const ValueKey('settings-accent'),
      title: '主题色',
      icon: Icons.color_lens_outlined,
      summary: controller.accentLabel,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in ThemeController.accents)
              _accentChip(
                option,
                controller.accent.toARGB32() == option.color.toARGB32(),
              ),
            // 预设之外的颜色走色盘自选：任意色值都能作为主题色。
            _customAccentChip(!controller.accentIsPreset),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '当前：${controller.accentLabel}',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  /// 字体大小：只影响界面文字，按比例缩放全局排版。
  Widget _fontSizeCard() {
    final controller = ThemeController.instance;
    return GlassExpansionCard(
      key: const ValueKey('settings-font-size'),
      title: '字体大小',
      icon: Icons.format_size_rounded,
      summary: _fontScaleLabel(controller.fontScale),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (scale, label) in _fontScaleOptions)
              GlassChip(
                label: label,
                selected: (controller.fontScale - scale).abs() < 0.01,
                onTap: () async {
                  await controller.setFontScale(scale);
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '仅影响界面文字，不改变游戏画面与详情页截图',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  /// 网格视图密度：每行卡片数，行数由屏幕高度自动决定。
  Widget _gridColumnsCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-grid-columns'),
      title: '网格视图密度',
      icon: Icons.grid_view_rounded,
      summary: _gridColumnsLabel,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in const <int, String>{
              0: '自动',
              4: '4×2',
              5: '5×3',
              6: '6×3',
            }.entries)
              GlassChip(
                label: option.value,
                selected: _gridColumns == option.key,
                onTap: () {
                  setState(() => _gridColumns = option.key);
                  PreferencesService.setGridColumns(option.key);
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '「4×2」表示每行 4 张，可见行数由屏幕高度自动决定',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  /// 手柄按键提示：只控制界面上的 A/B 键提示，不影响按键映射本身。
  Widget _gamepadHintCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-gamepad-hint'),
      title: '手柄按键提示',
      icon: Icons.sports_esports_outlined,
      summary: _gamepadHintLabel,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in const <String, String>{
              'auto': '自动',
              'always': '始终显示',
              'off': '关闭',
            }.entries)
              GlassChip(
                label: option.value,
                selected: _gamepadHint == option.key,
                onTap: () {
                  setState(() => _gamepadHint = option.key);
                  PreferencesService.setGamepadHint(option.key);
                },
              ),
          ],
        ),
      ],
    );
  }

  /// 顶部分类：最近游玩 / 收藏 / 已安装应用，可任意组合。
  Widget _categoriesCard() {
    final visible = <bool>[
      _showRecentCategory,
      _showFavoriteCategory,
      _showAppsCategory,
    ].where((enabled) => enabled).length;
    return GlassExpansionCard(
      key: const ValueKey('settings-categories'),
      title: '主页面分类',
      icon: Icons.view_carousel_outlined,
      summary: '显示 $visible / 3',
      children: [
        _switchTile(
          '顶部显示「最近游玩」分类',
          _showRecentCategory,
          (v) => setState(() => _showRecentCategory = v),
          (v) => PreferencesService.setShowRecentCategory(v),
        ),
        _switchTile(
          '顶部显示「收藏」分类',
          _showFavoriteCategory,
          (v) => setState(() => _showFavoriteCategory = v),
          (v) => PreferencesService.setShowFavoriteCategory(v),
        ),
        _switchTile(
          '顶部显示「已安装应用」分类',
          _showAppsCategory,
          (v) => setState(() => _showAppsCategory = v),
          (v) => PreferencesService.setShowAppsCategory(v),
        ),
      ],
    );
  }

  /// 主页面选项菜单的形态：常驻左侧图标栏或悬浮按钮。
  Widget _sideMenuCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-side-menu'),
      title: '选项菜单',
      icon: Icons.view_sidebar_outlined,
      summary: _pinnedSideMenu ? '常驻左侧' : '悬浮按钮',
      children: [
        _switchTile(
          '常驻左侧图标栏',
          _pinnedSideMenu,
          (v) => setState(() => _pinnedSideMenu = v),
          (v) => PreferencesService.setPinnedSideMenu(v),
        ),
        const SizedBox(height: 4),
        Text(
          '关闭后回到左上角的菜单按钮，点开才显示侧栏',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  /// 后台任务提示：主界面右侧的搜刮 / 翻译进度条。
  Widget _scrapeRailCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-scrape-rail'),
      title: '后台任务提示',
      icon: Icons.linear_scale_rounded,
      summary: _scrapeRail ? '显示' : '隐藏',
      children: [
        _switchTile('右侧显示搜刮进度条', _scrapeRail, (v) {
          // 同步全局状态：回到主界面立刻生效，不用等下一次搜刮。
          setState(() => _scrapeRail = v);
          AppTheme.scrapeRail.value = v;
        }, (v) => PreferencesService.setScrapeRailVisible(v)),
      ],
    );
  }

  /// 轮播视图背景：是否跟随卡片同人图切换整页背景。
  Widget _carouselBackdropCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-carousel-backdrop'),
      title: '轮播视图背景',
      icon: Icons.blur_circular_rounded,
      summary: _carouselFollowBackdrop ? '跟随同人图' : '使用主界面背景',
      children: [
        _switchTile('背景随卡片同人图变化', _carouselFollowBackdrop, (v) {
          setState(() => _carouselFollowBackdrop = v);
          // 同步全局状态：回到主界面立刻按新开关重算背景，无需重启。
          AppTheme.carouselBackdropFollow.value = v;
        }, (v) => PreferencesService.setCarouselFollowBackdrop(v)),
      ],
    );
  }

  /// 轮播视图卡片大小：卡片太大时上下会顶满整块区域，留白不足且压迫感强。
  ///
  /// 这里只暴露百分比，实际换算在主界面轮播组件里按可用区域做，横屏 / 竖屏 /
  /// 分屏都能得到一致的比例；拖动过程中即时预览，松手才落盘。
  Widget _carouselCardScaleCard() {
    final percent = _carouselCardScale.round();
    return GlassExpansionCard(
      key: const ValueKey('settings-carousel-card-scale'),
      title: '轮播视图卡片大小',
      icon: Icons.aspect_ratio_rounded,
      summary: percent >= 100 ? '铺满可用区域' : '占可用区域 $percent%',
      children: [
        // 整行焦点：←/→ 每次 5%，比拖滑块更容易停在整数档位上。
        _sliderRow(
          label: '占可用区域',
          value: _carouselCardScale,
          min: 60,
          max: 100,
          step: 5,
          divisions: 8,
          hint: '调小后卡片四周留白更多，横屏时相邻卡片露出的部分也更多。',
          onChanged: (v) {
            setState(() => _carouselCardScale = v);
            // 同步全局状态：主界面轮播立即按新尺寸重排。
            AppTheme.carouselCardScale.value = v;
          },
          onChangeEnd: (v) => PreferencesService.setCarouselCardScale(v),
        ),
      ],
    );
  }

  /// 主界面背景：自定义图片 + 模糊度（同时作用于轮播同人图背景）。
  Widget _mainBackgroundCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-main-background'),
      title: '主界面背景图',
      icon: Icons.wallpaper_outlined,
      summary: _backgroundImage == null ? '默认背景' : '自定义图片',
      children: [
        // 设置页看不到主界面，这里给一张缩略图确认当前选中的是哪张。
        if (_backgroundImage != null) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              height: 64,
              width: double.infinity,
              child: Image.file(
                File(_backgroundImage!),
                // 缩略图按显示宽度解码，避免为了 64 高的预览解码整张大图。
                cacheWidth: 640,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    ColoredBox(color: AppTheme.subtleFill),
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _pickBackgroundImage,
              icon: const Icon(Icons.image_outlined, size: 16),
              label: Text(_backgroundImage == null ? '选择图片' : '更换图片'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
            if (_backgroundImage != null)
              TextButton.icon(
                onPressed: _clearBackgroundImage,
                icon: const Icon(Icons.close, size: 16),
                label: const Text('恢复默认'),
              ),
          ],
        ),
        // 模糊度同时作用于「自定义背景图」与「轮播同人图背景」，因此即使
        // 没选自定义背景图也要显示：只用轮播同人图当背景的用户同样需要调它。
        const SizedBox(height: 10),
        _blurRow(
          label: '模糊度',
          value: _backgroundBlur,
          hint:
              '对自定义背景图与轮播同人图背景同时生效，0% 为原图，'
              '建议 40%–70% 兼顾氛围与可读性',
          onChanged: (value) {
            // 先写全局 notifier：回主界面即可看到效果，不必等松手。
            setState(() => _backgroundBlur = value);
            AppTheme.backgroundBlur.value = value;
          },
          onChangeEnd: PreferencesService.setBackgroundImageBlur,
        ),
      ],
    );
  }

  /// 详情页背景：是否用同人图铺底 + 模糊度。
  Widget _detailBackdropCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-detail-backdrop'),
      title: '详情页背景',
      icon: Icons.movie_filter_outlined,
      summary: _detailFanartBackdrop ? '同人图铺底' : '已关闭',
      children: [
        _switchTile('显示该游戏的同人图背景', _detailFanartBackdrop, (v) {
          setState(() => _detailFanartBackdrop = v);
          // 全局 notifier：已经打开的详情页也会立刻跟随，不用退出重进。
          AppTheme.detailFanartBackdrop.value = v;
        }, (v) => PreferencesService.setGameDetailFanartBackdrop(v)),
        const SizedBox(height: 4),
        _blurRow(
          label: '模糊度',
          value: _detailBlur,
          enabled: _detailFanartBackdrop,
          hint: '0% 为原图；关闭上面的开关后，详情页不再显示同人图背景',
          onChanged: (value) {
            setState(() => _detailBlur = value);
            AppTheme.detailBlur.value = value;
          },
          onChangeEnd: PreferencesService.setGameDetailBlur,
        ),
      ],
    );
  }

  /// 字号档位：`(缩放比例, 显示名)`，不能用 const map（double 作 key 不合法）。
  static const List<(double, String)> _fontScaleOptions = <(double, String)>[
    (1.0, '标准'),
    (1.15, '较大'),
    (1.3, '特大'),
  ];

  String _fontScaleLabel(double scale) {
    for (final (option, label) in _fontScaleOptions) {
      if ((scale - option).abs() < 0.01) return label;
    }
    return '自定义';
  }

  String get _gridColumnsLabel {
    const options = <int, String>{0: '自动', 4: '4×2', 5: '5×3', 6: '6×3'};
    return options[_gridColumns] ?? '自动';
  }

  String get _gamepadHintLabel {
    const options = <String, String>{
      'auto': '自动',
      'always': '始终显示',
      'off': '关闭',
    };
    return options[_gamepadHint] ?? '自动';
  }

  /// 数值滑块行：整行作为一个焦点项，←/→ 逐步调节，A 也能前进一档。
  ///
  /// 原生 [Slider] 只能「被聚焦后按方向键」，而它的焦点提示只有拇指外一圈很淡的
  /// overlay，手柄玩家在毛玻璃背景上几乎看不见焦点停在哪；拖动条本身也不是
  /// 一整个可聚焦的矩形。改成整行焦点后：焦点框、左侧指示条和开关行一致，
  /// ←/→ 精确步进，触摸仍然可以直接拖。
  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required String hint,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
    double? step,
    int? divisions,
    bool enabled = true,
  }) {
    final stepSize = step ?? (max - min) / (divisions ?? 10);

    void nudge(int direction) {
      if (!enabled) return;
      final next = (value + stepSize * direction).clamp(min, max).toDouble();
      if ((next - value).abs() < 1e-6) return;
      // 手柄调整是「一次一格」，直接落盘，不需要等拖动结束。
      onChanged(next);
      onChangeEnd(next);
    }

    return AppFocusRow(
      onLeft: enabled ? () => nudge(-1) : null,
      onRight: enabled ? () => nudge(1) : null,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                label,
                style: TextStyle(
                  color: enabled
                      ? AppTheme.textPrimary
                      : AppTheme.textSecondary,
                  fontSize: 13,
                ),
              ),
              // 滑块只保留指针拖动：键盘 / 手柄的方向键交给整行的
              // AppFocusRow 处理，避免「焦点在滑块上时左右键被它吃掉」。
              Expanded(
                child: ExcludeFocus(
                  child: SliderTheme(
                    data: SliderThemeData(
                      trackHeight: 3,
                      activeTrackColor: AppTheme.accent,
                      inactiveTrackColor: AppTheme.border,
                      thumbColor: AppTheme.accent,
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                    ),
                    child: Slider(
                      value: value.clamp(min, max),
                      min: min,
                      max: max,
                      divisions: divisions,
                      label: '${value.round()}%',
                      // 上层的开关关掉时不隐藏滑块，而是禁用并变灰：
                      // 位置不动，用户知道这里还有一个可调的参数。
                      onChanged: enabled ? onChanged : null,
                      onChangeEnd: enabled ? onChangeEnd : null,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  '${value.round()}%',
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    color: enabled
                        ? AppTheme.textPrimary
                        : AppTheme.textSecondary,
                    fontSize: 12,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ],
          ),
          Text(
            hint,
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// 模糊度滑块行：主界面背景与详情页背景共用同一套外观与交互。
  Widget _blurRow({
    required String label,
    required double value,
    required String hint,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
    bool enabled = true,
  }) {
    return _sliderRow(
      label: label,
      value: value,
      min: 0,
      max: 100,
      step: 1,
      divisions: 100,
      hint: hint,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
      enabled: enabled,
    );
  }

  /// 选择自定义主界面背景图：拷贝到应用私有目录后写入偏好并立即生效。
  Future<void> _pickBackgroundImage() async {
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    // 再次选择时从上次图片所在目录开始，通常就是用户放壁纸的地方。
    final current = _backgroundImage == null ? null : File(_backgroundImage!);
    final start = current != null && current.parent.existsSync()
        ? current.parent.path
        : root;
    final picked = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: start,
          mode: FileBrowserMode.file,
          extensions: const <String>['jpg', 'jpeg', 'png', 'webp'],
          title: '选择背景图片',
        ),
      ),
    );
    if (picked == null || !mounted) return;
    try {
      // 拷贝到应用私有目录：原图被移动或删除后背景仍然可用。
      final dir = await getApplicationSupportDirectory();
      final target = Directory(p.join(dir.path, 'background'));
      await target.create(recursive: true);
      final ext = p.extension(picked).toLowerCase();
      // 固定文件名，换图直接覆盖，不在私有目录堆积旧副本。
      final file = File(
        p.join(target.path, ext.isEmpty ? 'main.png' : 'main$ext'),
      );
      await File(picked).copy(file.path);
      // 换了扩展名时旧副本会留在同一目录，顺手清掉。
      final previous = _backgroundImage;
      if (previous != null && previous != file.path) {
        try {
          await File(previous).delete();
        } catch (_) {}
      }
      await PreferencesService.setBackgroundImage(file.path);
      AppTheme.backgroundImage.value = file.path;
      if (!mounted) return;
      setState(() => _backgroundImage = file.path);
      _showMessage('背景图已更新');
    } catch (e) {
      if (mounted) _showMessage('设置背景图失败：$e');
    }
  }

  /// 清除自定义背景图，回到默认渐变背景。
  Future<void> _clearBackgroundImage() async {
    final previous = _backgroundImage;
    await PreferencesService.setBackgroundImage(null);
    AppTheme.backgroundImage.value = null;
    if (previous != null) {
      // 副本只服务背景图，删掉即可；失败也无副作用。
      try {
        await File(previous).delete();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _backgroundImage = null);
    _showMessage('已恢复默认背景');
  }

  /// 动效强度：完整 / 均衡 / 精简 / 关闭，修改立即作用于全局动画。
  Widget _motionCard() {
    final controller = ThemeController.instance;
    return GlassExpansionCard(
      key: const ValueKey('settings-motion'),
      title: '动效强度',
      icon: Icons.animation,
      summary: _motion.label,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final level in MotionLevel.values)
              GlassChip(
                label: level.label,
                selected: _motion == level,
                onTap: () async {
                  await controller.setMotionLevel(level);
                  if (!mounted) return;
                  setState(() => _motion = level);
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          _motion.description,
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  /// 双屏异显：把第二块屏幕变成游戏简介 / 媒体资源 / 设置项的第二画面。
  Widget _dualScreenCard() {
    final service = DualScreenService.instance;
    final hasSecondary = _screenCount > 1;
    // 以原生是否真的把副屏窗口展示出来为准：只相信自己开启了开关时，
    // 副屏失败（镜像屏 / 窗口被拒）会表现为「两块屏还是同一画面」。
    final displayed = service.active.value;
    final failure = service.error.value;
    // 错误码比文案有用得多：文案只描述现象，码能定位到具体环节。
    final code = service.errorCode.value;
    final failureText = failure == null
        ? null
        : (code == null || code.isEmpty ? failure : '[$code] $failure');
    final summary = service.displaySummary;
    final displayLines = _displayLines(service.displays.value);
    final String status;
    if (!_dualScreen) {
      status = '关闭';
    } else if (displayed) {
      status = '已开启';
    } else if (failureText != null) {
      status = '无法显示';
    } else if (hasSecondary) {
      status = '正在启动';
    } else {
      status = '等待副屏';
    }
    return GlassExpansionCard(
      key: const ValueKey('settings-dual-screen'),
      title: '双屏异显',
      icon: Icons.connected_tv,
      summary: status,
      secondaryFacts: <String>[
        '检测到屏幕：$_screenCount 块',
        if (summary != null) summary,
        if (!hasSecondary) '当前未检测到副屏',
        if (failureText != null) failureText,
      ],
      secondaryBody:
          '开启后，第二块屏幕会同步显示主界面焦点卡片的简介与视频、'
          '游戏详情页的媒体资源轮播，以及这里选中的设置项说明。',
      children: [
        _switchTile(
          '开启双屏异显',
          _dualScreen,
          (v) {
            setState(() => _dualScreen = v);
          },
          (v) async {
            await DualScreenService.instance.setEnabled(v);
            if (!mounted) return;
            setState(
              () =>
                  _screenCount = DualScreenService.instance.displayCount.value,
            );
          },
        ),
        const SizedBox(height: 4),
        Text(
          failureText ??
              (hasSecondary
                  ? '已检测到 $_screenCount 块屏幕：主界面的焦点卡片、'
                        '详情页的媒体资源与选中的设置项会同步到副屏。'
                  : '当前只有一块屏幕。连接副屏（折叠屏外屏 / 外接显示器）后，'
                        '开启本项即可自动显示。'),
          style: TextStyle(
            color: failureText != null
                ? AppTheme.accent
                : AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        // 出故障时即使拿不到显示器清单也要能看到诊断入口。
        if (displayLines.isNotEmpty || failureText != null) ...[
          const SizedBox(height: 12),
          _diagnosticsBox(displayLines),
        ],
      ],
    );
  }

  /// 声音开关：按键音与媒体资源声音。
  Widget _audioCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-audio'),
      title: '声音',
      icon: Icons.volume_up_outlined,
      summary:
          '${_uiSounds ? '按键音开' : '按键音关'} · '
          '${_mediaSound ? '媒体声音开' : '媒体声音关'}',
      secondaryFacts: <String>[
        '按键音：${_uiSounds ? '开启' : '关闭'}',
        '媒体资源声音：${_mediaSound ? '开启' : '关闭'}',
      ],
      secondaryBody:
          '按键音：手柄方向键、确认键与返回键的点击反馈音。'
          '媒体资源声音：主界面简介视频和游戏详情页轮播视频是否出声；'
          '关闭后视频仍然播放，只是静音。',
      children: [
        _switchTile('按键音', _uiSounds, (v) => setState(() => _uiSounds = v), (
          v,
        ) async {
          await AudioPreferences.instance.setUiSounds(v);
          if (!mounted) return;
          setState(() => _uiSounds = AudioPreferences.instance.uiSounds.value);
        }),
        _switchTile(
          '媒体资源声音',
          _mediaSound,
          (v) => setState(() => _mediaSound = v),
          (v) async {
            await AudioPreferences.instance.setMediaSound(v);
            if (!mounted) return;
            setState(
              () => _mediaSound = AudioPreferences.instance.mediaSound.value,
            );
          },
        ),
        const SizedBox(height: 4),
        Text(
          '进入模拟器后主屏与副屏的媒体视频都会自动暂停，'
          '不会在后台继续播放声音。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  /// 显示器诊断信息：把原生真实探测结果摊开，避免「双屏不生效」时无从排查。
  Widget _diagnosticsBox(List<String> lines) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.monitor_heart_outlined,
                size: 14,
                color: AppTheme.accent,
              ),
              const SizedBox(width: 6),
              Text(
                '显示器诊断',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              // 副屏黑屏时最需要的就是这一屏：错误码 + 各阶段耗时 + 时间线。
              TextButton(
                onPressed: _showDualScreenDiagnostics,
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 24),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  '诊断代码',
                  style: TextStyle(
                    color: AppTheme.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                line,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 11,
                  height: 1.45,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 打开完整诊断报告：错误码、各阶段耗时、引擎状态与最近时间线。
  ///
  /// 只展示不可编辑的 `SelectableText` + 一键复制，方便直接贴出来排查。
  Future<void> _showDualScreenDiagnostics() async {
    final service = DualScreenService.instance;
    final data = await service.fetchDiagnostics();
    if (!mounted) return;
    if (data.isEmpty) {
      AppToast.show(context, '当前环境不支持双屏诊断');
      return;
    }
    final report = service.buildDiagnosticsReport(data);
    final code = data['errorCode'];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.bug_report_outlined, size: 18, color: AppTheme.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                code is String && code.isNotEmpty ? '双屏诊断 · $code' : '双屏诊断',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 16),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: SelectableText(
              report,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 11,
                height: 1.45,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (!dialogContext.mounted) return;
              AppToast.show(dialogContext, '诊断信息已复制');
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 把原生回传的显示器参数整理成人类可读的诊断行。
  List<String> _displayLines(List<Map<String, Object?>> displays) {
    const stateNames = <int, String>{
      0: '状态未知',
      1: '熄屏',
      2: '点亮',
      3: '休眠',
      4: '休眠',
      5: 'VR',
      6: '挂起',
    };
    final lines = <String>[];
    for (final display in displays) {
      final id = display['id'];
      final name = '${display['name'] ?? '未命名'}';
      final width = display['width'];
      final height = display['height'];
      final density = display['density'];
      final state = display['state'];
      final usable = display['usable'] == true;
      // 会参与副屏展示尝试的屏（含厂商 private 屏 / 镜像克隆屏）：原生会
      // 按 rank 挨个试，所以这里不能只按 usable 判「不可用」。
      final candidate = (display['candidate'] ?? usable) == true;
      final size = (width is num && height is num) ? '$width×$height' : '尺寸未知';
      final stateName = state is num
          ? (stateNames[state.toInt()] ?? '状态未知')
          : '状态未知';
      final label = id == 0 ? '主屏' : '屏幕 $id';
      // `usable` 是「能否独立显示」的静态判定（presentation 且非 private）；
      // private 屏（镜像 / 厂商双屏服务持有）仍会被尝试，单独提示。
      final capability = id == 0
          ? '主屏'
          : usable
          ? '可独立显示'
          : candidate
          ? '镜像 / 厂商持有（仍会尝试）'
          : '不可用';
      lines.add(
        '$label · $name · $size'
        '${density is num ? ' · ${density}dpi' : ''} · $stateName · $capability',
      );
    }
    return lines;
  }

  /// 手柄按键映射：每个动作可单独重新绑定，立即生效。
  Widget _gamepadCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-gamepad'),
      title: '手柄按键映射',
      icon: Icons.sports_esports_outlined,
      children: [
        for (final action in GamepadAction.values) _bindingRow(action),
        const SizedBox(height: 6),
        Row(
          children: [
            TextButton.icon(
              onPressed: _bindings.isDefault ? null : _resetBindings,
              icon: const Icon(Icons.restore, size: 16),
              label: const Text('恢复默认映射'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _bindingRow(GamepadAction action) {
    final key = _bindings.keyOf(action);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  action.label,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  action.description,
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: AppTheme.subtleFill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppTheme.border),
            ),
            child: Text(
              GamepadBindings.labelOf(key),
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 4),
          TextButton(
            onPressed: () => _rebind(action),
            child: const Text('重新绑定'),
          ),
        ],
      ),
    );
  }

  Future<void> _rebind(GamepadAction action) async {
    final key = await showDialog<LogicalKeyboardKey>(
      context: context,
      builder: (_) => GamepadRebindDialog(action: action),
    );
    if (key == null || !mounted) return;
    final next = _bindings.rebind(action, key);
    await GamepadBindingService.instance.save(next);
    if (!mounted) return;
    setState(() => _bindings = next);
    _showMessage('「${action.label}」已绑定到 ${GamepadBindings.labelOf(key)}');
  }

  Future<void> _resetBindings() async {
    await GamepadBindingService.instance.reset();
    if (!mounted) return;
    setState(() => _bindings = GamepadBindingService.instance.bindings);
    _showMessage('手柄映射已恢复默认');
  }

  /// 重置设置：把外观与行为设置恢复默认。
  ///
  /// 原来放在顶栏右上角，手柄 / 触屏都容易误触，现在收进「高级」分组。
  Widget _resetCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-reset'),
      title: '重置设置',
      icon: Icons.restart_alt,
      children: [
        Text(
          '把主题、字号、动效、手柄映射、搜刮选项等外观与行为设置恢复默认。'
          '游戏库目录、账号凭据、收藏与游玩统计不受影响。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: _restoreDefaults,
          icon: const Icon(Icons.settings_backup_restore, size: 16),
          label: const Text('恢复默认设置'),
          style: FilledButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            backgroundColor: AppTheme.subtleFill,
          ),
        ),
      ],
    );
  }

  /// 配置备份：导出 / 导入。
  Widget _backupCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-backup'),
      title: '配置备份',
      icon: Icons.save_outlined,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _exportSettings,
              icon: const Icon(Icons.ios_share, size: 16),
              label: const Text('导出配置'),
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
            ),
            OutlinedButton.icon(
              onPressed: _importSettingsFromFile,
              icon: const Icon(Icons.file_open_outlined, size: 16),
              label: const Text('从文件导入'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _importSettingsFromClipboard,
              icon: const Icon(Icons.content_paste, size: 16),
              label: const Text('从剪贴板导入'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          '备份包含外观与行为偏好、手柄按键映射，以及 ScreenScraper 账号、'
          '翻译 Key 与 WebDAV 服务器信息（含密码）；库目录、游戏库内容、'
          '收藏与游玩统计不写入备份。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 14),
        _sectionLabel('导出目录'),
        Row(
          children: [
            Icon(
              Icons.folder_outlined,
              size: 16,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _exportDir ?? '应用默认目录（文档 / retroengine_exports）',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _exportDir == null
                      ? AppTheme.textSecondary
                      : AppTheme.textPrimary,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: _pickExportDir,
              child: Text(_exportDir == null ? '选择' : '更改'),
            ),
            if (_exportDir != null)
              IconButton(
                tooltip: '恢复默认目录',
                iconSize: 18,
                color: AppTheme.textSecondary,
                icon: const Icon(Icons.restart_alt),
                onPressed: _clearExportDir,
              ),
          ],
        ),
      ],
    );
  }

  /// 启动诊断：对最近启动过的游戏复制启动前检查结果。
  ///
  /// 原来这个入口在游戏详情页的「更多操作」里，排查「点了没反应」时得先
  /// 进到具体游戏；移到设置后可以挑最近启动过的几款游戏复制信息，
  /// 全程不启动游戏。只保留最近 [_diagnosticLimit] 款，滚动替换旧的。
  Widget _diagnosticsCard() {
    final textStyle = TextStyle(
      color: AppTheme.textSecondary,
      fontSize: 11,
      height: 1.6,
    );
    return GlassExpansionCard(
      key: const ValueKey('settings-diagnostics'),
      title: '启动诊断',
      icon: Icons.bug_report_outlined,
      summary: '复制最近 $_diagnosticLimit 款启动游戏的诊断信息',
      children: [
        Text(
          '复制 ROM、模拟器、核心、BIOS、存储权限等启动前检查结果，'
          '用于排查「点了没反应」「启动即闪退」。只做检查，不会启动游戏。'
          '列表只保留最近 $_diagnosticLimit 款，新启动的游戏会顶掉最早的一条。',
          style: textStyle,
        ),
        const SizedBox(height: 12),
        FutureBuilder<List<_DiagnosticTarget>>(
          future: _diagnosticTargets(),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text('正在检索最近启动的游戏…', style: textStyle),
                ],
              );
            }
            final targets = snapshot.data ?? const <_DiagnosticTarget>[];
            if (targets.isEmpty) {
              return Text('还没有可诊断的记录。启动过一次游戏后，这里会列出最近玩过的游戏。', style: textStyle);
            }
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final target in targets)
                  OutlinedButton.icon(
                    onPressed: () => _copyDiagnostics(target),
                    icon: const Icon(Icons.copy_all_outlined, size: 15),
                    label: Text(
                      target.game.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.textPrimary,
                      side: BorderSide(color: AppTheme.border),
                      textStyle: const TextStyle(fontSize: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  /// 最近启动、且仍存在于游戏库里的游戏（最多 [_diagnosticLimit] 款）。
  Future<List<_DiagnosticTarget>> _diagnosticTargets() {
    final revision = LibraryController.instance.snapshot.revision;
    if (_diagnosticTargetsFuture == null ||
        revision != _diagnosticTargetsRevision) {
      _diagnosticTargetsRevision = revision;
      _diagnosticTargetsFuture = _loadDiagnosticTargets();
    }
    return _diagnosticTargetsFuture!;
  }

  Future<List<_DiagnosticTarget>> _loadDiagnosticTargets() async {
    final recent = await PlaytimeService.instance.recent(limit: 40);
    final byKey = <String, _DiagnosticTarget>{};
    for (final platform in LibraryController.instance.snapshot.platforms) {
      for (final game in platform.games) {
        byKey[FavoritesService.gameKeyOf(platform, game)] = _DiagnosticTarget(
          platform: platform,
          game: game,
        );
      }
    }
    final targets = <_DiagnosticTarget>[];
    for (final entry in recent) {
      final target = byKey[entry.gameKey];
      if (target == null) continue; // 游戏已从库中移除
      targets.add(target);
      if (targets.length >= _diagnosticLimit) break;
    }
    return targets;
  }

  /// 对指定游戏跑一次启动前检查，并把结果写进剪贴板。
  Future<void> _copyDiagnostics(_DiagnosticTarget target) async {
    final override = await GameEmulatorService.instance.load(
      GameEmulatorService.keyOf(target.platform, target.game),
    );
    final config = await EmulatorService.instance.resolveConfig(
      platformName: target.platform.platform,
      override: override,
    );
    final diagnostics = await EmulatorPreflight.run(
      platformName: target.platform.platform,
      config: config,
      romPath: p.join(target.platform.directory, target.game.file),
    );
    final text = StringBuffer()
      ..writeln('游戏：${target.game.name}')
      ..write(diagnostics.toText());
    await Clipboard.setData(ClipboardData(text: text.toString()));
    if (!mounted) return;
    AppToast.show(context, '诊断信息已复制', icon: Icons.copy_all_outlined);
  }

  /// 选择配置导出目录（走系统存储授权，与游戏库目录选择同一套流程）。
  Future<void> _pickExportDir({bool resumed = false}) async {
    if (!resumed) {
      final access = await ensureStorageAccessPrompt(
        context,
        isMounted: () => mounted,
      );
      if (!mounted) return;
      if (access == StorageAccessPrompt.openedSettings) {
        // 从系统设置返回后由生命周期回调继续，避免对话框随页面一起消失。
        _pendingPickExport = true;
        return;
      }
      if (access != StorageAccessPrompt.granted) return;
    }

    final initial = _exportDir ?? await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) =>
            FileBrowserScreen(initialPath: initial, title: '选择导出目录'),
      ),
    );
    if (path == null || !mounted) return;
    await PreferencesService.setBackupExportDir(path);
    if (!mounted) return;
    setState(() => _exportDir = path);
    _showMessage('导出目录已设为：$path');
  }

  Future<void> _clearExportDir() async {
    await PreferencesService.setBackupExportDir(null);
    if (!mounted) return;
    setState(() => _exportDir = null);
    _showMessage('已恢复默认导出目录');
  }

  Future<void> _exportSettings() async {
    try {
      final path = await SettingsBackupService.exportToFile(
        directory: _exportDir,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '配置已导出',
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
          ),
          content: SelectableText(
            '已保存到：\n$path\n\n可复制该文件到其它设备，在「从文件导入」中选择它。',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 13,
              height: 1.6,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) _showMessage('导出失败：$e');
    }
  }

  Future<void> _importSettingsFromFile() async {
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: root,
          mode: FileBrowserMode.file,
          extensions: const <String>['json'],
          title: '选择配置文件',
        ),
      ),
    );
    if (path == null || !mounted) return;
    try {
      final text = await File(path).readAsString();
      await _applyImport(text);
    } catch (e) {
      if (mounted) _showMessage('导入失败：$e');
    }
  }

  Future<void> _importSettingsFromClipboard() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '粘贴配置 JSON',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: TextField(
          controller: controller,
          maxLines: 8,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
          decoration: const InputDecoration(hintText: '粘贴导出的 JSON 内容'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.trim().isEmpty || !mounted) return;
    await _applyImport(text);
  }

  Future<void> _applyImport(String text) async {
    try {
      final applied = await SettingsBackupService.importJson(text);
      if (!mounted) return;
      await _load();
      _showMessage('已导入 $applied 项设置');
    } catch (e) {
      if (mounted) _showMessage('导入失败：$e');
    }
  }

  Future<void> _restoreDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '恢复默认设置？',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: Text(
          '将重置主题、字号、动效、手柄映射与搜刮选项等外观与行为设置。'
          '游戏库目录、账号凭据、收藏与游玩统计不受影响。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 13,
            height: 1.6,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await SettingsBackupService.restoreDefaults();
    if (!mounted) return;
    await ThemeController.instance.load();
    await _load();
    if (mounted) {
      setState(() {
        _dualScreen = DualScreenService.instance.enabled.value;
        _screenCount = DualScreenService.instance.displayCount.value;
      });
    }
    _showMessage('已恢复默认设置');
  }

  /// 主题色选项：色点 + 名称，选中时附加对勾。
  Widget _accentChip(AccentOption option, bool selected) {
    final swatch = AppTheme.isDark
        ? Color.lerp(option.color, Colors.white, 0.24)!
        : option.color;
    final foreground = selected ? AppTheme.onAccent : AppTheme.textSecondary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: () async {
          await ThemeController.instance.setAccent(option.color);
          if (mounted) setState(() {});
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.accent : AppTheme.palette.glassFill,
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: selected ? AppTheme.accent : AppTheme.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: swatch,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? AppTheme.onAccent.withValues(alpha: 0.4)
                        : AppTheme.border,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                option.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: foreground,
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 4),
                Icon(Icons.check_rounded, size: 16, color: foreground),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 自定义主题色入口：圆形色环 + 「自定义」，点击打开色盘。
  Widget _customAccentChip(bool selected) {
    final controller = ThemeController.instance;
    final foreground = selected ? AppTheme.onAccent : AppTheme.textSecondary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: _pickCustomAccent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.accent : AppTheme.palette.glassFill,
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: selected ? AppTheme.accent : AppTheme.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  // 未选中时画一圈彩虹，提示这里可以选任意颜色。
                  gradient: selected
                      ? null
                      : const SweepGradient(
                          colors: <Color>[
                            Color(0xFFFF3B30),
                            Color(0xFFFFCC00),
                            Color(0xFF34C759),
                            Color(0xFF32ADE6),
                            Color(0xFF5856D6),
                            Color(0xFFAF52DE),
                            Color(0xFFFF3B30),
                          ],
                        ),
                  color: selected ? controller.accent : null,
                  border: Border.all(
                    color: selected
                        ? AppTheme.onAccent.withValues(alpha: 0.4)
                        : Colors.transparent,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '自定义',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: foreground,
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 4),
                Icon(Icons.check_rounded, size: 16, color: foreground),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 打开色盘选择任意主题色，确认后立即生效并持久化。
  Future<void> _pickCustomAccent() async {
    final controller = ThemeController.instance;
    final picked = await showAccentColorPicker(
      context,
      initial: controller.accent,
    );
    if (picked == null || !mounted) return;
    await controller.setAccent(picked);
    if (mounted) setState(() {});
  }

  Widget _accountCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-scraper'),
      title: 'ScreenScraper 账号',
      icon: Icons.account_circle_outlined,
      children: [
        Text(
          '需自行在 screenscraper.fr 注册开发者账号（免费）。',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _devIdController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '开发者 ID（devid）',
            prefixIcon: Icon(
              Icons.badge_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _devPasswordController,
          obscureText: _obscureDev,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '开发者密码（devpassword）',
            prefixIcon: Icon(
              Icons.vpn_key_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
            suffixIcon: IconButton(
              tooltip: _obscureDev ? '显示开发者密码' : '隐藏开发者密码',
              icon: Icon(
                _obscureDev
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () => setState(() => _obscureDev = !_obscureDev),
            ),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _userController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '用户名 / SSID',
            prefixIcon: Icon(
              Icons.person_outline,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _passwordController,
          obscureText: _obscure,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '密码',
            prefixIcon: Icon(
              Icons.lock_outline,
              size: 18,
              color: AppTheme.textSecondary,
            ),
            suffixIcon: IconButton(
              tooltip: _obscure ? '显示密码' : '隐藏密码',
              icon: Icon(
                _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            FilledButton.tonal(
              onPressed: _saveAccount,
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
              child: const Text('保存凭据'),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _testing ? null : _testConnection,
              icon: _testing
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.accent,
                      ),
                    )
                  : const Icon(Icons.wifi_tethering, size: 16),
              label: const Text('测试连接'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _translateCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-translate'),
      title: '翻译',
      icon: Icons.translate,
      children: [
        Text(
          '在 apihz.cn 用户中心获取通讯密钥后填入。',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _translateKeyController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '翻译接口 KEY',
            prefixIcon: Icon(
              Icons.vpn_key_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.tonal(
          onPressed: _saveTranslateKey,
          style: FilledButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            backgroundColor: AppTheme.subtleFill,
          ),
          child: const Text('保存 KEY'),
        ),
      ],
    );
  }

  Widget _optionsCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-options'),
      title: '搜刮选项',
      icon: Icons.tune,
      summary: '${_scrapeFields.length} 项内容',
      children: [
        // 两个下拉项并排：各占一半宽度，窄屏（卡片宽度不足）时自动落成单列。
        LayoutBuilder(
          builder: (context, constraints) {
            final sideBySide = constraints.maxWidth >= 420;
            final language = _languageRow();
            final video = _videoDelayRow();
            if (!sideBySide) {
              return Column(
                children: [language, const SizedBox(height: 6), video],
              );
            }
            return Row(
              children: [
                Expanded(child: language),
                const SizedBox(width: 12),
                Expanded(child: video),
              ],
            );
          },
        ),
        _divider(),
        _scrapeContentHeader(),
        const SizedBox(height: 8),
        _scrapeFieldGrid(),
        const SizedBox(height: 7),
        Row(
          children: [
            Icon(
              Icons.info_outline_rounded,
              size: 12,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                '未勾选的字段不会被下载或写入',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ),
          ],
        ),
        _divider(),
        _sectionLabel('保存'),
        _switchTile(
          '新游戏自动生成 UUID',
          _autoId,
          (v) => setState(() => _autoId = v),
          (v) => PreferencesService.setAutoId(v),
        ),
        _switchTile(
          '保存时按游戏名重命名 ROM 文件（保留扩展名）',
          _renameRom,
          (v) => setState(() => _renameRom = v),
          (v) => PreferencesService.setRenameRomOnSave(v),
        ),
        _switchTile(
          '保存时同步重命名 media 媒体文件夹',
          _renameMedia,
          (v) => setState(() => _renameMedia = v),
          (v) => PreferencesService.setRenameMediaOnSave(v),
        ),
      ],
    );
  }

  /// 搜刮内容标题行：标题 + 已选计数 + 全选 / 清空快捷操作。
  Widget _scrapeContentHeader() {
    final total = ResourceFields.all.length;
    return Row(
      children: [
        Text(
          '搜刮内容',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: AppTheme.accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            '${_scrapeFields.length}/$total',
            style: TextStyle(
              color: AppTheme.accent,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const Spacer(),
        _tinyAction('全选', () => _setAllScrapeFields(true)),
        Text('|', style: TextStyle(color: AppTheme.border, fontSize: 11)),
        _tinyAction('清空', () => _setAllScrapeFields(false)),
      ],
    );
  }

  /// 小号文字按钮：全选 / 清空这类辅助操作，不抢主视觉。
  Widget _tinyAction(String label, VoidCallback onTap) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 26),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        foregroundColor: AppTheme.accent,
        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
      ),
      child: Text(label),
    );
  }

  /// 区块分隔线：搜刮选项内部按「语言 / 内容 / 保存」分块。
  Widget _divider() {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: 12),
      color: AppTheme.border,
    );
  }

  void _setAllScrapeFields(bool value) {
    final next = value ? <String>{...ResourceFields.all} : <String>{};
    setState(() => _scrapeFields = next);
    PreferencesService.setScrapeFields(next);
  }

  /// 首选语言（紧凑行，供双列排布复用）。
  Widget _languageRow() {
    final current = _language ?? 'en';
    final at = math.max(
      0,
      _languageOptions.indexWhere((option) => option.key == current),
    );
    void pick(int delta) {
      final next = _languageOptions[(at + delta) % _languageOptions.length];
      setState(() => _language = next.key);
      PreferencesService.setLanguage(next.key);
    }

    return _choiceRow(
      icon: Icons.translate_outlined,
      label: '首选语言',
      value: _languageOptions[at].value,
      onPrev: () => pick(-1),
      onNext: () => pick(1),
    );
  }

  /// 视频自动播放（紧凑行，供双列排布复用）。
  Widget _videoDelayRow() {
    final at = math.max(
      0,
      _videoDelayOptions.indexWhere((option) => option.key == _videoDelay),
    );
    void pick(int delta) {
      final next = _videoDelayOptions[(at + delta) % _videoDelayOptions.length];
      setState(() => _videoDelay = next.key);
      PreferencesService.setVideoAutoPlayDelay(next.key);
    }

    return _choiceRow(
      icon: Icons.play_circle_outline,
      label: '视频自动播放',
      value: _videoDelayOptions[at].value,
      onPrev: () => pick(-1),
      onNext: () => pick(1),
    );
  }

  /// 语言选项 / 视频自动播放档位：左右切换行按这些顺序循环。
  static const List<MapEntry<String, String>> _languageOptions = [
    MapEntry('zh', '中文'),
    MapEntry('en', 'English'),
    MapEntry('ja', '日本語'),
  ];

  static const List<MapEntry<int, String>> _videoDelayOptions = [
    MapEntry(-1, '不自动播放'),
    MapEntry(0, '立即播放'),
    MapEntry(2, '2 秒后'),
    MapEntry(5, '5 秒后'),
  ];

  /// 左右就地切换的选项行，代替 [DropdownButton]。
  ///
  /// 下拉框对手柄很不友好：先按 A 展开浮层、再在浮层里找、再按 A 确认，浮层的
  /// 焦点还不归页面管。换成整行后 → 下一项、← 上一项，A 也切到下一项，触摸
  /// 直接点也一样，且手柄视觉和开关行统一。
  Widget _choiceRow({
    required IconData icon,
    required String label,
    required String value,
    required VoidCallback onPrev,
    required VoidCallback onNext,
  }) {
    final arrow = AppTheme.textSecondary.withValues(alpha: 0.7);
    return AppFocusRow(
      onTap: onNext,
      onLeft: onPrev,
      onRight: onNext,
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppTheme.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
            ),
          ),
          Icon(Icons.chevron_left_rounded, size: 18, color: arrow),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 64),
            child: Text(
              value,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppTheme.accent,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Icon(Icons.chevron_right_rounded, size: 18, color: arrow),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Text(
        text,
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// 搜刮字段的选择网格：固定三栏的胶囊按钮。
  ///
  /// 不用 `Checkbox`：它自带 48px 最小点击区，三栏下每行会被撑到 30+ 高，
  /// 而且界面看起来只是一排排方框。胶囊在同样的三栏里更紧凑，选中态用主题色
  /// 描边 + 填充表达，整块面板也更像「可选项」而不是表单。
  Widget _scrapeFieldGrid() {
    const columns = 3;
    const gap = 6.0;
    final fields = ResourceFields.all;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final field in fields)
              SizedBox(width: width, child: _scrapeFieldChip(field)),
          ],
        );
      },
    );
  }

  /// 单个字段胶囊：整块可点，选中时填充主题色淡底 + 主题色描边。
  Widget _scrapeFieldChip(String field) {
    final checked = _scrapeFields.contains(field);
    // 胶囊很小，选中态和焦点态必须能同时分辨：选中改底色，
    // 焦点额外套一圈强调色描边 + 光晕（手柄焦点在这类密集网格里最容易丢失）。
    return FocusGlow(
      radius: 8,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _toggleScrapeField(field, !checked),
          child: AnimatedContainer(
            duration: AppTheme.scaled(const Duration(milliseconds: 140)),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
            decoration: BoxDecoration(
              color: checked
                  ? AppTheme.accent.withValues(alpha: 0.16)
                  : AppTheme.subtleFill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: checked
                    ? AppTheme.accent.withValues(alpha: 0.55)
                    : AppTheme.border,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  checked ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 13,
                  color: checked ? AppTheme.accent : AppTheme.textSecondary,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    ResourceFields.labelOf(field),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: checked
                          ? AppTheme.textPrimary
                          : AppTheme.textSecondary,
                      fontSize: 11.5,
                      height: 1.2,
                      fontWeight: checked ? FontWeight.w600 : FontWeight.w400,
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

  void _toggleScrapeField(String field, bool value) {
    final next = <String>{..._scrapeFields};
    if (value) {
      next.add(field);
    } else {
      next.remove(field);
    }
    setState(() => _scrapeFields = next);
    PreferencesService.setScrapeFields(next);
  }

  /// 设置项开关行。
  ///
  /// 整行是一个焦点单位：手柄按 A 切换、按 ← 关 / → 开，不必先把焦点挪到右侧
  /// 那个小小的 Switch 上（以前整行有两个停靠点，方向键会卡在行中间）。
  /// Switch 本身不参与焦点遍历，只作为状态的视觉呈现，触摸时仍可直接点。
  Widget _switchTile(
    String label,
    bool value,
    ValueChanged<bool> onUiChanged,
    Future<void> Function(bool) persist,
  ) {
    void set(bool next) {
      if (next == value) return;
      onUiChanged(next);
      persist(next);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: AppFocusRow(
        onTap: () => set(!value),
        onLeft: () => set(false),
        onRight: () => set(true),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
            ),
            // Switch 只作为状态呈现，不参与焦点遍历：整行已经是焦点单位，
            // ExcludeFocus 保证方向键不会在「同一行里」多停一次。
            ExcludeFocus(
              child: Switch(
                value: value,
                activeThumbColor: AppTheme.accent,
                onChanged: set,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickLibrary() async {
    // Android 11+ 无“所有文件访问权限”时文件浏览器读不到共享存储，先引导授权；
    // 用户从系统设置返回后自动继续选择目录。
    final access = await ensureStorageAccessPrompt(
      context,
      isMounted: () => mounted,
    );
    if (!mounted) return;
    if (access == StorageAccessPrompt.openedSettings) {
      _pendingPick = true;
      return;
    }
    if (access != StorageAccessPrompt.granted) return;

    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(initialPath: root, title: '选择游戏库总目录'),
      ),
    );
    if (path == null || !mounted) return;

    // 1. 先持久化路径，保证从系统设置授权返回后无需重新选择。
    await PreferencesService.setLibraryPath(path);
    if (!mounted) return;
    setState(() => _libraryPath = path);

    // 2. 在通知父级（会重建本页、销毁 State）之前完成授权引导，
    //    否则对话框会随 State 一起消失。
    final outcome = await ensureDirectoryAccess(
      context,
      path,
      isMounted: () => mounted,
    );
    if (!mounted) return;
    if (outcome == DirectoryAccessOutcome.awaitingSettings) {
      _showMessage('目录已保存，开启“所有文件访问权限”后返回应用会自动读取');
    }

    // 3. 再同步给主页面。
    widget.onLibraryChanged(path);
  }

  /// 「重新扫描」：按当前目录通知游戏库重新扫描，并给出明确反馈。
  ///
  /// 目录变更本身已即时生效，这里只承担「手动重新发现 ROM」的职责，
  /// 避免再出现点了没反应的“应用绑定”式按钮。
  void _rescanLibrary() {
    final path = _libraryPath;
    if (path == null || path.isEmpty) return;
    _showMessage('正在按当前目录重新扫描游戏库');
    // 统一走 LibraryController：订阅方会自动收到新快照。
    LibraryController.instance.load(path: path, incremental: false);
  }

  Future<void> _saveAccount() async {
    final devId = _devIdController.text.trim();
    final devPassword = _devPasswordController.text.trim();
    if (devId.isEmpty != devPassword.isEmpty) {
      _showMessage('开发者 ID 与开发者密码需要成对填写');
      return;
    }
    try {
      await PreferencesService.setSsDevId(devId);
      await PreferencesService.setSsDevPassword(devPassword);
      await PreferencesService.setSsUsername(_userController.text.trim());
      await PreferencesService.setSsPassword(_passwordController.text.trim());
    } catch (e) {
      debugPrint('[Settings] 保存凭据失败：$e');
      if (mounted) _showMessage('保存失败：设备加密存储不可用');
      return;
    }
    if (mounted) {
      AppToast.show(
        context,
        '凭据已保存',
        icon: Icons.check_circle_outline,
        color: AppTheme.success,
      );
    }
  }

  Future<void> _saveTranslateKey() async {
    try {
      await PreferencesService.setTranslateKey(
        _translateKeyController.text.trim(),
      );
    } catch (e) {
      debugPrint('[Settings] 保存翻译 KEY 失败：$e');
      if (mounted) _showMessage('保存失败：设备加密存储不可用');
      return;
    }
    if (mounted) {
      _showMessage('翻译 KEY 已保存');
    }
  }

  Future<void> _testConnection() async {
    final devId = _devIdController.text.trim();
    final devPassword = _devPasswordController.text.trim();
    if (devId.isEmpty || devPassword.isEmpty) {
      _showMessage('请先填写并保存 ScreenScraper 开发者 ID / 密码');
      return;
    }
    setState(() => _testing = true);
    final service = ScreenscraperService(
      devId: devId,
      devPassword: devPassword,
      username: _userController.text.trim(),
      password: _passwordController.text.trim(),
      preferredLanguage: _language ?? ScreenscraperConfig.defaultLanguage,
    );
    try {
      // 采用 ssuserInfos.php 做凭据校验（与 neostation-frontend 一致）。
      final info = await service.verifyCredentials(
        _userController.text.trim(),
        _passwordController.text.trim(),
      );
      final user = info['response']?['ssuser'] as Map?;
      final level = user?['niveau']?.toString();
      final requestsToday = user?['requeststoday']?.toString();
      if (mounted) {
        _showMessage(
          level == null
              ? '连接成功，凭据有效'
              : '连接成功，凭据有效（等级 $level，今日请求 $requestsToday）',
        );
      }
    } catch (e) {
      if (!mounted) return;
      // 附加脱敏的实际请求与原始响应，便于判断是参数还是凭据问题。
      var detail = e.toString();
      try {
        final diag = await service.diagnose(
          _userController.text.trim(),
          _passwordController.text.trim(),
        );
        detail +=
            '\n\n--- 请求诊断 ---\n'
            'URL: ${diag['url']}\n'
            '状态码: ${diag['status']}\n'
            '响应: ${diag['body']}';
      } catch (_) {}
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '连接失败',
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
          ),
          content: SingleChildScrollView(
            child: SelectableText(
              detail,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 13,
                height: 1.6,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    AppToast.show(context, message);
  }
}

/// 启动诊断的候选项：游戏库里的平台条目 + 具体游戏。
class _DiagnosticTarget {
  final PlatformLibrary platform;
  final GameEntry game;

  const _DiagnosticTarget({required this.platform, required this.game});
}
