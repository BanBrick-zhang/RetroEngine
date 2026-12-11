import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/background_scrape_service.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/scrape_progress_chip.dart';

/// 顶栏后台任务进度胶囊：贴在搜索框左侧，空闲时不占位、不遮挡内容。
void main() {
  Future<void> pumpChip(
    WidgetTester tester, {
    Size size = const Size(400, 700),
    bool compact = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: Scaffold(
          body: Center(
            child: ScrapeProgressChip(
              compact: compact,
              onOpenTasks: () {},
              onCancel: () {},
              onRetry: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('队列空闲时胶囊完全不占位，顶栏不会被空白撑开', (tester) async {
    // 本用例不投递任何任务，队列为空。
    expect(BackgroundScrapeService.instance.status.total, 0);

    await pumpChip(tester);

    expect(
      tester.getSize(find.byType(ScrapeProgressChip)),
      Size.zero,
      reason: '没有后台任务时应收成 SizedBox.shrink',
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('窄屏 compact 模式空闲时同样不溢出', (tester) async {
    await pumpChip(tester, size: const Size(320, 240), compact: true);

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ScrapeProgressChip)), Size.zero);
  });
}
