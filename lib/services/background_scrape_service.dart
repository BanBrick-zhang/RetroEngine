import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models/library.dart';
import '../models/scrape_options.dart';
import 'app_log.dart';
import 'library_controller.dart';
import 'preferences_service.dart';
import 'screenscraper_service.dart';

/// 后台搜刮队列中的一个游戏条目。
class ScrapeJob {
  final PlatformLibrary platform;
  final GameEntry game;

  /// 手动搜刮时用户选定的候选；为空则自动匹配（批量搜刮）。
  final ScrapeCandidate? candidate;
  final int? systemId;
  final ScrapeOptions options;

  /// 是否用搜刮结果更新游戏名（手动搜索「不应用翻译名」时为 false）。
  final bool renameGame;

  /// 指定写入的游戏名（应用翻译后的英文名时使用）。
  final String? nameOverride;

  const ScrapeJob({
    required this.platform,
    required this.game,
    this.candidate,
    this.systemId,
    this.options = const ScrapeOptions(),
    this.renameGame = true,
    this.nameOverride,
  });

  /// 跨页面稳定标识，用于展示每个游戏的进度。
  String get key => '${platform.directory}/${game.file}';
}

/// 单个任务的状态。
enum ScrapeTaskState {
  /// 排队等待执行。
  queued,

  /// 正在执行。
  running,

  /// 成功完成。
  success,

  /// 失败（可重试）。
  failed,

  /// 用户取消（不再执行）。
  canceled,
}

/// 任务中心里展示的一条任务记录。
class ScrapeTask {
  ScrapeTask(this.job);

  final ScrapeJob job;

  ScrapeTaskState state = ScrapeTaskState.queued;

  /// 阶段文案，例如「下载封面 40%」。
  String message = '排队中…';

  /// 当前子步骤进度（0~1）。
  double progress = 0;

  /// 失败原因（[state] 为 failed 时有值）。
  String? error;

  /// 结束时间，用于任务中心按时间排序与展示。
  DateTime? finishedAt;

  String get key => job.key;

  String get name => job.game.name.isEmpty ? job.game.file : job.game.name;

  bool get isRunning => state == ScrapeTaskState.running;

  bool get isFailed => state == ScrapeTaskState.failed;

  bool get isFinished =>
      state == ScrapeTaskState.success ||
      state == ScrapeTaskState.failed ||
      state == ScrapeTaskState.canceled;
}

/// 后台队列的当前状态快照（保留给首页进度条与详情页使用）。
class ScrapeStatus {
  final int total;
  final int completed;
  final int success;
  final int failed;
  final int canceled;
  final String currentName;
  final String message;
  final bool running;
  final Map<String, String> statuses;
  final Map<String, double> progresses;

  const ScrapeStatus({
    required this.total,
    required this.completed,
    required this.success,
    required this.failed,
    required this.canceled,
    required this.currentName,
    required this.message,
    required this.running,
    required this.statuses,
    required this.progresses,
  });

  double get progress => total == 0 ? 0 : completed / total;
}

/// 应用级后台搜刮队列。
///
/// 任务提交后不依赖任何页面 State，切换 Tab 或打开其他界面时仍继续执行；
/// 通过 ChangeNotifier 广播阶段文本与下载百分比，供全局进度条、任务中心
/// 和详情页订阅。任务记录会保留失败原因，便于在任务中心重试单项。
class BackgroundScrapeService extends ChangeNotifier {
  static final BackgroundScrapeService instance =
      BackgroundScrapeService._internal();

  BackgroundScrapeService._internal();

  /// 任务记录（按提交顺序），任务中心倒序展示。
  final List<ScrapeTask> _tasks = <ScrapeTask>[];

  /// 待执行队列。
  final Queue<ScrapeTask> _pending = Queue<ScrapeTask>();

  bool _running = false;
  bool _cancelRequested = false;

  /// 用户主动暂停：当前任务跑完后停在队列里，直到 [resume]。
  bool _paused = false;

