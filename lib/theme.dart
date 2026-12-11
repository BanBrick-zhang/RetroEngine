import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'models/gamepad_binding.dart';
import 'services/gamepad_binding_service.dart';
import 'widgets/gamepad_navigation.dart';

/// 全局路由观察者：供 [GlassBackdrop] 判断自己所在页面是否仍可见。
final RouteObserver<Route<dynamic>> appRouteObserver =
    RouteObserver<Route<dynamic>>();

/// 统一的页面弹出动画：淡入 + 轻微上移，约 240ms。
class AppPageRoute<T> extends MaterialPageRoute<T> {
  AppPageRoute({required super.builder, RouteSettings? settings})
    : super(settings: settings ?? const RouteSettings());

  @override
  Duration get transitionDuration => AppTheme.reduceMotion.value
      ? Duration.zero
      : AppTheme.scaled(const Duration(milliseconds: 240));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 「减少动态效果」下不做淡入上移，直接呈现目标页。
    if (AppTheme.reduceMotion.value) return child;
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

/// 一套完整的界面配色。
///
/// 浅色 / 深色两套调色板共用同一组语义化字段；业务代码只通过
/// [AppTheme.background]、[AppTheme.textPrimary] 等静态取值，
/// 由 [AppTheme.apply] 在主题切换时决定返回哪一套。
class AppPalette {
  final bool isDark;
  final Color background;
  final Color backgroundLight;
  final Color surface;
  final Color accent;
  final Color onAccent;
  final Color textPrimary;
  final Color textSecondary;
  final Color subtleFill;
  final Color border;
  final Color success;
  final Color warning;
  final Color danger;

  /// 毛玻璃卡片的填充 / 描边 / 阴影。
  final Color glassFill;
  final Color glassBorder;
  final Color glassShadow;

  /// 背景光斑，以及渐变遮罩的三段颜色。
  final Color blobPrimary;
  final Color blobSecondary;
  final Color blobTertiary;
  final List<Color> backdropColors;

  const AppPalette({
    required this.isDark,
    required this.background,
    required this.backgroundLight,
    required this.surface,
    required this.accent,
    required this.onAccent,
    required this.textPrimary,
    required this.textSecondary,
    required this.subtleFill,
    required this.border,
    required this.success,
    required this.warning,
    required this.danger,
    required this.glassFill,
    required this.glassBorder,
    required this.glassShadow,
    required this.blobPrimary,
    required this.blobSecondary,
    required this.blobTertiary,
    required this.backdropColors,
  });

  /// 浅色：灰白毛玻璃。
  ///
  /// 次要文字由 #737B87 提到 #5C6472：正文在低亮度屏幕上的对比度
  /// 从约 4.2:1 提升到约 5.6:1。
  factory AppPalette.light(Color accent) => AppPalette(
    isDark: false,
    background: const Color(0xFFF3F5F7),
    backgroundLight: Colors.white,
    surface: Colors.white,
    accent: accent,
    onAccent: Colors.white,
    textPrimary: const Color(0xFF272B32),
    textSecondary: const Color(0xFF5C6472),
    subtleFill: const Color(0xFFEFF1F4),
    border: const Color(0xFFE0E4E9),
    success: const Color(0xFF3D8558),
    warning: const Color(0xFF8F6516),
    danger: const Color(0xFFB44747),
    glassFill: Colors.white.withValues(alpha: 0.78),
    glassBorder: Colors.white.withValues(alpha: 0.92),
    glassShadow: Colors.black.withValues(alpha: 0.055),
    // 光斑改为极淡的主题色晕染：原先左上方那颗纯白高光会顶在标题栏
    // 后面，浅色主题下把文字和图标都冲淡了，现在改成贴边的低对比色。
    blobPrimary: accent.withValues(alpha: 0.07),
    blobSecondary: const Color(0xFFDCE6F3).withValues(alpha: 0.38),
    blobTertiary: Colors.black.withValues(alpha: 0.018),
    backdropColors: const <Color>[
      Color(0xFFFAFBFC),
      Color(0xFFEFF1F5),
      Color(0xFFF8F9FB),
    ],
  );

  /// 深色：近黑底 + 半透明卡片。
  ///
  /// 主题色提亮一档以便在深色底上辨认；承载文字的实心按钮改用
  /// [onAccent]（深色文字），避免白字在提亮后的主题色上发灰。
  factory AppPalette.dark(Color accentSeed) {
    final accent = Color.lerp(accentSeed, Colors.white, 0.24)!;
    return AppPalette(
      isDark: true,
      background: const Color(0xFF0F1216),
      backgroundLight: const Color(0xFF161A20),
      surface: const Color(0xFF1A1F26),
      accent: accent,
      onAccent: const Color(0xFF0B0F14),
      textPrimary: const Color(0xFFECEEF2),
      textSecondary: const Color(0xFFAAB2BF),
      subtleFill: const Color(0xFF232931),
      border: const Color(0xFF353D48),
      success: const Color(0xFF74C293),
      warning: const Color(0xFFDCA55E),
      danger: const Color(0xFFE38282),
      glassFill: const Color(0xFF1E242B).withValues(alpha: 0.80),
      glassBorder: Colors.white.withValues(alpha: 0.10),
      glassShadow: Colors.black.withValues(alpha: 0.36),
      blobPrimary: accent.withValues(alpha: 0.10),
      blobSecondary: const Color(0xFF2A3E58).withValues(alpha: 0.55),
      blobTertiary: Colors.black.withValues(alpha: 0.20),
      backdropColors: const <Color>[
        Color(0xFF151A22),
        Color(0xFF0D1015),
        Color(0xFF171C24),
      ],
    );
  }
}

/// 统一的灰白色毛玻璃视觉风格。
///
/// 颜色都是「当前生效主题」的取值，调用方无需关心明暗；
/// 主题切换时 [AppTheme.apply] 重算调色板并 bump [revision]，
/// 自绘组件（如 [GlassBackdrop]）监听它即可即时刷新。
class AppTheme {
  static const Color defaultAccent = Color(0xFF5B6B85);

  static AppPalette _light = AppPalette.light(defaultAccent);
  static AppPalette _dark = AppPalette.dark(defaultAccent);
  static AppPalette _active = _light;

  /// 当前生效的调色板。
  static AppPalette get palette => _active;
  static bool get isDark => _active.isDark;

  /// 主题变化通知：自绘背景等无法通过继承主题刷新的组件监听它。
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static Color get background => _active.background;
  static Color get backgroundLight => _active.backgroundLight;
  static Color get surface => _active.surface;
  static Color get accent => _active.accent;
  static Color get onAccent => _active.onAccent;
  static Color get textPrimary => _active.textPrimary;
  static Color get textSecondary => _active.textSecondary;
  static Color get subtleFill => _active.subtleFill;
  static Color get border => _active.border;
  static Color get success => _active.success;
  static Color get warning => _active.warning;
  static Color get danger => _active.danger;

