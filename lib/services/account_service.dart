import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'preferences_service.dart';
import 'playtime_service.dart';
import 'webdav_service.dart';

/// 云端账户快照：用户名、更新时间、全部游玩统计与通关记录。
class AccountSnapshot {
  final String username;
  final DateTime? updatedAt;

  /// gameKey -> PlayStats JSON。
  final Map<String, dynamic> stats;

  const AccountSnapshot({
    required this.username,
    required this.stats,
    this.updatedAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': 1,
        'username': username,
    'updated_at': (updatedAt ?? DateTime.now()).toIso8601String(),
        'stats': stats,
      };

  factory AccountSnapshot.fromJson(Map<String, dynamic> json) {
    final rawStats = json['stats'];
    return AccountSnapshot(
      username: (json['username'] ?? '').toString(),
      updatedAt: DateTime.tryParse((json['updated_at'] ?? '').toString()),
      stats: rawStats is Map
          ? Map<String, dynamic>.from(rawStats)
          : <String, dynamic>{},
    );
  }

  int get gameCount => stats.length;

  int get completedCount {
    var count = 0;
    for (final value in stats.values) {
      if (value is Map && value['completed'] == true) count++;
    }
    return count;
  }

  int get totalSeconds {
    var ms = 0;
    for (final value in stats.values) {
      if (value is! Map) continue;
      // 新数据以毫秒为准，旧数据只有 play_seconds。
      final rawMs = value['play_ms'];
      if (rawMs != null) {
        ms += int.tryParse(rawMs.toString()) ?? 0;
      } else {
        ms +=
            (int.tryParse(value['play_seconds']?.toString() ?? '') ?? 0) *
            1000;
      }
    }
    return ms ~/ 1000;
  }
}

/// 基于 WebDAV 的应用账号：登录校验、账户数据备份与恢复。
class AccountService {
  AccountService._();

  /// 账号数据目录（WebDAV 根目录下）。
  static const String accountsDir = 'accounts';

  /// 账号数据在 WebDAV 根目录下的相对路径（不含 remoteRoot）。
  static String relativePathFor(String username) =>
      '$accountsDir/${sanitizeUsername(username)}/account.json';

  /// 账号目录（WebDAV 根目录下的相对路径，不含 remoteRoot）。
  static String folderFor(String username) =>
      '$accountsDir/${sanitizeUsername(username)}';

  /// 拼上 remoteRoot 后的完整路径。
  static String _remotePath(WebDavService client, String username) {
    final relative = relativePathFor(username);
    final root = client.remoteRoot;
    return root.isEmpty ? relative : '$root/$relative';
  }

  /// 用户名用于目录名时只保留安全字符。
  static String sanitizeUsername(String value) {
    final safe = value
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '-')
        .replaceAll(RegExp(r'\s+'), '-');
    return safe.isEmpty ? 'player' : safe;
  }

  /// 是否已配置 WebDAV 服务器地址与账号。
  static Future<bool> hasWebdavConfig() async {
    final url = (await PreferencesService.webdavUrl).trim();
    final user = (await PreferencesService.webdavUsername).trim();
    final password = await PreferencesService.webdavPassword;
    return url.isNotEmpty && user.isNotEmpty && password.isNotEmpty;
  }

  /// 账号自己的密码。
  ///
  /// 兼容旧版本：早期登录会把密码写进云存档的 WebDAV 密码里，
  /// 这里仅在账号密码为空时回退读取，且不回写，避免再次耦合。
  static Future<String> _accountPassword() async {
    final password = await PreferencesService.accountPassword;
    if (password.isNotEmpty) return password;
    return PreferencesService.webdavPassword;
  }

  /// 账号专用的 WebDAV 客户端。
  ///
  /// 服务器地址与根目录沿用「云存档」页的配置（同一台服务器），
  /// 但用户名/密码使用账号自己的凭据，与云存档同步互不影响。
  static Future<WebDavService> accountClient() async {
    final username = (await PreferencesService.accountUsername) ?? '';
    return WebDavService(
      baseUrl: await PreferencesService.webdavUrl,
      username: username.trim(),
      password: await _accountPassword(),
      remoteRoot: await PreferencesService.webdavRoot,
    );
  }

