import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/library.dart';
import 'library_service.dart';
import 'toml_service.dart';

/// 一次 ROM 重命名留下的撤销凭据。
///
/// 只记录「改了什么」，不记录内容：ROM 与媒体目录都是移动而非复制，
/// 撤销就是把移动反向做一次。
class RomRenameUndo {
  RomRenameUndo({
    required this.platformDirectory,
    required this.gameId,
    required this.oldName,
    required this.newName,
    required this.oldFile,
    required this.newFile,
    required this.oldMediaFolder,
    required this.newMediaFolder,
  });

  final String platformDirectory;

  /// 用于在平台列表里重新定位条目：优先用 UUID，缺失时退化为按 oldFile 匹配。
  final String? gameId;

  final String oldName;
  final String newName;
  final String oldFile;
  final String newFile;

  /// 媒体目录名（`media/<name>/` 的 `<name>`）；改名前不存在时为 null。
  final String? oldMediaFolder;
  final String? newMediaFolder;

  /// 是否真的动过磁盘（同名时只做 TOML 字段更新）。
  bool get touchedRom => oldFile != newFile;
  bool get touchedMedia =>
      oldMediaFolder != null &&
      newMediaFolder != null &&
      oldMediaFolder != newMediaFolder;
}

/// ROM 重命名：改磁盘文件名 + 迁移 `media/<游戏名>/` 目录 + 回写 TOML。
///
/// 与 [LibraryService.syncGameName] 的区别在于本服务负责「成对提交」：
/// 要么文件和目录都改成功并落盘，要么把已经做过的移动回滚，
/// 避免留下 ROM 已改名、TOML 仍指向旧名的半截状态。
class RomRenameService {
  RomRenameService._();

  static final RomRenameService instance = RomRenameService._();

  /// 最近一次成功的重命名，供「撤销」按钮使用。每个平台各记一条。
  final Map<String, RomRenameUndo> _last = <String, RomRenameUndo>{};

  RomRenameUndo? undoRecordFor(PlatformLibrary platform) =>
      _last[platform.directory];

  bool canUndo(PlatformLibrary platform) =>
      _last.containsKey(platform.directory);

  /// 校验新名字是否可用，返回 null 表示合法，否则返回中文错误原因。
  static Future<String?> validate(
    PlatformLibrary platform,
    GameEntry game,
    String newName,
  ) async {
    final safe = LibraryService.sanitizeName(newName);
    if (safe.isEmpty) return '新名字清理后为空，请换用其他字符';
    final rom = File(p.join(platform.directory, game.file));
    if (!await rom.exists()) return '找不到 ROM 文件：${game.file}';
    final target = File(
      p.join(p.dirname(rom.path), '$safe${p.extension(game.file)}'),
    );
    if (!p.equals(target.path, rom.path) && await target.exists()) {
      return '目标文件已存在：${p.basename(target.path)}';
    }
    return null;
  }

  /// 执行重命名，返回更新后的条目；失败时抛异常且磁盘状态已回滚。
  ///
  /// [alsoRenameMedia] 默认开启：媒体目录名与 ROM 基名保持一致，
  /// 这样搜刮工具重新扫描时不会把同一游戏识别成两条。
  Future<GameEntry> rename(
    PlatformLibrary platform,
    GameEntry game, {
    required String newName,
    bool alsoRenameMedia = true,
    bool persist = true,
  }) async {
    final reason = await validate(platform, game, newName);
    if (reason != null) throw RomRenameException(reason);

    final oldFile = game.file;
    final oldMediaFolder =
        LibraryService.mediaFolderName(game.cover) ??
        LibraryService.mediaFolderName(game.video) ??
        LibraryService.sanitizeName(game.name);

    // syncGameName 已经把 ROM、媒体目录与所有媒体相对路径一起改好，
    // 这里只是把它包成「可回滚」的一步。
    GameEntry updated;
    try {
      updated = await LibraryService.syncGameName(
        platform,
        game,
        newName,
        renameRom: true,
        renameMedia: alsoRenameMedia,
      );
    } catch (e) {
      throw RomRenameException('重命名失败：$e');
    }

    final newMediaFolder = alsoRenameMedia
        ? (LibraryService.mediaFolderName(updated.cover) ??
              LibraryService.mediaFolderName(updated.video) ??
              LibraryService.sanitizeName(newName))
        : oldMediaFolder;

    final undo = RomRenameUndo(
      platformDirectory: platform.directory,
      gameId: game.id,
      oldName: game.name,
      newName: updated.name,
      oldFile: oldFile,
      newFile: updated.file,
      oldMediaFolder: oldMediaFolder,
      newMediaFolder: newMediaFolder,
    );

    if (persist) {
      try {
        final index = platform.games.indexOf(game);
        if (index >= 0) platform.games[index] = updated;
        await TomlService.save(platform);
      } catch (e) {
        // TOML 没写成，磁盘已经改了：把移动退回去，保持内外一致。
        await _revert(platform, updated, undo);
        throw RomRenameException('写入 savedeck.toml 失败，已回滚：$e');
      }
    } else {
      final index = platform.games.indexOf(game);
      if (index >= 0) platform.games[index] = updated;
    }

    _last[platform.directory] = undo;
    return updated;
  }

  /// 撤销该平台最近一次重命名：把 ROM、媒体目录与 TOML 条目一起还原。
  Future<GameEntry?> undo(PlatformLibrary platform) async {
    final undo = _last[platform.directory];
    if (undo == null) return null;

    final index = _indexOfUndo(platform, undo);
    if (index < 0) {
      _last.remove(platform.directory);
      return null;
    }
    final current = platform.games[index];
    final restored = await _revert(platform, current, undo);
    platform.games[index] = restored;
    await TomlService.save(platform);
    _last.remove(platform.directory);
    return restored;
  }

  /// 反向移动文件与目录，并返回还原后的条目。
  Future<GameEntry> _revert(
    PlatformLibrary platform,
    GameEntry current,
    RomRenameUndo undo,
  ) async {
    if (undo.touchedRom) {
      final source = File(p.join(platform.directory, undo.newFile));
      if (await source.exists()) {
        await source.rename(p.join(platform.directory, undo.oldFile));
      }
    }
    if (undo.touchedMedia) {
      await LibraryService.moveMediaFolder(
        platform,
        undo.newMediaFolder!,
        undo.oldMediaFolder!,
      );
    }
    return current.copyWith(name: undo.oldName, file: undo.oldFile);
  }

  int _indexOfUndo(PlatformLibrary platform, RomRenameUndo undo) {
    if (undo.gameId != null) {
      final byId = platform.games.indexWhere((g) => g.id == undo.gameId);
      if (byId >= 0) return byId;
    }
    return platform.games.indexWhere(
      (g) => g.file == undo.newFile || g.name == undo.newName,
    );
  }
}

/// 重命名失败（校验不通过或写回出错）。消息可直接展示给用户。
class RomRenameException implements Exception {
  RomRenameException(this.message);

  final String message;

  @override
  String toString() => message;
}
