import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/cloud_save.dart';
import 'app_log.dart';
import '../models/save_snapshot.dart';
import 'atomic_file.dart';
import 'cloud_sync_planner.dart';
import 'conflict_center.dart';
import 'emulator_save_service.dart';
import 'game_save_matcher.dart';
import 'save_binding_service.dart';
import 'snapshot_service.dart';
import 'sync_control.dart';
import 'sync_manifest.dart';
import 'system_service.dart';
import 'preferences_service.dart';
import 'webdav_service.dart';

export 'game_save_matcher.dart';

/// 云存档同步引擎（参考 retro-save-sync 的双向同步逻辑）。
///
/// - 优先用内容 MD5 / ETag 判断哪一端变化，时间戳只在旧数据上兜底；
/// - 云端目录内的 manifest 记录各文件的 hash 与版本，跨设备也能可靠比对；
/// - 上传带 If-Match/If-None-Match，云端被其他设备改动时重新取回比对；
/// - 两端都变化时按冲突策略处理（保留本地/云端/两者都保留），冲突记录落盘；
/// - 下载后校验大小与 MD5 才落盘，校验失败不会写坏本地存档；
/// - 支持双向、仅上传、仅下载，支持启动时自动同步与单目录手动同步、取消。
class CloudSaveService extends ChangeNotifier {
  CloudSaveService._();

  static final CloudSaveService instance = CloudSaveService._();

  static const int _maxFilesPerFolder = 2000;
  static const int _maxLogEntries = 400;

  final List<CloudSyncLog> _logs = <CloudSyncLog>[];

  CloudSyncState _state = CloudSyncState.idle;
  CancellationToken? _cancel;
  int _total = 0;
  int _completed = 0;
  int _uploaded = 0;
  int _downloaded = 0;
  int _conflicts = 0;
  int _failed = 0;
  int _matched = 0;
  int _truncated = 0;
  String _message = '';
  String _currentFile = '';

  /// 当前同步过程的备份批次。
  _BackupBatch _batch = _BackupBatch();

  Map<String, Map<String, CloudFileSnapshot>> _snapshots =
      <String, Map<String, CloudFileSnapshot>>{};

  bool get running => _state == CloudSyncState.running;

  List<CloudSyncLog> get logs => List<CloudSyncLog>.unmodifiable(_logs);

  CloudSyncStatus get status => CloudSyncStatus(
        state: _state,
        total: _total,
        completed: _completed,
        uploaded: _uploaded,
        downloaded: _downloaded,
        conflicts: _conflicts,
        failed: _failed,
        message: _message,
        currentFile: _currentFile,
        logs: logs,
        matched: _matched,
        truncated: _truncated,
      );

  /// 取消正在进行的同步：当前文件处理完后停止，剩余文件不再写入。
  ///
  /// 已写入的文件都已校验过，取消不会留下半文件或坏存档。
  void cancelSync() {
    if (!running) return;
    _cancel?.cancel();
    _message = '正在取消同步…';
    notifyListeners();
  }

  /// 校验 WebDAV 配置是否完整。
  static Future<String?> validateConfig() async {
    final url = (await PreferencesService.webdavUrl).trim();
    final user = (await PreferencesService.webdavUsername).trim();
    final password = await PreferencesService.webdavPassword;
    if (url.isEmpty) return '请先填写 WebDAV 服务器地址';
    if (user.isEmpty) return '请先填写 WebDAV 账号';
    if (password.isEmpty) return '请先填写 WebDAV 密码';
    return null;
  }

  static Future<WebDavService> createClient() async {
    return WebDavService(
      baseUrl: await PreferencesService.webdavUrl,
      username: (await PreferencesService.webdavUsername).trim(),
      password: await PreferencesService.webdavPassword,
      remoteRoot: await PreferencesService.webdavRoot,
    );
  }

  Future<bool> testConnection({
    required String url,
    required String username,
    required String password,
    required String root,
  }) async {
    final client = WebDavService(
      baseUrl: url,
      username: username,
      password: password,
      remoteRoot: root,
    );
    try {
      return await client.testConnection();
    } finally {
      client.close();
    }
  }

  /// 启动时按设置自动同步；未启用、未配置或条件不满足时返回 null。
  ///
  /// 自动同步遵循三项条件：仅 Wi-Fi、仅前台、仅在检测到存档变化时执行。
  Future<CloudSyncStatus?> autoSyncOnStart() async {
    if (!await PreferencesService.cloudSaveAutoSync) return null;
    if (await validateConfig() != null) return null;
    final folders = await PreferencesService.cloudSaveFolders;
    if (!folders.any((f) => f.enabled)) return null;

    if (!SystemService.isForeground) {
      _log('自动同步已跳过：应用不在前台');
      return null;
    }
    if (await PreferencesService.cloudSaveWifiOnly &&
        !await SystemService.isWifi(useCache: false)) {
      _log('自动同步已跳过：当前不是 Wi-Fi 网络');
      return null;
    }
    if (await PreferencesService.cloudSaveOnlyWhenChanged &&
        !await hasLocalChanges()) {
      _log('自动同步已跳过：没有检测到存档变化');
      return null;
    }

    final result = await syncAll(mode: SyncMode.bidirectional);
    await _notifyResult('自动同步完成', result);
    return result;
  }

