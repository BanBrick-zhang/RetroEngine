import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/cloud_save.dart';

/// 模拟器存档目录检测与文件过滤。
class EmulatorSaveService {
  EmulatorSaveService._();

  /// Android 共享存储根目录候选。
  ///
  /// `/sdcard`、`/mnt/sdcard` 等都是 `/storage/emulated/0` 的别名（符号链接或
  /// bind mount），指向同一块存储。若不归一化就会把同一个目录识别成两个存档
  /// 目录（例如 `/sdcard/RetroArch/saves` 与
  /// `/storage/emulated/0/RetroArch/saves`），因此统一下沉到 [canonicalPath]。
  static const List<String> _roots = <String>[
    '/storage/emulated/0',
    '/sdcard',
  ];

  /// 共享存储别名的固定映射（前缀匹配）。只用于无 IO 的兜底归一化，
  /// [canonicalPath] 还会额外尝试解析真实符号链接。
  static const Map<String, String> _pathAliases = <String, String>{
    '/sdcard': '/storage/emulated/0',
    '/mnt/sdcard': '/storage/emulated/0',
    '/storage/self/primary': '/storage/emulated/0',
    '/storage/emulated/legacy': '/storage/emulated/0',
  };

  /// 自动检测用到的路径模板，使用 `{root}` 占位。
  static const List<_Candidate> _candidates = <_Candidate>[
    // RetroArch：存档与即时存档分开同步。
    _Candidate(
      EmulatorKind.retroArch,
      'RetroArch 存档',
      'RetroArch-saves',
      '{root}/RetroArch/saves',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.retroArch,
      'RetroArch 即时存档',
      'RetroArch-states',
      '{root}/RetroArch/states',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.retroArch,
      'RetroArch 存档',
      'RetroArch-saves',
      '{root}/Android/data/com.retroarch/files/saves',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.retroArch,
      'RetroArch 存档',
      'RetroArch-saves',
      '{root}/Android/data/com.retroarch.aarch64/files/saves',
      includeAll: true,
    ),
    // PPSSPP：SAVEDATA 与 PPSSPP_STATE。
    _Candidate(
      EmulatorKind.ppsspp,
      'PPSSPP 存档',
      'PPSSPP-SAVEDATA',
      '{root}/PSP/SAVEDATA',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.ppsspp,
      'PPSSPP 即时存档',
      'PPSSPP-states',
      '{root}/PSP/PPSSPP_STATE',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.ppsspp,
      'PPSSPP 存档',
      'PPSSPP-SAVEDATA',
      '{root}/Android/data/org.ppsspp.ppsspp/files/PSP/SAVEDATA',
      includeAll: true,
    ),
    // Citra：优先只同步 3DS 标题数据，避免把整个 sdmc 都传上去。
    _Candidate(
      EmulatorKind.citra,
      'Citra 存档',
      'Citra-Nintendo3DS',
      '{root}/citra-emu/sdmc/Nintendo 3DS',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.citra,
      'Citra 存档',
      'Citra-sdmc',
      '{root}/citra-emu/sdmc',
      includeAll: true,
    ),
    // Azahar（Citra 继任者）：新版目录名为 azahar-emu。
    _Candidate(
      EmulatorKind.azahar,
      'Azahar 存档',
      'Azahar-Nintendo3DS',
      '{root}/azahar-emu/sdmc/Nintendo 3DS',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.azahar,
      'Azahar 存档',
      'Azahar-sdmc',
      '{root}/azahar-emu/sdmc',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.azahar,
      'Azahar 存档',
      'Azahar-sdmc',
      '{root}/Android/data/org.azahar_emu.azahar/files/sdmc',
      includeAll: true,
    ),
    // PCSX2（Android）：记忆卡与即时存档。
    _Candidate(
      EmulatorKind.pcsx2,
      'PCSX2 记忆卡',
      'PCSX2-memcards',
      '{root}/PCSX2/memcards',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.pcsx2,
      'PCSX2 即时存档',
      'PCSX2-states',
      '{root}/PCSX2/sstates',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.pcsx2,
      'PCSX2 记忆卡',
      'PCSX2-memcards',
      '{root}/Android/data/org.pcsx2/files/memcards',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.pcsx2,
      'PCSX2 即时存档',
      'PCSX2-states',
      '{root}/Android/data/org.pcsx2/files/sstates',
      includeAll: true,
    ),
    // AetherSX2：记忆卡与即时存档。
    _Candidate(
      EmulatorKind.aetherSx2,
      'AetherSX2 记忆卡',
      'AetherSX2-memcards',
      '{root}/Android/data/xyz.aethersx2.android/files/memcards',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.aetherSx2,
      'AetherSX2 即时存档',
      'AetherSX2-states',
      '{root}/Android/data/xyz.aethersx2.android/files/sstates',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.aetherSx2,
      'AetherSX2 记忆卡',
      'AetherSX2-memcards',
      '{root}/AetherSX2/memcards',
      includeAll: true,
    ),
    // Dolphin（GameCube / Wii）：GC 记忆卡与 Wii 存档数据。
    _Candidate(
      EmulatorKind.dolphin,
      'Dolphin GC 存档',
      'Dolphin-GC',
      '{root}/dolphin-emu/GC',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.dolphin,
      'Dolphin Wii 存档',
      'Dolphin-Wii',
      '{root}/dolphin-emu/Wii',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.dolphin,
      'Dolphin GC 存档',
      'Dolphin-GC',
      '{root}/Android/data/org.dolphinemu.dolphinemu/files/GC',
      includeAll: true,
    ),
    // DuckStation：记忆卡与即时存档。
    _Candidate(
      EmulatorKind.duckStation,
      'DuckStation 记忆卡',
      'DuckStation-memcards',
      '{root}/duckstation/memcards',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.duckStation,
      'DuckStation 即时存档',
      'DuckStation-states',
      '{root}/duckstation/sstates',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.duckStation,
      'DuckStation 记忆卡',
      'DuckStation-memcards',
      '{root}/Android/data/com.github.stenzek.duckstation/files/memcards',
      includeAll: true,
    ),
    // DraStic（NDS）：backup 与即时存档。
    _Candidate(
      EmulatorKind.drastic,
      'DraStic 存档',
      'DraStic-backup',
      '{root}/DraStic/backup',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.drastic,
      'DraStic 即时存档',
      'DraStic-savestates',
      '{root}/DraStic/savestates',
      includeAll: true,
    ),
    // melonDS（NDS）。
    _Candidate(
      EmulatorKind.melonDs,
      'melonDS 存档',
      'melonDS-saves',
      '{root}/melonDS/saves',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.melonDs,
      'melonDS 即时存档',
      'melonDS-states',
      '{root}/melonDS/states',
      includeAll: true,
    ),
    // MyBoy（GBA/GB）：saves 与即时存档槽位。
    _Candidate(
      EmulatorKind.myBoy,
      'MyBoy 存档',
      'MyBoy-saves',
      '{root}/MyBoy/saves',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.myBoy,
      'MyBoy 即时存档',
      'MyBoy-slots',
      '{root}/MyBoy/slots',
      includeAll: true,
    ),
    // Vita3K（PS Vita）：ux0 用户存档目录。
    _Candidate(
      EmulatorKind.vita3k,
      'Vita3K 存档',
      'Vita3K-savedata',
      '{root}/Android/data/org.vita3k.emulator/files/ux0/user/00/savedata',
      includeAll: true,
    ),
    _Candidate(
      EmulatorKind.vita3k,
      'Vita3K 存档',
      'Vita3K-savedata',
      '{root}/vita3k/ux0/user/00/savedata',
      includeAll: true,
    ),
  ];