  /// 切换主题色与明暗：重算两套调色板并通知自绘组件。
  static void apply({bool dark = false, Color accent = defaultAccent}) {
    _light = AppPalette.light(accent);
    _dark = AppPalette.dark(accent);
    _active = dark ? _dark : _light;
    revision.value++;
  }

  static ThemeData get theme => _buildTheme(_light);
  static ThemeData get darkTheme => _buildTheme(_dark);

  /// 临时把 [_active] 指向要构建的调色板，复用下面的扁平写法。
  static ThemeData _buildTheme(AppPalette palette) {
    final previous = _active;
    _active = palette;
    try {
      return _buildThemeData(palette);
    } finally {
      _active = previous;
    }
  }

  static ThemeData _buildThemeData(AppPalette palette) => ThemeData(
    useMaterial3: true,
    brightness: palette.isDark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: background,
    // 手柄 / 键盘导航时，Material 按钮（图标按钮、文字按钮、开关等）默认的
    // 焦点叠加色几乎不可见；统一给一层强调色，按钮类控件也有了明确的选中提示。
    focusColor: palette.accent.withValues(alpha: 0.22),
    hoverColor: palette.accent.withValues(alpha: 0.12),
    colorScheme: palette.isDark
        ? ColorScheme.dark(
            primary: palette.accent,
            onPrimary: palette.onAccent,
            secondary: palette.accent,
            onSecondary: palette.onAccent,
            surface: palette.surface,
            onSurface: palette.textPrimary,
            error: palette.danger,
            onError: palette.isDark ? Colors.black : Colors.white,
          )
        : ColorScheme.light(
            primary: palette.accent,
            onPrimary: palette.onAccent,
            secondary: palette.accent,
            onSecondary: palette.onAccent,
            surface: palette.surface,
            onSurface: palette.textPrimary,
            error: palette.danger,
            onError: palette.isDark ? Colors.black : Colors.white,
          ),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: palette.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w600,
      ),
      iconTheme: IconThemeData(color: palette.textPrimary),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.isDark
          ? Colors.white.withValues(alpha: 0.06)
          : Colors.white.withValues(alpha: 0.78),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      hintStyle: TextStyle(color: palette.textSecondary, fontSize: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: palette.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: palette.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: palette.accent, width: 2.0),
      ),
      // 聚焦时把输入框底色再提亮一档，焦点框在毛玻璃上更醒目。
      focusColor: palette.accent.withValues(alpha: 0.10),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: palette.accent,
        foregroundColor: palette.onAccent,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      indicatorColor: palette.accent.withValues(alpha: 0.14),
      backgroundColor: Colors.transparent,
      elevation: 0,
    ),
    // 以下是全局的「手柄焦点」样式：Material 按钮系列默认只有一层很淡的
    // 叠加色，和自绘卡片 / 胶囊的强调色描边 + 光晕完全不同。统一在主题里给
    // 焦点加一圈 AppFocusRing 描边 + 一层 focus 底色，全 app 的按钮都对齐。
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: palette.accent).copyWith(
        side: AppFocusRing.side(),
        overlayColor: AppFocusRing.overlay(),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            backgroundColor: palette.accent,
            foregroundColor: palette.onAccent,
          ).copyWith(
            side: AppFocusRing.side(idle: palette.accent),
            overlayColor: AppFocusRing.overlay(),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(foregroundColor: palette.textPrimary)
          .copyWith(
            side: AppFocusRing.side(idle: palette.border),
            overlayColor: AppFocusRing.overlay(),
          ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: palette.textPrimary)
          .copyWith(
            side: AppFocusRing.side(),
            overlayColor: AppFocusRing.overlay(),
          ),
    ),
    // 开关的焦点提示原本只是拇指一圈几乎看不见的叠加色；给焦点态加同样的
    // 强调色叠加，和按钮 / 描边保持一致的强度。
    switchTheme: SwitchThemeData(
      overlayColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.focused)) {
          return palette.accent.withValues(alpha: 0.28);
        }
        return null;
      }),
    ),
    iconTheme: IconThemeData(color: palette.textPrimary),
    dividerTheme: DividerThemeData(color: palette.border),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: palette.surface,
      contentTextStyle: TextStyle(color: palette.textPrimary),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    // 还没迁移到 ConsolePanel 的 AlertDialog 统一套上掌机面板的外壳样式：
    // 大圆角、面板底色、与面板一致的标题/正文配色，避免新旧两套弹窗混排。
    dialogTheme: DialogThemeData(
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 24,
      shadowColor: Colors.black.withValues(alpha: 0.45),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: TextStyle(
        color: palette.textPrimary,
        fontSize: 17,
        fontWeight: FontWeight.w700,
      ),
      contentTextStyle: TextStyle(
        color: palette.textSecondary,
        fontSize: 13.5,
        height: 1.65,
      ),
    ),
  );

  /// 带缓慢浮动光斑的浅灰渐变背景，作为毛玻璃的衬底。
  static Widget backdrop({required Widget child}) =>
      GlassBackdrop(child: child);

  /// 主界面自定义背景图路径（设置页选择）。null / 空表示使用默认背景。
  ///
  /// 用 [ValueNotifier] 而不是每次读偏好，是为了设置页改完回到主界面时
  /// 无需重新进页面即可换图。
  static final ValueNotifier<String?> backgroundImage = ValueNotifier<String?>(
    null,
  );

  /// 自定义背景图的模糊度（0–100 百分比）。
  ///
  /// 0 表示原图不做任何模糊；默认 60（约等于原来的 sigma 18）。
  /// 用 [ValueNotifier] 让设置页拖动滑块时主界面即时预览。
  static final ValueNotifier<double> backgroundBlur = ValueNotifier<double>(60);

  /// 百分比换算成 `ImageFilter.blur` 的 sigma（0–30）。
  static double backgroundBlurSigma([double? percent]) =>
      ((percent ?? backgroundBlur.value).clamp(0.0, 100.0)) * 0.3;

  /// 轮播视图下跟随中间卡片切换的主要背景（该游戏的同人图绝对路径）。
  ///
  /// 由主界面在轮播停到某张卡片时写入，离开轮播 / 该游戏没有同人图时清空，
  /// 此时 [mainBackdrop] 自动回落到用户设置的背景图或默认背景。
  static final ValueNotifier<String?> carouselBackdrop = ValueNotifier<String?>(
    null,
  );

  /// 游戏详情页背景（同人图）的模糊度（0–100 百分比）。
  ///
  /// 0 表示完全不模糊；默认 60（约等于原来的 sigma 18）。
  static final ValueNotifier<double> detailBlur = ValueNotifier<double>(60);

  /// 详情页百分比换算成 sigma，与主界面背景同一套手感。
  static double detailBlurSigma([double? percent]) =>
      ((percent ?? detailBlur.value).clamp(0.0, 100.0)) * 0.3;

  /// 详情页是否用该游戏的同人图铺底（设置页开关，默认开启）。
  ///
  /// 关闭后详情页回落到默认背景，连模糊层也不再构建；
  /// 详情页监听这个 notifier，改完返回立即生效，不必重新进入。
  static final ValueNotifier<bool> detailFanartBackdrop = ValueNotifier<bool>(
    true,
  );

  /// 主界面右侧悬浮的后台任务进度竖条是否显示（默认显示）。
  ///
  /// 由设置页「外观与可读性 → 后台任务提示」写入，主界面直接监听：
  /// 关闭后立即收起，不必等下一次搜刮开始。
  static final ValueNotifier<bool> scrapeRail = ValueNotifier<bool>(true);

  /// 轮播视图下背景是否跟随中间卡片的同人图（设置页开关，默认开启）。
  ///
  /// 关闭后 [mainBackdrop] 忽略 [carouselBackdrop]，始终使用用户背景图或
  /// 默认背景；主界面无需重启即可生效。
  static final ValueNotifier<bool> carouselBackdropFollow = ValueNotifier<bool>(
    true,
  );

  /// 轮播视图卡片大小（占可用区域的百分比，60–100，默认 100）。
  ///
  /// 100 表示卡片按高度铺满；调小后卡片四周留白，不会再上下顶满整块
  /// 区域，手柄切换时的缩放手感也更轻。
  static final ValueNotifier<double> carouselCardScale = ValueNotifier<double>(
    100,
  );

  /// 主界面背景：轮播选中的同人图 > 自定义背景图 > 默认光斑背景。
  ///
  /// 背景层与内容层始终并排放在同一个 [Stack] 里：换背景时只替换底下那一层，
  /// 内容层（含轮播的 PageView 与滚动位置）不会被重建。早期版本直接返回
  /// `GlassBackdrop` 或图片背景，两者在树上类型不同，一换背景整个主界面就会被
  /// 卸载重挂，表现为「切到有同人图的卡片时闪一下且翻不动」。
  static Widget mainBackdrop({required Widget child}) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        backgroundImage,
        carouselBackdrop,
        carouselBackdropFollow,
      ]),
      builder: (context, _) {
        final follow = carouselBackdropFollow.value
            ? carouselBackdrop.value
            : null;
        final path =
            follow != null && follow.isNotEmpty && File(follow).existsSync()
            ? follow
            : backgroundImage.value;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (path == null || path.isEmpty)
              GlassBackdrop(child: const SizedBox.shrink())
            else
              _ImageBackdrop(path: path),
            Positioned.fill(child: RepaintBoundary(child: child)),
          ],
        );
      },
    );
  }

  /// 背景动画总开关（设置页「动态背景」）。
  ///
  /// `false` 时 [GlassBackdrop] 只绘制一帧静态渐变，不启动 Ticker；
  /// 关闭后无需重启页面，正在展示的背景会立即定格。
  static final ValueNotifier<bool> backgroundMotion = ValueNotifier<bool>(true);

  /// 「减少动态效果」总开关（设置页 / 系统无障碍设置）。
  ///
  /// 开启后：背景光斑静止、页面转场与加载动画取消、框架自带动画
  /// （`MediaQuery.disableAnimations`）一并关闭，适合晕动症或追求
  /// 稳定画面的用户。
  static final ValueNotifier<bool> reduceMotion = ValueNotifier<bool>(false);

  /// 动效强度对应的时长缩放：0 表示完全静止，1 表示标准时长。
  ///
  /// 由设置页的「动效强度」统一写入，页面里自定义的动画时长都应乘以它，
  /// 避免各处硬编码 Duration 导致「关闭动效」仍有残余动画。
  static final ValueNotifier<double> motionScale = ValueNotifier<double>(1.0);

  /// 按当前动效强度缩放时长。
  static Duration scaled(Duration base) {
    final scale = motionScale.value.clamp(0.0, 1.0);
    if (scale <= 0) return Duration.zero;
    return Duration(microseconds: (base.inMicroseconds * scale).round());
  }

  /// 内容区底部额外留白（底部按键提示条由 Scaffold 自动避开）。
  static const double bottomNavClearance = 14;

  static Widget _blob(double size, Color color) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
  );
}

