import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'atomic_file.dart';
import 'backup_crypto.dart';
import 'snapshot_service.dart';

/// 导出/导入结果。
class SaveArchiveResult {
  const SaveArchiveResult({
    required this.fileCount,
    this.path,
    this.error,
  });

  final int fileCount;

  /// 导出文件的绝对路径（导入时为空）。
  final String? path;

  final String? error;

  bool get success => error == null;
}

/// 存档备份的 zip 导出 / 导入。
///
/// 备份目录位于应用私有空间，卸载即丢失。导出把全部快照（含元数据）打包成一个
/// 文件，用户可保存到网盘/U 盘；导入时先把现有备份整体改名保留，再解包，
/// 因此导入不会破坏原有历史。可选口令加密，加密后的文件扩展名为 `.sdbk`。
class SaveArchiveService {
  SaveArchiveService._();

  static const String _backupFolderName = 'cloud_save_backups';
  static const String _exportFolderName = 'retroengine_exports';
  static const String _manifestName = 'manifest.json';

  /// 导出全部本地存档快照。
  static Future<SaveArchiveResult> export({String password = ''}) async {
    try {
      final documents = await getApplicationDocumentsDirectory();
      final backupRoot = Directory(p.join(documents.path, _backupFolderName));
      if (!await backupRoot.exists()) {
        return const SaveArchiveResult(fileCount: 0, error: '还没有任何存档快照可导出');
      }

      final archive = Archive();
      var count = 0;
      await for (final entity
          in backupRoot.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final relative =
            p.relative(entity.path, from: backupRoot.path).replaceAll('\\', '/');
        final bytes = await entity.readAsBytes();
        archive.addFile(ArchiveFile(
          '$_backupFolderName/$relative',
          bytes.length,
          bytes,
        ));
        count++;
      }
      if (count == 0) {
        return const SaveArchiveResult(fileCount: 0, error: '还没有任何存档快照可导出');
      }

      final manifest = jsonEncode(<String, dynamic>{
        'app': 'RetroEngine',
        'version': 1,
        'exportedAtMs': DateTime.now().millisecondsSinceEpoch,
        'fileCount': count,
        'encrypted': password.isNotEmpty,
      });
      archive.addFile(ArchiveFile(
        _manifestName,
        manifest.length,
        utf8.encode(manifest),
      ));

      final zipped = ZipEncoder().encode(archive) ?? const <int>[];
      final bytes = BackupCrypto.encrypt(zipped, password);

      final exportDir = Directory(p.join(documents.path, _exportFolderName));
      await exportDir.create(recursive: true);
      final stamp = _stamp();
      final fileName =
          'retroengine-backup-$stamp.${password.isEmpty ? 'zip' : 'sdbk'}';
      final target = p.join(exportDir.path, fileName);
      await AtomicFile.writeBytes(target, bytes);
      return SaveArchiveResult(fileCount: count, path: target);
    } catch (e) {
      return SaveArchiveResult(fileCount: 0, error: _friendly(e));
    }
  }

  /// 从导出的备份文件恢复。
  ///
  /// 现有备份目录会被整体改名为 `cloud_save_backups.pre-import-<时间>`，
  /// 用户确认无误后可自行删除。
  static Future<SaveArchiveResult> import(
    String filePath, {
    String password = '',
  }) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return const SaveArchiveResult(fileCount: 0, error: '备份文件不存在');
      }
      final raw = await file.readAsBytes();
      final List<int> plain;
      try {
        plain = BackupCrypto.decrypt(raw, password);
      } on BackupCryptoException catch (e) {
        return SaveArchiveResult(fileCount: 0, error: e.message);
      }

      final Archive archive;
      try {
        archive = ZipDecoder().decodeBytes(plain, verify: true);
      } catch (_) {
        return const SaveArchiveResult(
          fileCount: 0,
          error: '无法解析备份文件，可能不是本应用导出的 zip',
        );
      }

      final documents = await getApplicationDocumentsDirectory();
      final backupRoot = Directory(p.join(documents.path, _backupFolderName));
      if (await backupRoot.exists()) {
        final stamp = _stamp();
        try {
          await backupRoot.rename('${backupRoot.path}.pre-import-$stamp');
        } catch (_) {
          // 改名失败（例如跨挂载点）时直接追加导入，尽力避免丢数据。
        }
      }
      await backupRoot.create(recursive: true);

      var count = 0;
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final name = entry.name.replaceAll('\\', '/');
        final relative = name.startsWith('$_backupFolderName/')
            ? name.substring(_backupFolderName.length + 1)
            : (name == _manifestName ? '' : name);
        if (relative.isEmpty) continue;
        // 目录穿越保护：拒绝 `..` 与绝对路径。
        if (relative.contains('..') || p.isAbsolute(relative)) continue;
        final content = entry.content;
        if (content is! List<int>) continue;
        await AtomicFile.writeBytes(
          p.joinAll(<String>[backupRoot.path, ...relative.split('/')]),
          content,
        );
        count++;
      }

      if (count == 0) {
        return const SaveArchiveResult(fileCount: 0, error: '备份文件里没有存档快照');
      }
      // 让快照列表立即反映新导入的元数据。
      await SnapshotService.instance.listAll();
      return SaveArchiveResult(fileCount: count, path: backupRoot.path);
    } catch (e) {
      return SaveArchiveResult(fileCount: 0, error: _friendly(e));
    }
  }

  /// 列出已导出的备份文件（最新在前）。
  static Future<List<FileSystemEntity>> listExports() async {
    try {
      final documents = await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(documents.path, _exportFolderName));
      if (!await dir.exists()) return <FileSystemEntity>[];
      final files = await dir
          .list(followLinks: false)
          .where((e) => e is File)
          .toList();
      files.sort((a, b) => b.path.compareTo(a.path));
      return files;
    } catch (_) {
      return <FileSystemEntity>[];
    }
  }

  static Future<void> deleteExport(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  static String _stamp() {
    final now = DateTime.now();
    return '${now.year}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}-'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}';
  }

  static String _friendly(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }
}