import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/library/game_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 常驻左侧「选项」栏：七个入口必须一屏全部显示，不依赖上下滑动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'pinned_side_menu': true,
    });
    root = Directory.systemTemp.createTempSync('retroengine_rail_test_');
    final dir = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'Mario.gba')).writeAsStringSync('rom');
    LibraryController.instance.clear();
  });

  tearDown(() {
    LibraryController.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> warmUp(WidgetTester tester) async {
    // 背景动效常驻，pumpAndSettle 永远不会静止。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  const labels = <String>['账号', '游戏生涯', '云存档', '游戏库', '任务中心', '关于', '设置'];

  Future<void> pumpRail(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await LibraryController.instance.load(path: root.path);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: LibraryScreen(libraryPath: root.path, onReload: () {}),
      ),
    );
    await warmUp(tester);
    // 页面自己的首次扫描需要真实事件循环时间，否则卡片不会渲染出来。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    await warmUp(tester);
  }

  testWidgets('竖屏下侧栏入口全部可见且没有滚动容器', (tester) async {
    await pumpRail(tester, const Size(360, 640));

    final Finder rail = find.byKey(const ValueKey('side-menu-rail'));
    expect(rail, findsOneWidget);
    expect(
      find.descendant(of: rail, matching: find.byType(Scrollable)),
      findsNothing,
      reason: '侧栏不应再依赖滚动才能看全入口',
    );

    final Rect railRect = tester.getRect(rail);
    for (final label in labels) {
      final Finder icon = find.descendant(
        of: rail,
        matching: find.byTooltip(label),
      );
      expect(icon, findsOneWidget, reason: '缺少入口：$label');
      final Rect rect = tester.getRect(icon);
      expect(
        rect.top >= railRect.top - 1 && rect.bottom <= railRect.bottom + 1,
        isTrue,
        reason: '「$label」超出侧栏可视区域（$rect / $railRect）',
      );
    }
  });

  testWidgets('侧栏铺满整屏高度，顶部标签行排在它右侧', (tester) async {
    await pumpRail(tester, const Size(360, 640));

    final Rect railRect = tester.getRect(
      find.byKey(const ValueKey('side-menu-rail')),
    );
    // 以前侧栏在 AppBar 下方，只有内容区高度，顶部还被「最近游玩」标签压着。
    expect(
      railRect.height,
      greaterThan(640 * 0.9),
      reason: '侧栏应铺满整屏高度（实际 ${railRect.height}）',
    );

    final Rect appBarRect = tester.getRect(find.byType(AppBar));
    expect(
      appBarRect.left,
      greaterThanOrEqualTo(railRect.right - 1),
      reason: '顶部标签行应排在侧栏右侧',
    );
    expect(
      railRect.top,
      lessThan(appBarRect.top + 10),
      reason: '侧栏不应从标签行下方才开始（实际 ${railRect.top}）',
    );
  });

  testWidgets('侧栏所有入口图标使用同一种前景色', (tester) async {
    await pumpRail(tester, const Size(360, 640));

    final Finder rail = find.byKey(const ValueKey('side-menu-rail'));
    final Iterable<Icon> icons = tester.widgetList<Icon>(
      find.descendant(of: rail, matching: find.byType(Icon)),
    );
    expect(icons, isNotEmpty);
    expect(
      icons.every((icon) => icon.color == null),
      isTrue,
      reason: '图标颜色应由 IconButton 的前景色统一控制',
    );

    // 「设置」以前单独用强调色，在侧栏里显得偏浅、和其他图标不成套。
    final Iterable<Color?> colors = tester
        .widgetList<IconButton>(
          find.descendant(of: rail, matching: find.byType(IconButton)),
        )
        .map((button) => button.style?.foregroundColor?.resolve(<WidgetState>{}));
    expect(colors.length, greaterThanOrEqualTo(7));
    expect(colors.toSet().length, 1, reason: '侧栏图标颜色应统一：$colors');
    expect(colors.first, AppTheme.textSecondary);
  });

  testWidgets('横屏矮高下侧栏入口仍全部可见', (tester) async {
    await pumpRail(tester, const Size(800, 400));

    final Finder rail = find.byKey(const ValueKey('side-menu-rail'));
    expect(rail, findsOneWidget);
    final Rect railRect = tester.getRect(rail);
    for (final label in labels) {
      final Finder icon = find.descendant(
        of: rail,
        matching: find.byTooltip(label),
      );
      expect(icon, findsOneWidget, reason: '缺少入口：$label');
      final Rect rect = tester.getRect(icon);
      expect(
        rect.top >= railRect.top - 1 && rect.bottom <= railRect.bottom + 1,
        isTrue,
        reason: '「$label」超出侧栏可视区域（$rect / $railRect）',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('START 只把焦点送进常驻选项栏，B 退回游戏卡片', (tester) async {
    await pumpRail(tester, const Size(800, 600));

    final Finder rail = find.byKey(const ValueKey('side-menu-rail'));
    final Finder firstEntry = find.descendant(
      of: rail,
      matching: find.ancestor(
        of: find.byTooltip('账号'),
        matching: find.byType(IconButton),
      ),
    );
    final card = find.byType(GameGridCard).first;
    GameGridCard? focusedGame() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<GameGridCard>();

    // 启动时焦点已经在第一张卡片上。
    expect(focusedGame(), isNotNull, reason: '启动后焦点应在第一张游戏卡片上');

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonStart);
    await warmUp(tester);
    // 选项栏常驻时 START 不应再弹一层同样的菜单。
    expect(
      find.byType(AlertDialog),
      findsNothing,
      reason: '选项栏常驻时 START 只移动焦点，不弹菜单',
    );
    expect(
      tester.widget<IconButton>(firstEntry).focusNode?.hasFocus,
      isTrue,
      reason: 'START 应把焦点送到选项栏第一项',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await warmUp(tester);
    expect(focusedGame(), isNotNull, reason: 'B 应把焦点还给游戏卡片');
    expect(
      tester.getRect(find.byType(GameGridCard).first),
      tester.getRect(card),
      reason: '焦点应回到进入选项栏之前的那张卡片',
    );
  });
}
