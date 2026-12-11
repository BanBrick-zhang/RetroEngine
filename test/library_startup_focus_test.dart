import 'dart:io';

import 'package:flutter/material.dart';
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

/// AppShell 启动焦点与模式切换后的焦点恢复：
/// 展示模式启动即聚焦轮播，切到编辑再切回展示，焦点应重新落回轮播。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await SharedPreferences.getInstance();
    await ThemeController.instance.load();
    await GamepadBindingService.instance.load();
    await AppModeController.instance.load();
    root = Directory.systemTemp.createTempSync('retro_startup_');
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

  testWidgets('启动后焦点落在轮播', (tester) async {
    await pumpShell(tester);
    expect(focusLabel(), 'carousel', reason: '展示模式启动后焦点应落在轮播节点');
  });

  testWidgets('切到编辑再切回展示，焦点回到轮播', (tester) async {
    await pumpShell(tester);
    expect(focusLabel(), 'carousel');

    AppModeController.instance.setMode(AppMode.edit);
    await warmUp(tester);
    AppModeController.instance.setMode(AppMode.showcase);
    await warmUp(tester);

    expect(focusLabel(), 'carousel', reason: '切回展示模式后新轮播应重新取得焦点');
  });
}
