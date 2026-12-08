import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  testWidgets('网格卡片是正方形，文字叠在封面内侧底部', (tester) async {
    await pumpLibrary(tester);

    final card = find.byType(GameGridCard).first;
    final size = tester.getSize(card);
    // 文字移进封面内侧后不再额外占高度，卡片本身就是正方形。
    expect(size.height, closeTo(size.width, 1.0));

    final cardRect = tester.getRect(card);
    final texts = find.descendant(of: card, matching: find.byType(Text));
    expect(texts, findsWidgets);
    // 卡片聚焦时左上角会浮出「3 / 8」编号角标，它不属于标题文字。
    final indexPill = RegExp(r'^\d+\s*/\s*\d+$');
    for (final element in texts.evaluate()) {
      final widget = element.widget as Text;
      if (indexPill.hasMatch(widget.data ?? '')) continue;
      final textRect = tester.getRect(find.byWidget(widget));
      expect(
        cardRect.contains(textRect.center),
        isTrue,
        reason: '卡片文字应落在封面内部，而不是封面下方',
      );
      expect(
        textRect.center.dy,
        greaterThan(cardRect.center.dy),
        reason: '卡片文字应叠在封面下半部分',
      );
    }
  });

  testWidgets('横屏一屏能放下两行卡片', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{'grid_columns': 6});
    await pumpLibrary(tester);
    tester.view.physicalSize = const Size(1280, 720);
    await warmUp(tester);

    final cards = find.byType(GameGridCard);
    final firstTop = tester.getRect(cards.at(0)).top;

    // 找出与首个卡片不同行的第一个卡片，它的底边必须落在首屏内。
    Rect? nextRow;
    for (final element in cards.evaluate()) {
      final rect = tester.getRect(
        find.byElementPredicate((candidate) => candidate == element),
      );
      if (rect.top > firstTop + 1) {
        nextRow = rect;
        break;
      }
    }
    expect(nextRow, isNotNull, reason: '应该至少排到第二行');
    expect(
      nextRow!.bottom,
      lessThanOrEqualTo(tester.view.physicalSize.height),
      reason: '第二行要完整显示在首屏内',
    );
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

  testWidgets('主界面连按两次 B 退出应用，中间按其它键则取消', (tester) async {
    final exits = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits.add(call);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await pumpLibrary(tester);

    Future<void> pressB() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
      await tester.pump(const Duration(milliseconds: 60));
    }

    // 第一次：只弹提示，不退出。
    await pressB();
    expect(find.text('再按一次 B 键退出应用'), findsOneWidget);
    expect(exits, isEmpty, reason: '第一次按 B 只提醒，不能直接结束应用');

    // 中间按了别的键：预备状态取消，再按 B 仍然只是提醒。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('再按一次 B 键退出应用'), findsNothing);
    await pressB();
    expect(exits, isEmpty, reason: '中间按过其它键后不应再算连按');

    // 连按第二次：真正结束 Activity。
    await pressB();
    expect(exits, hasLength(1), reason: '连按两次 B 应调用 SystemNavigator.pop');
  });
}
