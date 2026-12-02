import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/library.dart';
import 'app_log.dart';
import 'library_metrics_service.dart';
import 'library_service.dart';
import 'preferences_service.dart';

/// 游戏库的不可变快照。
///
/// 页面只读取快照，不再各自持有 `PlatformLibrary` 引用：每次重新扫描都会
/// 发布新的快照与递增的 [revision]，订阅方据此判断是否需要重绘。
///
/// 说明：快照容器本身不可变（字段全为 final、列表不可增删），但
/// [PlatformLibrary] / [GameEntry] 仍是可变模型——搜刮器与编辑器会就地写入
/// 字段。凡就地写入之后必须调用 [LibraryController.markChanged]，
/// 让 revision 递增、订阅方重新读取。
@immutable
class LibrarySnapshot {
  const LibrarySnapshot({
    this.revision = 0,
    this.rootPath,
    this.platforms = const <PlatformLibrary>[],
    this.loadedAt,
    this.loading = false,
    this.error,
    this.scannedDirs = 0,
  });

  /// 版本号：每次发布新快照自增，页面用它判断内容是否变化。
  final int revision;

  /// 游戏库根目录；未绑定时为 null。
  final String? rootPath;

  /// 各平台目录（顺序与扫描结果一致）。
  final List<PlatformLibrary> platforms;

  /// 最近一次成功扫描完成的时间。
  final DateTime? loadedAt;

  /// 是否正在扫描（首次加载或显式刷新）。
  final bool loading;

  /// 最近一次扫描失败的原因；成功时为 null。
  final String? error;

  /// 根目录下的一级子目录数量，用于空库引导文案。
  final int scannedDirs;

  bool get hasRoot => rootPath != null && rootPath!.isNotEmpty;

  bool get isEmpty => platforms.isEmpty;

  int get platformCount => platforms.length;

  int get gameCount {
    var total = 0;
    for (final platform in platforms) {
      total += platform.games.length;
    }
    return total;
  }

  /// 全部 (平台, 游戏) 组合，供批量统计与搜索使用。
  Iterable<(PlatformLibrary, GameEntry)> get allGames sync* {
    for (final platform in platforms) {
      for (final game in platform.games) {
        yield (platform, game);
      }
    }
  }

  /// 按目录查找平台。
  PlatformLibrary? platformOf(String? directory) {
    if (directory == null || directory.isEmpty) return null;
    for (final platform in platforms) {
      if (platform.directory == directory) return platform;
    }
    return null;
  }

  /// 按「UUID 优先、ROM 相对路径兜底」在指定目录中查找游戏。
  GameEntry? gameOf(String? directory, {String? id, String? file}) {
    final platform = platformOf(directory);
    if (platform == null) return null;
    if (id != null && id.isNotEmpty) {
      for (final game in platform.games) {
        if (game.id == id) return game;
      }
    }
    if (file != null && file.isNotEmpty) {
      for (final game in platform.games) {
        if (game.file == file) return game;
      }
    }
    return null;
  }

  LibrarySnapshot copyWith({
    int? revision,
    String? rootPath,
    List<PlatformLibrary>? platforms,
    DateTime? loadedAt,
    bool? loading,
    String? error,
    bool clearError = false,
    bool clearRoot = false,
    int? scannedDirs,
  }) {
    return LibrarySnapshot(
      revision: revision ?? this.revision,
      rootPath: clearRoot ? null : (rootPath ?? this.rootPath),
      platforms: platforms ?? this.platforms,
      loadedAt: loadedAt ?? this.loadedAt,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      scannedDirs: scannedDirs ?? this.scannedDirs,
    );
  }

  @override
  String toString() =>
      'LibrarySnapshot(revision: $revision, platforms: ${platforms.length}, '
      'games: $gameCount, loading: $loading)';
}

/// 游戏库的唯一数据源。
///
/// 页面通过 [snapshot] 读取、通过 [addListener] 订阅，加载与刷新都集中在
/// 这里，避免每个页面各扫一遍磁盘、各自合并对象图。
class LibraryController extends ChangeNotifier {
  LibraryController._();

  static final LibraryController instance = LibraryController._();