  /// 手动目录的默认白名单后缀。
  static const List<String> commonExtensions = <String>[
    'sav', 'srm', 'state', 'saveram', 'dsv', 'mcr', 'mcd', 'ps2', 'p2s',
    'bin', 'dat', 'sfo', 'eep', 'fla', 'mpk', 'rtc', 'sra', 'bak', 'ss0',
    'ss1', 'ss2', 'ss3', 'ss4', 'ss5', 'ss6', 'ss7', 'ss8', 'ss9',
  ];

  /// 扫描全部候选路径，返回检测到的存档目录（已去重、去掉嵌套目录）。
  ///
  /// 去重以 [canonicalPath] 为准：`/sdcard` 与 `/storage/emulated/0` 指向同一
  /// 物理目录，只有归一化后比较才能避免同一存档目录被识别两次。
  static List<CloudSaveFolder> detect() {
    final found = <CloudSaveFolder>[];
    // 已收录目录的归一化路径，用于去重与嵌套判断。
    final foundCanonical = <String>[];
    final seen = <String>{};
    for (final candidate in _candidates) {
      for (final root in _roots) {
        final path = candidate.pathTemplate.replaceAll('{root}', root);
        if (!_isReadableDirectory(path)) continue;
        final canonical = canonicalPath(path);
        // 同一个物理目录只保留先命中的一个（_roots 中 /storage/emulated/0 优先）。
        if (!seen.add(canonical)) continue;
        // 嵌套的父/子目录只保留先命中的一个，避免重复同步。
        final nested = foundCanonical.any((existing) =>
            _isNested(existing, canonical) || _isNested(canonical, existing));
        if (nested) continue;

        found.add(CloudSaveFolder(
          // id 按归一化路径生成，同一目录在 /sdcard 与 /storage/emulated/0
          // 两种写法下 id 保持一致。
          id: folderIdFor(candidate.emulator, canonical),
          emulatorId: candidate.emulator.id,
          label: candidate.label,
          localPath: path,
          remoteName: candidate.remoteName,
          includeAll: candidate.includeAll,
          extensions: candidate.includeAll
              ? const <String>[]
              : commonExtensions,
        ));
        foundCanonical.add(canonical);
      }
    }
    return found;
  }

