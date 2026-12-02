import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/library.dart';

/// 扫描得到的一个 ROM 文件。
class RomFileInfo {
  /// 相对平台目录的路径（统一使用 `/` 分隔）。
  final String relativePath;
  final int sizeBytes;
  final int modifiedMs;

  const RomFileInfo({
    required this.relativePath,
    required this.sizeBytes,
    required this.modifiedMs,
  });

  String get extension =>
      p.extension(relativePath).toLowerCase().replaceFirst('.', '');

  Map<String, dynamic> toJson() => <String, dynamic>{
    'r': relativePath,
    's': sizeBytes,
    'm': modifiedMs,
  };

  static RomFileInfo fromJson(Map<String, dynamic> json) => RomFileInfo(
    relativePath: json['r'] as String? ?? '',
    sizeBytes: (json['s'] as num?)?.toInt() ?? 0,
    modifiedMs: (json['m'] as num?)?.toInt() ?? 0,
  );
}

/// 目录扫描缓存中的一条子项。
class _Child {
  final String name;
  final bool isDir;
  final int size;
  final int modifiedMs;

  const _Child(this.name, this.isDir, this.size, this.modifiedMs);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'n': name,
    if (isDir) 'd': 1,
    if (!isDir) 's': size,
    if (!isDir) 'm': modifiedMs,
  };

  static _Child fromJson(Map<String, dynamic> json) => _Child(
    json['n'] as String? ?? '',
    (json['d'] as num?)?.toInt() == 1,
    (json['s'] as num?)?.toInt() ?? 0,
    (json['m'] as num?)?.toInt() ?? 0,
  );
}

/// 大库扫描索引。
///
/// 三件事：
/// 1. **按 mtime 增量扫描**：目录 mtime 未变化时直接复用上次记录的子项，
///    只对变化的目录重新列目录，避免每次启动都 stat 上千个文件。
/// 2. **索引持久化**：索引写在应用支持目录，冷启动也能直接复用。
/// 3. **后台 isolate**：目录遍历与大小统计放在 [Isolate.run] 中执行，
///    CPU / IO 密集工作不占用 UI 线程。
class LibraryIndex {
  static const int version = 2;
  static const String fileName = 'library_index.json';
  static String? _cachePathCache;

  /// 索引文件路径（应用支持目录，不污染用户游戏库）。
  ///
  /// 在单元测试或平台插件不可用的环境下退化为系统临时目录，
  /// 保证「索引只是加速手段，缺失时仍能正常扫描」。
  static Future<String> cachePath() async {
    final cached = _cachePathCache;
    if (cached != null) return cached;
    String base;
    try {
      base = (await getApplicationSupportDirectory()).path;
    } catch (_) {
      base = Directory.systemTemp.path;
    }
    final path = p.join(base, fileName);
    _cachePathCache = path;
    return path;
  }

  /// 读取索引目录缓存；文件缺失/损坏/版本不符时返回空表。
  static Future<Map<String, dynamic>> loadDirCache(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return <String, dynamic>{};
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map<String, dynamic>) return <String, dynamic>{};
      if ((raw['version'] as num?)?.toInt() != version) {
        return <String, dynamic>{};
      }
      final dirs = raw['dirs'];
      if (dirs is Map) return dirs.cast<String, dynamic>();
      return <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 原子写入索引（先写临时文件再 rename，避免中途被杀进程导致索引损坏）。
  static Future<void> saveDirCache(
    String path,
    Map<String, dynamic> dirs,
  ) async {
    try {
      final file = File(path);
      await file.parent.create(recursive: true);
      final tmp = File('$path.tmp');
      await tmp.writeAsString(
        jsonEncode(<String, dynamic>{'version': version, 'dirs': dirs}),
        flush: true,
      );
      await tmp.rename(path);
    } catch (_) {
      // 索引只是加速缓存，写失败不影响功能。
    }
  }