  /// 与上次同步基线比较，判断本地是否存在新增或修改过的存档。
  ///
  /// 只比对大小与修改时间，不做内容哈希，足够在启动瞬间快速判断。
  Future<bool> hasLocalChanges() async {
    final folders = (await PreferencesService.cloudSaveFolders)
        .where((f) => f.enabled)
        .toList();
    if (folders.isEmpty) return false;
    await _loadSnapshots();
    for (final folder in folders) {
      final local = await _scanLocal(folder);
      if (local.files.isEmpty || local.truncated) return true;
      final baseline =
          _snapshots[folder.id] ?? const <String, CloudFileSnapshot>{};
      for (final entry in local.files.entries) {
        final snapshot = baseline[entry.key];
        if (snapshot == null) return true;
        if (_changed(
          snapshot.localMs,
          entry.value.modifiedMs,
          snapshot.size,
          entry.value.size,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  /// 同步结束后在通知栏展示一行摘要（用户可在设置中关闭）。
  ///
  /// 标题必须跟随本次请求的真实终态：忙碌 / 取消 / 失败时不能沿用
  /// 「自动同步完成」，否则通知栏会把一次没执行或半途而废的同步
  /// 说成已完成。
  Future<void> _notifyResult(String title, CloudSyncStatus status) async {
    if (!await PreferencesService.cloudSaveNotifyResult) return;
    final (headline, text) = switch (status.state) {
      CloudSyncState.busy => ('自动同步未执行', status.message),
      CloudSyncState.cancelled => ('自动同步已取消', status.message),
      CloudSyncState.failed => (
          '自动同步失败',
          status.message.isEmpty ? '同步未完成' : status.message,
        ),
      _ => (
          title,
          _failed > 0
              ? status.message
              : '$_uploaded 个上传 · $_downloaded 个下载'
                  '${_conflicts > 0 ? ' · $_conflicts 个冲突' : ''}',
        ),
    };
    await SystemService.notify(title: headline, body: text);
  }

  /// 同步全部启用的目录。
  Future<CloudSyncStatus> syncAll({
    SyncMode mode = SyncMode.bidirectional,
  }) async {
    if (running) return _busyStatus();

    final configError = await validateConfig();
    if (configError != null) {
      return _failFast(configError);
    }
    final folders = await PreferencesService.cloudSaveFolders;
    final enabled = folders.where((f) => f.enabled).toList();
    if (enabled.isEmpty) {
      return _failFast('还没有配置任何存档目录');
    }

    final token = _startRun('准备同步 ${enabled.length} 个目录');
    var finalState = CloudSyncState.completed;

    await _loadSnapshots();
    final policy = await _loadConflictPolicy();

    WebDavService? client;
    try {
      client = await createClient();
      _warnIfInsecure(client);
      for (final folder in enabled) {
        token.throwIfCancelled();
        _message = '正在同步「${folder.label}」';
        _currentFile = '';
        notifyListeners();
        await _syncOne(client, folder, mode, policy, token: token);
      }
      _message = _summary('同步完成');
    } on SyncCancelledException {
      finalState = CloudSyncState.cancelled;
      _message = '同步已取消（已完成 $_completed/$_total）';
      _log(_message);
    } catch (e) {
      finalState = CloudSyncState.failed;
      _message = '同步失败：${_friendlyError(e)}';
      _log(_message, failed: true);
    } finally {
      client?.close();
      _finish(finalState);
    }
    return status;
  }

  /// 只同步属于指定游戏的存档文件。
  ///
  /// 详情页的云图标使用它：在「保留本地 / 保留云端」这类冲突策略下，
  /// 全量同步会按时间较新的一端覆盖另一端，可能连带改掉其他游戏的存档。
  ///
  /// 匹配不到任何文件时不做任何写入（不更新目录的最近同步时间），
  /// 由调用方决定是否显式改为全量同步。
  Future<CloudSyncStatus> syncGame({
    required String gameName,
    String? gameKey,
    SyncMode mode = SyncMode.bidirectional,
  }) async {
    if (running) return _busyStatus();

    // 用户为这个游戏建过映射时严格按映射同步；否则退回按游戏名匹配。
    SaveBinding? binding;
    if (gameKey != null && gameKey.isNotEmpty) {
      binding = await SaveBindingService.instance.forGame(gameKey);
      if (binding != null && binding.fileCount == 0) binding = null;
    }
    final matcher = GameSaveMatcher.forGame(gameName);
    if (binding == null && matcher == null) {
      // 不计为失败：交由调用方提示，并由用户决定是否改为全量同步。
      return _notice('游戏名过短，无法定位「$gameName」的存档文件');
    }

    final configError = await validateConfig();
    if (configError != null) return _failFast(configError);

    final enabled = (await PreferencesService.cloudSaveFolders)
        .where((f) => f.enabled)
        .toList();
    if (enabled.isEmpty) return _failFast('还没有配置任何存档目录');

    final token = _startRun('正在同步「$gameName」的存档');
    var finalState = CloudSyncState.completed;

    await _loadSnapshots();
    final policy = await _loadConflictPolicy();

    WebDavService? client;
    try {
      client = await createClient();
      _warnIfInsecure(client);
      for (final folder in enabled) {
        token.throwIfCancelled();
        _message = '正在同步「${folder.label}」';
        _currentFile = '';
        notifyListeners();
        await _syncOne(
          client,
          folder,
          mode,
          policy,
          token: token,
          matcher: matcher,
          binding: binding,
          gameName: gameName,
        );
      }
      if (_matched == 0) {
        _message = _failed == 0
            ? '没有找到与「$gameName」匹配的存档文件'
            : '没有找到与「$gameName」匹配的存档文件（$_failed 个目录失败）';
      } else {
        _message = _summary('「$gameName」同步完成');
      }
    } on SyncCancelledException {
      finalState = CloudSyncState.cancelled;
      _message = '同步已取消（已完成 $_completed/$_total）';
      _log(_message);
    } catch (e) {
      finalState = CloudSyncState.failed;
      _message = '同步失败：${_friendlyError(e)}';
      _log(_message, failed: true);
    } finally {
      client?.close();
      _finish(finalState);
    }
    return status;
  }

  /// 同步指定目录（手动触发）。
  Future<CloudSyncStatus> syncFolder(
    CloudSaveFolder folder, {
    SyncMode mode = SyncMode.bidirectional,
  }) async {
    if (running) return _busyStatus();

    final configError = await validateConfig();
    if (configError != null) return _failFast(configError);

    final token = _startRun('正在同步「${folder.label}」');
    var finalState = CloudSyncState.completed;

    await _loadSnapshots();
    final policy = await _loadConflictPolicy();

    WebDavService? client;
    try {
      client = await createClient();
      _warnIfInsecure(client);
      await _syncOne(client, folder, mode, policy, token: token);
      _message = _summary('「${folder.label}」同步完成');
    } on SyncCancelledException {
      finalState = CloudSyncState.cancelled;
      _message = '同步已取消（已完成 $_completed/$_total）';
      _log(_message);
    } catch (e) {
      finalState = CloudSyncState.failed;
      _message = '同步失败：${_friendlyError(e)}';
      _log(_message, failed: true);
    } finally {
      client?.close();
      _finish(finalState);
    }
    return status;
  }

  // ---------------------------------------------------------------------------
  // 单目录同步
  // ---------------------------------------------------------------------------

  Future<void> _syncOne(
    WebDavService client,
    CloudSaveFolder folder,
    SyncMode mode,
    ConflictPolicy policy, {
    CancellationToken? token,
    GameSaveMatcher? matcher,
    SaveBinding? binding,
    String? gameName,
  }) async {
    final root = folder.localPath;
    final localDir = Directory(root);
    if (!localDir.existsSync()) {
      _failed++;
      _log('目录不存在：$root', failed: true);
      await _persistFolderResult(folder, '目录不存在');
      return;
    }

    final remoteBase = client.folderPath(folder.remoteName);
    try {
      await client.ensureDirectory(remoteBase, token: token);
    } on WebDavException catch (e) {
      _failed++;
      _log('创建云端目录失败：${e.message}', failed: true);
      return;
    }

    // 本地与云端各只扫描一次：扫描结果既用于本次判定，也用于收尾时重建基线。
    final localScan = await _scanLocal(folder);
    token?.throwIfCancelled();
    WebDavScan remoteScan;
    try {
      remoteScan = await client.listRecursive(
        remoteBase,
        maxFiles: _maxFilesPerFolder,
        token: token,
      );
    } on WebDavException catch (e) {
      // 目录刚创建时部分服务端 PROPFIND 会短暂 404，按空目录处理。
      if (e.status == 404) {
        remoteScan = const WebDavScan();
      } else {
        _failed++;
        _log('读取云端目录失败：${e.message}', failed: true);
        return;
      }
    }

    // manifest 与冲突备份不参与同步，否则会被当成普通存档来回搬运。
    final localFiles = <String, _LocalFile>{
      for (final entry in localScan.files.entries)
        if (!RemoteManifest.isReserved(entry.key)) entry.key: entry.value,
    };
    final remoteFiles = <String, WebDavEntry>{
      for (final entry in remoteScan.files.entries)
        if (!RemoteManifest.isReserved(entry.key)) entry.key: entry.value,
    };
    if (localScan.truncated || remoteScan.truncated) {
      _truncated++;
      _log(
        '「${folder.label}」文件数超过 $_maxFilesPerFolder，本次只处理了前 $_maxFilesPerFolder 个',
        failed: true,
      );
    }

    final loadedManifest = await _loadRemoteManifest(client, remoteBase, token);
    final run = _SyncRun(
      client: client,
      folder: folder,
      remoteBase: remoteBase,
      mode: mode,
      policy: policy,
      token: token,
      localFiles: localFiles,
      remoteFiles: remoteFiles,
      manifestFiles: <String, RemoteFileRecord>{
        ...loadedManifest.manifest.files,
      },
      manifestEtag: loadedManifest.etag,
      manifestVersion: loadedManifest.manifest.version,
    );

    var relativePaths = <String>{
      ...localFiles.keys,
      ...remoteFiles.keys,
    }.toList()..sort();

    // 映射优先：用户在映射里勾选的文件就是这个游戏在这台设备上的存档。
    final bindingFiles = binding?.filesFor(folder.id).toSet();
    if (bindingFiles != null && bindingFiles.isNotEmpty) {
      relativePaths = relativePaths
          .where((path) => bindingFiles.contains(path))
          .toList();
      if (relativePaths.isEmpty) {
        _log('「${folder.label}」没有映射到「$gameName」的存档文件');
        _currentFile = '';
        notifyListeners();
        return;
      }
    } else if (matcher != null) {
      relativePaths = relativePaths.where(matcher.matches).toList();
      if (relativePaths.isEmpty) {
        // 该目录没有属于此游戏的文件：既不写文件，也不更新最近同步时间。
        _log('「${folder.label}」没有匹配「${matcher.gameName}」的存档');
        _currentFile = '';
        notifyListeners();
        return;
      }
    }

    _matched += relativePaths.length;
    _total = relativePaths.length;
    _completed = 0;
    notifyListeners();
    _log(
      '「${folder.label}」发现 ${localFiles.length} 个本地文件、'
      '${remoteFiles.length} 个云端文件',
    );

    _batch = _BackupBatch();
    final nextSnapshots = <String, CloudFileSnapshot>{};

    for (final relative in relativePaths) {
      token?.throwIfCancelled();
      _currentFile = relative;
      notifyListeners();

      try {
        final snapshot = await _syncFile(run, relative);
        if (snapshot != null) nextSnapshots[relative] = snapshot;
      } catch (e) {
        if (e is SyncCancelledException) rethrow;
        _failed++;
        _log('$relative：${_friendlyError(e)}', failed: true);
      }

      _completed++;
      notifyListeners();
    }

    // 基线：已处理文件用最新结果覆盖，未纳入本次范围的文件沿用旧基线，
    // 避免单游戏同步后丢失其他文件的冲突判断依据。
    _snapshots[folder.id] = <String, CloudFileSnapshot>{
      ...?_snapshots[folder.id],
      ...nextSnapshots,
    };

    if (_batch.dirPath != null) {
      // 把本次被覆盖的本地文件登记成时间线上的一个快照。
      await SnapshotService.instance.finalizeBatch(
        dirPath: _batch.dirPath!,
        folder: folder,
        source: SnapshotSource.beforeSync,
        gameName: gameName,
        note: gameName == null ? null : '同步「$gameName」前自动备份',
      );
      await _trimBackups(folder.id);
    }
    await _saveRemoteManifest(client, remoteBase, run, token);
    await _saveSnapshots();
    await _persistFolderResult(
      folder,
      '上传 $_uploaded · 下载 $_downloaded · 冲突 $_conflicts · 失败 $_failed',
    );

    _currentFile = '';
    notifyListeners();
  }

  Future<CloudFileSnapshot?> _syncFile(_SyncRun run, String relative) async {
    final local = run.localFiles[relative];
    final remote = run.remoteFiles[relative];
    final snapshot = _snapshots[run.folder.id]?[relative];
    final record = run.manifestFiles[relative];
    final localHash = local == null ? null : await _hashOf(local);

    final decision = decideSyncAction(
      mode: run.mode,
      hasLocal: local != null,
      hasRemote: remote != null,
      localHash: localHash,
      localSize: local?.size ?? 0,
      localMs: local?.modifiedMs ?? 0,
      remoteSize: remote?.size ?? 0,
      remoteEtag: remote?.etag,
      remoteMs: remote?.modifiedMs,
      snapshot: snapshot,
      manifestHash: record?.hash,
      manifestEtag: record?.etag,
      localTruncated: false,
      remoteTruncated: false,
    );

    switch (decision.action) {
      case SyncAction.skip:
        if (local == null || remote == null) return null;
        // 两端一致：只把基线的 hash / ETag 补齐，不写任何文件。
        return _baseline(
          folderId: run.folder.id,
          relative: relative,
          localMs: local.modifiedMs,
          remoteMs: remote.modifiedMs ?? local.modifiedMs,
          size: local.size,
          hash: localHash ?? record?.hash,
          etag: remote.etag ?? record?.etag,
        );
      case SyncAction.upload:
        return _upload(run, relative, local!, localHash);
      case SyncAction.download:
        return _download(run, relative, remote!, record);
      case SyncAction.conflict:
        return _handleConflict(run, relative, local!, remote!, localHash, record);
    }
  }

  /// 生成一条新的同步基线，版本号沿用旧记录并自增。
  CloudFileSnapshot _baseline({
    required String folderId,
    required String relative,
    required int localMs,
    required int remoteMs,
    required int size,
    String? hash,
    String? etag,
  }) {
    final previous = _snapshots[folderId]?[relative];
    return CloudFileSnapshot(
      localMs: localMs,
      remoteMs: remoteMs,
      size: size,
      hash: hash,
      etag: etag,
      ver: (previous?.ver ?? 0) + 1,
    );
  }

  Future<String?> _hashOf(_LocalFile local) async {
    final cached = local.hash;
    if (cached != null) return cached;
    final hash = await AtomicFile.md5OfFile(local.file.path);
    local.hash = hash;
    return hash;
  }

  /// 云端在扫描之后被其他设备改动，PUT 返回 409/412 时重新取回远端比对。
  Future<CloudFileSnapshot?> _recoverPrecondition(
    _SyncRun run,
    String relative,
    _LocalFile local,
    String? localHash,
  ) async {
    _log('$relative：云端在同步过程中被其他设备改动，重新比对');
    final remotePath = run.remotePath(relative);
    final fresh = await run.client.stat(remotePath, token: run.token);
    if (fresh == null) {
      // 云端已删除：按「新增文件」重新写入。
      run.remoteFiles.remove(relative);
      return _upload(run, relative, local, localHash, force: true);
    }
    run.remoteFiles[relative] = fresh;
    final content = await run.client.download(remotePath, token: run.token);
    final remoteHash = content.md5;
    if (localHash != null && localHash == remoteHash) {
      // 另一端写入的就是同一份内容：什么都不用做，只更新基线。
      _log('$relative：另一端写入的内容与本地一致，跳过');
      return _baseline(
        folderId: run.folder.id,
        relative: relative,
        localMs: local.modifiedMs,
        remoteMs: fresh.modifiedMs ?? DateTime.now().millisecondsSinceEpoch,
        size: local.size,
        hash: localHash,
        etag: content.etag ?? fresh.etag,
      );
    }
    _conflicts++;
    await _recordConflict(
      run: run,
      relative: relative,
      localMs: local.modifiedMs,
      remoteMs: fresh.modifiedMs ?? 0,
      localSize: local.size,
      remoteSize: content.bytes.length,
      localHash: localHash,
      remoteHash: remoteHash,
    );
    return _applyConflictPolicy(
      run: run,
      relative: relative,
      local: local,
      remote: fresh,
      localHash: localHash,
      remoteHash: remoteHash,
    );
  }

  Future<CloudFileSnapshot?> _handleConflict(
    _SyncRun run,
    String relative,
    _LocalFile local,
    WebDavEntry remote,
    String? localHash,
    RemoteFileRecord? record,
  ) async {
    _conflicts++;
    _log('$relative：本地与云端均已修改', failed: true);
    // 冲突记录必须落盘成功：进程被杀后仍能在冲突中心看到双方 hash。
    await _recordConflict(
      run: run,
      relative: relative,
      localMs: local.modifiedMs,
      remoteMs: remote.modifiedMs ?? 0,
      localSize: local.size,
      remoteSize: remote.size,
      localHash: localHash,
      remoteHash: remote.etag != null && record != null && record.etag == remote.etag
          ? record.hash
          : null,
    );
    return _applyConflictPolicy(
      run: run,
      relative: relative,
      local: local,
      remote: remote,
      localHash: localHash,
      remoteHash: null,
    );
  }

  Future<void> _recordConflict({
    required _SyncRun run,
    required String relative,
    required int localMs,
    required int remoteMs,
    required int localSize,
    required int remoteSize,
    String? localHash,
    String? remoteHash,
  }) async {
    try {
      await ConflictCenter.instance.record(
        SaveConflict(
          id: '${run.folder.id}|$relative',
          folderId: run.folder.id,
          folderLabel: run.folder.label,
          relative: relative,
          localMs: localMs,
          remoteMs: remoteMs,
          localSize: localSize,
          remoteSize: remoteSize,
          detectedAtMs: DateTime.now().millisecondsSinceEpoch,
          localHash: localHash,
          remoteHash: remoteHash,
        ),
      );
    } catch (e) {
      _log('$relative：记录冲突失败（${_friendlyError(e)}）', failed: true);
    }
  }

  Future<CloudFileSnapshot?> _applyConflictPolicy({
    required _SyncRun run,
    required String relative,
    required _LocalFile local,
    required WebDavEntry remote,
    required String? localHash,
    required String? remoteHash,
  }) async {
    switch (run.policy) {
      case ConflictPolicy.preferLocal:
        if (run.mode == SyncMode.download) return null;
        return _upload(run, relative, local, localHash, force: true);
      case ConflictPolicy.preferRemote:
        if (run.mode == SyncMode.upload) return null;
        return _download(
          run,
          relative,
          remote,
          run.manifestFiles[relative],
        );
      case ConflictPolicy.keepBoth:
        if (run.mode == SyncMode.download) {
          return _download(run, relative, remote, run.manifestFiles[relative]);
        }
        final stamp = _timestamp();
        final conflictPath = run.remotePath(relative);
        final backupRemote = '$conflictPath.conflict-$stamp';
        try {
          await run.client.move(conflictPath, backupRemote, token: run.token);
          _log('$relative：云端旧版本已保留为 .conflict-$stamp');
        } catch (_) {
          // 部分服务不支持 MOVE 时退化为直接覆盖。
        }
        return _upload(run, relative, local, localHash, force: true);
    }
  }

  Future<CloudFileSnapshot?> _upload(
    _SyncRun run,
    String relative,
    _LocalFile local,
    String? localHash, {
    bool force = false,
  }) async {
    final remotePath = run.remotePath(relative);
    final dir = p.url.dirname(relative);
    if (dir != '.' && dir.isNotEmpty) {
      final key = '${run.remoteBase}/$dir';
      if (run.createdRemoteDirs.add(key)) {
        await run.client.ensureDirectory(key, token: run.token);
      }
    }

    final existing = run.remoteFiles[relative];
    final hash = localHash ?? await _hashOf(local);
    try {
      // 带 If-Match 上传：扫描之后云端若被其他设备改动，服务端会拒绝这次写入，
      // 由 _recoverPrecondition 取回远端内容再判断「同内容」还是「真冲突」。
      final etag = await run.client.upload(
        remotePath,
        local.file,
        ifMatch: force ? null : existing?.etag,
        ifNoneMatch: !force && existing == null,
        token: run.token,
      );
      _uploaded++;
      _log('↑ $relative');
      final now = DateTime.now().millisecondsSinceEpoch;
      run.remoteFiles[relative] = WebDavEntry(
        name: p.url.basename(relative),
        relativePath: relative,
        isDirectory: false,
        modified: DateTime.fromMillisecondsSinceEpoch(now),
        size: local.size,
        etag: etag,
      );
      if (hash != null) {
        final previous = run.manifestFiles[relative];
        run.manifestFiles[relative] = RemoteFileRecord(
          hash: hash,
          etag: etag,
          size: local.size,
          remoteMs: now,
          ver: (previous?.ver ?? 0) + 1,
        );
      }
      return _baseline(
        folderId: run.folder.id,
        relative: relative,
        localMs: local.modifiedMs,
        remoteMs: now,
        size: local.size,
        hash: hash,
        etag: etag,
      );
    } on WebDavException catch (e) {
      if (!e.precondition) rethrow;
      return _recoverPrecondition(run, relative, local, hash);
    }
  }

  Future<CloudFileSnapshot?> _download(
    _SyncRun run,
    String relative,
    WebDavEntry remote,
    RemoteFileRecord? record,
  ) async {
    final localPath = p.joinAll(<String>[
      run.folder.localPath,
      ...relative.split('/'),
    ]);
    final file = File(localPath);
    final content =
        await run.client.download(run.remotePath(relative), token: run.token);
    final hash = content.md5;

    // 完整性校验：大小与 MD5 都对得上才写入，失败时本地文件保持原样。
    if (remote.size > 0 && content.bytes.length != remote.size) {
      throw WebDavException(
        '下载不完整：$relative（${content.bytes.length}/${remote.size} 字节）',
        retryable: true,
      );
    }
    final expected = _expectedHash(record, remote, content);
    if (expected != null && expected != hash) {
      throw WebDavException(
        '云端文件校验失败，已取消写入：$relative',
        retryable: true,
      );
    }

    if (await file.exists()) {
      await _backupLocal(run.folder, relative, file, _batch);
    }
    await file.parent.create(recursive: true);
    // 原子写入：先落临时文件再 rename，中断不会留下半文件。
    await AtomicFile.writeBytes(file.path, content.bytes);
    if (remote.modified != null) {
      try {
        await file.setLastModified(remote.modified!);
      } catch (_) {
        // 部分文件系统不支持修改时间，忽略即可。
      }
    }
    _downloaded++;
    _log('↓ $relative');

    final localMs = remote.modifiedMs ?? DateTime.now().millisecondsSinceEpoch;
    final etag = content.etag ?? remote.etag;
    run.localFiles[relative] = _LocalFile(
      file: file,
      modifiedMs: localMs,
      size: content.bytes.length,
      hash: hash,
    );
    run.remoteFiles[relative] = remote.copyWith(
      size: content.bytes.length,
      etag: etag,
    );
    return _baseline(
      folderId: run.folder.id,
      relative: relative,
      localMs: localMs,
      remoteMs: localMs,
      size: content.bytes.length,
      hash: hash,
      etag: etag,
    );
  }

  /// 只有 manifest 记录的正是这份云端版本时，它的 hash 才可用于校验。
  String? _expectedHash(
    RemoteFileRecord? record,
    WebDavEntry remote,
    WebDavContent content,
  ) {
    if (record == null) return null;
    final remoteEtag = content.etag ?? remote.etag;
    if (record.etag != null && remoteEtag != null && record.etag != remoteEtag) {
      return null;
    }
    return record.hash;
  }

  // ---------------------------------------------------------------------------
  // 快照 / 扫描
  // ---------------------------------------------------------------------------

  Future<_LocalScan> _scanLocal(CloudSaveFolder folder) async {
    final result = <String, _LocalFile>{};
    var truncated = false;
    final dir = Directory(folder.localPath);
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!EmulatorSaveService.matchFile(folder, name)) continue;
        final relative = p
            .relative(entity.path, from: folder.localPath)
            .replaceAll('\\', '/');
        try {
          final stat = await entity.stat();
          result[relative] = _LocalFile(
            file: entity,
            modifiedMs: stat.modified.millisecondsSinceEpoch,
            size: stat.size,
          );
        } catch (_) {}
        // 多读一个用于判断是否被截断，避免静默丢弃文件。
        if (result.length > _maxFilesPerFolder) {
          truncated = true;
          break;
        }
      }
    } catch (e) {
      _log('读取本地目录失败：${_friendlyError(e)}', failed: true);
    }
    return _LocalScan(files: result, truncated: truncated);
  }

  // ---------------------------------------------------------------------------
  // 云端 manifest
  // ---------------------------------------------------------------------------

  Future<_ManifestLoad> _loadRemoteManifest(
    WebDavService client,
    String remoteBase,
    CancellationToken? token,
  ) async {
    final path = _joinRemote(remoteBase, RemoteManifest.fileName);
    try {
      final content = await client.download(path, token: token);
      final parsed = RemoteManifest.decode(
        utf8.decode(content.bytes, allowMalformed: true),
      );
      if (parsed != null) {
        return _ManifestLoad(manifest: parsed, etag: content.etag);
      }
      _log('云端清单格式无法识别，本次按无基线处理', failed: true);
    } on WebDavException catch (e) {
      if (e.status != 404) {
        _log('读取云端清单失败：${e.message}', failed: true);
      }
    } catch (e) {
      _log('读取云端清单失败：${_friendlyError(e)}', failed: true);
    }
    return const _ManifestLoad(manifest: RemoteManifest());
  }

  /// 写回云端 manifest。条件写入失败（另一台设备同时写了清单）时重新读取并合并。
  Future<void> _saveRemoteManifest(
    WebDavService client,
    String remoteBase,
    _SyncRun run,
    CancellationToken? token,
  ) async {
    File? temp;
    try {
      // 两端都不存在的记录已经没有意义，顺手裁掉，避免清单无限膨胀。
      final live = run.fullScan
          ? <String, RemoteFileRecord>{
              for (final entry in run.manifestFiles.entries)
                if (run.localFiles.containsKey(entry.key) ||
                    run.remoteFiles.containsKey(entry.key))
                  entry.key: entry.value,
            }
          : run.manifestFiles;
      final next = RemoteManifest(
        version: run.manifestVersion,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ).bump(live, nowMs: DateTime.now().millisecondsSinceEpoch);
      final dir = await getTemporaryDirectory();
      temp = File(p.join(dir.path, 'retrosync-manifest-${DateTime.now().microsecondsSinceEpoch}.json'));
      await temp.writeAsString(next.encode(), flush: true);
      final path = _joinRemote(remoteBase, RemoteManifest.fileName);
      try {
        await client.upload(
          path,
          temp,
          ifMatch: run.manifestEtag,
          ifNoneMatch: run.manifestEtag == null,
          token: token,
        );
      } on WebDavException catch (e) {
        if (!e.precondition) rethrow;
        // 清单被另一台设备改过：重读一次，用「远端 ∪ 本地」合并后重写。
        _log('云端清单已被其他设备更新，合并后重写');
        final fresh = await _loadRemoteManifest(client, remoteBase, token);
        final merged = <String, RemoteFileRecord>{
          for (final entry in fresh.manifest.files.entries)
            if (!run.fullScan ||
                run.localFiles.containsKey(entry.key) ||
                run.remoteFiles.containsKey(entry.key))
              entry.key: entry.value,
          ...live,
        };
        final retry = RemoteManifest(version: fresh.manifest.version).bump(
          merged,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        await temp.writeAsString(retry.encode(), flush: true);
        await client.upload(path, temp, token: token);
      }
    } catch (e) {
      if (e is SyncCancelledException) rethrow;
      // manifest 只是跨设备加速用的基线，写失败不影响本次同步结果。
      _log('写入云端清单失败：${_friendlyError(e)}', failed: true);
    } finally {
      try {
        if (temp != null && await temp.exists()) await temp.delete();
      } catch (_) {}
    }
  }

  Future<void> _loadSnapshots() async {
    final raw = await PreferencesService.cloudSaveSnapshots;
    final result = <String, Map<String, CloudFileSnapshot>>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((folderId, value) {
            if (value is! Map) return;
            final files = <String, CloudFileSnapshot>{};
            value.forEach((relative, snapshot) {
              if (snapshot is Map) {
                files[relative.toString()] = CloudFileSnapshot.fromJson(
                  Map<String, dynamic>.from(snapshot),
                );
              }
            });
            result[folderId.toString()] = files;
          });
        }
      } catch (_) {
        // 损坏的快照直接丢弃，下次按修改时间重新判断。
      }
    }
    _snapshots = result;
  }

