import 'package:flutter/services.dart';

/// 一次单调时钟采样。
class ClockSample {
  /// `SystemClock.elapsedRealtime()`：自开机起的毫秒数，包含休眠时间，
  /// 不受用户改时间、NTP 校时、时区切换影响。
  final int? elapsedMs;

  /// 开机周期标识（Android 的 `BOOT_COUNT`）：重启后会变化，
  /// 用来判断上一次记录的 elapsed 值是否还能继续使用。
  final String? bootId;

  const ClockSample({this.elapsedMs, this.bootId});
}

/// 原生单调时钟探针。
///
/// Android 侧通过 `com.retroengine.app/time` 通道返回 `elapsed_ms` / `boot_id`；
/// 其它平台（桌面、测试环境）拿不到通道时返回空采样，调用方自动退回
/// 进程内 [Stopwatch] 计时。
class PlayClock {
  static const MethodChannel _channel = MethodChannel(
    'com.retroengine.app/time',
  );

  const PlayClock();

  Future<ClockSample> sample() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('sample');
      if (result == null) return const ClockSample();
      return ClockSample(
        elapsedMs: _asInt(result['elapsed_ms']),
        bootId: result['boot_id']?.toString(),
      );
    } on MissingPluginException {
      return const ClockSample();
    } on PlatformException {
      return const ClockSample();
    }
  }

  static int? _asInt(dynamic value) => int.tryParse(value?.toString() ?? '');
}