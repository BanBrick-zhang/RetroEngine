import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/decoded_file_image.dart';
import 'package:retroengine/widgets/library/game_card.dart';

/// 网格卡片只保留四项信息：游玩时长（右上）、游戏名 / 开发商 / 发售日期
/// （叠在封面内侧底部），封面按 cover 裁切填满整个正方形卡片。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late PlatformLibrary platform;

  setUp(() {
    root = Directory.systemTemp.createTempSync('retroengine_card_test_');
    final dir = Directory(p.join(root.path, 'GBA'))..createSync();
    File(p.join(dir.path, 'Mario.gba')).writeAsStringSync('rom');
    platform = PlatformLibrary(
      directory: dir.path,
      platform: 'GBA',
      games: [
        GameEntry(
          name: 'Super Mario Advance',
          file: 'Mario.gba',
          developer: 'Nintendo',
          releaseDate: '2001-03-21',
        ),
      ],
    );
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> pumpCard(WidgetTester tester, {String? coverPath}) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: Scaffold(
          body: GridView.count(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1,
            children: [
              GameGridCard(
                platform: platform,
                game: platform.games.first,
                coverPath: coverPath,
                playSeconds: 3720,
                onTap: () {},
                onFocusChange: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('游戏名与开发商 · 发售日期叠在封面内侧底部', (tester) async {
    await pumpCard(tester);

    final Finder name = find.text('Super Mario Advance');
    final Finder meta = find.text('Nintendo · 2001-03-21');
    expect(name, findsOneWidget);
    expect(meta, findsOneWidget);

    final Rect card = tester.getRect(find.byType(GameGridCard));
    final Rect nameRect = tester.getRect(name);
    final Rect metaRect = tester.getRect(meta);

    // 文字整体落在卡片内部（封面之上），而不是卡片下方的独立文字区。
    expect(card.contains(nameRect.center), isTrue);
    expect(card.contains(metaRect.center), isTrue);
    expect(nameRect.bottom, lessThanOrEqualTo(card.bottom));
    expect(metaRect.bottom, lessThanOrEqualTo(card.bottom));

    // 纵向顺序：游戏名在上，元信息在下，且都靠底部。
    expect(nameRect.top, lessThan(metaRect.top));
    expect(nameRect.top, greaterThan(card.center.dy));

    // 左对齐排布（同一左边界）。
    expect(nameRect.left, closeTo(metaRect.left, 0.5));
  });

  testWidgets('游玩时长固定在封面右上角', (tester) async {
    await pumpCard(tester);
    expect(find.byType(PlaytimePill), findsOneWidget);

    final Rect card = tester.getRect(find.byType(GameGridCard));
    final Rect pill = tester.getRect(find.byType(PlaytimePill));
    expect(pill.center.dy, lessThan(card.center.dy));
    expect(pill.center.dx, greaterThan(card.center.dx));
  });

  testWidgets('不再显示收藏角标与待搜刮角标', (tester) async {
    await pumpCard(tester);
    expect(find.text('待搜刮'), findsNothing);
    expect(find.byIcon(Icons.favorite), findsNothing);
    expect(find.byIcon(Icons.favorite_border), findsNothing);
  });

  testWidgets('没有开发商 / 发售日期时封面与标题位置和有信息的卡片一致', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final bare = GameEntry(name: 'Bare Game', file: 'Mario.gba');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: Scaffold(
          body: GridView.count(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1,
            children: [
              GameGridCard(
                platform: platform,
                game: platform.games.first,
                coverPath: null,
                playSeconds: 0,
                onTap: () {},
                onFocusChange: (_) {},
              ),
              GameGridCard(
                platform: platform,
                game: bare,
                coverPath: null,
                playSeconds: 0,
                onTap: () {},
                onFocusChange: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // 两列同宽，因此标题与封面区的纵向位置、高度必须完全一致：
    // 信息为空的卡片也要为「开发商 · 发售日期」留一行空白。
    final Rect withMeta = tester.getRect(find.text('Super Mario Advance'));
    final Rect without = tester.getRect(find.text('Bare Game'));
    expect(without.top, closeTo(withMeta.top, 0.5));
    expect(without.height, closeTo(withMeta.height, 0.5));
  });

  testWidgets('封面按 cover 裁切填满封面区', (tester) async {
    final String cover = p.join(root.path, 'GBA', 'cover.png');
    File(cover).writeAsStringSync('not-a-real-png');
    await pumpCard(tester, coverPath: cover);
    await tester.pump();

    final Finder image = find.byType(DecodedFileImage);
    expect(image, findsOneWidget);
    expect(tester.widget<DecodedFileImage>(image).fit, BoxFit.cover);
  });
}
