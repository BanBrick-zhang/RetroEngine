import 'dart:math' as math;

/// 旧版本只记录总量、没有分设备明细，迁移时统一归到该虚拟设备。
const String legacyDeviceId = 'legacy';

/// 单台设备在一款游戏上的累计游玩数据。
///
/// 内部以毫秒累计：每次会话的时长不再被秒级截断，短会话（几十秒）也不会
/// 因为 `inSeconds` 取整而互相吃掉零头。展示时才换算成秒。
///
/// 每台设备的数字都是「该设备自己的累计值」，跨设备合并时取逐设备最大值
/// 再求和，而不是直接对总量取最大值——否则另一台设备的独立游玩时长会被丢弃。
class DevicePlayTime {
  /// 累计毫秒数。
  final int ms;

  /// 累计启动次数。
  final int count;

  const DevicePlayTime({int ms = 0, this.count = 0, int? seconds})
    : ms = seconds != null ? seconds * 1000 : ms;

  /// 供展示 / 旧接口使用的秒数（向下取整，只在界面层换算）。
  int get seconds => ms ~/ 1000;

  bool get isEmpty => ms <= 0 && count <= 0;

  /// 同一台设备的两份快照合并：累计值只会增长，取较大者不会重复计数。
  DevicePlayTime mergedWith(DevicePlayTime other) => DevicePlayTime(
    ms: math.max(ms, other.ms),
    count: math.max(count, other.count),
  );

  /// 本机新增一次会话（秒，兼容旧调用）。
  DevicePlayTime plusSession(int addSeconds) =>
      plusSessionMs(addSeconds * 1000);

  /// 本机新增一次会话（毫秒，计时服务使用）。
  DevicePlayTime plusSessionMs(int addMs) => DevicePlayTime(
    ms: ms + math.max(0, addMs),
    count: count + 1,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ms': ms,
    // 旧版本只读 seconds：保留该字段，降级运行时仍能读到近似值。
    'seconds': seconds,
    'count': count,
  };

