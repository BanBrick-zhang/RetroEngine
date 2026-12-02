import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../models/device_info.dart';
import 'account_service.dart';
import 'emulator_service.dart';
import 'preferences_service.dart';
import 'version_service.dart';
import 'webdav_service.dart';

/// 设备身份与云端设备列表。
///
/// 设备标识只在本机生成一次并持久化，不会因为退出账号而变化；
/// 云端设备列表存放在 `accounts/<用户名>/devices.json`，与账号数据同目录。
class DeviceService {
  DeviceService._();

  static final DeviceService instance = DeviceService._();

  DeviceRecord? _cached;

  /// 当前设备的记录（必要时生成 ID 与名称）。
  Future<DeviceRecord> current() async {
    final cached = _cached;
    if (cached != null) return cached;

    var id = await PreferencesService.deviceId;
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await PreferencesService.setDeviceId(id);
    }
    final customName = await PreferencesService.deviceName;
    final name = (customName == null || customName.trim().isEmpty)
        ? await _defaultName()
        : customName.trim();
    final record = DeviceRecord(
      id: id,
      name: name,
      platform: Platform.operatingSystem,
      appVersion: await _appVersion(),
      firstSeenMs: DateTime.now().millisecondsSinceEpoch,
    );
    _cached = record;
    return record;
  }

  /// 修改本机设备显示名（同步列表里的名字）。
  Future<DeviceRecord> rename(String name) async {
    final trimmed = name.trim();
    await PreferencesService.setDeviceName(trimmed);
    final base = await current();
    final record = base.copyWith(name: trimmed.isEmpty
        ? await _defaultName()
        : trimmed);
    _cached = record;
    return record;
  }

  /// 记录一次同步时间（本地）。
  Future<DeviceRecord> markSynced(int timestampMs) async {
    final base = await current();
    final record = base.copyWith(
      lastSyncMs: timestampMs,
      firstSeenMs: base.firstSeenMs == 0
          ? timestampMs
          : base.firstSeenMs,
    );
    _cached = record;
    return record;
  }

  /// 设备列表在 WebDAV 上的路径（不含客户端 remoteRoot）。
  static String registryRelativePath(String username) =>
      '${AccountService.accountsDir}/${AccountService.sanitizeUsername(username)}/devices.json';

  /// 读取云端设备列表；不存在时返回空列表。
  Future<DeviceRegistry> load(WebDavService client, String username) async {
    final path = _absolute(client, registryRelativePath(username));
    try {
      final bytes = await client.download(path);
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return const DeviceRegistry();
      return DeviceRegistry.fromJson(Map<String, dynamic>.from(decoded));
    } on WebDavException catch (e) {
      if (e.message.contains('404') || e.message.contains('不存在')) {
        return const DeviceRegistry();
      }
      rethrow;
    } catch (_) {
      // 数据损坏时按空列表处理，下一次同步会重新写入。
      return const DeviceRegistry();
    }
  }

  /// 把本机记录合并进云端列表并上传，返回合并后的列表。
  Future<DeviceRegistry> publish(
    WebDavService client,
    String username, {
    int? lastSyncMs,
  }) async {
    final local = lastSyncMs == null
        ? await current()
        : await markSynced(lastSyncMs);
    final remote = await load(client, username);
    final merged = remote.upsert(local);
    await _upload(client, username, merged);
    return merged;
  }

  Future<void> _upload(
    WebDavService client,
    String username,
    DeviceRegistry registry,
  ) async {
    final path = _absolute(client, registryRelativePath(username));
    await client.ensureDirectory(_dirname(path));
    final temp = File(
      '${Directory.systemTemp.path}/retroengine_devices_'
      '${DateTime.now().microsecondsSinceEpoch}.json',
    );
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(registry.toJson()),
      flush: true,
    );
    try {
      await client.upload(path, temp);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  static String _absolute(WebDavService client, String relative) {
    final root = client.remoteRoot;
    return root.isEmpty ? relative : '$root/$relative';
  }

  static String _dirname(String path) {
    final index = path.lastIndexOf('/');
    return index <= 0 ? '' : path.substring(0, index);
  }

  Future<String> _defaultName() async {
    final info = await EmulatorService.deviceInfo();
    final manufacturer = (info['manufacturer'] ?? '').toString().trim();
    final model = (info['model'] ?? '').toString().trim();
    if (model.isNotEmpty) {
      // 型号常常已经包含厂商名（如 "Pixel 8"），避免拼成 "Google Google Pixel 8"。
      if (manufacturer.isEmpty ||
          model.toLowerCase().contains(manufacturer.toLowerCase())) {
        return model;
      }
      return '$manufacturer $model';
    }
    if (Platform.isAndroid) return 'Android 设备';
    if (Platform.isIOS) return 'iOS 设备';
    return Platform.operatingSystem;
  }

  Future<String> _appVersion() async {
    try {
      return await VersionService.load();
    } catch (_) {
      return '';
    }
  }
}