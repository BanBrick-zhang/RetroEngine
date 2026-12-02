import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/background_scrape_service.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/scrape_progress_rail.dart';

/// 后台任务进度竖条：竖排显示、运行中给取消、失败给重试、整条可进任务中心。
void main() {
  ScrapeStatus status({
    int total = 5,
    int completed = 2,
    int success = 2,
    int failed = 0,
    bool running = true,
    String currentName = '塞尔达传说',
  }) {
    return ScrapeStatus(
      total: total,
      completed: completed,
      success: success,
      failed: failed,
      canceled: 0,
      currentName: currentName,
      message: '',
      running: running,
      statuses: const <String, String>{},
      progresses: const <String, double>{},
    );
  }

  Future<void> pumpRail(
    WidgetTester tester,
    ScrapeStatus data, {
    Size size = const Size(400, 700),
    VoidCallback? onOpenTasks,
    VoidCallback? onCancel,
    VoidCallback? onRetry,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              height: double.infinity,
              child: ScrapeProgressRail(
                status: data,
                onOpenTasks: onOpenTasks ?? () {},
                onCancel: onCancel ?? () {},
                onRetry: onRetry ?? () {},
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('运行中竖排显示百分比，点击整条进入任务中心', (tester) async {
    var opened = 0;
    await pumpRail(tester, status(), onOpenTasks: () => opened++);

    expect(find.text('40%'), findsOneWidget);
    // 竖向进度条：横向进度条旋转 90° 得到。
    expect(find.byType(RotatedBox), findsOneWidget);
    final Rect railRect = tester.getRect(find.byType(ScrapeProgressRail));
    final Rect barRect = tester.getRect(find.byType(RotatedBox));
    expect(barRect.height, greaterThan(barRect.width), reason: '进度条应当是竖向的');
    expect(railRect.right, greaterThanOrEqualTo(399));

    await tester.tap(find.text('40%'));
    expect(opened, 1);
  });

  testWidgets('运行中提供取消入口，失败结束后提供重试入口', (tester) async {
    var canceled = 0;
    var retried = 0;

    await pumpRail(tester, status(), onCancel: () => canceled++);
    await tester.tap(find.byIcon(Icons.stop_circle_outlined));
    expect(canceled, 1);

    await pumpRail(
      tester,
      status(completed: 5, success: 2, failed: 3, running: false),
      onRetry: () => retried++,
    );
    expect(find.text('2/5'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    expect(retried, 1);
  });

  testWidgets('横屏矮屏下不溢出，进度条长度自动收缩', (tester) async {
    await pumpRail(tester, status(), size: const Size(720, 240));
    expect(tester.takeException(), isNull);
    final Rect barRect = tester.getRect(find.byType(RotatedBox));
    expect(barRect.height, lessThanOrEqualTo(120));
  });
}
