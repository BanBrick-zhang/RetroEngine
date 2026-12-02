import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../models/profile_sync.dart';
import '../theme_controller.dart';
import 'account_service.dart';
import 'device_service.dart';
import 'favorites_service.dart';
import 'game_emulator_service.dart';
import 'playtime_service.dart';
import 'preferences_service.dart';
import 'version_service.dart';
import 'webdav_service.dart';

/// 账号设置同步：收藏、分类显隐、界面设置、模拟器配置与游玩统计。
///
/// 与云存档（WebDAV 同步目录里的存档文件）完全独立：这里同步的是
/// `accounts/<用户名>/profile.json`，不碰云存档的凭据与目录。
class ProfileSyncService {
  ProfileSyncService._();

  static final ProfileSyncService instance = ProfileSyncService._();

  static const String profileFileName = 'profile.json';

  /// 本地保留的冲突记录条数上限。
  static const int maxConflictRecords = 40;

  // ---------------------------------------------------------------------------
  // 同步范围
  // ---------------------------------------------------------------------------

  Future<Set<SyncScope>> loadScopes() async {
    final stored = await PreferencesService.profileSyncScopes;
    if (stored == null) return defaultSyncScopes;
    final scopes = <SyncScope>{};
    for (final id in stored) {
      final scope = syncScopeFromId(id);
      if (scope != null) scopes.add(scope);
    }
    return scopes;
  }

  Future<void> saveScopes(Set<SyncScope> scopes) async {
    await PreferencesService.setProfileSyncScopes(
      scopes.map((s) => s.id).toList(),
    );
  }