  /// 当前任务期间被用户单独取消的 key。
  String? _skipKey;

  String _currentName = '';
  String _message = '';

  /// 任务之间的人为间隔，用于给接口留出配额余量。
  int _intervalMs = 700;

  /// 任务记录上限，避免长时间使用后无限增长。
  static const int _maxTasks = 200;

  List<ScrapeTask> get tasks => List<ScrapeTask>.unmodifiable(_tasks);

  bool get isRunning => _running;

  bool get isPaused => _paused;

  /// 排队中（尚未开始）的任务数。
  int get queuedCount => _pending.length;

  int get intervalMs => _intervalMs;

  /// 从设置加载任务间隔；[BackgroundScrapeService] 是单例，只需加载一次。
  Future<void> loadInterval() async {
    _intervalMs = await PreferencesService.scrapeIntervalMs;
    _notify();
  }

  /// 设置任务间隔（毫秒），对后续任务立即生效。
  Future<void> setInterval(int millis) async {
    _intervalMs = millis.clamp(0, 10000).toInt();
    await PreferencesService.setScrapeIntervalMs(_intervalMs);
    _notify();
  }

  /// 暂停队列：当前任务继续跑完，之后停在队列里不再取新任务。
  void pause() {
    if (_paused) return;
    _paused = true;
    _message = '已暂停${_pending.isEmpty ? '' : '，剩余 ${_pending.length} 个任务'}';
    _notify();
  }

  /// 继续执行队列。
  void resume() {
    if (!_paused) return;
    _paused = false;
    _notify();
    if (!_running) unawaited(_run());
  }

  /// 取消单个任务：排队中的立即移除；正在执行的会在当前阶段结束后停止。
  void cancelTask(String key) {
    final pending = _pending.where((t) => t.key == key).toList();
    if (pending.isNotEmpty) {
      final now = DateTime.now();
      for (final task in pending) {
        _pending.remove(task);
        task.state = ScrapeTaskState.canceled;
        task.message = '已取消';
        task.progress = 0;
        task.finishedAt = now;
      }
      _notify();
      return;
    }
    final current = _tasks
        .where((t) => t.key == key && t.isRunning)
        .firstOrNull;
    if (current == null) return;
    // HTTP 请求无法中断，只能等本次下载结束后标记取消。
    _skipKey = key;
    current.message = '正在取消…';
    _notify();
  }

  int get successCount =>
      _tasks.where((t) => t.state == ScrapeTaskState.success).length;

  int get failedCount =>
      _tasks.where((t) => t.state == ScrapeTaskState.failed).length;

  int get canceledCount =>
      _tasks.where((t) => t.state == ScrapeTaskState.canceled).length;

  int get finishedCount => _tasks.where((t) => t.isFinished).length;

  bool get hasFinished => _tasks.any((t) => t.isFinished);

  ScrapeStatus get status {
    final statuses = <String, String>{};
    final progresses = <String, double>{};
    for (final task in _tasks) {
      statuses[task.key] = task.state == ScrapeTaskState.failed
          ? '失败：${task.error ?? '未知错误'}'
          : task.message;
      progresses[task.key] = task.progress;
    }
    return ScrapeStatus(
      total: _tasks.length,
      completed: finishedCount,
      success: successCount,
      failed: failedCount,
      canceled: canceledCount,
      currentName: _currentName,
      message: _message,
      running: _running,
      statuses: Map<String, String>.unmodifiable(statuses),
      progresses: Map<String, double>.unmodifiable(progresses),
    );
  }

  /// 把任务追加到队列；若当前空闲则立即开始处理。
  void enqueue(List<ScrapeJob> jobs, {ScrapeOptions? options}) {
    if (jobs.isEmpty) return;
    final effective = options == null
        ? jobs
        : jobs
              .map(
                (job) => ScrapeJob(
                  platform: job.platform,
                  game: job.game,
                  candidate: job.candidate,
                  systemId: job.systemId,
                  options: options,
                  renameGame: job.renameGame,
                  nameOverride: job.nameOverride,
                ),
              )
              .toList();

    for (final job in effective) {
      final task = ScrapeTask(job);
      _tasks.add(task);
      _pending.add(task);
    }
    // 超出上限时优先丢弃最早的已结束任务。
    while (_tasks.length > _maxTasks) {
      final index = _tasks.indexWhere((t) => t.isFinished);
      if (index < 0) break;
      _tasks.removeAt(index);
    }
    _notify();
    if (!_running) unawaited(_run());
  }

