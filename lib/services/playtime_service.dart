import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../models/library.dart';
import '../models/play_stats.dart';
import 'device_identity.dart';
import 'play_clock.dart';
import 'preferences_service.dart';
import 'usage_access_service.dart';

/// 一次进行中的会话快照（持久化，用于应用被系统杀死后的恢复）。
class _ActiveSession {
  final String gameKey;
  final String platform;
  final String gameName;
  final DateTime startedAt;

  /// 启动时刻的墙钟毫秒：仅用于跨重启推算与问题排查，正常计时不使用。
  final int startWallMs;

  /// 启动时刻的单调时钟（`SystemClock.elapsedRealtime()`，含休眠时间）。
  final int? startElapsedMs;

  /// 启动时所在的开机周期；重启后单调时钟归零，靠它判断能否继续用 elapsed。
  final String? bootId;

  /// 最近一次落盘时的已游玩毫秒数。
  int savedMs;

  int? savedWallMs;
  int? savedElapsedMs;

  /// 进程内单调计时：不受用户改时间 / NTP 校时 / 时区切换影响。
  /// 从快照恢复的会话没有它（也不需要）。
  final Stopwatch stopwatch;

  _ActiveSession({
    required this.gameKey,
    required this.platform,
    required this.gameName,
    required this.startedAt,
    required this.startWallMs,
    this.startElapsedMs,
    this.bootId,
    this.savedMs = 0,
    this.savedWallMs,
    this.savedElapsedMs,
    Stopwatch? stopwatch,
  }) : stopwatch = stopwatch ?? (Stopwatch()..start());

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': 2,
    'game_key': gameKey,
    'platform': platform,
    'game_name': gameName,
    'started_at': startedAt.toIso8601String(),
    'start_wall_ms': startWallMs,
    if (startElapsedMs != null) 'start_elapsed_ms': startElapsedMs,
    if (bootId != null) 'boot_id': bootId,
    'saved_ms': savedMs,
    // 旧版本只认秒：降级运行时仍能读到一个近似值。
    'saved_seconds': savedMs ~/ 1000,
    if (savedWallMs != null) 'saved_wall_ms': savedWallMs,
    if (savedElapsedMs != null) 'saved_elapsed_ms': savedElapsedMs,
  };

  factory _ActiveSession.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic value) => int.tryParse(value?.toString() ?? '') ?? 0;
    final startedAt =
        DateTime.tryParse((json['started_at'] ?? '').toString()) ??
        DateTime.now();
    final savedMs = json['saved_ms'] != null
        ? asInt(json['saved_ms'])
        : asInt(json['saved_seconds']) * 1000;
    return _ActiveSession(
      gameKey: (json['game_key'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      gameName: (json['game_name'] ?? '').toString(),
      startedAt: startedAt,
      startWallMs: json['start_wall_ms'] != null
          ? asInt(json['start_wall_ms'])
          : startedAt.millisecondsSinceEpoch,
      startElapsedMs: json['start_elapsed_ms'] != null
          ? asInt(json['start_elapsed_ms'])
          : null,
      bootId: json['boot_id']?.toString(),
      savedMs: savedMs,
      savedWallMs: json['saved_wall_ms'] != null
          ? asInt(json['saved_wall_ms'])
          : null,
      savedElapsedMs: json['saved_elapsed_ms'] != null
          ? asInt(json['saved_elapsed_ms'])
          : null,
    );
  }
}

