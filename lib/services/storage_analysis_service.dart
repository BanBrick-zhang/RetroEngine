import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../models/library.dart';
import 'library_index.dart';
import 'thumbnail_cache.dart';

/// 单个游戏的存储占用。
class GameStorage {
  final String name;
  final String platform;
  final int romBytes;
  final int mediaBytes;
  final int saveBytes;

  const GameStorage({
    required this.name,
    required this.platform,
    this.romBytes = 0,
    this.mediaBytes = 0,
    this.saveBytes = 0,
  });

  int get totalBytes => romBytes + mediaBytes + saveBytes;
}

/// 单个平台的存储占用。
class PlatformStorage {
  final String platform;
  final String directory;
  final int gameCount;
  final int romBytes;
  final int mediaBytes;
  final int saveBytes;

  /// 配置文件等其它占用。
  final int otherBytes;

  const PlatformStorage({
    required this.platform,
    required this.directory,
    this.gameCount = 0,
    this.romBytes = 0,
    this.mediaBytes = 0,
    this.saveBytes = 0,
    this.otherBytes = 0,
  });

  int get totalBytes => romBytes + mediaBytes + saveBytes + otherBytes;
}

/// 可清理的缓存项。
class CacheEntry {
  final String id;
  final String label;
  final String detail;

  /// 占用字节数，清理后由服务重新统计。
  final int bytes;
  final bool clearable;

  const CacheEntry({
    required this.id,
    required this.label,
    required this.detail,
    required this.bytes,
    this.clearable = true,
  });
}

/// 存储分析结果。
class StorageReport {
  final List<PlatformStorage> platforms;

  /// 占用最大的游戏（按总占用降序，最多 [maxGames] 条）。
  final List<GameStorage> games;
  final List<CacheEntry> caches;

  const StorageReport({
    required this.platforms,
    required this.games,
    required this.caches,
  });

  static const int maxGames = 200;

  int get romBytes =>
      platforms.fold<int>(0, (sum, item) => sum + item.romBytes);
  int get mediaBytes =>
      platforms.fold<int>(0, (sum, item) => sum + item.mediaBytes);
  int get saveBytes =>
      platforms.fold<int>(0, (sum, item) => sum + item.saveBytes);
  int get otherBytes =>
      platforms.fold<int>(0, (sum, item) => sum + item.otherBytes);
  int get cacheBytes => caches.fold<int>(0, (sum, item) => sum + item.bytes);

  /// 游戏库目录总占用（不含应用私有缓存）。
  int get libraryBytes =>
      platforms.fold<int>(0, (sum, item) => sum + item.totalBytes);

  int get totalBytes => libraryBytes + cacheBytes;

  /// 占用从大到小排序的平台。
  List<PlatformStorage> get sortedPlatforms =>
      platforms.toList()..sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
}

/// 存储占用统计与缓存清理。
///
/// 目录遍历与文件分类都在后台 isolate 完成，几千个 ROM 的库也不会卡住 UI。
class StorageAnalysisService {
  StorageAnalysisService._();

  static const Set<String> _imageExtensions = <String>{
    'png',
    'jpg',
    'jpeg',
    'webp',
    'gif',
    'bmp',
    'avif',
  };

  static const Set<String> _videoExtensions = <String>{
    'mp4',
    'webm',
    'mkv',
    'avi',
    'mov',
    'm4v',
  };

  static const Set<String> _saveExtensions = <String>{
    'sav',
    'srm',
    'state',
    'ss0',
    'ss1',
    'ss2',
    'ss3',
    'dsv',
    'rtc',
    'eep',
    'fla',
    'mpk',
    'sa1',
  };

  static const Set<String> _saveDirs = <String>{
    'save',
    'saves',
    'savestate',
    'savestates',
    'states',
    'backup',
    'backups',
  };

