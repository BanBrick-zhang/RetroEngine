import 'package:flutter/material.dart';

import '../models/library.dart';
import '../services/library_controller.dart';
import '../services/library_service.dart';
import '../services/preferences_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';
import 'cloud_save_screen.dart';
import 'emulator_settings_screen.dart';
import 'file_browser_screen.dart';

/// 首次启动向导的步骤。
///
/// 顺序即依赖顺序：没有权限就读不到目录，没有目录就无从扫描，
/// 扫描完才有平台可供配置模拟器，最后才是可选的云存档。
enum _Step {
  permission('权限', '授予“所有文件访问权限”，游戏库才能读写共享存储'),
  library('选择库目录', '选择存放各平台 ROM 与 retroengine.toml 的根目录'),
  scan('扫描游戏库', '扫描平台目录与 ROM，建立索引'),
  emulator('配置模拟器', '为常用平台指定模拟器与启动参数'),
  cloud('云存档（可选）', '配置 WebDAV 后可在设备之间同步存档');

  const _Step(this.title, this.subtitle);

  final String title;
  final String subtitle;
}

/// 首次启动向导：权限 → 库目录 → 扫描 → 模拟器 → 云存档（可选）。
///
/// 每一步都可以「跳过」，跳过后向导记完成标记，之后可在设置页重新配置。
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, required this.onCompleted});

  /// 向导结束（完成或跳过）后调用，由启动流程切换到游戏库。
  final VoidCallback onCompleted;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen>
    with WidgetsBindingObserver {
  _Step _step = _Step.permission;

  bool _hasAccess = false;
  String? _path;
  bool _scanning = false;
  List<PlatformLibrary> _platforms = const <PlatformLibrary>[];
  String? _scanError;

  /// 从系统设置返回后需要自动继续申请权限。
  bool _awaitingPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _refresh();
    if (_awaitingPermission) {
      _awaitingPermission = false;
      _requestPermission();
    }
  }

  Future<void> _refresh() async {
    final access = await LibraryService.hasStorageAccess();
    final path = await PreferencesService.libraryPath;
    if (!mounted) return;
    setState(() {
      _hasAccess = access;
      _path = path;
    });
  }

  Future<void> _requestPermission() async {
    final granted = await LibraryService.ensureStoragePermission();
    if (!mounted) return;
    setState(() => _hasAccess = granted);
    if (!granted) {
      _awaitingPermission = true;
      await LibraryService.requestManageStorageSettings();
    }
  }

  Future<void> _chooseLibrary() async {
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: _path ?? root,
          mode: FileBrowserMode.directory,
          title: '选择游戏库根目录',
        ),
      ),
    );
    if (path == null || !mounted) return;
    await PreferencesService.setLibraryPath(path);
    if (!mounted) return;
    setState(() => _path = path);
    _goTo(_Step.scan);
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      final snapshot = await LibraryController.instance.load(
        path: _path,
        incremental: false,
      );
      if (!mounted) return;
      setState(() {
        _platforms = snapshot.platforms;
        _scanError = snapshot.error;
      });
    } catch (e) {
      if (mounted) setState(() => _scanError = '$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  void _goTo(_Step step) {
    setState(() => _step = step);
    // 进入扫描步骤即自动开扫，省掉一次多余点击。
    if (step == _Step.scan && !_scanning && _platforms.isEmpty) _scan();
  }

  void _next() {
    final index = _Step.values.indexOf(_step);
    if (index >= _Step.values.length - 1) {
      _finish();
      return;
    }
    _goTo(_Step.values[index + 1]);
  }

  void _previous() {
    final index = _Step.values.indexOf(_step);
    if (index <= 0) return;
    _goTo(_Step.values[index - 1]);
  }

  Future<void> _finish() async {
    await PreferencesService.setOnboardingDone(true);
    if (!mounted) return;
    widget.onCompleted();
  }

  @override
  Widget build(BuildContext context) {
    final index = _Step.values.indexOf(_step);
    return Scaffold(
      backgroundColor: AppTheme.background,
      body: SafeArea(
        child: AppTheme.backdrop(
          child: Column(
            children: [
              _header(index),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                  children: [
                    Text(
                      _step.subtitle,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _body(),
                  ],
                ),
              ),
              _footer(index),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(int index) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'RetroEngine',
                style: TextStyle(
                  color: AppTheme.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                ),
              ),
              const Spacer(),
              Text(
                '${index + 1} / ${_Step.values.length}',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            _step.title,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (var i = 0; i < _Step.values.length; i++)
                Expanded(
                  child: Container(
                    height: 3,
                    margin: EdgeInsets.only(
                      right: i == _Step.values.length - 1 ? 0 : 6,
                    ),
                    decoration: BoxDecoration(
                      color: i <= index ? AppTheme.accent : AppTheme.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _body() {
    switch (_step) {
      case _Step.permission:
        return _permissionStep();
      case _Step.library:
        return _libraryStep();
      case _Step.scan:
        return _scanStep();
      case _Step.emulator:
        return _emulatorStep();
      case _Step.cloud:
        return _cloudStep();
    }
  }

  Widget _permissionStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusTile(
          icon: _hasAccess ? Icons.verified_outlined : Icons.lock_outline,
          title: _hasAccess ? '已获得存储权限' : '尚未获得存储权限',
          description: _hasAccess
              ? '可以读写共享存储中的游戏库目录'
              : '没有该权限时无法扫描 ROM、无法写入封面与存档',
          color: _hasAccess ? AppTheme.success : AppTheme.warning,
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _requestPermission,
          child: Text(_hasAccess ? '重新检查权限' : '去授权'),
        ),
        const SizedBox(height: 8),
        Text(
          '授权入口：系统设置 → 应用 → RetroEngine → 特殊应用权限 → 所有文件访问权限。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Widget _libraryStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusTile(
          icon: Icons.folder_outlined,
          title: _path == null || _path!.isEmpty ? '尚未选择库目录' : '已选择库目录',
          description: _path ?? '建议选在共享存储根目录，例如 /storage/emulated/0/RetroEngine',
          color: _path == null || _path!.isEmpty
              ? AppTheme.warning
              : AppTheme.success,
        ),
        const SizedBox(height: 16),
        FilledButton.tonal(
          onPressed: _chooseLibrary,
          style: FilledButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            backgroundColor: AppTheme.subtleFill,
          ),
          child: const Text('选择目录'),
        ),
        const SizedBox(height: 12),
        Text(
          '目录结构：根目录 / 平台名 / ROM 与 retroengine.toml。'
          '选择后立即生效，无需额外保存。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Widget _scanStep() {
    final games = _platforms.fold<int>(0, (sum, p) => sum + p.games.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusTile(
          icon: _scanError != null
              ? Icons.error_outline
              : (_scanning
                  ? Icons.hourglass_top
                  : (_platforms.isEmpty
                      ? Icons.search_off
                      : Icons.check_circle_outline)),
          title: _scanError != null
              ? '扫描失败'
              : (_scanning ? '正在扫描…' : '扫描完成'),
          description: _scanError ??
              (_platforms.isEmpty
                  ? '未发现平台目录。可以先跳过，之后在设置页重新扫描。'
                  : '发现 ${_platforms.length} 个平台、$games 款游戏'),
          color: _scanError != null
              ? AppTheme.danger
              : (_scanning ? AppTheme.accent : AppTheme.success),
        ),
        if (_platforms.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final platform in _platforms.take(8))
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.videogame_asset_outlined,
                    size: 16,
                    color: AppTheme.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      platform.platform,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  Text(
                    '${platform.games.length} 款',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
        ],
        const SizedBox(height: 16),
        OutlinedButton(
          onPressed: _scanning ? null : _scan,
          style: OutlinedButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            side: BorderSide(color: AppTheme.border),
          ),
          child: Text(_scanning ? '扫描中…' : '重新扫描'),
        ),
      ],
    );
  }

  Widget _emulatorStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusTile(
          icon: Icons.sports_esports_outlined,
          title: '为平台指定模拟器',
          description: '在模拟器设置中为每个平台选择已安装的模拟器与应用核心；'
              '未配置时启动游戏会提示先完成配置。',
          color: AppTheme.accent,
        ),
        const SizedBox(height: 16),
        FilledButton.tonal(
          onPressed: () => Navigator.of(context).push(
            AppPageRoute(builder: (_) => const EmulatorSettingsScreen()),
          ),
          style: FilledButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            backgroundColor: AppTheme.subtleFill,
          ),
          child: const Text('打开模拟器设置'),
        ),
      ],
    );
  }

  Widget _cloudStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusTile(
          icon: Icons.cloud_outlined,
          title: '云存档是可选功能',
          description: '配置 WebDAV 后可按游戏绑定存档目录，并在设备之间同步；'
              '不配置也能正常游玩与本地存档。',
          color: AppTheme.accent,
        ),
        const SizedBox(height: 16),
        FilledButton.tonal(
          onPressed: () => Navigator.of(context).push(
            AppPageRoute(builder: (_) => const CloudSaveScreen()),
          ),
          style: FilledButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            backgroundColor: AppTheme.subtleFill,
          ),
          child: const Text('配置云存档'),
        ),
      ],
    );
  }

  Widget _statusTile({
    required IconData icon,
    required String title,
    required String description,
    required Color color,
  }) {
    return GlassCard(
      radius: 14,
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(int index) {
    final last = index == _Step.values.length - 1;
    final canNext = switch (_step) {
      _Step.permission => _hasAccess,
      _Step.library => _path != null && _path!.isNotEmpty,
      _Step.scan => !_scanning,
      _Step.emulator || _Step.cloud => true,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Row(
        children: [
          if (index > 0)
            TextButton(
              onPressed: _previous,
              child: const Text('上一步'),
            ),
          const Spacer(),
          TextButton(
            onPressed: () async {
              if (last) {
                await _finish();
              } else {
                // 跳过仅当前步骤，后续仍可继续配置。
                _next();
              }
            },
            child: Text(last ? '完成' : '跳过'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: canNext
                ? () async {
                    if (last) {
                      await _finish();
                    } else {
                      if (_step == _Step.permission && !_hasAccess) {
                        AppToast.show(context, '请先授予存储权限');
                        return;
                      }
                      _next();
                    }
                  }
                : null,
            child: Text(last ? '开始使用' : '下一步'),
          ),
        ],
      ),
    );
  }
}
