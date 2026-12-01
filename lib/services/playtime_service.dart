import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../models/library.dart';
import '../models/play_stats.dart';
import 'preferences_service.dart';

/// 一次进行中的会话快照（持久化，用于应用被系统杀死后的恢复）。
class _ActiveSession {
  final String gameKey;
  final String platform;
  final String gameName;
  final DateTime startedAt;
  int savedSeconds;

  _ActiveSession({
    required this.gameKey,
    required this.platform,
    required this.gameName,
    required this.startedAt,
    this.savedSeconds = 0,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'game_key': gameKey,
        'platform': platform,
        'game_name': gameName,
        'started_at': startedAt.toIso8601String(),
        'saved_seconds': savedSeconds,
      };

  factory _ActiveSession.fromJson(Map<String, dynamic> json) {
    return _ActiveSession(
      gameKey: (json['game_key'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      gameName: (json['game_name'] ?? '').toString(),
      startedAt:
          DateTime.tryParse((json['started_at'] ?? '').toString()) ??
              DateTime.now(),
      savedSeconds:
          int.tryParse(json['saved_seconds']?.toString() ?? '') ?? 0,
    );
  }
}

/// 游戏游玩时长统计服务（单例）。
///
/// 模拟器是独立 App：本应用拉起模拟器后会退到后台，用户实际游玩发生在
/// 模拟器前台。因此这里**按墙钟时间（DateTime）计时**，而不是只统计本应用
/// 在前台的时间——否则一退到后台计时就暂停，游玩时长永远接近 0。
///
/// - 启动游戏时 [startSession]，回到应用时 [endSession] 结算；
/// - 每 15 秒把当前已游玩秒数写入会话快照，应用 / 模拟器被任务管理器杀死后，
///   下次启动可通过 [recoverInterruptedSession] 补登已保存的时长；
/// - 单次会话设 [maxSessionSeconds] 上限，避免忘记退出、整夜挂机导致时长虚高；
/// - 短于 [minSessionSeconds] 的会话视为误启动，不计入累计时长（但仍清空快照）。
class PlaytimeService extends ChangeNotifier with WidgetsBindingObserver {
  PlaytimeService._({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now {
    WidgetsBinding.instance.addObserver(this);
  }

  static final PlaytimeService instance = PlaytimeService._();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
        onAppPaused();
        break;
      case AppLifecycleState.resumed:
        onAppResumed();
        break;
      default:
        break;
    }
  }

  /// 小于该秒数的会话视为失败/误启动，不计入统计。
  static const int minSessionSeconds = 5;

  /// 单次会话的计时上限：超过后按该值结算，避免挂机 / 忘记退出导致时长虚高。
  static const int maxSessionSeconds = 8 * 60 * 60;

  /// 增量持久化会话快照的间隔。
  static const Duration _persistInterval = Duration(seconds: 15);

  /// 可注入的时钟，便于测试控制时间；生产环境使用系统墙钟。
  final DateTime Function() _clock;

  Timer? _timer;
  _ActiveSession? _session;

  /// 内存缓存的全部统计（gameKey -> PlayStats）。
  Map<String, PlayStats> _stats = <String, PlayStats>{};
  bool _loaded = false;

  /// 测试入口：注入自定义时钟；默认使用 [DateTime.now]。
  factory PlaytimeService.test({DateTime Function()? clock}) {
    return PlaytimeService._(clock: clock ?? DateTime.now);
  }

  bool get hasActiveSession => _session != null;

  /// 生成游戏的稳定标识：优先 UUID，缺失时退回 平台 + ROM 相对路径。
  static String gameKeyOf(PlatformLibrary platform, GameEntry game) {
    final id = game.id;
    if (id != null && id.trim().isNotEmpty) return 'id:${id.trim()}';
    return 'rom:${platform.platform}/${game.file}';
  }

  /// 读取全部统计（带缓存）。
  Future<Map<String, PlayStats>> _allStats() async {
    if (_loaded) return _stats;
    final raw = await PreferencesService.playStats;
    final result = <String, PlayStats>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is Map) {
              result[key.toString()] =
                  PlayStats.fromJson(Map<String, dynamic>.from(value));
            }
          });
        }
      } catch (_) {
        result.clear();
      }
    }
    _stats = result;
    _loaded = true;
    return _stats;
  }

  Future<void> _writeStats() async {
    final map = <String, dynamic>{
      for (final entry in _stats.entries) entry.key: entry.value.toJson(),
    };
    await PreferencesService.setPlayStats(jsonEncode(map));
  }

  /// 单款游戏的统计；无记录时返回零值。
  Future<PlayStats> statsFor(String gameKey) async {
    final all = await _allStats();
    return all[gameKey] ?? const PlayStats();
  }

  /// 批量读取统计：只加载一次缓存，再逐键查表。
  ///
  /// 界面渲染一屏游戏时，逐个 await [statsFor] 会串行调度 N 次异步操作；
  /// 列表 / 轮播应统一走这里，一次拿到整批结果。[gameKeys] 中无记录的键
  /// 返回零值，调用方可直接 `result[key]` 取值。
  Future<Map<String, PlayStats>> statsForKeys(Iterable<String> gameKeys) async {
    final all = await _allStats();
    final result = <String, PlayStats>{};
    for (final key in gameKeys) {
      result[key] = all[key] ?? const PlayStats();
    }
    return result;
  }

  /// 同步读取缓存中的统计（需先调用过 [load] 或任一统计接口）。
  PlayStats? cachedStatsFor(String gameKey) => _stats[gameKey];

  /// 预加载统计，供界面在首帧前准备数据。
  Future<void> load() => _allStats();

  /// 聚合统计：总时长、总启动次数、有记录的游戏数。
  Future<PlayStatsSummary> summary() async {
    final all = await _allStats();
    var seconds = 0;
    var launches = 0;
    for (final stat in all.values) {
      seconds += stat.playSeconds;
      launches += stat.playCount;
    }
    final playedGames = all.values.where((s) => s.playCount > 0).length;
    return PlayStatsSummary(
      totalSeconds: seconds,
      totalLaunches: launches,
      playedGames: playedGames,
      totalGames: all.length,
    );
  }

  /// 最近游玩的游戏条目（按最近游玩时间倒序），用于生涯页。
  Future<List<PlayStatsEntry>> recent({int limit = 20}) async {
    final all = await _allStats();
    final entries = <PlayStatsEntry>[
      for (final entry in all.entries)
        PlayStatsEntry(gameKey: entry.key, stats: entry.value),
    ]..sort((a, b) {
        final ta = a.stats.lastPlayedAt?.millisecondsSinceEpoch ?? 0;
        final tb = b.stats.lastPlayedAt?.millisecondsSinceEpoch ?? 0;
        return tb.compareTo(ta);
      });
    return entries.take(limit).toList();
  }

  /// 导出全部游玩统计（gameKey -> 统计 JSON），用于账户云备份。
  Future<Map<String, dynamic>> exportStats() async {
    final all = await _allStats();
    return <String, dynamic>{
      for (final entry in all.entries) entry.key: entry.value.toJson(),
    };
  }

  /// 导入账户备份：按游戏合并，保留更长时长、更多启动次数、
  /// 更晚的最近游玩时间以及已有的通关记录。返回发生变化的条目数。
  Future<int> importStats(Map<String, dynamic> data) async {
    final all = await _allStats();
    var changed = 0;
    data.forEach((key, value) {
      if (value is! Map) return;
      final incoming =
          PlayStats.fromJson(Map<String, dynamic>.from(value));
      final existing = all[key];
      if (existing == null) {
        all[key] = incoming;
        changed++;
        return;
      }
      final merged = PlayStats(
        playSeconds: existing.playSeconds > incoming.playSeconds
            ? existing.playSeconds
            : incoming.playSeconds,
        playCount: existing.playCount > incoming.playCount
            ? existing.playCount
            : incoming.playCount,
        lastPlayed: _laterIso(existing.lastPlayed, incoming.lastPlayed),
        gameName: existing.gameName ?? incoming.gameName,
        platform: existing.platform ?? incoming.platform,
        completed: existing.completed || incoming.completed,
        completedAt: existing.completedAt ?? incoming.completedAt,
      );
      if (merged.toJson().toString() != existing.toJson().toString()) {
        changed++;
        all[key] = merged;
      }
    });
    if (changed > 0) {
      _stats = all;
      await _writeStats();
      notifyListeners();
    }
    return changed;
  }

  /// 标记或取消某款游戏的通关状态。
  Future<PlayStats> setCompleted(String gameKey, bool completed) async {
    final all = await _allStats();
    final previous = all[gameKey] ?? const PlayStats();
    final updated = completed
        ? previous.copyWith(
            completed: true,
            completedAt: DateTime.now().toIso8601String(),
          )
        : previous.copyWith(completed: false, clearCompletedAt: true);
    all[gameKey] = updated;
    _stats = all;
    await _writeStats();
    notifyListeners();
    return updated;
  }

  /// 批量标记 / 取消通关：一次落盘并只通知一次，供游戏库批量操作使用。
  Future<void> setCompletedMany(
    Iterable<String> gameKeys,
    bool completed,
  ) async {
    final all = await _allStats();
    final keys = gameKeys.toList();
    if (keys.isEmpty) return;
    final stamp = DateTime.now().toIso8601String();
    for (final key in keys) {
      final previous = all[key] ?? const PlayStats();
      all[key] = completed
          ? previous.copyWith(completed: true, completedAt: stamp)
          : previous.copyWith(completed: false, clearCompletedAt: true);
    }
    _stats = all;
    await _writeStats();
    notifyListeners();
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

  /// 当前会话自启动以来已经游玩的秒数（受 [maxSessionSeconds] 上限约束）。
  int _elapsedSeconds() {
    final session = _session;
    if (session == null) return 0;
    final diff = _clock().difference(session.startedAt).inSeconds;
    if (diff <= 0) return 0;
    return diff.clamp(0, maxSessionSeconds);
  }

  /// 启动一次游戏会话。
  Future<void> startSession(PlatformLibrary platform, GameEntry game) async {
    // 已有会话时先结算上一个，避免重复计时。
    if (_session != null) {
      await endSession();
    }
    final key = gameKeyOf(platform, game);
    final name = game.name.isNotEmpty ? game.name : game.file;
    final session = _ActiveSession(
      gameKey: key,
      platform: platform.platform,
      gameName: name,
      startedAt: _clock(),
    );
    _session = session;
    await _persistSession();
    _timer?.cancel();
    // 应用退到后台后周期定时器仍会触发，保证游玩过程中持续落盘，
    // 这样即使模拟器 / 本应用被任务管理器杀死，也只丢失最近不到 15 秒。
    _timer = Timer.periodic(_persistInterval, (_) => _persistSession());
  }

  /// 增量保存当前会话快照（含已计时秒数），防止进程被杀后丢失。
  Future<void> _persistSession() async {
    final session = _session;
    if (session == null) return;
    session.savedSeconds = _elapsedSeconds();
    await PreferencesService.setActivePlaySession(
      jsonEncode(session.toJson()),
    );
  }

  /// 应用退到后台：立即落盘当前秒数，但**不暂停计时**（用户正在模拟器里游玩）。
  Future<void> onAppPaused() async {
    if (_session == null) return;
    await _persistSession();
  }

  /// 应用回到前台：墙钟计时无需恢复动作，这里仅触发一次落盘以校准秒数。
  void onAppResumed() {
    if (_session == null) return;
    _persistSession();
  }

  /// 结束当前会话并把时长计入统计。
  ///
  /// [abandon] 为 true 时只清理会话、不计入时长（用于启动失败）。
  Future<void> endSession({bool abandon = false}) async {
    final session = _session;
    final seconds = session == null ? 0 : _elapsedSeconds();
    _timer?.cancel();
    _timer = null;
    _session = null;
    await PreferencesService.setActivePlaySession(null);
    if (session == null || abandon) return;

    if (seconds < minSessionSeconds) return;

    final all = await _allStats();
    final previous = all[session.gameKey] ?? const PlayStats();
    all[session.gameKey] = previous.addSession(
      seconds,
      _clock(),
      gameName: session.gameName,
      platform: session.platform,
    );
    _stats = all;
    await _writeStats();
    notifyListeners();
  }

  /// 恢复上次未正常结束的会话（应用 / 模拟器在游戏中被任务管理器杀死）。
  ///
  /// 快照里周期性保存了已游玩秒数，这里直接按该秒数补登一次。
  Future<void> recoverInterruptedSession() async {
    final raw = await PreferencesService.activePlaySession;
    await PreferencesService.setActivePlaySession(null);
    if (raw == null || raw.isEmpty) return;
    try {
      final session =
          _ActiveSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (session.gameKey.isEmpty) return;
      final seconds = session.savedSeconds.clamp(0, maxSessionSeconds);
      if (seconds < minSessionSeconds) return;
      final all = await _allStats();
      final previous = all[session.gameKey] ?? const PlayStats();
      all[session.gameKey] = previous.addSession(
        seconds,
        _clock(),
        gameName: session.gameName,
        platform: session.platform,
      );
      _stats = all;
      await _writeStats();
      notifyListeners();
    } catch (_) {
      // 快照损坏时直接忽略，不影响正常使用。
    }
  }
}

/// 跨游戏的聚合统计。
class PlayStatsSummary {
  final int totalSeconds;
  final int totalLaunches;
  final int playedGames;
  final int totalGames;

  const PlayStatsSummary({
    required this.totalSeconds,
    required this.totalLaunches,
    required this.playedGames,
    required this.totalGames,
  });
}

/// 生涯列表中的单条记录。
class PlayStatsEntry {
  final String gameKey;
  final PlayStats stats;

  const PlayStatsEntry({required this.gameKey, required this.stats});
}