  /// 最近一次设置同步时间。
  Future<DateTime?> lastSyncAt() async {
    final ms = await PreferencesService.profileSyncMs;
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  // ---------------------------------------------------------------------------
  // 采集与比较
  // ---------------------------------------------------------------------------

  /// 采集本机当前的同步载荷。
  Future<ProfilePayload> collectLocal() async {
    final device = await DeviceService.instance.current();
    final favorites = await PreferencesService.favorites;
    final emulatorsRaw = await PreferencesService.emulatorConfigs;
    final overrides = await GameEmulatorService.instance.exportJson();
    final stats = await PlaytimeService.instance.exportStats();
    return ProfilePayload(
      deviceId: device.id,
      deviceName: device.name,
      updatedAt: DateTime.now(),
      favorites: favorites,
      categories: CategoryPrefs(
        showRecent: await PreferencesService.showRecentCategory,
        showFavorite: await PreferencesService.showFavoriteCategory,
      ),
      ui: UiPrefs(
        themeMode: await PreferencesService.themeMode,
        accentColor: await PreferencesService.accentColor,
        fontScale: await PreferencesService.fontScale,
        libraryViewMode: await PreferencesService.libraryViewMode,
        detailViewMode: await PreferencesService.detailViewMode,
        gamepadHint: await PreferencesService.gamepadHint,
        backgroundMotion: await PreferencesService.backgroundMotion,
        reduceMotion: await PreferencesService.reduceMotion,
        videoAutoPlayDelay: await PreferencesService.videoAutoPlayDelay,
      ),
      emulators: _decodeMap(emulatorsRaw),
      gameOverrides: overrides,
      playStats: stats,
    );
  }

  /// 拉取云端载荷；未登录或不存在时返回 null。
  Future<ProfilePayload?> fetchRemote() async {
    final username = (await PreferencesService.accountUsername) ?? '';
    if (username.trim().isEmpty) return null;
    final client = await AccountService.accountClient();
    try {
      final path = _remotePath(client, username);
      final bytes = await client.download(path);
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return null;
      return ProfilePayload.fromJson(Map<String, dynamic>.from(decoded));
    } on WebDavException catch (e) {
      if (e.message.contains('404') || e.message.contains('不存在')) return null;
      rethrow;
    } finally {
      client.close();
    }
  }

  /// 对比本机与云端，供「以本机为准 / 以云端为准」卡片展示。
  Future<ProfileCompare> compare() async {
    final local = await collectLocal();
    ProfilePayload? remote;
    try {
      remote = await fetchRemote();
    } catch (_) {
      // 网络问题时只展示本机信息，由同步按钮给出具体错误。
      remote = null;
    }
    return ProfileCompare(local: local, remote: remote);
  }

  // ---------------------------------------------------------------------------
  // 同步执行
  // ---------------------------------------------------------------------------

  /// 执行一次设置同步。
  ///
  /// - [SyncDirection.pushLocal]：把本机设置上传覆盖云端；
  /// - [SyncDirection.pullRemote]：用云端设置覆盖本机；
  /// - [SyncDirection.merge]：收藏取并集，其余范围「键级合并」，
  ///   同键冲突时保留云端值并写入冲突记录（可改用另外两种方式覆盖）。
  Future<ProfileSyncResult> sync(
    SyncDirection direction, {
    Set<SyncScope>? scopes,
  }) async {
    final username = (await PreferencesService.accountUsername) ?? '';
    if (username.trim().isEmpty) {
      throw const WebDavException('请先登录账号');
    }
    final selected = scopes ?? await loadScopes();
    if (selected.isEmpty) {
      throw const WebDavException('请至少选择一个同步范围');
    }
    if (!await AccountService.hasWebdavConfig()) {
      throw const WebDavException('请先在设置中填写 WebDAV 服务器地址');
    }

    final client = await AccountService.accountClient();
    try {
      final local = await collectLocal();
      final remote = await _downloadWith(client, username);
      final conflicts = <ProfileConflict>[];
      final ProfilePayload target;
      switch (direction) {
        case SyncDirection.pushLocal:
          target = _combine(
            local: local,
            remote: remote,
            scopes: selected,
            localWins: true,
          );
        case SyncDirection.pullRemote:
          if (remote == null) {
            throw const WebDavException('云端暂无可同步的设置');
          }
          target = _combine(
            local: local,
            remote: remote,
            scopes: selected,
            localWins: false,
          );
        case SyncDirection.merge:
          if (remote == null) {
            target = _combine(
              local: local,
              remote: null,
              scopes: selected,
              localWins: true,
            );
          } else {
            final merged = _merge(local, remote, selected, conflicts);
            target = merged;
          }
      }

      // 先落本地再上传：上传失败时本机状态与操作方向一致，不会出现
      // 「云端更新了但本机还是旧值」的错位。
      await apply(target, selected);

      if (direction != SyncDirection.pullRemote) {
        await _upload(client, username, target);
      }

      final now = DateTime.now();
      await PreferencesService.setProfileSyncMs(now.millisecondsSinceEpoch);
      await DeviceService.instance.markSynced(now.millisecondsSinceEpoch);
      try {
        await DeviceService.instance.publish(
          client,
          username,
          lastSyncMs: now.millisecondsSinceEpoch,
        );
      } catch (_) {
        // 设备列表属附加信息，失败不影响设置同步结果。
      }
      if (conflicts.isNotEmpty) {
        await _appendConflicts(conflicts);
      }
      return ProfileSyncResult(
        direction: direction,
        scopes: selected,
        conflicts: conflicts,
        remoteUpdatedAt: remote?.updatedAt,
        message: direction == SyncDirection.merge
            ? '已合并 ${selected.length} 项设置'
            : '${direction.label}：已同步 ${selected.length} 项设置',
      );
    } finally {
      client.close();
    }
  }

  /// 把载荷写入本机（只写选中的范围）。
  Future<void> apply(ProfilePayload payload, Set<SyncScope> scopes) async {
    if (scopes.contains(SyncScope.favorites)) {
      await PreferencesService.setFavorites(payload.favorites.toList());
      await FavoritesService.instance.reload();
    }
    if (scopes.contains(SyncScope.categories)) {
      await PreferencesService.setShowRecentCategory(
        payload.categories.showRecent,
      );
      await PreferencesService.setShowFavoriteCategory(
        payload.categories.showFavorite,
      );
    }
    if (scopes.contains(SyncScope.ui)) {
      final ui = payload.ui;
      final mode = AppThemeMode.values.firstWhere(
        (value) => value.name == ui.themeMode,
        orElse: () => AppThemeMode.system,
      );
      await ThemeController.instance.setMode(mode);
      await ThemeController.instance.setAccent(Color(ui.accentColor));
      await ThemeController.instance.setFontScale(ui.fontScale);
      await PreferencesService.setLibraryViewMode(ui.libraryViewMode);
      await PreferencesService.setDetailViewMode(ui.detailViewMode);
      await PreferencesService.setGamepadHint(ui.gamepadHint);
      await PreferencesService.setBackgroundMotion(ui.backgroundMotion);
      await PreferencesService.setReduceMotion(ui.reduceMotion);
      await PreferencesService.setVideoAutoPlayDelay(ui.videoAutoPlayDelay);
    }
    if (scopes.contains(SyncScope.emulators)) {
      await PreferencesService.setEmulatorConfigs(
        payload.emulators.isEmpty ? '' : jsonEncode(payload.emulators),
      );
    }
    if (scopes.contains(SyncScope.gameOverrides)) {
      await GameEmulatorService.instance.importJson(payload.gameOverrides);
    }
    if (scopes.contains(SyncScope.playStats)) {
      await PlaytimeService.instance.importStats(payload.playStats);
    }
  }

  // ---------------------------------------------------------------------------
  // 冲突记录
  // ---------------------------------------------------------------------------

  Future<List<ProfileConflict>> conflicts() async {
    final raw = await PreferencesService.profileConflicts;
    if (raw == null || raw.isEmpty) return <ProfileConflict>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <ProfileConflict>[];
      return <ProfileConflict>[
        for (final item in decoded)
          if (item is Map)
            ProfileConflict.fromJson(Map<String, dynamic>.from(item)),
      ];
    } catch (_) {
      return <ProfileConflict>[];
    }
  }

