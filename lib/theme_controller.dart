import 'package:flutter/material.dart';

import 'services/preferences_service.dart';
import 'theme.dart';

/// 明暗模式偏好。
enum AppThemeMode {
  system('跟随系统'),
  light('浅色'),
  dark('深色');

  const AppThemeMode(this.label);

  final String label;
}

/// 可选主题色（同时用于浅色与深色两套调色板）。
class AccentOption {
  const AccentOption(this.label, this.color);

  final String label;
  final Color color;
}

/// 全局外观设置：明暗模式、主题色、字号倍率。
///
/// 单例 + [ChangeNotifier]：设置页修改后立即通知 App 重建，
/// 无需重启；最终生效的调色板由 [AppTheme.apply] 写入。
class ThemeController extends ChangeNotifier {
  ThemeController._();

  static final ThemeController instance = ThemeController._();

  /// 预设主题色。默认「石墨」与旧版界面保持一致。
  static const List<AccentOption> accents = <AccentOption>[
    AccentOption('石墨', Color(0xFF5B6B85)),
    AccentOption('靛蓝', Color(0xFF3F6EA8)),
    AccentOption('松绿', Color(0xFF2F7D6D)),
    AccentOption('暖橙', Color(0xFFA6602E)),
    AccentOption('紫灰', Color(0xFF6C5C9E)),
  ];

  AppThemeMode mode = AppThemeMode.system;
  Color accent = AppTheme.defaultAccent;

  /// 应用内字号倍率，与系统字号相乘后生效。
  double fontScale = 1.0;

  Brightness _systemBrightness = Brightness.light;

  Brightness get brightness {
    switch (mode) {
      case AppThemeMode.light:
        return Brightness.light;
      case AppThemeMode.dark:
        return Brightness.dark;
      case AppThemeMode.system:
        return _systemBrightness;
    }
  }

  ThemeMode get themeMode {
    switch (mode) {
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
        return ThemeMode.dark;
      case AppThemeMode.system:
        return ThemeMode.system;
    }
  }

  /// 首帧前读取偏好并立即应用，避免启动时先闪一帧浅色。
  Future<void> load({Brightness? systemBrightness}) async {
    if (systemBrightness != null) _systemBrightness = systemBrightness;
    final storedMode = await PreferencesService.themeMode;
    mode = AppThemeMode.values.firstWhere(
      (value) => value.name == storedMode,
      orElse: () => AppThemeMode.system,
    );
    accent = Color(await PreferencesService.accentColor);
    fontScale = await PreferencesService.fontScale;
    _apply();
  }

  Future<void> setMode(AppThemeMode value) async {
    if (mode == value) return;
    mode = value;
    _apply();
    notifyListeners();
    await PreferencesService.setThemeMode(value.name);
  }

  Future<void> setAccent(Color value) async {
    if (accent.toARGB32() == value.toARGB32()) return;
    accent = value;
    _apply();
    notifyListeners();
    await PreferencesService.setAccentColor(value.toARGB32());
  }

  Future<void> setFontScale(double value) async {
    final next = value.clamp(0.9, 1.6);
    if ((fontScale - next).abs() < 0.001) return;
    fontScale = next;
    notifyListeners();
    await PreferencesService.setFontScale(next);
  }

  /// 系统明暗变化（仅「跟随系统」时生效）。
  void updateSystemBrightness(Brightness value) {
    if (_systemBrightness == value) return;
    _systemBrightness = value;
    if (mode != AppThemeMode.system) return;
    _apply();
    notifyListeners();
  }

  void _apply() {
    AppTheme.apply(
      dark: brightness == Brightness.dark,
      accent: accent,
    );
  }
}