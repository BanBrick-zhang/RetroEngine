import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/side_menu.dart';

/// 「选项」菜单的面板必须是实心底色。
///
/// 之前用「半透明底色 + BackdropFilter 模糊」，库页顶部的分类标签会
/// 透过来，在 RetroEngine 标题下方形成两条色带，看起来像多余的下划线。
void main() {
  testWidgets('选项菜单面板使用实心底色，不透出背后内容', (tester) async {
    final GlobalKey boundaryKey = GlobalKey();

    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                const Positioned.fill(
                  child: ColoredBox(color: Color(0xFFFFF000)),
                ),
                Center(
                  child: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showSideMenu(
                        context,
                        actions: const <SideMenuAction>[
                          SideMenuAction(
                            id: 'scrape',
                            label: '搜刮全库',
                            subtitle: '自动补全封面与简介',
                            icon: Icons.download_outlined,
                          ),
                          SideMenuAction(
                            id: 'rename',
                            label: '平台管理',
                            subtitle: '重命名、排序、添加平台',
                            icon: Icons.tune,
                          ),
                        ],
                      ),
                      child: const Text('打开菜单'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开菜单'));
    await tester.pumpAndSettle();

    expect(find.text('RetroEngine'), findsOneWidget);

    final Finder panel = find
        .ancestor(
          of: find.text('RetroEngine'),
          matching: find.byType(ClipRRect),
        )
        .first;
    final Rect rect = tester.getRect(panel);

    late Uint8List pixels;
    late int width;
    await tester.runAsync(() async {
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage();
      width = image.width;
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      pixels = data!.buffer.asUint8List();
    });

    // 面板底色占绝对多数：只要底色是半透明的，混合后的像素就会偏离
    // AppTheme.surface，比例会明显下降。
    final double ratio = _solidRatio(pixels, width, rect, AppTheme.surface);
    expect(
      ratio,
      greaterThan(0.5),
      reason:
          '面板底色占比仅 ${(ratio * 100).toStringAsFixed(1)}%，'
          '说明面板仍是半透明，背后内容会透出来',
    );
  });

  // 之前面板内容没有 Material 祖先，Text 会继承 WidgetsApp 的兜底样式
  // （黄色双下划线），表现就是标题下方多出两条黄线。
  testWidgets('选项菜单标题与副标题不带下划线装饰', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSideMenu(
                context,
                actions: const <SideMenuAction>[
                  SideMenuAction(
                    id: 'scrape',
                    label: '搜刮全库',
                    subtitle: '自动补全封面与简介',
                    icon: Icons.download_outlined,
                  ),
                ],
              ),
              child: const Text('打开菜单'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开菜单'));
    await tester.pumpAndSettle();

    for (final label in <String>['RetroEngine', '自动补全封面与简介']) {
      final RichText rich = tester.widget<RichText>(
        find
            .descendant(of: find.text(label), matching: find.byType(RichText))
            .first,
      );
      final TextStyle? style = rich.text.style;
      expect(
        style?.decoration ?? TextDecoration.none,
        isNot(TextDecoration.underline),
        reason: '「$label」仍带下划线装饰，说明没拿到 Material 默认文本样式',
      );
    }
  });
}

/// 面板矩形内与 [color] 一致的像素占比（留 1px 内缩，避开圆角与边框）。
double _solidRatio(Uint8List pixels, int width, Rect rect, Color color) {
  final int target = color.toARGB32();
  final int tr = (target >> 16) & 0xFF;
  final int tg = (target >> 8) & 0xFF;
  final int tb = target & 0xFF;

  final int left = rect.left.round() + 1;
  final int top = rect.top.round() + 1;
  final int right = rect.right.round() - 1;
  final int bottom = rect.bottom.round() - 1;

  int total = 0;
  int matched = 0;
  for (int y = top; y < bottom; y++) {
    for (int x = left; x < right; x++) {
      final int offset = (y * width + x) * 4;
      if (offset + 3 >= pixels.length) continue;
      total++;
      final int dr = pixels[offset] - tr;
      final int dg = pixels[offset + 1] - tg;
      final int db = pixels[offset + 2] - tb;
      if (dr.abs() <= 2 && dg.abs() <= 2 && db.abs() <= 2) matched++;
    }
  }
  return total == 0 ? 0 : matched / total;
}
