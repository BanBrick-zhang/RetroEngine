import 'package:flutter/foundation.dart';

import 'services/preferences_service.dart';

/// 应用工作模式。
///
/// - [edit]：编辑模式。面向库维护：逐游戏搜刮、ROM 重命名、
///   savedeck.toml 实时查看与修改。
/// - [showcase]：展示模式。面向浏览：全幅封面轮播。
enum AppMode { edit, showcase }

/// 全局模式控制器。
///
/// 主屏外壳订阅它切换工作区。
/// 选择会被持久化，重启后回到上次使用的模式（默认展示模式）。
class AppModeController extends ChangeNotifier {
  AppModeController._();

  static final AppModeController instance = AppModeController._();

  AppMode _mode = AppMode.showcase;
  AppMode get mode => _mode;

  bool get isEdit => _mode == AppMode.edit;
  bool get isShowcase => _mode == AppMode.showcase;

  /// 读取持久化的模式选择；损坏值回退到展示模式。
  Future<void> load() async {
    final raw = await PreferencesService.appMode;
    _mode = raw == 'edit' ? AppMode.edit : AppMode.showcase;
    notifyListeners();
  }

  void setMode(AppMode next) {
    if (_mode == next) return;
    _mode = next;
    notifyListeners();
    PreferencesService.setAppMode(next.name);
  }

  void toggle() =>
      setMode(_mode == AppMode.edit ? AppMode.showcase : AppMode.edit);
}