  /// 手动搜刮：按用户选定的候选在后台下载，提交后立即返回。
  void enqueueCandidate({
    required PlatformLibrary platform,
    required GameEntry game,
    required ScrapeCandidate candidate,
    required ScrapeOptions options,
    int? systemId,
    bool renameGame = true,
    String? nameOverride,
  }) {
    enqueue(<ScrapeJob>[
      ScrapeJob(
        platform: platform,
        game: game,
        candidate: candidate,
        systemId: systemId,
        options: options,
        renameGame: renameGame,
        nameOverride: nameOverride,
      ),
    ]);
  }

  /// 取消排队中的任务。
  ///
  /// 正在下载的那一项无法中断 HTTP 请求，会等它结束后停止；
  /// 排队中的任务立即标记为已取消。
  void cancelAll() {
    if (!_running && _pending.isEmpty) return;
    _cancelRequested = true;
    final now = DateTime.now();
    for (final task in _pending) {
      task.state = ScrapeTaskState.canceled;
      task.message = '已取消';
      task.progress = 0;
      task.finishedAt = now;
    }
    final canceledNow = _pending.length;
    _pending.clear();
    _message = _running ? '正在取消，当前任务结束后停止…' : '已取消 $canceledNow 个任务';
    if (!_running) _cancelRequested = false;
    _notify();
  }

  /// 重试全部失败任务（追加到队列尾部，保留原记录）。
  void retryFailed() {
    final failed = _tasks.where((t) => t.isFailed).toList();
    if (failed.isEmpty) return;
    _requeue(failed);
  }

  /// 重试单个失败任务。
  void retryTask(String key) {
    final task = _tasks.where((t) => t.key == key && t.isFailed).firstOrNull;
    if (task == null) return;
    _requeue(<ScrapeTask>[task]);
  }

  void _requeue(List<ScrapeTask> tasks) {
    for (final task in tasks) {
      task.state = ScrapeTaskState.queued;
      task.message = '排队中…';
      task.progress = 0;
      task.error = null;
      task.finishedAt = null;
      _pending.add(task);
    }
    // 上一轮若处于取消状态，重试需要重新放开。
    _cancelRequested = false;
    _notify();
    if (!_running) unawaited(_run());
  }

  /// 移除已结束的记录（运行中也能清理历史，不影响队列）。
  void clearFinished() {
    _tasks.removeWhere((t) => t.isFinished);
    if (_tasks.isEmpty) _message = '';
    _notify();
  }

  /// 清除全部记录（运行中不可清除）。
  void clear() {
    if (_running) return;
    _pending.clear();
    _tasks.clear();
    _currentName = '';
    _message = '';
    _cancelRequested = false;
    _notify();
  }

