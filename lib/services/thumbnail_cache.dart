import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 封面 / 媒体图片的磁盘缩略图缓存。
///
/// 网格里同一张 4K 盒图每次冷启动都要重新解码，即使按显示尺寸解码也要读整份
/// 文件。这里把「按显示尺寸解码后的结果」以 PNG 落到应用支持目录，下次启动
/// 直接读几十 KB 的小图，显著缩短首帧时间，也避免重复解码大图。
///
/// 缓存键 = 原图路径 + 修改时间 + 目标尺寸，原图被替换（搜刮更新封面）后
/// 会自动失效；文件本身存放在应用私有目录，不污染用户游戏库。
class ThumbnailCache {
  ThumbnailCache._();

  static final ThumbnailCache instance = ThumbnailCache._();

  /// 磁盘缓存总大小上限，超出后按修改时间清理最旧的。
  static const int maxTotalBytes = 192 * 1024 * 1024;

  /// 小于该尺寸的图片没必要再做缓存（解码成本本来就很低）。
  static const int _minSourceBytes = 96 * 1024;

  static const String _dirName = 'thumbnails';

  String? _root;
  bool _trimmed = false;

  /// 内存缓存条目上限：每条只是一小段字符串，超限后整体清空即可。
  static const int _maxResolvedEntries = 512;

  /// 内存中的「原图 → 缩略图」映射，避免滚动时反复查盘。
  ///
  /// key 含源文件修改时间与目标尺寸：封面被搜刮替换后不会继续命中旧缩略图。
  final Map<String, String> _resolved = <String, String>{};

  int _revision = 0;

  /// 缓存版本号。`DecodedFileImage` 据此判断已挂载的图片是否需要重查缓存。
  int get revision => _revision;

  /// 原图可能被改写（搜刮 / 编辑封面）后调用：清空内存映射并推进版本号。
  void invalidateAll() {
    _revision++;
    _resolved.clear();
  }

  /// 正在生成中的任务，避免同一张图被并发解码。
  final Map<String, Future<String?>> _pending = <String, Future<String?>>{};

  /// 生成任务串行执行：缩略图属于「稍后更好」的优化，绝不能和滚动抢 CPU。
  Future<void> _queue = Future<void>.value();

  Future<String> _rootDir() async {
    final cached = _root;
    if (cached != null) return cached;
    final support = await getApplicationSupportDirectory();
    final dir = p.join(support.path, _dirName);
    _root = dir;
    return dir;
  }

  /// 缓存目录绝对路径（供存储分析统计 / 清理使用）。
  Future<String> directory() => _rootDir();

  String _keyOf(String path, int width, int height, int modifiedMs) {
    final digest = crypto.md5.convert(
      utf8.encode('$path|$width|$height|$modifiedMs'),
    );
    return digest.toString();
  }

  String _memoryKey(String path, int width, int height, int modifiedMs) =>
      '$path|$width|$height|$modifiedMs';

  /// 同步读取已缓存的缩略图路径（未命中返回 null），用于首帧直接命中。
  String? cachedPathFor(
    String path, {
    required int width,
    required int height,
  }) {
    final root = _root;
    if (root == null) {
      // 首次访问时异步预热目录，让后续 ensure 能直接落盘。
      unawaited(_rootDir());
      return null;
    }
    try {
      final stat = File(path).statSync();
      final modifiedMs = stat.modified.millisecondsSinceEpoch;
      final key = _memoryKey(path, width, height, modifiedMs);
      final hit = _resolved[key];
      if (hit != null) return hit;
      final name = _keyOf(path, width, height, modifiedMs);
      final file = File(p.join(root, name.substring(0, 2), '$name.png'));
      if (file.existsSync()) {
        final thumb = file.path;
        _resolved[key] = thumb;
        return thumb;
      }
    } catch (_) {
      // 文件不可访问时按未命中处理。
    }
    return null;
  }