  factory DevicePlayTime.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic value) => int.tryParse(value?.toString() ?? '') ?? 0;
    final rawMs = json['ms'];
    return DevicePlayTime(
      ms: rawMs != null ? asInt(rawMs) : asInt(json['seconds']) * 1000,
      count: asInt(json['count']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DevicePlayTime && other.ms == ms && other.count == count;

  @override
  int get hashCode => Object.hash(ms, count);

  @override
  String toString() => 'DevicePlayTime(${seconds}s / $count 次)';
}

/// 单款游戏的游玩统计（持久化到 SharedPreferences）。
///
/// 参考 neostation-frontend 的 `play_time`（累计秒数）+ `last_played` 设计，
/// 但本项目不使用 SQLite，而是以 JSON 形式按游戏稳定 ID 存到偏好设置中。
///
/// [perDevice] 记录每台设备各自的累计值；[playMs] 是各设备之和，
/// [playSeconds] 是它的展示用换算（向下取整）。
class PlayStats {
  /// 累计游玩时长（毫秒），等于 [perDevice] 之和。
  final int playMs;

  /// 启动次数，等于 [perDevice] 之和。
  final int playCount;

  /// 最近一次游玩时间（ISO8601 字符串，可空）。
  final String? lastPlayed;

  /// 最近一次记录到的游戏显示名（用于生涯页展示）。
  final String? gameName;

  /// 所属平台名。
  final String? platform;

  /// 是否已通关。
  final bool completed;

  /// 通关时间（ISO8601 字符串，可空）。
  final String? completedAt;

  /// 分设备明细：deviceId -> 该设备的累计数据。
  final Map<String, DevicePlayTime> perDevice;

  const PlayStats({
    int playMs = 0,
    int? playSeconds,
    this.playCount = 0,
    this.lastPlayed,
    this.gameName,
    this.platform,
    this.completed = false,
    this.completedAt,
    this.perDevice = const <String, DevicePlayTime>{},
  }) : playMs = playSeconds != null ? playSeconds * 1000 : playMs;

  /// 累计游玩时长（秒，展示用；内部按毫秒累计，避免每次会话截断）。
  int get playSeconds => playMs ~/ 1000;

  DateTime? get lastPlayedAt {
    final raw = lastPlayed;
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  /// 分设备明细；旧数据没有明细时，把总量视为 [legacyDeviceId] 的记录。
  Map<String, DevicePlayTime> get deviceBreakdown {
    if (perDevice.isNotEmpty) return perDevice;
    if (playMs <= 0 && playCount <= 0) {
      return const <String, DevicePlayTime>{};
    }
    return <String, DevicePlayTime>{
      legacyDeviceId: DevicePlayTime(ms: playMs, count: playCount),
    };
  }

  /// 某台设备贡献的游玩时长（秒）。
  int secondsOf(String deviceId) => deviceBreakdown[deviceId]?.seconds ?? 0;

  /// 某台设备贡献的游玩时长（毫秒）。
  int msOf(String deviceId) => deviceBreakdown[deviceId]?.ms ?? 0;

  /// 某台设备贡献的启动次数。
  int countOf(String deviceId) => deviceBreakdown[deviceId]?.count ?? 0;

  /// 是否包含旧版本迁移而来的数据。
  bool get hasLegacyData =>
      perDevice.isEmpty
      ? playMs > 0 || playCount > 0
      : perDevice.containsKey(legacyDeviceId);

  static ({int ms, int count}) _totalOf(
    Map<String, DevicePlayTime> devices,
  ) {
    var ms = 0;
    var count = 0;
    for (final item in devices.values) {
      ms += item.ms;
      count += item.count;
    }
    return (ms: ms, count: count);
  }

  PlayStats copyWith({
    int? playMs,
    int? playSeconds,
    int? playCount,
    String? lastPlayed,
    String? gameName,
    String? platform,
    bool? completed,
    String? completedAt,
    bool clearCompletedAt = false,
    Map<String, DevicePlayTime>? perDevice,
  }) {
    final devices = perDevice ?? this.perDevice;
    final totals = perDevice == null ? null : _totalOf(devices);
    final nextMs =
        totals?.ms ??
        playMs ??
        (playSeconds != null ? playSeconds * 1000 : this.playMs);
    return PlayStats(
      playMs: nextMs,
      playCount: totals?.count ?? playCount ?? this.playCount,
      lastPlayed: lastPlayed ?? this.lastPlayed,
      gameName: gameName ?? this.gameName,
      platform: platform ?? this.platform,
      completed: completed ?? this.completed,
      completedAt: clearCompletedAt
          ? null
          : (completedAt ?? this.completedAt),
      perDevice: devices,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'play_ms': playMs,
    // 旧版本 / 其它端只认秒：同时写入，保持向后兼容。
    'play_seconds': playSeconds,
    'play_count': playCount,
    'last_played': lastPlayed,
    'game_name': gameName,
    'platform': platform,
    'completed': completed,
    'completed_at': completedAt,
    if (perDevice.isNotEmpty)
      'per_device': <String, dynamic>{
        for (final entry in perDevice.entries) entry.key: entry.value.toJson(),
      },
  };

  factory PlayStats.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic value) => int.tryParse(value?.toString() ?? '') ?? 0;
    final devices = <String, DevicePlayTime>{};
    final rawDevices = json['per_device'];
    if (rawDevices is Map) {
      rawDevices.forEach((key, value) {
        final id = key.toString().trim();
        if (id.isEmpty || value is! Map) return;
        devices[id] = DevicePlayTime.fromJson(
          Map<String, dynamic>.from(value),
        );
      });
    }
    final storedSeconds = asInt(json['play_seconds']);
    // 毫秒字段优先；旧数据只有秒时按秒换算。
    final storedMs = json['play_ms'] != null
        ? asInt(json['play_ms'])
        : storedSeconds * 1000;
    final storedCount = asInt(json['play_count']);
    // 有明细时以明细之和为准：总量字段可能来自没有明细的旧版本。
    final totals = devices.isEmpty
        ? (ms: storedMs, count: storedCount)
        : _totalOf(devices);
    return PlayStats(
      playMs: totals.ms,
      playCount: totals.count,
      lastPlayed: json['last_played']?.toString(),
      gameName: json['game_name']?.toString(),
      platform: json['platform']?.toString(),
      completed: json['completed'] == true,
      completedAt: json['completed_at']?.toString(),
      perDevice: devices,
    );
  }

  /// 累加一次会话的时长（秒，兼容旧接口）并刷新启动次数与最近游玩时间。
  PlayStats addSession(
    int seconds,
    DateTime playedAt, {
    String? gameName,
    String? platform,
    String deviceId = legacyDeviceId,
  }) => addSessionMs(
    seconds * 1000,
    playedAt,
    gameName: gameName,
    platform: platform,
    deviceId: deviceId,
  );

  /// 累加一次会话的时长（毫秒）：内部按毫秒累计，短会话的零头不会丢失。
  PlayStats addSessionMs(
    int ms,
    DateTime playedAt, {
    String? gameName,
    String? platform,
    String deviceId = legacyDeviceId,
  }) {
    final devices = <String, DevicePlayTime>{...deviceBreakdown};
    final previous = devices[deviceId] ?? const DevicePlayTime();
    devices[deviceId] = previous.plusSessionMs(ms);
    final totals = _totalOf(devices);
    return PlayStats(
      playMs: totals.ms,
      playCount: totals.count,
      perDevice: devices,
      lastPlayed: playedAt.toIso8601String(),
      gameName: (gameName != null && gameName.isNotEmpty)
          ? gameName
          : this.gameName,
      platform: (platform != null && platform.isNotEmpty)
          ? platform
          : this.platform,
      // 累计会话不应丢失通关状态。
      completed: completed,
      completedAt: completedAt,
    );
  }

  /// 与另一份统计合并：逐设备取较大值后再汇总，避免丢弃其它设备的时长。
  PlayStats mergeWith(PlayStats other) {
    final devices = <String, DevicePlayTime>{...deviceBreakdown};
    other.deviceBreakdown.forEach((id, incoming) {
      final existing = devices[id];
      devices[id] = existing == null
          ? incoming
          : existing.mergedWith(incoming);
    });
    final totals = _totalOf(devices);
    return PlayStats(
      playMs: totals.ms,
      playCount: totals.count,
      perDevice: devices,
      lastPlayed: _laterIso(lastPlayed, other.lastPlayed),
      gameName: gameName ?? other.gameName,
      platform: platform ?? other.platform,
      completed: completed || other.completed,
      completedAt: _earlierIso(completedAt, other.completedAt),
    );
  }

  /// 移除某台设备的统计归属（用于「移除旧设备」后重新汇总）。
  PlayStats withoutDevice(String deviceId) {
    final breakdown = deviceBreakdown;
    if (!breakdown.containsKey(deviceId)) return this;
    final devices = <String, DevicePlayTime>{...breakdown}..remove(deviceId);
    final totals = _totalOf(devices);
    return PlayStats(
      playMs: totals.ms,
      playCount: totals.count,
      perDevice: devices,
      lastPlayed: lastPlayed,
      gameName: gameName,
      platform: platform,
      completed: completed,
      completedAt: completedAt,
    );
  }

  static String? _laterIso(String? a, String? b) {
    if (a == null || a.isEmpty) return b;
    if (b == null || b.isEmpty) return a;
    final ta = DateTime.tryParse(a);
    final tb = DateTime.tryParse(b);
    if (ta == null) return b;
    if (tb == null) return a;
    return tb.isAfter(ta) ? b : a;
  }

  static String? _earlierIso(String? a, String? b) {
    if (a == null || a.isEmpty) return b;
    if (b == null || b.isEmpty) return a;
    final ta = DateTime.tryParse(a);
    final tb = DateTime.tryParse(b);
    if (ta == null) return b;
    if (tb == null) return a;
    return tb.isBefore(ta) ? b : a;
  }
}

/// 游玩时长的人类可读格式化工具（对应参考项目的 GameUtils.formatPlayTime）。
class PlayTimeFormat {
  const PlayTimeFormat._();

  /// 把秒数格式化为中文短文本，例如 `45 秒`、`12 分钟`、`2 小时 5 分钟`。
  static String format(int seconds) {
    if (seconds <= 0) return '0 秒';
    final duration = Duration(seconds: seconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final secs = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return minutes > 0 ? '$hours 小时 $minutes 分钟' : '$hours 小时';
    }
    if (minutes > 0) {
      return secs > 0 ? '$minutes 分钟 $secs 秒' : '$minutes 分钟';
    }
    return '$secs 秒';
  }

  /// 紧凑格式，用于卡片角标，例如 `12分`、`2时`、`45秒`。
  static String compact(int seconds) {
    if (seconds <= 0) return '0秒';
    final duration = Duration(seconds: seconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final secs = duration.inSeconds.remainder(60);
    if (hours > 0) return minutes > 0 ? '$hours时$minutes分' : '$hours时';
    if (minutes > 0) return '$minutes分';
    return '$secs秒';
  }

  /// 最近游玩时间的友好展示（今天/昨天/日期）。
  static String lastPlayedLabel(DateTime? time) {
    if (time == null) return '尚未游玩';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(time.year, time.month, time.day);
    final diffDays = today.difference(day).inDays;
    if (diffDays == 0) return '今天游玩';
    if (diffDays == 1) return '昨天游玩';
    if (diffDays < 7) return '$diffDays 天前游玩';
    return '${time.year}-${_two(time.month)}-${_two(time.day)}';
  }

  static String _two(int value) => value.toString().padLeft(2, '0');
}