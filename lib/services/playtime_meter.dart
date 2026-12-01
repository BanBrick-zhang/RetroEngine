/// 统计游戏实际游玩时长的计时器。
///
/// 移植自 neostation-frontend 的 PlaytimeMeter：基于单调时钟（Stopwatch）计时，
/// 设备休眠期间 Stopwatch 会暂停，因此不会把整夜待机计入游玩时长；
/// 同时支持在应用退到后台 / 屏幕熄灭时显式 [pause]、回到前台 [resume]。
class PlaytimeMeter {
  PlaytimeMeter({Duration Function()? clock}) : _clock = clock ?? _monotonic;

  static final Stopwatch _monotonicWatch = Stopwatch()..start();
  static Duration _monotonic() => _monotonicWatch.elapsed;

  final Duration Function() _clock;

  /// 已结束分段累计的时长。
  Duration _banked = Duration.zero;

  /// 当前分段开始时的时钟读数；未计时时为 null。
  Duration? _segmentStart;

  /// 已通过 [takeUnreported] 上报的整秒数。
  int _reportedSeconds = 0;

  bool get isRunning => _segmentStart != null;

  /// 自 [start] 以来累计的总时长。
  Duration get elapsed {
    final segmentStart = _segmentStart;
    if (segmentStart == null) return _banked;
    return _banked + (_clock() - segmentStart);
  }

  /// 为新会话重置；除非 [paused] 为 true，否则立即开始计时。
  void start({bool paused = false}) {
    _banked = Duration.zero;
    _reportedSeconds = 0;
    _segmentStart = paused ? null : _clock();
  }

  /// 暂停计时并保留已累计的时长。
  void pause() {
    final segmentStart = _segmentStart;
    if (segmentStart == null) return;
    _banked += _clock() - segmentStart;
    _segmentStart = null;
  }

  /// 从 [pause] 处继续计时。
  void resume() {
    _segmentStart ??= _clock();
  }

  /// 返回距上次调用新增的整秒数，用于增量保存。
  int takeUnreported() {
    final total = elapsed.inSeconds;
    final unreported = total - _reportedSeconds;
    _reportedSeconds = total;
    return unreported;
  }
}
