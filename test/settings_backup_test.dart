import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/screens/settings_screen.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:retroengine/services/settings_backup_service.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory docsDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    docsDir = await Directory.systemTemp.createTemp('backup_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => docsDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
  });

  test('导出包含外观偏好与账号，不含库路径与收藏', () async {
    await PreferencesService.setThemeMode('dark');
    await PreferencesService.setFontScale(1.2);
    await PreferencesService.setSsUsername('someone');
    await PreferencesService.setSsDevId('dev');
    await PreferencesService.setLibraryPath('/sdcard/RetroEngine');

    final exported = await SettingsBackupService.exportJson();
    final decoded = jsonDecode(exported) as Map<String, dynamic>;
    final settings = decoded['settings'] as Map<String, dynamic>;
    final credentials = decoded['credentials'] as Map<String, dynamic>;

    expect(decoded['app'], 'RetroEngine');
    expect(decoded['format'], SettingsBackupService.formatVersion);
    expect(settings['theme_mode'], 'dark');
    expect(settings['font_scale'], 1.2);
    expect(credentials['ss_username'], 'someone');
    expect(credentials['ss_dev_id'], 'dev');

    // 设备与个人数据不导出。
    expect(settings.keys.join(','), isNot(contains('library_path')));
    expect(settings.keys.join(','), isNot(contains('favorite_games')));
  });

  test('导入按可导出键写入，未知键与坏类型跳过', () async {
    final applied = await SettingsBackupService.importJson(
      jsonEncode(<String, dynamic>{
        'app': 'RetroEngine',
        'format': SettingsBackupService.formatVersion,
        'settings': <String, dynamic>{
          'font_scale': 1.1,
          'gamepad_hint': 'always',
          'library_path': '/should/be/ignored',
          'unknown_key': 42,
          'theme_mode': <String, dynamic>{'a': 1}, // 非法类型，跳过
        },
        'credentials': <String, dynamic>{'ss_username': 'someone'},
      }),
    );
    // font_scale + gamepad_hint + ss_username
    expect(applied, 3);
    expect(await PreferencesService.fontScale, 1.1);
    expect(await PreferencesService.gamepadHint, 'always');
    expect(await PreferencesService.libraryPath, anyOf(isNull, isEmpty));
    expect((await SharedPreferences.getInstance()).getString('theme_mode'),
        isNull);
  });

  test('恢复默认只清可导出设置，保留库路径与收藏', () async {
    final prefs = await SharedPreferences.getInstance();
    await PreferencesService.setThemeMode('dark');
    await PreferencesService.setGridColumns(4);
    await PreferencesService.setLibraryPath('/sdcard/RetroEngine');
    await prefs.setStringList('favorite_games', <String>['g1']);

    await SettingsBackupService.restoreDefaults();

    expect(prefs.getString('theme_mode'), isNull);
    expect(prefs.getInt('grid_columns'), isNull);
    expect(await PreferencesService.libraryPath, '/sdcard/RetroEngine');
    expect(prefs.getStringList('favorite_games'), <String>['g1']);
  });

  test('exportToFile 写入指定目录，重名自动追加序号', () async {
    final first = await SettingsBackupService.exportToFile(
      directory: docsDir.path,
    );
    expect(File(first).existsSync(), isTrue);
    expect(first.split('/').last.startsWith('settings-'), isTrue);

    // 同一秒内重复导出应追加序号，不静默覆盖。
    final second = await SettingsBackupService.exportToFile(
      directory: docsDir.path,
    );
    expect(second, isNot(first));
    expect(File(second).existsSync(), isTrue);
  });

  test('导出目录偏好可读写，空串视为未设置', () async {
    expect(await PreferencesService.backupExportDir, isNull);
    await PreferencesService.setBackupExportDir('/sdcard/backup');
    expect(await PreferencesService.backupExportDir, '/sdcard/backup');
    await PreferencesService.setBackupExportDir('');
    expect(await PreferencesService.backupExportDir, isNull);
  });

  testWidgets('设置页「高级」分组展示配置备份与重置卡片', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: SettingsScreen(onLibraryChanged: (_) {}),
      ),
    );
    // 背景动效常驻，不能用 pumpAndSettle，固定帧数推进。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    await tester.tap(find.text('高级').last);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    expect(find.byKey(const ValueKey('settings-backup')), findsOneWidget);
    expect(find.text('导出配置'), findsOneWidget);
    expect(find.text('从文件导入'), findsOneWidget);
    expect(find.text('从剪贴板导入'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-reset')), findsOneWidget);
    expect(find.text('恢复默认设置'), findsOneWidget);
  });
}
