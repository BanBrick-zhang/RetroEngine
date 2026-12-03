import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/theme.dart';

/// 轮播背景跟随：中间卡片的同人图 > 用户背景图 > 默认背景。
void main() {
  // 1×1 的合法 PNG，用来让图片真正解码成功。
  const png =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/'
      'q842iQAAAABJRU5ErkJggg==';

  late Directory tempDir;
  late String imagePath;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('carousel_backdrop');
    imagePath = '${tempDir.path}/fanart.png';
    await File(imagePath).writeAsBytes(base64Decode(png));
  });

  tearDownAll(() async {
    await tempDir.delete(recursive: true);
  });

  setUp(() {
    AppTheme.carouselBackdrop.value = null;
    AppTheme.carouselBackdropFollow.value = true;
    AppTheme.backgroundImage.value = null;
    AppTheme.detailBlur.value = 60;
  });

  Future<void> pumpBackdrop(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AppTheme.mainBackdrop(child: const Text('内容'))),
      ),
    );
    // 背景动画是常驻的，用 pump 而不是 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('没有轮播同人图时使用默认背景', (tester) async {
    await pumpBackdrop(tester);
    expect(find.byType(GlassBackdrop), findsOneWidget);
    expect(find.text('内容'), findsOneWidget);
  });

  testWidgets('轮播选中带同人图的游戏后换成图片背景', (tester) async {
    await pumpBackdrop(tester);
    expect(find.byType(GlassBackdrop), findsOneWidget);

    AppTheme.carouselBackdrop.value = imagePath;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(GlassBackdrop), findsNothing);
    expect(find.text('内容'), findsOneWidget);
  });

  testWidgets('同人图文件缺失时回落到默认背景', (tester) async {
    AppTheme.carouselBackdrop.value = '${tempDir.path}/missing.png';
    await pumpBackdrop(tester);
    expect(find.byType(GlassBackdrop), findsOneWidget);
  });

  testWidgets('清除轮播背景后回到用户设置的背景图', (tester) async {
    AppTheme.backgroundImage.value = imagePath;
    AppTheme.carouselBackdrop.value = imagePath;
    await pumpBackdrop(tester);
    expect(find.byType(GlassBackdrop), findsNothing);

    // 切到网格视图 / 搜索结果时上层会清空轮播背景。
    AppTheme.carouselBackdrop.value = null;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 仍然有用户背景图，所以不会退回默认背景。
    expect(find.byType(GlassBackdrop), findsNothing);
  });

  testWidgets('换背景只替换背景层，内容层状态不被重建', (tester) async {
    // 曾经的实现按背景类型返回不同根节点（GlassBackdrop / 图片背景），
    // 两者类型不同会让整棵内容子树被卸载重挂：轮播切到有同人图的卡片时
    // 表现为「闪一下、翻页被打回原位」。这里用带计数的子组件守住这一点。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AppTheme.mainBackdrop(child: const _Counter())),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('加一'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    AppTheme.carouselBackdrop.value = imagePath;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(GlassBackdrop), findsNothing);
    expect(find.text('1'), findsOneWidget, reason: '内容层 State 被保留');
  });

  testWidgets('关闭「背景随卡片同人图变化」后不再使用同人图', (tester) async {
    AppTheme.carouselBackdropFollow.value = false;
    AppTheme.carouselBackdrop.value = imagePath;
    await pumpBackdrop(tester);
    expect(find.byType(GlassBackdrop), findsOneWidget);

    // 重新打开开关，同样的同人图立即生效，无需重进页面。
    AppTheme.carouselBackdropFollow.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(GlassBackdrop), findsNothing);
  });

  test('详情页背景模糊度与主背景共用同一套百分比换算', () {
    expect(AppTheme.detailBlurSigma(0), 0);
    expect(AppTheme.detailBlurSigma(60), closeTo(18, 0.001));
    expect(AppTheme.detailBlurSigma(100), closeTo(30, 0.001));
    // 超出范围按上限截断。
    expect(AppTheme.detailBlurSigma(140), closeTo(30, 0.001));
  });
}

/// 用来验证「换背景时内容层不被重建」的计数组件。
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _value = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text('$_value'),
        TextButton(
          onPressed: () => setState(() => _value++),
          child: const Text('加一'),
        ),
      ],
    );
  }
}
