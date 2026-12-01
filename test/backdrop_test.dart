import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:savedeck_toolkit/theme.dart';

/// 背景动画的耗电优化：简洁模式（静态背景）与后台暂停。
void main() {
  tearDown(() {
    AppTheme.backgroundMotion.value = true;
    AppTheme.reduceMotion.value = false;
    TestWidgetsFlutterBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  Future<void> pumpBackdrop(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AppTheme.backdrop(child: const Text('内容'))),
      ),
    );
  }

  testWidgets('默认开启动态背景，持续调度动画帧', (tester) async {
    await pumpBackdrop(tester);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
  });

  testWidgets('关闭动态背景后不再调度动画帧', (tester) async {
    AppTheme.backgroundMotion.value = false;
    await pumpBackdrop(tester);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('应用退到后台时暂停动画，回到前台后恢复', (tester) async {
    final binding = tester.binding;
    await pumpBackdrop(tester);
    expect(binding.transientCallbackCount, greaterThan(0));

    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(binding.transientCallbackCount, 0);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(binding.transientCallbackCount, greaterThan(0));
  });

  testWidgets('运行中关闭开关会立即定格当前背景', (tester) async {
    await pumpBackdrop(tester);
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    AppTheme.backgroundMotion.value = false;
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('开启减少动态效果后不调度动画帧', (tester) async {
    AppTheme.reduceMotion.value = true;
    await pumpBackdrop(tester);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('运行中开启减少动态效果会立即定格', (tester) async {
    await pumpBackdrop(tester);
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    AppTheme.reduceMotion.value = true;
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('页面被新路由覆盖时暂停，返回后恢复', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: <NavigatorObserver>[appRouteObserver],
        home: Scaffold(
          body: AppTheme.backdrop(
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('第二页')),
                  ),
                ),
                child: const Text('打开第二页'),
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    await tester.tap(find.text('打开第二页'));
    await tester.pumpAndSettle();
    expect(find.text('第二页'), findsOneWidget);
    // 背景被完全遮挡，不应继续 60fps 重绘。
    expect(tester.binding.transientCallbackCount, 0);

    Navigator.of(tester.element(find.text('第二页'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
  });

  testWidgets('减少动态效果时页面转场时长为 0', (tester) async {
    AppTheme.reduceMotion.value = true;
    final route = AppPageRoute<void>(builder: (_) => const SizedBox());
    expect(route.transitionDuration, Duration.zero);
  });
}