  Future<void> _saveSnapshots() async {
    final data = <String, Map<String, Map<String, dynamic>>>{};
    _snapshots.forEach((folderId, files) {
      data[folderId] = files.map(
        (relative, snapshot) => MapEntry(relative, snapshot.toJson()),
      );
    });
    await PreferencesService.setCloudSaveSnapshots(jsonEncode(data));
  }

  /// 清空某个目录的同步快照（移除目录后不再保留其对比基线）。
  Future<void> forgetFolder(String folderId) async {
    await _loadSnapshots();
    if (_snapshots.remove(folderId) == null) return;
    await _saveSnapshots();
  }

  Future<ConflictPolicy> _loadConflictPolicy() async {
    final raw = await PreferencesService.cloudSaveConflictPolicy;
    return ConflictPolicy.values.firstWhere(
      (policy) => policy.name == raw,
      orElse: () => ConflictPolicy.keepBoth,
    );
  }

  Future<void> _persistFolderResult(
    CloudSaveFolder folder,
    String result,
  ) async {
    final folders = await PreferencesService.cloudSaveFolders;
    final index = folders.indexWhere((f) => f.id == folder.id);
    if (index < 0) return;
    folders[index] = folders[index].copyWith(
      lastSyncMs: DateTime.now().millisecondsSinceEpoch,
      lastResult: result,
    );
    await PreferencesService.setCloudSaveFolders(folders);
  }