/// 动态毛玻璃背景：光斑与渐变方向缓慢流动，为所有页面提供统一衬底。
class GlassBackdrop extends StatefulWidget {
  final Widget child;

  const GlassBackdrop({super.key, required this.child});

  @override
  State<GlassBackdrop> createState() => _GlassBackdropState();
}

class _GlassBackdropState extends State<GlassBackdrop>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  late final AnimationController _controller;

  /// 应用是否在前台：退到后台时停掉 Ticker，避免不可见时仍然 60fps 重绘。
  bool _foreground = true;

  /// 所在页面是否可见：被新页面覆盖（例如打开详情页）时暂停。
  bool _routeVisible = true;
  Route<dynamic>? _route;

  /// 系统级「移除动画」无障碍选项（Android 开发者选项 / iOS 辅助功能）。
  bool _systemReduceMotion = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
    AppTheme.backgroundMotion.addListener(_syncMotion);
    AppTheme.reduceMotion.addListener(_syncMotion);
    AppTheme.revision.addListener(_onPaletteChanged);
    _syncMotion();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final systemReduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (systemReduceMotion != _systemReduceMotion) {
      _systemReduceMotion = systemReduceMotion;
      _syncMotion();
    }
    final route = ModalRoute.of(context);
    if (identical(route, _route)) return;
    if (_route != null) appRouteObserver.unsubscribe(this);
    _route = route;
    if (route != null) {
      appRouteObserver.subscribe(this, route);
      // 页面入场时可能已被别的页面覆盖（例如连续 push），以实际状态为准。
      _routeVisible = route.isCurrent;
      _syncMotion();
    }
  }

  @override
  void didPush() => _setRouteVisible(_route?.isCurrent ?? true);

  @override
  void didPopNext() => _setRouteVisible(true);

  @override
  void didPushNext() => _setRouteVisible(false);

  @override
  void didPop() => _setRouteVisible(false);

  void _setRouteVisible(bool visible) {
    if (_routeVisible == visible) return;
    _routeVisible = visible;
    _syncMotion();
  }

  /// 主题切换后重绘渐变与光斑（自绘层不随 Theme 继承刷新）。
  void _onPaletteChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppTheme.backgroundMotion.removeListener(_syncMotion);
    AppTheme.reduceMotion.removeListener(_syncMotion);
    AppTheme.revision.removeListener(_onPaletteChanged);
    if (_route != null) appRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  /// 只有「开关打开 + 未开启减少动态效果 + 应用在前台 + 页面可见」时才跑动画。
  ///
  /// 静止时把进度归零：静态背景回到渐变与光斑的中性位置，
  /// 而不是停在某个随机角度；`value = 0` 本身会触发一次重绘。
  void _syncMotion() {
    final active =
        AppTheme.backgroundMotion.value &&
        !AppTheme.reduceMotion.value &&
        !_systemReduceMotion &&
        _foreground &&
        _routeVisible;
    if (active) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      if (_controller.isAnimating) _controller.stop();
      if (_controller.value != 0) _controller.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      // 关闭动画时控制器不再 tick，此处的 child 也不会被重复构建。
      child: widget.child,
      builder: (context, child) => Stack(
        children: <Widget>[
          Positioned.fill(child: _paintBackdrop(_controller.value)),
          // 页面内容单独成层：背景每帧重绘时，内容层的栅格缓存仍然有效。
          Positioned.fill(
            child: RepaintBoundary(child: child ?? const SizedBox.shrink()),
          ),
        ],
      ),
    );
  }

  /// 渐变 + 三颗光斑组成的动画层。
  ///
  /// 光斑只贴四角与底边，且横向漂移幅度控制在 10dp 以内：上一版左上角
  /// 那颗 320dp 的纯白圆正压在标题栏与平台标签后面，浅色主题下把内容
  /// 冲得发白。现在默认背景只做「衬底」，不再抢内容的可读性。
  ///
  /// 整层套一层 [RepaintBoundary]，让每帧只重绘这一层，不牵动页面内容。
  Widget _paintBackdrop(double t) {
    final angle = t * math.pi * 2;
    // 幅度更小的缓慢漂移：视觉上是「呼吸」，而不是明显移动。
    final dx = math.sin(angle) * 9;
    final dy = math.cos(angle * 0.8) * 7;
    final dx2 = math.cos(angle * 0.6) * 11;
    final dy2 = math.sin(angle * 0.7) * 8;
    // 缓慢伸缩 2%，让静止画面也不显得是贴图。
    final breathe = 1 + math.sin(angle) * 0.02;

    return RepaintBoundary(
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment(-1 + dx / 640, -1 + dy / 640),
                  end: Alignment(1 + dx2 / 640, 1 + dy2 / 640),
                  colors: AppTheme.palette.backdropColors,
                ),
              ),
            ),
          ),
          // 左下角：主题色晕染，藏在内容区下方，只从底部边缘透出一点。
          Positioned(
            left: -160 + dx,
            bottom: -190 + dy,
            child: AppTheme._blob(380 * breathe, AppTheme.palette.blobPrimary),
          ),
          // 右上角：冷色光斑，避开标题栏左侧的文字起点。
          Positioned(
            top: -150 + dy2,
            right: -140 + dx2,
            child: AppTheme._blob(
              300 * breathe,
              AppTheme.palette.blobSecondary,
            ),
          ),
          // 右下角：极淡的暗角，给画面一点纵深，几乎不参与内容遮挡。
          Positioned(
            right: -120 + dx2,
            bottom: -200 + dy,
            child: AppTheme._blob(420 * breathe, AppTheme.palette.blobTertiary),
          ),
        ],
      ),
    );
  }
}

