import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/cloud_save.dart';
import '../models/save_snapshot.dart';
import 'emulator_save_service.dart';
import 'game_save_matcher.dart';
import 'preferences_service.dart';

/// 「游戏 → 存档文件」映射的持久化与查询。
///
/// 自动匹配只能靠游戏名猜，遇到用标题 ID 命名存档的模拟器（如 Dolphin 的
/// `title/` 目录、Vita3K 的 `PCSExxxxx`）就会失败。用户可以在云存档页为
/// 单个游戏指定目录与文件，之后单游戏同步严格按映射执行，不再全目录扫描。
class SaveBindingService {
  SaveBindingService._();

  static final SaveBindingService instance = SaveBindingService._();

  List<SaveBinding>? _cache;

  Future<List<SaveBinding>> load({bool force = false}) async {
    if (!force && _cache != null) return List<SaveBinding>.from(_cache!);
    final raw = await PreferencesService.cloudSaveBindings;
    _cache = decodeBindings(raw);
    return List<SaveBinding>.from(_cache!);
  }

  Future<SaveBinding?> forGame(String gameKey) async {
    final bindings = await load();
    for (final binding in bindings) {
      if (binding.gameKey == gameKey) return binding;
    }
    return null;
  }

  /// 保存（覆盖）一个游戏的完整映射。
  Future<void> save(SaveBinding binding) async {
    final bindings = await load(force: true);
    final index = bindings.indexWhere((b) => b.gameKey == binding.gameKey);
    if (index >= 0) {
      bindings[index] = binding;
    } else {
      bindings.add(binding);
    }
    await _persist(bindings);
  }

  /// 更新某个游戏在指定目录下的文件列表；列表为空时删除该目录条目。
  Future<SaveBinding> setFiles({
    required String gameKey,
    required String gameName,
    required String folderId,
    required List<String> files,
  }) async {
    final existing = await forGame(gameKey);
    final base = existing ??
        SaveBinding(
          gameKey: gameKey,
          gameName: gameName,
          folderFiles: const <String, List<String>>{},
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
    final next = base.withFolder(folderId, files).copyWith(gameName: gameName);
    await save(next);
    return next;
  }

  Future<void> remove(String gameKey) async {
    final bindings = await load(force: true);
    bindings.removeWhere((b) => b.gameKey == gameKey);
    await _persist(bindings);
  }

  /// 清空全部映射（导出/导入或排查问题时使用）。
  Future<void> clear() async {
    _cache = <SaveBinding>[];
    await PreferencesService.setCloudSaveBindings('');
  }

  /// 按游戏名在该目录里猜一组文件，作为「建立映射」时的默认勾选。
  static Future<List<String>> suggest(
    CloudSaveFolder folder,
    String gameName,
  ) async {
    final matcher = GameSaveMatcher.forGame(gameName);
    if (matcher == null) return <String>[];
    return suggestWith(folder, matcher);
  }

  /// 同上，但复用已有的匹配器（批量场景避免重复构造）。
  static Future<List<String>> suggestWith(
    CloudSaveFolder folder,
    GameSaveMatcher matcher,
  ) async {
    final result = <String>[];
    try {
      final dir = Directory(folder.localPath);
      if (!await dir.exists()) return result;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (!EmulatorSaveService.matchFile(folder, p.basename(entity.path))) {
          continue;
        }
        final relative = p
            .relative(entity.path, from: folder.localPath)
            .replaceAll('\\', '/');
        if (matcher.matches(relative)) result.add(relative);
        if (result.length >= 200) break;
      }
    } catch (_) {}
    result.sort();
    return result;
  }

  Future<void> _persist(List<SaveBinding> bindings) async {
    _cache = bindings;
    await PreferencesService.setCloudSaveBindings(encodeBindings(bindings));
  }
}