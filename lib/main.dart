import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;

import 'data/screenscraper_systems.dart';
import 'screens/library_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/task_center_screen.dart';
// 副屏引擎的实现。入口函数 `secondaryMain` 必须定义在本文件（root library），
// 见下方说明；这里引入实现体，同时让这个库进入编译图，否则 AOT 会裁掉它。
import 'secondary_main.dart';
import 'services/audio_preferences.dart';
import 'services/background_scrape_service.dart';
import 'services/cloud_save_service.dart';
import 'services/dual_screen_service.dart';
import 'services/favorites_service.dart';
import 'services/library_controller.dart';
import 'services/library_service.dart';
import 'services/playtime_service.dart';
import 'services/preferences_service.dart';
import 'services/profile_sync_service.dart';
import 'services/system_service.dart';
import 'theme.dart';
import 'theme_controller.dart';
import 'widgets/app_toast.dart';
import 'widgets/gamepad_navigation.dart';
import 'widgets/keyboard_echo.dart';
import 'widgets/scrape_progress_rail.dart';

/// 全局 Navigator 引用：手柄 B 键退回到上一级需要它。
///
/// 放在 `MaterialApp.builder` 里的处理器位于 Navigator 之上，拿不到
/// `Navigator.of(context)`，只能通过 key 反查。
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'app-navigator',
);

/// 生命周期状态是否应视为「应用仍在前台（可播放媒体）」。
///
/// `resumed` 与 `inactive` 都算前台：`inactive` 表示应用仍然可见、只是暂时
/// 失去窗口焦点（典型场景：双屏掌机拉起副屏 Activity 后主屏变为 inactive）。
/// 此时主 / 副屏视频都应继续播放。只有真正退到后台（`paused` / `hidden` /
/// `detached`，例如拉起模拟器）才需要停。
///
/// 副屏在另一块屏的 Activity 里、不会随主屏失焦收到 pause，只能靠主屏把这一
/// 判定通过原生 `hostForeground` 消息转发过去；旧实现只认 `resumed`，导致副屏
/// 一获得焦点主屏就被判成「不在前台」，副屏视频永远停在黑屏，非得摸一下主屏把
/// 焦点抢回来才播。
bool hostForegroundForState(AppLifecycleState state) =>
    state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

// 方向键（Shortcuts → 焦点遍历）的实现放在 widgets/gamepad_navigation.dart，
// 那里同时承担「焦点还在作用域上」时的兜底，页面无需重复处理方向键。

/// 手柄 / 键盘导航的按键音。
///
/// 挂在 [HardwareKeyboard] 上而不是某个 Focus 节点：按键会先被页面自己的
/// 处理器消费（轮播、列表、设置项……），挂在焦点链上的监听拿不到全部按键，
/// 声音就会时有时无。HardwareKeyboard 的处理器对每个 KeyEvent 都会执行，
/// 且返回 false 不改变原有事件分发。
bool _playNavigationKeySound(KeyEvent event) {
  if (event is! KeyDownEvent) return false;
  if (_navigationSoundKeys.contains(event.logicalKey)) {
    AudioPreferences.instance.playKeySound();
  }
  return false;
}

/// 触发按键音的按键：方向键 + 确认 + 返回。
///
/// 不能写成 `const` 集合：`LogicalKeyboardKey` 重写了 `==`，常量集合不允许。
final Set<LogicalKeyboardKey> _navigationSoundKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.goBack,
  LogicalKeyboardKey.gameButtonA,
  LogicalKeyboardKey.gameButtonB,
};

// ---------------------------------------------------------------------------
// 副屏引擎入口
// ---------------------------------------------------------------------------

