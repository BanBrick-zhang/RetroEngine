import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';

/// 分组卡片的手柄交互：A 展开并直接落到子项上，B 收起分组回到标题行。
///
/// 设置页、编辑游戏弹窗里的分组都用 [GlassExpansionCard]，这条逻辑是它们
/// 共用的，所以单独在这里验证。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('A 展开分组后焦点进入子项，B 收起并回到标题行', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final navigatorKey = GlobalKey<NavigatorState>();
    final item1 = FocusNode(debugLabel: 'item-1');
    final item2 = FocusNode(debugLabel: 'item-2');
    addTearDown(item1.dispose);
    addTearDown(item2.dispose);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: Scaffold(
            body: GamepadPageScope(
              child: Column(
                children: <Widget>[
                  GlassExpansionCard(
                    title: '分组',
                    children: <Widget>[
                      FilledButton(
                        focusNode: item1,
                        onPressed: () {},
                        child: const Text('子项一'),
                      ),
                      FilledButton(
                        focusNode: item2,
                        onPressed: () {},
                        child: const Text('子项二'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // 第一下 A：焦点从页面作用域落到分组的标题行。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    expect(item1.hasFocus, isFalse, reason: '还没展开，焦点不该在子项上');

    // 第二下 A：展开，帧尾把焦点交给内容区第一个控件。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(item1.hasFocus, isTrue, reason: '展开后焦点应落在第一个子项上');

    // ↓ 仍在子项之间移动，不会跳格。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(item2.hasFocus, isTrue);

    // B：收起分组，焦点回到标题行（而不是退出页面）。
    final expandedHeight = tester
        .getSize(find.byType(GlassExpansionCard))
        .height;
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(item2.hasFocus, isFalse, reason: '收起后焦点应离开子项');
    expect(
      tester.getSize(find.byType(GlassExpansionCard)).height,
      lessThan(expandedHeight),
      reason: 'B 应把分组收起',
    );

    // 焦点确实回到标题行：再按 A 能重新展开并回到第一个子项。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(item1.hasFocus, isTrue, reason: '收起后焦点应停在标题行上');
  });

  testWidgets('展开后方向键在组内逐项移动，到边界交还页面遍历', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final navigatorKey = GlobalKey<NavigatorState>();
    final item1 = FocusNode(debugLabel: 'lock-item-1');
    final item2 = FocusNode(debugLabel: 'lock-item-2');
    final outside = FocusNode(debugLabel: 'outside');
    addTearDown(item1.dispose);
    addTearDown(item2.dispose);
    addTearDown(outside.dispose);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: Scaffold(
            body: GamepadPageScope(
              child: Column(
                children: <Widget>[
                  GlassExpansionCard(
                    title: '分组',
                    children: <Widget>[
                      FilledButton(
                        focusNode: item1,
                        onPressed: () {},
                        child: const Text('子项一'),
                      ),
                      FilledButton(
                        focusNode: item2,
                        onPressed: () {},
                        child: const Text('子项二'),
                      ),
                    ],
                  ),
                  FilledButton(
                    focusNode: outside,
                    onPressed: () {},
                    child: const Text('卡片外面的按钮'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 两下 A：聚焦标题 → 展开并进入第一个子项。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(item1.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(item2.hasFocus, isTrue);

    // 已经是最后一项：再按 ↓ 放行给页面遍历，走到卡片外面的按钮。
    // 卡片层不再锁死方向键——否则双栏表单里其它列的分组永远选不到，
    // 存档映射这类页面还会整页卡住不动。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(outside.hasFocus, isTrue, reason: '组内到底后应交给页面顺序遍历');

    // ↑ 回到组内最后一项，再 ↑ 一次交还给上层（标题或上一个控件）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(item2.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(item2.hasFocus, isFalse, reason: '组内到顶后不应锁死在子项里');
  });
}