/// 自定义图片背景：等比裁切铺满后虚化，再压暗一层，只做氛围不抢内容。
///
/// 图片路径失效（用户删图 / 备份恢复到别的设备）时静默回落到默认背景，
/// 不弹错误，避免主界面被一张旧路径卡住。
class _ImageBackdrop extends StatelessWidget {
  const _ImageBackdrop({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final file = File(path);
    if (!file.existsSync()) {
      return GlassBackdrop(child: const SizedBox.shrink());
    }

    // 图片最终会被虚化，按半屏分辨率解码即可，避免大图占用过多内存。
    final media = MediaQuery.maybeOf(context);
    final cacheWidth = media == null
        ? null
        : (media.size.width * media.devicePixelRatio * 0.6).round().clamp(
            320,
            2048,
          );

    return ValueListenableBuilder<double>(
      valueListenable: AppTheme.backgroundBlur,
      builder: (context, blurPercent, _) {
        final sigma = AppTheme.backgroundBlurSigma(blurPercent);
        final blurred = sigma > 0.01;
        final image = Image.file(
          file,
          fit: BoxFit.cover,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, __, ___) => ColoredBox(color: AppTheme.background),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            // 放大一点再裁切，虚化后的边缘不会露出底色；
            // 不模糊（0%）时保持原尺寸，避免原图被裁掉一圈。
            //
            // 轮播切换游戏时背景图会整体换一张，这里按路径淡入淡出，
            // 避免生硬跳变。
            AnimatedSwitcher(
              duration: AppTheme.scaled(const Duration(milliseconds: 320)),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              layoutBuilder: (current, previous) => Stack(
                fit: StackFit.expand,
                children: <Widget>[...previous, if (current != null) current],
              ),
              child: Transform.scale(
                key: ValueKey<String>(path),
                scale: blurred ? 1.1 : 1.0,
                child: RepaintBoundary(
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
              ),
            ),
            // 压暗：保证前景文字与毛玻璃卡片在任意图片上都可读。
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppTheme.background.withValues(alpha: 0.5),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 统一的「焦点高亮」样式。
///
/// 全应用的可聚焦项（卡片、胶囊、侧栏条目、设置项……）共用同一套描边宽度、
/// 过渡时长与光晕参数，避免每个页面的选中效果各自为政——用户在哪儿看到的
/// 「当前选中」都长一个样，手柄 / 键盘导航时才有一致的空间感。
class AppFocusRing {
  const AppFocusRing._();

  /// 描边宽度常驻不变，只切换颜色：改宽度会让内容整体位移。
  static const double borderWidth = 2.0;

  /// 高亮过渡时长。
  static const Duration duration = Duration(milliseconds: 170);

  /// 焦点描边：获得焦点时换成强调色，否则用底色描边（可传透明）。
  static BoxBorder border({required bool focused, Color? idleColor}) {
    return Border.all(
      color: focused ? AppTheme.accent : (idleColor ?? Colors.transparent),
      width: borderWidth,
    );
  }

  /// 焦点光晕：深色投影 + 一圈贴边的强调色硬环 + 一层柔和外发光。
  ///
  /// 手柄离屏幕往往有一段距离，只靠 1~2px 的描边在复杂背景上会「糊掉」，
  /// 因此额外加一圈 0 模糊的硬环，远看也是清晰的一圈亮边。
  ///
  /// [blur] 用于尺寸差异较大的元素（整张卡片用更大的扩散半径）。
  static List<BoxShadow> glow({double blur = 18}) {
    return <BoxShadow>[
      BoxShadow(
        color: Colors.black.withValues(alpha: AppTheme.isDark ? 0.5 : 0.24),
        blurRadius: blur,
        spreadRadius: 1,
        offset: const Offset(0, 8),
      ),
      BoxShadow(
        color: AppTheme.accent.withValues(alpha: 0.9),
        blurRadius: 0,
        spreadRadius: 2,
      ),
      BoxShadow(
        color: AppTheme.accent.withValues(alpha: 0.5),
        blurRadius: blur,
        spreadRadius: 4,
      ),
    ];
  }

  /// 焦点底色：获得焦点时铺一层强调色。
  ///
  /// 描边 + 光晕表达「当前项」，底色则让「整行 / 整块」的选中范围也显现出来
  /// （列表行、可展开卡片标题行、Material 按钮都用同一档透明度）。
  ///
  /// 透明度刻意压得很低：整行铺色一旦偏重，行内的设置文字与数值就会被染色
  /// 盖住（深色背景上尤其明显）。焦点是否落在这一行主要由描边、光晕和左侧
  /// 指示条表达，底色只做「淡淡的选中范围」提示。
  static Color fill() =>
      AppTheme.accent.withValues(alpha: AppTheme.isDark ? 0.09 : 0.07);

  /// 焦点行左侧的强调色指示条：整行高亮之外再给一个「光标位置」标记。
  ///
  /// [height] 传 null 时由外层的 top/bottom 约束撑满。
  static Widget indicator({double? height}) {
    return Container(
      width: 3.5,
      height: height,
      decoration: BoxDecoration(
        color: AppTheme.accent,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }

  /// Material 按钮的焦点描边：获得焦点换成强调色环，其余状态用 [idle]。
  ///
  /// 宽度与 [borderWidth] 一致，和自绘的卡片 / 胶囊是同一套视觉语言。
  static WidgetStateProperty<BorderSide?> side({
    Color idle = Colors.transparent,
  }) {
    return WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) {
        return BorderSide(color: AppTheme.accent, width: borderWidth);
      }
      return BorderSide(color: idle);
    });
  }

  /// Material 按钮的焦点叠加色：只在获得焦点时给一层 [fill]。
  static WidgetStateProperty<Color?> overlay() {
    return WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) {
        return AppTheme.accent.withValues(alpha: AppTheme.isDark ? 0.12 : 0.09);
      }
      return null;
    });
  }
}

/// 可点击的毛玻璃卡片。
///
/// 焦点态（手柄 / 键盘导航）会放大一点、描边换成强调色并外发光，
/// 让「当前选中的是哪一张」一眼可辨；按下时再轻微回缩给出触感反馈。
class GlassCard extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double blur;
  final VoidCallback? onTap;

  /// 长按回调（可选，供需要长按交互的卡片使用）。
  final VoidCallback? onLongPress;
  final Color? borderColor;

  /// 焦点变化回调：手柄 / 键盘导航时用于记录当前选中的卡片。
  final ValueChanged<bool>? onFocusChange;

  /// 后代获得焦点时是否点亮整张卡片。
  ///
  /// 卡片本身只是「容器」（例如详情页的信息面板），内部按钮各自带焦点环时，
  /// 再把整张卡点亮就会出现内外两圈焦点框；这类场景置 false，只保留按钮环。
  final bool highlightFocus;

  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 18,
    this.blur = 14,
    this.onTap,
    this.onLongPress,
    this.borderColor,
    this.onFocusChange,
    this.highlightFocus = true,
  });

  @override
  State<GlassCard> createState() => _GlassCardState();
}

