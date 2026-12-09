import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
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

  testWidgets('网格视图：启动即选中第一张卡片，方向键在卡片之间移动', (tester) async {
    await pumpLibrary(tester);
    expect(find.byType(GameGridCard), findsWidgets);

    // 启动后焦点必须直接落在第一张卡片上，不需要先摸屏幕才生效。
    final firstCard = tester
        .widget<GameGridCard>(find.byType(GameGridCard).first)
        .game
        .file;
    expect(focusedGameFile(), firstCard, reason: '启动后焦点应落在第一张游戏卡片上');

    // 左右键必须换到相邻卡片，而不是被根节点「吸」回去（那样焦点会消失）。
    await press(tester, LogicalKeyboardKey.arrowRight);
    final right = focusedGameFile();
    expect(right, isNotNull, reason: '左右键之后焦点不能丢回页面根节点');
    expect(right, isNot(firstCard));

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(focusedGameFile(), firstCard);
  });

  testWidgets('网格视图：按 B 只提示退出，卡片焦点与左右键都不受影响', (tester) async {
    await pumpLibrary(tester);
    await press(tester, LogicalKeyboardKey.gameButtonB);

    // 主界面上 B 是「连按两次退出」的第一步：只弹提示，不清掉卡片焦点。
    expect(find.text('再按一次 B 键退出应用'), findsOneWidget);
    expect(focusedGameFile(), isNotNull, reason: '第一次按 B 不应丢掉卡片焦点');

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedGameFile(), isNotNull, reason: '左右键应继续在网格中移动');
  });

  testWidgets('网格视图：上键对准正上方卡片，而不是上一行最后一列', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'grid_columns': 4,
    });
    await pumpLibrary(tester);

    final cards = find.byType(GameGridCard);
    final first = tester.widget<GameGridCard>(cards.at(0)).game.file;
    final secondRowFirst = tester.widget<GameGridCard>(cards.at(4)).game.file;

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedGameFile(), secondRowFirst, reason: '下键应落到第二行第一列');

    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(
      focusedGameFile(),
      first,
      reason: '上键应回到正上方那张卡片，而不是第一行最后一列',
    );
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
          ?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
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
      focused?.context?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
      isNotNull,
      reason: 'A 键确认分组后焦点应落到该分组的设置项上',
    );
    // 必须是「第一个」设置项，而不是几何上离分组条目最近的那一项。
    final firstCardTop = tester
        .getTopLeft(find.byType(GlassExpansionCard).first)
        .dy;
    final focusedTop = focused?.rect.top;
    expect(focusedTop, isNotNull);
    expect(
      focusedTop! - firstCardTop,
      lessThan(8),
      reason: 'A 键确认分组后焦点应落在该分组的第一个设置项上',
    );

    // 焦点在设置项上时，方向键应能在设置项之间继续移动。
    // 1200dp 宽屏下设置项排两栏，阅读顺序上的「下一项」是同排的另一栏，
    // 纵坐标不变，所以这里比对的是落到了哪一张卡片。
    await press(tester, LogicalKeyboardKey.arrowDown);
    final down = FocusManager.instance.primaryFocus;
    final downCard = down?.context
        ?.findAncestorWidgetOfExactType<GlassExpansionCard>();
    expect(
      downCard,
      isNotNull,
      reason: '设置项之间应能用手柄方向键移动',
    );
    expect(
      down?.rect.left,
      isNot(focused?.rect.left),
      reason: '下方向键应换到下一张设置卡片',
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

  testWidgets('设置页：设置项内上下循环，第一项按上跳到最后一项', (tester) async {
    // 单列布局（< 1060dp）几何关系稳定，回绕目标不会受双栏排布影响。
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    GlassExpansionCard? focusedCard() => FocusManager.instance.primaryFocus
        ?.context
        ?.findAncestorWidgetOfExactType<GlassExpansionCard>();

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedCard()?.title, '游戏库', reason: '方向键应先选中第一个设置项');

    // 第一项再按 ↑：回绕到最后一项，而不是离开内容区。
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(
      focusedCard()?.title,
      '游玩统计',
      reason: '在第一个设置项按上键应回绕到最后一个设置项',
    );

    // 最后一项再按 ↓：回到第一项。
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      focusedCard()?.title,
      '游戏库',
      reason: '在最后一个设置项按下键应回绕到第一个设置项',
    );
  });

  // 以下两条复现「真机主界面方向键失灵、点一下屏幕才恢复」的场景：
  // 必须带上 GamepadNavigationHandler（与 main.dart 的 MaterialApp.builder 一致），
  // 并把焦点先放到路由作用域 / 通过原生轴通道送方向事件——这两条路径都不经过
  // 库页内容区作用域的 onKeyEvent，只能靠全局兜底 + GamepadDirectionHooks 接住。
  Future<void> pumpWrappedLibrary(
    WidgetTester tester, {
    required String viewMode,
    Size size = const Size(900, 1000),
    bool pinnedMenu = false,
  }) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'library_view_mode': viewMode,
      'pinned_side_menu': pinnedMenu,
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        navigatorKey: navigatorKey,
        builder: (context, child) => GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: child!,
        ),
        home: FocusTraversalGroup(
          child: Scaffold(
            body: AppTheme.mainBackdrop(
              child: LibraryScreen(libraryPath: root.path, onReload: () {}),
            ),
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

  testWidgets('主界面：焦点停在路由作用域时方向键仍能切换卡片', (tester) async {
    await pumpWrappedLibrary(tester, viewMode: 'grid');

    final routeScope = FocusScope.of(tester.element(find.byType(LibraryScreen)));
    routeScope.requestFocus();
    await tester.pump();

    // 第一下方向键必须把焦点带进内容区并选中卡片，而不是「按了没反应」。
    // 注：库页会在帧尾主动把焦点收回内容区，这里不强制断言「此刻仍停在路由
    // 作用域」，只验证方向键在带全局兜底的外壳里始终可用。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await warmUp(tester);
    expect(
      focusedGameFile(),
      isNotNull,
      reason: '路由作用域持焦时按方向键应把焦点交给游戏卡片',
    );
    final first = focusedGameFile();

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(
      focusedGameFile(),
      isNot(first),
      reason: '后续方向键应继续在卡片之间移动',
    );
  });

  testWidgets('主界面：十字键被报成轴时方向事件仍能切换卡片', (tester) async {
    await pumpWrappedLibrary(tester, viewMode: 'grid');

    // 轴事件不经过 KeyEvent，只能由 GamepadAxisService → GamepadDirectionHooks
    // → 库页 _handleDirection 接住；先把焦点退回作用域模拟「刚进页面」。
    FocusManager.instance.primaryFocus?.unfocus(
      disposition: UnfocusDisposition.scope,
    );
    await warmUp(tester);

    const channel = MethodChannel('retroengine/gamepad_axis');
    Future<void> sendAxis(String direction) async {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('direction', direction)),
        (_) {},
      );
      await warmUp(tester);
    }

    await sendAxis('right');
    final first = focusedGameFile();
    expect(first, isNotNull, reason: '轴方向事件应把焦点交给第一张卡片');

    await sendAxis('right');
    expect(
      focusedGameFile(),
      isNot(first),
      reason: '连续轴方向事件应切换到下一张卡片',
    );
  });

  /// 焦点是否停在左侧选项栏（side-menu-rail）内部。
  bool isOnRail(WidgetTester tester) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    bool hit = false;
    ctx.visitAncestorElements((e) {
      if (e.widget.key == const ValueKey('side-menu-rail')) hit = true;
      return true;
    });
    return hit;
  }

  /// 当前轮播页码（无轮播时返回 null）。
  double? carouselPage(WidgetTester tester) {
    final matches = find.byType(PageView);
    if (matches.evaluate().isEmpty) return null;
    final view = tester.widget<PageView>(matches.first);
    final controller = view.controller;
    if (controller is! PageController) return null;
    return controller.page ?? controller.initialPage.toDouble();
  }

  testWidgets('轮播视图：焦点停在作用域时第一下右键就翻页', (tester) async {
    await pumpWrappedLibrary(tester, viewMode: 'carousel');

    // 模拟「刚进页面、焦点还悬在页面作用域上、没落到轮播节点」。
    FocusManager.instance.primaryFocus?.unfocus(
      disposition: UnfocusDisposition.scope,
    );
    await warmUp(tester);
    expect(carouselPage(tester), 0.0, reason: '起始应停在第一张卡片');

    // 旧实现：这一下只把焦点补到轮播节点、页面不动，用户觉得左右键白按。
    // 现在：补完焦点后同一帧直接翻页。
    const channel = MethodChannel('retroengine/gamepad_axis');
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('direction', 'right')),
      (_) {},
    );
    await warmUp(tester);
    expect(
      carouselPage(tester),
      greaterThan(0.0),
      reason: '作用域持焦时第一下右键就应翻到下一张卡片',
    );
  });

  testWidgets('选项栏是方向键硬边界：方向键进不去、START 能进、栏内可上下移动',
      (tester) async {
    // 横屏 / 宽屏几何下，旧实现从顶栏按 ← 会顺着几何关系滑进左侧选项栏。
    await pumpWrappedLibrary(
      tester,
      viewMode: 'grid',
      size: const Size(1280, 720),
      pinnedMenu: true,
    );
    expect(isOnRail(tester), isFalse, reason: '启动焦点不应落在选项栏');

    // 从内容卡片一路狂按方向键（含上到顶栏后继续 ←），焦点绝不能进入选项栏。
    for (final key in [
      LogicalKeyboardKey.arrowUp, // 顶到顶栏
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowLeft, // 旧实现在这里会漏进左侧选项栏
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await press(tester, key);
      expect(
        isOnRail(tester),
        isFalse,
        reason: '方向键不应进入左侧选项栏：$key',
      );
    }

    // 只有 START 能把焦点送进选项栏（requestFocus 绕过遍历分组边界）。
    // START 的处理挂在内容区作用域上，所以先把焦点收回内容卡片再按。
    Focus.of(tester.element(find.byType(GameGridCard).first)).requestFocus();
    await warmUp(tester);
    expect(isOnRail(tester), isFalse);
    await press(tester, LogicalKeyboardKey.gameButtonStart);
    expect(isOnRail(tester), isTrue, reason: 'START 应进入选项栏');

    // 进来后 ↑/↓ 仍能在选项栏内部移动（不会因遍历分组而卡死）。
    final before = FocusManager.instance.primaryFocus;
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(isOnRail(tester), isTrue, reason: '栏内方向键应仍留在栏内');
    expect(
      FocusManager.instance.primaryFocus,
      isNot(before),
      reason: '↓ 应在选项栏内换到下一项',
    );
  });
}