  /// 覆盖本地文件前备份到应用文档目录；同一次同步共用一个时间戳批次目录，
  /// 批次清理在同步结束时统一进行。
  Future<void> _backupLocal(
    CloudSaveFolder folder,
    String relative,
    File file,
    _BackupBatch batch,
  ) async {
    try {
      if (batch.dirPath == null) {
        final documents = await getApplicationDocumentsDirectory();
        final stamp = DateTime.now()
            .toIso8601String()
            .replaceAll(':', '-')
            .replaceAll('.', '-');
        final base = Directory(
          p.join(documents.path, 'cloud_save_backups', folder.id, stamp),
        );
        await base.create(recursive: true);
        batch.dirPath = base.path;
      }
      final target = p.joinAll(<String>[
        batch.dirPath!,
        ...relative.split('/'),
      ]);
      await AtomicFile.writeBytes(target, await file.readAsBytes());
      batch.files.add(relative);
      _log('已备份本地 $relative');
    } catch (e) {
      _log('备份失败：${_friendlyError(e)}', failed: true);
    }
  }

  Future<void> _trimBackups(String folderId) async {
    try {
      final max = await PreferencesService.cloudSaveMaxBackups;
      if (max <= 0) return;
      // 快照时间线统一由 SnapshotService 管理（只裁剪自动快照）。
      await SnapshotService.instance.prune(folderId, keepAuto: max);
    } catch (_) {}
  }