  Future<void> clearConflicts() =>
      PreferencesService.setProfileConflicts('');

  Future<void> _appendConflicts(List<ProfileConflict> incoming) async {
    final existing = await conflicts();
    final merged = <ProfileConflict>[...incoming];
    for (final old in existing) {
      final duplicated = incoming.any(
        (item) => item.scope == old.scope && item.key == old.key,
      );
      if (!duplicated) merged.add(old);
    }
    final trimmed = merged.take(maxConflictRecords).toList();
    await PreferencesService.setProfileConflicts(
      jsonEncode(trimmed.map((c) => c.toJson()).toList()),
    );
  }

  // ---------------------------------------------------------------------------
  // 内部工具
  // ---------------------------------------------------------------------------

  ProfilePayload _combine({
    required ProfilePayload local,
    required ProfilePayload? remote,
    required Set<SyncScope> scopes,
    required bool localWins,
  }) {
    ProfilePayload pick() {
      if (localWins) return local;
      return remote ?? local;
    }

    final source = pick();
    final fallback = localWins ? (remote ?? local) : local;
    return ProfilePayload(
      deviceId: local.deviceId,
      deviceName: local.deviceName,
      updatedAt: DateTime.now(),
      favorites: scopes.contains(SyncScope.favorites)
          ? source.favorites
          : fallback.favorites,
      categories: scopes.contains(SyncScope.categories)
          ? source.categories
          : fallback.categories,
      ui: scopes.contains(SyncScope.ui) ? source.ui : fallback.ui,
      emulators: scopes.contains(SyncScope.emulators)
          ? source.emulators
          : fallback.emulators,
      gameOverrides: scopes.contains(SyncScope.gameOverrides)
          ? source.gameOverrides
          : fallback.gameOverrides,
      playStats: scopes.contains(SyncScope.playStats)
          ? source.playStats
          : fallback.playStats,
    );
  }

  /// 智能合并：收藏取并集；分类/界面以云端为准；模拟器与游戏覆盖按 key 合并。
  ///
  /// 冲突项全部写入 [conflicts]，让用户能看到「哪一端被保留」，
  /// 而不是静默丢弃。
  ProfilePayload _merge(
    ProfilePayload local,
    ProfilePayload remote,
    Set<SyncScope> scopes,
    List<ProfileConflict> conflicts,
  ) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final favorites = <String>{
      ...local.favorites,
      ...remote.favorites,
    }.toList();
    if (scopes.contains(SyncScope.favorites) &&
        !_sameSet(local.favorites, remote.favorites)) {
      conflicts.add(
        ProfileConflict(
          scope: SyncScope.favorites.id,
          key: '收藏',
          localValue: '${local.favorites.length} 个',
          remoteValue: '${remote.favorites.length} 个',
          resolution: 'union',
          atMs: now,
        ),
      );
    }

    if (scopes.contains(SyncScope.categories) &&
        local.categories != remote.categories) {
      conflicts.add(
        ProfileConflict(
          scope: SyncScope.categories.id,
          key: '分类显隐',
          localValue: local.summaryFor(SyncScope.categories),
          remoteValue: remote.summaryFor(SyncScope.categories),
          resolution: 'kept_remote',
          atMs: now,
        ),
      );
    }

    if (scopes.contains(SyncScope.ui)) {
      for (final field in local.ui.differencesFrom(remote.ui)) {
        conflicts.add(
          ProfileConflict(
            scope: SyncScope.ui.id,
            key: field,
            localValue: _describeUi(local, field),
            remoteValue: _describeUi(remote, field),
            resolution: 'kept_remote',
            atMs: now,
          ),
        );
      }
    }

    final emulators = <String, dynamic>{...local.emulators};
    if (scopes.contains(SyncScope.emulators)) {
      remote.emulators.forEach((key, value) {
        final localValue = local.emulators[key];
        if (localValue != null && !_sameJson(localValue, value)) {
          conflicts.add(
            ProfileConflict(
              scope: SyncScope.emulators.id,
              key: key,
              localValue: _labelOf(localValue),
              remoteValue: _labelOf(value),
              resolution: 'kept_remote',
              atMs: now,
            ),
          );
        }
        emulators[key] = value;
      });
    }

