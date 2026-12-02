import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/cloud_save.dart';
import '../models/library.dart';
import '../models/play_stats.dart';
import 'emulator_save_service.dart';
import 'playtime_service.dart';
import 'preferences_service.dart';
import '../models/save_snapshot.dart';
import 'save_binding_service.dart';

/// 单个游戏的汇总指标。
@immutable
class GameMetrics {
  const GameMetrics({
    required this.key,
    this.playSeconds = 0,
    this.playCount = 0,
    this.lastPlayedAt,
    this.completed = false,
    this.localSaveAt,
    this.coverPath,
    this.mediaPaths = const <String, String>{},
  });

  /// 稳定标识：`平台目录/ROM 相对路径`。
  final String key;
  final int playSeconds;
  final int playCount;
  final DateTime? lastPlayedAt;
  final bool completed;

  /// 本游戏最近一次存档写入时间。
  ///
  /// 有「游戏 → 存档文件」映射时按映射计算；没有映射时退回整个存档目录的
  /// 最新时间（与旧版详情页的展示口径一致）。
  final DateTime? localSaveAt;

  /// 封面绝对路径；封面不存在时为 null。
  final String? coverPath;

  /// 附加媒体：标签 → 绝对路径（只包含真实存在的文件）。
  final Map<String, String> mediaPaths;

  bool get hasCover => coverPath != null;

  String? mediaPath(String tag) => mediaPaths[tag];

  bool hasMedia(String tag) => mediaPaths.containsKey(tag);
}

/// 整个游戏库的汇总指标。
///
/// 页面一次性读取本对象，避免「每个游戏各发起一次异步查询」：
/// 统计、存档时间与媒体存在性都在这里批量算好。
@immutable
class LibraryMetrics {
  const LibraryMetrics({
    this.revision = 0,
    this.computedAt,
    this.games = const <String, GameMetrics>{},
    this.latestSaveAt,
    this.latestCloudSyncMs,
  });

  static const LibraryMetrics empty = LibraryMetrics();

  /// 与 [LibrarySnapshot.revision] 对齐的版本号。
  final int revision;
  final DateTime? computedAt;
  final Map<String, GameMetrics> games;

  /// 全库最新存档时间（用于「最近存档」类聚合展示）。
  final DateTime? latestSaveAt;

  /// 云同步最近完成时间（毫秒时间戳）。
  final int? latestCloudSyncMs;

  GameMetrics? of(String? key) => key == null ? null : games[key];

  int playSecondsOf(String? key) => of(key)?.playSeconds ?? 0;

  int get totalPlaySeconds {
    var total = 0;
    for (final item in games.values) {
      total += item.playSeconds;
    }
    return total;
  }

  /// 已通关数量。
  int get completedCount =>
      games.values.where((item) => item.completed).length;

  /// 有封面的游戏数量。
  int get coveredCount => games.values.where((item) => item.hasCover).length;
}

/// 游戏库指标服务：批量统计游玩时长、存档时间与媒体存在性。
///
/// 调用 [refresh] 一次即可拿到全库结果；页面订阅本服务，不再逐游戏查询。
class LibraryMetricsService extends ChangeNotifier {
  LibraryMetricsService._();

  static final LibraryMetricsService instance = LibraryMetricsService._();

  LibraryMetrics _metrics = LibraryMetrics.empty;
  LibraryMetrics get metrics => _metrics;

  Future<LibraryMetrics>? _inflight;
  int _epoch = 0;

  /// 重新计算指标并通知订阅方。
  ///
  /// [force] 为 true 时忽略正在进行的计算，直接开始新一轮。
  Future<LibraryMetrics> refresh(
    List<PlatformLibrary> platforms, {
    bool force = false,
  }) {
    if (!force && _inflight != null) return _inflight!;
    final epoch = ++_epoch;
    final future = _compute(platforms, epoch);
    _inflight = future;
    return future;
  }