class _GlassCardState extends State<GlassCard> {
  bool _focused = false;
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
    widget.onFocusChange?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.radius;
    // 卡片内部任何控件获得焦点都算这张卡被选中：设置页的折叠卡片只有标题行
    // 是可聚焦的 InkWell，只看卡片自身是否可点就永远显示不出焦点态。
    final focused = _focused;
    final content = AnimatedContainer(
      duration: AppFocusRing.duration,
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: AppTheme.palette.glassFill,
        borderRadius: BorderRadius.circular(radius),
        // 描边宽度全应用统一（AppFocusRing），只换颜色：宽度变化会让内容位移。
        border: Border.all(
          color:
              widget.borderColor ??
              (focused ? AppTheme.accent : AppTheme.palette.glassBorder),
          width: AppFocusRing.borderWidth,
        ),
        // 焦点态叠两层阴影：一层压在卡片下方的深色投影，让选中项像被托离
        // 背景；一层强调色光晕，远距离、复杂背景下也能一眼认出当前选中项。
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: AppTheme.palette.glassShadow,
            blurRadius: 16,
            offset: const Offset(0, 5),
          ),
          if (focused) ...AppFocusRing.glow(blur: 30),
        ],
      ),
      padding: widget.padding,
      child: widget.child,
    );
    // blur 为 0 时跳过 BackdropFilter：滚动容器内使用模糊层容易出现闪烁。
    final card = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: widget.blur > 0
          ? BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: widget.blur,
                sigmaY: widget.blur,
              ),
              child: content,
            )
          : content,
    );
    Widget surface = card;
    if (widget.onTap != null) {
      surface = Listener(
        onPointerDown: (_) => _setPressed(true),
        onPointerUp: (_) => _setPressed(false),
        onPointerCancel: (_) => _setPressed(false),
        child: AnimatedScale(
          scale: _pressed ? 0.985 : (focused ? 1.03 : 1),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.onTap,
              onLongPress: widget.onLongPress,
              borderRadius: BorderRadius.circular(radius),
              // 焦点底色由上面的描边 + 发光负责，这里不再叠一层色块。
              focusColor: Colors.transparent,
              child: card,
            ),
          ),
        ),
      );
    }
    if (!widget.highlightFocus) return surface;
    // 监听「后代是否获得焦点」：只做视觉反馈，自身不可聚焦、不参与遍历，
    // 避免给手柄导航平白多出一个空焦点。
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _setFocused,
      child: surface,
    );
  }
}

/// 为任意可聚焦子树加一层「焦点光晕」。
///
/// 子树里任意控件获得焦点时，外圈浮现深色投影 + 强调色光晕。用于本身不带
/// 卡片外观的菜单项（选项菜单、侧边栏按钮），让手柄 / 键盘导航时的当前位置
/// 在深色毛玻璃背景上依然一眼可辨。
class FocusGlow extends StatefulWidget {
  const FocusGlow({
    super.key,
    required this.child,
    this.radius = 14,
    this.enabled = true,
  });

  final Widget child;
  final double radius;

  /// 置 false 时只做透传（例如子项本身已有卡片级焦点效果）。
  final bool enabled;

  @override
  State<FocusGlow> createState() => _FocusGlowState();
}

class _FocusGlowState extends State<FocusGlow> {
  bool _focused = false;

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _setFocused,
      child: AnimatedContainer(
        duration: AppFocusRing.duration,
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          // 描边常驻但透明，避免状态切换时布局跳动。
          border: AppFocusRing.border(focused: _focused),
          boxShadow: !widget.enabled || !_focused ? null : AppFocusRing.glow(),
        ),
        child: widget.child,
      ),
    );
  }
}

