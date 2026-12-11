import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/screens/game_detail_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 详情页顶栏与操作行：溢出菜单等高；收藏 / 搜刮入口已移除，各尺寸下不溢出。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late PlatformLibrary platform;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('retroengine_header_');
    final dir = Directory(p.join(root.path, 'GBA'))..createSync();
    File(p.join(dir.path, 'Mario.gba')).writeAsStringSync('rom');
    platform = PlatformLibrary(
      directory: dir.path,
      platform: 'GBA',
      games: <GameEntry>[
        GameEntry(name: 'Super Mario Advance', file: 'Mario.gba'),
      ],
    );

    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> pumpDetail(
    WidgetTester tester, {
    Size size = const Size(1000, 700),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: GameDetailScreen(platform: platform, game: platform.games.first),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('顶栏溢出菜单与标题行等高', (tester) async {
    await pumpDetail(tester);

    final icon = find.byIcon(Icons.more_vert_rounded);
    expect(icon, findsOneWidget, reason: '低频操作应收进溢出菜单');
    final chip = find.ancestor(of: icon, matching: find.byType(InkWell));
    expect(
      tester.getSize(chip.first).height,
      kDetailHeaderChipHeight,
      reason: '溢出菜单应与标题行等高',
    );
    // 启动 / 云同步 / 通关标记都已移除。
    expect(find.text('开始游戏'), findsNothing);
    expect(find.byIcon(Icons.emoji_events), findsNothing);
  });

  testWidgets('收藏 / 搜刮按钮已从详情页移除，各尺寸下都不溢出', (tester) async {
    // 640×360 这类掌机横屏会把左侧信息栏压到约 170dp：删掉整行操作按钮后
    // 信息栏只剩展示内容，任何尺寸都不应溢出。
    for (final size in <Size>[
      const Size(640, 360),
      const Size(800, 480),
      const Size(1000, 700),
      const Size(360, 640),
    ]) {
      await pumpDetail(tester, size: size);
      expect(tester.takeException(), isNull, reason: '单屏 $size 不应溢出');
      // 需求：详情页只做展示，收藏与搜刮入口整行移除
      // （改动统一走右上角「更多 → 编辑游戏」）。
      expect(
        find.byIcon(Icons.favorite_border_rounded),
        findsNothing,
        reason: '$size 不应再有收藏按钮',
      );
      expect(
        find.byIcon(Icons.favorite_rounded),
        findsNothing,
        reason: '$size 不应再有已收藏按钮',
      );
      expect(
        find.byIcon(Icons.image_search_outlined),
        findsNothing,
        reason: '$size 不应再有搜刮按钮',
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Tooltip &&
              (widget.message == '收藏' ||
                  widget.message == '取消收藏' ||
                  (widget.message?.contains('编辑并搜刮') ?? false)),
        ),
        findsNothing,
        reason: '$size 不应再有收藏 / 搜刮的提示气泡',
      );
      expect(find.text('同步存档'), findsNothing, reason: '$size 不应再有云同步按钮');
    }
  });
}