  /// 扫描平台目录（可在 isolate 中调用），返回 ROM 列表。
  ///
  /// [dirs] 是可复用的目录缓存：函数会把本次扫描到的目录信息写回去
  /// （只保留 [platformDir] 下的条目），返回的 Map 用于持久化。
  /// [useCache] 为 false 时忽略已有缓存，全量重建。
  static Map<String, dynamic> scanPlatformSync({
    required String platformDir,
    required String? platformName,
    required Map<String, dynamic> dirs,
    int maxDepth = 4,
    bool useCache = true,
  }) {
    final found = <RomFileInfo>[];
    final visited = <String>{};

    void walk(String dirPath, int depth) {
      if (depth > maxDepth) return;
      visited.add(dirPath);

      final mtime = _directoryMtime(dirPath);
      final cached = useCache ? dirs[dirPath] : null;
      List<_Child> children;
      if (mtime != null &&
          cached is Map &&
          (cached['mtime'] as num?)?.toInt() == mtime &&
          cached['children'] is List) {
        children = (cached['children'] as List)
            .whereType<Map>()
            .map((e) => _Child.fromJson(e.cast<String, dynamic>()))
            .toList();
      } else {
        children = _listChildren(dirPath);
        if (mtime != null) {
          dirs[dirPath] = <String, dynamic>{
            'mtime': mtime,
            'children': children.map((e) => e.toJson()).toList(),
          };
        }
      }

      for (final child in children) {
        if (child.name.startsWith('.') || child.name.toLowerCase() == 'media') {
          continue;
        }
        final full = p.join(dirPath, child.name);
        if (child.isDir) {
          walk(full, depth + 1);
        } else if (PlatformCatalog.isRomForPlatform(full, platformName)) {
          found.add(
            RomFileInfo(
              relativePath: p
                  .relative(full, from: platformDir)
                  .replaceAll('\\', '/'),
              sizeBytes: child.size,
              modifiedMs: child.modifiedMs,
            ),
          );
        }
      }
    }

    walk(platformDir, 0);

    // 清理本平台下已不存在的目录缓存，避免索引无限膨胀。
    final prefix = p.normalize(platformDir);
    dirs.removeWhere((key, _) {
      final normalized = p.normalize(key);
      final inside = normalized == prefix || normalized.startsWith('$prefix/');
      // 只清理“属于本平台但本次没有访问到”的目录；其它平台的条目保持不动。
      return inside && !visited.contains(key);
    });

    found.sort((a, b) => a.relativePath.compareTo(b.relativePath));

    // 同名 .bin + .cue / .chd 等多碟镜像只保留一个主条目。
    final discBases = found
        .where(
          (rom) => const <String>{
            '.cue',
            '.chd',
            '.m3u',
            '.toc',
          }.contains(p.extension(rom.relativePath).toLowerCase()),
        )
        .map(
          (rom) => rom.relativePath.substring(
            0,
            rom.relativePath.length - p.extension(rom.relativePath).length,
          ),
        )
        .toSet();
    final roms = found
        .where(
          (rom) =>
              p.extension(rom.relativePath).toLowerCase() != '.bin' ||
              !discBases.contains(
                rom.relativePath.substring(0, rom.relativePath.length - 4),
              ),
        )
        .toList();

    return <String, dynamic>{
      'roms': roms.map((e) => e.toJson()).toList(),
      'dirs': dirs,
    };
  }

  /// 在后台 isolate 中扫描平台目录。
  static Future<List<RomFileInfo>> scanPlatform({
    required String platformDir,
    String? platformName,
    int maxDepth = 4,
    bool useCache = true,
  }) async {
    final cachePath = await LibraryIndex.cachePath();
    final payload = await loadDirCache(cachePath);
    final result = await Isolate.run(
      () => scanPlatformSync(
        platformDir: platformDir,
        platformName: platformName,
        dirs: payload,
        maxDepth: maxDepth,
        useCache: useCache,
      ),
    );
    await saveDirCache(
      cachePath,
      (result['dirs'] as Map).cast<String, dynamic>(),
    );
    final roms = (result['roms'] as List)
        .whereType<Map>()
        .map((e) => RomFileInfo.fromJson(e.cast<String, dynamic>()))
        .toList();
    return roms;
  }

  static int? _directoryMtime(String dirPath) {
    try {
      return Directory(dirPath).statSync().modified.millisecondsSinceEpoch;
    } catch (_) {
      return null;
    }
  }

  static List<_Child> _listChildren(String dirPath) {
    final result = <_Child>[];
    try {
      for (final entity in Directory(dirPath).listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.isEmpty) continue;
        try {
          final stat = entity.statSync();
          result.add(
            _Child(
              name,
              stat.type == FileSystemEntityType.directory,
              stat.size,
              stat.modified.millisecondsSinceEpoch,
            ),
          );
        } catch (_) {
          // 单个条目无法访问（权限/失效链接）时跳过。
        }
      }
    } catch (_) {
      // 目录不可读时返回空列表，保持扫描流程不中断。
    }
    result.sort((a, b) => a.name.compareTo(b.name));
    return result;
  }
}