  /// 列出某个目录的本地备份（时间倒序，最新在前）。
  Future<List<Directory>> listBackups(CloudSaveFolder folder) async {
    try {
      final documents = await getApplicationDocumentsDirectory();
      final dir = Directory(
        p.join(documents.path, 'cloud_save_backups', folder.id),
      );
      if (!await dir.exists()) return <Directory>[];
      final batches = await dir
          .list(followLinks: false)
          .where((e) => e is Directory)
          .cast<Directory>()
          .toList();
      batches.sort((a, b) => b.path.compareTo(a.path));
      return batches;
    } catch (_) {
      return <Directory>[];
    }
  }

  /// 把某次备份中的文件恢复到目录（覆盖前会再备份当前文件）。
  Future<CloudRestoreResult> restoreBackup(
    CloudSaveFolder folder,
    Directory backup,
  ) async {
    var count = 0;
    final batch = _BackupBatch();
    try {
      await for (final entity in backup.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = p.relative(entity.path, from: backup.path);
        final target = File(
          p.joinAll(<String>[folder.localPath, ...relative.split(p.separator)]),
        );
        if (await target.exists()) {
          await _backupLocal(folder, relative, target, batch);
        }
        await AtomicFile.writeBytes(target.path, await entity.readAsBytes());
        count++;
      }
      if (batch.dirPath != null) await _trimBackups(folder.id);
      _log('已从备份恢复 $count 个文件到「${folder.label}」');
      notifyListeners();
      // 覆盖前的快照可用于撤销：调用方拿它再恢复一次即可回滚。
      return CloudRestoreResult(count: count, snapshotPath: batch.dirPath);
    } catch (e) {
      _log('恢复备份失败：${_friendlyError(e)}', failed: true);
      return CloudRestoreResult(count: count, error: _friendlyError(e));
    }
  }

