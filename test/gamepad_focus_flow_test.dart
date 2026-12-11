import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/app_mode.dart';
import 'package:retroengine/screens/app_shell.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/theme_controller.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:retroengine/widgets/settings/settings_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 手柄焦点流：设置页方向键 / A / B 在分组栏与设置项之间逐级移动；
/// 主屏展示模式下，焦点不在轮播节点时轴事件仍能翻页（全局兜底）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await SharedPreferences.getInstance();
    await ThemeController.instance.load();
    await GamepadBindingService.instance.load();
    await AppModeController.instance.load();
    root = Directory.systemTemp.createTempSync('retroengine_gamepad_flow_');
    final dir = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    for (var i = 0; i < 8; i++) {
      File(p.join(dir.path, 'Game$i.gba')).writeAsStringSync('rom');
    }
    LibraryController.instance.clear();
    AppModeController.instance.setMode(AppMode.showcase);
  });

  tearDown(() {
    LibraryController.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> warmUp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Widget wrap(Widget child) => MaterialApp(
    theme: AppTheme.theme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
    home: child,
  );

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await warmUp(tester);
  }

  // ------------------------------------------------------------ 设置页焦点流

  testWidgets('设置页：左侧分组按 A 之后焦点进入该分组的设置项', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    // 进入页面后方向键要能选中设置卡片。
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsCard>(),
      isNotNull,
      reason: '方向键应先选中一张设置卡片',
    );

    // 选定分组后焦点只在右侧设置项里移动：左右键不能把光标带回左侧分组栏。
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsGroupRail>(),
      isNull,
      reason: '焦点进入设置项后，左右键不应把焦点带回左侧分组栏',
    );
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsCard>(),
      isNotNull,
      reason: '左右键不应让焦点离开右侧设置项',
    );

    // 想回分组栏只能按 B（逐级返回）。
    await press(tester, LogicalKeyboardKey.gameButtonB);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsGroupRail>(),
      isNotNull,
      reason: 'B 键应把焦点退回左侧分组栏',
    );

    // 在分组栏按 A：焦点应顺势进入该分组的设置项，而不是留在分组栏里打转。
    await press(tester, LogicalKeyboardKey.gameButtonA);
    final focused = FocusManager.instance.primaryFocus;
    expect(
      focused?.context?.findAncestorWidgetOfExactType<SettingsGroupRail>(),
      isNull,
      reason: 'A 键确认分组后焦点不应仍停在分组栏上',
    );
    expect(
      focused?.context?.findAncestorWidgetOfExactType<SettingsCard>(),
      isNotNull,
      reason: 'A 键确认分组后焦点应落到该分组的设置项上',
    );
    // 必须是「第一张」设置卡片，而不是几何上离分组条目最近的那一项。
    expect(
      focused?.context?.findAncestorWidgetOfExactType<SettingsCard>()?.title,
      '游戏库',
      reason: 'A 键确认分组后焦点应落在该分组的第一张设置卡片内',
    );

    // 焦点在卡内控件上时，方向键应能在设置项之间继续移动。
    await press(tester, LogicalKeyboardKey.arrowDown);
    final down = FocusManager.instance.primaryFocus;
    final downCard = down?.context
        ?.findAncestorWidgetOfExactType<SettingsCard>();
    expect(downCard, isNotNull, reason: '设置项之间应能用手柄方向键移动');
    expect(
      down?.rect.left,
      isNot(focused?.rect.left),
      reason: '下方向键应移到下一个设置控件',
    );
  });

  testWidgets('设置页：在设置项上按 B 先退回左侧分组栏', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    // 先让焦点进到设置项里。
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsCard>(),
      isNotNull,
      reason: '方向键应先选中一张设置卡片',
    );

    // B 键的第一层含义是「退回分组栏」，而不是直接关掉设置页。
    await press(tester, LogicalKeyboardKey.gameButtonB);
    final focused = FocusManager.instance.primaryFocus;
    expect(
      focused?.context?.findAncestorWidgetOfExactType<SettingsGroupRail>(),
      isNotNull,
      reason: 'B 键应把焦点退回左侧分组栏',
    );
    expect(
      find.byType(SettingsScreen),
      findsOneWidget,
      reason: 'B 键只退一层，设置页应仍然存在',
    );
  });

  testWidgets('设置页：设置项内上下循环，第一项按上跳到最后一项', (tester) async {
    // 单列布局（< 1060dp）几何关系稳定，回绕目标不会受双栏排布影响。
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    SettingsCard? focusedCard() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<SettingsCard>();

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedCard()?.title, '游戏库', reason: '方向键应先选中第一个设置项');

    // 第一项再按 ↑：回绕到最后一项，而不是离开内容区。
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusedCard()?.title, '存储分析', reason: '在第一个设置项按上键应回绕到最后一个设置项');

    // 最后一项再按 ↓：回到第一项。
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedCard()?.title, '游戏库', reason: '在最后一个设置项按下键应回绕到第一个设置项');
  });

  // ---------------------------------------------------- 主屏轮播全局兜底

  double? carouselPage(WidgetTester tester) {
    final matches = find.byType(PageView);
    if (matches.evaluate().isEmpty) return null;
    return tester.widget<PageView>(matches.first).controller?.page;
  }

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        navigatorKey: navigatorKey,
        builder: (context, child) => GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: child ?? const SizedBox.shrink(),
        ),
        // 真实应用里 AppShell 由 main.dart 的 Scaffold 包住（顶栏搜索框
        // 需要 Material 祖先），测试这里保持一致。
        home: const Scaffold(body: AppShell()),
      ),
    );
    await warmUp(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    await warmUp(tester);
  }

  testWidgets('展示模式：焦点退回作用域时轴右键仍能翻页（全局兜底）', (tester) async {
    await pumpShell(tester);

    // 轴事件不经过 KeyEvent，只能由 GamepadNavigationHandler →
    // GamepadDirectionHooks → 轮播接住；先把焦点收回作用域，
    // 模拟「焦点不在轮播节点上」的真机场景。
    FocusManager.instance.primaryFocus?.unfocus(
      disposition: UnfocusDisposition.scope,
    );
    await warmUp(tester);
    expect(carouselPage(tester), 0.0, reason: '起始应停在第一张封面');

    const channel = MethodChannel('retroengine/gamepad_axis');
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('direction', 'right')),
          (_) {},
        );
    await warmUp(tester);
    expect(carouselPage(tester), greaterThan(0.0), reason: '焦点不在轮播节点时轴右键也应翻页');
  });
}
