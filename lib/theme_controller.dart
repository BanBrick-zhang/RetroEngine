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

/// 动效强度：统一控制转场时长、背景光斑与加载动画。
enum MotionLevel {
  full('完整', '转场、背景光斑与加载动画全部开启', 1.0),
  balanced('均衡', '保留转场，关闭背景光斑动画', 0.75),
  reduced('精简', '转场与加载动画更快、无背景动效', 0.35),
  off('关闭', '所有动画立即完成，画面完全静止', 0.0);

  const MotionLevel(this.label, this.description, this.scale);

  final String label;
  final String description;

  /// 时长缩放系数，0 表示静止。
  final double scale;

  bool get disablesAnimation => scale <= 0;

  static MotionLevel fromId(String? id) => MotionLevel.values.firstWhere(
        (value) => value.name == id,
        orElse: () => MotionLevel.full,
      );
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

  /// 当前主题色是否命中预设（否则视为用户在色盘里自定义的颜色）。
  bool get accentIsPreset => accents.any(
    (option) => option.color.toARGB32() == accent.toARGB32(),
  );

  /// 主题色名称：预设色返回预设名，自定义色返回十六进制值。
  String get accentLabel {
    for (final option in accents) {
      if (option.color.toARGB32() == accent.toARGB32()) return option.label;
    }
    final argb = accent.toARGB32();
    final hex = (argb & 0xFFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase();
    return '自定义 #$hex';
  }

  /// 应用内字号倍率，与系统字号相乘后生效。
  double fontScale = 1.0;

  /// 动效强度。
  MotionLevel motionLevel = MotionLevel.full;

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
    motionLevel = MotionLevel.fromId(await PreferencesService.motionLevel);
    _apply();
    _applyMotion();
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

  /// 修改动效强度：立即生效并持久化。
  Future<void> setMotionLevel(MotionLevel value) async {
    if (motionLevel == value) return;
    motionLevel = value;
    _applyMotion();
    notifyListeners();
    await PreferencesService.setMotionLevel(value.name);
  }

  /// 把动效强度写入全局 notifier，供背景、路由与页面动画读取。
  void _applyMotion() {
    AppTheme.motionScale.value = motionLevel.scale;
    AppTheme.reduceMotion.value = motionLevel.disablesAnimation;
    AppTheme.backgroundMotion.value = motionLevel == MotionLevel.full;
  }

  /// 套用主屏通过双屏通道推来的外观快照。
  ///
  /// 副屏跑在独立引擎里，[mode] / [accent] / [fontScale] 都不会自己变化，
  /// 只能由主屏下发。这里只套用内存状态并通知重建，**不写回偏好**，
  /// 避免两个引擎互相覆盖对方刚写入的值。
  void applyRemote(Map<String, dynamic> data) {
    final dark = data['dark'];
    if (dark is bool) {
      mode = dark ? AppThemeMode.dark : AppThemeMode.light;
    }
    final accentValue = data['accent'];
    if (accentValue is int && accentValue != accent.toARGB32()) {
      accent = Color(accentValue);
    }
    final scale = data['fontScale'];
    if (scale is num && (fontScale - scale.toDouble()).abs() > 0.001) {
      fontScale = scale.toDouble();
    }
    final motion = data['motion'];
    if (motion is String) {
      final level = MotionLevel.fromId(motion);
      if (level != motionLevel) {
        motionLevel = level;
        _applyMotion();
      }
    }
    _apply();
    notifyListeners();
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