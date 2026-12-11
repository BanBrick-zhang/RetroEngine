import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:retroengine/services/staging_store.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 设置 → 搜刮与翻译 → 搜刮选项：一键删除全部搜刮暂存。
///
/// 暂存读写依赖真实文件 IO，必须在 [WidgetTester.runAsync] 中执行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;
  const channel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    docsDir = await Directory.systemTemp.createTemp('clear_staging_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => docsDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
  });

  /// 背景动效是常驻动画，`pumpAndSettle` 等不到静止，用固定帧数推进。
  Future<void> warmUp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> seedStaging() async {
    await PreferencesService.setStagingPersist(true);
    await StagingStore.save('g1', const ScrapeCandidate(gameId: '1', name: '战神'));
  }

  testWidgets('搜刮选项提供一键删除全部暂存，确认后清空磁盘与缓存', (tester) async {
    final file = File(p.join(docsDir.path, 'scrape_staging.json'));
    await tester.runAsync(seedStaging);
    expect(await tester.runAsync(() => file.exists()), isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: SettingsScreen(onLibraryChanged: (_) {}),
      ),
    );
    await warmUp(tester);

    // 进入「搜刮与翻译」分组，找到「搜刮选项」里的删除按钮。
    await tester.tap(find.text('搜刮与翻译').last);
    await warmUp(tester);
    final button = find.text('一键删除全部暂存');
    await tester.ensureVisible(button);
    await warmUp(tester);
    expect(button, findsOneWidget);

    await tester.tap(button);
    await warmUp(tester);
    expect(find.text('删除全部搜刮暂存？'), findsOneWidget);

    final revisionBefore = StagingStore.revision.value;
    await tester.tap(find.text('全部删除'));
    await warmUp(tester);
    // 让真实文件 IO 完成，再推进假时钟执行 continuation。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await warmUp(tester);

    expect(
      await tester.runAsync(() => file.exists()),
      isFalse,
      reason: '暂存文件未被删除',
    );
    expect((await tester.runAsync(StagingStore.loadAll))!.isEmpty, isTrue);
    expect(
      StagingStore.revision.value,
      greaterThan(revisionBefore),
      reason: '未通知编辑区同步',
    );
  });

  testWidgets('取消确认框时不删除暂存', (tester) async {
    await tester.runAsync(seedStaging);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: SettingsScreen(onLibraryChanged: (_) {}),
      ),
    );
    await warmUp(tester);
    await tester.tap(find.text('搜刮与翻译').last);
    await warmUp(tester);
    final button = find.text('一键删除全部暂存');
    await tester.ensureVisible(button);
    await warmUp(tester);
    await tester.tap(button);
    await warmUp(tester);
    await tester.tap(find.text('取消'));
    await warmUp(tester);

    expect((await StagingStore.loadAll()).containsKey('g1'), isTrue);
  });
}