  Future<LibraryMetrics> _compute(
    List<PlatformLibrary> platforms,
    int epoch,
  ) async {
    try {
      final keys = <String>[
        for (final platform in platforms)
          for (final game in platform.games)
            PlaytimeService.gameKeyOf(platform, game),
      ];

      // 1) 游玩统计：一次批量读取。
      final stats = keys.isEmpty
          ? const <String, PlayStats>{}
          : await PlaytimeService.instance.statsForKeys(keys);

      // 2) 存档时间：绑定表与云存档目录各读一次，文件时间戳只 stat 一次。
      final folders = (await PreferencesService.cloudSaveFolders)
          .where((folder) => folder.enabled)
          .toList();
      final folderById = <String, CloudSaveFolder>{
        for (final folder in folders) folder.id: folder,
      };
      final bindings = await SaveBindingService.instance.load();
      final fileTimes = <String, DateTime>{};
      for (final binding in bindings) {
        for (final entry in binding.folderFiles.entries) {
          final folder = folderById[entry.key];
          if (folder == null) continue;
          for (final relative in entry.value) {
            final cacheKey = '${entry.key}/$relative';
            if (fileTimes.containsKey(cacheKey)) continue;
            try {
              final file = File(p.join(folder.localPath, relative));
              if (await file.exists()) {
                fileTimes[cacheKey] = await file.lastModified();
              }
            } catch (_) {}
          }
        }
      }
      DateTime? globalLatestSave;
      int? latestSyncMs;
      for (final folder in folders) {
        try {
          final modified = await EmulatorSaveService.latestModified(folder);
          if (modified != null &&
              (globalLatestSave == null || modified.isAfter(globalLatestSave))) {
            globalLatestSave = modified;
          }
        } catch (_) {}
        final sync = folder.lastSyncMs;
        if (sync != null && (latestSyncMs == null || sync > latestSyncMs)) {
          latestSyncMs = sync;
        }
      }

      // 3) 媒体存在性：每个平台目录只遍历一次，之后全部走集合查找。
      final existingByPlatform = <String, Set<String>>{};
      for (final platform in platforms) {
        existingByPlatform[platform.directory] =
            await _listExistingFiles(platform.directory);
      }

      final result = <String, GameMetrics>{};
      for (final platform in platforms) {
        final existing = existingByPlatform[platform.directory] ?? const {};
        for (final game in platform.games) {
          final key = PlaytimeService.gameKeyOf(platform, game);
          String? resolve(String? relative) {
            if (relative == null || relative.isEmpty) return null;
            final normalized = _normalize(relative);
            if (!existing.contains(normalized)) return null;
            return p.join(platform.directory, normalized);
          }

          final media = <String, String>{};
          for (final tag in GameEntry.resourceTags) {
            final path = resolve(game.resourcePath(tag));
            if (path != null) media[tag] = path;
          }
          final video = resolve(game.video);
          if (video != null) media['video'] = video;

          // 绑定映射优先，缺失时退回全库最新时间。
          DateTime? saveAt;
          SaveBinding? binding;
          for (final candidate in bindings) {
            if (candidate.gameKey == key) {
              binding = candidate;
              break;
            }
          }
          if (binding != null) {
            for (final entry in binding.folderFiles.entries) {
              final folder = folderById[entry.key];
              if (folder == null) continue;
              for (final relative in entry.value) {
                final stamp = fileTimes['${entry.key}/$relative'];
                if (stamp != null && (saveAt == null || stamp.isAfter(saveAt))) {
                  saveAt = stamp;
                }
              }
            }
          }
          saveAt ??= globalLatestSave;

          final stat = stats[key];
          result[key] = GameMetrics(
            key: key,
            playSeconds: stat?.playSeconds ?? 0,
            playCount: stat?.playCount ?? 0,
            lastPlayedAt: stat?.lastPlayed == null
                ? null
                : DateTime.tryParse(stat!.lastPlayed!),
            completed: stat?.completed ?? false,
            localSaveAt: saveAt,
            coverPath: resolve(game.cover),
            mediaPaths: Map<String, String>.unmodifiable(media),
          );
        }
      }

      if (epoch != _epoch) return _metrics;
      _metrics = LibraryMetrics(
        revision: epoch,
        computedAt: DateTime.now(),
        games: Map<String, GameMetrics>.unmodifiable(result),
        latestSaveAt: globalLatestSave,
        latestCloudSyncMs: latestSyncMs,
      );
      notifyListeners();
      return _metrics;
    } finally {
      if (epoch == _epoch) _inflight = null;
    }
  }

  /// 清空指标（解除库绑定 / 切换账号时）。
  void clear() {
    _epoch++;
    _inflight = null;
    _metrics = LibraryMetrics.empty;
    notifyListeners();
  }

  /// 列出一个平台目录下真实存在的文件（相对路径，统一使用 `/`）。
  ///
  /// `media/` 递归遍历，根目录只看直接文件：这样既覆盖「媒体集中在
  /// media 子目录」的常规布局，也兼容用户把封面放在平台根目录的情况。
  static Future<Set<String>> _listExistingFiles(String platformDir) async {
    final result = <String>{};
    try {
      final root = Directory(platformDir);
      if (!await root.exists()) return result;
      await for (final entity in root.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is File) {
          result.add(_normalize(name));
        } else if (entity is Directory && name == 'media') {
          final media = Directory(entity.path);
          await for (final child in media.list(recursive: true, followLinks: false)) {
            if (child is File) {
              result.add(_normalize(p.relative(child.path, from: platformDir)));
            }
          }
        }
      }
    } catch (_) {}
    return result;
  }

  static String _normalize(String path) =>
      path.replaceAll('\\', '/').replaceFirst(RegExp(r'^\./'), '');
}