  /// 归一化本地路径，用于判断两个路径是否指向同一个目录。
  ///
  /// 依次做三件事：规范化分隔符/相对片段 → 替换共享存储别名 → 解析符号链接
  /// （目录不可访问时自动跳过，避免抛异常）。
  static String canonicalPath(String path) {
    var value = _applyAliases(p.normalize(path.trim()));
    try {
      value = p.normalize(Directory(value).resolveSymbolicLinksSync());
    } catch (_) {
      // 权限不足或目录不存在时保留上一步的结果。
    }
    // realpath 在部分设备上会返回 /storage/self/primary 之类的中转路径。
    return _applyAliases(value);
  }

  /// 去掉指向同一物理目录的重复存档目录，保留先出现的一项。
  static List<CloudSaveFolder> dedupeFolders(List<CloudSaveFolder> folders) {
    final seen = <String>{};
    final result = <CloudSaveFolder>[];
    for (final folder in folders) {
      if (!seen.add(canonicalPath(folder.localPath))) continue;
      result.add(folder);
    }
    return result;
  }

  static String _applyAliases(String path) {
    for (final entry in _pathAliases.entries) {
      final alias = entry.key;
      if (path == alias) return entry.value;
      if (path.startsWith('$alias/')) {
        return '${entry.value}${path.substring(alias.length)}';
      }
    }
    return path;
  }

  /// 手动添加目录。
  static CloudSaveFolder? fromManualPath(String path) {
    final normalized = p.normalize(path.trim());
    if (!_isReadableDirectory(normalized)) return null;
    final base = p.basename(normalized);
    return CloudSaveFolder(
      id: folderIdFor(EmulatorKind.custom, normalized),
      emulatorId: EmulatorKind.custom.id,
      label: base.isEmpty ? '手动存档目录' : base,
      localPath: normalized,
      remoteName: sanitizeRemoteName(base.isEmpty ? 'Custom-saves' : base),
      includeAll: true,
      extensions: commonExtensions,
    );
  }

  /// 根据路径生成稳定 ID。
  static String folderIdFor(EmulatorKind kind, String path) {
    var hash = 0x811c9dc5;
    for (final code in '${kind.id}:$path'.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return '${kind.id}-${hash.toRadixString(16).padLeft(8, '0')}';
  }

  /// 云端目录名只保留 ASCII 安全字符，避免 WebDAV 编码差异。
  static String sanitizeRemoteName(String value) {
    var name = value
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '-')
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
    final ascii = name
        .codeUnits
        .where((c) => c >= 0x20 && c < 0x7F)
        .map(String.fromCharCode)
        .join();
    name = ascii.isEmpty ? 'Saves' : ascii;
    if (name.length > 48) name = name.substring(0, 48);
    return name;
  }

