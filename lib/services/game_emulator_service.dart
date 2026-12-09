import 'dart:convert';

import '../models/emulator.dart';
import '../models/library.dart';
import 'favorites_service.dart';
import 'preferences_service.dart';

/// 按游戏保存的模拟器覆盖（模拟器 / 核心 / 启动参数）。
///
/// 平台级配置回答「这个平台用哪个模拟器」，但同一平台里不同游戏可能需要
/// 不同核心或额外参数。覆盖按游戏稳定 ID（与收藏同一套 gameKey）保存，
/// 并随账号同步到其它设备。
class GameEmulatorService {
  GameEmulatorService._();

  static final GameEmulatorService instance = GameEmulatorService._();

  /// 游戏的稳定 ID（与收藏 / 游玩统计保持一致）。
  static String keyOf(PlatformLibrary platform, GameEntry game) =>
      FavoritesService.gameKeyOf(platform, game);

  Future<Map<String, GameEmulatorOverride>> loadAll() async {
    final raw = await PreferencesService.gameEmulatorOverrides;
    if (raw == null || raw.isEmpty) {
      return <String, GameEmulatorOverride>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, GameEmulatorOverride>{};
      final result = <String, GameEmulatorOverride>{};
      decoded.forEach((key, value) {
        if (value is Map) {
          final override = GameEmulatorOverride.fromJson(
            Map<String, dynamic>.from(value),
          );
          if (!override.isEmpty) result[key.toString()] = override;
        }
      });
      return result;
    } catch (_) {
      return <String, GameEmulatorOverride>{};
    }
  }

  Future<GameEmulatorOverride?> load(String gameKey) async {
    return (await loadAll())[gameKey];
  }

  /// 保存覆盖；[override] 为空或全部字段未设置时删除该游戏的覆盖。
  Future<void> save(String gameKey, GameEmulatorOverride? override) async {
    final all = await loadAll();
    final had = all.containsKey(gameKey);
    final removed = override == null || override.isEmpty;
    if (removed) {
      all.remove(gameKey);
    } else {
      all[gameKey] = override;
    }
    await _write(all);
    // 同 EmulatorService.saveConfig：删除要留墓碑，否则合并时被对端旧值复活。
    if (removed) {
      if (had) {
        await PreferencesService.markProfileEntryDeleted('gameOverrides', gameKey);
      }
    } else {
      await PreferencesService.clearProfileEntryDeleted('gameOverrides', gameKey);
    }
  }

  Future<void> clear(String gameKey) => save(gameKey, null);

  /// 供账号同步使用的原始 JSON（map）。
  Future<Map<String, dynamic>> exportJson() async {
    final all = await loadAll();
    return <String, dynamic>{
      for (final entry in all.entries) entry.key: entry.value.toJson(),
    };
  }

  /// 用同步下来的数据替换本机覆盖（已按范围过滤）。
  Future<void> importJson(Map<String, dynamic> data) async {
    final all = <String, GameEmulatorOverride>{};
    data.forEach((key, value) {
      if (value is Map) {
        final override = GameEmulatorOverride.fromJson(
          Map<String, dynamic>.from(value),
        );
        if (!override.isEmpty) all[key] = override;
      }
    });
    await _write(all);
  }

  Future<void> _write(Map<String, GameEmulatorOverride> all) async {
    if (all.isEmpty) {
      await PreferencesService.setGameEmulatorOverrides('');
      return;
    }
    await PreferencesService.setGameEmulatorOverrides(
      jsonEncode(<String, dynamic>{
        for (final entry in all.entries) entry.key: entry.value.toJson(),
      }),
    );
  }
}