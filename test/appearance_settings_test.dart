import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/settings/settings_nav.dart';
import 'package:retroengine/widgets/accent_color_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 外观相关：自定义主题色（色盘）与背景图模糊度。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpSettings(WidgetTester tester) async {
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
  }

  Future<void> openGroup(WidgetTester tester, String group) async {
    await tester.tap(find.text(group).last);
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 设置项是内容常驻的卡片：把目标卡片标题滚入可视区即可断言并操作内容。
  Future<void> expandRow(WidgetTester tester, String title) async {
    final Finder finder = find.text(title);
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 300));
  }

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

    await pumpSettings(tester);
    await openGroup(tester, '外观与动效');
    await expandRow(tester, '主题色');

    // 主题色一排预设后面跟着「自定义」入口。
    expect(find.text('自定义'), findsOneWidget);
    expect(find.textContaining('当前：'), findsOneWidget);
    // 详情页背景是独立的一张卡片。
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

  // 设置页统一为卡片式：内容常驻、无折叠 / 展开，整行等宽左右对齐。
  testWidgets('设置分组统一为卡片式列表，内容常驻，左右对齐', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await pumpSettings(tester);
    await openGroup(tester, '外观与动效');

    final Finder cards = find.byType(SettingsCard);
    expect(cards.evaluate().length, greaterThanOrEqualTo(10));

    // 每张卡片一整行：左右边缘、宽度全部一致。
    final Rect first = tester.getRect(cards.first);
    for (var i = 0; i < cards.evaluate().length; i++) {
      final Rect rect = tester.getRect(cards.at(i));
      expect(rect.left, closeTo(first.left, 0.5), reason: '第 $i 张卡左边缘应对齐');
      expect(rect.width, closeTo(first.width, 0.5), reason: '第 $i 张卡应整行等宽');
    }
    // 无折叠交互：不再出现展开 / 收起箭头。
    expect(find.byIcon(Icons.expand_more), findsNothing);
    expect(find.byIcon(Icons.expand_less), findsNothing);

    // 内容常驻：未做任何点击，卡片里的控件与说明已在树中。
    expect(find.text('手柄按键提示'), findsOneWidget);
    expect(find.text('始终显示'), findsOneWidget);
  });
  testWidgets('搜刮进度条可在外观设置里关闭', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppTheme.scrapeRail.value = true;

    await pumpSettings(tester);
    await openGroup(tester, '外观与动效');
    await expandRow(tester, '后台任务提示');

    // 进度条已从屏幕右侧竖条移到顶栏（搜索框左侧），标签随之改为「顶部」。
    final Finder tile = find.text('顶部显示搜刮进度条');
    expect(tile, findsOneWidget);

    final Finder switchTile = find.descendant(
      of: find.ancestor(of: tile, matching: find.byType(Row)).first,
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(switchTile).value, isTrue);

    await tester.ensureVisible(switchTile);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(switchTile);
    await tester.pump(const Duration(milliseconds: 200));

    expect(AppTheme.scrapeRail.value, isFalse, reason: '关闭后主界面不再显示进度胶囊');
  });

  testWidgets('轮播背景跟随同人图可在外观设置里关闭', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppTheme.carouselBackdropFollow.value = true;

    await pumpSettings(tester);
    await openGroup(tester, '外观与动效');
    await expandRow(tester, '轮播视图背景');

    final Finder tile = find.text('背景随卡片同人图变化');
    expect(tile, findsOneWidget);

    final Finder switchTile = find.descendant(
      of: find.ancestor(of: tile, matching: find.byType(Row)).first,
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(switchTile);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Switch>(switchTile).value, isTrue);

    await tester.tap(switchTile);
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      AppTheme.carouselBackdropFollow.value,
      isFalse,
      reason: '关闭后主界面不再跟随卡片同人图换背景',
    );
  });

  testWidgets('详情页同人图背景可关闭，滑块保留但禁用', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppTheme.detailFanartBackdrop.value = true;

    await pumpSettings(tester);
    await openGroup(tester, '外观与动效');
    await expandRow(tester, '详情页背景');

    final Finder tile = find.text('显示该游戏的同人图背景');
    expect(tile, findsOneWidget);
    final Finder switchTile = find.descendant(
      of: find.ancestor(of: tile, matching: find.byType(Row)).first,
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(switchTile).value, isTrue);

    await tester.ensureVisible(switchTile);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(switchTile);
    await tester.pump(const Duration(milliseconds: 200));

    // 全局 notifier：已经打开的详情页也会立即跟随。
    expect(AppTheme.detailFanartBackdrop.value, isFalse);
    // 关掉后模糊度滑块还在原位置，只是禁用，布局不跳。
    final Slider slider = tester.widget<Slider>(
      find.descendant(
        of: find.byKey(const ValueKey('settings-detail-backdrop')),
        matching: find.byType(Slider),
      ),
    );
    expect(slider.onChanged, isNull);
  });

  testWidgets('未选自定义背景图时也能调模糊度（对轮播同人图背景生效）', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppTheme.backgroundImage.value = null;

    await pumpSettings(tester);
    await openGroup(tester, '外观与动效');
    await expandRow(tester, '主界面背景图');

    // 没有自定义背景图时，这张卡里仍然要有模糊度滑块。
    // 卡片内容常驻，按卡片 key 限定查找范围，
    // 避免把详情页背景的滑块也算进来。
    final Finder card = find.byKey(const ValueKey('settings-main-background'));
    expect(
      find.descendant(of: card, matching: find.text('模糊度')),
      findsOneWidget,
      reason: '没有自定义背景图时滑块也要显示',
    );
    final Finder slider = find.descendant(
      of: card,
      matching: find.byType(Slider),
    );
    expect(slider, findsOneWidget);

    await tester.ensureVisible(slider);
    await tester.pump(const Duration(milliseconds: 300));
    final Rect rect = tester.getRect(slider);
    await tester.tapAt(Offset(rect.left + rect.width * 0.85, rect.center.dy));
    await tester.pump();

    // 主界面背景层（含轮播同人图背景）监听的就是这个全局值。
    expect(AppTheme.backgroundBlur.value, greaterThan(70));
  });
}