  /// 归一化扩展名缓存。
  ///
  /// 扫描 / 同步时会对同一目录下的每个文件调用 [matchFile]，若每次都
  /// `map + toLowerCase` 重建列表，几千个文件就会产生大量临时对象。
  static final Map<String, Set<String>> _extensionCache = <String, Set<String>>{};

  static Set<String> _extensionsOf(CloudSaveFolder folder) {
    final key = '${folder.includeAll}|${folder.extensions.join(',')}';
    final cached = _extensionCache[key];
    if (cached != null) return cached;
    // 目录配置种类有限，超过上限时整体清空即可。
    if (_extensionCache.length > 64) _extensionCache.clear();
    final set = <String>{
      for (final extension in folder.extensions)
        extension.toLowerCase().replaceFirst('.', ''),
    };
    _extensionCache[key] = set;
    return set;
  }

  /// 判断文件是否属于需要同步的存档。
  static bool matchFile(CloudSaveFolder folder, String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.startsWith('.')) {
      // .nomedia 等标记文件不同步，但允许 .srm 这类隐藏存档。
      if (!_hasSyncedExtension(folder, lower)) return false;
    }
    if (lower.endsWith('.tmp') ||
        lower.endsWith('.part') ||
        lower.endsWith('.crdownload') ||
        lower.endsWith('.log') ||
        lower == 'thumbs.db' ||
        lower == 'desktop.ini') {
      return false;
    }
    if (folder.includeAll) return true;
    final dot = lower.lastIndexOf('.');
    if (dot < 0 || dot == lower.length - 1) return false;
    final ext = lower.substring(dot + 1);
    return _extensionsOf(folder).contains(ext);
  }

  static bool _hasSyncedExtension(CloudSaveFolder folder, String lowerName) {
    final dot = lowerName.lastIndexOf('.');
    if (dot < 0) return false;
    final ext = lowerName.substring(dot + 1);
    return _extensionsOf(folder).contains(ext);
  }

  /// 递归统计目录内待同步文件数量，供 UI 展示；超过 [limit] 时提前结束。
  static Future<int> countFiles(CloudSaveFolder folder,
      {int limit = 2000}) async {
    final dir = Directory(folder.localPath);
    if (!await dir.exists()) return 0;
    var count = 0;
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        if (!matchFile(folder, p.basename(entity.path))) continue;
        count++;
        if (count >= limit) break;
      }
    } catch (_) {
      // 权限不足时按 0 处理。
    }
    return count;
  }

  /// 递归统计目录总大小。
  static Future<int> folderSize(CloudSaveFolder folder, {int limit = 2000}) async {
    final dir = Directory(folder.localPath);
    if (!await dir.exists()) return 0;
    var size = 0;
    var count = 0;
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        if (!matchFile(folder, p.basename(entity.path))) continue;
        try {
          size += await entity.length();
        } catch (_) {}
        count++;
        if (count >= limit) break;
      }
    } catch (_) {}
    return size;
  }

  static Future<DateTime?> latestModified(CloudSaveFolder folder) async {
    final dir = Directory(folder.localPath);
    if (!await dir.exists()) return null;
    DateTime? latest;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (!matchFile(folder, p.basename(entity.path))) continue;
        final modified = await entity.lastModified();
        if (latest == null || modified.isAfter(latest)) latest = modified;
      }
    } catch (_) {}
    return latest;
  }

  static bool _isReadableDirectory(String path) {
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) return false;
      dir.listSync(recursive: false).take(1).toList();
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _isNested(String parent, String child) {
    final normalizedParent = p.normalize(parent);
    final normalizedChild = p.normalize(child);
    return normalizedChild.startsWith('$normalizedParent/');
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}

class _Candidate {
  final EmulatorKind emulator;
  final String label;
  final String remoteName;
  final String pathTemplate;
  final bool includeAll;

  const _Candidate(
    this.emulator,
    this.label,
    this.remoteName,
    this.pathTemplate, {
    this.includeAll = false,
  });
}