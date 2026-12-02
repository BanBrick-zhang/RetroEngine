import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/library.dart';
import 'package:retroengine/widgets/game_edit_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 编辑弹窗的分组布局：宽屏两列（左：信息/启动/封面，右：详情/资源），
/// 窄屏按「信息 → 启动 → 详情 → 封面 → 资源」单列排列。
void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  Future<void> pumpDialog(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final Directory dir = Directory.systemTemp.createTempSync('edit_layout_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final PlatformLibrary platform =
        PlatformLibrary(directory: dir.path, platform: 'GBA');
    final GameEntry game = GameEntry(
      name: '测试游戏',
      file: 'roms/game.gba',
      description: '一段很长的简介。' * 40,
      developer: 'Nintendo',
      releaseDate: '2001-03-21',
    );
    platform.games.add(game);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => GameEditDialog.show(
                  context,
                  platform: platform,
                  game: game,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('宽屏双列：左右卡片等宽且顶端对齐', (tester) async {
    await pumpDialog(tester, const Size(1100, 800));
    expect(tester.takeException(), isNull);

    final Rect leftTitle = tester.getRect(find.text('基本信息'));
    final Rect rightTitle = tester.getRect(find.text('详情信息'));
    expect(leftTitle.left, lessThan(rightTitle.left));
    expect(leftTitle.top, rightTitle.top);

    final Rect leftCard = tester.getRect(
      find
          .ancestor(
            of: find.text('基本信息'),
            matching: find.byType(Container),
          )
          .last,
    );
    final Rect rightCard = tester.getRect(
      find
          .ancestor(
            of: find.text('详情信息'),
            matching: find.byType(Container),
          )
          .last,
    );
    expect((leftCard.width - rightCard.width).abs(), lessThan(2));
  });

  testWidgets('窄屏单列：分组卡片依次排列且不溢出', (tester) async {
    await pumpDialog(tester, const Size(400, 720));
    expect(tester.takeException(), isNull);

    final List<String> titles = <String>[
      '基本信息',
      '启动设置',
      '详情信息',
      '封面与视频',
      '其它媒体资源',
    ];
    double lastTop = -1;
    double? columnLeft;
    for (final String title in titles) {
      final Rect rect = tester.getRect(find.text(title));
      expect(rect.top, greaterThan(lastTop), reason: '$title 应在上一个分组之下');
      lastTop = rect.top;
      columnLeft ??= rect.left;
      expect(rect.left, moreOrLessEquals(columnLeft, epsilon: 1),
          reason: '$title 与其它分组左对齐');
    }
  });
}