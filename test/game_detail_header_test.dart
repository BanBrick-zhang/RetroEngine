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

  testWidgets('双屏异显时主屏只保留左侧信息栏', (tester) async {
    DualScreenService.instance.active.value = true;
    for (final size in <Size>[const Size(1000, 700), const Size(700, 1000)]) {
      await pumpDetail(tester, size: size);
      expect(
        find.text('媒体资源正在副屏播放'),
        findsOneWidget,
        reason: '主屏不应重复展示媒体（$size）',
      );
      expect(find.text('暂无媒体资源'), findsNothing);
    }

    // 窄屏走 Tab 布局：媒体页同样让位给副屏。
    await pumpDetail(tester, size: const Size(520, 900));
    expect(find.text('媒体（副屏）'), findsOneWidget);
    expect(find.textContaining('媒体（0）'), findsNothing);
  });
}
