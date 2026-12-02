import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/cloud_save.dart';
import '../models/library.dart';
import '../services/cloud_save_service.dart';
import '../services/emulator_save_service.dart';
import '../services/game_save_matcher.dart';
import '../services/playtime_service.dart';
import '../services/preferences_service.dart';
import '../services/save_binding_service.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_toast.dart';

/// 「游戏 → 存档文件」映射编辑页。
///
/// 自动匹配依赖游戏名，遇到用标题 ID 命名的模拟器（Dolphin、Vita3K 等）会
/// 匹配不到。这里让用户自己勾选属于该游戏的存档文件，保存后单游戏同步
/// 严格按映射执行，不再整目录同步。
class SaveBindingScreen extends StatefulWidget {
  const SaveBindingScreen({
    super.key,
    required this.platform,
    required this.game,
  });

  final PlatformLibrary platform;
  final GameEntry game;

  @override
  State<SaveBindingScreen> createState() => _SaveBindingScreenState();
}

class _SaveBindingScreenState extends State<SaveBindingScreen> {
  late final String _gameKey =
      PlaytimeService.gameKeyOf(widget.platform, widget.game);

  bool _loading = true;
  bool _saving = false;
  bool _syncing = false;
  String _query = '';

  List<CloudSaveFolder> _folders = <CloudSaveFolder>[];

  /// 每个目录下可勾选的文件（相对路径，`/` 分隔）。
  final Map<String, List<String>> _candidates = <String, List<String>>{};

  /// 已勾选的相对路径。
  final Map<String, Set<String>> _selected = <String, Set<String>>{};

  String get _gameName => widget.game.name.trim().isEmpty
      ? widget.game.file
      : widget.game.name.trim();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final folders = (await PreferencesService.cloudSaveFolders)
        .where((folder) => folder.enabled)
        .toList();
    final binding = await SaveBindingService.instance.forGame(_gameKey);
    final matcher = GameSaveMatcher.forGame(_gameName);

    for (final folder in folders) {
      final files = await _scanFolder(folder);
      _candidates[folder.id] = files;
      final bound = binding?.filesFor(folder.id) ?? const <String>[];
      if (bound.isNotEmpty) {
        _selected[folder.id] = bound.toSet();
      } else if (matcher != null) {
        // 首次进入：用按游戏名的猜测结果做默认勾选，用户只需确认。
        _selected[folder.id] =
            files.where(matcher.matches).toSet();
      } else {
        _selected[folder.id] = <String>{};
      }
    }

