import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/library_carousel.dart';

/// 轮播要同时服务「单平台」与「最近游玩 / 收藏」两类视图，
/// 因此必须能混排不同平台的游戏条目。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late PlatformLibrary gba;
  late PlatformLibrary gbc;

  setUp(() {
    root = Directory.systemTemp.createTempSync('retroengine_carousel_test_');
    final gbaDir = Directory(p.join(root.path, 'GBA'))..createSync();
    final gbcDir = Directory(p.join(root.path, 'GBC'))..createSync();
    File(p.join(gbaDir.path, 'Mario.gba')).writeAsStringSync('rom');
    File(p.join(gbcDir.path, 'Zelda.gbc')).writeAsStringSync('rom');
    gba = PlatformLibrary(
      directory: gbaDir.path,
      platform: 'GBA',
      games: [GameEntry(name: 'Mario', file: 'Mario.gba')],
    );
    gbc = PlatformLibrary(
      directory: gbcDir.path,
      platform: 'GBC',
      games: [GameEntry(name: 'Zelda', file: 'Zelda.gbc')],
    );
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> pumpCarousel(
    WidgetTester tester,
    LibraryCarouselController controller, {
    ValueChanged<int>? onOverflow,
    int initialIndex = 0,
  }) async {
    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: Scaffold(
          body: LibraryCarousel(
            entries: <CarouselEntry>[
              CarouselEntry(platform: gba, game: gba.games.first),
              CarouselEntry(platform: gbc, game: gbc.games.first),
            ],
            controller: controller,
            onOpen: (_) {},
            onOverflow: onOverflow,
            initialIndex: initialIndex,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('跨平台条目可以混排在同一轮播里', (tester) async {
    final controller = LibraryCarouselController();
    await pumpCarousel(tester, controller);

    expect(tester.takeException(), isNull);
    expect(find.text('Mario'), findsWidgets);
    expect(find.text('Zelda'), findsWidgets);
    expect(controller.isAttached, isTrue);
    expect(controller.index, 0);
  });

  testWidgets('外部控制器可以翻页，并在端点处停住', (tester) async {
    final controller = LibraryCarouselController();
    await pumpCarousel(tester, controller);

    controller.jump(1);
    await tester.pumpAndSettle();
    expect(controller.index, 1);

    // 已经是最后一页，继续向后翻应保持不动，而不是越界。
    controller.jump(1);
    await tester.pumpAndSettle();
    expect(controller.index, 1);
  });

  testWidgets('首 / 尾页继续翻页时通知上层切换标签', (tester) async {
    final controller = LibraryCarouselController();
    final overflows = <int>[];
    await pumpCarousel(tester, controller, onOverflow: overflows.add);

    controller.jump(-1);
    await tester.pumpAndSettle();
    expect(controller.index, 0);
    expect(overflows, <int>[-1]);

    // 移到末页后继续向后翻。
    controller.jump(1);
    await tester.pumpAndSettle();
    controller.jump(1);
    await tester.pumpAndSettle();
    expect(controller.index, 1);
    expect(overflows, <int>[-1, 1]);
  });

  testWidgets('initialIndex 可以让轮播从末页开始', (tester) async {
    final controller = LibraryCarouselController();
    await pumpCarousel(tester, controller, initialIndex: 1);

    expect(controller.index, 1);
  });

  testWidgets('没有开发商 / 发售日期时游戏名位置与有信息时一致', (tester) async {
    final withMeta = PlatformLibrary(
      directory: gba.directory,
      platform: 'GBA',
      games: [
        GameEntry(
          name: 'Mario',
          file: 'Mario.gba',
          developer: 'Nintendo',
          releaseDate: '2001-03-21',
        ),
      ],
    );
    final withoutMeta = PlatformLibrary(
      directory: gbc.directory,
      platform: 'GBC',
      games: [GameEntry(name: 'Zelda', file: 'Zelda.gbc')],
    );

    Future<Rect> pumpSingle(PlatformLibrary platform, String name) async {
      tester.view.physicalSize = const Size(420, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.theme,
          home: Scaffold(
            body: LibraryCarousel(
              entries: <CarouselEntry>[
                CarouselEntry(platform: platform, game: platform.games.first),
              ],
              controller: LibraryCarouselController(),
              onOpen: (_) {},
              onOverflow: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getRect(find.text(name));
    }

    final Rect metaName = await pumpSingle(withMeta, 'Mario');
    final Rect bareName = await pumpSingle(withoutMeta, 'Zelda');

    // 信息行始终占位（没有内容时是一行空白），两种卡片的游戏名必须严格对齐。
    expect(bareName.top, closeTo(metaName.top, 0.5));
    expect(bareName.bottom, closeTo(metaName.bottom, 0.5));
  });
}
