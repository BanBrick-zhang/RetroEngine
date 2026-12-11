import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/app_mode.dart';
import 'package:retroengine/screens/app_shell.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 会话恢复：冷启动回到离开时的平台与游戏。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  Widget buildApp() => MaterialApp(
    theme: AppTheme.darkTheme,
    navigatorKey: navKey,
    home: const Scaffold(body: AppShell()),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await SharedPreferences.getInstance();
    await ThemeController.instance.load();
    await GamepadBindingService.instance.load();
    await AppModeController.instance.load();
    root = Directory.systemTemp.createTempSync('retro_session_');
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
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildApp());
    await warmUp(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    await warmUp(tester);
  }

  /// 卸载旧 AppShell 再挂载全新的，模拟冷启动重跑 initState。
  Future<void> remount(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.darkTheme, home: const SizedBox.shrink()),
    );
    await tester.pump();
    await tester.pumpWidget(buildApp());
    await warmUp(tester);
  }

  testWidgets('冷启动恢复到上次所在平台', (tester) async {
    await pumpShell(tester);
    final platforms = LibraryController.instance.snapshot.platforms;
    expect(platforms.length, greaterThanOrEqualTo(2));
    // 选一个与默认（索引 0）不同的平台作为「离开时平台」。
    final other = platforms.firstWhere(
      (e) => e.directory != platforms[0].directory,
    );
    await tester.runAsync(() async {
      await PreferencesService.setSessionPlatform(other.directory);
    });

    await remount(tester);

    // 顶栏计数文本只出现在当前平台处，等于目标平台游戏数即恢复成功。
    expect(find.text('${other.games.length} 款'), findsWidgets);
  });

  testWidgets('冷启动恢复到上次选中/居中的游戏', (tester) async {
    await pumpShell(tester);
    final platforms = LibraryController.instance.snapshot.platforms;
    final nes = platforms.firstWhere((e) => p.basename(e.directory) == 'NES');
    final target = nes.games[2];
    await tester.runAsync(() async {
      await PreferencesService.setSessionPlatform(nes.directory);
      await PreferencesService.setSessionGameKey(target.file);
    });

    await remount(tester);

    // 轮播 PageController 的初始页应定位到该游戏下标。
    final pageView = tester.widget<PageView>(find.byType(PageView).first);
    final controller = pageView.controller as PageController;
    expect(controller.initialPage, 2);
  });
}
