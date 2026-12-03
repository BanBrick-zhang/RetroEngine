import 'dart:convert';

/// 快照的来源：同步/启动/回滚前后自动创建，或用户手动创建。
enum SnapshotSource {
  manual('手动快照'),
  beforeSync('同步前'),
  beforeRestore('回滚前'),
  beforeLaunch('启动前'),
  afterLaunch('启动后'),
  beforeImport('导入前');

  final String label;

  const SnapshotSource(this.label);

  static SnapshotSource fromId(String? id) => values.firstWhere(
        (value) => value.name == id,
        orElse: () => SnapshotSource.manual,
      );
}

/// 一次存档快照（本地时间线上的一条记录）。
class SaveSnapshot {
  /// 快照目录名，同时也是稳定 ID（时间戳 + 序号）。
  final String id;

  final String folderId;
  final String folderLabel;

  /// 快照创建时间（毫秒时间戳）。
  final int createdAtMs;

  /// 快照内文件总大小。
  final int sizeBytes;

  /// 快照内文件数量。
  final int fileCount;

  final SnapshotSource source;

  /// 单游戏快照时记录游戏名，全目录快照为 null。
  final String? gameName;

  /// 快照目录的绝对路径。
  final String path;

  /// 附加说明（例如「回滚前自动备份」）。
  final String? note;

  const SaveSnapshot({
    required this.id,
    required this.folderId,
    required this.folderLabel,
    required this.createdAtMs,
    required this.sizeBytes,
    required this.fileCount,
    required this.source,
    required this.path,
    this.gameName,
    this.note,
  });

  DateTime get createdAt => DateTime.fromMillisecondsSinceEpoch(createdAtMs);

  bool get isAuto => source != SnapshotSource.manual;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'folderId': folderId,
        'folderLabel': folderLabel,
        'createdAtMs': createdAtMs,
        'sizeBytes': sizeBytes,
        'fileCount': fileCount,
        'source': source.name,
        'gameName': gameName,
        'note': note,
      };

  static SaveSnapshot? fromJson(Map<String, dynamic> json, String path) {
    final id = json['id']?.toString();
    final folderId = json['folderId']?.toString();
    if (id == null || id.isEmpty || folderId == null || folderId.isEmpty) {
      return null;
    }
    return SaveSnapshot(
      id: id,
      folderId: folderId,
      folderLabel: json['folderLabel']?.toString() ?? '',
      createdAtMs: int.tryParse(json['createdAtMs']?.toString() ?? '') ?? 0,
      sizeBytes: int.tryParse(json['sizeBytes']?.toString() ?? '') ?? 0,
      fileCount: int.tryParse(json['fileCount']?.toString() ?? '') ?? 0,
      source: SnapshotSource.fromId(json['source']?.toString()),
      gameName: json['gameName']?.toString(),
      note: json['note']?.toString(),
      path: path,
    );
  }
}

/// 冲突解决方式。
enum ConflictResolution {
  local('保留本地'),
  remote('保留云端'),
  both('两者都保留');

  final String label;

  const ConflictResolution(this.label);

  static ConflictResolution? fromId(String? id) {
    if (id == null) return null;
    for (final value in values) {
      if (value.name == id) return value;
    }
    return null;
  }
}

/// 同步冲突中心里的一条记录。
class SaveConflict {
  /// `folderId|relative`，同一个文件的冲突只保留最新一条。
  final String id;
  final String folderId;
  final String folderLabel;

  /// 相对存档目录的路径（`/` 分隔）。
  final String relative;

  final int localMs;
  final int remoteMs;
  final int localSize;
  final int remoteSize;
  final int detectedAtMs;

  /// 冲突时两端的文件内容 MD5（拿不到时为 null）。
  ///
  /// 时间戳跨设备不可靠，用户判断「到底哪边是真改动」时以 hash 为准。
  final String? localHash;
  final String? remoteHash;

  /// 已处理时记录用户选择；为空表示待处理。
  final ConflictResolution? resolution;
  final int? resolvedAtMs;

  const SaveConflict({
    required this.id,
    required this.folderId,
    required this.folderLabel,
    required this.relative,
    required this.localMs,
    required this.remoteMs,
    required this.localSize,
    required this.remoteSize,
    required this.detectedAtMs,
    this.localHash,
    this.remoteHash,
    this.resolution,
    this.resolvedAtMs,
  });

  bool get resolved => resolution != null;

  DateTime get detectedAt => DateTime.fromMillisecondsSinceEpoch(detectedAtMs);

  SaveConflict resolve(ConflictResolution choice) => SaveConflict(
        id: id,
        folderId: folderId,
        folderLabel: folderLabel,
        relative: relative,
        localMs: localMs,
        remoteMs: remoteMs,
        localSize: localSize,
        remoteSize: remoteSize,
        detectedAtMs: detectedAtMs,
        localHash: localHash,
        remoteHash: remoteHash,
        resolution: choice,
        resolvedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'folderId': folderId,
        'folderLabel': folderLabel,
        'relative': relative,
        'localMs': localMs,
        'remoteMs': remoteMs,
        'localSize': localSize,
        'remoteSize': remoteSize,
        'detectedAtMs': detectedAtMs,
        if (localHash != null) 'localHash': localHash,
        if (remoteHash != null) 'remoteHash': remoteHash,
        'resolution': resolution?.name,
        'resolvedAtMs': resolvedAtMs,
      };