  Future<void> _run() async {
    _running = true;
    _cancelRequested = false;
    _message = '正在准备搜刮…';
    _notify();

    final ScreenscraperService service;
    try {
      // 开发者凭据由用户在设置页填写，缺失时这里会抛出带引导的异常。
      service = await ScreenscraperService.fromSettings();
    } catch (e) {
      // 缺少开发者凭据等致命配置错误：一次性失败掉所有排队任务。
      AppLogService.instance.error('后台搜刮', e);
      final now = DateTime.now();
      for (final task in _pending) {
        task.state = ScrapeTaskState.failed;
        task.error = _friendly(e);
        task.message = '失败：${task.error}';
        task.finishedAt = now;
      }
      _pending.clear();
      _running = false;
      _currentName = '';
      _message = '后台搜刮未开始：${_friendly(e)}';
      _notify();
      return;
    }

    while (_pending.isNotEmpty && !_cancelRequested) {
      // 暂停期间不取新任务；被取消时由外层 while 条件退出。
      while (_paused && !_cancelRequested) {
        _message = '已暂停，剩余 ${_pending.length} 个任务';
        _notify();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      if (_cancelRequested) break;

      final task = _pending.removeFirst();
      final job = task.job;
      task.state = ScrapeTaskState.running;
      task.message = '处理中…';
      task.progress = 0;
      task.error = null;
      _currentName = task.name;
      _message = '正在搜刮：$_currentName';
      _notify();

      void onProgress(String message) {
        task.message = message;
        _message = '$_currentName：$message';
        _notify();
      }

      void onDownloadProgress(int received, int? total) {
        task.progress = (total != null && total > 0)
            ? (received / total).clamp(0.0, 1.0).toDouble()
            : 0.5;
        _notify();
      }

      try {
        final GameEntry? result;
        if (job.candidate != null) {
          result = await service.applyCandidate(
            platform: job.platform,
            game: job.game,
            candidate: job.candidate!,
            systemId: job.systemId,
            options: job.options,
            renameGame: job.renameGame,
            nameOverride: job.nameOverride,
            onProgress: onProgress,
            onDownloadProgress: onDownloadProgress,
          );
        } else {
          result = await service.scrapeAuto(
            platform: job.platform,
            game: job.game,
            options: job.options,
            onProgress: onProgress,
            onDownloadProgress: onDownloadProgress,
          );
        }
        if (result == null) {
          task.state = ScrapeTaskState.failed;
          task.error = '未找到匹配的条目';
          task.message = '失败：未找到匹配';
        } else {
          task.state = ScrapeTaskState.success;
          task.message = '已完成';
          task.progress = 1;
          // 搜刮是就地替换库条目，通知快照订阅方（展示轮播 /
          // 编辑工作区 / 详情页）立即刷新，无需退出游戏再进入。
          LibraryController.instance.markChanged();
        }
      } catch (e) {
        task.state = ScrapeTaskState.failed;
        task.error = _friendly(e);
        task.message = '失败：${task.error}';
        AppLogService.instance.error('后台搜刮 · ${task.name}', e);
      }
      task.finishedAt = DateTime.now();

      // 单个任务被取消时，把结果改回「已取消」而不是成功/失败。
      if (_skipKey == task.key) {
        task.state = ScrapeTaskState.canceled;
        task.message = '已取消';
        task.progress = 0;
        _skipKey = null;
      }

      _notify();
      // 给接口和 UI 留出喘息间隔，避免突发请求触发配额限制。
      if (_pending.isNotEmpty && !_cancelRequested && _intervalMs > 0) {
        final deadline = DateTime.now().add(
          Duration(milliseconds: _intervalMs),
        );
        while (DateTime.now().isBefore(deadline) &&
            !_cancelRequested &&
            !_paused) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }

    // 取消后仍在队列里的任务统一标记为已取消。
    if (_cancelRequested && _pending.isNotEmpty) {
      final now = DateTime.now();
      for (final task in _pending) {
        task.state = ScrapeTaskState.canceled;
        task.message = '已取消';
        task.finishedAt = now;
      }
      _pending.clear();
    }

    final canceled = _cancelRequested;
    final paused = _paused;
    _running = false;
    _cancelRequested = false;
    _skipKey = null;
    _currentName = '';
    _message = canceled
        ? '后台搜刮已取消'
        : paused
        ? '已暂停，剩余 $queuedCount 个任务'
        : '后台搜刮完成：成功 $successCount，失败 $failedCount'
              '${canceledCount > 0 ? '，取消 $canceledCount' : ''}';
    _notify();
  }

  static String _friendly(Object error) {
    final text = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
    return text.isEmpty ? error.runtimeType.toString() : text;
  }

  void _notify() => notifyListeners();
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    for (final value in this) {
      return value;
    }
    return null;
  }
}
