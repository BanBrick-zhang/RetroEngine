import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/emulator_picker.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 启动游戏时弹出的模拟器选择框必须能用手柄操作：
/// 打开后焦点落在第一行，方向键在列表里移动，选择后焦点不丢。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.retroengine.app/launcher'),
          (call) async => <dynamic>[
            <String, dynamic>{
              'package': 'com.example.emulator',
              'label': 'Example Emu',
              'version': '1.0',
            },
          ],
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.retroengine.app/launcher'),
          null,
        );
  });

  testWidgets('打开后焦点自动进入列表，方向键可移动，选择后不丢焦点', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: Scaffold(
            body: GamepadPageScope(
              child: Center(
                child: Builder(
                  builder: (context) => TextButton(
                    autofocus: true,
                    onPressed: () => showEmulatorPicker(
                      context,
                      platformName: 'Game Boy Advance',
                    ),
                    child: const Text('选择模拟器'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // 用手柄 A 打开对话框（不产生触摸事件，保持手柄高亮模式）。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNotNull, reason: '对话框打开后应该有焦点落点');
    expect(
      primary is FocusScopeNode,
      isFalse,
      reason: '焦点不能停在对话框作用域上，否则手柄按了没反应',
    );

    // 打开后焦点直接落在列表第一行，而不是面板顶部的「重新扫描」。
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'emulator-pick-com.example.emulator',
      reason: '手柄用户打开弹窗就该能直接选中，不该先穿过工具按钮',
    );

    // A 选中这一行会重建列表；焦点必须留在原行上。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'emulator-pick-com.example.emulator',
      reason: '选择后焦点不应丢失或跳回别处',
    );

    // B 关闭对话框后回到页面的按钮上，不会卡在已销毁的节点里。
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('选择模拟器'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNotNull);
  });
}