  /// 确保缩略图存在并返回其路径（失败返回 null，调用方回退到原图）。
  Future<String?> ensure(
    String path, {
    required int width,
    required int height,
  }) async {
    if (width <= 0 || height <= 0) return null;
    FileStat stat;
    try {
      stat = await File(path).stat();
    } catch (_) {
      return null;
    }
    if (stat.type == FileSystemEntityType.notFound) return null;
    final modifiedMs = stat.modified.millisecondsSinceEpoch;
    // 与磁盘键保持一致：源文件被替换后旧缩略图不再命中。
    final key = _memoryKey(path, width, height, modifiedMs);
    final hit = _resolved[key];
    if (hit != null) return hit;
    return _pending.putIfAbsent(key, () {
      final task = _queue.then(
        (_) => _generate(path, width, height, key, modifiedMs, stat.size),
      );
      _queue = task.then<void>((_) {}, onError: (Object _) {});
      return task;
    });
  }

  Future<String?> _generate(
    String path,
    int width,
    int height,
    String key,
    int modifiedMs,
    int sourceBytes,
  ) async {
    try {
      if (sourceBytes < _minSourceBytes) return null;
      final root = await _rootDir();
      final name = _keyOf(path, width, height, modifiedMs);
      final target = File(p.join(root, name.substring(0, 2), '$name.png'));
      if (!await target.exists()) {
        final data = await _renderPng(path, width, height);
        if (data == null) return null;
        await target.parent.create(recursive: true);
        final tmp = File('${target.path}.tmp');
        await tmp.writeAsBytes(data, flush: true);
        await tmp.rename(target.path);
        _trimIfNeeded(root);
      }
      if (_resolved.length >= _maxResolvedEntries) _resolved.clear();
      _resolved[key] = target.path;
      return target.path;
    } catch (_) {
      return null;
    } finally {
      _pending.remove(key);
    }
  }

  /// 按目标像素尺寸解码并编码为 PNG；解码过程由引擎在后台线程完成。
  Future<List<int>?> _renderPng(String path, int width, int height) async {
    ui.ImmutableBuffer? buffer;
    ui.Codec? codec;
    ui.Image? image;
    try {
      final bytes = await File(path).readAsBytes();
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (sourceWidth, sourceHeight) {
          // 等比缩放到目标框内，避免拉伸变形。
          final scale = (width / sourceWidth).clamp(0.0, 1.0);
          final scaleY = (height / sourceHeight).clamp(0.0, 1.0);
          final factor = scale < scaleY ? scale : scaleY;
          return ui.TargetImageSize(
            width: (sourceWidth * factor).round().clamp(1, 4096),
            height: (sourceHeight * factor).round().clamp(1, 4096),
          );
        },
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      buffer?.dispose();
    }
  }

  /// 缓存体积统计（字节）。
  Future<int> sizeBytes() async {
    final root = Directory(await _rootDir());
    if (!await root.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  /// 清空缓存，返回释放的字节数。
  Future<int> clear() async {
    final root = Directory(await _rootDir());
    _resolved.clear();
    if (!await root.exists()) return 0;
    var freed = 0;
    try {
      await for (final entity in root.list(followLinks: false)) {
        try {
          if (entity is File) {
            freed += await entity.length();
            await entity.delete();
          } else if (entity is Directory) {
            await for (final file in entity.list(
              recursive: true,
              followLinks: false,
            )) {
              if (file is File) {
                freed += await file.length();
              }
            }
            await entity.delete(recursive: true);
          }
        } catch (_) {}
      }
    } catch (_) {}
    try {
      // 重建空的缓存目录，保证下次写入无需重复创建。
      await root.create(recursive: true);
    } catch (_) {}
    return freed;
  }

  /// 超过上限时按修改时间从旧到新清理，每次会话只做一次。
  Future<void> _trimIfNeeded(String rootPath) async {
    if (_trimmed) return;
    _trimmed = true;
    try {
      final root = Directory(rootPath);
      // 一次遍历同时记录大小与修改时间，避免排序比较器里反复 statSync。
      final files = <({File file, int size, int modified})>[];
      var total = 0;
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          final stat = await entity.stat();
          files.add((
            file: entity,
            size: stat.size,
            modified: stat.modified.millisecondsSinceEpoch,
          ));
          total += stat.size;
        }
      }
      if (total <= maxTotalBytes) return;
      files.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in files) {
        if (total <= maxTotalBytes ~/ 2) break;
        try {
          total -= entry.size;
          await entry.file.delete();
          _resolved.clear();
        } catch (_) {}
      }
    } catch (_) {}
  }
}
