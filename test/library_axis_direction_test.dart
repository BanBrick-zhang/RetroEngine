import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:retroengine/widgets/library/game_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 十字键被手柄报成 `AXIS_HAT_X/Y`（只有原生轴事件、没有 KeyEvent）时，
/// 主界面的方向键语义必须和真按键一致：轮播左右翻页、网格移动焦点、
/// 从选项栏返回后仍然可用。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String axisChannel = 'retroengine/gamepad_axis';
  const MethodCodec codec = StandardMethodCodec();

  late Directory root;
  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  setUp(() {
    root = Directory.systemTemp.createTempSync('retro_axis_');
    final dir = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    for (var i = 0; i < 8; i++) {
      File(p.join(dir.path, 'Game$i.gba')).writeAsStringSync('rom');
    }
    LibraryController.instance.clear();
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

  /// 模拟原生 `GamepadAxisBridge` 送上来的一次方向事件。
  Future<void> sendAxis(WidgetTester tester, String direction) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      axisChannel,
      codec.encodeMethodCall(MethodCall('direction', direction)),
      (_) {},
    );
    await warmUp(tester);
  }

  double? carouselPage(WidgetTester tester) {
    final pages = find.byType(PageView);
    if (pages.evaluate().isEmpty) return null;
    return tester.widget<PageView>(pages.first).controller?.page;
  }

  String? focusedGame(WidgetTester tester) {
    final context = FocusManager.instance.primaryFocus?.context;
    return context
        ?.findAncestorWidgetOfExactType<GameGridCard>()
        ?.game
        .file;
  }

  Future<void> pumpLibrary(WidgetTester tester, String viewMode) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'library_view_mode': viewMode,
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        navigatorKey: navKey,
        builder: (context, child) => GamepadNavigationHandler(
          navigatorKey: navKey,
          child: child ?? const SizedBox.shrink(),
        ),
        home: FocusTraversalGroup(
          child: Scaffold(
            body: LibraryScreen(libraryPath: root.path, onReload: () {}),
          ),
        ),
      ),
    );
    await warmUp(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    await warmUp(tester);
  }

  testWidgets('轮播视图：轴方向左右翻页', (tester) async {
    await pumpLibrary(tester, 'carousel');
    final start = carouselPage(tester);
    expect(start, isNotNull);

    await sendAxis(tester, 'right');
    expect(carouselPage(tester), start! + 1, reason: '轴 → 应与方向键一样翻到下一款');

    await sendAxis(tester, 'left');
    expect(carouselPage(tester), start, reason: '轴 ← 应翻回上一款');
  });

  testWidgets('网格视图：轴方向移动焦点', (tester) async {
    await pumpLibrary(tester, 'grid');
    final first = focusedGame(tester);
    expect(first, isNotNull, reason: '启动后焦点应落在第一张卡片上');

    await sendAxis(tester, 'right');
    final afterRight = focusedGame(tester);
    expect(afterRight, isNotNull);
    expect(afterRight, isNot(first), reason: '轴 → 应把焦点移到右侧卡片');

    await sendAxis(tester, 'down');
    final afterDown = focusedGame(tester);
    expect(afterDown, isNotNull);
    expect(afterDown, isNot(afterRight), reason: '轴 ↓ 应把焦点移到下一行');
  });

  testWidgets('START 进选项栏再 BA 返回后，轴方向仍然可用', (tester) async {
    await pumpLibrary(tester, 'carousel');
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonStart);
    await warmUp(tester);
    await sendAxis(tester, 'down');
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await warmUp(tester);

    final before = carouselPage(tester);
    await sendAxis(tester, 'right');
    expect(carouselPage(tester), before! + 1,
        reason: '从选项栏回到主界面后，轴 → 仍应能切换游戏');
  });
}