  LibrarySnapshot _snapshot = const LibrarySnapshot();
  LibrarySnapshot get snapshot => _snapshot;

  /// 加载序号：交错触发时只应用最新一次扫描结果。
  int _epoch = 0;

  bool _disposed = false;

  /// 当前是否有扫描在进行，避免回前台时重复触发。
  bool get loading => _snapshot.loading;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  /// 扫描并发布新快照。
  ///
  /// - [path] 为空时读取持久化的库目录；
  /// - [silent] 为 true 表示后台刷新：失败时保留现有数据，不清空列表；
  /// - [incremental] 为 false 时忽略目录 mtime 缓存，强制全量重扫。
  Future<LibrarySnapshot> load({
    String? path,
    bool silent = false,
    bool incremental = true,
  }) async {
    final stored = path ?? await PreferencesService.libraryPath;
    final rootPath = (stored != null && stored.isNotEmpty) ? stored : null;
    if (rootPath == null) {
      return _publish(
        _snapshot.copyWith(
          clearRoot: true,
          platforms: const <PlatformLibrary>[],
          loading: false,
          clearError: true,
          scannedDirs: 0,
        ),
      );
    }

    final epoch = ++_epoch;
    if (!silent) {
      _publish(_snapshot.copyWith(rootPath: rootPath, loading: true));
    }

    try {
      final platforms = await LibraryService.loadLibrary(
        rootPath,
        incremental: incremental,
      );
      if (epoch != _epoch) return _snapshot;
      final scannedDirs = await _countDirs(rootPath);
      if (epoch != _epoch) return _snapshot;

      final now = DateTime.now();
      final next = _snapshot.copyWith(
        rootPath: rootPath,
        platforms: List<PlatformLibrary>.unmodifiable(platforms),
        loading: false,
        loadedAt: now,
        clearError: true,
        scannedDirs: scannedDirs,
      );
      final published = _publish(next);
      await PreferencesService.setLastScanMs(now.millisecondsSinceEpoch);
      // 扫描完成即批量算好统计 / 存档时间 / 媒体存在性，页面直接读指标。
      unawaited(
        LibraryMetricsService.instance.refresh(published.platforms, force: true),
      );
      return published;
    } catch (e, stack) {
      AppLogService.instance.error('游戏库', e, stackTrace: stack);
      if (epoch != _epoch) return _snapshot;
      // 后台刷新失败时保留现有数据，不打断用户浏览。
      if (silent && _snapshot.platforms.isNotEmpty) {
        return _publish(_snapshot.copyWith(loading: false));
      }
      return _publish(
        _snapshot.copyWith(
          rootPath: rootPath,
          loading: false,
          error: e.toString().replaceFirst(RegExp(r'^Exception:\s*'), ''),
        ),
      );
    }
  }

  /// 绑定新的库目录：先持久化，再强制全量扫描。
  Future<LibrarySnapshot> setRootPath(String path) async {
    await PreferencesService.setLibraryPath(path);
    // 换库必须全量扫描：目录 mtime 缓存对旧库没有意义。
    return load(path: path, incremental: false);
  }

  /// 就地修改（搜刮写回字段、编辑保存）之后通知订阅方重新读取。
  ///
  /// 不重新扫描磁盘：调用方已经拿到最新数据，只需要一次 revision 递增。
  void markChanged() {
    _publish(_snapshot.copyWith());
    unawaited(LibraryMetricsService.instance.refresh(_snapshot.platforms));
  }

  /// 清空快照（切换账号 / 解除绑定时使用）。
  void clear() {
    _epoch++;
    _publish(const LibrarySnapshot());
  }

  LibrarySnapshot _publish(LibrarySnapshot next) {
    // 每次都生成新对象并递增 revision，即使内容相同也让订阅方有机会重绘。
    _snapshot = next.copyWith(revision: _snapshot.revision + 1);
    notifyListeners();
    return _snapshot;
  }

  Future<int> _countDirs(String rootPath) async {
    try {
      final dir = Directory(rootPath);
      if (!await dir.exists()) return 0;
      var count = 0;
      await for (final entity in dir.list()) {
        if (entity is Directory) count++;
      }
      return count;
    } catch (_) {
      return 0;
    }
  }
}