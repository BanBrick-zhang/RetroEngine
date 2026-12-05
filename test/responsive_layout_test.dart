import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/library/game_card.dart';
import 'package:retroengine/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 竖屏 360×640 与大字号下不得出现溢出：Reno 系列等窄屏手机的最差情况。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retroengine_layout_test_');
    final dir = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'Mario.gba')).writeAsStringSync('rom');
    File(p.join(dir.path, 'Zelda.gba')).writeAsStringSync('rom');
    LibraryController.instance.clear();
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
    // 竖屏用横向分组条，五个分组全部可滚动可达。
    expect(find.text('游戏库'), findsWidgets);
    expect(find.text('外观与动效'), findsWidgets);
    expect(find.text('高级'), findsOneWidget);
  });

  testWidgets('设置页切换分组后展示对应卡片且不溢出', (tester) async {
    await useNarrowScreen(tester);
    await tester.pumpWidget(
      wrap(SettingsScreen(onLibraryChanged: (_) {}), textScale: 1.6),
    );
    await warmUp(tester);

    await tester.ensureVisible(find.text('高级'));
    await tester.pump();
    await tester.tap(find.text('高级'));
    await warmUp(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('配置备份'), findsOneWidget);
    // 手柄按键映射已从「外观与动效」移到「高级」。
    expect(find.text('手柄按键映射'), findsOneWidget);

    await tester.ensureVisible(find.text('外观与动效').last);
    await tester.pump();
    await tester.tap(find.text('外观与动效').last);
    await warmUp(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('手柄按键映射'), findsNothing);
  });

  // 游戏库分组里的两张卡片都展开时一屏放不下，默认应为折叠状态。
  testWidgets('游戏库分组下的卡片默认折叠', (tester) async {
    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('游戏库'), findsWidgets);
    expect(find.text('存储分析'), findsOneWidget);
    expect(find.text('游玩统计'), findsOneWidget);
    // 折叠态用箭头图标判定（AnimatedCrossFade 会保留隐藏子树，
    // 不能靠 find.text 判断内容是否可见）：卡片默认都是「展开」箭头。
    expect(find.byIcon(Icons.expand_more), findsNWidgets(3));
    expect(find.byIcon(Icons.expand_less), findsNothing);

    await tester.tap(find.text('存储分析'));
    await warmUp(tester);
    expect(find.byIcon(Icons.expand_less), findsOneWidget);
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
    expect(find.text('高级'), findsOneWidget);
    expect(find.text('外观与动效'), findsOneWidget);
  });

  testWidgets('库页在 360×640 下能渲染平台标签不溢出', (tester) async {
    await useNarrowScreen(tester);

    // 扫描依赖真实文件 IO 与真实计时器，必须在 runAsync 里先跑完；
    // 否则 fake async 下扫描会一直停在 loading，页面拿不到数据。
    await tester.runAsync(() async {
      await LibraryController.instance.load(path: root.path);
    });

    await tester.pumpWidget(
      wrap(
        LibraryScreen(libraryPath: root.path, onReload: () {}),
        textScale: 1.6,
      ),
    );
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    expect(find.textContaining('GBA'), findsWidgets);
  });

  testWidgets('手柄按键后底栏提示分列左右两侧且不溢出', (tester) async {
    await useNarrowScreen(tester);
    await tester.runAsync(() async {
      await LibraryController.instance.load(path: root.path);
    });

    await tester.pumpWidget(
      wrap(LibraryScreen(libraryPath: root.path, onReload: () {})),
    );
    await warmUp(tester);
    expect(tester.takeException(), isNull);

    // B 键即「返回」，在库页只清空临时状态，正好用来点亮底栏提示。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    // 左侧三项、右侧三项都应完整显示（换行可以，溢出不行）。
    for (final label in const <String>[
      '确认',
      '返回',
      '搜索',
      '切换游戏',
      '切换标签',
      '选项',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '缺少手柄提示：$label');
    }
  });

  testWidgets('游戏卡片在 360 宽 + 1.6 倍字号下不溢出', (tester) async {
    await useNarrowScreen(tester);
    final platform = PlatformLibrary(directory: root.path, platform: 'GBA');
    final longNameGame = GameEntry(
      name: 'Super Mario Advance 4: Super Mario Bros. 3 超级马里奥兄弟',
      file: 'Mario.gba',
      developer: 'Nintendo R&D2',
      releaseDate: '2003-07-11',
    );

    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: GridView.count(
            crossAxisCount: 2,
            childAspectRatio: 0.7,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            padding: const EdgeInsets.all(8),
            children: <Widget>[
              GameGridCard(
                platform: platform,
                game: longNameGame,
                coverPath: null,
                playSeconds: 7260,
                onTap: () {},
                onFocusChange: (_) {},
              ),
              GameGridCard(
                platform: platform,
                game: GameEntry(name: '', file: 'Zelda.gba'),
                coverPath: null,
                playSeconds: 0,
                onTap: () {},
                onFocusChange: (_) {},
              ),
            ],
          ),
        ),
        textScale: 1.6,
      ),
    );
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    expect(find.textContaining('Super Mario Advance 4'), findsOneWidget);
    expect(find.text('Zelda.gba'), findsOneWidget);
  });

  testWidgets('列表行在 360 宽 + 1.6 倍字号下不溢出', (tester) async {
    await useNarrowScreen(tester);
    final platform = PlatformLibrary(directory: root.path, platform: 'GBA');

    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: ListView(
            children: <Widget>[
              GameListRow(
                platform: platform,
                game: GameEntry(
                  name: 'Super Mario Advance 4: Super Mario Bros. 3',
                  file: 'Mario.gba',
                  developer: 'Nintendo R&D2',
                  releaseDate: '2003-07-11',
                ),
                coverPath: null,
                playSeconds: 3661,
                onTap: () {},
                onFocusChange: (_) {},
              ),
            ],
          ),
        ),
        textScale: 1.6,
      ),
    );
    await warmUp(tester);

    expect(tester.takeException(), isNull);
    expect(find.textContaining('Super Mario Advance 4'), findsOneWidget);
  });

  testWidgets('动效等级「关闭」时全局动画缩放为 0', (tester) async {
    await ThemeController.instance.setMotionLevel(MotionLevel.off);
    expect(AppTheme.motionScale.value, 0);
    expect(AppTheme.reduceMotion.value, isTrue);
  });
}