  /// 为单个游戏创建快照（启动前 / 启动后使用）。
  ///
  /// 只备份属于该游戏的文件，避免每次启动都把整个存档目录复制一遍。
  /// 映射优先：用户为这个游戏指定过文件时按映射取，否则按游戏名匹配。
  Future<SaveSnapshot?> snapshotForGame(
    String gameName, {
    required SnapshotSource source,
    String? gameKey,
    String? note,
  }) async {
    final folders = await PreferencesService.cloudSaveFolders;
    SaveBinding? binding;
    if (gameKey != null && gameKey.isNotEmpty) {
      binding = await SaveBindingService.instance.forGame(gameKey);
    }
    SaveSnapshot? latest;
    for (final folder in folders) {
      if (!folder.enabled) continue;
      final bound = binding?.filesFor(folder.id) ?? const <String>[];
      final files = bound.isNotEmpty
          ? bound
          : await SnapshotService.instance.filesForGame(folder, gameName);
      if (files.isEmpty) continue;
      final snapshot = await SnapshotService.instance.create(
        folder: folder,
        source: source,
        files: files,
        gameName: gameName,
        note: note,
      );
      if (snapshot != null) latest = snapshot;
    }
    return latest;
  }

  /// 某目录的存档快照时间线（最新在前）。
  Future<List<SaveSnapshot>> listSnapshots(CloudSaveFolder folder) =>
      SnapshotService.instance.list(folder.id);

