import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/cloud_save.dart';
import '../models/save_snapshot.dart';
import 'atomic_file.dart';
import 'emulator_save_service.dart';
import 'game_save_matcher.dart';

/// 快照目录下的元数据文件名（隐藏文件，避免恢复时被当成存档写出）。
const String kSnapshotMetaName = '.snapshot.json';

/// 本地存档快照服务。
///
/// 每次同步／启动／回滚前后都会把将被覆盖的文件复制到应用私有目录，
/// 并以时间线形式提供给用户查看大小、时间、来源，支持一键回滚。
/// 目录结构：`<documents>/cloud_save_backups/<folderId>/<snapshotId>/`，
/// 文件保持与存档目录相同的相对路径，另存一份 `.snapshot.json` 元数据。
class SnapshotService {
  SnapshotService._();

  static final SnapshotService instance = SnapshotService._();

  /// 从磁盘读取某目录的全部快照（时间倒序）。
  Future<List<SaveSnapshot>> list(String folderId) async {
    final dir = await _folderDir(folderId);
    if (!await dir.exists()) return <SaveSnapshot>[];
    final result = <SaveSnapshot>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final snapshot = await _readSnapshot(entity, folderId);
      if (snapshot != null) result.add(snapshot);
    }
    result.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return result;
  }

  /// 全部目录的快照，按时间倒序。
  Future<List<SaveSnapshot>> listAll() async {
    final root = await _rootDir();
    if (!await root.exists()) return <SaveSnapshot>[];
    final result = <SaveSnapshot>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      result.addAll(await list(p.basename(entity.path)));
    }
    result.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return result;
  }

  /// 创建快照。
  ///
  /// [files] 为要备份的相对路径；为空时按目录过滤规则备份全部存档文件。
  /// [gameName] 为空表示整目录快照。
  Future<SaveSnapshot?> create({
    required CloudSaveFolder folder,
    required SnapshotSource source,
    List<String>? files,
    String? gameName,
    String? note,
  }) async {
    final localRoot = Directory(folder.localPath);
    if (!await localRoot.exists()) return null;

    final relatives = files ?? await _listAllFiles(folder);
    if (relatives.isEmpty) return null;

    final id = _newId();
    final dir = Directory(p.join(await _folderDirPath(folder.id), id));
    try {
      await dir.create(recursive: true);
      var size = 0;
      var count = 0;
      final checksums = <String, String>{};
      for (final relative in relatives) {
        final sourceFile = File(p.joinAll(<String>[
          folder.localPath,
          ...relative.split('/'),
        ]));
        if (!await sourceFile.exists()) continue;
        final target = File(p.joinAll(<String>[
          dir.path,
          ...relative.split('/'),
        ]));
        await target.parent.create(recursive: true);
        await sourceFile.copy(target.path);
        final stat = await sourceFile.stat();
        size += stat.size;
        count++;
        final hash = await AtomicFile.md5OfFile(sourceFile.path);
        if (hash != null) checksums[relative] = hash;
      }
      if (count == 0) {
        // 没有任何文件写入，删除空目录，避免时间线里出现空快照。
        await dir.delete(recursive: true);
        return null;
      }

      final snapshot = SaveSnapshot(
        id: id,
        folderId: folder.id,
        folderLabel: folder.label,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
        sizeBytes: size,
        fileCount: count,
        source: source,
        gameName: gameName,
        note: note,
        path: dir.path,
      );
      await _writeMeta(dir, snapshot, checksums);
      return snapshot;
    } catch (_) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
      return null;
    }
  }

  /// 把同步过程中边写边备份的批次目录补上元数据，使其成为时间线中的一个快照。
  Future<SaveSnapshot?> finalizeBatch({
    required String dirPath,
    required CloudSaveFolder folder,
    required SnapshotSource source,
    String? gameName,
    String? note,
  }) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return null;
    final files = await _collectFiles(dir);
    if (files.isEmpty) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
      return null;
    }
    var size = 0;
    final checksums = <String, String>{};
    for (final entry in files) {
      try {
        size += await entry.$2.length();
      } catch (_) {}
      final hash = await AtomicFile.md5OfFile(entry.$2.path);
      if (hash != null) checksums[entry.$1] = hash;
    }
    final snapshot = SaveSnapshot(
      id: p.basename(dir.path),
      folderId: folder.id,
      folderLabel: folder.label,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      sizeBytes: size,
      fileCount: files.length,
      source: source,
      gameName: gameName,
      note: note,
      path: dir.path,
    );
    await _writeMeta(dir, snapshot, checksums);
    return snapshot;
  }

  /// 回滚到某个快照：先把当前文件备份，再原子写回快照内容。
  ///
  /// [onlyGame] 不为空时只回滚属于该游戏的文件。
  Future<SnapshotRestoreResult> rollback(
    SaveSnapshot snapshot,
    CloudSaveFolder folder, {
    String? onlyGame,
  }) async {
    final dir = Directory(snapshot.path);
    if (!await dir.exists()) {
      return const SnapshotRestoreResult(count: 0, error: '快照文件已不存在');
    }

    final entries = await _collectFiles(dir);
    if (entries.isEmpty) {
      return const SnapshotRestoreResult(count: 0, error: '快照中没有可恢复的文件');
    }

    final checksums = await _readChecksums(dir);
    final restored = <String>[];
    try {
      // 回滚前先备份当前状态，回滚本身也能撤销。
      await create(
        folder: folder,
        source: SnapshotSource.beforeRestore,
        files: entries.map((e) => e.$1).toList(),
        gameName: onlyGame,
        note: '回滚前自动备份',
      );

      var count = 0;
      for (final entry in entries) {
        final relative = entry.$1;
        if (onlyGame != null && !relative.contains(onlyGame)) continue;
        final bytes = await entry.$2.readAsBytes();
        final expected = checksums[relative];
        if (expected != null && AtomicFile.md5Of(bytes) != expected) {
          return SnapshotRestoreResult(
            count: count,
            error: '快照文件校验失败：$relative',
          );
        }
        await AtomicFile.writeBytes(
          p.joinAll(<String>[
            folder.localPath,
            ...relative.split('/'),
          ]),
          bytes,
        );
        count++;
        restored.add(relative);
      }
      return SnapshotRestoreResult(count: count, restored: restored);
    } catch (e) {
      return SnapshotRestoreResult(
        count: restored.length,
        restored: restored,
        error: e.toString(),
      );
    }
  }

  /// 删除单个快照目录。
  Future<void> delete(SaveSnapshot snapshot) async {
    try {
      final dir = Directory(snapshot.path);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// 按保留份数清理旧快照（仅清理自动快照，手动快照始终保留）。
  Future<void> prune(String folderId, {required int keepAuto}) async {
    if (keepAuto < 0) return;
    final snapshots = await list(folderId);
    final autos = snapshots.where((s) => s.isAuto).toList();
    for (var i = keepAuto; i < autos.length; i++) {
      await delete(autos[i]);
    }
  }

  /// 全部快照占用的磁盘空间。
  Future<int> totalBytes() async {
    final snapshots = await listAll();
    return snapshots.fold<int>(0, (sum, s) => sum + s.sizeBytes);
  }

  /// 某目录内属于 [gameName] 的文件（供快照/映射 UI 预览）。
  Future<List<String>> filesForGame(CloudSaveFolder folder, String gameName) async {
    final matcher = GameSaveMatcher.forGame(gameName);
    if (matcher == null) return <String>[];
    final all = await _listAllFiles(folder);
    return all.where(matcher.matches).toList();
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  Future<Directory> _rootDir() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory(p.join(documents.path, 'cloud_save_backups'));
  }

  Future<String> _folderDirPath(String folderId) async =>
      p.join((await _rootDir()).path, folderId);

  Future<Directory> _folderDir(String folderId) async =>
      Directory(await _folderDirPath(folderId));

  Future<List<String>> _listAllFiles(CloudSaveFolder folder) async {
    final result = <String>[];
    final dir = Directory(folder.localPath);
    if (!await dir.exists()) return result;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (!EmulatorSaveService.matchFile(folder, p.basename(entity.path))) {
          continue;
        }
        result.add(p
            .relative(entity.path, from: folder.localPath)
            .replaceAll('\\', '/'));
        if (result.length >= 2000) break;
      }
    } catch (_) {}
    return result;
  }

  /// 读取快照里的文件列表（(相对路径, 文件)），跳过元数据文件。
  Future<List<(String, File)>> _collectFiles(Directory dir) async {
    final result = <(String, File)>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name == kSnapshotMetaName || name.startsWith('.')) continue;
      final relative =
          p.relative(entity.path, from: dir.path).replaceAll('\\', '/');
      result.add((relative, entity));
    }
    result.sort((a, b) => a.$1.compareTo(b.$1));
    return result;
  }

  Future<SaveSnapshot?> _readSnapshot(Directory dir, String folderId) async {
    final metaFile = File(p.join(dir.path, kSnapshotMetaName));
    if (!await metaFile.exists()) {
      // 兼容旧版本备份批次：按目录名解析时间并统计大小。
      final stat = await dir.stat();
      final files = await _collectFiles(dir);
      var size = 0;
      for (final entry in files) {
        try {
          size += (await entry.$2.stat()).size;
        } catch (_) {}
      }
      return SaveSnapshot(
        id: p.basename(dir.path),
        folderId: folderId,
        folderLabel: '',
        createdAtMs: stat.modified.millisecondsSinceEpoch,
        sizeBytes: size,
        fileCount: files.length,
        source: SnapshotSource.beforeSync,
        path: dir.path,
      );
    }
    try {
      final decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is! Map) return null;
      return SaveSnapshot.fromJson(
        Map<String, dynamic>.from(decoded),
        dir.path,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeMeta(
    Directory dir,
    SaveSnapshot snapshot,
    Map<String, String> checksums,
  ) async {
    final meta = <String, dynamic>{
      ...snapshot.toJson(),
      'files': <String, dynamic>{
        for (final entry in checksums.entries)
          entry.key: <String, dynamic>{'md5': entry.value},
      },
      'version': 1,
    };
    await AtomicFile.writeString(
      p.join(dir.path, kSnapshotMetaName),
      jsonEncode(meta),
    );
  }

  Future<Map<String, String>> _readChecksums(Directory dir) async {
    final metaFile = File(p.join(dir.path, kSnapshotMetaName));
    if (!await metaFile.exists()) return <String, String>{};
    try {
      final decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is! Map) return <String, String>{};
      final files = decoded['files'];
      if (files is! Map) return <String, String>{};
      final result = <String, String>{};
      files.forEach((key, value) {
        if (value is Map && value['md5'] != null) {
          result[key.toString()] = value['md5'].toString();
        }
      });
      return result;
    } catch (_) {
      return <String, String>{};
    }
  }

  static int _seq = 0;

  static String _newId() {
    final now = DateTime.now();
    final date = '${now.year}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}';
    final time = '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}';
    _seq = (_seq + 1) % 1000;
    return '$date-$time-${_seq.toString().padLeft(3, '0')}';
  }
}

/// 回滚结果。
class SnapshotRestoreResult {
  const SnapshotRestoreResult({
    required this.count,
    this.restored = const <String>[],
    this.error,
  });

  final int count;
  final List<String> restored;
  final String? error;

  bool get success => error == null && count > 0;
}