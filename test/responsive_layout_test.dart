import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/app_mode.dart';
import 'package:retroengine/screens/app_shell.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 竖屏 360×640 与大字号下不得出现溢出：Reno 系列等窄屏手机的最差情况。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await SharedPreferences.getInstance();
    await ThemeController.instance.load();
    await GamepadBindingService.instance.load();
    await AppModeController.instance.load();
    root = Directory.systemTemp.createTempSync('retroengine_layout_test_');
    final dir = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'Mario.gba')).writeAsStringSync('rom');
    File(p.join(dir.path, 'Zelda.gba')).writeAsStringSync('rom');
    LibraryController.instance.clear();
    AppModeController.instance.setMode(AppMode.showcase);
  });

  tearDown(() {
    LibraryController.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Widget wrap(Widget child, {double textScale = 1.0}) {
    return MaterialApp(
      theme: AppTheme.theme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.dark,
      builder: (context, widget) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: widget!,
      ),
      home: child,
    );
  }

  /// 背景动效是常驻动画，`pumpAndSettle` 永远等不到静止，
  /// 这里用固定帧数推进到布局完成即可。
  Future<void> warmUp(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> useNarrowScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('设置页在 360×640 + 1.6 倍字号下不溢出', (tester) async {
    await useNarrowScreen(tester);
    await tester.pumpWidget(
      wrap(SettingsScreen(onLibraryChanged: (_) {}), textScale: 1.6),
    );
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    // 竖屏用横向分组条，分组全部可滚动可达。
    expect(find.text('游戏库'), findsWidgets);
    expect(find.text('外观与动效'), findsWidgets);
    expect(find.text('搜刮与翻译'), findsWidgets);
  });

  testWidgets('设置页切换分组后展示对应卡片且不溢出', (tester) async {
    await useNarrowScreen(tester);
    await tester.pumpWidget(
      wrap(SettingsScreen(onLibraryChanged: (_) {}), textScale: 1.6),
    );
    await warmUp(tester);

    await tester.ensureVisible(find.text('搜刮与翻译'));
    await tester.pump();
    await tester.tap(find.text('搜刮与翻译'));
    await warmUp(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('搜刮选项'), findsWidgets);

    await tester.ensureVisible(find.text('外观与动效').last);
    await tester.pump();
    await tester.tap(find.text('外观与动效').last);
    await warmUp(tester);
    expect(tester.takeException(), isNull);
    // 手柄按键映射功能已删除，任何分组都不应再出现。
    expect(find.text('手柄按键映射'), findsNothing);
    expect(find.text('配置备份'), findsNothing);
  });

  // 游戏库分组里的卡片都展开时一屏放不下，默认应为折叠状态。
  testWidgets('游戏库分组下的卡片内容常驻展示', (tester) async {
    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('游戏库'), findsWidgets);
    expect(find.text('存储分析'), findsOneWidget);
    // 卡片式：没有折叠 / 展开箭头，内容直接摆出来。
    expect(find.byIcon(Icons.expand_more), findsNothing);
    expect(find.byIcon(Icons.expand_less), findsNothing);
    expect(find.text('选择目录'), findsOneWidget);
    expect(find.text('重新扫描'), findsOneWidget);
  });

  testWidgets('设置页在宽屏（800）显示左侧分组栏', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    // 宽屏的导航是左侧竖栏：分组文案只出现一次（没有横向分组条）。
    expect(find.text('搜刮与翻译'), findsOneWidget);
    expect(find.text('高级'), findsOneWidget);
  });

  testWidgets('设置页在横屏（800×400）下紧凑排布且不溢出', (tester) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    // 高度不足时仍用左侧分组栏，把纵向空间全部留给正文。
    expect(find.text('游戏库'), findsWidgets);
    expect(find.text('外观与动效'), findsWidgets);
  });

  testWidgets('主屏展示模式在 360×640 + 1.6 倍字号下渲染平台名不溢出', (tester) async {
    await useNarrowScreen(tester);

    // 扫描依赖真实文件 IO 与真实计时器，必须在 runAsync 里先跑完；
    // 否则 fake async 下扫描会一直停在 loading，页面拿不到数据。
    await tester.runAsync(() async {
      await LibraryController.instance.load(path: root.path);
    });

    await tester.pumpWidget(
      wrap(const Scaffold(body: AppShell()), textScale: 1.6),
    );
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    expect(find.textContaining('GBA'), findsWidgets);
  });

  testWidgets('动效等级「关闭」时全局动画缩放为 0', (tester) async {
    await ThemeController.instance.setMotionLevel(MotionLevel.off);
    expect(AppTheme.motionScale.value, 0);
    expect(AppTheme.reduceMotion.value, isTrue);
  });
}
