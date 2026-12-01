/// 单款游戏的游玩统计（持久化到 SharedPreferences）。
///
/// 参考 neostation-frontend 的 `play_time`（累计秒数）+ `last_played` 设计，
/// 但本项目不使用 SQLite，而是以 JSON 形式按游戏稳定 ID 存到偏好设置中。
class PlayStats {
  /// 累计游玩时长（秒）。
  final int playSeconds;

  /// 启动次数。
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

  const PlayStats({
    this.playSeconds = 0,
    this.playCount = 0,
    this.lastPlayed,
    this.gameName,
    this.platform,
    this.completed = false,
    this.completedAt,
  });

  DateTime? get lastPlayedAt {
    final raw = lastPlayed;
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  PlayStats copyWith({
    int? playSeconds,
    int? playCount,
    String? lastPlayed,
    String? gameName,
    String? platform,
    bool? completed,
    String? completedAt,
    bool clearCompletedAt = false,
  }) {
    return PlayStats(
      playSeconds: playSeconds ?? this.playSeconds,
      playCount: playCount ?? this.playCount,
      lastPlayed: lastPlayed ?? this.lastPlayed,
      gameName: gameName ?? this.gameName,
      platform: platform ?? this.platform,
      completed: completed ?? this.completed,
      completedAt:
          clearCompletedAt ? null : (completedAt ?? this.completedAt),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'play_seconds': playSeconds,
        'play_count': playCount,
        'last_played': lastPlayed,
        'game_name': gameName,
        'platform': platform,
        'completed': completed,
        'completed_at': completedAt,
      };

  factory PlayStats.fromJson(Map<String, dynamic> json) {
    return PlayStats(
      playSeconds: int.tryParse(json['play_seconds']?.toString() ?? '') ?? 0,
      playCount: int.tryParse(json['play_count']?.toString() ?? '') ?? 0,
      lastPlayed: json['last_played']?.toString(),
      gameName: json['game_name']?.toString(),
      platform: json['platform']?.toString(),
      completed: json['completed'] == true,
      completedAt: json['completed_at']?.toString(),
    );
  }

  /// 累加一次会话的时长并刷新启动次数、最近游玩时间与展示名。
  PlayStats addSession(
    int seconds,
    DateTime playedAt, {
    String? gameName,
    String? platform,
  }) {
    return PlayStats(
      playSeconds: playSeconds + (seconds < 0 ? 0 : seconds),
      playCount: playCount + 1,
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
