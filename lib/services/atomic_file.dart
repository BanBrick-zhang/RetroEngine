import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 原子写入与校验和工具。
///
/// 存档同步最怕「写到一半被系统杀掉」导致半文件：这里统一先写同目录的临时
/// 文件、flush 到磁盘后再 rename 覆盖目标。同一文件系统内的 rename 是原子的，
/// 因此目标文件要么是完整旧版本，要么是完整新版本。
class AtomicFile {
  AtomicFile._();

  static final Random _random = Random();

  /// 原子写入 [bytes] 到 [path]。
  ///
  /// 失败时清理临时文件并重新抛出，调用方据此判定失败（目标文件保持不变）。
  static Future<void> writeBytes(String path, List<int> bytes) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final tmp = File('$path.tmp-${_random.nextInt(1 << 30)}');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {
        // 清理失败不影响错误上报。
      }
      rethrow;
    }
  }

  /// 原子写入文本（UTF-8）。
  static Future<void> writeString(String path, String content) =>
      writeBytes(path, utf8Encode(content));

  static List<int> utf8Encode(String value) => utf8.encode(value);

  /// 字节内容的 MD5（十六进制小写），用于跨端比对是否同一份存档。
  static String md5Of(List<int> bytes) => md5.convert(bytes).toString();

  /// 文件内容的 MD5；文件不存在或读取失败时返回 null。
  static Future<String?> md5OfFile(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return md5.convert(await file.readAsBytes()).toString();
    } catch (_) {
      return null;
    }
  }

  /// 移动文件（跨目录时退化为复制 + 删除）。
  static Future<void> move(File source, String targetPath) async {
    await Directory(p.dirname(targetPath)).create(recursive: true);
    try {
      await source.rename(targetPath);
    } on FileSystemException {
      await source.copy(targetPath);
      await source.delete();
    }
  }
}