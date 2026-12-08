import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/gamepad_binding.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:retroengine/widgets/settings/settings_nav.dart';

/// 十字键被手柄上报成轴事件（`AXIS_HAT_X/Y`）时完全没有 KeyEvent，
/// 「按键自定义」对话框必须也能把轴方向认成 ←/→/↑/↓，
/// 否则用户按 D-Pad 只会看到「请按下目标按键」一直不动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String axisChannel = 'retroengine/gamepad_axis';
  const MethodCodec codec = StandardMethodCodec();

  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  /// 模拟原生 `GamepadAxisBridge` 送上来的一次方向事件。
  Future<void> sendAxis(WidgetTester tester, String direction) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      axisChannel,
      codec.encodeMethodCall(MethodCall('direction', direction)),
      (_) {},
    );
    await settle(tester);
  }

  /// 打开「按键自定义」对话框；[direction] 非空时再注入一次轴方向事件。
  Future<LogicalKeyboardKey?> bindWithAxis(
    WidgetTester tester,
    String? direction,
  ) async {
    LogicalKeyboardKey? captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        navigatorKey: navKey,
        builder: (context, child) => GamepadNavigationHandler(
          navigatorKey: navKey,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  captured = await showDialog<LogicalKeyboardKey>(
                    context: context,
                    builder: (_) => const GamepadRebindDialog(
                      action: GamepadAction.prevGame,
                    ),
                  );
                },
                child: const Text('bind'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('bind'));
    await tester.pumpAndSettle();
    expect(find.byType(GamepadRebindDialog), findsOneWidget);
    if (direction != null) {
      await sendAxis(tester, direction);
      await tester.pumpAndSettle();
    }
    return captured;
  }

  testWidgets('轴左 / 轴右 能被识别成方向键并完成绑定', (tester) async {
    expect(
      await bindWithAxis(tester, 'left'),
      LogicalKeyboardKey.arrowLeft,
    );
    expect(find.byType(GamepadRebindDialog), findsNothing);
  });

  testWidgets('轴下 能被识别成下方向键', (tester) async {
    expect(
      await bindWithAxis(tester, 'down'),
      LogicalKeyboardKey.arrowDown,
    );
    expect(find.byType(GamepadRebindDialog), findsNothing);
  });

  testWidgets('没有方向输入时对话框保持等待，不会误绑定', (tester) async {
    final captured = await bindWithAxis(tester, null);
    expect(captured, isNull);
    expect(find.byType(GamepadRebindDialog), findsOneWidget);
  });
}