  /// 删除单个本地快照（只清理历史记录，不触碰本地与云端实际存档）。
  Future<void> deleteSnapshot(SaveSnapshot snapshot) async {
    await SnapshotService.instance.delete(snapshot);
    _log('已删除快照 ${snapshot.id}');
    notifyListeners();
  }

  /// 手动创建一次快照（例如「同步前先手动存一个点」）。
  Future<SaveSnapshot?> createSnapshot(
    CloudSaveFolder folder, {
    SnapshotSource source = SnapshotSource.manual,
    String? gameName,
    String? note,
  }) async {
    final snapshot = await SnapshotService.instance.create(
      folder: folder,
      source: source,
      gameName: gameName,
      note: note,
    );
    if (snapshot != null) {
      _log('已创建快照 ${snapshot.id}（${snapshot.fileCount} 个文件）');
      notifyListeners();
    }
    return snapshot;
  }

  /// 一键回滚到指定快照（回滚前会自动再存一个快照，可撤销）。
  Future<CloudRestoreResult> restoreSnapshot(
    CloudSaveFolder folder,
    SaveSnapshot snapshot, {
    String? onlyGame,
  }) async {
    final result = await SnapshotService.instance.rollback(
      snapshot,
      folder,
      onlyGame: onlyGame,
    );
    if (result.error != null) {
      _log('回滚失败：${result.error}', failed: true);
    } else {
      _log('已回滚到快照 ${snapshot.id}（${result.count} 个文件）');
    }
    notifyListeners();
    return CloudRestoreResult(count: result.count, error: result.error);
  }

  /// 按用户在冲突中心的选择立即落地一次单文件同步。
  ///
  /// 冲突中心只记录「哪一端被覆盖」，用户事后改主意时可以在这里重新指定：
  /// 保留本地 → 上传本地文件；保留云端 → 备份本地后下载云端文件；
  /// 两者都保留 → 不改动文件，仅把记录标记为已处理。
  Future<CloudRestoreResult> resolveConflict(
    SaveConflict conflict,
    ConflictResolution choice,
  ) async {
    final folders = await PreferencesService.cloudSaveFolders;
    CloudSaveFolder? folder;
    for (final item in folders) {
      if (item.id == conflict.folderId) {
        folder = item;
        break;
      }
    }
    if (folder == null) {
      return const CloudRestoreResult(count: 0, error: '对应的存档目录已被移除');
    }

    final segments = conflict.relative.split('/');
    final localFile = File(p.joinAll(<String>[folder.localPath, ...segments]));

    WebDavService? client;
    try {
      client = await createClient();
      final remotePath = _joinRemote(
        client.folderPath(folder.remoteName),
        conflict.relative,
      );
      switch (choice) {
        case ConflictResolution.local:
          if (!await localFile.exists()) {
            return const CloudRestoreResult(
              count: 0,
              error: '本地文件已不存在，无法用本地版本覆盖云端',
            );
          }
          final etag = await client.upload(remotePath, localFile);
          final stat = await localFile.stat();
          final hash = await AtomicFile.md5OfFile(localFile.path);
          // 不刷新基线的话，下一次同步还会拿旧 hash 判出同一个冲突。
          await _refreshResolvedBaseline(
            folder,
            client,
            conflict,
            hash: hash,
            etag: etag,
            size: stat.size,
            localMs: stat.modified.millisecondsSinceEpoch,
          );
        case ConflictResolution.remote:
          final content = await client.download(remotePath);
          // 覆盖前先存快照，避免「一怒之下选了云端」后无法追回本地版本。
          await SnapshotService.instance.create(
            folder: folder,
            source: SnapshotSource.beforeRestore,
            note: '处理冲突前自动备份',
          );
          await AtomicFile.writeBytes(localFile.path, content.bytes);
          await _refreshResolvedBaseline(
            folder,
            client,
            conflict,
            hash: content.md5,
            etag: content.etag,
            size: content.bytes.length,
            localMs:
                (await localFile.stat()).modified.millisecondsSinceEpoch,
          );
        case ConflictResolution.both:
          break;
      }
      await ConflictCenter.instance.resolve(conflict.id, choice);
      _log('冲突已处理：${conflict.relative}（${choice.label}）');
      notifyListeners();
      return const CloudRestoreResult(count: 1);
    } catch (e) {
      return CloudRestoreResult(count: 0, error: _friendlyError(e));
    } finally {
      client?.close();
    }
  }

  /// 冲突处理完成后刷新该文件的本地基线与云端清单记录。
  Future<void> _refreshResolvedBaseline(
    CloudSaveFolder folder,
    WebDavService client,
    SaveConflict conflict, {
    required String? hash,
    required String? etag,
    required int size,
    required int localMs,
  }) async {
    final remoteMs = DateTime.now().millisecondsSinceEpoch;
    try {
      await _loadSnapshots();
      _snapshots[folder.id] = <String, CloudFileSnapshot>{
        ...?_snapshots[folder.id],
        conflict.relative: _baseline(
          folderId: folder.id,
          relative: conflict.relative,
          localMs: localMs,
          remoteMs: remoteMs,
          size: size,
          hash: hash,
          etag: etag,
        ),
      };
      await _saveSnapshots();
    } catch (e) {
      _log('更新同步基线失败：${_friendlyError(e)}', failed: true);
    }

    try {
      final remoteBase = client.folderPath(folder.remoteName);
      final loaded = await _loadRemoteManifest(client, remoteBase, null);
      final relative = conflict.relative;
      final records = <String, RemoteFileRecord>{...loaded.manifest.files};
      if (hash != null) {
        records[relative] = RemoteFileRecord(
          hash: hash,
          etag: etag,
          size: size,
          remoteMs: remoteMs,
          ver: (loaded.manifest.files[relative]?.ver ?? 0) + 1,
        );
      }
      final run = _SyncRun(
        client: client,
        folder: folder,
        remoteBase: remoteBase,
        mode: SyncMode.bidirectional,
        policy: ConflictPolicy.keepBoth,
        token: null,
        localFiles: <String, _LocalFile>{},
        remoteFiles: <String, WebDavEntry>{},
        manifestFiles: records,
        manifestEtag: loaded.etag,
        manifestVersion: loaded.manifest.version,
        // 这里只有单个文件的信息，不能据此裁剪清单。
        fullScan: false,
      );
      await _saveRemoteManifest(client, remoteBase, run, null);
    } catch (e) {
      _log('更新云端清单失败：${_friendlyError(e)}', failed: true);
    }
  }

  // ---------------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------------

  /// 「启动时自动同步」前的快速判断：只看本地这一侧，不做网络请求。
  ///
  /// 时间戳这里仍然够用：比较的是同一台设备的上次同步基线，不存在时钟漂移。
  static bool _changed(
    int? snapshotMs,
    int? currentMs,
    int? snapshotSize,
    int currentSize,
  ) {
    if (snapshotMs == null || currentMs == null) return true;
    if ((currentMs - snapshotMs).abs() > syncTimeToleranceMs) return true;
    if (snapshotSize != null && snapshotSize != currentSize) return true;
    return false;
  }

