import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/models/play_stats.dart';
import 'package:retroengine/screens/game_detail_screen.dart';
import 'package:retroengine/services/dual_screen_service.dart';
import 'package:retroengine/services/playtime_service.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 详情页顶栏：累计时长 / 启动次数 / 最近游玩 / 通关标记必须等高，
/// 且通关标记要直接反映该游戏已保存的通关状态。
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

    // 预置一条「已通关」的统计记录，验证首帧就能读到状态。
    final stats = PlayStats(
      playMs: 3900000,
      playCount: 3,
      lastPlayed: DateTime.now().toIso8601String(),
      gameName: 'Super Mario Advance',
      platform: 'GBA',
      completed: true,
      completedAt: DateTime.now().toIso8601String(),
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      'play_stats': jsonEncode(<String, dynamic>{
        PlaytimeService.gameKeyOf(platform, platform.games.first): stats
            .toJson(),
      }),
    });
    await PlaytimeService.instance.load();
  });

  tearDown(() {
    DualScreenService.instance.active.value = false;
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

  Size sizeOfTooltip(WidgetTester tester, String prefix) {
    final finder = find.byWidgetPredicate(
      (widget) =>
          widget is Tooltip && (widget.message?.startsWith(prefix) ?? false),
    );
    expect(finder, findsOneWidget, reason: '应能找到「$prefix」统计项');
    return tester.getSize(finder);
  }

  testWidgets('顶栏统计项与通关标记等高', (tester) async {
    await pumpDetail(tester);

    for (final prefix in <String>['累计时长', '启动次数', '最近游玩']) {
      expect(
        sizeOfTooltip(tester, prefix).height,
        kDetailHeaderChipHeight,
        reason: '「$prefix」应与通关标记同高',
      );
    }

    // 已通关：图标为实心，并且按钮同样是统一高度。
    final icon = find.byIcon(Icons.emoji_events);
    expect(icon, findsOneWidget, reason: '已通关时应显示实心奖杯');
    final badge = find.ancestor(of: icon, matching: find.byType(Container));
    expect(tester.getSize(badge.first).height, kDetailHeaderChipHeight);
  });

  testWidgets('单屏窄信息栏里启动 / 收藏 / 同步三个图标不溢出', (tester) async {
    // 640×360 这类掌机横屏会把左侧信息栏压到约 170dp：三个按钮必须保持
    // 40×40 的图标方块，而不能按文字宽度撑开（否则横向溢出 20dp 以上）。
    for (final size in <Size>[
      const Size(640, 360),
      const Size(800, 480),
      const Size(1000, 700),
      const Size(360, 640),
    ]) {
      await pumpDetail(tester, size: size);
      expect(tester.takeException(), isNull, reason: '单屏 $size 不应溢出');
      // 图标态不显示文字，但仍要能通过 tooltip 找到三个操作。
      final sizes = <Size>[];
      for (final tip in <String>['开始游戏', '收藏', '同步本游戏存档']) {
        final finder = find.byWidgetPredicate(
          (widget) =>
              widget is Tooltip && (widget.message?.startsWith(tip) ?? false),
        );
        expect(finder, findsOneWidget, reason: '$size 应能找到「$tip」按钮');
        sizes.add(tester.getSize(finder));
      }
      // 图标态：主操作（开始游戏）比收藏 / 同步更高更宽，形成明确的主次
      // 层级；收藏与同步严格等大，否则看起来就是一个大一个小。
      expect(
        sizes[0].height,
        kDetailActionPrimaryHeight,
        reason: '$size 主操作应更高：$sizes',
      );
      expect(sizes[1].height, kDetailActionHeight, reason: '$size：$sizes');
      expect(sizes[2].height, kDetailActionHeight, reason: '$size：$sizes');
      expect(
        sizes[0].width,
        greaterThan(sizes[1].width),
        reason: '$size 主操作应占更宽的一份：$sizes',
      );
      expect(
        sizes[1].width,
        closeTo(sizes[2].width, 0.5),
        reason: '$size 收藏与同步应等宽：$sizes',
      );
      expect(
        find.text('开始游戏'),
        findsNothing,
        reason: '$size 窄信息栏里按钮只显示图标',
      );
    }
  });

  testWidgets('双屏异显时上屏为封面 + 信息，且不再提示媒体在副屏', (tester) async {
    DualScreenService.instance.active.value = true;
    for (final size in <Size>[
      const Size(1000, 700),
      const Size(700, 1000),
      // 掌机横屏：最窄仍然走双栏，用来防止「三按钮 + 封面」挤爆。
      const Size(640, 360),
    ]) {
      await pumpDetail(tester, size: size);
      // 提醒文案已删除：媒体归属由布局本身体现，不再写一行提示占用高度。
      expect(
        find.text('媒体资源正在副屏播放'),
        findsNothing,
        reason: '主屏不应再显示副屏播放提醒（$size）',
      );
      // 右侧信息栏三个按钮等宽且都带文字。
      for (final label in <String>['开始游戏', '收藏', '同步存档']) {
        expect(find.text(label), findsOneWidget, reason: '右栏应有「$label」按钮');
      }
    }

    // 窄屏走 Tab 布局：媒体页照常展示，标签不再标注「副屏」。
    await pumpDetail(tester, size: const Size(520, 900));
    expect(find.textContaining('媒体（'), findsOneWidget);
    expect(find.text('媒体（副屏）'), findsNothing);
  });
}
