import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/resource_fields.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「搜刮选项」的勾选网格：宽卡片两列、窄屏单列。
///
/// 字段较多，单列时一屏只看到几个勾选项，需要长时间下拉。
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

  testWidgets('宽卡片下勾选项双列排布', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await openScrapeOptions(tester);

    final Rect first = tester.getRect(find.text(label(0)));
    final Rect second = tester.getRect(find.text(label(1)));
    // 同一行：顶端对齐；第二列在第一列右侧。
    expect((first.top - second.top).abs(), lessThan(1));
    expect(second.left, greaterThan(first.left));
  });

  testWidgets('窄屏下勾选项单列排布', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await openScrapeOptions(tester);

    final Rect first = tester.getRect(find.text(label(0)));
    final Rect second = tester.getRect(find.text(label(1)));
    // 单列：左端对齐，第二个在第一行下方。
    expect((first.left - second.left).abs(), lessThan(1));
    expect(second.top, greaterThan(first.top));
  });
}