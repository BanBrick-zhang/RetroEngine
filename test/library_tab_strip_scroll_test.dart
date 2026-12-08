import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 顶部标签条必须始终跟着「当前选中的标签」横向滚动。
///
/// 回归的 bug：从最后一个平台标签继续按 R1 绕回「最近游玩 / 收藏 / 应用」时，
/// 标签条停在最右端不动，选中的标签跑到屏幕外——因为只给平台标签建了定位键，
/// 分类标签没有落点，`ensureVisible` 无处可去直接返回。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  // 足够多的平台，保证标签条一定溢出（不溢出就测不出「跟随滚动」）。
  const platforms = <String>[
    'GBA',
    'GBC',
    'GB',
    'NES',
    'SNES',
    'N64',
    'MD',
    'PS1',
    'PSP',
    'SFC',
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retro_tab_strip_');
    for (final name in platforms) {
      final dir = Directory(p.join(root.path, name))
        ..createSync(recursive: true);
      for (var i = 0; i < 3; i++) {
        File(p.join(dir.path, 'Game$i.$name')).writeAsStringSync('rom');
      }
    }
    LibraryController.instance.clear();
  });

  tearDown(() {
    LibraryController.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  testWidgets('L/R 切换标签时会把选中的标签滚进可视区域（含首尾绕回）', (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: LibraryScreen(libraryPath: root.path, onReload: () {}),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    Finder strip() => find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(Scrollable),
    );

    /// 标签条里所有标签（按显示顺序），以及当前选中的那一个。
    List<GlassChip> chips() => tester
        .widgetList<GlassChip>(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byWidgetPredicate((widget) => widget is GlassChip),
          ),
        )
        .toList();

    int selectedIndex() {
      final list = chips();
      final index = list.indexWhere((chip) => chip.selected);
      expect(index, isNonNegative, reason: '标签条里必须有且只有一个选中标签');
      return index;
    }

    double offset() =>
        tester.state<ScrollableState>(strip().first).position.pixels;

    /// 选中标签必须完整落在标签条的可视区域里。
    void expectSelectedVisible(String reason) {
      final index = selectedIndex();
      final chip = tester.getRect(
        find
            .descendant(
              of: find.byType(AppBar),
              matching: find.byWidgetPredicate(
                (widget) => widget is GlassChip && widget.selected,
              ),
            )
            .first,
      );
      final view = tester.getRect(strip().first);
      expect(
        chip.left >= view.left - 1 && chip.right <= view.right + 1,
        isTrue,
        reason: '$reason：选中的第 $index 个标签 $chip 不在可视区 $view 内',
      );
    }

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      // 滚动是 240ms 的动画，等它跑完再断言。
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    expect(chips().length, greaterThan(3), reason: '夹具应产生多个平台标签');
    expectSelectedVisible('启动时');

    // 逐个标签按 R1 走一整圈：每一次都必须把选中标签滚进可视区。
    final total = chips().length;
    for (var step = 1; step <= total + 2; step++) {
      await press(LogicalKeyboardKey.gameButtonRight1);
      expectSelectedVisible('第 $step 次 R1 之后');
    }

    // 走到最后一个标签，再按一次 R1：绕回第一个标签（最近游玩），
    // 标签条必须从最右端滚回左端。
    var guard = 0;
    while (selectedIndex() != chips().length - 1 && guard++ < total + 2) {
      await press(LogicalKeyboardKey.gameButtonRight1);
    }
    expect(selectedIndex(), chips().length - 1, reason: '应停在最后一个标签');
    expect(offset(), greaterThan(0), reason: '最后一个标签需要滚动才可见');

    await press(LogicalKeyboardKey.gameButtonRight1);
    expect(selectedIndex(), 0, reason: '最后一个标签之后应绕回第一个标签');
    expectSelectedVisible('从最后一个标签绕回第一个标签');
    expect(offset(), 0, reason: '绕回第一个标签后标签条应回到最左端');

    // 反向：从第一个标签按 L1 绕回最后一个标签，同样要跟随滚动。
    await press(LogicalKeyboardKey.gameButtonLeft1);
    expect(selectedIndex(), chips().length - 1, reason: '第一个标签之前应绕回最后一个标签');
    expectSelectedVisible('从第一个标签绕回最后一个标签');
    expect(offset(), greaterThan(0), reason: '绕回最后一个标签后标签条应滚到右端');
  });
}