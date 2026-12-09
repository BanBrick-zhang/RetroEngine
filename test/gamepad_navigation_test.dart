import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';

/// 二级页面，用来验证 B 键能否退回。
class _SecondPage extends StatelessWidget {
  const _SecondPage();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: Text('第二页')));
  }
}

void main() {
  testWidgets('B 键从二级页面返回上一级', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: key,
        builder: (context, child) =>
            GamepadNavigationHandler(navigatorKey: key, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const _SecondPage()),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('第二页'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await tester.pumpAndSettle();

    expect(find.text('第二页'), findsNothing);
    expect(key.currentState!.canPop(), isFalse);
  });

  testWidgets('主页按 B 不会误退出', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: key,
        builder: (context, child) =>
            GamepadNavigationHandler(navigatorKey: key, child: child!),
        home: const Scaffold(body: Center(child: Text('首页'))),
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await tester.pumpAndSettle();

    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('页面没有选中项时按 A 会把焦点交给第一个可聚焦控件', (tester) async {
    final target = FocusNode(debugLabel: 'target');
    addTearDown(target.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GamepadPageScope(
            child: Center(
              child: TextButton(
                focusNode: target,
                onPressed: () {},
                child: const Text('目标'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(target.hasPrimaryFocus, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pumpAndSettle();

    expect(target.hasPrimaryFocus, isTrue);
  });

  testWidgets('卡片内控件获得焦点时出现层级更深的选中阴影', (tester) async {
    final node = FocusNode(debugLabel: 'row');
    addTearDown(node.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlassCard(
              child: TextButton(
                focusNode: node,
                onPressed: () {},
                child: const Text('可聚焦行'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    BoxDecoration decoration() {
      final container = tester.widget<AnimatedContainer>(
        find
            .descendant(
              of: find.byType(GlassCard),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      return container.decoration! as BoxDecoration;
    }

    // 常态只有一层常规投影。
    expect(decoration().boxShadow, hasLength(1));

    node.requestFocus();
    await tester.pumpAndSettle();

    // 选中态额外叠了深色下坠投影、贴边硬环与柔光三层（见 AppFocusRing.glow）。
    expect(decoration().boxShadow, hasLength(4));
  });
}
