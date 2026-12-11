import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/library.dart';
import 'package:retroengine/screens/edit_workspace.dart';

/// 编辑视图游戏卡片列的初始定位。
///
/// 回归点：冷启动或从展示视图切回编辑视图时，媒体资源区能显示选中
/// 游戏的信息，但卡片列仍停在列表顶部，用户看不到选中的卡片。
/// 卡片列在左侧窄栏（宽度约 140），按 dx 区分卡片列与信息列中的同名文本。
List<Finder> columnMatches(WidgetTester tester, String name) {
  final matches = <Finder>[];
  for (final element in find.text(name).evaluate()) {
    final finder = find.byWidget(element.widget);
    if (tester.getTopLeft(finder).dx < 200) matches.add(finder);
  }
  return matches;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpWorkspace(WidgetTester tester, String? initialGameKey) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final games = List<GameEntry>.generate(
      15,
      (i) => GameEntry(name: '测试游戏 $i', file: 'game-$i.zip'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditWorkspace(
            platform: PlatformLibrary(
              directory: '/tmp/nes',
              platform: 'nes',
              games: games,
            ),
            initialGameKey: initialGameKey,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('切回编辑视图时卡片列滚动到选中游戏', (WidgetTester tester) async {
    await pumpWorkspace(tester, 'game-11.zip');
    expect(tester.takeException(), isNull);
    // 懒加载列表：选中的卡片被构建出来即说明已滚动到位。
    final inCardColumn = columnMatches(tester, '测试游戏 11');
    expect(inCardColumn, isNotEmpty, reason: '选中卡片不在左侧卡片列可视区内');
    final dy = tester.getCenter(inCardColumn.first).dy;
    // 选中卡片应大致落在视口中部，而不是贴顶或屏幕外。
    expect(dy, greaterThan(250));
    expect(dy, lessThan(700));
    // 顶部未选中的卡片应已滚出屏幕。
    expect(
      columnMatches(tester, '测试游戏 0'),
      isEmpty,
      reason: '列表没有滚动，首张卡片仍在卡片列中',
    );
  });

  testWidgets('未指定恢复键时卡片列保持顶部', (WidgetTester tester) async {
    await pumpWorkspace(tester, null);
    expect(tester.takeException(), isNull);
    final firstInColumn = columnMatches(tester, '测试游戏 0');
    expect(firstInColumn, isNotEmpty);
    expect(tester.getCenter(firstInColumn.first).dy, lessThan(300));
  });
}
