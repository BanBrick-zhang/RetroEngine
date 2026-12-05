import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'dual_screen_service.dart';
import 'preferences_service.dart';

/// 声音相关的全局开关与「前台」状态。
///
/// 负责三件事：
/// 1. **按键音**：手柄 / 键盘导航时播放系统点击音，可在设置里关闭。
/// 2. **媒体资源声音**：简介视频、媒体轮播视频的音量，关闭即静音（仍然播放）。
/// 3. **前台状态**：主屏退到后台（例如拉起模拟器）时，副屏引擎不会跟着
///    pause（它跑在另一块屏的 Activity 里），需要主屏显式通知它暂停播放，
///    否则模拟器已经在跑，副屏视频的音频还在后台响。
///
/// 每个 Flutter 引擎（主屏 / 副屏）各有一份实例；副屏那份由原生
/// `mediaSound` / `hostForeground` 消息驱动，保证两边状态一致。
class AudioPreferences {
  AudioPreferences._();

  static final AudioPreferences instance = AudioPreferences._();

  /// 按键音是否开启。
  final ValueNotifier<bool> uiSounds = ValueNotifier<bool>(true);

  /// 媒体资源是否出声（false = 视频静音播放）。
  final ValueNotifier<bool> mediaSound = ValueNotifier<bool>(true);

  /// 主屏是否处于前台。副屏播放器在 false 时暂停。
  final ValueNotifier<bool> hostForeground = ValueNotifier<bool>(true);

  bool _loaded = false;

  /// 读取持久化开关（两个引擎都会调用，共享同一份 shared_preferences）。
  ///
  /// [syncToSecondary] 只在主屏引擎为 true：副屏引擎调用时若也去「同步」，
  /// 会绕一圈回到自己，纯属多余。
  Future<void> load({bool syncToSecondary = true}) async {
    if (_loaded) return;
    _loaded = true;
    uiSounds.value = await PreferencesService.uiSoundsEnabled;
    mediaSound.value = await PreferencesService.mediaSoundEnabled;
    if (syncToSecondary) {
      unawaited(DualScreenService.instance.syncMediaSound(mediaSound.value));
    }
  }

  Future<void> setUiSounds(bool value) async {
    if (uiSounds.value == value) return;
    uiSounds.value = value;
    await PreferencesService.setUiSoundsEnabled(value);
  }

  Future<void> setMediaSound(bool value) async {
    if (mediaSound.value == value) return;
    mediaSound.value = value;
    await PreferencesService.setMediaSoundEnabled(value);
    // 副屏是独立引擎，偏好变化不会自动跨 isolate 传播。
    await DualScreenService.instance.syncMediaSound(value);
  }

  /// 播放按键反馈音（开关关闭时什么也不做）。
  void playKeySound() {
    if (!uiSounds.value) return;
    unawaited(SystemSound.play(SystemSoundType.click));
  }
}