    final overrides = <String, dynamic>{...local.gameOverrides};
    if (scopes.contains(SyncScope.gameOverrides)) {
      remote.gameOverrides.forEach((key, value) {
        final localValue = local.gameOverrides[key];
        if (localValue != null && !_sameJson(localValue, value)) {
          conflicts.add(
            ProfileConflict(
              scope: SyncScope.gameOverrides.id,
              key: key,
              localValue: _labelOf(localValue),
              remoteValue: _labelOf(value),
              resolution: 'kept_remote',
              atMs: now,
            ),
          );
        }
        overrides[key] = value;
      });
    }

    final stats = <String, dynamic>{...local.playStats};
    if (scopes.contains(SyncScope.playStats)) {
      remote.playStats.forEach((key, value) {
        final localValue = local.playStats[key];
        if (localValue is Map && value is Map) {
          final localSeconds =
              int.tryParse(localValue['play_seconds']?.toString() ?? '') ?? 0;
          final remoteSeconds =
              int.tryParse(value['play_seconds']?.toString() ?? '') ?? 0;
          if (remoteSeconds > localSeconds) {
            stats[key] = value;
          }
          if (localValue['completed'] != value['completed']) {
            conflicts.add(
              ProfileConflict(
                scope: SyncScope.playStats.id,
                key: key,
                localValue: localValue['completed'] == true ? '已通关' : '未通关',
                remoteValue: value['completed'] == true ? '已通关' : '未通关',
                resolution: 'kept_remote',
                atMs: now,
              ),
            );
          }
        } else {
          stats[key] = value;
        }
      });
    }

    return ProfilePayload(
      deviceId: local.deviceId,
      deviceName: local.deviceName,
      updatedAt: DateTime.now(),
      favorites: scopes.contains(SyncScope.favorites)
          ? favorites
          : local.favorites,
      categories: scopes.contains(SyncScope.categories)
          ? remote.categories
          : local.categories,
      ui: scopes.contains(SyncScope.ui) ? remote.ui : local.ui,
      emulators: emulators,
      gameOverrides: overrides,
      playStats: stats,
    );
  }

  String _describeUi(ProfilePayload payload, String field) {
    final ui = payload.ui;
    switch (field) {
      case '明暗模式':
        return ui.themeMode;
      case '主题色':
        return '#${ui.accentColor.toRadixString(16).padLeft(8, '0')}';
      case '字号':
        return '${(ui.fontScale * 100).round()}%';
      case '游戏库视图':
        return ui.libraryViewMode;
      case '详情视图':
        return ui.detailViewMode;
      case '手柄提示':
        return ui.gamepadHint;
      case '动态背景':
        return ui.backgroundMotion ? '开' : '关';
      case '减少动效':
        return ui.reduceMotion ? '开' : '关';
      case '视频延迟':
        return '${ui.videoAutoPlayDelay}s';
      default:
        return '';
    }
  }

  String _labelOf(dynamic value) {
    if (value is Map) {
      final label = value['label']?.toString();
      if (label != null && label.isNotEmpty) {
        final core = value['core']?.toString();
        return core == null || core.isEmpty ? label : '$label · $core';
      }
      return '自定义配置';
    }
    return value?.toString() ?? '';
  }

  static bool _sameSet(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final setA = a.toSet();
    return b.every(setA.contains);
  }

  static bool _sameJson(dynamic a, dynamic b) =>
      jsonEncode(a) == jsonEncode(b);

  static Map<String, dynamic> _decodeMap(String? raw) {
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // 损坏的数据按空配置处理。
    }
    return <String, dynamic>{};
  }

  Future<ProfilePayload?> _downloadWith(
    WebDavService client,
    String username,
  ) async {
    final path = _remotePath(client, username);
    try {
      final bytes = await client.download(path);
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return null;
      return ProfilePayload.fromJson(Map<String, dynamic>.from(decoded));
    } on WebDavException catch (e) {
      if (e.message.contains('404') || e.message.contains('不存在')) return null;
      rethrow;
    }
  }

  Future<void> _upload(
    WebDavService client,
    String username,
    ProfilePayload payload,
  ) async {
    final path = _remotePath(client, username);
    final folder = AccountService.folderFor(username);
    await client.ensureDirectory(
      client.remoteRoot.isEmpty ? folder : '${client.remoteRoot}/$folder',
    );
    final temp = File(
      '${Directory.systemTemp.path}/retroengine_profile_'
      '${DateTime.now().microsecondsSinceEpoch}.json',
    );
    final device = await DeviceService.instance.current();
    final appVersion = await VersionService.load();
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        ...payload.toJson(),
        'device_name': device.name,
        'app_version': appVersion,
      }),
      flush: true,
    );
    try {
      await client.upload(path, temp);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  static String _remotePath(WebDavService client, String username) {
    final relative = '${AccountService.folderFor(username)}/$profileFileName';
    final root = client.remoteRoot;
    return root.isEmpty ? relative : '$root/$relative';
  }
}