    if (!mounted) return;
    setState(() {
      _folders = folders;
      _loading = false;
    });
  }

  /// 扫描目录中「像存档」的文件（沿用云同步的过滤规则，避免列出 ROM）。
  Future<List<String>> _scanFolder(CloudSaveFolder folder) async {
    final result = <String>[];
    try {
      final dir = Directory(folder.localPath);
      if (!await dir.exists()) return result;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (!EmulatorSaveService.matchFile(folder, p.basename(entity.path))) {
          continue;
        }
        result.add(p
            .relative(entity.path, from: folder.localPath)
            .replaceAll('\\', '/'));
        if (result.length >= 800) break;
      }
    } catch (_) {}
    result.sort();
    return result;
  }

  Future<void> _save({bool silent = false}) async {
    setState(() => _saving = true);
    try {
      var hasFiles = false;
      for (final folder in _folders) {
        final files = (_selected[folder.id] ?? <String>{}).toList()..sort();
        if (files.isNotEmpty) hasFiles = true;
        await SaveBindingService.instance.setFiles(
          gameKey: _gameKey,
          gameName: _gameName,
          folderId: folder.id,
          files: files,
        );
      }
      if (!hasFiles) {
        await SaveBindingService.instance.remove(_gameKey);
      }
      if (!mounted) return;
      if (!silent) {
        AppToast.show(context, hasFiles ? '映射已保存' : '已清除映射');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _syncThisGame() async {
    await _save(silent: true);
    if (!mounted) return;
    setState(() => _syncing = true);
    try {
      final result = await CloudSaveService.instance.syncGame(
        gameName: _gameName,
        gameKey: _gameKey,
      );
      if (!mounted) return;
      AppToast.show(context, result.message);
    } catch (e) {
      if (mounted) AppToast.show(context, '同步失败：$e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  /// 按游戏名重新猜测一次，替换掉当前勾选。
  Future<void> _autoSelect() async {
    final matcher = GameSaveMatcher.forGame(_gameName);
    if (matcher == null) {
      AppToast.show(context, '游戏名太短，无法自动匹配单游戏；请手动勾选文件');
      return;
    }
    setState(() {
      for (final folder in _folders) {
        _selected[folder.id] = (_candidates[folder.id] ?? <String>[])
            .where(matcher.matches)
            .toSet();
      }
    });
    final total = _selected.values.fold<int>(0, (sum, set) => sum + set.length);
    AppToast.show(context, total == 0 ? '没有自动匹配到文件' : '已勾选 $total 个文件');
  }

  @override
  Widget build(BuildContext context) {
    final selectedCount =
        _selected.values.fold<int>(0, (sum, set) => sum + set.length);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('存档映射'),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => _save(),
            child: const Text('保存'),
          ),
        ],
      ),
      body: AppTheme.backdrop(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  _header(selectedCount),
                  Expanded(
                    child: _folders.isEmpty
                        ? _emptyView()
                        : ListView(
                            padding: EdgeInsets.fromLTRB(
                                12, 4, 12, AppTheme.bottomNavClearance + 90),
                            children: [
                              for (final folder in _folders)
                                _folderCard(folder),
                            ],
                          ),
                  ),
                ],
              ),
      ),
      bottomNavigationBar: _loading || _folders.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _syncing ? null : _syncThisGame,
                        icon: _syncing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2),
                              )
                            : const Icon(Icons.cloud_sync_outlined, size: 18),
                        label: Text(_syncing ? '正在同步…' : '同步此游戏'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.textPrimary,
                          side: BorderSide(color: AppTheme.border),
                          minimumSize: const Size(0, kMinTouchTarget),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _saving ? null : () => _save(),
                        icon: const Icon(Icons.save_outlined, size: 18),
                        label: const Text('保存映射'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, kMinTouchTarget),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _header(int selectedCount) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '为「$_gameName」指定存档文件',
            style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            '已勾选 $selectedCount 个文件。保存后，详情页的「同步本游戏存档」只处理这些文件；'
            '清空勾选可恢复按游戏名自动匹配。',
            style: TextStyle(
                color: AppTheme.textSecondary, fontSize: 11, height: 1.5),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  style: TextStyle(
                      color: AppTheme.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '筛选文件名',
                    hintStyle: TextStyle(
                        color: AppTheme.textSecondary, fontSize: 12),
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppTheme.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppTheme.border),
                    ),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: _autoSelect,
                icon: const Icon(Icons.auto_fix_high, size: 16),
                label: const Text('自动勾选',
                    style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _emptyView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          '没有已启用的存档目录。\n请先在「云存档」页添加并启用模拟器存档目录。',
          textAlign: TextAlign.center,
          style: TextStyle(
              color: AppTheme.textSecondary, fontSize: 12, height: 1.6),
        ),
      ),
    );
  }

  Widget _folderCard(CloudSaveFolder folder) {
    final all = _candidates[folder.id] ?? const <String>[];
    final query = _query.trim().toLowerCase();
    final files = query.isEmpty
        ? all
        : all.where((path) => path.toLowerCase().contains(query)).toList();
    final selected = _selected[folder.id] ?? <String>{};

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        padding: EdgeInsets.zero,
        radius: 14,
        child: ExpansionTile(
          initiallyExpanded: selected.isNotEmpty,
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          leading: Icon(Icons.folder_outlined,
              size: 18, color: AppTheme.accent),
          title: Text(folder.label,
              style:
                  TextStyle(color: AppTheme.textPrimary, fontSize: 13.5)),
          subtitle: Text(
            all.isEmpty
                ? '没有找到存档文件'
                : '${all.length} 个候选 · 已选 ${selected.length}',
            style:
                TextStyle(color: AppTheme.textSecondary, fontSize: 10.5),
          ),
          children: [
            if (all.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                child: Text('该目录不存在或没有符合后缀规则的存档文件。',
                    style: TextStyle(
                        color: AppTheme.textSecondary, fontSize: 11)),
              )
            else ...[
              Row(
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      _selected[folder.id] = files.toSet();
                    }),
                    child: const Text('全选', style: TextStyle(fontSize: 11.5)),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _selected[folder.id] = <String>{};
                    }),
                    child: const Text('清空', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
              for (final path in files)
                CheckboxListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  value: selected.contains(path),
                  activeColor: AppTheme.accent,
                  title: Text(path,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: AppTheme.textPrimary, fontSize: 12)),
                  onChanged: (value) => setState(() {
                    final set = _selected.putIfAbsent(
                        folder.id, () => <String>{});
                    if (value == true) {
                      set.add(path);
                    } else {
                      set.remove(path);
                    }
                  }),
                ),
            ],
          ],
        ),
      ),
    );
  }
}