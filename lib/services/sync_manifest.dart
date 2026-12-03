import 'dart:convert';

/// 云端 manifest 中的单文件记录。
///
/// manifest 存在云端目录里，是「任何设备都能读到的同步基线」：
/// 时间戳跨设备不可靠，因此记录内容 MD5 与 ETag，用来判断内容是否真的变了。
class RemoteFileRecord {
  /// 文件内容 MD5（小写十六进制）。
  final String hash;

  /// 上传时服务端返回的 ETag；服务端不支持时为 null。
  final String? etag;

  final int size;

  /// 上传时服务端看到的修改时间（毫秒）；未知时为 0。
  final int remoteMs;

  /// 该文件的 manifest 版本，每次成功上传自增。
  final int ver;

  const RemoteFileRecord({
    required this.hash,
    this.etag,
    required this.size,
    this.remoteMs = 0,
    this.ver = 1,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'h': hash,
        if (etag != null) 'e': etag,
        's': size,
        if (remoteMs > 0) 'm': remoteMs,
        'v': ver,
      };

  static RemoteFileRecord? fromJson(Object? value) {
    if (value is! Map) return null;
    final hash = value['h']?.toString() ?? '';
    if (hash.isEmpty) return null;
    return RemoteFileRecord(
      hash: hash,
      etag: _nonEmpty(value['e']),
      size: int.tryParse(value['s']?.toString() ?? '') ?? 0,
      remoteMs: int.tryParse(value['m']?.toString() ?? '') ?? 0,
      ver: int.tryParse(value['v']?.toString() ?? '') ?? 1,
    );
  }

  RemoteFileRecord bump({String? etag, int? remoteMs, int? size}) =>
      RemoteFileRecord(
        hash: hash,
        etag: etag ?? this.etag,
        size: size ?? this.size,
        remoteMs: remoteMs ?? this.remoteMs,
        ver: ver + 1,
      );

  static String? _nonEmpty(Object? value) {
    final text = value?.toString();
    return (text == null || text.isEmpty) ? null : text;
  }
}

/// 云端同步清单，存放在每个存档目录根下的 [fileName]。
class RemoteManifest {
  /// 文件名固定放在同步目录根部，扫描时会被排除。
  static const String fileName = '.retrosync-manifest.json';

  static const int schemaVersion = 1;

  /// 整个清单的版本号，每写一次自增，便于跨设备发现「清单被更新过」。
  final int version;

  final int updatedAtMs;

  final Map<String, RemoteFileRecord> files;

  const RemoteManifest({
    this.version = 0,
    this.updatedAtMs = 0,
    this.files = const <String, RemoteFileRecord>{},
  });

  RemoteFileRecord? operator [](String relative) => files[relative];

  bool get isEmpty => files.isEmpty;

  String encode() => jsonEncode(<String, dynamic>{
        'schema': schemaVersion,
        'version': version,
        'updatedAt': updatedAtMs,
        'files': files.map((key, value) => MapEntry(key, value.toJson())),
      });

  /// 解析 manifest；内容损坏或版本不认识时返回 null（按「没有基线」处理）。
  static RemoteManifest? decode(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final schema = int.tryParse(decoded['schema']?.toString() ?? '') ?? 0;
      if (schema > schemaVersion) return null;
      final files = <String, RemoteFileRecord>{};
      final rawFiles = decoded['files'];
      if (rawFiles is Map) {
        rawFiles.forEach((key, value) {
          final record = RemoteFileRecord.fromJson(value);
          if (record != null) files[key.toString()] = record;
        });
      }
      return RemoteManifest(
        version: int.tryParse(decoded['version']?.toString() ?? '') ?? 0,
        updatedAtMs: int.tryParse(decoded['updatedAt']?.toString() ?? '') ?? 0,
        files: files,
      );
    } catch (_) {
      return null;
    }
  }

  /// 生成更新后的清单：只保留本次成功同步过的文件，移除已删除的条目。
  RemoteManifest bump(
    Map<String, RemoteFileRecord> updated, {
    required int nowMs,
  }) =>
      RemoteManifest(
        version: version + 1,
        updatedAtMs: nowMs,
        files: Map<String, RemoteFileRecord>.unmodifiable(updated),
      );

  /// 判断某个文件是否被 reserved（manifest 自身与冲突备份不参与同步）。
  static bool isReserved(String relative) {
    final name = relative.split('/').last.toLowerCase();
    if (name == fileName.toLowerCase()) return true;
    if (name.contains('.conflict-')) return true;
    if (name.startsWith('.retrosync')) return true;
    return false;
  }
}