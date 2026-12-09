import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/widgets/video_preview.dart';

/// 副屏切游戏时视频窗口不能闪出亮色方片：占位一律是黑块。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('有片源但还没就绪时是黑块，不显示「暂无视频」', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: VideoPreview(
              path: '/tmp/definitely-missing-video.mp4',
              placeholderHeight: 100,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('暂无视频'), findsNothing);

    final container = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(VideoPreview),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = container.decoration as BoxDecoration?;
    expect(decoration?.color, Colors.black);
  });

  testWidgets('占位（无片源）同样是黑底', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: VideoPreview(path: null, placeholderHeight: 100),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('暂无视频'), findsOneWidget);

    final container = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(VideoPreview),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = container.decoration as BoxDecoration?;
    expect(decoration?.color, Colors.black);
  });
}