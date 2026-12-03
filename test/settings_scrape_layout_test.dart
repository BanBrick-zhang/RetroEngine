import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/resource_fields.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「搜刮选项」的勾选网格：固定三栏、紧凑排布。
///
/// 11 个字段三栏只需 4 行，一屏就能看全，不必长时间下拉。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> warmUp(WidgetTester tester) async {
    // 背景动效常驻，pumpAndSettle 等不到静止。
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> openScrapeOptions(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: SettingsScreen(onLibraryChanged: (_) {}),
      ),
    );
    await warmUp(tester);

    await tester.ensureVisible(find.text('搜刮与翻译').last);
    await tester.pump();
    await tester.tap(find.text('搜刮与翻译').last);
    await warmUp(tester);

    // 卡片默认折叠，展开后才渲染勾选网格。
    await tester.ensureVisible(find.text('搜刮选项'));
    await tester.pump();
    await tester.tap(find.text('搜刮选项'));
    await warmUp(tester);
    expect(tester.takeException(), isNull);
  }

  String label(int index) => ResourceFields.labelOf(ResourceFields.all[index]);

  testWidgets('宽卡片下勾选项三栏排布', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await openScrapeOptions(tester);

    final Rect first = tester.getRect(find.text(label(0)));
    final Rect second = tester.getRect(find.text(label(1)));
    final Rect third = tester.getRect(find.text(label(2)));
    final Rect fourth = tester.getRect(find.text(label(3)));
    // 前三项同一行、依次右移；第四项换到下一行。
    expect((first.top - second.top).abs(), lessThan(1));
    expect((first.top - third.top).abs(), lessThan(1));
    expect(second.left, greaterThan(first.left));
    expect(third.left, greaterThan(second.left));
    expect(fourth.top, greaterThan(first.top));
  });

  testWidgets('窄屏下仍保持三栏且紧凑不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await openScrapeOptions(tester);

    final Rect first = tester.getRect(find.text(label(0)));
    final Rect second = tester.getRect(find.text(label(1)));
    final Rect third = tester.getRect(find.text(label(2)));
    expect((first.top - second.top).abs(), lessThan(1));
    expect((first.top - third.top).abs(), lessThan(1));
    expect(second.left, greaterThan(first.left));
    expect(third.left, greaterThan(second.left));
    // 换成图标后每行只有 20 上下，比以前 30+ 的 Checkbox 行更紧凑。
    expect(first.height, lessThanOrEqualTo(22));
    expect(tester.takeException(), isNull);
  });
}