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

/// 展示模式轮播的轴方向语义：左右累积翻页，上下不翻页（退回方向遍历）。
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
    root = Directory.systemTemp.createTempSync('retro_axis_');
    final gba = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    for (var i = 0; i < 8; i++) {
      File(p.join(gba.path, 'Game$i.gba')).writeAsStringSync('rom');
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

  testWidgets('左右轴翻页可累积', (tester) async {
    await pumpShell(tester);
    expect(carouselPage(tester), 0.0);
    await sendAxis(tester, 'right');
    expect(carouselPage(tester), 1.0);
    await sendAxis(tester, 'right');
    expect(carouselPage(tester), 2.0);
    await sendAxis(tester, 'right');
    expect(carouselPage(tester), 3.0);
    await sendAxis(tester, 'left');
    expect(carouselPage(tester), 2.0, reason: '← 应回退一页');
  });

  testWidgets('上下轴不翻动轮播页', (tester) async {
    await pumpShell(tester);
    await sendAxis(tester, 'right');
    final before = carouselPage(tester);
    await sendAxis(tester, 'up');
    await sendAxis(tester, 'down');
    expect(carouselPage(tester), before, reason: '上下轴不应改变轮播页码');
  });
}
