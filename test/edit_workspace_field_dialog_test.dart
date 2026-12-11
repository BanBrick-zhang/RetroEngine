import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/library.dart';
import 'package:retroengine/screens/edit_workspace.dart';

/// 基本信息卡片的单字段编辑弹窗。
///
/// 回归点：弹窗底部按钮行曾被直接塞进 `AlertDialog.actions`（由 OverflowBar
/// 排版、不是 Flex）里放 `Spacer`，触发「Incorrect use of ParentDataWidget」，
/// release 包里整块渲染成灰色色块、打开后看不到任何信息。
Future<void> _openField(WidgetTester tester, String label) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1280,
          height: 900,
          child: EditWorkspace(
            platform: PlatformLibrary(
              directory: '/tmp/nes',
              platform: 'nes',
              games: <GameEntry>[
                GameEntry(
                  name: '超级马里奥兄弟',
                  file: 'super-mario-bros.zip',
                  developer: '任天堂',
                  releaseDate: '1985-09-13',
                  sort: '001',
                  description: '经典横版过关游戏。',
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final card = find.text(label, findRichText: true).first;
  await tester.ensureVisible(card);
  await tester.pumpAndSettle();
  await tester.tap(card);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('编辑弹窗正常渲染并回填当前值', (WidgetTester tester) async {
    for (final (label, value) in <(String, String)>[
      ('开发商', '任天堂'),
      ('发售日期', '1985-09-13'),
      ('平台排序', '001'),
      ('简介', '经典横版过关游戏。'),
    ]) {
      await _openField(tester, label);
      expect(tester.takeException(), isNull, reason: '打开「$label」编辑弹窗报错');
      expect(find.text('编辑$label'), findsOneWidget);
      final field = find.byType(TextField);
      expect(field, findsOneWidget, reason: '「$label」弹窗没有输入框');
      expect(
        tester.widget<TextField>(field).controller?.text,
        value,
        reason: '「$label」弹窗未回填当前值',
      );
      expect(find.text('取消'), findsOneWidget);
      expect(find.text('保存'), findsOneWidget);
      // 再打开一次，确认弹窗可重复弹出（异常会残留破坏后续帧）。
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('简介弹窗翻译按钮在左侧且与取消/保存同行', (WidgetTester tester) async {
    await _openField(tester, '简介');
    expect(find.text('翻译'), findsOneWidget);
    final translateDx = tester.getTopLeft(find.text('翻译')).dx;
    final cancelDx = tester.getTopLeft(find.text('取消')).dx;
    final saveDx = tester.getTopLeft(find.text('保存')).dx;
    expect(translateDx, lessThan(cancelDx));
    expect(cancelDx, lessThan(saveDx));
    expect(
      tester.getTopRight(find.text('保存')).dx,
      lessThanOrEqualTo(
        tester.view.physicalSize.width / tester.view.devicePixelRatio,
      ),
    );
  });

  testWidgets('游戏名称卡片打开编辑弹窗并回填名称', (WidgetTester tester) async {
    await _openField(tester, '游戏名称');
    expect(tester.takeException(), isNull);
    expect(find.text('编辑游戏名称'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '超级马里奥兄弟',
    );
  });
}
