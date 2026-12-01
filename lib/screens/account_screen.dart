import 'package:flutter/material.dart';

import '../models/play_stats.dart';
import '../services/account_service.dart';
import '../services/preferences_service.dart';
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
    var host = url;
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) host = uri.host;
    if (!mounted) return;
    setState(() {
      _username = username;
      _lastBackupMs = lastBackup;
      _serverHost = host;
      _loading = false;
      if (username != null) _usernameCtrl.text = username;
    });
    if (username != null && username.isNotEmpty) {
      await _refreshCloud(silent: true);
    }
  }

  Future<void> _signIn() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      await AccountService.signIn(
        _usernameCtrl.text,
        _passwordCtrl.text,
      );
      if (!mounted) return;
      AppToast.show(context, '登录成功', icon: Icons.check_circle_outline);
      await _load();
    } on WebDavException catch (e) {
      if (mounted) {
        AppToast.show(context, e.message, icon: Icons.error_outline,
            color: AppTheme.danger);
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(context, '登录失败：$e',
            icon: Icons.error_outline, color: AppTheme.danger);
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
        AppToast.show(context, e.message,
            icon: Icons.error_outline, color: AppTheme.danger);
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
        AppToast.show(context, e.message,
            icon: Icons.error_outline, color: AppTheme.danger);
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(context, '备份失败：$e',
            icon: Icons.error_outline, color: AppTheme.danger);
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
        AppToast.show(context, e.message,
            icon: Icons.error_outline, color: AppTheme.danger);
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(context, '恢复失败：$e',
            icon: Icons.error_outline, color: AppTheme.danger);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    await AccountService.signOut();
    if (!mounted) return;
    setState(() {
      _username = null;
      _cloud = null;
      _lastBackupMs = null;
      _passwordCtrl.clear();
      _busy = false;
    });
    AppToast.show(context, '已退出账号', icon: Icons.logout);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('账号')),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: _loading
              ? const Center(child: GlassLoader(message: '正在读取账号信息…'))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  children: [
                    if (_username == null) _loginCard() else _accountCard(),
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
              Text('登录账号',
                  style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '使用 WebDAV 账号密码登录，账户数据保存在云端 RetroEngine/accounts 文件夹。\n'
            '账号凭据与云存档同步的 WebDAV 账号相互独立：登录或退出账号不会修改云存档配置。',
            style: TextStyle(
                color: AppTheme.textSecondary, fontSize: 11.5, height: 1.5),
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
                border: Border.all(color: AppTheme.warning.withValues(alpha: 0.3)),
              ),
              child: Text(
                '尚未配置 WebDAV 服务器地址，请先在「云存档」页填写服务器地址。',
                style: TextStyle(
                    color: AppTheme.warning, fontSize: 11.5, height: 1.5),
              ),
            ),
          ] else ...[
            const SizedBox(height: 10),
            Text('服务器：$_serverHost',
                style: TextStyle(
                    color: AppTheme.textSecondary, fontSize: 11)),
          ],
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: _busy ? null : _signIn,
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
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
                child: Icon(Icons.person_rounded,
                    size: 22, color: AppTheme.accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_username ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                      _lastBackupMs == null
                          ? '尚未备份到云端'
                          : '最近备份：${_formatTime(DateTime.fromMillisecondsSinceEpoch(_lastBackupMs!))}',
                      style: TextStyle(
                          color: AppTheme.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: AppTheme.border),
          const SizedBox(height: 12),
          _cloudRow('云端游戏', cloud == null ? '—' : '${cloud.gameCount} 款'),
          const SizedBox(height: 7),
          _cloudRow(
              '已通关', cloud == null ? '—' : '${cloud.completedCount} 款'),
          const SizedBox(height: 7),
          _cloudRow(
            '云端总时长',
            cloud == null
                ? '—'
                : PlayTimeFormat.format(cloud.totalSeconds),
          ),
          if (cloud?.updatedAt != null) ...[
            const SizedBox(height: 7),
            _cloudRow('云端更新', _formatTime(cloud!.updatedAt!)),
          ],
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
                child: Text('退出登录',
                    style: TextStyle(color: AppTheme.danger)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _cloudRow(String label, String value) {
    return Row(
      children: [
        Text(label,
            style: TextStyle(
                color: AppTheme.textSecondary, fontSize: 12)),
        const Spacer(),
        Flexible(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  Widget _infoCard() {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('账户数据包含',
              style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          Text(
            '· 所有游戏的游玩历史与累计游玩时长\n'
            '· 启动次数、最近游玩时间\n'
            '· 已通关的游戏与通关日期\n\n'
            '数据保存在 WebDAV 的 accounts/<用户名>/account.json 中，'
            '可在多台设备之间备份与恢复。',
            style: TextStyle(
                color: AppTheme.textSecondary, fontSize: 11.5, height: 1.7),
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
