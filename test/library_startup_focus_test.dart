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
import 'package:retroengine/widgets/library_carousel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 复刻 main.dart 的主界面外壳：方向键 → 焦点遍历、页面外再套一层手柄兜底。
///
/// 关键点是「存储权限检查」这一层——真实的库页要等权限检查结束才挂载，
/// 那时路由作用域已经拿走了焦点，`autofocus` 不会再生效。
class _Shell extends StatefulWidget {
  const _Shell({required this.child});

  final Widget child;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _checking = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: AppTheme.darkTheme,
      builder: (context, child) => GamepadNavigationHandler(
        navigatorKey: GlobalKey<NavigatorState>(),
        child: child ?? const SizedBox.shrink(),
      ),
      // 与 main.dart 的 home 保持一致：方向键只由 GamepadNavigationHandler
      // 统一处理，这里不再挂 Shortcuts / Actions。
      home: FocusTraversalGroup(
        child: Scaffold(
          extendBody: true,
          backgroundColor: AppTheme.background,
          body: _checking ? const Center(child: Text('checking')) : widget.child,
        ),
      ),
    );
  }
}

void _noop() {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retro_startup_focus_');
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

  /// 当前焦点落在哪张卡片上；不在卡片上时返回 null。
  String? focusedCard() {
    final node = FocusManager.instance.primaryFocus;
    final card = node?.context?.findAncestorWidgetOfExactType<GameGridCard>();
    return card?.game.file;
  }

  Future<void> pumpUntilReady(WidgetTester tester) async {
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

  testWidgets('切到轮播视图后焦点回到内容区，不卡在切换按钮上', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _Shell(child: LibraryScreen(libraryPath: root.path, onReload: () {})),
    );
    await pumpUntilReady(tester);
    expect(focusedCard(), isNotNull, reason: '启动即选中第一款');

    // X 把焦点送进顶栏（落在搜索上），再按 → 一路走到「切换视图」。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonX);
    await tester.pump();
    var reached = FocusManager.instance.primaryFocus?.debugLabel == 'view-mode';
    for (var i = 0; i < 3 && !reached; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      reached = FocusManager.instance.primaryFocus?.debugLabel == 'view-mode';
    }
    expect(reached, isTrue, reason: '方向键应能走到切换视图按钮');

    // 一次按键切换布局。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await pumpUntilReady(tester);
    expect(find.byType(LibraryCarousel), findsOneWidget, reason: '应切到轮播视图');

    // 切完焦点要交回内容区：否则手柄用户在切换按钮上原地打转。
    final FocusNode? node = FocusManager.instance.primaryFocus;
    expect(node, isNotNull);
    expect(node!.debugLabel, isNot('view-mode'), reason: '焦点不应留在切换按钮上');
    expect(node, isNot(isA<FocusScopeNode>()), reason: '焦点应落到具体控件上');
  });

  testWidgets('启动后焦点落在游戏卡片上，方向键可移动选择', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _Shell(child: LibraryScreen(libraryPath: root.path, onReload: () {})),
    );
    await pumpUntilReady(tester);

    expect(find.byType(GameGridCard), findsWidgets);
    // 启动即选中第一款：此前焦点停在路由作用域上，要摸一下屏幕才生效。
    expect(focusedCard(), isNotNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(focusedCard(), isNot('Game0.gba'));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focusedCard(), isNotNull);
  });

  testWidgets('焦点停在路由作用域时，第一下方向键就能选中控件', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 复刻冷启动现场：页面已经挂载，但没有任何控件 autofocus，
    // 焦点留在路由作用域上（库里真机上就是存储权限检查结束后这一帧）。
    await tester.pumpWidget(
      _Shell(
        child: Column(
          children: const <Widget>[
            ElevatedButton(onPressed: _noop, child: Text('第一个')),
            ElevatedButton(onPressed: _noop, child: Text('第二个')),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());

    // 方向键不能被作用域白白吃掉，必须把焦点落到具体控件上。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final afterFirst = FocusManager.instance.primaryFocus;
    expect(afterFirst, isNotNull);
    expect(afterFirst, isNot(isA<FocusScopeNode>()));

    // 选中之后继续按方向键仍然可以遍历到下一个控件。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final afterSecond = FocusManager.instance.primaryFocus;
    expect(afterSecond, isNot(isA<FocusScopeNode>()));
    expect(identical(afterFirst, afterSecond), isFalse);
  });
}