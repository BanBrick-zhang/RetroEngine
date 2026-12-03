import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/resource_fields.dart';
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

  /// 是否因缺少权限而等待用户从系统设置返回后自动继续选择目录。
  bool _pendingPick = false;

  /// 为「导出目录」授权跳转系统设置后，返回时自动继续选择。
  bool _pendingPickExport = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _devIdController.dispose();
    _devPasswordController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _translateKeyController.dispose();
    _scrollController.dispose();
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
        title: const Text('设置'),
        actions: [
          IconButton(
            tooltip: '恢复默认设置',
            onPressed: _restoreDefaults,
            icon: const Icon(Icons.settings_backup_restore),
          ),
        ],
      ),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 宽屏（平板 / 横屏）用左侧分组栏，窄屏用横向分组条，
              // 360dp 竖屏下不牺牲正文宽度。
              final wide = constraints.maxWidth >= 700;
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
                      onChanged: _selectGroup,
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
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _contentList({
    required bool showStrip,
    required double topInset,
    required double bottomInset,
  }) {
    final cards = _groupCards();
    return ListView(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(16, topInset, 16, bottomInset),
      children: [
        if (showStrip)
          SettingsGroupStrip(value: _group, onChanged: _selectGroup),
        // 所有分组统一成「一个子项一行、整行等宽」的折叠列表：
        // 行与行之间只靠固定间距分隔，左右边缘始终对齐，不再混排双列。
        for (var i = 0; i < cards.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          cards[i],
        ],
      ],
    );
  }

  /// 切换设置分组：回到列表顶部，避免从短分组切回长分组时停在中间。
  void _selectGroup(SettingsGroup value) {
    if (value == _group) return;
    setState(() => _group = value);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  /// 当前分组的设置项：一个子项一行，全部整行、默认折叠。
  ///
  /// 外观与可读性原来是一张超长卡片，展开后一屏放不下十几项；拆成一行一项后
  /// 折叠状态就能一眼看到全部入口，展开也只影响自己那一行。
  List<Widget> _groupCards() {
    switch (_group) {
      case SettingsGroup.library:
        return <Widget>[_libraryCard(), _storageCard(), _playtimeCard()];
      case SettingsGroup.appearance:
        return <Widget>[
          _themeModeCard(),
          _accentCard(),
          _fontSizeCard(),
          _gridColumnsCard(),
          _gamepadHintCard(),
          _categoriesCard(),
          _sideMenuCard(),
          _scrapeRailCard(),
          _carouselBackdropCard(),
          _mainBackgroundCard(),
          _detailBackdropCard(),
          _motionCard(),
        ];
      case SettingsGroup.scrape:
        return <Widget>[_accountCard(), _translateCard(), _optionsCard()];
      case SettingsGroup.advanced:
        return <Widget>[_backupCard(), _gamepadCard(), _diagnosticsCard()];
    }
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
          '关闭后改为右下角悬浮按钮，点开才显示菜单',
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

  /// 模糊度滑块行：主界面背景与详情页背景共用同一套外观与交互。
  Widget _blurRow({
    required String label,
    required double value,
    required String hint,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
    bool enabled = true,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              label,
              style: TextStyle(
                color: enabled ? AppTheme.textPrimary : AppTheme.textSecondary,
                fontSize: 13,
              ),
            ),
            Expanded(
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
                  value: value.clamp(0, 100),
                  max: 100,
                  divisions: 100,
                  label: '${value.round()}%',
                  // 上层的开关关掉时不隐藏滑块，而是禁用并变灰：
                  // 位置不动，用户知道这里还有一个可调的参数。
                  onChanged: enabled ? onChanged : null,
                  onChangeEnd: enabled ? onChangeEnd : null,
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

  /// 配置备份：导出 / 导入 / 恢复默认。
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
            TextButton.icon(
              onPressed: _restoreDefaults,
              icon: const Icon(Icons.settings_backup_restore, size: 16),
              label: const Text('恢复默认'),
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
    return Row(
      children: [
        Icon(Icons.translate_outlined, size: 18, color: AppTheme.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '首选语言',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
          ),
        ),
        DropdownButton<String>(
          value: _language ?? 'en',
          isDense: true,
          dropdownColor: AppTheme.surface,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
          underline: const SizedBox(),
          items: const <DropdownMenuItem<String>>[
            DropdownMenuItem(value: 'zh', child: Text('中文')),
            DropdownMenuItem(value: 'en', child: Text('English')),
            DropdownMenuItem(value: 'ja', child: Text('日本語')),
          ],
          onChanged: (value) {
            if (value == null) return;
            setState(() => _language = value);
            PreferencesService.setLanguage(value);
          },
        ),
      ],
    );
  }

  /// 视频自动播放（紧凑行，供双列排布复用）。
  Widget _videoDelayRow() {
    return Row(
      children: [
        Icon(
          Icons.play_circle_outline,
          size: 18,
          color: AppTheme.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '视频自动播放',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
          ),
        ),
        DropdownButton<int>(
          value: _videoDelay,
          isDense: true,
          dropdownColor: AppTheme.surface,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
          underline: const SizedBox(),
          items: const <DropdownMenuItem<int>>[
            DropdownMenuItem(value: 0, child: Text('不自动播放')),
            DropdownMenuItem(value: 2, child: Text('2 秒后')),
            DropdownMenuItem(value: 5, child: Text('5 秒后')),
          ],
          onChanged: (value) {
            if (value == null) return;
            setState(() => _videoDelay = value);
            PreferencesService.setVideoAutoPlayDelay(value);
          },
        ),
      ],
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
    return Material(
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

  Widget _switchTile(
    String label,
    bool value,
    ValueChanged<bool> onUiChanged,
    Future<void> Function(bool) persist,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: AppTheme.accent,
            onChanged: (v) {
              onUiChanged(v);
              persist(v);
            },
          ),
        ],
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
