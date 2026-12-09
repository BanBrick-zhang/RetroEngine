import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/emulator_service.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/emulator_picker.dart';
import 'package:retroengine/widgets/gamepad_dialog.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 弹窗（尤其是启动游戏时拉起的模拟器选择框）必须能被手柄操作。
///
/// 真机接手柄时高亮模式常常停在 touch（手柄只报轴、不产生 KeyEvent），
/// 早先的实现在这种状态下既不会把焦点送进弹窗，方向键也会被背景页面抢走。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String axisChannel = 'retroengine/gamepad_axis';
  const MethodCodec codec = StandardMethodCodec();

  Future<void> warmUp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  /// 模拟原生 `GamepadAxisBridge` 送上来的一次方向事件（无 KeyEvent）。
  Future<void> sendAxis(WidgetTester tester, String direction) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      axisChannel,
      codec.encodeMethodCall(MethodCall('direction', direction)),
      (_) {},
    );
    await warmUp(tester);
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.retroengine.app/launcher'),
          null,
        );
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  /// 起一个「页面按钮 → 模拟器选择弹窗」的场景，并把高亮模式钉死成 touch。
  Future<void> bootPicker(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.retroengine.app/launcher'),
          (call) async => <dynamic>[
            for (final name in ['Alpha Emu', 'Beta Emu', 'Gamma Emu'])
              <String, dynamic>{
                'package': 'com.example.${name.split(' ').first.toLowerCase()}',
                'label': name,
                'version': '1.0',
              },
          ],
        );
    // 已安装应用是进程级缓存的，不刷新会带着上一个用例的结果（甚至未完成的
    // Future）进来，列表就永远是空的。
    EmulatorService.instance.installedApps(refresh: true);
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
    await warmUp(tester);
  }

  /// 把高亮模式钉回 touch：真机接手柄只报轴时就是这个状态，
  /// 早先的弹窗实现在此状态下方向键完全没反应。
  void forceTouchHighlight() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
  }

  bool pageButtonFocused(WidgetTester tester) => tester
      .widgetList<TextButton>(find.widgetWithText(TextButton, '选择模拟器'))
      .any((button) => button.focusNode?.hasPrimaryFocus ?? false);

  testWidgets('touch 高亮模式下打开弹窗，焦点会进入弹窗内容而不是停在作用域',
      (tester) async {
    await bootPicker(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);
    forceTouchHighlight();

    expect(find.text('选择模拟器'), findsOneWidget, reason: '弹窗应该已打开');
    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNotNull);
    expect(
      primary is FocusScopeNode,
      isFalse,
      reason: '焦点停在弹窗作用域上时，手柄按方向键不会有任何选中变化',
    );
    expect(pageButtonFocused(tester), isFalse, reason: '焦点不能留在背景页面上');
  });

  testWidgets('轴事件能在弹窗列表里上下移动，且不会逃到背景页面', (tester) async {
    await bootPicker(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);
    forceTouchHighlight();

    // 打开后焦点已在列表第一行，再按方向键逐行往下走。
    final visited = <String?>[FocusManager.instance.primaryFocus?.debugLabel];
    for (var i = 0; i < 3; i++) {
      await sendAxis(tester, 'down');
      visited.add(FocusManager.instance.primaryFocus?.debugLabel);
    }
    expect(
      visited,
      containsAll(<String>[
        'emulator-pick-com.example.alpha',
        'emulator-pick-com.example.beta',
        'emulator-pick-com.example.gamma',
      ]),
      reason: '连续按方向键应逐行走到底部的应用列表',
    );

    // 往上穿过列表顶部：应回绕而不是把焦点交还给背景页面。
    for (var i = 0; i < 6; i++) {
      await sendAxis(tester, 'up');
      expect(
        FocusManager.instance.primaryFocus,
        isNotNull,
        reason: '第 $i 次上移后焦点不该消失',
      );
      expect(pageButtonFocused(tester), isFalse, reason: '第 $i 次上移漏出了弹窗');
    }

    // 一直按到底也不会把焦点漏给背景页面。
    for (var i = 0; i < 12; i++) {
      await sendAxis(tester, 'down');
    }
    expect(pageButtonFocused(tester), isFalse);
    expect(find.text('选择模拟器'), findsOneWidget);
  });

  testWidgets('A 键能激活弹窗里的列表行', (tester) async {
    await bootPicker(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);
    forceTouchHighlight();

    // 打开后焦点直接落在 Alpha Emu 这一行，无需先穿过顶部的开关行。
    final label = FocusManager.instance.primaryFocus?.debugLabel;
    expect(label, 'emulator-pick-com.example.alpha');

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);

    // 选中后该行会显示实心单选按钮，且焦点仍在这行上。
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, label);
    expect(find.text('选择模拟器'), findsOneWidget, reason: 'A 只是选中，不该关掉弹窗');
  });

  testWidgets('未包装的普通 showDialog 也能用方向键走到操作按钮', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final first = FocusNode(debugLabel: 'content-1');
    final second = FocusNode(debugLabel: 'content-2');
    final cancel = FocusNode(debugLabel: 'action-cancel');
    addTearDown(() {
      first.dispose();
      second.dispose();
      cancel.dispose();
    });

    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                autofocus: true,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          focusNode: first,
                          onPressed: () {},
                          child: const Text('内容一'),
                        ),
                        TextButton(
                          focusNode: second,
                          onPressed: () {},
                          child: const Text('内容二'),
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                        focusNode: cancel,
                        onPressed: () {},
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await warmUp(tester);
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);

    String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

    // 第一次按方向键：焦点从路由作用域沉到最靠上的控件，而不是底部按钮栏。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focused(), 'content-1');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focused(), 'content-2');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focused(), 'action-cancel', reason: '走到内容末尾应进入底部按钮栏');
  });

  testWidgets('弹窗里的文本框保留左右键给光标', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: GamepadNavigationHandler(
          navigatorKey: navigatorKey,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                autofocus: true,
                onPressed: () => showGamepadDialog<void>(
                  context: context,
                  builder: (_) => AlertDialog(
                    content: const TextField(),
                    actions: [
                      TextButton(onPressed: () {}, child: const Text('取消')),
                    ],
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await warmUp(tester);
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();

    final state = tester.state<EditableTextState>(find.byType(EditableText));
    final before = state.textEditingValue.selection.baseOffset;
    expect(before, greaterThan(0), reason: 'enterText 应把光标留在文本末尾');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();

    expect(
      state.textEditingValue.selection.baseOffset,
      before - 1,
      reason: '文本框内的左右键应该移动光标，而不是被弹窗抢去移动焦点',
    );
    final context = FocusManager.instance.primaryFocus?.context;
    expect(
      context != null &&
          (context.widget is EditableText ||
              context.findAncestorWidgetOfExactType<EditableText>() != null),
      isTrue,
      reason: '焦点应仍留在文本框内',
    );
  });
}
