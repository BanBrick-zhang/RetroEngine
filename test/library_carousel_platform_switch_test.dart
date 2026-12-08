import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/gamepad_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 轮播视图下按 R 切换到另一个平台后，左右方向键必须仍能翻页。
///
/// 父级给轮播的 key 里带着平台标识，换平台等于重建轮播；重建后若焦点没
/// 落回轮播节点，左右键会被当成 chrome 上的焦点遍历，表现为「没反应」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String axisChannel = 'retroengine/gamepad_axis';
  const MethodCodec codec = StandardMethodCodec();

  late Directory root;
  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  setUp(() {
    root = Directory.systemTemp.createTempSync('retro_switch_');
    for (final spec in const <List<Object>>[
      <Object>['GBA', 8],
      <Object>['NES', 6],
    ]) {
      final name = spec[0] as String;
      final count = spec[1] as int;
      final dir = Directory(p.join(root.path, name))
        ..createSync(recursive: true);
      for (var i = 0; i < count; i++) {
        File(p.join(dir.path, '$name$i.gba')).writeAsStringSync('rom');
      }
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

  Future<void> sendAxis(WidgetTester tester, String direction) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      axisChannel,
      codec.encodeMethodCall(MethodCall('direction', direction)),
      (_) {},
    );
    await warmUp(tester);
  }

  double? carouselPage(WidgetTester tester) {
    final pages = find.byType(PageView);
    if (pages.evaluate().isEmpty) return null;
    return tester.widget<PageView>(pages.first).controller?.page;
  }

  String focusLabel() =>
      FocusManager.instance.primaryFocus?.debugLabel ?? '<scope/none>';

  Future<void> pumpLibrary(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'library_view_mode': 'carousel',
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        navigatorKey: navKey,
        builder: (context, child) => GamepadNavigationHandler(
          navigatorKey: navKey,
          child: child ?? const SizedBox.shrink(),
        ),
        home: FocusTraversalGroup(
          child: Scaffold(
            body: LibraryScreen(libraryPath: root.path, onReload: () {}),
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

  testWidgets('R 换平台后左右键仍能翻页', (tester) async {
    await pumpLibrary(tester);
    final start = carouselPage(tester);
    expect(start, isNotNull);

    await sendAxis(tester, 'right');
    expect(carouselPage(tester), start! + 1, reason: '换平台前应能翻页');

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
    await warmUp(tester);
    final switched = carouselPage(tester);
    expect(switched, isNotNull);
    expect(focusLabel(), 'carousel', reason: '换平台后焦点应仍在轮播节点上');

    await sendAxis(tester, 'right');
    expect(carouselPage(tester), switched! + 1,
        reason: '换平台（焦点=${focusLabel()}）后左右键应仍能翻页');
  });

  testWidgets('换平台后键盘左右键同样能翻页', (tester) async {
    await pumpLibrary(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
    await warmUp(tester);
    final switched = carouselPage(tester);
    expect(switched, 0.0, reason: '换平台后应停在新平台第一页');

    // 与轴事件并行的另一条入口：手柄 / 键盘按键。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await warmUp(tester);
    expect(carouselPage(tester), switched! + 1);
    expect(focusLabel(), 'carousel');
  });
}