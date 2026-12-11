import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 原生「轴」形式的方向输入。
///
/// 为什么需要它：Android 只会把十字键的 KeyEvent 交给 Flutter 引擎，而不少
/// 手柄（XInput / DInput 模式、部分掌机内置手柄）把十字键报成
/// `AXIS_HAT_X` / `AXIS_HAT_Y`，个别廉价手柄干脆混在左摇杆
/// `AXIS_X` / `AXIS_Y` 上。这类输入只产生 MotionEvent，Flutter 引擎默认不处理，
/// 于是表现成「A / B / X / Y 全都能用，四个方向键一点反应都没有」。
///
/// 原生侧 `GamepadAxisBridge` 读轴、判方向、做边沿检测，然后通过
/// [channel] 把方向送到这里；[directions] 的语义与「按了一下方向键」完全一致。
class GamepadAxisService {
  GamepadAxisService._();

  static final GamepadAxisService instance = GamepadAxisService._();

  /// 与 `GamepadAxisBridge.kt` 里的通道名保持一致。
  static const MethodChannel channel = MethodChannel(
    'retroengine/gamepad_axis',
  );

  final StreamController<TraversalDirection> _controller =
      StreamController<TraversalDirection>.broadcast();

  /// 原生送上来的方向事件。
  Stream<TraversalDirection> get directions => _controller.stream;

  bool _bound = false;

  /// 接管原生方向事件（重复调用无副作用）。
  void bind() {
    if (_bound) return;
    _bound = true;
    channel.setMethodCallHandler(_handle);
  }

  Future<void> _handle(MethodCall call) async {
    if (call.method != 'direction') return;
    final TraversalDirection? direction = _parse(call.arguments);
    if (direction == null) return;
    if (!_controller.isClosed) _controller.add(direction);
  }

  static TraversalDirection? _parse(Object? arguments) {
    return switch (arguments) {
      'up' => TraversalDirection.up,
      'down' => TraversalDirection.down,
      'left' => TraversalDirection.left,
      'right' => TraversalDirection.right,
      _ => null,
    };
  }
}
