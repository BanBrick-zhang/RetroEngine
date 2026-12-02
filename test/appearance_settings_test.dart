import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/accent_color_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 外观相关：自定义主题色（色盘）与背景图模糊度。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('背景模糊度百分比换算成 sigma，0% 即不模糊', () {
    expect(AppTheme.backgroundBlurSigma(0), 0);
    expect(AppTheme.backgroundBlurSigma(60), closeTo(18, 0.001));
    expect(AppTheme.backgroundBlurSigma(100), closeTo(30, 0.001));
    // 越界值被夹紧，不会出现负模糊或超大模糊。
    expect(AppTheme.backgroundBlurSigma(-20), 0);
    expect(AppTheme.backgroundBlurSigma(500), closeTo(30, 0.001));
  });

  testWidgets('色盘可拖动色相并确认返回新颜色', (tester) async {
    const initial = Color(0xFF2D9CDB);
    Color? picked;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showAccentColorPicker(context, initial: initial);
              },
              child: const Text('打开色盘'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开色盘'));
    await tester.pumpAndSettle();
    expect(find.text('自定义主题色'), findsOneWidget);
    expect(find.textContaining('#'), findsWidgets);

    // 在色相条上往右拖动，色相改变。
    final Finder hueBar = find.byKey(const ValueKey('accent-hue-bar'));
    expect(hueBar, findsOneWidget);
    final Rect hueRect = tester.getRect(hueBar);
    await tester.tapAt(Offset(hueRect.center.dx + 40, hueRect.center.dy));
    await tester.pump();

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(picked, isNotNull);
    expect(picked!.toARGB32(), isNot(initial.toARGB32()));
    expect(picked!.a, 1.0);
  });

  testWidgets('矮屏（横屏）下色相条仍在可点区域内，可拖动改色', (tester) async {
    // 手机横屏：对话框可用高度只有 300 出头，色相条以前会被挤出可点区域，
    // 表现为「底部颜色条拖不动」。
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const initial = Color(0xFF2D9CDB);
    Color? picked;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showAccentColorPicker(context, initial: initial);
              },
              child: const Text('打开色盘'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开色盘'));
    await tester.pumpAndSettle();
    expect(find.text('自定义主题色'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final Finder hueBar = find.byKey(const ValueKey('accent-hue-bar'));
    expect(hueBar, findsOneWidget);
    // 内容区可滚动，先把色相条滚进可视范围。
    await tester.ensureVisible(hueBar);
    await tester.pump();
    final Rect hueRect = tester.getRect(hueBar);
    expect(hueRect.height, greaterThan(20));
    expect(hueRect.bottom, lessThanOrEqualTo(360));

    // 从左往右拖，色相应明显改变。
    await tester.dragFrom(
      Offset(hueRect.left + 6, hueRect.center.dy),
      Offset(hueRect.width * 0.6, 0),
    );
    await tester.pump();

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(picked, isNotNull);
    expect(picked!.toARGB32(), isNot(initial.toARGB32()));
  });

  testWidgets('设置页外观分组提供自定义主题色入口', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: SettingsScreen(onLibraryChanged: (_) {}),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    await tester.tap(find.text('外观与动效').last);
    await tester.pump(const Duration(milliseconds: 300));

    // 卡片默认折叠，先展开「外观与可读性」。
    await tester.tap(find.text('外观与可读性'));
    await tester.pump(const Duration(milliseconds: 300));

    // 主题色一排预设后面跟着「自定义」入口。
    expect(find.text('自定义'), findsOneWidget);
    expect(find.textContaining('当前：'), findsOneWidget);
    // 详情页背景模糊度与主背景模糊度各自独立可调。
    expect(find.text('详情页背景'), findsOneWidget);

    final Finder customChip = find.text('自定义');
    await tester.ensureVisible(customChip);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(customChip);
    // 背景动效是常驻动画，pumpAndSettle 等不到静止，用固定帧推进转场。
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('自定义主题色'), findsOneWidget);
  });

  testWidgets('搜刮进度条可在外观设置里关闭', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppTheme.scrapeRail.value = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: SettingsScreen(onLibraryChanged: (_) {}),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    await tester.tap(find.text('外观与动效').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('外观与可读性'));
    await tester.pump(const Duration(milliseconds: 300));

    final Finder tile = find.text('右侧显示搜刮进度条');
    await tester.ensureVisible(tile);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tile, findsOneWidget);

    final Finder switchTile = find.descendant(
      of: find.ancestor(of: tile, matching: find.byType(Row)).first,
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(switchTile).value, isTrue);

    await tester.tap(switchTile);
    await tester.pump(const Duration(milliseconds: 200));

    expect(AppTheme.scrapeRail.value, isFalse, reason: '关闭后主界面不再显示进度竖条');
  });
}
