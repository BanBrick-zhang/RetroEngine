import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/cloud_save.dart';
import '../models/save_snapshot.dart';
import '../services/cloud_save_service.dart';
import '../services/conflict_center.dart';
import '../services/emulator_save_service.dart';
import '../services/library_service.dart';
import '../services/preferences_service.dart';
import '../services/save_archive_service.dart';
import '../services/webdav_service.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_toast.dart';
import '../widgets/info_dialog.dart';
import 'file_browser_screen.dart';

/// 云存档：WebDAV 配置、模拟器存档目录管理、双向同步与备份恢复。
class CloudSaveScreen extends StatefulWidget {
  const CloudSaveScreen({super.key});

  @override
  State<CloudSaveScreen> createState() => _CloudSaveScreenState();
}

class _CloudSaveScreenState extends State<CloudSaveScreen> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _userController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _rootController = TextEditingController();

  final CloudSaveService _service = CloudSaveService.instance;

  List<CloudSaveFolder> _folders = <CloudSaveFolder>[];
  final Map<String, int> _fileCounts = <String, int>{};
  final Map<String, int> _sizes = <String, int>{};

  bool _obscure = true;
  bool _testing = false;
  bool _savingConfig = false;
  bool _detecting = false;
  bool _autoSync = false;
  bool _wifiOnly = true;
  bool _onlyWhenChanged = true;
  bool _notifyResult = true;
  int _pendingConflicts = 0;
  bool _exporting = false;
  ConflictPolicy _policy = ConflictPolicy.keepBoth;
  int _maxBackups = 5;
  int _statsToken = 0;
  Timer? _notifyTimer;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceChanged);
    ConflictCenter.instance.addListener(_onConflictsChanged);
    ConflictCenter.instance.load();
    _loadConfig();
    _reloadFolders(refreshStats: true);
  }

  @override
  void dispose() {
    _notifyTimer?.cancel();
    _service.removeListener(_onServiceChanged);
    ConflictCenter.instance.removeListener(_onConflictsChanged);
    _urlController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _rootController.dispose();
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    if (_notifyTimer?.isActive ?? false) return;
    // 同步时每个文件都会通知一次，限制 UI 刷新频率。
    _notifyTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() {});
    });
  }

  void _onConflictsChanged() {
    if (!mounted) return;
    setState(() => _pendingConflicts = ConflictCenter.instance.pendingCount);
  }

  Future<void> _loadConfig() async {
    final url = await PreferencesService.webdavUrl;
    final user = await PreferencesService.webdavUsername;
    final password = await PreferencesService.webdavPassword;
    final root = await PreferencesService.webdavRoot;
    final auto = await PreferencesService.cloudSaveAutoSync;
    final policyName = await PreferencesService.cloudSaveConflictPolicy;
    final maxBackups = await PreferencesService.cloudSaveMaxBackups;
    final wifiOnly = await PreferencesService.cloudSaveWifiOnly;
    final onlyWhenChanged = await PreferencesService.cloudSaveOnlyWhenChanged;
    final notifyResult = await PreferencesService.cloudSaveNotifyResult;
    if (!mounted) return;
    setState(() {
      _wifiOnly = wifiOnly;
      _onlyWhenChanged = onlyWhenChanged;
      _notifyResult = notifyResult;
      _pendingConflicts = ConflictCenter.instance.pendingCount;
      _urlController.text = url;
      _userController.text = user;
      _passwordController.text = password;
      _rootController.text = root;
      _autoSync = auto;
      _policy = ConflictPolicy.values.firstWhere(
        (value) => value.name == policyName,
        orElse: () => ConflictPolicy.keepBoth,
      );
      _maxBackups = maxBackups;
    });
  }

  Future<void> _reloadFolders({bool refreshStats = false}) async {
    final stored = await PreferencesService.cloudSaveFolders;
    // 旧版本可能把同一目录（/sdcard 与 /storage/emulated/0）存成了两条，
    // 加载时顺手合并，避免同一个存档目录被同步两次。
    final folders = EmulatorSaveService.dedupeFolders(stored);
    if (!mounted) return;
    setState(() => _folders = folders);
    if (folders.length != stored.length) {
      await PreferencesService.setCloudSaveFolders(folders);
    }
    if (refreshStats) _refreshStats();
  }

  Future<void> _refreshStats() async {
    final token = ++_statsToken;
    final folders = List<CloudSaveFolder>.from(_folders);
    for (final folder in folders) {
      final count = await EmulatorSaveService.countFiles(folder);
      final size = await EmulatorSaveService.folderSize(folder);
      if (!mounted || token != _statsToken) return;
      setState(() {
        _fileCounts[folder.id] = count;
        _sizes[folder.id] = size;
      });
    }
  }

  Future<void> _saveConfig() async {
    setState(() => _savingConfig = true);
    final url = _urlController.text.trim();
    final user = _userController.text.trim();
    final root = _rootController.text.trim();
    try {
      await PreferencesService.setWebdavUrl(url);
      await PreferencesService.setWebdavUsername(user);
      // 密码写入 Keystore 保护的加密存储，失败时必须让用户知道没存上。
      await PreferencesService.setWebdavPassword(_passwordController.text);
      await PreferencesService.setWebdavRoot(
        root.isEmpty ? 'RetroEngine' : root,
      );
    } catch (e) {
      debugPrint('[CloudSave] 保存 WebDAV 配置失败：$e');
      if (!mounted) return;
      setState(() => _savingConfig = false);
      AppToast.show(context, '保存失败：设备加密存储不可用');
      return;
    }
    if (!mounted) return;
    setState(() => _savingConfig = false);
    AppToast.show(context, 'WebDAV 配置已保存');
  }

  Future<void> _testConnection() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      AppToast.show(context, '请先填写 WebDAV 服务器地址');
      return;
    }
    setState(() => _testing = true);
    try {
      final ok = await _service.testConnection(
        url: url,
        username: _userController.text.trim(),
        password: _passwordController.text,
        root: _rootController.text.trim().isEmpty
            ? 'RetroEngine'
            : _rootController.text.trim(),
      );
      if (!mounted) return;
      AppToast.show(context, ok ? '连接成功，可以开始同步' : '连接失败，请检查配置');
    } catch (e) {
      if (!mounted) return;
      AppToast.show(context, e is Exception ? e.toString() : '连接失败：$e');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _toggleAutoSync(bool value) async {
    setState(() => _autoSync = value);
    await PreferencesService.setCloudSaveAutoSync(value);
  }

  Future<void> _setPolicy(ConflictPolicy policy) async {
    setState(() => _policy = policy);
    await PreferencesService.setCloudSaveConflictPolicy(policy.name);
  }

  Future<void> _setMaxBackups(int value) async {
    final clamped = value.clamp(0, 20).toInt();
    setState(() => _maxBackups = clamped);
    await PreferencesService.setCloudSaveMaxBackups(clamped);
  }

  Future<void> _detectEmulators() async {
    var granted = await LibraryService.hasStorageAccess();
    if (!granted) {
      await LibraryService.ensureStoragePermission();
      granted = await LibraryService.hasStorageAccess();
    }
    if (!granted) {
      if (mounted) AppToast.show(context, '未获得存储权限，无法扫描模拟器目录');
      return;
    }
    setState(() => _detecting = true);
    try {
      final detected = EmulatorSaveService.detect();
      // 用归一化路径比较：/sdcard/... 与 /storage/emulated/0/... 是同一个目录。
      final existingPaths = _folders
          .map((f) => EmulatorSaveService.canonicalPath(f.localPath))
          .toSet();
      final added = detected
          .where(
            (folder) => !existingPaths.contains(
              EmulatorSaveService.canonicalPath(folder.localPath),
            ),
          )
          .toList();
      if (added.isNotEmpty) {
        final merged = <CloudSaveFolder>[..._folders, ...added];
        await PreferencesService.setCloudSaveFolders(merged);
        if (!mounted) return;
        setState(() => _folders = merged);
        _refreshStats();
      }
      if (!mounted) return;
      AppToast.show(
        context,
        added.isEmpty ? '没有发现新的模拟器存档目录' : '已添加 ${added.length} 个存档目录',
      );
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  Future<void> _addManualFolder() async {
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute<String>(
        builder: (_) => FileBrowserScreen(initialPath: root, title: '选择存档目录'),
      ),
    );
    if (path == null || !mounted) return;
    final folder = EmulatorSaveService.fromManualPath(path);
    if (folder == null) {
      AppToast.show(context, '目录不可访问');
      return;
    }
    if (_folders.any(
      (f) =>
        EmulatorSaveService.canonicalPath(f.localPath) ==
          EmulatorSaveService.canonicalPath(folder.localPath),
    )) {
      AppToast.show(context, '该目录已在同步列表中');
      return;
    }
    final remote = _uniqueRemoteName(folder.remoteName, null);
    final merged = <CloudSaveFolder>[
      ..._folders,
      folder.copyWith(label: p.basename(path), remoteName: remote),
    ];
    await PreferencesService.setCloudSaveFolders(merged);
    if (!mounted) return;
    setState(() => _folders = merged);
    _refreshStats();
    AppToast.show(context, '已添加目录：${p.basename(path)}');
  }

  String _uniqueRemoteName(String desired, String? exceptId) {
    final used = _folders
        .where((f) => f.id != exceptId)
        .map((f) => f.remoteName.toLowerCase())
        .toSet();
    var name = desired;
    var index = 2;
    while (used.contains(name.toLowerCase())) {
      name = '$desired-$index';
      index++;
    }
    return name;
  }

  Future<void> _persistFolders(List<CloudSaveFolder> folders) async {
    setState(() => _folders = folders);
    await PreferencesService.setCloudSaveFolders(folders);
  }

  Future<void> _toggleFolder(CloudSaveFolder folder, bool enabled) async {
    final folders = _folders
        .map((f) => f.id == folder.id ? f.copyWith(enabled: enabled) : f)
        .toList();
    await _persistFolders(folders);
  }

  Future<void> _editFolder(CloudSaveFolder folder) async {
    final labelController = TextEditingController(text: folder.label);
    final remoteController = TextEditingController(text: folder.remoteName);
    final extensionsController = TextEditingController(
      text: folder.extensions.join(', '),
    );
    var includeAll = folder.includeAll;
    var enabled = folder.enabled;
    String? error;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '编辑「${folder.label}」',
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: labelController,
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  decoration: const InputDecoration(labelText: '显示名称'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: remoteController,
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  decoration: const InputDecoration(
                    labelText: '云端目录名',
                    helperText: '仅使用英文、数字与短横线更稳定',
                  ),
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '同步全部文件',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  ),
                  subtitle: Text(
                    '关闭后仅同步下方后缀的文件',
                      style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                  value: includeAll,
                  activeThumbColor: AppTheme.accent,
                  onChanged: (value) =>
                      setDialogState(() => includeAll = value),
                ),
                if (!includeAll)
                  TextField(
                    controller: extensionsController,
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(
                      labelText: '同步后缀',
                      helperText: '逗号分隔，例如 sav, srm, state',
                    ),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '参与同步',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  ),
                  value: enabled,
                  activeThumbColor: AppTheme.accent,
                  onChanged: (value) => setDialogState(() => enabled = value),
                ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(color: AppTheme.danger, fontSize: 12),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                final remote = EmulatorSaveService.sanitizeRemoteName(
                  remoteController.text,
                );
                if (labelController.text.trim().isEmpty || remote.isEmpty) {
                  setDialogState(() => error = '显示名称与云端目录名不能为空');
                  return;
                }
                if (_folders.any(
                  (f) =>
                    f.id != folder.id &&
                      f.remoteName.toLowerCase() == remote.toLowerCase(),
                )) {
                  setDialogState(() => error = '云端目录名已被其他目录使用');
                  return;
                }
                Navigator.of(dialogContext).pop(true);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    final newLabel = labelController.text.trim();
    final newRemote = EmulatorSaveService.sanitizeRemoteName(
      remoteController.text,
    );
    final newExtensions = extensionsController.text
        .split(RegExp(r'[,，\s]+'))
        .map((e) => e.trim().toLowerCase().replaceFirst('.', ''))
        .where((e) => e.isNotEmpty)
        .toList();
    labelController.dispose();
    remoteController.dispose();
    extensionsController.dispose();

    if (saved != true || !mounted) return;
    final folders = _folders
        .map(
          (f) => f.id == folder.id
            ? f.copyWith(
                label: newLabel,
                remoteName: newRemote,
                includeAll: includeAll,
                enabled: enabled,
                extensions: newExtensions.isEmpty
                    ? EmulatorSaveService.commonExtensions
                    : newExtensions,
              )
              : f,
        )
        .toList();
    await _persistFolders(folders);
    _refreshStats();
  }

  Future<void> _deleteFolder(CloudSaveFolder folder) async {
    final confirmed = await confirmDestructive(
      context,
      title: '移除同步目录',
      message:
          '将从同步列表移除「${folder.label}」。\n'
          '本地与云端已有的存档文件不会被删除。',
      confirmLabel: '移除',
    );
    if (!confirmed || !mounted) return;
    final index = _folders.indexWhere((f) => f.id == folder.id);
    final folders = _folders
        .where((f) => f.id != folder.id)
        .toList(growable: false);
    await _persistFolders(folders);
    await _service.forgetFolder(folder.id);
    if (!mounted) return;
    // 只改同步列表、不动文件，因此可以完整还原。
    showUndoBar(
      context,
      message: '已移除「${folder.label}」',
      onUndo: () async {
        final restored = List<CloudSaveFolder>.from(_folders);
        restored.insert(index.clamp(0, restored.length), folder);
        await _persistFolders(restored);
        await _reloadFolders();
      },
    );
  }

  Future<void> _syncFolder(CloudSaveFolder folder) async {
    final result = await _service.syncFolder(folder);
    if (!mounted) return;
    AppToast.show(context, _syncFeedback(result));
    await _reloadFolders();
  }

  /// 同步结果提示：忙碌 / 取消 / 完成要能区分开，避免「点了没反应」。
  String _syncFeedback(CloudSyncStatus result) {
    if (result.busy) return '正在同步中，请稍候再试';
    if (result.message.isNotEmpty) return result.message;
    return result.state.label;
  }

  Future<void> _syncAll() async {
    if (_folders.isEmpty) return;
    final confirmed = await confirmDestructive(
      context,
      title: '全量同步 ${_folders.length} 个目录',
      message:
          '将按修改时间在本地与云端之间双向同步：'
          '较新的一方会覆盖较旧的一方，两端都改动过时按冲突策略处理。\n\n'
          '覆盖本地前会自动备份到应用文档目录，可在目录菜单中恢复。',
      confirmLabel: '开始同步',
    );
    if (!confirmed || !mounted) return;
    final result = await _service.syncAll();
    if (!mounted) return;
    AppToast.show(context, _syncFeedback(result));
    await _reloadFolders();
  }

  /// 存档快照时间线：每次同步/启动前后都会留一条记录，可查看大小、时间、
  /// 来源与是否只针对单个游戏，并一键回滚。
  Future<void> _showSnapshots(CloudSaveFolder folder) async {
    var snapshots = await _service.listSnapshots(folder);
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
                child: Row(
                  children: [
                    Icon(Icons.history, size: 18, color: AppTheme.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '「${folder.label}」存档时间线',
                          style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        final created = await _service.createSnapshot(
                          folder,
                          note: '手动创建',
                        );
                        if (!sheetContext.mounted) return;
                        setSheetState(() {});
                        snapshots = await _service.listSnapshots(folder);
                        if (!sheetContext.mounted) return;
                        setSheetState(() {});
                        if (created == null) {
                          AppToast.show(sheetContext, '暂时没有可备份的存档');
                        }
                      },
                      icon: const Icon(Icons.add_a_photo_outlined, size: 16),
                      label: const Text('快照', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
              if (snapshots.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                  child: Text(
                    '还没有快照。同步或启动游戏前后会自动创建。',
                      style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: snapshots.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final snapshot = snapshots[index];
                      return GlassCard(
                        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                        radius: 12,
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _restoreSnapshot(folder, snapshot);
                        },
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: snapshot.isAuto
                                              ? AppTheme.subtleFill
                                              : AppTheme.accent.withValues(
                                                  alpha: 0.14,
                                                ),
                                          borderRadius: BorderRadius.circular(
                                            5,
                                          ),
                                        ),
                                        child: Text(
                                          snapshot.source.label,
                                          style: TextStyle(
                                            color: snapshot.isAuto
                                                ? AppTheme.textSecondary
                                                : AppTheme.accent,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        _formatMillis(snapshot.createdAtMs),
                                        style: TextStyle(
                                          color: AppTheme.textPrimary,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                      if (index == 0) ...[
                                        const SizedBox(width: 6),
                                        Text(
                                          '最新',
                                          style: TextStyle(
                                            color: AppTheme.success,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    [
                                      '${snapshot.fileCount} 个文件',
                                      EmulatorSaveService.formatBytes(
                                        snapshot.sizeBytes,
                                      ),
                                      if (snapshot.gameName != null)
                                        '仅 ${snapshot.gameName}',
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AppTheme.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                                  if (snapshot.note != null &&
                                      snapshot.note!.isNotEmpty)
                                    Text(
                                      snapshot.note!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: AppTheme.textSecondary,
                                        fontSize: 10.5,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '回滚',
                                  style: TextStyle(
                                    color: AppTheme.accent,
                                    fontSize: 12,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '删除该快照',
                                  padding: EdgeInsets.zero,
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 28,
                                  ),
                                  style: IconButton.styleFrom(
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  iconSize: 16,
                                  icon: Icon(
                                    Icons.delete_outline,
                                    color: AppTheme.danger,
                                  ),
                                  onPressed: () async {
                                    final confirmed = await confirmDestructive(
                                      sheetContext,
                                      title: '删除该快照？',
                                      message:
                                          '将删除「${_formatMillis(snapshot.createdAtMs)}」'
                                          '的快照（${snapshot.fileCount} 个文件，'
                                          '${EmulatorSaveService.formatBytes(snapshot.sizeBytes)}）。\n\n'
                                          '本地与云端的现有存档不受影响，'
                                          '但该快照将无法再用于回滚。',
                                      confirmLabel: '删除',
                                    );
                                    if (!confirmed) return;
                                    await _service.deleteSnapshot(snapshot);
                                    if (!sheetContext.mounted) return;
                                    snapshots = await _service.listSnapshots(
                                      folder,
                                    );
                                    if (!sheetContext.mounted) return;
                                    setSheetState(() {});
                                    AppToast.show(sheetContext, '已删除该快照');
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _restoreSnapshot(
    CloudSaveFolder folder,
    SaveSnapshot snapshot,
  ) async {
    final confirmed = await confirmDestructive(
      context,
      title: '回滚到该快照？',
      message:
          '将用「${_formatMillis(snapshot.createdAtMs)}」的快照'
          '（${snapshot.fileCount} 个文件）覆盖「${folder.label}」当前存档。\n\n'
          '回滚前会自动再存一个快照，选错了可以再回滚回来。',
      confirmLabel: '回滚',
    );
    if (!confirmed || !mounted) return;
    final result = await _service.restoreSnapshot(folder, snapshot);
    if (!mounted) return;
    if (result.error != null) {
      AppToast.show(context, '回滚失败：${result.error}');
      return;
    }
    AppToast.show(context, '已回滚 ${result.count} 个文件到「${folder.label}」');
    _refreshStats();
  }

  /// 冲突中心：列出两端都修改过的文件，允许逐个改选处理方式。
  Future<void> _showConflicts() async {
    await ConflictCenter.instance.load(force: true);
    if (!mounted) return;
    final conflicts = ConflictCenter.instance.conflicts;
    if (conflicts.isEmpty) {
      AppToast.show(context, '没有同步冲突记录');
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '同步冲突（${conflicts.length}）',
                        style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '两端都修改过的文件会记录在这里，可随时改选保留哪一端。',
                        style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  itemCount: conflicts.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final conflict = conflicts[index];
                    return GlassCard(
                      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                      radius: 12,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            conflict.relative,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${conflict.folderLabel} · '
                            '本地 ${_formatMillis(conflict.localMs)} '
                            '(${EmulatorSaveService.formatBytes(conflict.localSize)}) · '
                            '云端 ${_formatMillis(conflict.remoteMs)} '
                            '(${EmulatorSaveService.formatBytes(conflict.remoteSize)})',
                            maxLines: 2,
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 10.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                          if (conflict.resolved)
                            Row(
                              children: [
                                Icon(
                                  Icons.check_circle_outline,
                                  size: 14,
                                  color: AppTheme.success,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '已处理：${conflict.resolution!.label}',
                                  style: TextStyle(
                                    color: AppTheme.success,
                                    fontSize: 11,
                                  ),
                                ),
                                const Spacer(),
                                TextButton(
                                  onPressed: () async {
                                    await ConflictCenter.instance.remove(
                                      conflict.id,
                                    );
                                    if (!sheetContext.mounted) return;
                                    setSheetState(() {});
                                  },
                                  child: const Text(
                                    '删除记录',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ],
                            )
                          else
                            Wrap(
                              spacing: 6,
                              children: ConflictResolution.values.map((choice) {
                                return OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    minimumSize: const Size(0, 30),
                                    foregroundColor: AppTheme.textPrimary,
                                    side: BorderSide(color: AppTheme.border),
                                  ),
                                  onPressed: () async {
                                    final result = await _service
                                        .resolveConflict(conflict, choice);
                                    if (!sheetContext.mounted) return;
                                    if (result.error != null) {
                                      AppToast.show(
                                        sheetContext,
                                        '处理失败：${result.error}',
                                      );
                                      return;
                                    }
                                    setSheetState(() {});
                                    AppToast.show(
                                      sheetContext,
                                      '已${choice.label}',
                                    );
                                  },
                                  child: Text(
                                    choice.label,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                );
                              }).toList(),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: () async {
                        await ConflictCenter.instance.clearResolved();
                        if (!sheetContext.mounted) return;
                        setSheetState(() {});
                      },
                      child: const Text('清除已处理'),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () async {
                        await ConflictCenter.instance.clearAll();
                        if (!sheetContext.mounted) return;
                        setSheetState(() {});
                      },
                      child: const Text('清空记录'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 导出全部存档快照为 zip（可选口令加密，加密后扩展名为 .sdbk）。
  Future<void> _exportArchive() async {
    final controller = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '导出存档备份',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '会把所有本地快照打包成一个文件，可保存到网盘或电脑，卸载应用也不丢历史。',
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              decoration: const InputDecoration(
                labelText: '加密口令（可选）',
                helperText: '留空则不加密；设置口令后导入时必须输入',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('导出'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (password == null || !mounted) return;

    setState(() => _exporting = true);
    final result = await SaveArchiveService.export(password: password);
    if (!mounted) return;
    setState(() => _exporting = false);
    if (!result.success) {
      AppToast.show(context, '导出失败：${result.error}');
      return;
    }
    AppToast.show(context, '已导出 ${result.fileCount} 个文件\n${result.path}');
  }

  /// 从导出的备份文件恢复快照历史。
  Future<void> _importArchive() async {
    final exports = await SaveArchiveService.listExports();
    if (!mounted) return;
    // 允许手动输入路径：备份文件常被用户挪到网盘/下载子目录里。
    final pathController = TextEditingController();
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '导入存档备份',
                      style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    exports.isEmpty
                        ? '本机还没有导出过备份。可从设备下载目录选择之前导出的 .zip / .sdbk 文件。'
                        : '选择本机已导出的备份文件；导入前会把现有快照整体改名保留。',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: exports
                    .map(
                      (entity) => ListTile(
                        leading: Icon(
                          Icons.inventory_2_outlined,
                          size: 18,
                          color: AppTheme.textSecondary,
                        ),
                        title: Text(
                          p.basename(entity.path),
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 13,
                          ),
                        ),
                        onTap: () =>
                            Navigator.of(sheetContext).pop(entity.path),
                      ),
                    )
                    .toList(),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                4,
                20,
                16 + MediaQuery.of(sheetContext).viewInsets.bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '导入的文件被覆盖前会自动存快照；如果选了错误文件，可直接删除。',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 10.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: pathController,
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 12,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '或手动填写备份文件路径',
                            hintStyle: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 11,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 10,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: AppTheme.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: AppTheme.border),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () {
                          final path = pathController.text.trim();
                          if (path.isEmpty) return;
                          Navigator.of(sheetContext).pop(path);
                        },
                        child: const Text('导入', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) {
      pathController.dispose();
      return;
    }
    pathController.dispose();

    final controller = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '输入备份口令',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: TextField(
          controller: controller,
          obscureText: true,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: const InputDecoration(
            labelText: '口令',
            helperText: '未加密的备份直接留空即可',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (password == null || !mounted) return;

    final result = await SaveArchiveService.import(chosen, password: password);
    if (!mounted) return;
    if (!result.success) {
      AppToast.show(context, '导入失败：${result.error}');
      return;
    }
    AppToast.show(context, '已导入 ${result.fileCount} 个快照文件');
    await _reloadFolders(refreshStats: true);
  }

  String _formatMillis(int millis) {
    if (millis <= 0) return '未知时间';
    final time = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final status = _service.status;
    final running = status.running;

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('云存档'),
        actions: [
          IconButton(
            tooltip: '立即同步全部目录',
            icon: running
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.accent,
                    ),
                  )
                : const Icon(Icons.sync),
            onPressed: running || _folders.isEmpty ? null : _syncAll,
          ),
          IconButton(
            tooltip: '同步冲突中心',
            icon: Badge(
              isLabelVisible: _pendingConflicts > 0,
              label: Text('$_pendingConflicts'),
              backgroundColor: AppTheme.warning,
              child: const Icon(Icons.merge_type),
            ),
            onPressed: _showConflicts,
          ),
          IconButton(
            tooltip: '同步说明',
            icon: const Icon(Icons.info_outline),
            onPressed: () => showInfoDialog(
              context,
              icon: Icons.cloud_sync_outlined,
              title: 'WebDAV 云存档',
              message:
                  '按修改时间在本地与云端之间双向同步模拟器存档：'
                  '较新的一方覆盖较旧的一方，两端都修改时按冲突策略处理。\n\n'
                  '下载覆盖本地前会自动备份到应用文档目录，可在目录菜单中恢复。'
                  '推荐使用坚果云、Nextcloud 等支持 WebDAV 的服务。',
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 32),
        children: [
          if (running || status.total > 0) ...[
            _statusCard(status),
            const SizedBox(height: 12),
          ],
          _webDavCard(),
          const SizedBox(height: 12),
          _optionsCard(),
          const SizedBox(height: 12),
          _foldersCard(),
          const SizedBox(height: 12),
          _remoteCard(),
          const SizedBox(height: 12),
          _migrationCard(),
        ],
      ),
    );
  }

  /// 备份与迁移：导出/导入快照历史，避免卸载应用后丢失。
  Widget _migrationCard() {
    return _section(
      title: '备份与迁移',
      icon: Icons.inventory_2_outlined,
      children: [
        Text(
          '快照保存在应用私有目录，卸载应用会被清除。导出成 zip 存到网盘或电脑，'
          '换机或重装后导入即可恢复整条时间线。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _exporting ? null : _exportArchive,
                icon: _exporting
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.accent,
                        ),
                      )
                    : const Icon(Icons.upload_file_outlined, size: 16),
                label: const Text('导出备份'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.textPrimary,
                  side: BorderSide(color: AppTheme.border),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _exporting ? null : _importArchive,
                icon: const Icon(Icons.download_outlined, size: 16),
                label: const Text('导入备份'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.textPrimary,
                  side: BorderSide(color: AppTheme.border),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _showConflicts,
            icon: Badge(
              isLabelVisible: _pendingConflicts > 0,
              label: Text('$_pendingConflicts'),
              backgroundColor: AppTheme.warning,
              child: const Icon(Icons.merge_type, size: 16),
            ),
            label: Text(
              _pendingConflicts > 0 ? '冲突中心（$_pendingConflicts 个待处理）' : '冲突中心',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 卡片
  // ---------------------------------------------------------------------------

  Widget _section({
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppTheme.accent),
              const SizedBox(width: 8),
              Text(
                title,
                  style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  /// WebDAV 服务器配置：默认折叠，只在需要修改账号时展开，避免一进页面就
  /// 被四个输入框占满首屏。
  Widget _webDavCard() {
    return GlassExpansionCard(
      // 同步进度卡片会在运行前后插入 / 移除，给卡片固定 key，
      // 避免列表子项整体位移时把展开状态错位到别的卡片上。
      key: const ValueKey('webdav-config'),
      title: 'WebDAV 服务器',
      icon: Icons.dns_outlined,
      // 首个输入框的浮动标签会贴到内容区顶端；展开动画自带裁剪，
      // 顶部不留白就会被标题行「压掉半截」，这里补 8dp。
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      children: [
        TextField(
          controller: _urlController,
          keyboardType: TextInputType.url,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '服务器地址',
            hintText: 'https://dav.jianguoyun.com/dav/',
            prefixIcon: Icon(
              Icons.link,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        // 明文 HTTP 会让账号与存档在网络上裸奔，实时提示而不是等到同步才发现。
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _urlController,
          builder: (context, value, _) {
            final warning = WebDavService.insecureWarning(value.text);
            if (warning == null) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.lock_open_outlined,
                    size: 14,
                    color: AppTheme.warning,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      warning,
                      style: TextStyle(
                        color: AppTheme.warning,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _userController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '账号 / 邮箱',
            prefixIcon: Icon(
              Icons.person_outline,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _passwordController,
          obscureText: _obscure,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '密码 / 应用密码',
            prefixIcon: Icon(
              Icons.lock_outline,
              size: 18,
              color: AppTheme.textSecondary,
            ),
            suffixIcon: IconButton(
              tooltip: _obscure ? '显示密码' : '隐藏密码',
              icon: Icon(
                _obscure
                  ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _rootController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '云端根目录',
            hintText: 'RetroEngine',
            prefixIcon: Icon(
              Icons.folder_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '密码保存在本机应用偏好中，仅用于 WebDAV Basic 认证。'
          '坚果云需先在网页端「安全设置」中创建应用密码。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.icon(
              onPressed: _savingConfig ? null : _saveConfig,
              icon: _savingConfig
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.save_outlined, size: 16),
              label: const Text('保存配置'),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _testing ? null : _testConnection,
              icon: _testing
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.accent,
                      ),
                    )
                  : const Icon(Icons.wifi_tethering, size: 16),
              label: const Text('测试连接'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _optionsCard() {
    return _section(
      title: '同步设置',
      icon: Icons.tune,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '启动时自动同步',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  ),
                  SizedBox(height: 2),
                  Text(
                    '每次打开应用后在后台同步全部已启用目录（仅前台）',
                      style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            Switch(
              value: _autoSync,
              activeThumbColor: AppTheme.accent,
              onChanged: _toggleAutoSync,
            ),
          ],
        ),
        if (_autoSync) ...[
          const SizedBox(height: 4),
          _switchRow(
            title: '仅在 Wi-Fi 下自动同步',
            subtitle: '移动数据下跳过，避免消耗流量',
            value: _wifiOnly,
            onChanged: (value) async {
              setState(() => _wifiOnly = value);
              await PreferencesService.setCloudSaveWifiOnly(value);
            },
          ),
          _switchRow(
            title: '仅存档有变化时同步',
            subtitle: '与上次同步比对大小与时间，没有改动就跳过',
            value: _onlyWhenChanged,
            onChanged: (value) async {
              setState(() => _onlyWhenChanged = value);
              await PreferencesService.setCloudSaveOnlyWhenChanged(value);
            },
          ),
          _switchRow(
            title: '同步结果通知',
            subtitle: '在通知栏显示上传/下载与冲突数量',
            value: _notifyResult,
            onChanged: (value) async {
              setState(() => _notifyResult = value);
              await PreferencesService.setCloudSaveNotifyResult(value);
            },
          ),
        ],
        Divider(height: 20, color: AppTheme.border),
        Text(
          '冲突处理（两端都修改时）',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11.5),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: ConflictPolicy.values.map((policy) {
            final selected = _policy == policy;
            return ChoiceChip(
              label: Text(
                policy.label,
                  style: TextStyle(
                      fontSize: 12,
                  color: selected ? Colors.white : AppTheme.textPrimary,
                ),
              ),
              selected: selected,
              selectedColor: AppTheme.accent,
              backgroundColor: AppTheme.subtleFill,
              side: BorderSide(
                color: selected ? AppTheme.accent : AppTheme.border,
              ),
              onSelected: (_) => _setPolicy(policy),
            );
          }).toList(),
        ),
        Divider(height: 20, color: AppTheme.border),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '本地备份份数',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  ),
                  SizedBox(height: 2),
                  Text(
                    '下载覆盖前自动备份，按目录保留',
                      style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '减少保留备份数',
              icon: const Icon(Icons.remove_circle_outline, size: 20),
              color: AppTheme.textSecondary,
              onPressed: _maxBackups > 0
                  ? () => _setMaxBackups(_maxBackups - 1)
                  : null,
            ),
            Text(
              '$_maxBackups',
                style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            IconButton(
              tooltip: '增加保留备份数',
              icon: const Icon(Icons.add_circle_outline, size: 20),
              color: AppTheme.textSecondary,
              onPressed: _maxBackups < 20
                  ? () => _setMaxBackups(_maxBackups + 1)
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _switchRow({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
                ),
                Text(
                  subtitle,
                    style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: AppTheme.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _foldersCard() {
    final running = _service.running;
    return _section(
      title: '存档目录（${_folders.length}）',
      icon: Icons.save_outlined,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _detecting || running ? null : _detectEmulators,
                icon: _detecting
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.accent,
                        ),
                      )
                    : const Icon(Icons.auto_awesome, size: 16),
                label: const Text('自动检测模拟器'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.textPrimary,
                  side: BorderSide(color: AppTheme.border),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: running ? null : _addManualFolder,
                icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                label: const Text('手动选择目录'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.textPrimary,
                  side: BorderSide(color: AppTheme.border),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '自动检测支持 RetroArch、PPSSPP、Citra、Azahar、PCSX2、AetherSX2。'
          'Android 11 及以上需要「所有文件访问权限」才能读取模拟器目录。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        if (_folders.isEmpty) ...[
          const SizedBox(height: 16),
          Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '还没有同步目录，先自动检测或手动选择',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
            ),
          ),
        ] else ...[
          const SizedBox(height: 6),
          ..._folders.map(_folderTile),
          const SizedBox(height: 6),
          FilledButton.icon(
            onPressed: running ? null : _syncAll,
            icon: running
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.cloud_sync_outlined, size: 18),
            label: Text(running ? '正在同步…' : '同步全部目录'),
          ),
        ],
      ],
    );
  }

  /// 云端存档文件浏览：只读列出 WebDAV 上已上传的文件，可手动删除。
  Widget _remoteCard() {
    return _section(
      title: '云端存档文件',
      icon: Icons.cloud_queue_outlined,
      children: [
        Text(
          '直接查看 WebDAV 云存档目录里已上传的文件，可手动删除多余或错误的'
          '文件；删除前会再次确认，且无法撤销。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _showRemoteFiles,
            icon: const Icon(Icons.folder_open_outlined, size: 16),
            label: const Text('查看云端文件'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.textPrimary,
              side: BorderSide(color: AppTheme.border),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showRemoteFiles() async {
    final error = await CloudSaveService.validateConfig();
    if (!mounted) return;
    if (error != null) {
      AppToast.show(context, error);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => const _RemoteFilesSheet(),
    );
    if (mounted) _refreshStats();
  }

  Widget _folderTile(CloudSaveFolder folder) {
    final kind = folder.emulator;
    final count = _fileCounts[folder.id];
    final size = _sizes[folder.id];
    final last = folder.lastSyncMs;
    final lastLabel = last == null ? '尚未同步' : '上次 ${_formatDate(last)}';
    final running = _service.running;

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    kind.label,
                    style: TextStyle(color: AppTheme.accent, fontSize: 11),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    folder.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Switch(
                  value: folder.enabled,
                  activeThumbColor: AppTheme.accent,
                  onChanged: running
                      ? null
                      : (value) => _toggleFolder(folder, value),
                ),
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  icon: Icon(
                    Icons.more_vert,
                    size: 18,
                    color: AppTheme.textSecondary,
                  ),
                  onSelected: (value) {
                    switch (value) {
                      case 'sync':
                        _syncFolder(folder);
                        break;
                      case 'edit':
                        _editFolder(folder);
                        break;
                      case 'backups':
                        _showSnapshots(folder);
                        break;
                      case 'delete':
                        _deleteFolder(folder);
                        break;
                    }
                  },
                  itemBuilder: (context) => <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(
                      value: 'sync',
                      child: Row(
                        children: [
                        Icon(Icons.sync, size: 18, color: AppTheme.accent),
                        SizedBox(width: 10),
                        Text('立即同步'),
                        ],
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'edit',
                      child: Row(
                        children: [
                          Icon(
                            Icons.edit_outlined,
                            size: 18,
                            color: AppTheme.textSecondary,
                          ),
                        SizedBox(width: 10),
                        Text('编辑目录'),
                        ],
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'backups',
                      child: Row(
                        children: [
                          Icon(
                            Icons.history,
                            size: 18,
                            color: AppTheme.textSecondary,
                          ),
                        SizedBox(width: 10),
                        Text('存档时间线'),
                        ],
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_outline,
                            size: 18,
                            color: AppTheme.danger,
                          ),
                        SizedBox(width: 10),
                          Text(
                            '移除目录',
                            style: TextStyle(color: AppTheme.danger),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              folder.localPath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
            const SizedBox(height: 2),
            Text(
              '→ /${folder.remoteName}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
            const SizedBox(height: 4),
            Text(
              [
                if (count == null) '统计中…' else '$count 个文件',
                if (size != null) EmulatorSaveService.formatBytes(size),
                lastLabel,
                if (folder.lastResult != null) folder.lastResult!,
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard(CloudSyncStatus status) {
    final running = status.running;
    final logs = status.logs;

    // 图标 / 标题跟随真实终态：失败或取消不能继续用「同步完成」的
    // 对勾与成功色，否则用户会以为云端已经是最新状态。
    final (icon, iconColor, title) = switch (status.state) {
      CloudSyncState.running => (
          Icons.cloud_sync_outlined,
          AppTheme.accent,
          '正在同步…',
        ),
      CloudSyncState.completed => (
          Icons.cloud_done_outlined,
          AppTheme.success,
          '同步完成',
        ),
      CloudSyncState.failed => (
          Icons.cloud_off_outlined,
          AppTheme.danger,
          '同步失败',
        ),
      CloudSyncState.cancelled => (
          Icons.cloud_off_outlined,
          AppTheme.warning,
          '同步已取消',
        ),
      CloudSyncState.busy => (
          Icons.cloud_sync_outlined,
          AppTheme.warning,
          '正在同步中',
        ),
      CloudSyncState.idle => (
          Icons.cloud_queue_outlined,
          AppTheme.textSecondary,
          '尚未同步',
        ),
    };

    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: iconColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  status.message.isEmpty ? title : status.message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (running)
                TextButton(
                  onPressed: _service.cancelSync,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 30),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    foregroundColor: AppTheme.warning,
                  ),
                  child: const Text('取消', style: TextStyle(fontSize: 12)),
                ),
              if (status.total > 0)
                Text(
                  '${status.completed}/${status.total}',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
            ],
          ),
          if (running) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: status.progress,
                minHeight: 5,
                backgroundColor: AppTheme.subtleFill,
                valueColor: AlwaysStoppedAnimation<Color>(AppTheme.accent),
              ),
            ),
            if (status.currentFile.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                status.currentFile,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ],
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              _statItem(
                Icons.arrow_upward,
                '上传',
                status.uploaded,
                AppTheme.accent,
              ),
              _statItem(
                Icons.arrow_downward,
                '下载',
                status.downloaded,
                AppTheme.success,
              ),
              _statItem(
                Icons.merge_type,
                '冲突',
                status.conflicts,
                AppTheme.warning,
              ),
              _statItem(
                Icons.error_outline,
                '失败',
                status.failed,
                AppTheme.danger,
              ),
            ],
          ),
          if (status.hasTruncation) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 14,
                  color: AppTheme.warning,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '有 ${status.truncated} 个目录的文件数超过上限，'
                    '本次只同步了前 2000 个文件',
                    style: TextStyle(
                      color: AppTheme.warning,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (logs.isNotEmpty) ...[
            Divider(height: 18, color: AppTheme.border),
            ...logs.reversed
                .take(5)
                .map(
                  (log) => Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      '${log.timeLabel}  ${log.message}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: log.failed
                            ? AppTheme.danger
                            : AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }

  Widget _statItem(IconData icon, String label, int value, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 4),
        Text(
          '$label $value',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  String _formatDate(int millis) {
    final time = DateTime.fromMillisecondsSinceEpoch(millis);
    final now = DateTime.now();
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final sameDay =
        time.year == now.year && time.month == now.month && time.day == now.day;
    if (sameDay) return '今天 $hh:$mm';
    final mo = time.month.toString().padLeft(2, '0');
    final dd = time.day.toString().padLeft(2, '0');
    return '$mo-$dd $hh:$mm';
  }
}
/// 云端存档文件列表：递归浏览 WebDAV 根目录，支持二次确认后删除文件/目录。
class _RemoteFilesSheet extends StatefulWidget {
  const _RemoteFilesSheet();

  @override
  State<_RemoteFilesSheet> createState() => _RemoteFilesSheetState();
}

class _RemoteFilesSheetState extends State<_RemoteFilesSheet> {
  static const int _maxItems = 400;
  static const int _maxDepth = 8;

  WebDavService? _client;
  final List<_RemoteFileItem> _items = <_RemoteFileItem>[];
  bool _loading = true;
  bool _deleting = false;
  bool _truncated = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  Future<void> _load() async {
    if (_deleting) return;
    setState(() {
      _loading = true;
      _error = null;
      _truncated = false;
      _items.clear();
    });
    try {
      final client = _client ?? await CloudSaveService.createClient();
      _client = client;
      await _walk(client, client.remoteRoot, '', 0);
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is WebDavException ? e.message : '读取云端目录失败：$e';
      });
    }
  }

  Future<void> _walk(
    WebDavService client,
    String path,
    String prefix,
    int depth,
  ) async {
    if (_items.length >= _maxItems) {
      _truncated = true;
      return;
    }
    final entries = await client.list(path);
    for (final entry in entries) {
      if (_items.length >= _maxItems) {
        _truncated = true;
        return;
      }
      final full = _joinPath(path, entry.relativePath);
      final label = prefix.isEmpty
          ? entry.relativePath
          : '$prefix/${entry.relativePath}';
      _items.add(
        _RemoteFileItem(
          label: label,
          path: full,
          isDirectory: entry.isDirectory,
          size: entry.size,
          modifiedMs: entry.modifiedMs,
        ),
      );
      if (entry.isDirectory && depth < _maxDepth) {
        await _walk(client, full, label, depth + 1);
      }
    }
  }

  Future<void> _deleteItem(_RemoteFileItem item) async {
    final confirmed = await confirmDestructive(
      context,
      title: item.isDirectory ? '删除云端文件夹？' : '删除云端文件？',
      message:
          '将从 WebDAV 删除「${item.label}」'
          '${item.isDirectory ? '\n（其中的全部文件都会被删除）' : ''}。\n\n'
          '该操作无法撤销，本地存档不受影响。',
      confirmLabel: '删除',
    );
    if (!confirmed || !mounted) return;
    final client = _client;
    if (client == null) return;
    setState(() => _deleting = true);
    try {
      if (item.isDirectory) {
        await _deleteTree(client, item.path);
      }
      await client.delete(item.path);
      if (!mounted) return;
      AppToast.show(context, '已删除「${item.label}」');
    } catch (e) {
      if (!mounted) return;
      AppToast.show(context, '删除失败：${e is WebDavException ? e.message : e}');
    } finally {
      if (mounted) {
        setState(() => _deleting = false);
        await _load();
      }
    }
  }

  Future<void> _deleteTree(WebDavService client, String path) async {
    List<WebDavEntry> entries;
    try {
      entries = await client.list(path);
    } catch (_) {
      return;
    }
    for (final entry in entries) {
      final child = _joinPath(path, entry.relativePath);
      if (entry.isDirectory) await _deleteTree(client, child);
      await client.delete(child);
    }
  }

  static String _joinPath(String parent, String child) {
    return <String>[
      ...parent.split('/'),
      ...child.split('/'),
    ].where((s) => s.isNotEmpty).join('/');
  }

  String _formatSize(int bytes) => EmulatorSaveService.formatBytes(bytes);

  String _formatTime(int? millis) {
    if (millis == null || millis <= 0) return '';
    final time = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height;
    final fileCount = _items.where((item) => !item.isDirectory).length;
    final totalSize = _items
        .where((item) => !item.isDirectory)
        .fold<int>(0, (sum, item) => sum + item.size);
    final remoteRoot = _client?.remoteRoot ?? '';
    final rootLabel = remoteRoot.isEmpty ? 'WebDAV 根目录' : '/$remoteRoot';

    return SafeArea(
      child: SizedBox(
        height: height * 0.78,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 8, 4),
              child: Row(
                children: [
                  Icon(
                    Icons.cloud_queue_outlined,
                    size: 18,
                    color: AppTheme.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '云端存档文件',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_deleting)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  IconButton(
                    tooltip: '刷新',
                    icon: const Icon(Icons.refresh, size: 20),
                    onPressed: _loading || _deleting ? null : _load,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _loading
                      ? '正在读取云端目录…'
                      : '$rootLabel · $fileCount 个文件 · ${_formatSize(totalSize)}',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(child: _body()),
            if (_truncated)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Text(
                  '文件较多，仅显示前 $_maxItems 项。',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '删除只影响云端，本地存档不会被修改。',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 10.5,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.danger, fontSize: 12),
              ),
              const SizedBox(height: 10),
              TextButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '云端还没有存档文件，先同步一次目录吧。',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final item = _items[index];
        final depth = (item.label.split('/').length - 1).clamp(0, 8).toInt();
        final modified = _formatTime(item.modifiedMs);
        return Padding(
          padding: EdgeInsets.only(left: depth * 14.0, top: 2, bottom: 2),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
            decoration: BoxDecoration(
              color: item.isDirectory
                  ? AppTheme.accent.withValues(alpha: 0.06)
                  : AppTheme.subtleFill.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.border),
            ),
            child: Row(
              children: [
                Icon(
                  item.isDirectory
                      ? Icons.folder_outlined
                      : Icons.insert_drive_file_outlined,
                  size: 16,
                  color: item.isDirectory
                      ? AppTheme.accent
                      : AppTheme.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        [
                          if (!item.isDirectory) _formatSize(item.size),
                          if (modified.isNotEmpty) modified,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: item.isDirectory ? '删除文件夹' : '删除文件',
                  iconSize: 17,
                  icon: Icon(Icons.delete_outline, color: AppTheme.danger),
                  onPressed: _deleting ? null : () => _deleteItem(item),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RemoteFileItem {
  final String label;
  final String path;
  final bool isDirectory;
  final int size;
  final int? modifiedMs;

  const _RemoteFileItem({
    required this.label,
    required this.path,
    required this.isDirectory,
    required this.size,
    this.modifiedMs,
  });
}
