import 'dart:async';

import 'package:flutter/material.dart';

import '../models/device_info.dart';
import '../models/play_stats.dart';
import '../models/profile_sync.dart';
import '../services/account_service.dart';
import '../services/device_service.dart';
import '../services/preferences_service.dart';
import '../services/profile_sync_service.dart';
import '../services/webdav_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';

/// 账号页：使用 WebDAV 账号密码登录，备份 / 恢复账号游玩数据。
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final TextEditingController _usernameCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();

  String? _username;
  int? _lastBackupMs;
  String _serverHost = '';
  AccountSnapshot? _cloud;
  bool _loading = true;
  bool _busy = false;

  // 设置同步相关
  Set<SyncScope> _scopes = defaultSyncScopes;
  ProfileCompare? _compare;
  List<DeviceRecord> _devices = const <DeviceRecord>[];
  List<ProfileConflict> _conflicts = const <ProfileConflict>[];
  DeviceRecord? _localDevice;
  DateTime? _lastSyncAt;
  bool _syncBusy = false;
  bool _autoSync = true;
  bool _wifiOnly = false;
  bool _hasLocalChanges = false;
  bool _showDiff = false;
  bool _showReport = false;
  ProfileSyncReport? _report;
  bool _cloudSavePasswordKept = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final username = await PreferencesService.accountUsername;
    final lastBackup = await PreferencesService.accountLastBackupMs;
    final url = (await PreferencesService.webdavUrl).trim();
    final scopes = await ProfileSyncService.instance.loadScopes();
    final lastSync = await ProfileSyncService.instance.lastSyncAt();
    final conflicts = await ProfileSyncService.instance.conflicts();
    final localDevice = await DeviceService.instance.current();
    final autoSync = await PreferencesService.profileAutoSync;
    final wifiOnly = await PreferencesService.profileWifiOnly;
    final report = await ProfileSyncService.instance.loadLastReport();
    final dirty = await ProfileSyncService.instance.isDirty(scopes: scopes);
    // 账号会话与 WebDAV 传输配置解耦：这里只读取状态，不做任何写操作。
    final cloudSavePassword = (await PreferencesService.webdavPassword).trim();
    var host = url;
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) host = uri.host;
    if (!mounted) return;
    setState(() {
      _username = username;
      _lastBackupMs = lastBackup;
      _serverHost = host;
      _scopes = scopes;
      _lastSyncAt = lastSync;
      _conflicts = conflicts;
      _localDevice = localDevice;
      _autoSync = autoSync;
      _wifiOnly = wifiOnly;
      _report = report;
      _hasLocalChanges = dirty;
      _cloudSavePasswordKept = cloudSavePassword.isNotEmpty;
      _loading = false;
      if (username != null) _usernameCtrl.text = username;
    });
    if (username != null && username.isNotEmpty) {
      await _refreshCloud(silent: true);
      await _refreshSync(silent: true);
    }
  }

  /// 读取云端设置对比、设备列表。
  Future<void> _refreshSync({bool silent = false}) async {
    final username = _username;
    if (username == null || username.isEmpty) return;
    try {
      final compare = await ProfileSyncService.instance.compare();
      final client = await AccountService.accountClient();
      List<DeviceRecord> devices;
      try {
        final registry = await DeviceService.instance.load(client, username);
        devices = registry.sorted;
      } finally {
        client.close();
      }
      final conflicts = await ProfileSyncService.instance.conflicts();
      final lastSync = await ProfileSyncService.instance.lastSyncAt();
      final report = await ProfileSyncService.instance.loadLastReport();
      final dirty = await ProfileSyncService.instance.isDirty(scopes: _scopes);
      if (!mounted) return;
      setState(() {
        _compare = compare;
        _devices = devices;
        _conflicts = conflicts;
        _lastSyncAt = lastSync;
        _report = report;
        _hasLocalChanges = dirty;
      });
    } on WebDavException catch (e) {
      if (!silent && mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (_) {
      // 离线时保留已有数据。
    }
  }

  Future<void> _signIn() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      await AccountService.signIn(_usernameCtrl.text, _passwordCtrl.text);
      if (!mounted) return;
      AppToast.show(context, '登录成功', icon: Icons.check_circle_outline);
      // 登录后先拉取云端并合并一次，保证两端收敛；
      // 失败不阻塞登录（离线时仍可继续使用本机设置）。
      await ProfileSyncService.instance.syncAfterSignIn();
      await _load();
    } on WebDavException catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          '登录失败：$e',
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshCloud({bool silent = false}) async {
    try {
      final snapshot = await AccountService.fetch();
      if (!mounted) return;
      setState(() => _cloud = snapshot);
    } on WebDavException catch (e) {
      if (!silent && mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (_) {
      // 离线时静默失败，保留本地状态。
    }
  }

  Future<void> _backup() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final snapshot = await AccountService.backup();
      if (!mounted) return;
      setState(() {
        _cloud = snapshot;
        _lastBackupMs = snapshot.updatedAt?.millisecondsSinceEpoch;
      });
      AppToast.show(
        context,
        '已备份 ${snapshot.gameCount} 款游戏的游玩数据',
        icon: Icons.cloud_upload_outlined,
      );
    } on WebDavException catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          '备份失败：$e',
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('从云端恢复'),
        content: const Text(
          '将把云端账户数据合并到本机：\n'
          '· 保留更长的游玩时长与更多启动次数\n'
          '· 保留已有的通关记录\n'
          '本机已有的游戏记录不会被删除。',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final changed = await AccountService.restore();
      if (!mounted) return;
      AppToast.show(
        context,
        changed > 0 ? '已恢复并合并 $changed 款游戏记录' : '云端数据与本地一致',
        icon: Icons.cloud_download_outlined,
      );
    } on WebDavException catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          '恢复失败：$e',
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    // 只清理账号会话；云存档的服务器地址 / 用户名 / 密码保持不动。
    await AccountService.signOut();
    if (!mounted) return;
    setState(() {
      _username = null;
      _cloud = null;
      _lastBackupMs = null;
      _syncBusy = false;
      // 账号相关的对比 / 设备 / 冲突数据只属于当前账号，退出后一并清空。
      _compare = null;
      _devices = const <DeviceRecord>[];
      _conflicts = const <ProfileConflict>[];
      _lastSyncAt = null;
      _passwordCtrl.clear();
      _busy = false;
    });
    AppToast.show(context, '已退出账号，云存档配置仍保留', icon: Icons.logout);
  }

  /// 手动删除云端账号数据：两次确认后清空 accounts/<用户名>/ 目录。
  Future<void> _deleteCloudData() async {
    if (_busy) return;
    final folder = AccountService.folderFor(_username ?? '');
    final first = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除账号云端数据？'),
        content: Text(
          '将删除云端「$folder」目录下的全部数据，包括账户备份与设备列表，'
          '所有设备都将无法再读取这些内容。\n\n'
          '本地游玩记录不会被删除；如需保留，请先执行一次「备份」。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12.5,
            height: 1.6,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('继续', style: TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (first != true || !mounted) return;

    final second = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('再次确认删除？'),
        content: Text(
          '此操作无法撤销。删除后云端账号数据将为空，可重新执行「备份」上传。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12.5,
            height: 1.6,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              '删除',
              style: TextStyle(
                color: AppTheme.danger,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (second != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await AccountService.deleteCloudData();
      if (!mounted) return;
      setState(() {
        _cloud = null;
        _lastBackupMs = null;
        _devices = const <DeviceRecord>[];
        _conflicts = const <ProfileConflict>[];
      });
      AppToast.show(
        context,
        '已删除账号云端数据',
        icon: Icons.delete_forever_outlined,
        color: AppTheme.danger,
      );
    } on WebDavException catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          '删除失败：$e',
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // 设置同步
  // ---------------------------------------------------------------------------

  Future<void> _toggleScope(SyncScope scope, bool selected) async {
    final next = <SyncScope>{..._scopes};
    if (selected) {
      next.add(scope);
    } else {
      next.remove(scope);
    }
    // 至少保留一项，避免用户把同步范围清空后同步按钮失效却不知道原因。
    if (next.isEmpty) {
      AppToast.show(context, '请至少保留一个同步范围', icon: Icons.info_outline);
      return;
    }
    setState(() => _scopes = next);
    await ProfileSyncService.instance.saveScopes(next);
  }

  Future<void> _runSync(SyncDirection direction) async {
    if (_syncBusy) return;
    if (direction != SyncDirection.merge) {
      final detail = direction == SyncDirection.pushLocal
          ? '云端已同步的 ${_scopes.length} 项设置会被本机内容覆盖。'
          : '本机的 ${_scopes.length} 项设置会被云端内容覆盖。';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(direction.label),
          content: Text(
            '$detail\n\n仅影响已勾选的同步范围，云存档文件不受影响。',
            style: const TextStyle(fontSize: 13, height: 1.6),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(direction.label),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _syncBusy = true);
    try {
      final result = await ProfileSyncService.instance.sync(
        direction,
        scopes: _scopes,
      );
      if (!mounted) return;
      AppToast.show(
        context,
        result.hasConflicts
            ? '${result.message}，${result.conflicts.length} 条差异已记录'
            : result.message,
        icon: Icons.sync,
      );
      await _refreshSync(silent: true);
      await _refreshCloud(silent: true);
    } on WebDavException catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          e.message,
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          '同步失败：$e',
          icon: Icons.error_outline,
          color: AppTheme.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _syncBusy = false);
    }
  }

  Future<void> _renameDevice() async {
    final local = _localDevice;
    if (local == null) return;
    final controller = TextEditingController(text: local.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('设备名称'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: '例如：客厅平板'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final record = await DeviceService.instance.rename(name);
    if (!mounted) return;
    setState(() => _localDevice = record);
    AppToast.show(context, '设备名已更新', icon: Icons.edit_outlined);
    // 名称会随下一次同步上传；这里顺手推一次，列表立刻可见。
    try {
      final client = await AccountService.accountClient();
      try {
        final registry = await DeviceService.instance.publish(
          client,
          _username ?? '',
        );
        if (!mounted) return;
        setState(() => _devices = registry.sorted);
      } finally {
        client.close();
      }
    } catch (_) {
      // 网络不可用时改名只保留在本机。
    }
  }

  Future<void> _setAutoSync(bool value) async {
    setState(() => _autoSync = value);
    await PreferencesService.setProfileAutoSync(value);
    if (value) {
      // 打开后立刻补一次，避免之前关掉自动同步时留下的改动一直挂着。
      unawaited(ProfileSyncService.instance.flush(reason: 'auto'));
    }
  }

  Future<void> _setWifiOnly(bool value) async {
    setState(() => _wifiOnly = value);
    await PreferencesService.setProfileWifiOnly(value);
  }

  Future<void> _clearConflicts() async {
    await ProfileSyncService.instance.clearConflicts();
    if (!mounted) return;
    setState(() => _conflicts = const <ProfileConflict>[]);
    AppToast.show(context, '已清空冲突记录', icon: Icons.delete_outline);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('账号'),
        actions: [
          IconButton(
            tooltip: '刷新云端状态',
            onPressed: _loading || _syncBusy
                ? null
                : () async {
                    await _refreshCloud(silent: true);
                    await _refreshSync();
                  },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: _loading
              ? const Center(child: GlassLoader(message: '正在读取账号信息…'))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  children: [
                    if (_username == null)
                      _loginCard()
                    else ...[
                      _accountCard(),
                      const SizedBox(height: 16),
                      _syncCard(),
                      const SizedBox(height: 16),
                      _devicesCard(),
                      if (_conflicts.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        _conflictsCard(),
                      ],
                    ],
                    const SizedBox(height: 16),
                    _infoCard(),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _loginCard() {
    return GlassCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.person_outline, size: 20, color: AppTheme.accent),
              SizedBox(width: 8),
              Text(
                '登录账号',
                  style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '使用 WebDAV 账号密码登录，账户数据保存在云端 RetroEngine/accounts 文件夹。\n'
            '账号凭据与云存档同步的 WebDAV 账号相互独立：登录或退出账号不会修改云存档配置。',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _usernameCtrl,
            enabled: !_busy,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '用户名',
              prefixIcon: Icon(Icons.badge_outlined, size: 18),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordCtrl,
            enabled: !_busy,
            obscureText: true,
            onSubmitted: (_) => _signIn(),
            decoration: const InputDecoration(
              labelText: '密码',
              prefixIcon: Icon(Icons.lock_outline, size: 18),
            ),
          ),
          if (_serverHost.isEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.warning.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppTheme.warning.withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                '尚未配置 WebDAV 服务器地址，请先在「云存档」页填写服务器地址。',
                style: TextStyle(
                  color: AppTheme.warning,
                  fontSize: 11.5,
                  height: 1.5,
                ),
              ),
            ),
          ] else ...[
            const SizedBox(height: 10),
            Text(
              '服务器：$_serverHost',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
          ],
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: _busy ? null : _signIn,
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.login, size: 18),
            label: Text(_busy ? '正在登录…' : '登录'),
          ),
        ],
      ),
    );
  }

  Widget _accountCard() {
    final cloud = _cloud;
    return GlassCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.person_rounded,
                  size: 22,
                  color: AppTheme.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _username ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _lastBackupMs == null
                          ? '尚未备份到云端'
                          : '最近备份：${_formatTime(DateTime.fromMillisecondsSinceEpoch(_lastBackupMs!))}',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: AppTheme.border),
          const SizedBox(height: 12),
          Wrap(
            spacing: 26,
            runSpacing: 10,
            children: [
              _cloudStat(
                '云端游戏',
                cloud == null ? '—' : '${cloud.gameCount} 款',
              ),
              _cloudStat(
                '已通关',
                cloud == null ? '—' : '${cloud.completedCount} 款',
              ),
              _cloudStat(
                '云端总时长',
                cloud == null ? '—' : PlayTimeFormat.format(cloud.totalSeconds),
              ),
              if (cloud?.updatedAt != null)
                _cloudStat('云端更新', _formatTime(cloud!.updatedAt!)),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.subtleFill,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.border),
            ),
            child: Row(
              children: [
                Icon(
                  _cloudSavePasswordKept
                      ? Icons.check_circle_outline
                      : Icons.info_outline,
                  size: 14,
                  color: _cloudSavePasswordKept
                      ? AppTheme.success
                      : AppTheme.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _cloudSavePasswordKept
                        ? '云存档密码已单独保存：退出账号不会清空，云存档同步不受影响。'
                        : '云存档尚未配置独立密码，可在「云存档」页填写（与账号密码互不影响）。',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 10.5,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _backup,
                  icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                  label: const Text('备份'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _restore,
                  icon: const Icon(Icons.cloud_download_outlined, size: 17),
                  label: const Text('恢复'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton.icon(
                onPressed: _busy ? null : () => _refreshCloud(),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('刷新云端'),
              ),
              const Spacer(),
              TextButton(
                onPressed: _busy ? null : _signOut,
                child: Text('退出登录', style: TextStyle(color: AppTheme.danger)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _deleteCloudData,
              icon: Icon(
                Icons.delete_forever_outlined,
                size: 16,
                color: AppTheme.danger,
              ),
              label: Text(
                '删除账号云端数据',
                style: TextStyle(color: AppTheme.danger, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 统计项：标题在上、数值在下，两者左对齐。
  ///
  /// 之前标题与数值同一行，标题字数不同（「已通关」对「云端总时长」）会把
  /// 后面的数值挤到不同位置；改成上下两行后既对齐，也不会随字号放大而溢出。
  Widget _cloudStat(String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  // -----------------------------------------------------------------------------
  // 设置同步卡片
  // -----------------------------------------------------------------------------

  Widget _syncCard() {
    final compare = _compare;
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.sync_alt, size: 18, color: AppTheme.accent),
              const SizedBox(width: 8),
              Text(
                '设置同步',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Text(
                _lastSyncAt == null
                    ? '尚未同步'
                    : '上次 ${_formatTime(_lastSyncAt!)}',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '收藏、分类显隐、界面设置、模拟器配置会随账号同步到其它设备。'
            '同步范围之外的设置保持不变。',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [for (final scope in SyncScope.values) _scopeChip(scope)],
          ),
          const SizedBox(height: 8),
          _autoSyncOptions(),
          _diffPreview(compare),
          const SizedBox(height: 10),
          _directionTile(
            title: '本机',
            icon: Icons.phone_android,
            payload: compare?.local,
            timeLabel: '刚刚同步',
            diffCount: compare == null
                ? 0
                : _scopes.where(compare.differingScopes.contains).length,
            isRemote: false,
            onChoose: _syncBusy
                ? null
                : () => _runSync(SyncDirection.pushLocal),
          ),
          const SizedBox(height: 10),
          _directionTile(
            title: '云端',
            icon: Icons.cloud_outlined,
            payload: compare?.remote,
            timeLabel: compare?.remote?.updatedAt == null
                ? '暂无云端设置'
                : _formatTime(compare!.remote!.updatedAt),
            diffCount: compare == null
                ? 0
                : _scopes.where(compare.differingScopes.contains).length,
            isRemote: true,
            onChoose: _syncBusy || compare?.remote == null
                ? null
                : () => _runSync(SyncDirection.pullRemote),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: _syncBusy
                    ? null
                    : () => _runSync(SyncDirection.merge),
                icon: const Icon(Icons.merge_type, size: 16),
                label: const Text('智能合并'),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _syncBusy ? null : () => _refreshSync(),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('刷新对比'),
              ),
            ],
          ),
          _reportSection(),
          if (_syncBusy) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              minHeight: 2,
              backgroundColor: AppTheme.border,
              color: AppTheme.accent,
            ),
          ],
        ],
      ),
    );
  }

  /// 自动同步开关：改动后自动合并，避免每台设备都靠手动点同步。
  Widget _autoSyncOptions() {
    return Column(
      children: [
        SwitchListTile.adaptive(
          value: _autoSync,
          onChanged: _syncBusy ? null : _setAutoSync,
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            '自动同步',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            _hasLocalChanges ? '存在尚未上传的本机改动' : '改动后约 4 秒自动合并到云端',
            style: TextStyle(
              color: _hasLocalChanges ? AppTheme.warning : AppTheme.textSecondary,
              fontSize: 10.5,
            ),
          ),
        ),
        if (_autoSync)
          SwitchListTile.adaptive(
            value: _wifiOnly,
            onChanged: _syncBusy ? null : _setWifiOnly,
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              '仅在 Wi-Fi 下自动同步',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              '关闭后使用蜂窝网络也会自动同步',
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 10.5,
              ),
            ),
          ),
      ],
    );
  }

  /// 合并前差异预览：让「智能合并」不再是黑盒。
  Widget _diffPreview(ProfileCompare? compare) {
    if (compare == null || compare.remote == null) {
      return const SizedBox.shrink();
    }
    final items = compare.diffItems(_scopes);
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 2),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, size: 14, color: AppTheme.success),
            const SizedBox(width: 6),
            Text(
              '已选范围内本机与云端一致',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
          ],
        ),
      );
    }
    final visible = _showDiff ? items : items.take(3).toList();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _showDiff = !_showDiff),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.difference_outlined, size: 14, color: AppTheme.accent),
                  const SizedBox(width: 6),
                  Text(
                    '合并前有 ${items.length} 处差异',
                    style: TextStyle(
                      color: AppTheme.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Icon(
                    _showDiff ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: AppTheme.accent,
                  ),
                ],
              ),
            ),
          ),
          for (final item in visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                '· ${item.line}',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 10.5,
                  height: 1.4,
                ),
              ),
            ),
          if (!_showDiff && items.length > 3)
            Text(
              '还有 ${items.length - 3} 处，点击展开',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 10.5),
            ),
        ],
      ),
    );
  }

  /// 上次同步报告：谁触发、改了哪些内容、冲突如何解决。
  Widget _reportSection() {
    final report = _report;
    if (report == null) return const SizedBox.shrink();
    final details = <String>[
      ...report.changes.map((item) => item.compactLine),
      ...report.conflicts.map(
        (item) => '${item.key}：${item.localValue} / ${item.remoteValue}（${_resolutionLabel(item.resolution)}）',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(height: 18, color: AppTheme.border),
        Row(
          children: [
            Icon(Icons.history, size: 14, color: AppTheme.textSecondary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '上次同步 ${_formatTime(report.at)} · ${report.reasonLabel}',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 11,
                ),
              ),
            ),
            if (details.isNotEmpty)
              GestureDetector(
                onTap: () => setState(() => _showReport = !_showReport),
                child: Text(
                  _showReport ? '收起' : '详情',
                  style: TextStyle(color: AppTheme.accent, fontSize: 11),
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          report.summary,
          style: TextStyle(
            color: report.success ? AppTheme.textSecondary : AppTheme.danger,
            fontSize: 10.5,
            height: 1.4,
          ),
        ),
        if (_showReport)
          for (final line in details)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                '· $line',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 10.5,
                  height: 1.4,
                ),
              ),
            ),
      ],
    );
  }

  String _resolutionLabel(String resolution) {
    switch (resolution) {
      case 'union':
        return '两端合并';
      case 'kept_local':
        return '保留本机';
      case 'kept_remote':
        return '保留云端';
      default:
        return resolution;
    }
  }

  Widget _scopeChip(SyncScope scope) {
    final selected = _scopes.contains(scope);
    return FilterChip(
      selected: selected,
      onSelected: _syncBusy ? null : (value) => _toggleScope(scope, value),
      label: Text(
        scope.label,
        style: TextStyle(
          fontSize: 11.5,
          color: selected ? AppTheme.onAccent : AppTheme.textSecondary,
        ),
      ),
      selectedColor: AppTheme.accent,
      backgroundColor: AppTheme.subtleFill,
      side: BorderSide(color: selected ? AppTheme.accent : AppTheme.border),
      visualDensity: VisualDensity.compact,
      showCheckmark: false,
    );
  }

  /// 「以本机为准 / 以云端为准」的可视化选择项。
  Widget _directionTile({
    required String title,
    required IconData icon,
    required ProfilePayload? payload,
    required String timeLabel,
    required int diffCount,
    required bool isRemote,
    required VoidCallback? onChoose,
  }) {
    final enabled = onChoose != null;
    final differs = diffCount > 0;
    final highlight = differs && !isRemote
        ? AppTheme.warning
        : differs
        ? AppTheme.accent
        : AppTheme.success;
    final scopes = _scopes.toList()..sort((a, b) => a.index.compareTo(b.index));
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: differs ? highlight.withValues(alpha: 0.45) : AppTheme.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppTheme.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 17, color: AppTheme.accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (payload == null)
                      Text(
                        '无数据',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 10.5,
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: highlight.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          differs ? '$diffCount 项不同' : '已一致',
                          style: TextStyle(color: highlight, fontSize: 10),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  timeLabel,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
                if (payload != null) ...[
                  const SizedBox(height: 6),
                  for (final scope in scopes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${scope.label}：${payload.summaryFor(scope)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 10.5,
                              ),
                            ),
                          ),
                          if (_compare?.differs(scope) == true)
                            Icon(
                              Icons.circle,
                              size: 5,
                              color: AppTheme.warning,
                            ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 4),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: enabled ? onChoose : null,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  isRemote ? '用云端' : '用本机',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _devicesCard() {
    final local = _localDevice;
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.devices_outlined, size: 18, color: AppTheme.accent),
              const SizedBox(width: 8),
              Text(
                '已同步设备',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (local != null)
                TextButton(
                  onPressed: _renameDevice,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('重命名本机', style: TextStyle(fontSize: 11.5)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (_devices.isEmpty)
            Text(
              '还没有其它设备的同步记录。在第二台设备登录同一账号并同步后，'
              '这里会显示设备列表与最后同步时间。',
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 11.5,
                height: 1.5,
              ),
            )
          else
            for (final device in _devices)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Icon(
                      device.platform == 'ios'
                          ? Icons.phone_iphone
                          : Icons.phone_android,
                      size: 16,
                      color: AppTheme.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  device.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (device.id == local?.id) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.accent.withValues(
                                      alpha: 0.14,
                                    ),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    '本机',
                                    style: TextStyle(
                                      color: AppTheme.accent,
                                      fontSize: 9.5,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          Text(
                            device.lastSyncMs <= 0
                                ? '从未同步'
                                : '最后同步：${_formatTime(DateTime.fromMillisecondsSinceEpoch(device.lastSyncMs))}'
                                    '${device.appVersion.isEmpty ? "" : " · v${device.appVersion}"}',
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (device.id != local?.id)
                      PopupMenuButton<String>(
                        tooltip: '设备操作',
                        icon: Icon(
                          Icons.more_vert,
                          size: 16,
                          color: AppTheme.textSecondary,
                        ),
                        onSelected: (value) {
                          if (value == 'rename') {
                            unawaited(_renameRemoteDevice(device));
                          } else if (value == 'remove') {
                            unawaited(_removeRemoteDevice(device));
                          }
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(value: 'rename', child: Text('重命名')),
                          PopupMenuItem(value: 'remove', child: Text('移除设备')),
                        ],
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  /// 重命名云端设备记录（任意设备）。
  Future<void> _renameRemoteDevice(DeviceRecord device) async {
    final controller = TextEditingController(text: device.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名设备'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 24,
          decoration: const InputDecoration(labelText: '设备名称'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == device.name) return;
    final client = await AccountService.accountClient();
    try {
      final registry = await DeviceService.instance.renameRemote(
        client,
        _username ?? '',
        device.id,
        trimmed,
      );
      if (!mounted) return;
      setState(() => _devices = registry.sorted);
      AppToast.show(
        context,
        '设备名称已更新',
        icon: Icons.drive_file_rename_outline,
      );
    } on WebDavException catch (e) {
      if (!mounted) return;
      AppToast.show(context, e.message, icon: Icons.error_outline);
    } catch (_) {
      if (!mounted) return;
      AppToast.show(context, '重命名失败，请检查网络', icon: Icons.error_outline);
    } finally {
      client.close();
    }
  }

  /// 移除一台旧设备，并清理它贡献的游玩时长。
  Future<void> _removeRemoteDevice(DeviceRecord device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除设备'),
        content: Text(
          '移除「${device.name}」后，它会从设备列表消失，'
          '该设备贡献的游玩时长也会从统计中扣除。此操作不可撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final scopesBefore = _syncBusy;
    setState(() => _syncBusy = true);
    try {
      final dropped = await ProfileSyncService.instance.forgetDevice(
        device.id,
      );
      if (!mounted) return;
      AppToast.show(
        context,
        dropped > 0 ? '已移除设备并清理 $dropped 条统计' : '已移除设备',
        icon: Icons.delete_outline,
      );
      await _refreshSync();
    } catch (e) {
      if (!mounted) return;
      AppToast.show(context, '移除失败：$e', icon: Icons.error_outline);
    } finally {
      if (mounted) setState(() => _syncBusy = scopesBefore);
    }
  }

  Widget _conflictsCard() {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.rule_folder_outlined,
                size: 18,
                color: AppTheme.warning,
              ),
              const SizedBox(width: 8),
              Text(
                '冲突合并记录',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _clearConflicts,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('清空', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '最近一次智能合并时两端取值不同的条目，以及最终采用了哪一端。',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 8),
          for (final conflict in _conflicts.take(8))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_scopeLabel(conflict.scope)} · ${conflict.key}',
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '本机 ${conflict.localValue.isEmpty ? "—" : conflict.localValue}'
                          ' / 云端 ${conflict.remoteValue.isEmpty ? "—" : conflict.remoteValue}',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      conflict.resolutionLabel,
                      style: TextStyle(color: AppTheme.accent, fontSize: 10),
                    ),
                  ),
                ],
              ),
            ),
          if (_conflicts.length > 8) ...[
            const SizedBox(height: 6),
            Text(
              '另有 ${_conflicts.length - 8} 条更早的记录',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 10.5),
            ),
          ],
        ],
      ),
    );
  }

  String _scopeLabel(String scopeId) =>
      syncScopeFromId(scopeId)?.label ?? scopeId;

  Widget _infoCard() {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '账户数据包含',
              style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: 8),
          Text(
            '· 所有游戏的游玩历史与累计游玩时长\n'
            '· 启动次数、最近游玩时间、已通关的游戏与通关日期\n'
            '· 收藏、分类显隐、界面设置、模拟器配置（按上方的同步范围）\n'
            '· 已同步设备列表与最后同步时间\n\n'
            '游玩数据保存在 accounts/<用户名>/account.json，'
            '设置保存在同一目录的 profile.json，设备列表保存在 devices.json。\n'
            '这些数据与云存档（WebDAV 同步目录）互相独立，退出账号不会清空云存档密码。',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11.5,
              height: 1.7,
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
}
