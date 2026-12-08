import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 手柄 / 键盘在设置页里的三个关键动作：
/// - 一行设置只有一个焦点停靠点，← / → 就地调整；
/// - 焦点走到屏幕外时列表自动滚回来；
/// - 折叠行按 A 展开后，焦点顺势落进内容区。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Widget wrap(Widget child) => MaterialApp(
    theme: AppTheme.theme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
    home: child,
  );

  Future<void> warmUp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  /// 当前焦点控件在屏幕坐标系里的矩形。
  Rect? focusedRect() {
    final RenderObject? render = FocusManager.instance.primaryFocus?.context
        ?.findRenderObject();
    if (render is! RenderBox || !render.hasSize) return null;
    return render.localToGlobal(Offset.zero) & render.size;
  }

  testWidgets('整行只有一个焦点停靠点：← / → 就地调整，回车等同点击', (tester) async {
    var taps = 0;
    var value = 1;
    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: AppFocusRow(
                onTap: () => taps++,
                onLeft: () => value--,
                onRight: () => value++,
                child: Row(
                  children: const <Widget>[
                    Expanded(child: Text('档位')),
                    Text('数值'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // 整行只贡献一个焦点停靠点：Tab 一次就落到行内，再 Tab 不会停在行里。
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<AppFocusRow>(),
      isNotNull,
      reason: '方向键 / Tab 应能选中整行',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(value, 2, reason: '→ 应就地加一档');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(value, 1, reason: '← 应就地减一档');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1, reason: '回车应等同点击整行');
  });

  testWidgets('焦点移出可视区时列表自动滚回来', (tester) async {
    // 手柄 / 键盘导航按 traditional 高亮模式判定，这里直接锁定为传统模式，
    // 免得依赖「测试里是否已经按过键」。
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );

    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    final List<FocusNode> nodes = List<FocusNode>.generate(
      30,
      (int i) => FocusNode(debugLabel: 'row-$i'),
    );
    addTearDown(() {
      for (final FocusNode node in nodes) {
        node.dispose();
      }
    });

    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: SizedBox(
            height: 200,
            // 用 Column 而不是 ListView.builder：懒加载列表里屏外的行根本没
            // 建出来，也就无从谈「滚进来」。设置页本身也是这种一次性布局。
            child: SingleChildScrollView(
              controller: controller,
              child: Column(
                children: <Widget>[
                  for (var index = 0; index < nodes.length; index++)
                    FocusScrollAnchor(
                      child: SizedBox(
                        height: 40,
                        child: TextButton(
                          focusNode: nodes[index],
                          onPressed: () {},
                          child: Text('row $index'),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    nodes.first.requestFocus();
    await tester.pump();
    expect(controller.offset, 0);

    // 等价于方向键把焦点移到了第二十行（一屏只放得下五行）。
    nodes[20].requestFocus();
    await tester.pumpAndSettle();

    expect(controller.offset, greaterThan(0), reason: '焦点移出可视区后列表应滚动');
    final Rect rect = tester.getRect(find.text('row 20'));
    expect(rect.top, greaterThanOrEqualTo(-0.5), reason: '焦点行应滚进可视区');
    expect(rect.bottom, lessThanOrEqualTo(200.5), reason: '焦点行应完整可见');
  });

  testWidgets('设置页：开关与选项行都不再是下拉框，整行等宽', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    // 搜刮分组里有语言与视频自动播放两个选项行，都不该再是下拉框。
    await tester.tap(find.text('搜刮与翻译').last);
    await warmUp(tester);
    expect(
      find.byType(DropdownButton<String>),
      findsNothing,
      reason: '首选语言已换成左右切换行',
    );
    expect(
      find.byType(DropdownButton<int>),
      findsNothing,
      reason: '视频自动播放已换成左右切换行',
    );

    // 展开一页带开关的卡片，开关只作为状态呈现，不额外占一个焦点停靠点。
    await tester.tap(find.text('外观与动效').last);
    await warmUp(tester);
    final Finder card = find.text('后台任务提示');
    await tester.ensureVisible(card);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(card);
    await warmUp(tester);

    final Finder switchFinder = find.byType(Switch);
    expect(switchFinder, findsWidgets, reason: '展开后应看到开关行');
    expect(
      find.ancestor(of: switchFinder.first, matching: find.byType(AppFocusRow)),
      findsOneWidget,
      reason: '开关行由整行承担焦点',
    );
    expect(
      find.ancestor(of: switchFinder.first, matching: find.byType(ExcludeFocus)),
      findsWidgets,
      reason: 'Switch 不应再单独占一个焦点停靠点',
    );

    // 整行接管左右键：← 关、→ 开，不必把焦点挪到右侧那个小开关上。
    final AppFocusRow row = tester.widget<AppFocusRow>(
      find.ancestor(
        of: switchFinder.first,
        matching: find.byType(AppFocusRow),
      ),
    );
    expect(row.onLeft, isNotNull, reason: '← 应能关闭该开关');
    expect(row.onRight, isNotNull, reason: '→ 应能打开该开关');
  });

  testWidgets('设置项一路按 ↓ 往下走时列表自动滚动，焦点不会跑到屏幕外', (tester) async {
    tester.view.physicalSize = const Size(1200, 420);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    // 外观分组有十几行，420 高的窗口一屏放不下，必然需要滚动。
    await tester.tap(find.text('外观与动效').last);
    await warmUp(tester);

    final double startOffset = _contentOffset(tester);
    expect(focusedRect(), isNotNull, reason: '切换分组后焦点应落在第一个设置项');

    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await warmUp(tester);
      final Rect? rect = focusedRect();
      expect(rect, isNotNull, reason: '第 ${i + 1} 次按 ↓ 后焦点不应丢失');
      expect(
        rect!.top,
        greaterThanOrEqualTo(-0.5),
        reason: '第 ${i + 1} 次按 ↓ 后焦点跑到了可视区上方：$rect',
      );
      expect(
        rect.bottom,
        lessThanOrEqualTo(420.5),
        reason: '第 ${i + 1} 次按 ↓ 后焦点跑到了可视区下方：$rect',
      );
    }

    expect(
      _contentOffset(tester),
      greaterThan(startOffset),
      reason: '焦点往下走过一屏后内容应跟随滚动',
    );
  });

  testWidgets('折叠行按 A 展开后焦点顺势落进内容区', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(SettingsScreen(onLibraryChanged: (_) {})));
    await warmUp(tester);

    // 让焦点进到设置项：方向键从顶部进入第一张卡。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await warmUp(tester);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<GlassExpansionCard>(),
      isNotNull,
      reason: '方向键应先选中一张设置卡片',
    );

    final Finder card = find.byType(GlassExpansionCard).first;
    final Finder titleRow = find
        .descendant(of: card, matching: find.byType(InkWell))
        .first;
    final Rect titleRect = tester.getRect(titleRow);

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await warmUp(tester);

    expect(
      find.descendant(of: card, matching: find.byIcon(Icons.expand_less)),
      findsOneWidget,
      reason: '按 A 应展开该行',
    );
    final Rect? rect = focusedRect();
    expect(rect, isNotNull);
    expect(
      rect!.top,
      greaterThanOrEqualTo(titleRect.bottom - 1),
      reason: '展开后焦点应落在标题行下方的内容里，而不是停在标题上',
    );
  });
}

/// 设置内容区的滚动位置（取所有 Scrollable 里最大的那个）。
double _contentOffset(WidgetTester tester) {
  var max = 0.0;
  for (final ScrollableState state
      in tester.stateList<ScrollableState>(find.byType(Scrollable))) {
    if (state.position.hasPixels && state.position.pixels > max) {
      max = state.position.pixels;
    }
  }
  return max;
}