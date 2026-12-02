import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import 'data/screenscraper_systems.dart';
import 'screens/library_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/task_center_screen.dart';
import 'services/background_scrape_service.dart';
import 'services/cloud_save_service.dart';
import 'services/favorites_service.dart';
import 'services/library_service.dart';
import 'services/playtime_service.dart';
import 'services/preferences_service.dart';
import 'theme.dart';
import 'theme_controller.dart';
import 'widgets/app_toast.dart';

class _MoveFocusIntent extends Intent {
  const _MoveFocusIntent(this.direction);
  final TraversalDirection direction;
}

class _MoveFocusAction extends Action<_MoveFocusIntent> {
  @override
  Object? invoke(_MoveFocusIntent intent) {
    FocusManager.instance.primaryFocus?.focusInDirection(intent.direction);
    return null;
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 大库滚动时图片解码缓存很容易被挤爆并反复重解码，这里的尺寸按
  // 「一屏几十张小图 + 少量大图」估算；真正的内存大头由 DecodedFileImage
  // 按显示尺寸解码 + 磁盘缩略图缓存控制。
  PaintingBinding.instance.imageCache
    ..maximumSize = 480
    ..maximumSizeBytes = 160 << 20;
  // 预加载 ScreenScraper 平台 systemeid 表（assets 生成文件）。
  await ScreenscraperSystems.load();
  // 恢复上次被系统杀死而未结算的游玩会话，并预加载统计缓存。
  await PlaytimeService.instance.recoverInterruptedSession();
  await PlaytimeService.instance.load();
  // 预加载收藏列表，供首页「收藏」分类与详情页爱心按钮使用。
  await FavoritesService.instance.load();
  // 背景动画开关需要在首帧前生效，避免启动时先跑一段再定格。
  AppTheme.backgroundMotion.value = await PreferencesService.backgroundMotion;
  // 「减少动态效果」同样在首帧前生效：开启时启动阶段就不做转场与光斑动画。
  AppTheme.reduceMotion.value = await PreferencesService.reduceMotion;
  // 主界面自定义背景图：首帧前就绪，避免先闪一下默认背景。
  AppTheme.backgroundImage.value = await PreferencesService.backgroundImage;
  // 明暗模式 / 主题色同样要在首帧前应用，避免启动时闪一帧浅色。
  await ThemeController.instance.load(
    systemBrightness:
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
  );
  runApp(const RetroEngineApp());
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
    _initialize();
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    BackgroundScrapeService.instance.removeListener(_onBackgroundChanged);
    super.dispose();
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
    }
    _wasScrapeRunning = running;
    setState(() {});
  }

  @override
  void didChangePlatformBrightness() {
    ThemeController.instance.updateSystemBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 从系统「所有文件访问权限」设置页返回时，系统权限状态可能有短暂延迟，
      // 稍等再重新检测，避免刚返回时仍读到未授权而提示失败。
      Future<void>.delayed(
        const Duration(milliseconds: 300),
        _recheckPermission,
      );
    }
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
            child: child ?? const SizedBox.shrink(),
          );
        },
        home: Shortcuts(
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.arrowUp): _MoveFocusIntent(
              TraversalDirection.up,
            ),
            SingleActivator(LogicalKeyboardKey.arrowDown): _MoveFocusIntent(
              TraversalDirection.down,
            ),
            SingleActivator(LogicalKeyboardKey.arrowLeft): _MoveFocusIntent(
              TraversalDirection.left,
            ),
            SingleActivator(LogicalKeyboardKey.arrowRight): _MoveFocusIntent(
              TraversalDirection.right,
            ),
          },
          child: Actions(
            actions: <Type, Action<Intent>>{
              _MoveFocusIntent: _MoveFocusAction(),
            },
            child: FocusTraversalGroup(
              child: Scaffold(
                extendBody: true,
                backgroundColor: AppTheme.background,
                body: AppTheme.mainBackdrop(
                  child: _needsOnboarding == true
                      ? OnboardingScreen(onCompleted: _finishOnboarding)
                      : _checkingPermission
                          ? const Center(
                              child: GlassLoader(message: '正在检查权限…'),
                            )
                          : Column(
                          children: [
                            if (_permissionMessage != null)
                              Container(
                                margin: const EdgeInsets.fromLTRB(
                                  16,
                                  44,
                                  16,
                                  0,
                                ),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: AppTheme.warning.withValues(
                                    alpha: 0.12,
                                  ),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: AppTheme.warning.withValues(
                                      alpha: 0.4,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.warning_amber_rounded,
                                      color: AppTheme.warning,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        _permissionMessage!,
                                        style: TextStyle(
                                          color: AppTheme.textPrimary,
                                          fontSize: 12,
                                        ),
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
                              ),
                            Builder(builder: _buildBackgroundProgress),
                            Expanded(
                              child: LibraryScreen(
                                key: ValueKey('library-$_revision'),
                                libraryPath: _libraryPath,
                                onReload: _bump,
                                onLibraryChanged: _onLibraryChanged,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 后台搜刮进度条：压成一行 30px 的细条，避免在主界面顶部占掉整块空间。
  ///
  /// 必须使用调用处（MaterialApp 内部）的 [context] 打开任务中心，
  /// 用 State 自身的 context 会取不到 Navigator，点击后没有反应。
  Widget _buildBackgroundProgress(BuildContext context) {
    final service = BackgroundScrapeService.instance;
    final status = service.status;
    if (status.total == 0) return const SizedBox.shrink();
    if (!status.running && _hideCompletedBanner) return const SizedBox.shrink();

    final running = status.running;
    final hasFailure = status.failed > 0;
    final tint = running
        ? AppTheme.accent
        : (hasFailure ? AppTheme.warning : AppTheme.success);
    final percent = (status.progress * 100).round();
    final label = running
        ? '后台搜刮 $percent% · ${status.currentName}'
        : '后台搜刮完成：成功 ${status.success} · 失败 ${status.failed}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Material(
        color: AppTheme.palette.glassFill,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: AppTheme.border.withValues(alpha: 0.6)),
        ),
        child: InkWell(
          onTap: () => TaskCenterScreen.open(context),
          child: SizedBox(
            height: 30,
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 10, right: 2),
                  child: Row(
                    children: [
                      Icon(
                        running
                            ? Icons.downloading
                            : Icons.check_circle_outline,
                        size: 13,
                        color: tint,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      // 运行中直接给出「取消」，失败时给出「重试」，
                      // 不必先点进任务中心。
                      if (running)
                        _bannerAction(
                          icon: Icons.stop_circle_outlined,
                          tooltip: '取消后台搜刮',
                          color: AppTheme.danger,
                          onTap: () {
                            service.cancelAll();
                            AppToast.show(context, '已取消排队中的任务');
                          },
                        )
                      else if (hasFailure)
                        _bannerAction(
                          icon: Icons.refresh_rounded,
                          tooltip: '重试失败任务',
                          color: AppTheme.textPrimary,
                          onTap: () {
                            service.retryFailed();
                            AppToast.show(context, '已重新排队失败任务');
                          },
                        ),
                      _bannerAction(
                        icon: Icons.chevron_right,
                        tooltip: '打开任务中心',
                        color: AppTheme.textSecondary,
                        onTap: () => TaskCenterScreen.open(context),
                      ),
                    ],
                  ),
                ),
                if (running)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: status.progress > 0 ? status.progress : null,
                      minHeight: 2,
                      backgroundColor: Colors.transparent,
                      valueColor: AlwaysStoppedAnimation<Color>(tint),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 细条内的小图标入口：不占 48px 触摸区，避免把进度条撑高。
  Widget _bannerAction({
    required IconData icon,
    required String tooltip,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 14,
        containedInkWell: false,
        child: SizedBox(
          width: 24,
          height: 24,
          child: Icon(icon, size: 15, color: color),
        ),
      ),
    );
  }
}
