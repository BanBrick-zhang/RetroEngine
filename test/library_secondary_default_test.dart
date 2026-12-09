import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/services/dual_screen_service.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 副屏内容的「默认落点」：
///
/// - 轮播视图：不发任何左右键时，副屏也要显示当前标签的第一款游戏
///   （切换平台后尤其明显，此前会停在上一个平台的画面上）；
/// - 网格视图：焦点从卡片挪到顶栏、没有任何卡片被锁定时，副屏回到品牌页
///   （居中显示 logo 与应用名），而不是继续显示上一款游戏。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  // 每个平台一款以上游戏：轮播要有「第一款」可选，平台名还要能被识别。
  const games = <String, List<String>>{
    'GBA': <String>['Alpha.gba', 'Beta.gba'],
    'GBC': <String>['Gamma.gbc'],
  };

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retro_secondary_default_');
    games.forEach((platform, files) {
      final dir = Directory(p.join(root.path, platform))
        ..createSync(recursive: true);
      for (final file in files) {
        File(p.join(dir.path, file)).writeAsStringSync('rom');
      }
    });
    LibraryController.instance.clear();
    DualScreenService.instance.clear();
  });

  tearDown(() {
    LibraryController.instance.clear();
    DualScreenService.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> pumpLibrary(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  /// 标签条里的平台标签文案，顺序与平台列表一致（`GBA (2)` 这种）。
  List<String> platformTabs(WidgetTester tester) => tester
      .widgetList<GlassChip>(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byWidgetPredicate((widget) => widget is GlassChip),
        ),
      )
      .map((chip) => chip.label)
      .where(
        (label) =>
            RegExp(r'^.+ \(\d+\)$').hasMatch(label) &&
            !label.startsWith('最近游玩') &&
            !label.startsWith('收藏') &&
            !label.startsWith('应用'),
      )
      .toList();

  /// 平台标签对应的第一款游戏文件名（测试夹具里每个平台的第一款）。
  String firstGameOf(String tabLabel) {
    final platform = tabLabel.substring(0, tabLabel.lastIndexOf(' ('));
    return games[platform]!.first;
  }

  testWidgets('轮播视图切换平台后，副屏默认显示新平台的第一款游戏', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'library_view_mode': 'carousel',
    });
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: LibraryScreen(libraryPath: root.path, onReload: () {}),
      ),
    );
    await pumpLibrary(tester);

    final tabs = platformTabs(tester);
    expect(tabs.length, 2, reason: '夹具应识别出两个平台');

    // 启动时（一次左右键都没按）副屏就应该是当前平台的第一款游戏。
    final panel = DualScreenService.instance.panel;
    expect(panel.value?.kind, SecondaryPanelKind.gameBrief);
    expect(panel.value?.title, contains(fileStem(firstGameOf(tabs[0]))));

    // 切到下一个平台：不发左右键，副屏立刻换成新平台的第一款。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(panel.value?.kind, SecondaryPanelKind.gameBrief);
    expect(
      panel.value?.title,
      contains(fileStem(firstGameOf(tabs[1]))),
      reason: '切换平台后副屏应显示新平台的第一款游戏',
    );
  });

  testWidgets('焦点从卡片移到顶栏后，副屏回到品牌页', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: LibraryScreen(libraryPath: root.path, onReload: () {}),
      ),
    );
    await pumpLibrary(tester);

    final panel = DualScreenService.instance.panel;
    // 网格视图启动即锁定第一款游戏。
    expect(panel.value?.kind, SecondaryPanelKind.gameBrief);

    // X 把焦点交给顶栏：不再有卡片被锁定，副屏切品牌页。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonX);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(panel.value?.kind, SecondaryPanelKind.brand);

    // ↓ 回到卡片：副屏恢复该游戏的简介。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(panel.value?.kind, SecondaryPanelKind.gameBrief);
  });
}

/// 去掉扩展名的文件名，用来做 `contains` 断言。
///
/// 没有 toml 时游戏名可能来自文件名，也可能为空而回落到文件名，两种都包含它。
String fileStem(String file) {
  final dot = file.lastIndexOf('.');
  return dot <= 0 ? file : file.substring(0, dot);
}