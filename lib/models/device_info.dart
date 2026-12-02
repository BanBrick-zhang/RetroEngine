/// 多设备同步用的设备记录。
library;

/// 一台已同步过的设备。
class DeviceRecord {
  /// 设备唯一标识（首次运行生成，随备份一起上传）。
  final String id;

  /// 展示名：用户自定义名，或「品牌 型号」。
  final String name;

  /// 平台标识（android / ios / desktop）。
  final String platform;

  /// 设备上的应用版本。
  final String appVersion;

  /// 该设备最近一次同步的时间（毫秒时间戳，0 表示从未同步）。
  final int lastSyncMs;

  /// 首次出现时间（毫秒时间戳）。
  final int firstSeenMs;

  const DeviceRecord({
    required this.id,
    required this.name,
    required this.platform,
    this.appVersion = '',
    this.lastSyncMs = 0,
    this.firstSeenMs = 0,
  });

  DeviceRecord copyWith({
    String? name,
    String? platform,
    String? appVersion,
    int? lastSyncMs,
    int? firstSeenMs,
  }) {
    return DeviceRecord(
      id: id,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      appVersion: appVersion ?? this.appVersion,
      lastSyncMs: lastSyncMs ?? this.lastSyncMs,
      firstSeenMs: firstSeenMs ?? this.firstSeenMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'platform': platform,
    'app_version': appVersion,
    'last_sync_ms': lastSyncMs,
    'first_seen_ms': firstSeenMs,
  };

  factory DeviceRecord.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic value) => int.tryParse(value?.toString() ?? '') ?? 0;
    return DeviceRecord(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '未知设备').toString(),
      platform: (json['platform'] ?? '').toString(),
      appVersion: (json['app_version'] ?? '').toString(),
      lastSyncMs: asInt(json['last_sync_ms']),
      firstSeenMs: asInt(json['first_seen_ms']),
    );
  }
}

/// 云端记录的全部设备。
class DeviceRegistry {
  final List<DeviceRecord> devices;

  const DeviceRegistry({this.devices = const <DeviceRecord>[]});

  /// 按最后同步时间倒序，从未同步的排最后。
  List<DeviceRecord> get sorted {
    final list = <DeviceRecord>[...devices];
    list.sort((a, b) => b.lastSyncMs.compareTo(a.lastSyncMs));
    return list;
  }

  DeviceRecord? byId(String id) {
    for (final device in devices) {
      if (device.id == id) return device;
    }
    return null;
  }

  /// 插入或更新一台设备（以 [id] 为准，保留较早的 firstSeen）。
  DeviceRegistry upsert(DeviceRecord record) {
    final next = <DeviceRecord>[];
    var replaced = false;
    for (final device in devices) {
      if (device.id != record.id) {
        next.add(device);
        continue;
      }
      replaced = true;
      final firstSeen = device.firstSeenMs > 0 &&
              (record.firstSeenMs == 0 || device.firstSeenMs < record.firstSeenMs)
          ? device.firstSeenMs
          : record.firstSeenMs;
      next.add(record.copyWith(firstSeenMs: firstSeen));
    }
    if (!replaced) next.add(record);
    return DeviceRegistry(devices: next);
  }

  /// 合并两份设备列表：同一设备取较新的同步时间与较新的名字。
  DeviceRegistry merge(DeviceRegistry other) {
    var result = DeviceRegistry(devices: <DeviceRecord>[...devices]);
    for (final incoming in other.devices) {
      final existing = result.byId(incoming.id);
      if (existing == null) {
        result = DeviceRegistry(devices: <DeviceRecord>[
          ...result.devices,
          incoming,
        ]);
        continue;
      }
      result = result.upsert(
        existing.copyWith(
          name: incoming.lastSyncMs >= existing.lastSyncMs
              ? incoming.name
              : existing.name,
          platform: incoming.platform.isEmpty
              ? existing.platform
              : incoming.platform,
          appVersion: incoming.appVersion.isEmpty
              ? existing.appVersion
              : incoming.appVersion,
          lastSyncMs: incoming.lastSyncMs > existing.lastSyncMs
              ? incoming.lastSyncMs
              : existing.lastSyncMs,
          firstSeenMs: existing.firstSeenMs == 0
              ? incoming.firstSeenMs
              : existing.firstSeenMs,
        ),
      );
    }
    return result;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': 1,
    'devices': devices.map((d) => d.toJson()).toList(),
  };

  factory DeviceRegistry.fromJson(Map<String, dynamic> json) {
    final raw = json['devices'];
    final devices = <DeviceRecord>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final record = DeviceRecord.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (record.id.isNotEmpty) devices.add(record);
        }
      }
    }
    return DeviceRegistry(devices: devices);
  }
}