  static SaveConflict? fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString();
    final relative = json['relative']?.toString();
    if (id == null || id.isEmpty || relative == null || relative.isEmpty) {
      return null;
    }
    return SaveConflict(
      id: id,
      folderId: json['folderId']?.toString() ?? '',
      folderLabel: json['folderLabel']?.toString() ?? '',
      relative: relative,
      localMs: int.tryParse(json['localMs']?.toString() ?? '') ?? 0,
      remoteMs: int.tryParse(json['remoteMs']?.toString() ?? '') ?? 0,
      localSize: int.tryParse(json['localSize']?.toString() ?? '') ?? 0,
      remoteSize: int.tryParse(json['remoteSize']?.toString() ?? '') ?? 0,
      detectedAtMs: int.tryParse(json['detectedAtMs']?.toString() ?? '') ?? 0,
      localHash: _nonEmpty(json['localHash']),
      remoteHash: _nonEmpty(json['remoteHash']),
      resolution: ConflictResolution.fromId(json['resolution']?.toString()),
      resolvedAtMs: int.tryParse(json['resolvedAtMs']?.toString() ?? ''),
    );
  }

  static String? _nonEmpty(Object? value) {
    final text = value?.toString();
    return (text == null || text.isEmpty) ? null : text;
  }
}

/// 「游戏 → 存档文件」映射：一个游戏在某几个目录里对应哪些文件。
class SaveBinding {
  /// 游戏稳定标识（`目录/文件名`）。
  final String gameKey;

  /// 游戏名，用于展示与匹配兜底。
  final String gameName;

  /// 目录 ID -> 该目录下属于此游戏的相对路径列表。
  final Map<String, List<String>> folderFiles;

  final int updatedAtMs;

  const SaveBinding({
    required this.gameKey,
    required this.gameName,
    required this.folderFiles,
    required this.updatedAtMs,
  });

  bool get isEmpty => folderFiles.isEmpty;

  int get fileCount =>
      folderFiles.values.fold<int>(0, (sum, files) => sum + files.length);

  List<String> filesFor(String folderId) =>
      folderFiles[folderId] ?? const <String>[];

  SaveBinding copyWith({
    String? gameName,
    Map<String, List<String>>? folderFiles,
  }) =>
      SaveBinding(
        gameKey: gameKey,
        gameName: gameName ?? this.gameName,
        folderFiles: folderFiles ?? this.folderFiles,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

  SaveBinding withFolder(String folderId, List<String> files) {
    final next = <String, List<String>>{
      for (final entry in folderFiles.entries) entry.key: entry.value,
    };
    if (files.isEmpty) {
      next.remove(folderId);
    } else {
      next[folderId] = List<String>.from(files)..sort();
    }
    return copyWith(folderFiles: next);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'gameKey': gameKey,
        'gameName': gameName,
        'folderFiles': folderFiles,
        'updatedAtMs': updatedAtMs,
      };

  static SaveBinding? fromJson(Map<String, dynamic> json) {
    final gameKey = json['gameKey']?.toString();
    if (gameKey == null || gameKey.isEmpty) return null;
    final raw = json['folderFiles'];
    final folderFiles = <String, List<String>>{};
    if (raw is Map) {
      raw.forEach((folderId, files) {
        if (files is List) {
          folderFiles[folderId.toString()] = files
              .map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList();
        }
      });
    }
    return SaveBinding(
      gameKey: gameKey,
      gameName: json['gameName']?.toString() ?? '',
      folderFiles: folderFiles,
      updatedAtMs: int.tryParse(json['updatedAtMs']?.toString() ?? '') ?? 0,
    );
  }
}

/// 解码映射列表（损坏数据自动跳过）。
List<SaveBinding> decodeBindings(String? raw) {
  if (raw == null || raw.isEmpty) return <SaveBinding>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return <SaveBinding>[];
    return decoded
        .whereType<Map>()
        .map((e) => SaveBinding.fromJson(Map<String, dynamic>.from(e)))
        .whereType<SaveBinding>()
        .toList();
  } catch (_) {
    return <SaveBinding>[];
  }
}

String encodeBindings(List<SaveBinding> bindings) =>
    jsonEncode(bindings.map((b) => b.toJson()).toList());

List<SaveConflict> decodeConflicts(String? raw) {
  if (raw == null || raw.isEmpty) return <SaveConflict>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return <SaveConflict>[];
    return decoded
        .whereType<Map>()
        .map((e) => SaveConflict.fromJson(Map<String, dynamic>.from(e)))
        .whereType<SaveConflict>()
        .toList();
  } catch (_) {
    return <SaveConflict>[];
  }
}

String encodeConflicts(List<SaveConflict> conflicts) =>
    jsonEncode(conflicts.map((c) => c.toJson()).toList());