  /// 扫描全部平台目录并汇总应用缓存占用。
  static Future<StorageReport> analyze(List<PlatformLibrary> libraries) async {
    final payload = <Map<String, dynamic>>[];
    for (final library in libraries) {
      payload.add(<String, dynamic>{
        'platform': library.platform,
        'dir': library.directory,
        'games': <Map<String, dynamic>>[
          for (final game in library.games)
            <String, dynamic>{
              'name': game.name.trim().isEmpty ? game.file : game.name,
              'file': _normalize(game.file),
              'media': <String>[
                for (final media in <String?>[
                  game.cover,
                  game.video,
                  game.wheel,
                  game.boxTexture,
                  game.box3D,
                  game.support2D,
                  game.fanart,
                  game.mixrbv,
                ])
                  if (media != null && media.isNotEmpty) _normalize(media),
              ],
            },
        ],
      });
    }

    final raw = await Isolate.run(() => _analyzeSync(payload));
    final platforms = <PlatformStorage>[
      for (final item in (raw['platforms'] as List).whereType<Map>())
        PlatformStorage(
          platform: item['platform'] as String? ?? '',
          directory: item['dir'] as String? ?? '',
          gameCount: (item['games'] as num?)?.toInt() ?? 0,
          romBytes: (item['rom'] as num?)?.toInt() ?? 0,
          mediaBytes: (item['media'] as num?)?.toInt() ?? 0,
          saveBytes: (item['save'] as num?)?.toInt() ?? 0,
          otherBytes: (item['other'] as num?)?.toInt() ?? 0,
        ),
    ];
    final games = <GameStorage>[
      for (final item in (raw['games'] as List).whereType<Map>())
        GameStorage(
          name: item['name'] as String? ?? '',
          platform: item['platform'] as String? ?? '',
          romBytes: (item['rom'] as num?)?.toInt() ?? 0,
          mediaBytes: (item['media'] as num?)?.toInt() ?? 0,
          saveBytes: (item['save'] as num?)?.toInt() ?? 0,
        ),
    ];
    games.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));

    return StorageReport(
      platforms: platforms,
      games: games.take(StorageReport.maxGames).toList(growable: false),
      caches: await _collectCaches(),
    );
  }

  static Future<List<CacheEntry>> _collectCaches() async {
    final thumbDir = Directory(await ThumbnailCache.instance.directory());
    final thumbBytes = await ThumbnailCache.instance.sizeBytes();

    final indexPath = await LibraryIndex.cachePath();
    var indexBytes = 0;
    try {
      indexBytes = await File(indexPath).length();
    } catch (_) {}

    return <CacheEntry>[
      CacheEntry(
        id: 'thumbnail',
        label: '缩略图缓存',
        detail: thumbDir.path,
        bytes: thumbBytes,
      ),
      CacheEntry(
        id: 'index',
        label: '扫描索引缓存',
        detail: indexPath,
        bytes: indexBytes,
      ),
    ];
  }

  /// 清理指定缓存项，返回释放的字节数。
  static Future<int> clearCache(String id) async {
    switch (id) {
      case 'thumbnail':
        return ThumbnailCache.instance.clear();
      case 'index':
        final path = await LibraryIndex.cachePath();
        final file = File(path);
        try {
          if (await file.exists()) {
            final size = await file.length();
            await file.delete();
            return size;
          }
        } catch (_) {}
        return 0;
      default:
        return 0;
    }
  }

  /// 清理全部缓存，返回释放的字节数。
  static Future<int> clearAllCaches() async {
    var freed = 0;
    for (final entry in await _collectCaches()) {
      if (!entry.clearable) continue;
      freed += await clearCache(entry.id);
    }
    return freed;
  }

  // ---------------------------------------------------------------------------
  // isolate 内部实现
  // ---------------------------------------------------------------------------

  static Map<String, dynamic> _analyzeSync(List<Map<String, dynamic>> payload) {
    final platformResults = <Map<String, dynamic>>[];
    final gameResults = <Map<String, dynamic>>[];

    for (final task in payload) {
      final platformName = task['platform'] as String? ?? '';
      final directory = task['dir'] as String? ?? '';
      final games = (task['games'] as List).whereType<Map>().toList();

      // 相对路径 → (游戏下标, 是否为媒体)
      final owners = <String, int>{};
      final mediaOwners = <String, int>{};
      for (var index = 0; index < games.length; index++) {
        final game = games[index];
        final file = game['file'] as String? ?? '';
        if (file.isNotEmpty) owners[file] = index;
        for (final media in (game['media'] as List).whereType<String>()) {
          mediaOwners[media] = index;
        }
      }

      final rom = <int, int>{};
      final media = <int, int>{};
      final save = <int, int>{};
      final other = <int, int>{};

      void add(Map<int, int> bucket, int owner, int size) {
        bucket[owner] = (bucket[owner] ?? 0) + size;
      }

      void visit(String dirPath) {
        List<FileSystemEntity> entities;
        try {
          entities = Directory(dirPath).listSync(followLinks: false);
        } catch (_) {
          return;
        }
        for (final entity in entities) {
          final name = p.basename(entity.path);
          if (name.startsWith('.')) continue;
          final isDir = entity is Directory;
          if (isDir) {
            visit(entity.path);
            continue;
          }
          int size;
          try {
            size = entity.statSync().size;
          } catch (_) {
            continue;
          }
          final relative = _normalize(p.relative(entity.path, from: directory));
          final gameOwner = owners[relative] ?? mediaOwners[relative];
          final kind = _classify(
            relative: relative,
            platformName: platformName,
          );

          if (kind == _Kind.save) {
            add(save, gameOwner ?? -1, size);
          } else if (kind == _Kind.media) {
            add(media, gameOwner ?? -1, size);
          } else if (kind == _Kind.rom) {
            add(rom, gameOwner ?? -1, size);
          } else {
            add(other, gameOwner ?? -1, size);
          }
        }
      }

      if (directory.isNotEmpty) visit(directory);

      // 平台汇总里包含未归属到具体游戏的条目（下标 -1）。
      platformResults.add(<String, dynamic>{
        'platform': platformName,
        'dir': directory,
        'games': games.length,
        'rom': _sumOf(rom),
        'media': _sumOf(media),
        'save': _sumOf(save),
        'other': _sumOf(other),
      });

      for (var index = 0; index < games.length; index++) {
        final game = games[index];
        gameResults.add(<String, dynamic>{
          'name': game['name'] as String? ?? '',
          'platform': platformName,
          'rom': rom[index] ?? 0,
          'media': media[index] ?? 0,
          'save': save[index] ?? 0,
        });
      }

      // 多碟镜像里 .bin 被索引忽略时，平台 ROM 汇总仍应如实反映目录占用，
      // 因此平台总量直接用桶内求和（含 -1 未归属项）。
    }

    return <String, dynamic>{
      'platforms': platformResults,
      'games': gameResults,
    };
  }

  static int _sumOf(Map<int, int> bucket) =>
      bucket.values.fold<int>(0, (sum, value) => sum + value);

  static _Kind _classify({
    required String relative,
    required String platformName,
  }) {
    final segments = relative.split('/');
    final ext = p.extension(relative).toLowerCase().replaceFirst('.', '');
    final lowerSegments = segments.map((e) => e.toLowerCase()).toList();

    if (lowerSegments.any(_saveDirs.contains) ||
        _saveExtensions.contains(ext)) {
      return _Kind.save;
    }
    if (lowerSegments.contains('media') ||
        _imageExtensions.contains(ext) ||
        _videoExtensions.contains(ext)) {
      return _Kind.media;
    }
    if (PlatformCatalog.isRomForPlatform(relative, platformName)) {
      return _Kind.rom;
    }
    return _Kind.other;
  }

  static String _normalize(String value) =>
      value.replaceAll('\\', '/').replaceFirst(RegExp(r'^\./'), '');
}

enum _Kind { rom, media, save, other }