/// 焦点跟随滚动：包在长列表 / 网格的每一项外层。
///
/// Flutter 的方向键遍历只移动焦点、不会滚动。列表一屏放不下时焦点很快就走到
/// 屏幕外，手柄用户看到的是「焦点不见了、界面没反应」。这里在后代获得焦点时
/// 把它滚进可视区：
/// - 完全可见时不动，避免逐项重定心带来的跳动；
/// - 被裁掉时才居中显示；
/// - 只在手柄 / 键盘导航（traditional 高亮模式）时生效，手指点击不触发，
///   否则触摸选中的卡片会莫名把列表拉过去。
class FocusScrollAnchor extends StatelessWidget {
  const FocusScrollAnchor({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (!focused) return;
        // 等这一帧布局完成，拿到的是最终位置。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          _reveal(context);
        });
      },
      child: child,
    );
  }

  static void _reveal(BuildContext context) {
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
      return;
    }
    // 跟随「真正获得焦点的控件」而不是整张卡片：卡片比视口高时按卡片对齐,
    // 焦点控件仍可能留在屏幕外；控件本来就可见时也不会有多余跳动。
    final primary = FocusManager.instance.primaryFocus;
    revealInViewport(primary?.context ?? context);
  }
}

/// 设置页 / 编辑面板通用的「先聚焦、确认后再编辑」输入框。
///
/// 掌机上方向键一路走过输入框就一路弹输入法，界面被键盘挡得只剩一条缝，
/// 还没法先看清框里的现值。这里把「聚焦」和「编辑」分开：
/// - 方向键 / 分组进入时只亮边框（只读态），不弹输入法；
/// - 按 A / Enter（或手指点击）进入编辑态，此时才弹出输入法；
/// - 编辑态按 B / Esc 收起键盘退出编辑，焦点仍留在本框；
/// - 焦点离开时自动退出编辑态。
/// [obscure] 的字段默认掩码显示，右侧眼睛按钮临时查看明文（明文不占焦点
/// 停靠点，方向键不会多停一次）。
class FocusEditField extends StatefulWidget {
  const FocusEditField({
    super.key,
    required this.controller,
    this.label,
    this.hint,
    this.icon,
    this.obscure = false,
    this.maxLines = 1,
    this.keyboardType,
    this.textStyle,
    this.decoration,
    this.trailing,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String? label;
  final String? hint;
  final IconData? icon;

  /// 密码 / API KEY 类字段：默认掩码显示，可临时切换明文。
  final bool obscure;
  final int maxLines;
  final TextInputType? keyboardType;
  final TextStyle? textStyle;

  /// 需要自定义外观（如顶栏胶囊搜索框）时传入的基础装饰；
  /// label / hint / icon / trailing 仍由组件自身参数接管。
  final InputDecoration? decoration;

  /// 行尾操作按钮（如翻译）。不参与焦点遍历：整框是一个停靠点，
  /// 按钮只留给手指点击。
  final Widget? trailing;

  /// 编辑态内容变化回调（搜索框即输即滤）。
  final ValueChanged<String>? onChanged;

  /// 编辑态按回车 / 键盘「完成」时回调（先于自动退出编辑态）。
  final ValueChanged<String>? onSubmitted;

  @override
  State<FocusEditField> createState() => _FocusEditFieldState();
}

class _FocusEditFieldState extends State<FocusEditField> {
  final FocusNode _node = FocusNode(debugLabel: 'focus-edit-field');
  bool _editing = false;
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(() {
      // 焦点一走就收起键盘、回到只读态，密码也重新掩码。
      if (!_node.hasFocus && (_editing || _revealed)) {
        setState(() {
          _editing = false;
          _revealed = false;
        });
      }
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bindings = GamepadBindingService.instance.bindings;
    final key = event.logicalKey;
    final isConfirm =
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    final isBack =
        key == bindings.keyOf(GamepadAction.back) ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack;
    if (!_editing && isConfirm) {
      setState(() => _editing = true);
      return KeyEventResult.handled;
    }
    // 只读态的方向键 / B 交回给遍历策略与页面处理；
    // 编辑态的 B / Esc 先收键盘，不让它直接把焦点弹回分组栏。
    if (_editing && isBack) {
      setState(() => _editing = false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final revealed = !widget.obscure || _revealed;
    // 外层 Focus 只做按键拦截（A/Enter 进编辑、B/Esc 收键盘），
    // 焦点节点归 TextField 自己：两个 FocusScope 共用同一节点会形成
    // 「子节点是父节点」的自环断言。
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: TextField(
        focusNode: _node,
        controller: widget.controller,
        readOnly: !_editing,
        showCursor: _editing,
        obscureText: widget.obscure && !revealed,
        maxLines: widget.obscure ? 1 : widget.maxLines,
        keyboardType: widget.obscure
            ? (widget.keyboardType ?? TextInputType.visiblePassword)
            : widget.keyboardType,
        textInputAction: TextInputAction.done,
        cursorColor: AppTheme.accent,
        style:
            widget.textStyle ??
            TextStyle(color: AppTheme.textPrimary, fontSize: 14),
        onTap: _editing ? null : () => setState(() => _editing = true),
        onChanged: widget.onChanged,
        onSubmitted: (value) {
          widget.onSubmitted?.call(value);
          if (_editing) setState(() => _editing = false);
        },
        decoration: (widget.decoration ?? const InputDecoration()).copyWith(
          labelText: widget.label,
          hintText: widget.hint,
          isDense: true,
          prefixIcon: widget.icon == null
              ? widget.decoration?.prefixIcon
              : Icon(widget.icon, size: 18, color: AppTheme.textSecondary),
          suffixIcon: widget.obscure
              ? ExcludeFocus(
                  child: IconButton(
                    tooltip: revealed ? '隐藏' : '显示明文',
                    icon: Icon(
                      revealed
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                      color: AppTheme.textSecondary,
                    ),
                    onPressed: () => setState(() => _revealed = !_revealed),
                  ),
                )
              : widget.trailing == null
              ? null
              : ExcludeFocus(child: widget.trailing!),
        ),
      ),
    );
  }
}

/// 可聚焦的「整行」控件：设置项开关、左右切换的选项行共用。
///
/// 手柄操作下这一整行是一个焦点单位：
/// - A（Enter / 手柄 A）触发 [onTap]；
/// - ← / → 触发 [onLeft] / [onRight]（用于开关、档位这类就地调整）。
///
/// 这样设置页不必再把焦点挪到右侧那个小小的 Switch 或下拉框上，方向键也不会
/// 出现「同一条设置里有两个停靠点」的情况。焦点视觉和卡片 / 胶囊同一套：
/// 强调色描边 + 光晕 + 一层很淡的强调色底。
class AppFocusRow extends StatefulWidget {
  const AppFocusRow({
    super.key,
    required this.child,
    this.onTap,
    this.onLeft,
    this.onRight,
    this.radius = 10,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    this.focusNode,
    this.autofocus = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final double radius;
  final EdgeInsetsGeometry padding;

  /// 外部焦点节点：页面需要把焦点精确送回某一行时使用。
  final FocusNode? focusNode;

  /// 页面首次构建时是否自动聚焦本行。
  final bool autofocus;

  @override
  State<AppFocusRow> createState() => _AppFocusRowState();
}

class _AppFocusRowState extends State<AppFocusRow> {
  bool _focused = false;

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
  }

  @override
  Widget build(BuildContext context) {
    Widget row = AnimatedContainer(
      duration: AppFocusRing.duration,
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: _focused ? AppFocusRing.fill() : Colors.transparent,
        borderRadius: BorderRadius.circular(widget.radius),
        border: AppFocusRing.border(focused: _focused),
        boxShadow: _focused ? AppFocusRing.glow(blur: 14) : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(widget.radius),
          // 底色 / 描边由外层统一画，InkWell 只负责点击的水波纹。
          focusColor: Colors.transparent,
          hoverColor: Colors.transparent,
          child: Stack(
            children: <Widget>[
              Padding(padding: widget.padding, child: widget.child),
              // 左侧强调色指示条：整行高亮之外再给光标一个固定锚点，
              // 密集的设置列表里也能立刻看出「现在停在哪一行」。
              if (_focused)
                Positioned(
                  left: 3,
                  top: 6,
                  bottom: 6,
                  child: AppFocusRing.indicator(),
                ),
            ],
          ),
        ),
      ),
    );
    // 注意必须包在 InkWell 外层：焦点节点属于 InkWell，按键事件只会沿着
    // 「焦点节点 → 祖先」冒泡，包在里面的快捷键根本收不到。
    if (widget.onLeft != null || widget.onRight != null) {
      row = CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          if (widget.onLeft != null)
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                widget.onLeft!(),
          if (widget.onRight != null)
            const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                widget.onRight!(),
        },
        child: row,
      );
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _setFocused,
      child: row,
    );
  }
}

/// 小号标签胶囊。
class GlassChip extends StatefulWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;