/// 游戏游玩时长统计服务（单例）。
///
/// 模拟器是独立 App：本应用拉起模拟器后会退到后台，用户实际游玩发生在
/// 模拟器前台。因此计时**跨应用继续进行**，而不是只统计本应用在前台的时长。
///
/// 计时精度：
/// - 优先使用单调时钟（`SystemClock.elapsedRealtime()` + 进程内 [Stopwatch]），
///   用户改时间、NTP 校时、时区切换都不会造成跳变；
/// - 墙钟只用于跨重启兜底，并用开机周期 `bootId` 校验，避免拿旧 anchor 推算；
/// - 内部按毫秒累计，不再每次会话截断到整秒。
///
/// 会话生命周期：
/// - 启动游戏时 [startSession]，回到应用时 [endSession] 结算；
/// - 每 5 秒把已游玩毫秒数写入快照，进程被杀后最多丢失 5 秒；
/// - 获得「使用情况访问」权限时，后台轮询模拟器是否仍在前台，
///   用户切到桌面 / 其它 App 后立即结算，而不是一直走到上限；
/// - 单次会话设 [maxSessionMs] 上限，避免忘记退出、整夜挂机导致时长虚高；
/// - 短于 [minSessionMs] 的会话视为误启动，不计入累计时长（但仍清空快照）。
class PlaytimeService extends ChangeNotifier with WidgetsBindingObserver {
  PlaytimeService._({
    DateTime Function()? clock,
    int Function()? monotonic,
    PlayClock? playClock,
  }) : _clock = clock ?? DateTime.now,
       _injectedClock = clock != null,
       _monotonic = monotonic,
       _playClock = playClock {
    WidgetsBinding.instance.addObserver(this);
  }

