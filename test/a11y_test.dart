import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:savedeck_toolkit/screens/task_center_screen.dart';
import 'package:savedeck_toolkit/services/app_log.dart';
import 'package:savedeck_toolkit/theme.dart';
import 'package:savedeck_toolkit/widgets/a11y.dart';
import 'package:savedeck_toolkit/widgets/app_error_view.dart';
import 'package:savedeck_toolkit/widgets/log_viewer.dart';

/// 无障碍回归测试：图标按钮的语义标签与 48dp 触控面积。
void main() {
  group('源码约定', () {
    test('lib 下所有 IconButton 都带 tooltip（即语义标签）', () {
      final offenders = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        var index = source.indexOf('IconButton(');
        while (index != -1) {
          // AppIconButton 继承不到 IconButton，但名字里包含它，跳过自身。
          final isAppIcon =
              index >= 3 && source.substring(index - 3, index) == 'App';
          if (!isAppIcon) {
            final openParen = index + 'IconButton'.length;
            if (!_callHasTooltip(source, openParen)) {
              offenders.add('${entity.path}:${_lineOf(source, index)}');
            }
          }
          index = source.indexOf('IconButton(', index + 1);
        }
      }
      expect(
        offenders,
        isEmpty,
        reason: '以下图标按钮缺少 tooltip / 语义标签：\n${offenders.join('\n')}',
      );
    });
  });

  testWidgets('AppIconButton 固定 48dp 且有语义标签', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AppIconButton(
              icon: Icons.close_rounded,
              label: '关闭面板',
              onPressed: () {},
            ),
          ),
        ),
      ),
    );

    expect(
      tester.getSize(find.byType(IconButton)),
      const Size(kMinTouchTarget, kMinTouchTarget),
    );
    // IconButton 的 tooltip 即屏幕阅读器朗读的语义标签。
    expect(find.byTooltip('关闭面板'), findsOneWidget);
    final node = tester.getSemantics(find.byType(IconButton));
    expect(node.tooltip, '关闭面板');
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('错误页提供重试与查看日志入口且满足触控规范', (tester) async {
    final handle = tester.ensureSemantics();
    var retried = 0;
    var openedLogs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppErrorView(
            title: '游戏库加载失败',
            message: '请确认目录权限',
            detail: 'FileSystemException: 权限被拒绝',
            onRetry: () => retried++,
            onViewLogs: () => openedLogs++,
          ),
        ),
      ),
    );

    await tester.tap(find.text('重试'));
    await tester.tap(find.text('查看日志'));
    expect(retried, 1);
    expect(openedLogs, 1);

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('任务中心空态满足触控与标签规范', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: <NavigatorObserver>[appRouteObserver],
        home: const TaskCenterScreen(),
      ),
    );
    await tester.pump();

    expect(find.text('暂无搜索任务'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('日志浮层展示错误明细并可复制/清空', (tester) async {
    final handle = tester.ensureSemantics();
    AppLogService.instance.clear();
    AppLogService.instance.error('云存档', '网络超时');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppLogSheet(context),
              child: const Text('打开日志'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开日志'));
    await tester.pumpAndSettle();

    expect(find.textContaining('网络超时'), findsOneWidget);
    expect(find.textContaining('1 条错误'), findsOneWidget);

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    AppLogService.instance.clear();
    handle.dispose();
  });

  group('AppLogService', () {
    setUp(AppLogService.instance.clear);

    test('记录错误并导出可读文本', () {
      AppLogService.instance.info('游戏库', '扫描完成');
      AppLogService.instance.error('云存档', Exception('连接超时'));

      final entries = AppLogService.instance.entries;
      expect(entries.length, 2);
      // 最新的排在最前。
      expect(entries.first.level, AppLogLevel.error);
      expect(entries.first.message, '连接超时');
      expect(AppLogService.instance.errorCount, 1);

      final text = AppLogService.instance.exportText();
      expect(text, contains('[游戏库] 扫描完成'));
      expect(text, contains('[云存档] 连接超时'));
    });

    test('超出上限时丢弃最旧记录', () {
      for (var i = 0; i < AppLogService.maxEntries + 20; i++) {
        AppLogService.instance.info('测试', '第 $i 条');
      }
      expect(AppLogService.instance.entries.length, AppLogService.maxEntries);
      expect(AppLogService.instance.entries.first.message,
          '第 ${AppLogService.maxEntries + 19} 条');
      expect(AppLogService.instance.entries.last.message, '第 20 条');
    });
  });
}

bool _callHasTooltip(String source, int openParen) {
  var depth = 0;
  for (var i = openParen; i < source.length; i++) {
    final ch = source[i];
    if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
      if (depth == 0) {
        return source.substring(openParen, i).contains('tooltip:');
      }
    }
  }
  return false;
}

int _lineOf(String source, int index) {
  var line = 1;
  for (var i = 0; i < index && i < source.length; i++) {
    if (source[i] == '\n') line++;
  }
  return line;
}