/// 副屏（下屏）Flutter 引擎的入口，由原生 `DualScreenBridge` 按名字启动：
/// `DartExecutor.DartEntrypoint(bundlePath, "secondaryMain")`。
///
/// **必须定义在本文件（root library）里**，不能只放在 `secondary_main.dart`。
/// 原生构造 `DartEntrypoint(pathToBundle, name)` 时 `dartEntrypointLibrary`
/// 为 null，引擎侧只会在 `Dart_RootLibrary()`（即本文件编译出的库）里按名字取
/// 字段；定义在其它库里会取到 error 对象，`InvokeMainEntrypoint` 直接失败，
/// 于是「引擎建好了、Activity 显示了、却一行 Dart 都没跑」——现象正是
/// 「副屏界面已显示，但几秒内一直没有画面」。
///
/// `@pragma('vm:entry-point')` 保证 AOT 编译不会把该函数当死代码删除。
@pragma('vm:entry-point')
void secondaryMain() => runSecondaryApp();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  HardwareKeyboard.instance.addHandler(_playNavigationKeySound);
  // 全屏：库、详情、设置等所有页面都隐藏状态栏（时间、电量）与导航栏，
  // 系统栏占的高度随之归零，各页面的安全区/标题栏会自动整体上移。
  await SystemService.enterFullScreen();
  // 大库滚动时图片解码缓存很容易被挤爆并反复重解码，这里的尺寸按
  // 「一屏几十张小图 + 少量大图」估算；真正的内存大头由 DecodedFileImage
  // 按显示尺寸解码 + 磁盘缩略图缓存控制。
  PaintingBinding.instance.imageCache
    ..maximumSize = 480
    ..maximumSizeBytes = 160 << 20;

  // 首帧只等「外观 / 主题」这类必须提前就绪的数据，避免启动闪一帧默认样式。
  // 这些读取互不依赖：先把 Future 全部发出去再逐个 await，等价于并行执行，
  // 不再像以前那样十几次串行往返。
  final backgroundMotion = PreferencesService.backgroundMotion;
  final reduceMotion = PreferencesService.reduceMotion;
  final backgroundImage = PreferencesService.backgroundImage;
  final backgroundBlur = PreferencesService.backgroundImageBlur;
  final detailBlur = PreferencesService.gameDetailBlur;
  final detailFanartBackdrop = PreferencesService.gameDetailFanartBackdrop;
  final carouselBackdropFollow = PreferencesService.carouselFollowBackdrop;
  final carouselCardScale = PreferencesService.carouselCardScale;
  final scrapeRail = PreferencesService.scrapeRailVisible;
  final favorites = FavoritesService.instance.load();
  final playtime = PlaytimeService.instance.load();
  final theme = ThemeController.instance.load(
    systemBrightness:
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
  );

  AppTheme.backgroundMotion.value = await backgroundMotion;
  AppTheme.reduceMotion.value = await reduceMotion;
  AppTheme.backgroundImage.value = await backgroundImage;
  AppTheme.backgroundBlur.value = await backgroundBlur;
  AppTheme.detailBlur.value = await detailBlur;
  AppTheme.detailFanartBackdrop.value = await detailFanartBackdrop;
  AppTheme.carouselBackdropFollow.value = await carouselBackdropFollow;
  AppTheme.carouselCardScale.value = await carouselCardScale;
  AppTheme.scrapeRail.value = await scrapeRail;
  await favorites;
  await playtime;
  await theme;
  // 按键音 / 媒体资源声音开关；同时把当前值同步给副屏引擎。
  await AudioPreferences.instance.load();

  runApp(const RetroEngineApp());

  // 双屏异显不在首帧前启动：拉起副屏要在主线程上创建第二个 Flutter 引擎，
  // 挡在首帧前面会让窗口迟迟画不出来，此时按手柄会被系统判成「应用无响应」。
  // 等主界面出帧、输入通路就绪后再按需展示（无副屏时自动降级）。
  unawaited(DualScreenService.instance.loadAfterFirstFrame());

  // 首帧之后再做不影响呈现的预热：解析平台表、补登上次被系统杀死的会话。
  unawaited(_warmUp());
}

Future<void> _warmUp() async {
  // ScreenScraper 平台表只在搜刮时用到，解析完不必阻塞启动。
  await ScreenscraperSystems.load();
  // 恢复未结算的游玩会话（会写统计并通知界面刷新，此时首帧已经渲染）。
  await PlaytimeService.instance.recoverInterruptedSession();
  // 账号设置自动同步：挂上本机变更监听，并补上一次没推成功的改动。
  ProfileSyncService.instance.startAutoSync();
  unawaited(_syncWithCloud());
}

/// 启动 / 回到前台时的两级同步：先补推本机未上传改动，再拉取云端比对差异。
///
/// 串行执行是必要的——两步共用同一个「同步中」互斥标记，并发会让后者直接退出。
Future<void> _syncWithCloud() async {
  await ProfileSyncService.instance.flush(reason: 'resume');
  await ProfileSyncService.instance.autoSyncIfNeeded(reason: 'resume_check');
}

class RetroEngineApp extends StatefulWidget {
  const RetroEngineApp({super.key});

  @override
  State<RetroEngineApp> createState() => _RetroEngineAppState();
}