  static String _joinRemote(String base, String relative) {
    final joined = '$base/${relative.replaceAll('\\', '/')}';
    return joined.replaceAll(RegExp(r'/+'), '/');
  }

  static String _timestamp() {
    final now = DateTime.now();
    final date =
        '${now.year}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}';
    final time =
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}';
    return '$date-$time';
  }

  String _summary(String prefix) {
    final base = '$prefix：↑$_uploaded ↓$_downloaded 冲突$_conflicts 失败$_failed';
    if (_truncated > 0) {
      return '$base（另有 $_truncated 个目录文件数超过 $_maxFilesPerFolder，未全部处理）';
    }
    return base;
  }

  String _friendlyError(Object error) {
    if (error is WebDavException) return error.message;
    if (error is FileSystemException) {
      return '文件操作失败：${error.message}';
    }
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  void _log(String message, {bool failed = false}) {
    _logs.add(CloudSyncLog(message, failed: failed));
    if (_logs.length > _maxLogEntries) {
      _logs.removeRange(0, _logs.length - _maxLogEntries);
    }
    // 同步失败同样写入应用日志，便于在「查看日志」里统一排查。
    if (failed) {
      AppLogService.instance.error('云存档', message);
    }
    if (running) notifyListeners();
  }

  /// 开始一次同步：重置进度与统计，并创建取消令牌。
  CancellationToken _startRun(String message) {
    final token = CancellationToken();
    _cancel = token;
    _state = CloudSyncState.running;
    _total = 0;
    _completed = 0;
    _uploaded = 0;
    _downloaded = 0;
    _conflicts = 0;
    _failed = 0;
    _matched = 0;
    _truncated = 0;
    _logs.clear();
    _message = message;
    _currentFile = '';
    notifyListeners();
    return token;
  }

  /// 结束一次同步：状态、消息由调用方给出，这里只做收尾。
  void _finish(CloudSyncState state) {
    _state = state;
    _cancel = null;
    _currentFile = '';
    if (state == CloudSyncState.cancelled) {
      _message = '$_message（已完成 $_completed/$_total）';
    }
    notifyListeners();
  }

  /// 已有同步在跑：明确返回「忙碌」，不伪装成本次同步的结果。
  CloudSyncStatus _busyStatus() {
    _log('同步已在进行中，本次请求未执行');
    notifyListeners();
    return CloudSyncStatus(
      state: CloudSyncState.busy,
      message: '同步已在进行中，请稍候再试',
      total: _total,
      completed: _completed,
      uploaded: _uploaded,
      downloaded: _downloaded,
      conflicts: _conflicts,
      failed: _failed,
      logs: logs,
      matched: _matched,
      truncated: _truncated,
    );
  }

  /// 未实际执行同步就返回（不计入失败次数），供调用方据此提示用户。
  CloudSyncStatus _notice(String message) {
    _state = CloudSyncState.idle;
    _total = 0;
    _completed = 0;
    _uploaded = 0;
    _downloaded = 0;
    _conflicts = 0;
    _failed = 0;
    _matched = 0;
    _truncated = 0;
    _message = message;
    _currentFile = '';
    notifyListeners();
    return status;
  }

  CloudSyncStatus _failFast(String message) {
    _state = CloudSyncState.failed;
    _total = 0;
    _completed = 0;
    _uploaded = 0;
    _downloaded = 0;
    _conflicts = 0;
    _failed = 1;
    _matched = 0;
    _truncated = 0;
    _message = message;
    _currentFile = '';
    _logs.clear();
    _logs.add(CloudSyncLog(message, failed: true));
    notifyListeners();
    return status;
  }

  /// 明文 HTTP 地址在每次同步开始时提示一次。
  void _warnIfInsecure(WebDavService client) {
    final warning = WebDavService.insecureWarning(client.baseUrl);
    if (warning != null) _log('安全提示：$warning', failed: true);
  }
}

/// 从备份恢复的结果。
class CloudRestoreResult {
  const CloudRestoreResult({
    required this.count,
    this.snapshotPath,
    this.error,
  });

  /// 实际恢复的文件数。
  final int count;

  /// 覆盖前自动生成的本机快照目录；不为空时可以「撤销恢复」。
  final String? snapshotPath;

  /// 失败原因；为空表示成功。
  final String? error;

  bool get hasUndo => snapshotPath != null;
}

class _LocalFile {
  final File file;
  final int modifiedMs;
  final int size;

  /// 本次同步内缓存的 MD5：同一文件只会读一次。
  String? hash;

  _LocalFile({
    required this.file,
    required this.modifiedMs,
    required this.size,
    this.hash,
  });
}

/// 本地扫描结果。
class _LocalScan {
  final Map<String, _LocalFile> files;

  /// 是否因单目录文件数上限被截断。
  final bool truncated;

  const _LocalScan({required this.files, this.truncated = false});
}

/// 云端 manifest 及其 ETag（条件写入时使用）。
class _ManifestLoad {
  final RemoteManifest manifest;
  final String? etag;

  const _ManifestLoad({required this.manifest, this.etag});
}

/// 单目录同步过程中的可变状态。
class _SyncRun {
  final WebDavService client;
  final CloudSaveFolder folder;
  final String remoteBase;
  final SyncMode mode;
  final ConflictPolicy policy;
  final CancellationToken? token;

  /// 本地文件表：下载后会就地更新，收尾时无需再扫一次目录。
  final Map<String, _LocalFile> localFiles;

  /// 云端文件表：上传/移动后同样就地更新。
  final Map<String, WebDavEntry> remoteFiles;

  /// 待写回的云端 manifest 记录。
  final Map<String, RemoteFileRecord> manifestFiles;

  final String? manifestEtag;
  final int manifestVersion;

  /// 本次是否扫描了整个目录。只有全量扫描才能安全地裁掉清单里的旧记录。
  final bool fullScan;

  /// 已确保存在的云端子目录，避免每个文件都发一次 MKCOL。
  final Set<String> createdRemoteDirs = <String>{};

  _SyncRun({
    required this.client,
    required this.folder,
    required this.remoteBase,
    required this.mode,
    required this.policy,
    required this.token,
    required this.localFiles,
    required this.remoteFiles,
    required this.manifestFiles,
    required this.manifestEtag,
    required this.manifestVersion,
    this.fullScan = true,
  });

  String remotePath(String relative) =>
      CloudSaveService._joinRemote(remoteBase, relative);
}

/// 一次同步的备份批次：同一次同步中被覆盖的本地文件共享一个时间戳目录。
class _BackupBatch {
  String? dirPath;

  /// 本批次已备份的相对路径。
  final List<String> files = <String>[];
}