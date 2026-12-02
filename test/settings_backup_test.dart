import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/gamepad_binding_service.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:retroengine/services/settings_backup_service.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('导出内容包含设置与格式版本，且不含账号 / 密码 / 库路径', () async {
    await PreferencesService.setThemeMode('dark');
    await PreferencesService.setFontScale(1.2);
    await PreferencesService.setSsUsername('someone');
    await PreferencesService.setSsDevId('dev');
    await PreferencesService.setLibraryPath('/sdcard/RetroEngine');

    final exported = await SettingsBackupService.exportJson();
    final decoded = jsonDecode(exported) as Map<String, dynamic>;
    final settings = decoded['settings'] as Map<String, dynamic>;

    expect(decoded['app'], 'RetroEngine');
    expect(decoded['format'], SettingsBackupService.formatVersion);
    expect(settings['theme_mode'], 'dark');
    expect(settings['font_scale'], 1.2);

    final joined = settings.keys.join(',');
    expect(joined, isNot(contains('ss_password')));
    expect(joined, isNot(contains('ss_dev_password')));
    expect(joined, isNot(contains('library_path')));
    expect(joined, isNot(contains('cloud_webdav_password')));
    // 导出文本里也不应出现密码明文。
    expect(exported, isNot(contains('secret')));
  });

  test('导入后设置立即生效（设置返回生效）', () async {
    final json = jsonEncode(<String, dynamic>{
      'app': 'RetroEngine',
      'format': 1,
      'settings': <String, dynamic>{
        'theme_mode': 'light',
        'font_scale': 1.3,
        'motion_level': 'reduced',
        'gamepad_hint': 'always',
        'show_recent_category': false,
        'gamepad_bindings': jsonEncode(<String, int>{
          'open': LogicalKeyboardKey.gameButtonB.keyId,
        }),
      },
    });

    final applied = await SettingsBackupService.importJson(json);
    expect(applied, 6);

    expect(await PreferencesService.themeMode, 'light');
    expect(await PreferencesService.fontScale, 1.3);
    expect(await PreferencesService.motionLevel, 'reduced');
    expect(await PreferencesService.gamepadHint, 'always');
    expect(await PreferencesService.showRecentCategory, isFalse);

    // 手柄映射立即生效：A 不再触发「打开」，B 取而代之。
    final bindings = GamepadBindingService.instance.bindings;
    expect(
      bindings.actionOf(LogicalKeyboardKey.gameButtonB),
      isNotNull,
    );
    expect(bindings.actionOf(LogicalKeyboardKey.gameButtonA), isNull);

    // 动效等级同步到全局动画缩放（「精简」为 0.35，不完全静止）。
    expect(AppTheme.motionScale.value, closeTo(0.35, 0.001));
    expect(AppTheme.backgroundMotion.value, isFalse);
  });

  test('兼容只有键值对的简写配置', () async {
    final applied = await SettingsBackupService.importJson(
      jsonEncode(<String, dynamic>{'font_scale': 0.9}),
    );
    expect(applied, 1);
    expect(await PreferencesService.fontScale, 0.9);
  });

  test('忽略未知键与类型不符的值，不写入坏数据', () async {
    final applied = await SettingsBackupService.importJson(
      jsonEncode(<String, dynamic>{
        'settings': <String, dynamic>{
          'unknown_key': 'x',
          'library_path': '/evil',
        },
      }),
    );
    expect(applied, 0);
    expect(await PreferencesService.libraryPath, isNull);

    // 类型不符（font_scale 传字符串）会写入字符串，但读取方回落到默认值，
    // 不会让应用崩溃。
    await SettingsBackupService.importJson(
      jsonEncode(<String, dynamic>{'font_scale': 'big'}),
    );
    expect(await PreferencesService.fontScale, 1.0);
  });

  test('非 JSON 对象直接报错，不产生副作用', () async {
    expect(
      () => SettingsBackupService.importJson('not json'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => SettingsBackupService.importJson('[1,2,3]'),
      throwsA(isA<FormatException>()),
    );
  });

  test('恢复默认清空外观设置但保留库路径与账号', () async {
    await PreferencesService.setThemeMode('dark');
    await PreferencesService.setFontScale(1.4);
    await PreferencesService.setMotionLevel('off');
    await PreferencesService.setLibraryPath('/sdcard/RetroEngine');
    await PreferencesService.setSsUsername('someone');

    await SettingsBackupService.restoreDefaults();

    expect(await PreferencesService.themeMode, 'system');
    expect(await PreferencesService.fontScale, 1.0);
    expect(await PreferencesService.motionLevel, 'full');
    // 设备相关数据不受影响。
    expect(await PreferencesService.libraryPath, '/sdcard/RetroEngine');
    expect(await PreferencesService.ssUsername, 'someone');
    expect(AppTheme.reduceMotion.value, isFalse);
    expect(AppTheme.backgroundMotion.value, isTrue);
  });

  test('导出 → 恢复默认 → 导入，得到与导出时一致的设置', () async {
    await PreferencesService.setThemeMode('light');
    await PreferencesService.setFontScale(1.15);
    await PreferencesService.setMotionLevel('balanced');
    await PreferencesService.setGamepadHint('off');

    final backup = await SettingsBackupService.exportJson();
    await SettingsBackupService.restoreDefaults();
    expect(await PreferencesService.themeMode, 'system');

    final applied = await SettingsBackupService.importJson(backup);
    expect(applied, greaterThanOrEqualTo(4));
    expect(await PreferencesService.themeMode, 'light');
    expect(await PreferencesService.fontScale, 1.15);
    expect(await PreferencesService.motionLevel, 'balanced');
    expect(await PreferencesService.gamepadHint, 'off');
  });
}