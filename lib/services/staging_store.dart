import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/library.dart';
import 'preferences_service.dart';

/// 搜刮暂存候选的本地持久化。
///
/// 暂存以游戏 uuid（[GameEntry.id]，老数据退回 ROM 文件名）为键，整体存
/// 一个 JSON 文件（应用文档目录 `scrape_staging.json`），冷启动、切换
/// 编辑 / 展示模式后都能重新加载；「设置 → 搜刮与翻译 → 搜刮选项」里的
/// 开关关闭时不再写入，并在关闭当场清空已存数据，也可以在那里一键
/// 删除全部暂存。
class StagingStore {
  StagingStore._();

  static const int _formatVersion = 1;

  /// 暂存表被整体清空的计数：设置页删除 / 关闭持久化开关时递增。
  ///
  /// 编辑区监听它，「一键删除全部暂存」后界面立即同步（单条保存 /
  /// 删除由编辑区自身维护，无需广播）。
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 内存缓存：编辑区高频读写，避免每次落盘前重复读文件。
  static Map<String, ScrapeCandidate>? _cache;

  static Future<String> _filePath() async => p.join(
    (await getApplicationDocumentsDirectory()).path,
    'scrape_staging.json',
  );

  /// 读取全部持久化暂存（文件缺失 / 损坏时返回空表）。
  static Future<Map<String, ScrapeCandidate>> loadAll() async {
    if (_cache != null) return _cache!;
    final map = <String, ScrapeCandidate>{};
    try {
      final file = File(await _filePath());
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        final entries = decoded is Map ? decoded['entries'] : null;
        if (entries is Map) {
          for (final e in entries.entries) {
            if (e.value is Map) {
              map[e.key.toString()] = ScrapeCandidate.fromJson(e.value as Map);
            }
          }
        }
      }
    } catch (_) {
      // 坏文件按空表处理，下一次写入会覆盖它。
    }
    return _cache = map;
  }

  /// 保存一条暂存；持久化开关关闭时只留在内存缓存，不写盘。
  static Future<void> save(String key, ScrapeCandidate candidate) async {
    final map = await loadAll();
    map[key] = candidate;
    if (!await PreferencesService.stagingPersist) return;
    await _flush(map);
  }

  /// 删除一条暂存；仅在持久化开启时落盘（关闭态不触碰磁盘文件）。
  static Future<void> remove(String key) async {
    final map = await loadAll();
    if (map.remove(key) == null) return;
    if (!await PreferencesService.stagingPersist) return;
    await _flush(map);
  }

  /// 清空全部持久化暂存（关闭保存开关或设置页一键删除时调用）。
  static Future<void> clear() async {
    final hadEntries = _cache != null && _cache!.isNotEmpty;
    _cache = null; // 丢弃内存缓存，下次 loadAll 重新按磁盘文件加载。
    try {
      final file = File(await _filePath());
      if (await file.exists()) await file.delete();
    } catch (_) {}
    if (hadEntries) revision.value++;
  }

  static Future<void> _flush(Map<String, ScrapeCandidate> map) async {
    try {
      final file = File(await _filePath());
      await file.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
          'version': _formatVersion,
          'entries': <String, dynamic>{
            for (final e in map.entries) e.key: e.value.toJson(),
          },
        }),
        flush: true,
      );
    } catch (_) {
      // 写盘失败不影响本次会话内的暂存。
    }
  }
}