  static final PlaytimeService instance = PlaytimeService._(
    playClock: const PlayClock(),
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
        unawaited(onAppPaused());
        break;
      case AppLifecycleState.resumed:
        onAppResumed();
        break;
      default:
        break;
    }
  }

  /// 小于该秒数的会话视为失败/误启动，不计入统计（默认值，可在设置中调整）。
  static const int defaultMinSessionSeconds = 5;

  /// 单次会话的计时上限：超过后按该值结算（默认值，可在设置中调整）。
  static const int defaultMaxSessionSeconds = 8 * 60 * 60;

  /// 兼容旧调用：默认阈值别名。
  static const int minSessionSeconds = defaultMinSessionSeconds;
  static const int maxSessionSeconds = defaultMaxSessionSeconds;

  /// 增量持久化会话快照的间隔。
  static const Duration persistInterval = Duration(seconds: 5);

  /// 后台轮询前台应用的间隔；两次未命中才判定离开，兼顾误判与实时性。
  static const Duration _guardInterval = Duration(seconds: 10);

  /// 模拟器冷启动宽限：刚开始的若干个 tick 内不判定「已离开」。
  static const int _guardGraceTicks = 6;

  /// 连续多少次查询不到模拟器在前台才结算（切到桌面 / 其它 App）。
  static const int _guardMissLimit = 2;

  /// 可注入的时钟，便于测试控制时间；生产环境使用系统墙钟。
  final DateTime Function() _clock;

  /// 是否注入了墙钟（测试模式）：此时按注入时钟计算，便于模拟时间流逝。
  final bool _injectedClock;

  /// 可注入的单调时钟（测试模式），优先于墙钟 / Stopwatch。
  final int Function()? _monotonic;

  /// 原生单调时钟探针；测试 / 桌面环境为空，自动退回 [Stopwatch]。
  final PlayClock? _playClock;

  /// 最近一次原生采样，用于跨进程计时校准。
  ClockSample? _latestSample;

  Timer? _timer;
  _ActiveSession? _session;

  /// 会话代数：每次启动 / 结算递增，用于识别「落盘期间会话已变化」的竞态。
  int _sessionEpoch = 0;

  // 后台前台检测
  Timer? _guardTimer;
  String? _guardPackage;
  int _guardTicks = 0;
  int _guardMisses = 0;
  int _lastConfirmedMs = 0;

  /// 内存缓存的全部统计（gameKey -> PlayStats）。
  Map<String, PlayStats> _stats = <String, PlayStats>{};
  bool _loaded = false;

  /// 按日活动的内存缓存：日期（yyyy-MM-dd）-> 游戏键 -> 毫秒数。
  ///
  /// 只服务生涯页的柱状图 / 热力图，独立于 [PlayStats] 持久化，
  /// 不参与账号同步，避免把逐日明细塞进云端载荷。
  Map<String, Map<String, int>>? _daily;
  bool _dailyLoaded = false;

  /// 逐日活动保留天数：覆盖一整年热力图再留一点余量。
  static const int _dailyRetentionDays = 400;

  /// 当前生效的最短计入时长（毫秒）。
  int _minSessionMs = defaultMinSessionSeconds * 1000;

  /// 当前生效的单次会话上限（毫秒）。
  int _maxSessionMs = defaultMaxSessionSeconds * 1000;

  int get minSessionMs => _minSessionMs;
  int get maxSessionMs => _maxSessionMs;

  /// 测试入口：注入自定义时钟；默认使用 [DateTime.now]。
  ///
  /// [monotonic] 可用于模拟单调时钟（墙钟回拨场景），单位为毫秒。
  factory PlaytimeService.test({
    DateTime Function()? clock,
    int Function()? monotonic,
  }) {
    return PlaytimeService._(
      clock: clock ?? DateTime.now,
      monotonic: monotonic,
    );
  }

  bool get hasActiveSession => _session != null;

  /// 从设置读取最短 / 最长会话阈值。
  Future<void> _loadLimits() async {
    final minSeconds = await PreferencesService.playtimeMinSessionSeconds;
    final maxMinutes = await PreferencesService.playtimeMaxSessionMinutes;
    _minSessionMs = minSeconds.clamp(0, 600) * 1000;
    _maxSessionMs = maxMinutes.clamp(1, 24 * 60) * 60 * 1000;
  }

  /// 设置变更后重新加载阈值（不需要重启应用）。
  Future<void> reloadLimits() async {
    await _loadLimits();
    notifyListeners();
  }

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
              result[key.toString()] = PlayStats.fromJson(
                Map<String, dynamic>.from(value),
              );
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

  /// 超过该条目数时把整包 JSON 编码放到后台 isolate，避免长库卡主线程。
  static const int _isolateEncodeThreshold = 64;

  Future<void>? _writeInflight;
  bool _writeScheduled = false;

  Future<void> _writeStats() {
    // 连续结算 / 批量导入时可能多次触发写入：合并成一次整包序列化，
    // 但保证写入的始终是最新状态（循环里重新取快照）。
    _writeScheduled = true;
    final running = _writeInflight;
    if (running != null) return running;
    final future = _drainWrites();
    _writeInflight = future;
    return future;
  }

  Future<void> _drainWrites() async {
    try {
      while (_writeScheduled) {
        _writeScheduled = false;
        final map = <String, dynamic>{
          for (final entry in _stats.entries) entry.key: entry.value.toJson(),
        };
        final encoded = map.length >= _isolateEncodeThreshold
            ? await Isolate.run(() => jsonEncode(map))
            : jsonEncode(map);
        await PreferencesService.setPlayStats(encoded);
      }
    } finally {
      _writeInflight = null;
    }
  }

  static String _dayKey(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)}';
  }

  /// 读取按日游玩活动（日期 -> 游戏键 -> 毫秒），供生涯页图表使用。
  Future<Map<String, Map<String, int>>> dailyActivity() async {
    final all = await _allDaily();
    return <String, Map<String, int>>{
      for (final entry in all.entries)
        entry.key: Map<String, int>.unmodifiable(entry.value),
    };
  }

  Future<Map<String, Map<String, int>>> _allDaily() async {
    if (_dailyLoaded) return _daily!;
    final raw = await PreferencesService.playDailyActivity;
    final result = <String, Map<String, int>>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is! Map) return;
            final games = <String, int>{};
            value.forEach((gameKey, ms) {
              final parsed = int.tryParse(ms?.toString() ?? '') ?? 0;
              if (parsed > 0) games[gameKey.toString()] = parsed;
            });
            if (games.isNotEmpty) result[key.toString()] = games;
          });
        }
      } catch (_) {
        result.clear();
      }
    }
    _daily = result;
    _dailyLoaded = true;
    return _daily!;
  }

  /// 记一笔逐日活动；超出保留窗口的日期顺手清掉，避免无限增长。
  Future<void> _recordDaily(int ms, DateTime playedAt, String gameKey) async {
    if (ms <= 0 || gameKey.isEmpty) return;
    try {
      final all = await _allDaily();
      final day = _dayKey(playedAt);
      final games = all.putIfAbsent(day, () => <String, int>{});
      games[gameKey] = (games[gameKey] ?? 0) + ms;
      final cutoff = _dayKey(
        playedAt.subtract(const Duration(days: _dailyRetentionDays)),
      );
      final now = _dayKey(_clock());
      all.removeWhere(
        (key, _) => key.compareTo(cutoff) < 0 || key.compareTo(now) > 0,
      );
      await PreferencesService.setPlayDailyActivity(jsonEncode(all));
    } catch (_) {
      // 逐日统计属于附加信息，写入失败不影响累计时长。
    }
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
  Future<void> load() async {
    await _loadLimits();
    await _allStats();
  }

  /// 聚合统计：总时长、总启动次数、有记录的游戏数。
  Future<PlayStatsSummary> summary() async {
    final all = await _allStats();
    var ms = 0;
    var launches = 0;
    for (final stat in all.values) {
      ms += stat.playMs;
      launches += stat.playCount;
    }
    final playedGames = all.values.where((s) => s.playCount > 0).length;
    return PlayStatsSummary(
      totalSeconds: ms ~/ 1000,
      totalLaunches: launches,
      playedGames: playedGames,
      totalGames: all.length,
    );
  }

  /// 各平台的累计游玩秒数（平台名 -> 秒），供生涯页平台分布环图使用。
  Future<Map<String, int>> platformTotals() async {
    final all = await _allStats();
    final totals = <String, int>{};
    for (final stat in all.values) {
      if (stat.playMs <= 0) continue;
      final name = (stat.platform ?? '').trim();
      final label = name.isEmpty ? '未知平台' : name;
      totals[label] = (totals[label] ?? 0) + stat.playSeconds;
    }
    return totals;
  }

  /// 最近游玩的游戏条目（按最近游玩时间倒序），用于生涯页。
  Future<List<PlayStatsEntry>> recent({int limit = 20}) async {
    final all = await _allStats();
    final entries =
        <PlayStatsEntry>[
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

  /// 导入账户备份：按游戏、按设备合并。
  ///
  /// 每台设备的累计值取较大者再求和，这样「A 机 10 小时 + B 机 5 小时」
  /// 合并后是 15 小时，而不是被 max 压成 10 小时。返回发生变化的条目数。
  Future<int> importStats(Map<String, dynamic> data) async {
    final all = await _allStats();
    // 已被用户移除的设备不再参与导入，否则云端旧数据会把它「复活」。
    final forgotten = await PreferencesService.profileForgottenDevices;
    var changed = 0;
    data.forEach((key, value) {
      if (value is! Map) return;
      var incoming = PlayStats.fromJson(Map<String, dynamic>.from(value));
      for (final deviceId in forgotten) {
        incoming = incoming.withoutDevice(deviceId);
      }
      final existing = all[key];
      if (existing == null) {
        all[key] = incoming;
        changed++;
        return;
      }
      final merged = existing.mergeWith(incoming);
      if (jsonEncode(merged.toJson()) != jsonEncode(existing.toJson())) {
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

  /// 移除某台设备在统计中的归属（设备管理里「移除设备」时调用）。
  ///
  /// 只删除该设备贡献的部分，其余设备的时长保持不变；旧版本迁移数据
  /// 归属于 [legacyDeviceId]，也可通过它清理。返回受影响条目数。
  Future<int> dropDevice(String deviceId) async {
    if (deviceId.isEmpty) return 0;
    final all = await _allStats();
    var changed = 0;
    for (final key in all.keys.toList()) {
      final stats = all[key]!;
      final next = stats.withoutDevice(deviceId);
      if (jsonEncode(next.toJson()) != jsonEncode(stats.toJson())) {
        all[key] = next;
        changed++;
      }
    }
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

  /// 当前设备的统计归属 ID，用于 playStats.perDevice。
  Future<String> _deviceId() async {
    final stored = await PreferencesService.deviceId;
    if (stored != null && stored.trim().isNotEmpty) return stored.trim();
    return DeviceIdentity.ensureId();
  }

  /// 刷新原生单调时钟样本（失败时保留上一次样本）。
  Future<void> _refreshNativeSample() async {
    final probe = _playClock;
    if (probe == null) return;
    try {
      final sample = await probe.sample();
      if (sample.elapsedMs != null) _latestSample = sample;
    } catch (_) {
      // 平台通道不可用（桌面 / 测试环境）时退回进程内计时。
    }
  }

  /// 原生 elapsed 相对会话启动的差值；跨开机周期或数据缺失时返回 null。
  int? _nativeElapsedMs(_ActiveSession session) {
    final start = session.startElapsedMs;
    final sample = _latestSample;
    if (start == null || sample?.elapsedMs == null) return null;
    final sampleBoot = sample!.bootId;
    if (session.bootId != null &&
        sampleBoot != null &&
        sampleBoot != session.bootId) {
      // 中途重启过：elapsed 已归零，不能再用它推算。
      return null;
    }
    final diff = sample.elapsedMs! - start;
    return diff >= 0 ? diff : null;
  }

  /// 当前会话已游玩的毫秒数（受 [maxSessionMs] 上限约束）。
  ///
  /// 单调时钟优先：原生 `elapsedRealtime` 或进程内 [Stopwatch] 都不受墙钟
  /// 调整影响，墙钟只在两者都拿不到的极端情况下兜底。
  int _elapsedMs() {
    final session = _session;
    if (session == null) return 0;
    int ms;
    final injected = _monotonic;
    if (injected != null) {
      ms = injected();
    } else if (_injectedClock) {
      // 测试模式：按注入的墙钟推算，便于模拟时间流逝。
      ms = _clock().difference(session.startedAt).inMilliseconds;
    } else {
      ms = session.stopwatch.elapsedMilliseconds;
      final native = _nativeElapsedMs(session);
      // elapsedRealtime 包含休眠时间，Stopwatch 不包含，取较大者更准确。
      if (native != null) ms = math.max(ms, native);
      if (ms <= 0) {
        ms = _clock().difference(session.startedAt).inMilliseconds;
      }
    }
    if (ms < 0) return 0;
    return math.min(ms, _maxSessionMs);
  }

  /// 启动一次游戏会话。
  ///
  /// [emulatorPackage] 为模拟器包名：拿到「使用情况访问」权限后据此判断
  /// 模拟器是否仍在前台，用户切走时立即结算。
  Future<void> startSession(
    PlatformLibrary platform,
    GameEntry game, {
    String? emulatorPackage,
  }) async {
    // 已有会话时先结算上一个，避免重复计时。
    if (_session != null) {
      await endSession();
    }
    await _loadLimits();
    await _refreshNativeSample();
    final key = gameKeyOf(platform, game);
    final name = game.name.isNotEmpty ? game.name : game.file;
    final startedAt = _clock();
    final sample = _latestSample;
    final session = _ActiveSession(
      gameKey: key,
      platform: platform.platform,
      gameName: name,
      startedAt: startedAt,
      startWallMs: startedAt.millisecondsSinceEpoch,
      startElapsedMs: sample?.elapsedMs,
      bootId: sample?.bootId,
    );
    _session = session;
    _sessionEpoch++;
    await _persistSession();
    _timer?.cancel();
    // 应用退到后台后周期定时器仍会触发，保证游玩过程中持续落盘，
    // 这样即使模拟器 / 本应用被任务管理器杀死，也只丢失最近几秒。
    _timer = Timer.periodic(
      persistInterval,
      (_) => unawaited(_persistSession()),
    );
    _startForegroundGuard(emulatorPackage);
  }

  /// 增量保存当前会话快照（含已游玩毫秒数），防止进程被杀后丢失。
  Future<void> _persistSession() async {
    final session = _session;
    if (session == null) return;
    final epoch = _sessionEpoch;
    // 先同步把毫秒数写入内存：paused / detached 时框架不会等待异步回调，
    // 内存里的值必须立刻是最新的，落盘再异步完成。
    session.savedMs = _elapsedMs();
    session.savedWallMs = _clock().millisecondsSinceEpoch;
    session.savedElapsedMs = _latestSample?.elapsedMs;
    await PreferencesService.setActivePlaySession(jsonEncode(session.toJson()));
    if (epoch != _sessionEpoch) {
      // 落盘期间会话已结算（或已开始新会话）：按当前状态重写，
      // 避免这条迟到的写入把已清理的快照「复活」，导致下次启动重复计时。
      if (_session != null) {
        unawaited(_persistSession());
      } else {
        await PreferencesService.setActivePlaySession(null);
      }
      return;
    }
    // 采样放在落盘之后：不拖慢快照写入，下一次计算使用新样本。
    await _refreshNativeSample();
  }

  /// 应用退到后台：立即更新内存并落盘，但**不暂停计时**（用户正在模拟器里游玩）。
  Future<void> onAppPaused() async {
    final session = _session;
    if (session == null) return;
    // 同步写内存，保证即使进程马上被回收，快照至少反映了最新的毫秒数。
    session.savedMs = _elapsedMs();
    await _persistSession();
  }

  /// 应用回到前台：计时无需恢复动作，这里仅触发一次落盘以校准时长。
  void onAppResumed() {
    if (_session == null) return;
    unawaited(_persistSession());
  }

  /// 结束当前会话并把时长计入统计。
  ///
  /// [abandon] 为 true 时只清理会话、不计入时长（用于启动失败）。
  /// [msOverride] 用于「已确认离开模拟器」时按最后一次确认的时刻结算，
  /// 避免把切走后的时间也算进去。
  Future<void> endSession({bool abandon = false, int? msOverride}) async {
    final session = _session;
    if (session != null && msOverride == null && !_injectedClock) {
      // 结算前再采一次单调时钟，把最后几秒补上。
      await _refreshNativeSample();
    }
    final ms = session == null ? 0 : (msOverride ?? _elapsedMs());
    _timer?.cancel();
    _timer = null;
    _stopForegroundGuard();
    _session = null;
    _sessionEpoch++;
    await PreferencesService.setActivePlaySession(null);
    if (session == null || abandon) return;

    if (ms < _minSessionMs) return;

    // 最近游玩时间应反映真实游玩结束的时刻，而不是「应用被重新打开」的时刻。
    final playedAt = session.startedAt.add(Duration(milliseconds: ms));
    final all = await _allStats();
    final previous = all[session.gameKey] ?? const PlayStats();
    all[session.gameKey] = previous.addSessionMs(
      ms,
      playedAt,
      gameName: session.gameName,
      platform: session.platform,
      deviceId: await _deviceId(),
    );
    _stats = all;
    await _writeStats();
    await _recordDaily(ms, playedAt, session.gameKey);
    notifyListeners();
  }

  /// 恢复上次未正常结束的会话（应用 / 模拟器在游戏中被任务管理器杀死）。
  ///
  /// 快照里周期性保存了已游玩毫秒数，这里按该值补登；旧快照没有毫秒字段时，
  /// 同一次开机内用单调时钟推算，重启后用墙钟差额兜底。
  Future<void> recoverInterruptedSession() async {
    await _loadLimits();
    final raw = await PreferencesService.activePlaySession;
    await PreferencesService.setActivePlaySession(null);
    if (raw == null || raw.isEmpty) return;
    try {
      final session = _ActiveSession.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      if (session.gameKey.isEmpty) return;
      var ms = session.savedMs;
      if (ms <= 0 && !_injectedClock) {
        await _refreshNativeSample();
        ms = _nativeElapsedMs(session) ??
            _clock().difference(session.startedAt).inMilliseconds;
        if (ms <= 0) {
          // 单调时钟不可用时回退墙钟；bootId 不一致说明已重启，只能信墙钟。
          ms = _clock().difference(session.startedAt).inMilliseconds;
        }
      }
      if (ms < 0) ms = 0;
      ms = math.min(ms, _maxSessionMs);
      if (ms < _minSessionMs) return;
      // 恢复时的结束时刻不能用「现在」：进程被杀后可能隔天才重新打开，
      // 那样会把 lastPlayed 写成恢复时刻，最近游玩排序与时间线全部错位。
      // 优先用最后一次落盘的墙钟时刻（savedWallMs），它最接近真实结束点；
      // 旧快照没有该字段时才退回 startedAt + 已游玩时长。
      final startWallMs = session.startedAt.millisecondsSinceEpoch;
      final savedWallMs = session.savedWallMs;
      final anchorMs = (savedWallMs != null && savedWallMs > startWallMs)
          ? savedWallMs
          : startWallMs + ms;
      final playedAt = DateTime.fromMillisecondsSinceEpoch(
        math.min(anchorMs, startWallMs + ms),
      );
      final all = await _allStats();
      final previous = all[session.gameKey] ?? const PlayStats();
      all[session.gameKey] = previous.addSessionMs(
        ms,
        playedAt,
        gameName: session.gameName,
        platform: session.platform,
        deviceId: await _deviceId(),
      );
      _stats = all;
      await _writeStats();
      await _recordDaily(ms, playedAt, session.gameKey);
      notifyListeners();
    } catch (_) {
      // 快照损坏时直接忽略，不影响正常使用。
    }
  }

  /// 启动后台前台检测：模拟器离开前台后尽快结算，避免一直计时到上限。
  void _startForegroundGuard(String? packageName) {
    _stopForegroundGuard();
    final pkg = (packageName ?? '').trim();
    // 测试模式或拿不到原生能力时不轮询，退回「回到应用时结算」。
    if (pkg.isEmpty || _injectedClock || _playClock == null) return;
    _guardPackage = pkg;
    _guardTicks = 0;
    _guardMisses = 0;
    _lastConfirmedMs = 0;
    _guardTimer = Timer.periodic(
      _guardInterval,
      (_) => unawaited(_pollForeground()),
    );
  }

  void _stopForegroundGuard() {
    _guardTimer?.cancel();
    _guardTimer = null;
    _guardPackage = null;
    _guardTicks = 0;
    _guardMisses = 0;
    _lastConfirmedMs = 0;
  }

  /// 轮询本机前台应用，判断模拟器是否还在前台。
  Future<void> _pollForeground() async {
    final session = _session;
    final pkg = _guardPackage;
    if (session == null || pkg == null) {
      _stopForegroundGuard();
      return;
    }
    if (!await UsageAccessService.hasAccess()) {
      // 没有「使用情况访问」权限就无法判断前台应用，停止轮询。
      _stopForegroundGuard();
      return;
    }
    _guardTicks++;
    final foreground = await UsageAccessService.foregroundPackage(
      windowMs: _guardInterval.inMilliseconds * 4,
    );
    if (foreground == null) return;
    if (foreground == pkg) {
      _guardMisses = 0;
      _lastConfirmedMs = _elapsedMs();
      return;
    }
    // 模拟器冷启动需要时间，宽限期内不判定为「已离开」。
    if (_guardTicks <= _guardGraceTicks) return;
    _guardMisses++;
    if (_guardMisses < _guardMissLimit) return;
    // 以最后一次确认模拟器在前台的时刻结算，切走后的时间不计入。
    final confirmed = _lastConfirmedMs;
    await endSession(msOverride: confirmed > 0 ? confirmed : null);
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