  /// 选中时是否追加对勾。主界面平台标签不显示，只靠强调色区分。
  final bool showCheck;

  /// 外部提供的焦点节点：设置页的分组条需要在按 B 时把焦点精确送回
  /// 某个分组，靠方向键找不可靠。
  final FocusNode? focusNode;

  /// 是否参与手柄焦点遍历。主界面的平台标签由 L/R 键切换，
  /// 不进入方向键遍历，避免焦点从卡片区往上跑到标签条。
  final bool canRequestFocus;

  const GlassChip({
    super.key,
    required this.label,
    this.selected = false,
    this.onTap,
    this.icon,
    this.showCheck = true,
    this.focusNode,
    this.canRequestFocus = true,
  });

  @override
  State<GlassChip> createState() => _GlassChipState();
}

class _GlassChipState extends State<GlassChip> {
  bool _focused = false;

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    // 手柄选中时同样给出深阴影 + 强调色光晕：胶囊本身没有背景块，
    // 只靠描边换色在密集的标签行里几乎看不出来。
    final focused = _focused;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        focusNode: widget.focusNode,
        canRequestFocus: widget.canRequestFocus,
        onTap: widget.onTap,
        onFocusChange: widget.canRequestFocus ? _setFocused : null,
        borderRadius: BorderRadius.circular(30),
        focusColor: Colors.transparent,
        child: AnimatedContainer(
          duration: AppFocusRing.duration,
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(30),
            color: selected ? AppTheme.accent : AppTheme.palette.glassFill,
            border: AppFocusRing.border(
              focused: focused,
              idleColor: selected ? AppTheme.accent : AppTheme.border,
            ),
            boxShadow: <BoxShadow>[
              if (focused)
                ...AppFocusRing.glow()
              else if (selected)
                BoxShadow(
                  color: AppTheme.accent.withValues(alpha: 0.3),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                )
              else
                BoxShadow(
                  color: AppTheme.palette.glassShadow,
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(
                  widget.icon,
                  size: 16,
                  color: selected ? AppTheme.onAccent : AppTheme.textSecondary,
                ),
                const SizedBox(width: 6),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppTheme.onAccent : AppTheme.textSecondary,
                ),
              ),
              // 选中态除底色外再给出对勾，避免只靠颜色区分
              // （色觉障碍 / 低对比环境同样可辨）。
              if (selected && widget.showCheck) ...[
                const SizedBox(width: 4),
                Icon(Icons.check_rounded, size: 15, color: AppTheme.onAccent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 带淡入缩放效果的加载指示器。
class GlassLoader extends StatefulWidget {
  final String? message;
  final double size;

  const GlassLoader({super.key, this.message, this.size = 22});

  @override
  State<GlassLoader> createState() => _GlassLoaderState();
}

class _GlassLoaderState extends State<GlassLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    // 减少动态效果时直接呈现最终状态，不做淡入缩放。
    if (AppTheme.reduceMotion.value) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.9, end: 1).animate(
          CurvedAnimation(parent: _controller, curve: Curves.easeOutBack),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: widget.size,
              height: widget.size,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: AppTheme.accent,
              ),
            ),
            if (widget.message != null) ...[
              const SizedBox(height: 12),
              Text(
                widget.message!,
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 统一的分段标题。
class SectionTitle extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final IconData? icon;

  const SectionTitle(this.title, {super.key, this.trailing, this.icon});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 17, color: AppTheme.accent),
          const SizedBox(width: 8),
        ],
        Text(
          title,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Spacer(),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// 可折叠的毛玻璃设置卡片，标题栏始终可见，内容区带展开动画。
class GlassExpansionCard extends StatefulWidget {
  final String title;

  /// 标题下方的小字说明（如「12 个候选 · 已选 3」）。
  final String? subtitle;
  final IconData? icon;
  final bool initiallyExpanded;
  final List<Widget> children;
  final EdgeInsetsGeometry contentPadding;

  /// 折叠时右侧显示的当前值（如「深色」「标准」），让整行选项不展开也能读数。
  final String? summary;

  /// 页面首次构建时是否自动聚焦本卡片标题行
  /// （主界面固定第一项，让手柄一进来就有落点）。
  final bool autofocus;

  const GlassExpansionCard({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.icon,
    this.initiallyExpanded = false,
    this.summary,
    this.autofocus = false,
    this.contentPadding = const EdgeInsets.fromLTRB(16, 0, 16, 14),
  });

  @override
  State<GlassExpansionCard> createState() => _GlassExpansionCardState();
}

class _GlassExpansionCardState extends State<GlassExpansionCard> {
  late bool _expanded;

  /// 标题行是否持有焦点：决定标题色与整行底色的高亮。
  bool _focused = false;

  /// 标题行的焦点节点。
  ///
  /// 显式持有是为了展开后能按几何位置直接把焦点送进内容区（见 [_onTitleTap]），
  /// 不用靠「下一个焦点是谁」这类不确定的推断。
  final FocusNode _titleNode = FocusNode(debugLabel: 'expansion-title');

  /// 整张卡片的焦点节点：自己不入遍历，只用来判断「焦点是否还在本卡内」，
  /// 以及在内容区按 B 时拦截折叠（见 [_onCardKey]）。
  final FocusNode _cardNode = FocusNode(
    debugLabel: 'expansion-card',
    skipTraversal: true,
    canRequestFocus: false,
  );

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  void dispose() {
    _titleNode.dispose();
    _cardNode.dispose();
    super.dispose();
  }

  /// 按下标题行：折叠 ↔ 展开。
  ///
  /// 手柄 / 键盘展开后，帧尾把焦点交给内容区的第一个控件：用户按完 A 就能
  /// 直接继续在子项里上下选择，不必再猜「焦点还在标题上、要按几次 ↓」。
  /// 手指点击不抢焦点，免得触摸时页面莫名滚动。
  void _onTitleTap() {
    final expand = !_expanded;
    setState(() => _expanded = expand);
    if (!expand) return;
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      _focusFirstContent();
    });
  }

  /// 把焦点送进展开内容里最靠上的那个控件。
  ///
  /// 不用 `focusInDirection(down)`：内容区里可能先出现说明文字、开关行之类的
  /// 非可聚焦内容，几何上「最近的下方项」未必是用户想调的第一项；这里按
  /// 「标题行下方、最靠上最靠左」取遍历候选，结果稳定。
  void _focusFirstContent() {
    final title = _titleNode.rect;
    FocusNode? best;
    var bestTop = double.infinity;
    var bestLeft = double.infinity;
    for (final node in _contentNodes()) {
      final rect = node.rect;
      // 只要标题行下方的控件：卡内其余行都在下方，取最靠上最靠左的那个。
      if (rect.top < title.bottom - 1) continue;
      if (rect.top > bestTop + 0.5) continue;
      if ((rect.top - bestTop).abs() <= 0.5 && rect.left >= bestLeft) continue;
      best = node;
      bestTop = rect.top;
      bestLeft = rect.left;
    }
    best?.requestFocus();
  }

  /// 本卡内容区里当前可聚焦的控件（不含标题行、不含作用域本身）。
  List<FocusNode> _contentNodes() {
    final nodes = <FocusNode>[];
    for (final node in _cardNode.descendants) {
      if (node is FocusScopeNode) continue;
      if (node == _titleNode) continue;
      if (!node.canRequestFocus || node.context == null) continue;
      if (node.rect.isEmpty) continue;
      nodes.add(node);
    }
    return nodes;
  }

  /// 焦点在本卡内容区时按 B：折叠子项并回到标题行。
  ///
  /// 需求是「A 展开、在子项里上下选择，B 收起这一组」。这里必须比页面级
  /// 返回更早拿到事件：焦点在内容区时 B 只折叠分组，不退出页面；焦点在
  /// 标题行上（分组已经收起）时不消费，交给页面正常返回。
  KeyEventResult _onCardKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_expanded || !_cardNode.hasFocus) return KeyEventResult.ignored;
    if (_titleNode.hasFocus) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 方向键一律不在卡片层拦截：由作用域按整页阅读顺序逐项移动。
    // 卡片自己锁方向键会导致跨列的分组被整列跳过（如编辑弹窗右栏的
    // 「其它媒体资源」永远选不到），也就会把焦点困在本组内出不去。
    final back = GamepadBindingService.instance.bindings.keyOf(
      GamepadAction.back,
    );
    if (key != back &&
        key != LogicalKeyboardKey.escape &&
        key != LogicalKeyboardKey.goBack &&
        key != LogicalKeyboardKey.browserBack) {
      return KeyEventResult.ignored;
    }
    setState(() => _expanded = false);
    _titleNode.requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _cardNode,
      // 自身不可聚焦、也不参与遍历：只在按键冒泡路径上拦 B。
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onCardKey,
      child: GlassCard(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            InkWell(
              focusNode: _titleNode,
              autofocus: widget.autofocus,
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(18),
                bottom: _expanded ? Radius.zero : const Radius.circular(18),
              ),
              onTap: _onTitleTap,
              onFocusChange: (focused) {
                setState(() => _focused = focused);
              },
              // 焦点底色交给 InkWell 之外的这层统一上色，和 AppFocusRow 一致。
              focusColor: Colors.transparent,
              child: AnimatedContainer(
                duration: AppFocusRing.duration,
                curve: Curves.easeOutCubic,
                // 焦点态整行铺一层强调色：卡片描边 + 光晕之外，
                // 长列表里也能看出「光标停在这一行」而不是整张卡。
                color: _focused ? AppFocusRing.fill() : Colors.transparent,
                // 统一的标题行高度：所有设置项折叠后都是同样高的一整行。
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Stack(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        if (widget.icon != null) ...<Widget>[
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: AppTheme.accent.withValues(
                                alpha: _focused ? 0.28 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Icon(
                              widget.icon,
                              size: 16,
                              color: AppTheme.accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _focused
                                      ? AppTheme.accent
                                      : AppTheme.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (widget.subtitle != null &&
                                  widget.subtitle!.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  widget.subtitle!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (widget.summary != null &&
                            widget.summary!.isNotEmpty) ...[
                          const SizedBox(width: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 136),
                            child: Text(
                              widget.summary!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                color: _focused
                                    ? AppTheme.textPrimary
                                    : AppTheme.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Icon(
                          _expanded ? Icons.expand_less : Icons.expand_more,
                          size: 20,
                          color: _focused
                              ? AppTheme.accent
                              : AppTheme.textSecondary,
                        ),
                      ],
                    ),
                    // 左侧指示条：与 AppFocusRow 保持同一套「光标锚点」语言。
                    if (_focused)
                      Positioned(
                        left: 0,
                        top: 4,
                        bottom: 4,
                        child: AppFocusRing.indicator(),
                      ),
                  ],
                ),
              ),
            ),
            // AnimatedCrossFade 会把隐藏的一侧继续保留在树里，
            // 折叠时必须让整棵内容子树退出焦点遍历，否则方向键还会钻进去。
            Focus(
              canRequestFocus: false,
              skipTraversal: true,
              descendantsAreFocusable: _expanded,
              child: AnimatedCrossFade(
                duration: const Duration(milliseconds: 220),
                sizeCurve: Curves.easeOutCubic,
                crossFadeState: _expanded
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                firstChild: const SizedBox(width: double.infinity, height: 0),
                secondChild: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // 标题行与展开内容之间加一条分隔线：结构层次更清楚，
                    // 手柄停在标题行上时也能一眼看出「下面是这一项的内容」。
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: AppTheme.border.withValues(alpha: 0.6),
                    ),
                    const SizedBox(height: 10),
                    Padding(
                      padding: widget.contentPadding,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: widget.children,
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
}