class _RetroEngineAppState extends State<RetroEngineApp>
    with WidgetsBindingObserver {
  int _revision = 0;
  String? _libraryPath;
  bool _checkingPermission = true;

  /// 首次启动向导是否仍需展示；null 表示尚未读取完成。
  bool? _needsOnboarding;
  String? _permissionMessage;

  /// 后台搜刮完成后，顶部提示条在 1 秒后自动隐藏。
  Timer? _bannerTimer;
  bool _hideCompletedBanner = false;
  bool _wasScrapeRunning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    BackgroundScrapeService.instance.addListener(_onBackgroundChanged);
    BackgroundScrapeService.instance.loadInterval();
    // 副屏是独立引擎，外观不会自己跟着变：主题一改就把快照推过去。
    ThemeController.instance.addListener(_syncThemeToSecondary);
    _syncThemeToSecondary();
    _initialize();
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    BackgroundScrapeService.instance.removeListener(_onBackgroundChanged);
    ThemeController.instance.removeListener(_syncThemeToSecondary);
    super.dispose();
  }

  /// 把当前外观（明暗 / 主题色 / 字号 / 动效）同步给副屏。
  ///
  /// 双屏服务会把快照塞进每次内容推送里；副屏据此重算自己的调色板，
  /// 所以切换主题后副屏不需要重启就能跟上。
  void _syncThemeToSecondary() {
    final controller = ThemeController.instance;
    DualScreenService.instance.syncTheme(<String, Object?>{
      'dark': AppTheme.isDark,
      'accent': controller.accent.toARGB32(),
      'fontScale': controller.fontScale,
      'motion': controller.motionLevel.name,
    });
  }

  void _onBackgroundChanged() {
    if (!mounted) return;
    final running = BackgroundScrapeService.instance.status.running;
    if (running) {
      // 新一轮搜刮开始：取消隐藏计时并重新显示提示条。
      _bannerTimer?.cancel();
      _bannerTimer = null;
      _hideCompletedBanner = false;
    } else if (_wasScrapeRunning) {
      // 队列刚结束：完成提示只保留 1 秒。
      _bannerTimer?.cancel();
      _bannerTimer = Timer(const Duration(seconds: 1), () {
        if (!mounted) return;
        setState(() => _hideCompletedBanner = true);
      });
      // 搜刮会把封面 / 同人图 / 简介写回磁盘，全部结束后重扫一次，
      // 主界面与详情页立刻显示新资源，不用手动刷新。
      unawaited(_refreshLibraryAfterScrape());
    }
    _wasScrapeRunning = running;
    setState(() {});
  }

  /// 后台搜刮全部完成后重扫游戏库（后台进行，失败不影响现有列表）。
  bool _refreshingAfterScrape = false;

  Future<void> _refreshLibraryAfterScrape() async {
    // 队列结束事件可能连续触发，避免同时跑多次全量扫描。
    if (_refreshingAfterScrape) return;
    if (BackgroundScrapeService.instance.status.success <= 0) return;
    _refreshingAfterScrape = true;
    try {
      // 强制全量重扫：媒体文件与 toml 都变了，mtime 缓存不能沿用。
      await LibraryController.instance.load(silent: true, incremental: false);
    } finally {
      _refreshingAfterScrape = false;
    }
  }

  @override
  void didChangePlatformBrightness() {
    ThemeController.instance.updateSystemBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 自动同步的「仅前台」判定依赖这里；缺失时 isForeground 会恒为 true，
    // 后台启动的自动同步也会照常执行。
    SystemService.updateLifecycle(state);
    // 判定逻辑见 [hostForegroundForState]：resumed 与 inactive 都算前台，
    // 这样副屏获得焦点、主屏变为 inactive 时副屏视频不会被误判停播。
    final foreground = hostForegroundForState(state);
    _setHostForeground(foreground);
    switch (state) {
      case AppLifecycleState.resumed:
        // 从模拟器 / 系统设置页返回时，系统可能把状态栏和导航栏还原，重新全屏。
        unawaited(SystemService.enterFullScreen());
        // 从系统「所有文件访问权限」设置页返回时，系统权限状态可能有短暂延迟，
        // 稍等再重新检测，避免刚返回时仍读到未授权而提示失败。
        Future<void>.delayed(
          const Duration(milliseconds: 300),
          _recheckPermission,
        );
        // 回到前台：补推未同步的改动，并拉取云端差异（其它设备可能改过设置）。
        unawaited(_syncWithCloud());
      case AppLifecycleState.inactive:
        // 只是暂时失去焦点（典型：副屏 Activity 刚获得焦点、主屏仍可见），
        // 不算退到后台，绝不能收副屏——否则拉起副屏的瞬间就会把它关掉。
        unawaited(ProfileSyncService.instance.flush(reason: 'resume'));
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        // 退到后台 / 退出前把待同步改动推上去，避免改动只留在这台设备。
        unawaited(ProfileSyncService.instance.flush(reason: 'resume'));
        // 主屏真正退到后台（按 Home、切到其它 App、拉起模拟器等）：副屏 Activity
        // 在另一块屏上不会自动 pause，会一直停在最后一帧的静止画面。这里主动收起
        // 副屏，让那块屏回到安卓桌面 / 其它应用；主屏回到前台后由原生 onHostResume
        // 自动恢复。判定与 [hostForegroundForState] 对齐，仅非前台时才收。
        if (!foreground) {
          unawaited(DualScreenService.instance.suspendForBackground());
        }
    }
  }

  /// 主屏前台状态变化：本屏视频直接由 [VideoPreview] 观察这里；副屏在
  /// 另一块屏的 Activity 里，不会跟着收到 pause，必须通过原生转发。
  void _setHostForeground(bool foreground) {
    final preferences = AudioPreferences.instance;
    if (preferences.hostForeground.value == foreground) return;
    preferences.hostForeground.value = foreground;
    unawaited(DualScreenService.instance.setHostForeground(foreground));
  }

  Future<void> _recheckPermission() async {
    final path = await PreferencesService.libraryPath;

    // 尚未绑定游戏库时不提示权限，避免首次启动就显示警告；绑定目录时再引导。
    if (path == null || path.isEmpty) {
      if (mounted) setState(() => _permissionMessage = null);
      return;
    }

    final hasPermission = await LibraryService.hasStorageAccess();
    final access = await LibraryService.verifyDirectoryAccess(path);
    final granted = hasPermission && access.ok;

    String? message;
    if (!granted) {
      if (!hasPermission) {
        message = '无法访问游戏库目录，请开启“所有文件访问权限”（特殊应用权限中）。';
      } else if (!access.exists) {
        message = '游戏库目录不存在，请在「设置」中重新选择游戏库目录。';
      } else {
        message = '无法读取游戏库目录，请确认“所有文件访问权限”已开启。';
      }
    }

    if (!mounted) return;
    // 只更新提示条，不重建子页面：子页面会在 resumed 时自行刷新，
    // 避免打断用户正在进行的目录选择流程。
    setState(() => _permissionMessage = granted ? null : message);
  }

  Future<void> _initialize() async {
    final path = await PreferencesService.libraryPath;
    final onboarded = await PreferencesService.onboardingDone;
    if (mounted) {
      setState(() {
        _libraryPath = path;
        _needsOnboarding = !onboarded;
      });
    }

    await LibraryService.ensureStoragePermission();
    await _recheckPermission();
    if (mounted) setState(() => _checkingPermission = false);

    // 启动后按设置自动进行云存档同步，后台执行不阻塞首屏。
    unawaited(CloudSaveService.instance.autoSyncOnStart());
  }

  /// 向导完成：回到游戏库并立刻按新目录扫描。
  Future<void> _finishOnboarding() async {
    final path = await PreferencesService.libraryPath;
    if (!mounted) return;
    setState(() {
      _needsOnboarding = false;
      _libraryPath = path;
      _revision++;
    });
    _recheckPermission();
  }

  void _onLibraryChanged(String path) {
    setState(() {
      _libraryPath = path;
      _revision++;
    });
    // 目录刚变更，立即重检一次，保证未授权时能及时显示提示条。
    _recheckPermission();
  }

  void _bump() => setState(() => _revision++);

  /// 游戏库主体：目录变更时靠 key 重建，顶部提示条的插入不会影响它。
  Widget _libraryBody() {
    return LibraryScreen(
      key: ValueKey('library-$_revision'),
      libraryPath: _libraryPath,
      onReload: _bump,
      onLibraryChanged: _onLibraryChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeController = ThemeController.instance;
    // 主题变化时整体重建：静态调色板取值不经过 Theme 继承，需要主动刷新。
    return AnimatedBuilder(
      animation: themeController,
      builder: (context, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'RetroEngine',
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: themeController.themeMode,
        navigatorKey: appNavigatorKey,
        navigatorObservers: <NavigatorObserver>[appRouteObserver],
        builder: (context, child) {
          final media = MediaQuery.of(context);
          final appScale = themeController.fontScale;
          // 大字体适配：应用内倍率 × 系统字号，并设上限避免极端字号撑破布局。
          // 应用倍率为 1 时保持系统原始缩放曲线（Android 非线性字号不被拉平）。
          final textScaler = appScale == 1.0
              ? media.textScaler
              : TextScaler.linear(
                  (media.textScaler.scale(1) * appScale).clamp(0.85, 2.0),
                );
          // 减少动态效果时同步关闭框架自带动画（页面转场、扩散、滚动回弹等）。
          return MediaQuery(
            data: media.copyWith(
              textScaler: textScaler,
              disableAnimations:
                  media.disableAnimations || AppTheme.reduceMotion.value,
            ),
            // 手柄导航兜底：包住 Navigator，所有路由（详情、设置、工具页…）
            // 的按键都会冒泡到这里，B 键退出一级、A 键在无选中时定位焦点。
            child: GamepadNavigationHandler(
              navigatorKey: appNavigatorKey,
              // 键盘回声条：弹出输入法时在屏幕顶部镜像当前输入内容。
              child: KeyboardEchoHost(child: child ?? const SizedBox.shrink()),
            ),
          );
        },
        // 方向键不在这里绑定：`GamepadNavigationHandler`（上面的 builder 里）
        // 是方向键的唯一入口，键盘、手柄方向键、原生轴事件共用一套逻辑。
        // 之前这里用 `Shortcuts(child: Actions(...))`，动作挂在 Shortcuts 的
        // 子级上，而 `Shortcuts` 只会向上找 action —— 这层映射从来没生效过，
        // 反而会让人误以为方向键已经有专门的处理器。
        home: FocusTraversalGroup(
          child: Scaffold(
            extendBody: true,
            backgroundColor: AppTheme.background,
            body: AppTheme.mainBackdrop(
              child: ValueListenableBuilder<bool>(
                valueListenable: AppTheme.scrapeRail,
                builder: (context, railEnabled, _) =>
                    _buildHomeBody(context, railEnabled),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 右侧悬浮进度条的宽度，以及内容层为它让出的通道宽度。
  static const double _scrapeRailWidth = 46;
  static const double _scrapeRailGutter = _scrapeRailWidth + 10;

  /// 主界面外壳：内容层 + 右侧悬浮的后台任务进度竖条。
  ///
  /// 进度条不再占用顶部一整行，而是像常驻选项栏那样浮在布局之上；内容层
  /// 右侧留出一条通道，避免竖条压住最右一列的卡片。权限提示仍然贴顶部，
  /// 因为它是一整句文字，竖排列不下。
  Widget _buildHomeBody(BuildContext context, bool railEnabled) {
    if (_needsOnboarding == true) {
      return OnboardingScreen(onCompleted: _finishOnboarding);
    }
    if (_checkingPermission) {
      return const Center(child: GlassLoader(message: '正在检查权限…'));
    }

    final permission = _permissionMessage;
    final railVisible = railEnabled && _progressVisible;
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.only(
              right: railVisible ? _scrapeRailGutter : 0,
            ),
            child: Column(
              children: [
                if (permission != null)
                  SafeArea(
                    bottom: false,
                    child: _buildPermissionBanner(permission),
                  ),
                Expanded(
                  child: permission != null
                      // 提示条已经占掉状态栏位置，子页面不再重复让出顶部
                      // 安全区，避免多出一条空白。
                      ? MediaQuery.removePadding(
                          context: context,
                          removeTop: true,
                          child: _libraryBody(),
                        )
                      : _libraryBody(),
                ),
              ],
            ),
          ),
        ),
        if (railVisible)
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            child: Builder(builder: _buildScrapeRail),
          ),
      ],
    );
  }

  /// 无存储权限时的提示条：贴顶部整行显示，并提供「去授权」入口。
  Widget _buildPermissionBanner(String message) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.warning.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: AppTheme.warning, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: () async {
              await LibraryService.requestManageStorageSettings();
              _recheckPermission();
            },
            child: const Text('去授权'),
          ),
        ],
      ),
    );
  }

  /// 当前是否需要展示后台任务进度（运行中，或刚结束仍在 1 秒展示期内）。
  bool get _progressVisible {
    final status = BackgroundScrapeService.instance.status;
    return status.total > 0 && (status.running || !_hideCompletedBanner);
  }

  /// 右侧悬浮的后台任务进度竖条。
  ///
  /// 必须使用调用处的 [context] 打开任务中心，用 State 自身的 context
  /// 取不到 Navigator，点击后没有反应。
  Widget _buildScrapeRail(BuildContext context) {
    final service = BackgroundScrapeService.instance;
    if (!_progressVisible) return const SizedBox.shrink();
    return ScrapeProgressRail(
      status: service.status,
      onOpenTasks: () => TaskCenterScreen.open(context),
      onCancel: () {
        service.cancelAll();
        AppToast.show(context, '已取消排队中的任务');
      },
      onRetry: () {
        service.retryFailed();
        AppToast.show(context, '已重新排队失败任务');
      },
    );
  }
}