  /// 登录：校验账号凭据并记录当前账号。
  ///
  /// 只保存账号自己的用户名/密码，不改写云存档使用的 WebDAV 凭据，
  /// 否则登录或退出账号会让云存档同步静默失效（甚至换到另一个账号）。
  static Future<void> signIn(String username, String password) async {
    final name = username.trim();
    if (name.isEmpty) throw const WebDavException('请输入用户名');
    if (password.isEmpty) throw const WebDavException('请输入密码');
    if ((await PreferencesService.webdavUrl).trim().isEmpty) {
      throw const WebDavException('请先在设置中填写 WebDAV 服务器地址');
    }
    final client = WebDavService(
      baseUrl: await PreferencesService.webdavUrl,
      username: name,
      password: password,
      remoteRoot: await PreferencesService.webdavRoot,
    );
    try {
      final ok = await client.testConnection();
      if (!ok) throw const WebDavException('账号或密码错误，请重试');
    } finally {
      client.close();
    }
    await PreferencesService.setAccountUsername(name);
    await PreferencesService.setAccountPassword(password);
  }

  /// 退出当前账号：只清理账号会话，云存档的 WebDAV 凭据保持不动。
  static Future<void> signOut() async {
    await PreferencesService.setAccountUsername(null);
    await PreferencesService.setAccountLastBackupMs(null);
    await PreferencesService.setAccountPassword('');
  }

  /// 把本机游玩统计备份到 `accounts/<用户名>/account.json`。
  static Future<AccountSnapshot> backup() async {
    final username = await PreferencesService.accountUsername;
    if (username == null || username.isEmpty) {
      throw const WebDavException('尚未登录账号');
    }
    final client = await accountClient();
    try {
      final stats = await PlaytimeService.instance.exportStats();
      final snapshot = AccountSnapshot(
        username: username,
        updatedAt: DateTime.now(),
        stats: stats,
      );
      final path = _remotePath(client, username);
      await client.ensureDirectory(p.posix.dirname(path));
      final temp = File(
        p.join(
          Directory.systemTemp.path,
          'retroengine_account_${DateTime.now().microsecondsSinceEpoch}.json',
        ),
      );
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(snapshot.toJson()),
        flush: true,
      );
      try {
        await client.upload(path, temp);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
      await PreferencesService.setAccountLastBackupMs(
        snapshot.updatedAt!.millisecondsSinceEpoch,
      );
      return snapshot;
    } finally {
      client.close();
    }
  }

  /// 拉取云端账户快照；不存在时返回 null。
  static Future<AccountSnapshot?> fetch() async {
    final username = await PreferencesService.accountUsername;
    if (username == null || username.isEmpty) {
      throw const WebDavException('尚未登录账号');
    }
    final client = await accountClient();
    try {
      final bytes = (await client.download(_remotePath(client, username))).bytes;
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        throw const WebDavException('云端账户数据格式不正确');
      }
      return AccountSnapshot.fromJson(Map<String, dynamic>.from(decoded));
    } on WebDavException catch (e) {
      if (e.message.contains('404') || e.message.contains('不存在')) {
        return null;
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// 从云端恢复账户数据：与本地统计合并（保留更长时长与已有通关记录）。
  /// 返回合并后发生变化的条目数。
  static Future<int> restore() async {
    final snapshot = await fetch();
    if (snapshot == null) {
      throw const WebDavException('云端暂无该账号的备份数据');
    }
    return PlaytimeService.instance.importStats(snapshot.stats);
  }

  /// 手动删除该账号在云端的全部数据（`accounts/<用户名>/` 目录及其中文件）。
  ///
  /// 只影响云端，本地游玩记录与账号会话保持不变。
  static Future<void> deleteCloudData() async {
    final username = await PreferencesService.accountUsername;
    if (username == null || username.isEmpty) {
      throw const WebDavException('尚未登录账号');
    }
    final client = await accountClient();
    final root = client.remoteRoot;
    final relative = folderFor(username);
    final path = root.isEmpty ? relative : '$root/$relative';
    try {
      await _deleteTree(client, path);
      await client.delete(path);
      await PreferencesService.setAccountLastBackupMs(null);
    } finally {
      client.close();
    }
  }

  /// 递归删除目录内容；目录不存在时直接返回，交给上层 DELETE 忽略 404。
  static Future<void> _deleteTree(WebDavService client, String path) async {
    List<WebDavEntry> entries;
    try {
      entries = await client.list(path);
    } catch (_) {
      return;
    }
    for (final entry in entries) {
      final child = <String>[
        ...path.split('/'),
        ...entry.relativePath.split('/'),
      ].where((s) => s.isNotEmpty).join('/');
      if (entry.isDirectory) await _deleteTree(client, child);
      await client.delete(child);
    }
  }
}
