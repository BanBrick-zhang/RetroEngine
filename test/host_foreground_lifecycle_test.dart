import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/main.dart';

/// 副屏视频「不摸屏幕就一直黑屏」的根因回归测试。
///
/// 双屏掌机拉起副屏 Activity 后，主屏会变为 inactive（可见但失去焦点）。旧实现
/// 只把 resumed 当前台，导致主屏发出 hostForeground=false，副屏视频被误判停播、
/// 停在黑屏，非得触摸主屏把焦点抢回 resumed 才恢复。现在 inactive 同样算前台。
void main() {
  test('resumed / inactive 视为前台，可继续播放媒体', () {
    expect(hostForegroundForState(AppLifecycleState.resumed), isTrue);
    expect(hostForegroundForState(AppLifecycleState.inactive), isTrue);
  });

  test('退到后台（paused / hidden / detached）不再算前台', () {
    expect(hostForegroundForState(AppLifecycleState.paused), isFalse);
    expect(hostForegroundForState(AppLifecycleState.hidden), isFalse);
    expect(hostForegroundForState(AppLifecycleState.detached), isFalse);
  });
}
