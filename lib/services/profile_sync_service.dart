import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';

import '../models/play_stats.dart';
import '../models/profile_sync.dart';
import '../theme_controller.dart';
import 'account_service.dart';
import 'device_service.dart';
import 'favorites_service.dart';
import 'game_emulator_service.dart';
import 'playtime_service.dart';
import 'preferences_service.dart';
import 'profile_change_bus.dart';
import 'version_service.dart';
import 'webdav_service.dart';

/// 云端设置文件及其 ETag（条件写用）。
class RemoteProfile {
  final ProfilePayload payload;

  /// 服务端原始 ETag，保留 `W/` 前缀与引号。
  ///
  /// 必须是原始形态：弱 ETag 不能参与 `If-Match` 的强比较，去掉 `W/` 再回带
  /// 会让服务端每次都判成「已被其他设备修改」（412）。
  final String? etag;

  /// 云端文件存在，但内容不是设置文件（损坏 / 被别的客户端写串）。
  ///
  /// 这类文件不能当成「不存在」：否则会带 `If-None-Match: *` 去创建，
  /// 而文件其实在，服务端每次都判 412，同步永远失败。
  final bool corrupt;

  const RemoteProfile({required this.payload, this.etag, this.corrupt = false});
}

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

  /// 条件写失败后重取、重合并的最大次数。
  static const int maxWriteAttempts = 3;

  /// 本机改动后延迟多久自动同步（防抖窗口）。
  static const Duration autoSyncDelay = Duration(seconds: 4);

  /// 每次同步完成（成功或失败）递增，界面可监听刷新。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 最近一次同步报告。
  final ValueNotifier<ProfileSyncReport?> lastReport =
      ValueNotifier<ProfileSyncReport?>(null);

  Timer? _autoTimer;
  bool _autoAttached = false;
  bool _syncing = false;

  /// 自动同步累积但尚未成功上传的范围。
  final Set<SyncScope> _dirtyScopes = <SyncScope>{};

  /// 已确认不支持 ETag 条件写的服务端（`地址|根目录|账号`）。
  ///
  /// 这类服务端（常见于返回弱 ETag 的网盘）在带 `If-Match` 时会稳定返回
  /// 412，导致同步永远失败；确认一次后直接改成无条件写入。
  final Set<String> _noConditionalWrite = <String>{};

  bool get isSyncing => _syncing;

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

  /// 读取上次同步报告的详细信息；无记录时返回 null。
  Future<ProfileSyncReport?> loadLastReport() async {
    final cached = lastReport.value;
    if (cached != null) return cached;
    final raw = await PreferencesService.profileLastReport;
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final report = ProfileSyncReport.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      lastReport.value = report;
      return report;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 自动同步（事件驱动 + 防抖）
  // ---------------------------------------------------------------------------

  /// 挂上本机变更监听（应用启动时调用一次，可重复调用）。
  void startAutoSync() {
    if (_autoAttached) return;
    _autoAttached = true;
    ProfileChangeBus.instance.addListener(_onLocalChanged);
  }

  void stopAutoSync() {
    if (!_autoAttached) return;
    _autoAttached = false;
    ProfileChangeBus.instance.removeListener(_onLocalChanged);
    _autoTimer?.cancel();
    _autoTimer = null;
  }

  void _onLocalChanged() {
    // 每次本机内容变化都记下时间：同步时用它和云端 updatedAt 比较，
    // 决定冲突范围到底该保留本机还是云端，而不是无脑让云端覆盖。
    unawaited(
      PreferencesService.setProfileLocalChangeMs(
        DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final pending = ProfileChangeBus.instance.pending;
    if (pending.isEmpty) return;
    _dirtyScopes.addAll(pending);
    _scheduleAutoSync();
  }

  void _scheduleAutoSync() {
    _autoTimer?.cancel();
    _autoTimer = Timer(autoSyncDelay, () {
      unawaited(runAutoSync());
    });
  }

  /// 执行一次自动同步；方向固定为合并，避免覆盖其它设备刚写入的内容。
  Future<void> runAutoSync({String reason = 'auto'}) async {
    if (_syncing) {
      // 有同步在跑：稍后重试，别丢弃这批改动。
      _scheduleAutoSync();
      return;
    }
    if (!await PreferencesService.profileAutoSync) {
      // 关闭自动同步后不再保留「待补同步」标记，交给手动同步。
      await PreferencesService.setProfilePendingAuto(false);
      return;
    }
    final pending = <SyncScope>{
      ...ProfileChangeBus.instance.takePending(),
      ..._dirtyScopes,
    };
    if (pending.isEmpty) return;
    final username = (await PreferencesService.accountUsername)?.trim() ?? '';
    if (username.isEmpty || !await AccountService.hasWebdavConfig()) {
      // 未登录 / 未配置：保留改动，登录后由 [syncAfterSignIn] 处理。
      ProfileChangeBus.instance.restore(pending);
      _dirtyScopes.clear();
      return;
    }
    final selected = await loadScopes();
    final effective = pending.intersection(selected);
    if (effective.isEmpty) {
      // 这些范围被用户在同步设置里排除，不属于需要上传的改动，直接丢弃，
      // 否则待同步队列永远清不掉。
      _dirtyScopes.clear();
      return;
    }
    _dirtyScopes
      ..clear()
      ..addAll(effective);
    if (!await _networkAllowed()) {
      // 仅 Wi-Fi 但当前不在 Wi-Fi：保留改动，等下次触发。
      ProfileChangeBus.instance.restore(effective);
      _dirtyScopes.clear();
      await PreferencesService.setProfilePendingAuto(true);
      return;
    }
    try {
      await sync(SyncDirection.merge, scopes: effective, reason: reason);
      _dirtyScopes.clear();
    } catch (_) {
      // 失败保留改动，下次启动 / 回到前台继续。
      ProfileChangeBus.instance.restore(effective);
      _dirtyScopes.clear();
      await PreferencesService.setProfilePendingAuto(true);
    }
  }

  /// 立刻把待同步改动推上去（退到后台 / 退出前 / 回到前台）。
  Future<void> flush({String reason = 'resume'}) async {
    var pending = <SyncScope>{
      ...ProfileChangeBus.instance.pending,
      ..._dirtyScopes,
    };
    final hadPending = await PreferencesService.profilePendingAuto;
    if (pending.isEmpty) {
      if (!hadPending) return;
      // 上次退出时还有未确认的改动，但具体范围已随进程丢失：整包合并一次。
      pending = await loadScopes();
    }
    _dirtyScopes
      ..clear()
      ..addAll(pending);
    await runAutoSync(reason: reason);
    if (_dirtyScopes.isEmpty && !ProfileChangeBus.instance.hasPending) {
      await PreferencesService.setProfilePendingAuto(false);
    }
  }

  /// 主动比对本机与云端：只有发现差异时才同步，并按时间戳决定优先侧。
  ///
  /// 启动、回到前台、进入账号页这类「本机没有新改动」的时机以前不会拉取
  /// 云端，别的设备改过的设置就永远同步不过来。这里先拉一次远端做内容比对，
  /// 一致则直接返回（不产生多余的上传），不一致才走合并，并由
  /// [PreferencesService.profileLocalChangeMs] 与云端 `updatedAt` 的时间戳
  /// 决定冲突范围保留哪一端。
  Future<ProfileSyncResult?> autoSyncIfNeeded({
    String reason = 'auto_check',
  }) async {
    if (_syncing) return null;
    if (!await PreferencesService.profileAutoSync) return null;
    final username = (await PreferencesService.accountUsername)?.trim() ?? '';
    if (username.isEmpty || !await AccountService.hasWebdavConfig()) {
      return null;
    }
    if (!await _networkAllowed()) return null;
    final selected = await loadScopes();
    if (selected.isEmpty) return null;

    final ProfilePayload? remote;
    try {
      remote = await fetchRemote();
    } catch (_) {
      // 网络 / 权限异常：静默跳过，下次触发再试。
      return null;
    }

    if (remote == null) {
      // 云端还没有设置文件：只有本机确有内容时才上传，避免制造空文件。
      if (!await isDirty(scopes: selected)) return null;
      try {
        return await sync(
          SyncDirection.merge,
          scopes: selected,
          reason: reason,
        );
      } catch (_) {
        return null;
      }
    }

    final local = await collectLocal();
    final differing = <SyncScope>{
      for (final scope in selected)
        if (hashFor(local, <SyncScope>{scope}) !=
            hashFor(remote, <SyncScope>{scope}))
          scope,
    };
    if (differing.isEmpty) {
      // 内容一致（例如刚重装、同步记录丢失）：补记哈希，避免反复检查。
      await _markSynced(username, remote, selected);
      return null;
    }
    try {
      return await sync(
        SyncDirection.merge,
        scopes: selected,
        reason: reason,
        preferLocal: await _localIsNewerThan(remote),
      );
    } catch (_) {
      return null;
    }
  }

  /// 判断本机内容是否比云端更新。
  ///
  /// 以「上次同步时间」为分界：只有一端在其后改动过，就以那一端为准；
  /// 两端都改过时比较具体时间戳。
  Future<bool> _localIsNewerThan(ProfilePayload? remote) async {
    final lastSyncMs = await PreferencesService.profileSyncMs ?? 0;
    final localMs = await PreferencesService.profileLocalChangeMs ?? 0;
    final remoteMs = remote?.updatedAt.millisecondsSinceEpoch ?? 0;
    final localDirty = localMs > lastSyncMs;
    final remoteDirty = remoteMs > lastSyncMs;
    if (localDirty != remoteDirty) return localDirty;
    if (localMs != remoteMs) return localMs > remoteMs;
    // 无法判断新旧时沿用原有行为：云端优先。
    return false;
  }

  /// 登录成功后首次同步：拉取云端并合并，保留本机未上传的改动。
  Future<ProfileSyncResult?> syncAfterSignIn() async {
    final username = (await PreferencesService.accountUsername)?.trim() ?? '';
    if (username.isEmpty) return null;
    if (!await AccountService.hasWebdavConfig()) return null;
    try {
      final result = await sync(SyncDirection.merge, reason: 'sign_in');
      _dirtyScopes.clear();
      return result;
    } catch (_) {
      _dirtyScopes.clear();
      await PreferencesService.setProfilePendingAuto(true);
      return null;
    }
  }

  /// 仅 Wi-Fi 时判断当前是否允许自动同步。
  ///
  /// 未引入连通性插件：Android 用网卡名判断（wlan/ap/eth 视为 Wi-Fi，
  /// rmnet/ccmni 等蜂窝网卡不满足），其它平台无法可靠区分，按允许处理。
  Future<bool> _networkAllowed() async {
    if (!await PreferencesService.profileWifiOnly) return true;
    if (!Platform.isAndroid) return true;
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      return interfaces.any((item) {
        final name = item.name.toLowerCase();
        return name.startsWith('wlan') ||
            name.startsWith('ap') ||
            name.startsWith('eth');
      });
    } catch (_) {
      return true;
    }
  }

  // ---------------------------------------------------------------------------
  // 脏数据判断
  // ---------------------------------------------------------------------------

  /// 只对选中范围计算内容哈希（排除时间戳、设备名等易变字段）。
  String hashFor(ProfilePayload payload, Set<SyncScope> scopes) {
    final data = <String, dynamic>{
      if (scopes.contains(SyncScope.favorites))
        'favorites': (<String>[...payload.favorites]..sort()),
      if (scopes.contains(SyncScope.categories))
        'categories': payload.categories.toJson(),
      if (scopes.contains(SyncScope.ui)) 'ui': payload.ui.toJson(),
      if (scopes.contains(SyncScope.emulators))
        'emulators': _sortedMap(payload.emulators),
      if (scopes.contains(SyncScope.gameOverrides))
        'game_overrides': _sortedMap(payload.gameOverrides),
      if (scopes.contains(SyncScope.playStats))
        'play_stats': _sortedMap(payload.playStats),
    };
    return crypto.sha1.convert(utf8.encode(jsonEncode(data))).toString();
  }

  /// 本机是否存在尚未上传的改动。
  Future<bool> isDirty({Set<SyncScope>? scopes}) async {
    final username = (await PreferencesService.accountUsername)?.trim() ?? '';
    if (username.isEmpty) return false;
    if (ProfileChangeBus.instance.hasPending || _dirtyScopes.isNotEmpty) {
      return true;
    }
    final selected = scopes ?? await loadScopes();
    final stored = (await PreferencesService.profileSyncedHashes)[username];
    if (stored == null || stored.isEmpty) return true;
    final local = await collectLocal();
    return hashFor(local, selected) != stored;
  }

  Future<void> _markSynced(
    String username,
    ProfilePayload payload,
    Set<SyncScope> scopes,
  ) async {
    final hashes = await PreferencesService.profileSyncedHashes;
    hashes[username] = hashFor(payload, scopes);
    await PreferencesService.setProfileSyncedHashes(hashes);
    // 墓碑只需活到「对端追上这次删除」为止，太久没用的直接丢掉。
    await PreferencesService.pruneProfileDeletedEntries(
      const Duration(days: 30),
    );
    ProfileChangeBus.instance.consume(scopes);
    _dirtyScopes.removeAll(scopes);
    await PreferencesService.setProfilePendingAuto(false);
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
      final bytes = (await client.download(path)).bytes;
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
  /// - [SyncDirection.merge]：收藏取并集，统计按设备求和，其余范围按键合并；
  ///   冲突按键、按时间戳取舍（[preferLocal] 为 null 时自动判断哪端更新）。
  ///
  /// 写入使用 ETag 条件请求：云端在读取之后被别的设备改过会返回 412，
  /// 此时重新拉取、重新合并，最多重试 [maxWriteAttempts] 次，避免后写覆盖先写。
  Future<ProfileSyncResult> sync(
    SyncDirection direction, {
    Set<SyncScope>? scopes,
    String reason = 'manual',
    bool? preferLocal,
  }) async {
    final username = (await PreferencesService.accountUsername) ?? '';
    if (username.trim().isEmpty) {
      throw const WebDavException('请先登录账号');
    }
    final selected = scopes == null || scopes.isEmpty
        ? await loadScopes()
        : scopes;
    if (selected.isEmpty) {
      throw const WebDavException('请至少选择一个同步范围');
    }
    if (!await AccountService.hasWebdavConfig()) {
      throw const WebDavException('请先在设置中填写 WebDAV 服务器地址');
    }
    if (_syncing) {
      throw const WebDavException('已有一个同步任务正在进行');
    }
    _syncing = true;
    final client = await AccountService.accountClient();
    try {
      WebDavException? lastPrecondition;
      // 上次读到的云端版本（选中范围的内容哈希）与服务端标识。
      String? previousHash;
      // 服务端 ETag 无法用于条件写时（只返回弱 ETag、或每次读取都换新 ETag），
      // 带着 If-Match 重试多少次都会 412；确认后本次与后续同步都改成无条件写。
      final conditionalKey =
          '${client.baseUrl}|${client.remoteRoot}|${username.toLowerCase()}';
      var skipConditional = _noConditionalWrite.contains(conditionalKey);
      for (var attempt = 1; attempt <= maxWriteAttempts; attempt++) {
        final remote = await _fetchWith(client, username);
        if (remote != null) {
          final remoteHash = hashFor(remote.payload, selected);
          // 412 之后重新读到的内容与上次完全一致，说明并没有别的设备在写，
          // 拒绝写只可能来自服务端的条件校验，此时降级为无条件写入。
          if (lastPrecondition != null && remoteHash == previousHash) {
            skipConditional = true;
            _noConditionalWrite.add(conditionalKey);
          }
          previousHash = remoteHash;
        }
        // 云端文件存在但不是设置文件：合并时按「云端没有可用内容」处理，
        // 但仍按「文件存在」上传（带 ETag 覆盖），避免用 If-None-Match 创建触发 412。
        final broken = remote?.corrupt ?? false;
        final base = broken ? null : remote?.payload;
        if (base == null && direction == SyncDirection.pullRemote) {
          throw WebDavException(
            broken ? '云端设置文件无法读取，请先「以本机为准」同步一次' : '云端暂无可同步的设置',
          );
        }
        final local = await collectLocal();
        final conflicts = <ProfileConflict>[];
        final changes = <ProfileDiffItem>[];

        final ProfilePayload target;
        switch (direction) {
          case SyncDirection.pushLocal:
            target = _combine(
              local: local,
              remote: base,
              scopes: selected,
              localWins: true,
            );
          case SyncDirection.pullRemote:
            target = _combine(
              local: local,
              remote: base!,
              scopes: selected,
              localWins: false,
            );
          case SyncDirection.merge:
            if (base == null) {
              target = _combine(
                local: local,
                remote: null,
                scopes: selected,
                localWins: true,
              );
            } else {
              changes.addAll(
                ProfileCompare(local: local, remote: base).diffItems(selected),
              );
              target = await _merge(
                local,
                base,
                selected,
                conflicts,
                localWins: preferLocal ?? await _localIsNewerThan(base),
              );
            }
        }

        Future<ProfileSyncResult> complete(
          String message, {
          ProfilePayload? remotePayload,
        }) async {
          await _markSynced(username, target, selected);
          final result = ProfileSyncResult(
            direction: direction,
            scopes: selected,
            conflicts: conflicts,
            remoteUpdatedAt: remotePayload?.updatedAt,
            message: message,
          );
          await _finishSuccess(
            result: result,
            reason: reason,
            direction: direction,
            username: username,
            changes: changes,
            client: client,
          );
          return result;
        }

        // 先落本地再上传：上传失败时本机状态与操作方向一致，不会出现
        // 「云端更新了但本机还是旧值」的错位。
        await apply(target, selected);

        if (direction == SyncDirection.pullRemote) {
          return await complete('已用云端设置覆盖 ${selected.length} 项');
        }
        // 语义上与云端完全一致时不必再写一次，否则每次自动同步都会
        // 制造一个新版本，其它设备便永远认为「云端变了」。
        final upToDate =
            base != null &&
            hashFor(target, selected) == hashFor(base, selected);
        if (upToDate) {
          return await complete('本机与云端已一致', remotePayload: base);
        }

        try {
          await _upload(
            client,
            username,
            target,
            ifMatch: skipConditional ? null : remote?.etag,
            ifNoneMatch: remote == null,
          );
          return await complete(
            direction == SyncDirection.merge
                ? '已合并 ${selected.length} 项设置'
                : '${direction.label}：已同步 ${selected.length} 项设置',
            remotePayload: base,
          );
        } on WebDavException catch (e) {
          if (!e.precondition) rethrow;
          // 412/409：别的设备在我们读取后写入过，重取远端再合并。
          lastPrecondition = e;
          continue;
        }
      }
      throw lastPrecondition ?? const WebDavException('云端内容持续被其它设备修改，请稍后重试');
    } catch (e) {
      await _writeReport(
        ProfileSyncReport(
          atMs: DateTime.now().millisecondsSinceEpoch,
          direction: direction.label,
          reason: reason,
          username: username,
          scopeCount: selected.length,
          message: e is WebDavException ? e.message : '同步失败：$e',
          success: false,
        ),
      );
      rethrow;
    } finally {
      client.close();
      _syncing = false;
    }
  }

  Future<void> _finishSuccess({
    required ProfileSyncResult result,
    required String reason,
    required SyncDirection direction,
    required String username,
    required List<ProfileDiffItem> changes,
    required WebDavService client,
  }) async {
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
    if (result.conflicts.isNotEmpty) {
      await _appendConflicts(result.conflicts);
    }
    await _writeReport(
      ProfileSyncReport(
        atMs: now.millisecondsSinceEpoch,
        direction: direction.label,
        reason: reason,
        username: username,
        scopeCount: result.scopes.length,
        changes: changes.take(60).toList(),
        conflicts: result.conflicts,
        message: result.message,
      ),
    );
  }

  Future<void> _writeReport(ProfileSyncReport report) async {
    lastReport.value = report;
    await PreferencesService.setProfileLastReport(jsonEncode(report.toJson()));
    revision.value++;
  }

  /// 把载荷写入本机（只写选中的范围）。
  ///
  /// 写入期间挂起变更广播：否则「应用远端值」会被当成新的本机改动，
  /// 触发自动同步 → 又写回 → 再次变脏的循环。
  Future<void> apply(ProfilePayload payload, Set<SyncScope> scopes) {
    return ProfileChangeBus.instance.suspend(() => _apply(payload, scopes));
  }

  Future<void> _apply(ProfilePayload payload, Set<SyncScope> scopes) async {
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

  Future<void> clearConflicts() => PreferencesService.setProfileConflicts('');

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

  /// 智能合并：收藏取并集；统计按设备求和；分类/界面/模拟器/游戏覆盖
  /// 按 key 比对，冲突时保留 [localWins] 指定的一端（由时间戳判定）。
  ///
  /// 冲突项全部写入 [conflicts]，让用户能看到「哪一端被保留」，
  /// 而不是静默丢弃。
  /// 仅供测试：直接跑一遍合并（含删除墓碑处理）。
  @visibleForTesting
  Future<ProfilePayload> mergeForTest(
    ProfilePayload local,
    ProfilePayload remote,
    Set<SyncScope> scopes, {
    required bool localWins,
  }) =>
      _merge(local, remote, scopes, <ProfileConflict>[], localWins: localWins);

  /// 按删除墓碑剔掉「对端残留」的条目。
  ///
  /// 墓碑时间晚于对端整份档案的写入时间 -> 对端那条是删除前的旧值，丢弃；
  /// 早于它 -> 说明对方在删除之后又主动设过，保留并销掉墓碑。
  Future<void> _honorDeletions(
    Map<String, dynamic> map,
    String scope,
    DateTime remoteUpdatedAt,
  ) async {
    final tombstones = await PreferencesService.profileDeletedEntries;
    if (tombstones.isEmpty) return;
    final prefix = '$scope|';
    final remoteMs = remoteUpdatedAt.millisecondsSinceEpoch;
    final consumed = <String>[];
    map.removeWhere((key, _) {
      final deletedAt = tombstones['$prefix$key'];
      if (deletedAt == null) return false;
      if (remoteMs > deletedAt) {
        consumed.add(key);
        return false;
      }
      return true;
    });
    for (final key in consumed) {
      await PreferencesService.clearProfileEntryDeleted(scope, key);
    }
  }

  /// 本端落败时，被云端值覆盖的删除墓碑不再有意义。
  Future<void> _dropDeletions(String scope, Iterable<String> keys) async {
    final tombstones = await PreferencesService.profileDeletedEntries;
    final prefix = '$scope|';
    final hit = keys.where((key) => tombstones.containsKey('$prefix$key'));
    for (final key in hit) {
      await PreferencesService.clearProfileEntryDeleted(scope, key);
    }
  }

  Future<ProfilePayload> _merge(
    ProfilePayload local,
    ProfilePayload remote,
    Set<SyncScope> scopes,
    List<ProfileConflict> conflicts, {
    required bool localWins,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final keptResolution = localWins ? 'kept_local' : 'kept_remote';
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
          resolution: keptResolution,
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
            resolution: keptResolution,
            atMs: now,
          ),
        );
      }
    }

    // 冲突的按键条目：以先到的一端为底，再用「胜出端」覆盖，
    // 这样两端独有的 key 都不会丢，同 key 冲突则按时间戳取舍。
    final emulators = <String, dynamic>{
      ...(localWins ? remote.emulators : local.emulators),
    };
    if (scopes.contains(SyncScope.emulators)) {
      final source = localWins ? local.emulators : remote.emulators;
      source.forEach((key, value) {
        final other = localWins ? remote.emulators[key] : local.emulators[key];
        if (other != null && !_sameJson(other, value)) {
          conflicts.add(
            ProfileConflict(
              scope: SyncScope.emulators.id,
              key: key,
              localValue: _labelOf(local.emulators[key]),
              remoteValue: _labelOf(remote.emulators[key]),
              resolution: keptResolution,
              atMs: now,
            ),
          );
        }
        emulators[key] = value;
      });
    }

    final overrides = <String, dynamic>{
      ...(localWins ? remote.gameOverrides : local.gameOverrides),
    };
    if (scopes.contains(SyncScope.gameOverrides)) {
      final source = localWins ? local.gameOverrides : remote.gameOverrides;
      source.forEach((key, value) {
        final other = localWins
            ? remote.gameOverrides[key]
            : local.gameOverrides[key];
        if (other != null && !_sameJson(other, value)) {
          conflicts.add(
            ProfileConflict(
              scope: SyncScope.gameOverrides.id,
              key: key,
              localValue: _labelOf(local.gameOverrides[key]),
              remoteValue: _labelOf(remote.gameOverrides[key]),
              resolution: keptResolution,
              atMs: now,
            ),
          );
        }
        overrides[key] = value;
      });
    }

    // 并集合并会把「本端已删除、对端还留着」的条目重新带回来（清除平台默认
    // 模拟器后又变回来）。删除时留下的墓碑在这里生效：本端胜出且对端那条写于
    // 删除之前，就判定为历史残留并剔掉；本端落败说明用户/时间戳选了云端值，
    // 删除意愿已被覆盖，墓碑作废。
    if (localWins) {
      await _honorDeletions(emulators, 'emulators', remote.updatedAt);
      await _honorDeletions(overrides, 'gameOverrides', remote.updatedAt);
    } else {
      await _dropDeletions('emulators', emulators.keys);
      await _dropDeletions('gameOverrides', overrides.keys);
    }

    final stats = <String, dynamic>{...local.playStats};
    if (scopes.contains(SyncScope.playStats)) {
      final keys = <String>{...local.playStats.keys, ...remote.playStats.keys};
      for (final key in keys) {
        final localValue = local.playStats[key];
        final remoteValue = remote.playStats[key];
        if (localValue is! Map || remoteValue is! Map) {
          stats[key] = remoteValue ?? localValue;
          continue;
        }
        final left = PlayStats.fromJson(Map<String, dynamic>.from(localValue));
        final right = PlayStats.fromJson(
          Map<String, dynamic>.from(remoteValue),
        );
        // 逐设备取较大值再求和：A 机 10h + B 机 5h = 15h，
        // 而不是直接对总量取 max 把另一台设备的时长丢掉。
        final merged = left.mergeWith(right);
        stats[key] = merged.toJson();
        if (left.completed != right.completed) {
          conflicts.add(
            ProfileConflict(
              scope: SyncScope.playStats.id,
              key: merged.gameName ?? key,
              localValue: left.completed ? '已通关' : '未通关',
              remoteValue: right.completed ? '已通关' : '未通关',
              // 任一端通关即视为通关，属于两端合并而非取舍。
              resolution: 'union',
              atMs: now,
            ),
          );
        }
      }
    }

    return ProfilePayload(
      deviceId: local.deviceId,
      deviceName: local.deviceName,
      updatedAt: DateTime.now(),
      favorites: scopes.contains(SyncScope.favorites)
          ? favorites
          : local.favorites,
      categories: scopes.contains(SyncScope.categories)
          ? (localWins ? local.categories : remote.categories)
          : local.categories,
      ui: scopes.contains(SyncScope.ui)
          ? (localWins ? local.ui : remote.ui)
          : local.ui,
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

  static bool _sameJson(dynamic a, dynamic b) => jsonEncode(a) == jsonEncode(b);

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

  Future<RemoteProfile?> _fetchWith(
    WebDavService client,
    String username,
  ) async {
    final path = _remotePath(client, username);
    try {
      final content = await client.download(path);
      // 回带原始形态：弱 ETag（W/"…"）在 If-Match 的强比较下永远不相等。
      final etag = content.rawEtag ?? content.etag;
      Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(content.bytes));
      } catch (_) {
        decoded = null;
      }
      if (decoded is! Map) {
        // 文件在，但不是设置文件（被别的客户端写坏 / 写串了）。
        // 绝不能当成 404：那会用 If-None-Match: * 去「创建」，而文件其实存在，
        // 服务端每次都回 412，同步就永远失败。这里标记为损坏，按空内容合并并用
        // 该文件的 ETag 覆盖写。
        return RemoteProfile(
          payload: ProfilePayload(
            deviceId: '',
            deviceName: '',
            updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
          ),
          etag: etag,
          corrupt: true,
        );
      }
      return RemoteProfile(
        payload: ProfilePayload.fromJson(Map<String, dynamic>.from(decoded)),
        etag: etag,
      );
    } on WebDavException catch (e) {
      if (e.message.contains('404') || e.message.contains('不存在')) return null;
      rethrow;
    }
  }

  /// 上传设置文件；[ifMatch] 用于条件写，云端已变则抛 precondition 异常。
  Future<void> _upload(
    WebDavService client,
    String username,
    ProfilePayload payload, {
    String? ifMatch,
    bool ifNoneMatch = false,
  }) async {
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
      await client.upload(
        path,
        temp,
        ifMatch: ifMatch,
        ifNoneMatch: ifNoneMatch,
      );
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  /// 键排序后的 JSON 结构：哈希只关心内容，不关心 map 顺序。
  static Map<String, dynamic> _sortedMap(Map<String, dynamic> value) {
    final keys = value.keys.toList()..sort();
    return <String, dynamic>{for (final key in keys) key: value[key]};
  }

  // ---------------------------------------------------------------------------
  // 设备清理
  // ---------------------------------------------------------------------------

  /// 移除一台旧设备：云端设备列表删掉它，并清掉它贡献的游玩时长。
  ///
  /// 返回本机因此删掉的统计条目数。本机设备不允许通过此方法移除。
  Future<int> forgetDevice(String deviceId, {String? username}) async {
    if (deviceId.trim().isEmpty) return 0;
    final self = await DeviceService.instance.current();
    if (deviceId == self.id) {
      throw const WebDavException('不能移除当前正在使用的设备');
    }
    final user = (username ?? await PreferencesService.accountUsername)?.trim();
    final online =
        user != null &&
        user.isNotEmpty &&
        await AccountService.hasWebdavConfig();

    // 记入黑名单：之后导入云端统计会跳过该设备的归属，
    // 这样即使推送失败，云端旧数据也不会把它「复活」。
    await PreferencesService.addProfileForgottenDevice(deviceId);
    final dropped = await PlaytimeService.instance.dropDevice(deviceId);
    if (!online) return dropped;

    // 用「本机覆盖」写回清理后的统计：合并方向会把刚删掉的设备带回来。
    // 未选中的范围仍取云端值，不会误伤其它设置。
    await sync(
      SyncDirection.pushLocal,
      scopes: <SyncScope>{SyncScope.playStats},
      reason: 'device_remove',
    );

    final client = await AccountService.accountClient();
    try {
      try {
        await DeviceService.instance.removeRemote(client, user, deviceId);
      } on WebDavException catch (e) {
        // 别的设备同时改了列表时重试一次。
        if (!e.precondition) rethrow;
        await DeviceService.instance.removeRemote(client, user, deviceId);
      }
    } finally {
      client.close();
    }
    return dropped;
  }

  static String _remotePath(WebDavService client, String username) {
    final relative = '${AccountService.folderFor(username)}/$profileFileName';
    final root = client.remoteRoot;
    return root.isEmpty ? relative : '$root/$relative';
  }
}
