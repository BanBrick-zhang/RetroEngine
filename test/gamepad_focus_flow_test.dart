import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/library/game_card.dart';
import 'package:retroengine/widgets/settings/settings_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 手柄在首页 / 设置页的焦点流：方向键要能真正选中卡片与设置项，
/// L/R 要能按标签条顺序切到「最近游玩 / 收藏 / 已安装应用」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retroengine_gamepad_flow_');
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

  Widget wrap(Widget child) => MaterialApp(
    theme: AppTheme.theme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
    home: child,
  );

  Future<void> pumpLibrary(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(LibraryScreen(libraryPath: root.path, onReload: () {})),
    );
    await warmUp(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    await warmUp(tester);
  }

  /// 当前焦点所在的网格卡片对应的 ROM 文件名。
  String? focusedGameFile() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return null;
    final card = context.findAncestorWidgetOfExactType<GameGridCard>();
    return card?.game.file;
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await warmUp(tester);
  }

  testWidgets('网格视图：方向键可以选中卡片并在卡片之间移动', (tester) async {
    await pumpLibrary(tester);
    expect(find.byType(GameGridCard), findsWidgets);
    expect(focusedGameFile(), isNull);

    await press(tester, LogicalKeyboardKey.arrowDown);
    final first = focusedGameFile();
    expect(first, isNotNull, reason: '首页方向键下应先选中第一张卡片');

    // 左右键必须换到相邻卡片，而不是被根节点「吸」回去（那样焦点会消失）。
    await press(tester, LogicalKeyboardKey.arrowRight);
    final right = focusedGameFile();
    expect(right, isNotNull, reason: '左右键之后焦点不能丢回页面根节点');
    expect(right, isNot(first));

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(focusedGameFile(), first);
  });

  testWidgets('网格视图：没有选中卡片时按左右键会先落到卡片上', (tester) async {
    await pumpLibrary(tester);
    expect(focusedGameFile(), isNull);

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedGameFile(), isNotNull, reason: '左右键应从页面根节点进入网格');
  });

  testWidgets('L/R 能按标签条顺序切到最近游玩、收藏与已安装应用', (tester) async {
    await pumpLibrary(tester);

    // 默认停在第一个平台标签上；标签条顺序为：最近游玩 → 收藏 → 已安装应用 → 平台。
    await press(tester, LogicalKeyboardKey.gameButtonLeft1); // 应用
    await press(tester, LogicalKeyboardKey.gameButtonLeft1); // 收藏
    expect(find.text('还没有收藏游戏'), findsWidgets);

    await press(tester, LogicalKeyboardKey.gameButtonLeft1); // 最近游玩
    expect(find.text('还没有游玩记录'), findsWidgets);

    // 再按 R 回到收藏。
    await press(tester, LogicalKeyboardKey.gameButtonRight1);
    expect(find.text('还没有收藏游戏'), findsWidgets);
  });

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
          ?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
      isNotNull,
      reason: '方向键应先选中一张设置卡片',
    );

    // 从设置项往左走，回到左侧分组栏。
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsGroupRail>(),
      isNotNull,
      reason: '左方向键应能到达左侧分组栏',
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
      focused?.context?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
      isNotNull,
      reason: 'A 键确认分组后焦点应落到该分组的设置项上',
    );
    // 必须是「第一个」设置项，而不是几何上离分组条目最近的那一项。
    final firstCardTop = tester
        .getTopLeft(find.byType(GlassExpansionCard).first)
        .dy;
    final focusedTop = focused?.rect?.top;
    expect(focusedTop, isNotNull);
    expect(
      focusedTop! - firstCardTop,
      lessThan(8),
      reason: 'A 键确认分组后焦点应落在该分组的第一个设置项上',
    );

    // 焦点在设置项上时，方向键应能在设置项之间继续移动。
    await press(tester, LogicalKeyboardKey.arrowDown);
    final down = FocusManager.instance.primaryFocus;
    expect(
      down?.context?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
      isNotNull,
      reason: '设置项之间应能用手柄方向键移动',
    );
    expect(down?.rect?.top, isNot(focusedTop), reason: '下方向键应换到下一张设置卡片');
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
          ?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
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
}
