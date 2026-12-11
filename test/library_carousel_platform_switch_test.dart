import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/app_mode.dart';
import 'package:retroengine/screens/app_shell.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/theme_controller.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 展示模式封面轮播：方向键 / 轴事件翻页，L1/R1 切平台后焦点仍留在轮播上、
/// 能继续翻页。
///
/// 复刻 main.dart 的主界面外壳（GamepadNavigationHandler 兜底方向键），
/// 数据经 LibraryController 单例喂给 AppShell，与真机一致。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String axisChannel = 'retroengine/gamepad_axis';
  const MethodCodec codec = StandardMethodCodec();

  late Directory root;
  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await SharedPreferences.getInstance();
    await ThemeController.instance.load();
    await GamepadBindingService.instance.load();
    await AppModeController.instance.load();
    root = Directory.systemTemp.createTempSync('retro_carousel_');
    final gba = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    for (var i = 0; i < 8; i++) {
      File(p.join(gba.path, 'Game$i.gba')).writeAsStringSync('rom');
    }
    final nes = Directory(p.join(root.path, 'NES'))
      ..createSync(recursive: true);
    for (var i = 0; i < 6; i++) {
      File(p.join(nes.path, 'Title$i.nes')).writeAsStringSync('rom');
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

  /// 模拟原生 `GamepadAxisBridge` 送上来的一次方向事件（无 KeyEvent）。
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

  String? focusLabel() => FocusManager.instance.primaryFocus?.debugLabel;

  Future<void> pumpShell(WidgetTester tester) async {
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

  testWidgets('展示模式启动即渲染封面轮播，焦点落在轮播', (tester) async {
    await pumpShell(tester);
    expect(find.byType(PageView), findsOneWidget, reason: '展示模式应渲染封面轮播');
    expect(focusLabel(), 'carousel', reason: '启动后焦点应落在轮播节点上');
  });

  testWidgets('轴事件左右翻页', (tester) async {
    await pumpShell(tester);
    final start = carouselPage(tester);
    expect(start, isNotNull);

    await sendAxis(tester, 'right');
    expect(carouselPage(tester), start! + 1, reason: '轴 → 应翻到下一款');
    await sendAxis(tester, 'left');
    expect(carouselPage(tester), start, reason: '轴 ← 应翻回上一款');
  });

  testWidgets('键盘方向键经手柄映射翻页', (tester) async {
    await pumpShell(tester);
    final start = carouselPage(tester);
    expect(start, isNotNull);

    // nextGame 默认映射 arrowRight，轮播按 bindings 解析后翻页。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await warmUp(tester);
    expect(carouselPage(tester), start! + 1, reason: '键盘 → 应翻到下一款');
  });

  testWidgets('R1 切平台后焦点回到轮播，仍可继续翻页', (tester) async {
    await pumpShell(tester);
    expect(focusLabel(), 'carousel');

    await sendAxis(tester, 'right');
    expect(carouselPage(tester), 1.0);

    // R1 = nextPlatform：切到下一个平台，轮播以新 key 重建，焦点应重新落回轮播。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
    await warmUp(tester);
    expect(focusLabel(), 'carousel', reason: '切平台后焦点应回到轮播');
    expect(carouselPage(tester), 0.0, reason: '新平台轮播应从第一页开始');

    await sendAxis(tester, 'right');
    expect(carouselPage(tester), 1.0, reason: '切平台后左右键仍应能翻页');
  });
}
