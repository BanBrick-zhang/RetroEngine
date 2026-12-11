import 'package:flutter/material.dart';

import '../models/library.dart';
import '../services/library_controller.dart';
import '../services/toml_service.dart';
import '../theme.dart';

/// savedeck.toml 实时面板（编辑模式核心组件）。
///
/// 两种视图：
/// - 整文件：当前平台 savedeck.toml 的完整文本，直接编辑、校验后写盘；
/// - 选中游戏：仅当前选中游戏的 `[[games]]` 区块，写回时替换该条目。
///
/// 写盘走 [TomlService]，成功后标记 [LibraryController] 变更并回调刷新；
/// 外部改动（其他工具修改了文件）会以警示条提示重新加载。
class TomlLivePanel extends StatefulWidget {
  const TomlLivePanel({
    super.key,
    required this.platform,
    this.selectedGame,
    this.onSaved,
  });

  final PlatformLibrary platform;
  final GameEntry? selectedGame;
  final VoidCallback? onSaved;

  @override
  State<TomlLivePanel> createState() => _TomlLivePanelState();
}

enum _TomlView { file, block }

class _TomlLivePanelState extends State<TomlLivePanel> {
  final TextEditingController _controller = TextEditingController();
  _TomlView _view = _TomlView.file;
  bool _dirty = false;
  bool _externallyModified = false;
  String? _error;

  GameEntry? get _game => widget.selectedGame;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant TomlLivePanel old) {
    super.didUpdateWidget(old);
    final platformChanged = old.platform.directory != widget.platform.directory;
    final gameChanged =
        old.selectedGame?.name != widget.selectedGame?.name ||
        old.selectedGame?.file != widget.selectedGame?.file;
    if (platformChanged) {
      _dirty = false;
      _error = null;
      _reload();
    } else if (gameChanged && !_dirty) {
      _reload();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    String text;
    bool external = false;
    if (_view == _TomlView.block) {
      final game = _game;
      text = game == null ? '# 未选中游戏' : TomlService.serializeGameBlock(game);
    } else {
      // 以内存态为准渲染，保证与库内容一致；外部改动只做提示。
      text = TomlService.serialize(widget.platform);
      external = await TomlService.isExternallyModified(widget.platform);
      if (!mounted) return;
    }
    _controller.value = TextEditingValue(
      text: text,
      selection: const TextSelection.collapsed(offset: 0),
    );
    setState(() {
      _dirty = false;
      _error = null;
      _externallyModified = external;
    });
  }

  /// 校验并写盘。整文件模式重建整个平台库；区块模式仅替换选中条目。
  Future<void> _save() async {
    final text = _controller.text;
    try {
      if (_view == _TomlView.file) {
        final document = TomlService.parse(text);
        final next = PlatformLibrary(
          directory: widget.platform.directory,
          platform: document.platform.isNotEmpty
              ? document.platform
              : widget.platform.platform,
          formatVersion: document.formatVersion,
          sort: document.sort,
          launch: document.launch,
          games: document.games.map(GameEntry.fromMap).toList(),
          extras: document.extras,
          gamesInlineEmpty: document.gamesInlineEmpty,
          tomlModified: widget.platform.tomlModified,
          hasToml: true,
        );
        await TomlService.save(next);
      } else {
        final game = _game;
        if (game == null) return;
        final document = TomlService.parse(text);
        if (document.games.isEmpty) {
          throw const FormatException('区块中缺少 [[games]] 条目');
        }
        final updated = GameEntry.fromMap(document.games.first);
        final index = widget.platform.games.indexOf(game);
        final games = <GameEntry>[...widget.platform.games];
        if (index >= 0) {
          games[index] = updated;
        } else {
          games.add(updated);
        }
        final next = PlatformLibrary(
          directory: widget.platform.directory,
          platform: widget.platform.platform,
          formatVersion: widget.platform.formatVersion,
          sort: widget.platform.sort,
          launch: widget.platform.launch,
          games: games,
          extras: widget.platform.extras,
          gamesInlineEmpty: widget.platform.gamesInlineEmpty,
          tomlModified: widget.platform.tomlModified,
          hasToml: widget.platform.hasToml,
        );
        await TomlService.save(next);
      }
      if (!mounted) return;
      LibraryController.instance.markChanged();
      widget.onSaved?.call();
      setState(() {
        _dirty = false;
        _error = null;
        _externallyModified = false;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          width: 360,
          content: Text('已写回 ${TomlService.fileName}'),
        ),
      );
    } on FormatException catch (e) {
      setState(() => _error = 'TOML 语法错误：${e.message}');
    } catch (e) {
      setState(() => _error = '写入失败：$e');
    }
  }

  void _setView(_TomlView view) {
    if (_view == view) return;
    if (_dirty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          width: 360,
          content: Text('有未保存的修改，切换视图将丢弃'),
        ),
      );
    }
    setState(() {
      _view = view;
      _dirty = false;
      _error = null;
    });
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final fileName = widget.platform.hasToml
        ? TomlService.fileName
        : '（无 TOML，保存后创建）';
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.border),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.description_outlined,
                size: 16,
                color: AppTheme.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (_dirty) const _StatusFlag(label: '未保存'),
              if (_externallyModified) const _StatusFlag(label: '外部已改动'),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              // 大字号/窄面板下视图切换按钮可省略，避免右侧「写盘」被挤出溢出。
              Flexible(
                child: _ViewButton(
                  label: '整文件',
                  selected: _view == _TomlView.file,
                  onTap: () => _setView(_TomlView.file),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: _ViewButton(
                  label: '选中游戏区块',
                  selected: _view == _TomlView.block,
                  onTap: () => _setView(_TomlView.block),
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '重新加载',
                iconSize: 18,
                onPressed: () {
                  _dirty = false;
                  _reload();
                },
                icon: Icon(Icons.refresh, color: AppTheme.textSecondary),
              ),
              FilledButton.tonalIcon(
                onPressed: _dirty || _error != null ? _save : null,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('写盘'),
              ),
            ],
          ),
          if (_view == _TomlView.block && _game == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '请先在左侧列表选择一个游戏',
                style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: <Widget>[
                  Icon(Icons.error_outline, size: 14, color: AppTheme.danger),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(fontSize: 11, color: AppTheme.danger),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.border),
              ),
              child: TextField(
                controller: _controller,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.5,
                ),
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.all(10),
                ),
                onChanged: (_) {
                  if (!_dirty) setState(() => _dirty = true);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 状态角标（未保存 / 外部改动）。
class _StatusFlag extends StatelessWidget {
  const _StatusFlag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final warning = label == '未保存';
    final color = warning ? AppTheme.warning : AppTheme.danger;
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _ViewButton extends StatelessWidget {
  const _ViewButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? AppTheme.accent : AppTheme.border,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? AppTheme.textPrimary : AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}
