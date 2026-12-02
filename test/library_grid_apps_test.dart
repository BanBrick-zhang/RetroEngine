import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/screens/library_screen.dart';
import 'package:retroengine/services/library_controller.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/library/game_card.dart';
import 'package:retroengine/widgets/library_carousel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 网格视图尺寸（正方形封面 + 每行数量）与「已安装应用」分类。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retroengine_grid_apps_test_');
    final dir = Directory(p.join(root.path, 'GBA'))
      ..createSync(recursive: true);
    for (var i = 0; i < 8; i++) {
      File(p.join(dir.path, 'Game$i.gba')).writeAsStringSync('rom');
    }
    LibraryController.instance.clear();
  });

  tearDown(() {
    LibraryController.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Widget wrap(Widget child) => MaterialApp(
    theme: AppTheme.theme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
    home: child,
  );

  /// 背景动效常驻，pumpAndSettle 等不到静止，用固定帧数推进布局。
  Future<void> warmUp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> pumpLibrary(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(LibraryScreen(libraryPath: root.path, onReload: () {})),
    );
    await warmUp(tester);
    // 扫描依赖真实文件 IO：fake async 下页面会停在 loading，
    // 必须在 runAsync 里完成一次真实扫描，再等控制器推送新快照。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await LibraryController.instance.load(path: root.path);
    });
    await warmUp(tester);
  }

  testWidgets('网格封面为正方形：卡片高度 = 封面宽度 + 文本区', (tester) async {
    await pumpLibrary(tester);

    final size = tester.getSize(find.byType(GameGridCard).first);
    // 卡片左右内边距各 8，封面区宽度为 卡片宽 - 16；正方形封面即等高，
    // 再加上固定 54 的文字区，就是整张卡片的高度。
    expect(size.height - (size.width - 16), closeTo(54, 1.0));
  });

  testWidgets('设置每行 4 张后同一行只排 4 个卡片', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{'grid_columns': 4});
    await pumpLibrary(tester);

    final cards = find.byType(GameGridCard);
    expect(cards, findsWidgets);
    final firstTop = tester.getTopLeft(cards.at(0)).dy;
    final fourthTop = tester.getTopLeft(cards.at(3)).dy;
    final fifthTop = tester.getTopLeft(cards.at(4)).dy;
    expect(fourthTop, closeTo(firstTop, 0.5));
    expect(fifthTop, greaterThan(firstTop));
  });

  testWidgets('顶部「应用」分类可进入，无可启动应用时显示空态', (tester) async {
    await pumpLibrary(tester);

    final chip = find.textContaining('应用 (');
    expect(chip, findsOneWidget);
    await tester.tap(chip);
    await warmUp(tester);

    expect(find.text('没有找到可启动的应用'), findsOneWidget);
  });

  testWidgets('轮播视图切换分类后只保留一个轮播，且能回到平台', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'library_view_mode': 'carousel',
    });
    await pumpLibrary(tester);

    expect(find.byType(LibraryCarousel), findsOneWidget);

    // 切换分类为瞬时替换（不做交叉淡入），画面上不会同时叠着两个轮播。
    await tester.tap(find.textContaining('收藏 ('));
    await warmUp(tester);
    expect(find.byType(LibraryCarousel), findsNothing);
    expect(find.text('还没有收藏游戏'), findsOneWidget);

    await tester.tap(find.textContaining('GBA ('));
    await warmUp(tester);
    expect(find.byType(LibraryCarousel), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置关闭后顶部不再显示「应用」分类', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'show_apps_category': false,
    });
    await pumpLibrary(tester);

    expect(find.textContaining('应用 ('), findsNothing);
  });
}