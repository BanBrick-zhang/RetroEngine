import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/emulator.dart';
import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/resource_fields.dart';
import '../models/scrape_options.dart';
import '../services/background_scrape_service.dart';
import '../services/emulator_service.dart';
import '../services/game_emulator_service.dart';
import 'emulator_picker.dart';
import 'gamepad_dialog.dart';
import '../services/library_service.dart';
import '../services/preferences_service.dart';
import '../services/screenscraper_service.dart';
import '../services/toml_service.dart';
import '../services/translation_service.dart';
import '../theme.dart';
import 'app_toast.dart';
import 'console_panel.dart';
import 'game_emulator_override_dialog.dart';
import 'translation_dialog.dart';

/// 编辑弹窗的关闭结果。
enum GameEditOutcome {
  /// 已保存到 retroengine.toml。
  saved,

  /// 已删除该游戏条目。
  deleted,

  /// 未做任何修改。
  cancelled,
}

class _ManualSearchResult {
  final String query;
  final ScrapeOptions options;

  /// 通过「翻译」得到并用于搜索的英文名；搜刮前需确认是否应用于游戏名。
  final String? translatedName;

  const _ManualSearchResult(this.query, this.options, this.translatedName);
}

/// 游戏编辑弹窗：承载全部可编辑内容（基本信息、简介、媒体资源路径、搜刮与删除）。
///
/// 详情页只负责展示，所有写操作都集中在这里，保存后写入 retroengine.toml。
class GameEditDialog extends StatefulWidget {
  final PlatformLibrary platform;
  final GameEntry game;

  const GameEditDialog({super.key, required this.platform, required this.game});

  static Future<GameEditOutcome> show(
    BuildContext context, {
    required PlatformLibrary platform,
    required GameEntry game,
  }) async {
    final result = await showGamepadDialog<GameEditOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => GameEditDialog(platform: platform, game: game),
    );
    return result ?? GameEditOutcome.cancelled;
  }

  @override
  State<GameEditDialog> createState() => _GameEditDialogState();
}

class _GameEditDialogState extends State<GameEditDialog> {
  late final TextEditingController _name;
  late final TextEditingController _file;
  late final TextEditingController _sort;
  late final TextEditingController _description;
  late final TextEditingController _cover;
  late final TextEditingController _video;
  late final TextEditingController _launch;
  late final TextEditingController _id;
  late final TextEditingController _developer;
  late final TextEditingController _releaseDate;
  late final TextEditingController _wheel;
  late final TextEditingController _boxTexture;
  late final TextEditingController _box3D;
  late final TextEditingController _support2D;
  late final TextEditingController _fanart;
  late final TextEditingController _mixrbv;

  bool _busy = false;
  String? _status;

  /// 当前平台的默认启动模拟器（可在弹窗内修改）。
  EmulatorConfig? _emulator;

  /// 本游戏的模拟器覆盖；为空表示跟随平台默认。
  GameEmulatorOverride? _override;
  bool _overrideLoaded = false;

  String? _remoteStatus;
  double _remoteProgress = 0;
  String? _lastRemoteState;

  @override
  void initState() {
    super.initState();
    final game = widget.game;
    _name = TextEditingController(text: game.name);
    _file = TextEditingController(text: game.file);
    _sort = TextEditingController(text: game.sort ?? '');
    _description = TextEditingController(text: game.description ?? '');
    _cover = TextEditingController(text: game.cover ?? '');
    _video = TextEditingController(text: game.video ?? '');
    _launch = TextEditingController(text: game.launch ?? '');
    _id = TextEditingController(text: game.id ?? '');
    _developer = TextEditingController(text: game.developer ?? '');
    _releaseDate = TextEditingController(text: game.releaseDate ?? '');
    _wheel = TextEditingController(text: game.wheel ?? '');
    _boxTexture = TextEditingController(text: game.boxTexture ?? '');
    _box3D = TextEditingController(text: game.box3D ?? '');
    _support2D = TextEditingController(text: game.support2D ?? '');
    _fanart = TextEditingController(text: game.fanart ?? '');
    _mixrbv = TextEditingController(text: game.mixrbv ?? '');
    BackgroundScrapeService.instance.addListener(_onScrapeChanged);
    _loadEmulator();
    _loadOverride();
  }

  @override
  void dispose() {
    BackgroundScrapeService.instance.removeListener(_onScrapeChanged);
    for (final c in <TextEditingController>[
      _name,
      _file,
      _sort,
      _description,
      _cover,
      _video,
      _launch,
      _id,
      _developer,
      _releaseDate,
      _wheel,
      _boxTexture,
      _box3D,
      _support2D,
      _fanart,
      _mixrbv,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadEmulator() async {
    final config = await EmulatorService.instance.configFor(
      widget.platform.platform,
    );
    if (!mounted) return;
    setState(() => _emulator = config);
  }

  Future<void> _pickEmulator() async {
    final result = await showEmulatorPicker(
      context,
      platformName: widget.platform.platform,
      initial: _emulator,
    );
    if (!mounted || result == null) return;
    await EmulatorService.instance.saveConfig(
      widget.platform.platform,
      result.removed ? null : result.config,
    );
    if (!mounted) return;
    setState(() => _emulator = result.removed ? null : result.config);
  }

  Future<void> _loadOverride() async {
    final override = await GameEmulatorService.instance.load(
      GameEmulatorService.keyOf(widget.platform, widget.game),
    );
    if (!mounted) return;
    setState(() {
      _override = override;
      _overrideLoaded = true;
    });
  }

  /// 打开「本游戏启动设置」：只改动弹窗内的状态，点保存才写入。
  Future<void> _pickGameEmulator() async {
    final result = await showGameEmulatorOverrideDialog(
      context,
      platformName: widget.platform.platform,
      initial: _override,
    );
    if (!mounted || result == null) return;
    setState(() => _override = result.isEmpty ? null : result);
  }

  /// 监听当前游戏的后台下载进度，完成后把结果同步回输入框。
  void _onScrapeChanged() {
    if (!mounted) return;
    final snapshot = BackgroundScrapeService.instance.status;
    final key = '${widget.platform.directory}/${widget.game.file}';
    final state = snapshot.statuses[key];
    if (state == null) return;
    final progress = snapshot.progresses[key] ?? 0;
    final finished = state == '已完成' || state.startsWith('失败');
    final previous = _lastRemoteState;
    if (state == previous && progress == _remoteProgress && !finished) return;
    _lastRemoteState = state;
    setState(() {
      _remoteStatus = state;
      _remoteProgress = progress;
    });
    if (finished && previous != state) {
      final index = _gameIndex;
      if (index >= 0) _syncControllers(widget.platform.games[index]);
    }
  }

  Future<ScreenscraperService> _service() =>
      ScreenscraperService.fromSettings();

  String get _romPathHint =>
      _file.text.trim().isEmpty ? '（未填写文件）' : _file.text.trim();

  /// 在库中定位当前游戏，优先用稳定的 UUID，其次退回文件路径。
  int get _gameIndex {
    final games = widget.platform.games;
    final id = widget.game.id;
    if (id != null && id.isNotEmpty) {
      final byId = games.indexWhere((g) => g.id == id);
      if (byId >= 0) return byId;
    }
    return games.indexWhere((g) => g.file == widget.game.file);
  }

  GameEntry _currentGame() {
    return widget.game.copyWith(
      name: _name.text.trim(),
      file: _file.text.trim(),
      sort: _sort.text.trim().isEmpty ? null : _sort.text.trim(),
      clearSort: _sort.text.trim().isEmpty,
      id: _id.text.trim().isEmpty ? null : _id.text.trim(),
      description: _description.text.trim().isEmpty ? null : _description.text,
      clearDescription: _description.text.trim().isEmpty,
      cover: _cover.text.trim().isEmpty ? null : _cover.text.trim(),
      clearCover: _cover.text.trim().isEmpty,
      video: _video.text.trim().isEmpty ? null : _video.text.trim(),
      clearVideo: _video.text.trim().isEmpty,
      launch: _launch.text.trim().isEmpty ? null : _launch.text.trim(),
      clearLaunch: _launch.text.trim().isEmpty,
      developer: _developer.text.trim().isEmpty ? null : _developer.text.trim(),
      clearDeveloper: _developer.text.trim().isEmpty,
      releaseDate: _releaseDate.text.trim().isEmpty
          ? null
          : _releaseDate.text.trim(),
      clearReleaseDate: _releaseDate.text.trim().isEmpty,
      wheel: _emptyToNull(_wheel.text),
      clearWheel: _wheel.text.trim().isEmpty,
      boxTexture: _emptyToNull(_boxTexture.text),
      clearBoxTexture: _boxTexture.text.trim().isEmpty,
      box3D: _emptyToNull(_box3D.text),
      clearBox3D: _box3D.text.trim().isEmpty,
      support2D: _emptyToNull(_support2D.text),
      clearSupport2D: _support2D.text.trim().isEmpty,
      fanart: _emptyToNull(_fanart.text),
      clearFanart: _fanart.text.trim().isEmpty,
      mixrbv: _emptyToNull(_mixrbv.text),
      clearMixrbv: _mixrbv.text.trim().isEmpty,
    );
  }

  static String? _emptyToNull(String value) =>
      value.trim().isEmpty ? null : value.trim();

  void _syncControllers(GameEntry game) {
    _name.text = game.name;
    _file.text = game.file;
    _sort.text = game.sort ?? '';
    _description.text = game.description ?? '';
    _cover.text = game.cover ?? '';
    _video.text = game.video ?? '';
    _launch.text = game.launch ?? '';
    _id.text = game.id ?? '';
    _developer.text = game.developer ?? '';
    _releaseDate.text = game.releaseDate ?? '';
    _wheel.text = game.wheel ?? '';
    _boxTexture.text = game.boxTexture ?? '';
    _box3D.text = game.box3D ?? '';
    _support2D.text = game.support2D ?? '';
    _fanart.text = game.fanart ?? '';
    _mixrbv.text = game.mixrbv ?? '';
  }

  Future<void> _save() async {
    var updated = _currentGame();
    final index = _gameIndex;
    if (index < 0) {
      // 条目已在外部（如被删除）消失，无法保存。
      _showMessage('该游戏条目已不存在，请返回后重新扫描游戏库');
      Navigator.of(context).pop(GameEditOutcome.cancelled);
      return;
    }
    // 以库中实际条目为基准：widget.game 可能是打开弹窗时的快照，
    // 之后被后台搜刮更新过（名称/封面已变），直接用旧名会找不到媒体目录。
    final stored = index >= 0 ? widget.platform.games[index] : widget.game;
    final newName = updated.name.trim();
    if (newName.isNotEmpty && newName != stored.name) {
      try {
        updated = await LibraryService.syncGameName(
          widget.platform,
          updated,
          newName,
          renameRom: await PreferencesService.renameRomOnSave,
          renameMedia: await PreferencesService.renameMediaOnSave,
        );
      } catch (e) {
        if (mounted) _showMessage('同步 ROM / 媒体文件名失败：$e');
        return;
      }
    }
    widget.platform.games[index] = updated;
    // 排序值改变后同步调整 [[games]] 在 TOML 中的先后位置。
    LibraryService.reorderGamesBySort(widget.platform);
    await TomlService.save(widget.platform);
    // 本游戏的启动模拟器覆盖随条目一起保存：覆盖按稳定 ID 存放，
    // 改名 / 改 ROM 路径后 key 会变，需要把旧 key 上的覆盖清掉。
    if (_overrideLoaded) {
      final oldKey = GameEmulatorService.keyOf(widget.platform, widget.game);
      final newKey = GameEmulatorService.keyOf(widget.platform, updated);
      if (oldKey != newKey) {
        await GameEmulatorService.instance.clear(oldKey);
      }
      await GameEmulatorService.instance.save(newKey, _override);
    }
    if (mounted) Navigator.of(context).pop(GameEditOutcome.saved);
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('删除游戏', style: TextStyle(color: AppTheme.textPrimary)),
        content: Text(
          '将从 retroengine.toml 中移除该条目，媒体文件也会一并删除（ROM 保留）。',
          style: TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('删除', style: TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final index = _gameIndex;
    if (index >= 0) {
      final removed = widget.platform.games.removeAt(index);
      await LibraryService.removeMedia(widget.platform, removed.name);
    }
    await TomlService.save(widget.platform);
    // 条目删除后本游戏的模拟器覆盖已无意义（且不会随条目的 UUID 复用）。
    await GameEmulatorService.instance.clear(
      GameEmulatorService.keyOf(widget.platform, widget.game),
    );
    if (mounted) Navigator.of(context).pop(GameEditOutcome.deleted);
  }

  /// 按类型删除媒体资源，并同步清空 TOML 中对应字段。
  Future<void> _deleteMedia() async {
    var cover = true;
    var video = true;
    var description = true;
    var resources = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text('删除媒体资源', style: TextStyle(color: AppTheme.textPrimary)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '选择要删除的内容：',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: AppTheme.accent,
                  title: Text(
                    '封面图片',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
                  ),
                  value: cover,
                  onChanged: (v) => setDialogState(() => cover = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: AppTheme.accent,
                  title: Text(
                    '游戏视频',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
                  ),
                  value: video,
                  onChanged: (v) => setDialogState(() => video = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: AppTheme.accent,
                  title: Text(
                    '其他图片资源（wheel/fanart 等）',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
                  ),
                  value: resources,
                  onChanged: (v) => setDialogState(() => resources = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: AppTheme.accent,
                  title: Text(
                    '游戏简介',
                    style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
                  ),
                  value: description,
                  onChanged: (v) =>
                      setDialogState(() => description = v ?? true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text('删除', style: TextStyle(color: AppTheme.danger)),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    if (!cover && !video && !description && !resources) {
      _showMessage('请至少选择一项要删除的内容');
      return;
    }

    final index = _gameIndex;
    if (index >= 0 && (cover || video || resources)) {
      await LibraryService.deleteMediaFiles(
        widget.platform,
        widget.platform.games[index].name,
        cover: cover,
        video: video,
        resources: resources,
      );
    }
    if (index >= 0) {
      widget.platform.games[index] = widget.platform.games[index].copyWith(
        clearCover: cover,
        clearVideo: video,
        clearDescription: description,
        clearWheel: resources,
        clearBoxTexture: resources,
        clearBox3D: resources,
        clearSupport2D: resources,
        clearFanart: resources,
        clearMixrbv: resources,
      );
    }
    widget.platform.hasToml = true;
    await TomlService.save(widget.platform);
    if (!mounted) return;
    if (index >= 0 && index < widget.platform.games.length) {
      setState(() => _syncControllers(widget.platform.games[index]));
    }
    _showMessage('所选媒体内容已删除，点击保存写入 retroengine.toml');
  }

  void _showMessage(String message) {
    if (!mounted) return;
    AppToast.show(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    // 宽屏（平板横屏 / 桌面）才用大对话框，窄屏保留边距；
    // 高度小于 480 时（手机横屏）进一步压掉上下留白。
    final wide = size.width >= 900;
    final shortScreen = size.height < 480;
    return Dialog(
      backgroundColor: AppTheme.surface,
      insetPadding: EdgeInsets.symmetric(
        horizontal: wide ? 24 : 16,
        vertical: shortScreen ? 8 : 16,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: wide ? 1080 : 720,
          maxHeight: size.height * (shortScreen ? 0.96 : 0.9),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(),
            const Divider(height: 1),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const padding = EdgeInsets.fromLTRB(16, 12, 16, 0);
                  // 双列：左列信息/启动/封面，右列详情/资源，两列顶端对齐，
                  // 与设置页的卡片式分组保持一致。
                  final twoColumn = constraints.maxWidth >= 620;
                  return SingleChildScrollView(
                    padding: padding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildScrapeProgress(),
                        if (twoColumn)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _basicCard(),
                                    _launchCard(),
                                    _coverCard(),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [_detailCard(), _resourceCard()],
                                ),
                              ),
                            ],
                          )
                        else ...[
                          _basicCard(),
                          _launchCard(),
                          _detailCard(),
                          _coverCard(),
                          _resourceCard(),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Row(
                children: [
                  ConsoleActionButton(
                    label: '删除游戏',
                    icon: Icons.delete_outline_rounded,
                    variant: ConsoleButtonVariant.danger,
                    enabled: !_busy,
                    onTap: _delete,
                  ),
                  const Spacer(),
                  ConsoleActionButton(
                    label: '取消',
                    action: GamepadAction.back,
                    onTap: () =>
                        Navigator.of(context).pop(GameEditOutcome.cancelled),
                  ),
                  const SizedBox(width: 8),
                  ConsoleActionButton(
                    label: '保存',
                    action: GamepadAction.open,
                    icon: Icons.save_outlined,
                    variant: ConsoleButtonVariant.primary,
                    enabled: !_busy,
                    onTap: _save,
                  ),
                ],
              ),
            ),
            GamepadHintBar(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              hints: const [
                GamepadHint('展开/收起分组', glyph: '↑↓'),
                GamepadHint('保存', action: GamepadAction.open),
                GamepadHint('关闭', action: GamepadAction.back),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 顶部标题栏：标题 + 当前 ROM + 常用操作（手动搜刮、删除媒体）。
  /// 窄屏下搜索按钮退化为图标，避免标题被挤没。
  Widget _header() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 480;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Row(
            children: [
              Icon(Icons.edit_note, size: 20, color: AppTheme.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '编辑游戏',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      _romPathHint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (compact)
                IconButton(
                  tooltip: '手动搜刮',
                  icon: const Icon(Icons.search, size: 20),
                  onPressed: _busy ? null : _showManualSearch,
                )
              else
                FilledButton.icon(
                  onPressed: _busy ? null : _showManualSearch,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  icon: const Icon(Icons.search, size: 16),
                  label: const Text('手动搜刮'),
                ),
              IconButton(
                tooltip: '删除媒体资源',
                icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                onPressed: _busy ? null : _deleteMedia,
              ),
              IconButton(
                tooltip: '关闭',
                icon: const Icon(Icons.close, size: 20),
                onPressed: () =>
                    Navigator.of(context).pop(GameEditOutcome.cancelled),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 弹窗内的一个可折叠分组。
  ///
  /// 原来每张卡片都把输入框一次性铺满，手柄要按十几次方向键才能从名称走到
  /// 「其它媒体资源」。改成和设置页一致的折叠分组后：
  /// - 折叠状态一屏能看全所有分组，↑/↓ 快速定位；
  /// - A 展开，焦点自动落进该组的第一个输入框；
  /// - 再按 A / 点击标题折回，焦点回到标题行。
  ///
  /// 外层 [FocusScrollAnchor] 负责在焦点深入长列表时把目标滚进可视区。
  Widget _card(
    String title, {
    IconData? icon,
    String? summary,
    bool expanded = false,
    required List<Widget> children,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: FocusScrollAnchor(
        child: GlassExpansionCard(
          key: ValueKey('edit-section-$title'),
          title: title,
          icon: icon,
          summary: summary,
          initiallyExpanded: expanded,
          // 默认展开的那一组同时作为弹窗的初始焦点，进页面就能直接改名称。
          autofocus: expanded,
          contentPadding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          children: children,
        ),
      ),
    );
  }

  /// 基本信息：名称、ROM、排序与唯一 ID。
  Widget _basicCard() {
    return _card(
      '基本信息',
      icon: Icons.description_outlined,
      summary: '名称 / ROM / 排序 / ID',
      expanded: true,
      children: [
        _field(
          '游戏名称',
          _name,
          icon: Icons.title_outlined,
          trailing: _translateButton(
            tooltip: '翻译名称（含中文译英，否则译中）',
            onPressed: _busy
                ? null
                : () => _translateField(_name, title: '翻译名称', maxLines: 2),
          ),
        ),
        _field('ROM 文件（相对路径）', _file, icon: Icons.folder_outlined),
        _field('排序', _sort, icon: Icons.sort_outlined),
        _field('ID（UUID）', _id, icon: Icons.fingerprint_outlined),
      ],
    );
  }

  /// 启动设置：平台/ROM 位置与模拟器选择，改动立即生效。
  Widget _launchCard() {
    return _card(
      '启动设置',
      icon: Icons.play_circle_outline,
      summary: '模拟器 / 启动指令',
      children: [
        _romInfo(),
        _emulatorTile(),
        _gameEmulatorTile(),
        _field('启动指令', _launch, icon: Icons.terminal_outlined),
      ],
    );
  }

  /// 封面与视频：两者都是单一路径，单独成卡，避免和资源列表混在一起。
  Widget _coverCard() {
    return _card(
      '封面与视频',
      icon: Icons.image_outlined,
      summary: 'cover / box2D / video',
      children: [
        _field('封面路径（cover / box2D）', _cover, icon: Icons.image_outlined),
        _field('视频路径（video）', _video, icon: Icons.movie_outlined),
      ],
    );
  }

  /// 详情信息：开发商、发售日期与简介。
  Widget _detailCard() {
    return _card(
      '详情信息',
      icon: Icons.info_outline,
      summary: '开发商 / 发售日 / 简介',
      children: [
        _field('开发商（developpeur）', _developer, icon: Icons.business_outlined),
        _field('发售日期（dates）', _releaseDate, icon: Icons.event_outlined),
        Row(
          children: [
            Text(
              '游戏简介',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
            const Spacer(),
            _translateButton(
              tooltip: '翻译为中文',
              onPressed: _busy
                  ? null
                  : () => _translateField(
                      _description,
                      forceChinese: true,
                      title: '翻译简介',
                      maxLines: 10,
                    ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _FieldFocusGlow(
            builder: (node) => TextField(
              focusNode: node,
              controller: _description,
              maxLines: 8,
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              decoration: const InputDecoration(hintText: '搜刮或手动填写游戏简介…'),
            ),
          ),
        ),
      ],
    );
  }

  /// 其它媒体资源路径（wheel / 卡带盒 / 3D 封面等）。
  Widget _resourceCard() {
    return _card(
      '其它媒体资源',
      icon: Icons.perm_media_outlined,
      summary: '${GameResourceTags.tags.length} 项资源路径',
      children: [
        for (final tag in GameResourceTags.tags)
          _field(
            '${ResourceFields.labelOf(tag)} 路径',
            _resourceControllers[tag]!,
            icon: _resourceIcons[tag],
          ),
      ],
    );
  }

  /// 平台与 ROM 位置：原先显示在详情页信息栏底部，现在统一放在编辑弹窗，
  /// 便于复制 / 核对实际启动的文件。
  Widget _romInfo() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.sports_esports_outlined,
                  size: 14,
                  color: AppTheme.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    widget.platform.platform,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            // ROM 输入框内容随输入变化，这里只让该行参与重建。
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _file,
              builder: (context, value, _) {
                final file = value.text.trim();
                final absolute = file.isEmpty
                    ? '（未填写 ROM 文件）'
                    : p.join(widget.platform.directory, file);
                return SelectableText(
                  absolute,
                  maxLines: 2,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                    height: 1.45,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 平台默认模拟器（改动会写入平台配置，影响该平台的其它游戏）。
  Widget _emulatorTile() {
    final label = _emulator == null
        ? '未设置，启动时提示选择'
        : '${_emulator!.label}${_emulator!.core == null ? '' : ' · ${_emulator!.core}'}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: OutlinedButton.icon(
        onPressed: _busy ? null : _pickEmulator,
        icon: const Icon(Icons.dns_outlined, size: 18),
        label: Text(
          '平台默认：$label',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  /// 本游戏的启动模拟器：跟随平台默认，或单独指定模拟器 / 核心 / 启动参数。
  Widget _gameEmulatorTile() {
    final override = _override;
    final following = override == null || override.isEmpty;
    final parts = <String>[
      if (!following && (override.emulator?.label ?? '').isNotEmpty)
        override.emulator!.label,
      if (!following && (override.core ?? '').isNotEmpty) '核心 ${override.core}',
      if (!following && (override.args ?? '').isNotEmpty) '含启动参数',
    ];
    final label = following ? '跟随平台默认' : parts.join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: OutlinedButton.icon(
        onPressed: _busy ? null : _pickGameEmulator,
        style:
            OutlinedButton.styleFrom(
              foregroundColor: following ? null : AppTheme.accent,
            ).copyWith(
              // 自定义了 idle 描边后，主题里的焦点描边会被覆盖掉；
              // 这里按状态返回，焦点态仍然用加粗的强调色框出来。
              side: WidgetStateProperty.resolveWith((states) {
                final focused = states.contains(WidgetState.focused);
                return BorderSide(
                  color: focused
                      ? AppTheme.accent
                      : (following ? AppTheme.border : AppTheme.accent),
                  width: focused ? 2 : 1,
                );
              }),
            ),
        icon: const Icon(Icons.tune, size: 18),
        label: Text(
          '本游戏启动：${label.isEmpty ? "自定义" : label}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  /// 当前游戏的后台搜刮进度：阶段文字 + 真实下载百分比。
  Widget _buildScrapeProgress() {
    final state = _remoteStatus ?? (_busy ? _status : null);
    if (state == null) return const SizedBox.shrink();
    final failed = state.startsWith('失败');
    final done = state == '已完成';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  failed
                      ? Icons.error_outline
                      : (done ? Icons.check_circle_outline : Icons.download),
                  size: 15,
                  color: failed
                      ? AppTheme.danger
                      : (done ? AppTheme.success : AppTheme.accent),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    done ? '后台下载完成，资料已更新' : state,
                    style: TextStyle(
                      color: failed ? AppTheme.danger : AppTheme.textPrimary,
                      fontSize: 12,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            if (!done && !failed) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: _remoteProgress > 0 ? _remoteProgress : null,
                minHeight: 3,
                backgroundColor: AppTheme.border,
                valueColor: AlwaysStoppedAnimation<Color>(AppTheme.accent),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static const Map<String, IconData> _resourceIcons = <String, IconData>{
    'wheel': Icons.view_carousel_outlined,
    'box-texture': Icons.inventory_2_outlined,
    'box-3D': Icons.view_in_ar_outlined,
    'support-2D': Icons.sd_card_outlined,
    'fanart': Icons.palette_outlined,
    'mixrbv': Icons.photo_library_outlined,
  };

  /// TOML 标签 → 对应路径输入框。
  Map<String, TextEditingController> get _resourceControllers =>
      <String, TextEditingController>{
        'wheel': _wheel,
        'box-texture': _boxTexture,
        'box-3D': _box3D,
        'support-2D': _support2D,
        'fanart': _fanart,
        'mixrbv': _mixrbv,
      };

  Widget _field(
    String label,
    TextEditingController controller, {
    IconData? icon,
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      // 输入框自己只有一圈 2px 的强调色描边，深色毛玻璃上还是不够显眼；
      // 外层再罩一层焦点光晕，并且回车 / A 键进入编辑后能一眼看出在哪一格。
      child: _FieldFocusGlow(
        builder: (node) => TextField(
          focusNode: node,
          controller: controller,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: label,
            labelStyle: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            prefixIcon: icon == null
                ? null
                : Icon(icon, size: 18, color: AppTheme.textSecondary),
            suffixIcon: trailing,
          ),
        ),
      ),
    );
  }

  Widget _translateButton({
    required VoidCallback? onPressed,
    String tooltip = '翻译',
  }) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 18,
      color: AppTheme.textSecondary,
      icon: const Icon(Icons.translate),
      onPressed: onPressed,
    );
  }

  /// 翻译指定输入框的内容，结果以弹窗展示，用户确认并（可修改后）应用才写回。
  ///
  /// [forceChinese] 为 true 时始终译为中文（用于简介）；否则按内容自动判断方向。
  Future<void> _translateField(
    TextEditingController controller, {
    bool forceChinese = false,
    String title = '翻译结果',
    int maxLines = 3,
  }) async {
    final text = controller.text.trim();
    if (text.isEmpty) {
      _showMessage('没有可翻译的内容');
      return;
    }

    final toChinese = forceChinese || !TranslationService.containsChinese(text);
    setState(() {
      _busy = true;
      _status = toChinese ? '正在翻译为中文…' : '正在翻译为英文…';
    });

    try {
      final translated = toChinese
          ? await TranslationService.toChinese(text)
          : await TranslationService.toEnglish(text);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = null;
      });

      // 先预览再应用：取消则保留原文，应用则写入（可在弹窗内修改）。
      final applied = await showTranslationResultDialog(
        context,
        original: text,
        translated: translated,
        title: title,
        directionLabel: toChinese ? '译文：中文' : '译文：英文',
        maxLines: maxLines,
      );
      if (!mounted || applied == null || applied.isEmpty) return;
      controller.text = applied;
      _showMessage('已应用翻译，可继续修改后保存');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = null;
      });
      _showMessage('翻译失败：$e');
    }
  }

  Future<void> _scrape({
    required String manualQuery,
    ScrapeOptions? options,
    String? translatedName,
  }) async {
    final romPath = p.join(widget.platform.directory, _file.text.trim());
    if (!await File(romPath).exists()) {
      _showMessage('ROM 文件不存在：$_romPathHint');
      return;
    }

    setState(() {
      _busy = true;
      _status = '正在搜索：$manualQuery';
    });

    try {
      final service = await _service();
      final systemId = PlatformCatalog.ssIdFor(widget.platform.platform);
      final candidates = await service.searchByName(manualQuery, systemId);

      if (!mounted) return;
      setState(() => _busy = false);

      if (candidates.isEmpty) {
        _showMessage('没有找到匹配的游戏，请尝试手动搜索');
        return;
      }
      // 搜索结果全部展示，由用户手动选择要使用的条目。
      _showCandidates(candidates, options, translatedName);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
        _showMessage('搜刮失败：$e');
      }
    }
  }

  /// 搜刮前确认是否把翻译后的英文名写为游戏名称（默认不应用）。
  Future<bool> _confirmTranslatedName({
    required String translatedName,
    required String currentName,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '应用翻译后的名称？',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: Text(
          '搜索使用的英文名：$translatedName\n'
          '当前游戏名称：$currentName\n\n'
          '默认保留当前名称。',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('不应用'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    // 点击遮罩或返回键视为「不应用」。
    return result ?? false;
  }

  /// 选定候选后交给后台队列下载，弹窗不阻塞、不弹遮罩。
  Future<void> _apply(
    ScrapeCandidate candidate,
    ScrapeOptions? options,
    String? translatedName,
  ) async {
    final currentName = _currentGame().name;
    var applyTranslatedName = false;
    if (translatedName != null &&
        translatedName.isNotEmpty &&
        translatedName != currentName) {
      applyTranslatedName = await _confirmTranslatedName(
        translatedName: translatedName,
        currentName: currentName,
      );
      if (!mounted) return;
    }

    // 未在手动搜索弹窗中单独选择时，使用设置页保存的搜刮内容。
    final effective =
        options ?? ScrapeOptions.of(await PreferencesService.scrapeFields);

    BackgroundScrapeService.instance.enqueueCandidate(
      platform: widget.platform,
      game: _currentGame(),
      candidate: candidate,
      systemId: PlatformCatalog.ssIdFor(widget.platform.platform),
      options: effective,
      // 使用过翻译名但选择「不应用」时，保留原游戏名。
      renameGame: translatedName == null || applyTranslatedName,
      nameOverride: applyTranslatedName ? translatedName : null,
    );
    if (!mounted) return;
    setState(() {
      _remoteStatus = '排队中…';
      _remoteProgress = 0;
    });
    _showMessage('已提交到后台下载，进度显示在弹窗顶部');
  }

  /// 缩略图请求头：ScreenScraper 的媒体服务会拒绝默认的 Dart User-Agent。
  static const Map<String, String> _imageHeaders = <String, String>{
    'User-Agent': 'RetroEngine/1.0 (android)',
    'Accept': 'image/*,*/*',
    'Referer': 'https://screenscraper.fr/',
  };

  /// 搜刮候选的封面缩略图（加载中显示进度，失败才退回占位图标）。
  Widget _candidateCover(String? url, {double width = 46, double height = 60}) {
    Widget fallback() => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(
        Icons.image_not_supported_outlined,
        size: 18,
        color: AppTheme.textSecondary,
      ),
    );
    Widget loading() => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(6),
      ),
      alignment: Alignment.center,
      child: SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: AppTheme.textSecondary,
        ),
      ),
    );
    // 统一走 https 绝对地址：明文 http 在 Android 9+ 会被系统拦截。
    final src = ScreenscraperService.normalizeMediaUrl(url);
    if (src == null) return fallback();
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(
        src,
        width: width,
        height: height,
        fit: BoxFit.cover,
        headers: _imageHeaders,
        // 缩略图只需要几十像素，按 3 倍密度解码，避免整张大图占用内存。
        cacheWidth: (width * 3).round(),
        errorBuilder: (_, __, ___) => fallback(),
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : loading(),
      ),
    );
  }

  /// 从发售日期里取出年份，用于候选列表快速判断版本。
  static String? _candidateYear(ScrapeCandidate candidate) {
    final raw = candidate.releaseDate?.trim() ?? '';
    if (raw.isEmpty) return null;
    final match = RegExp(r'(19|20)\d{2}').firstMatch(raw);
    return match?.group(0);
  }

  Widget _previewLine(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 46,
          child: Text(
            label,
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11.5),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
          ),
        ),
      ],
    ),
  );

  /// 应用前的预览：封面大图 + 年份/开发商/地区/系统，确认后才提交下载。
  Future<void> _previewCandidate(
    ScrapeCandidate candidate,
    ScrapeOptions? options,
    String? translatedName,
  ) async {
    final year = _candidateYear(candidate);
    final applied = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '确认搜刮结果',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: SingleChildScrollView(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _candidateCover(candidate.coverUrl, width: 116, height: 152),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      candidate.name,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _previewLine('年份', year ?? '未知'),
                    _previewLine('开发商', candidate.developer ?? '未知'),
                    _previewLine('地区', candidate.region ?? '未知'),
                    _previewLine('平台', candidate.systemName ?? '未知'),
                    const SizedBox(height: 10),
                    Text(
                      '应用后将后台下载封面与元数据，同名文件会按搜刮选项覆盖。',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('再看看'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('应用此结果'),
          ),
        ],
      ),
    );
    if (applied != true || !mounted) return;
    await _apply(candidate, options, translatedName);
  }

  void _showCandidates(
    List<ScrapeCandidate> candidates,
    ScrapeOptions? options,
    String? translatedName,
  ) {
    // 仅用于辅助识别结果的译名缓存，不写入游戏库；保存前可在编辑弹窗修改。
    final translations = <String, String>{};
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '选择匹配的游戏（共 ${candidates.length} 条）',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '点按条目可先预览封面、年份与开发商，再决定是否应用',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = candidates[index];
                    final translated = translations[item.gameId];
                    final year = _candidateYear(item);
                    final metaLine = <String>[
                      if (year != null) year,
                      if (item.developer != null && item.developer!.isNotEmpty)
                        item.developer!,
                      if (item.region != null && item.region!.isNotEmpty)
                        item.region!,
                    ].join(' · ');
                    return InkWell(
                      onTap: () {
                        Navigator.pop(sheetContext);
                        _previewCandidate(item, options, translatedName);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _candidateCover(item.coverUrl),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AppTheme.textPrimary,
                                      fontSize: 14,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  if (metaLine.isNotEmpty)
                                    Text(
                                      metaLine,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: AppTheme.textSecondary,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  if (item.systemName != null &&
                                      item.systemName!.isNotEmpty)
                                    Text(
                                      item.systemName!,
                                      style: TextStyle(
                                        color: AppTheme.textSecondary,
                                        fontSize: 11,
                                      ),
                                    ),
                                  if (translated != null)
                                    Text(
                                      translated,
                                      style: TextStyle(
                                        color: AppTheme.accent,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: '翻译名称',
                                  iconSize: 18,
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.translate),
                                  onPressed: () async {
                                    // 记住当前弹层路由，返回后据此判断弹层是否已被关闭。
                                    final route = ModalRoute.of(sheetContext);
                                    try {
                                      final text =
                                          await TranslationService.autoTranslate(
                                            item.name,
                                          );
                                      if (route != null && !route.isCurrent) {
                                        return;
                                      }
                                      // ignore: use_build_context_synchronously
                                      final applied =
                                          await showTranslationResultDialog(
                                            sheetContext,
                                            original: item.name,
                                            translated: text,
                                            title: '翻译名称',
                                            directionLabel:
                                                TranslationService.containsChinese(
                                                  item.name,
                                                )
                                                ? '译文：英文'
                                                : '译文：中文',
                                            maxLines: 2,
                                          );
                                      if (applied == null || applied.isEmpty) {
                                        return;
                                      }
                                      if (route != null && !route.isCurrent) {
                                        return;
                                      }
                                      setSheetState(
                                        () =>
                                            translations[item.gameId] = applied,
                                      );
                                    } catch (e) {
                                      if (route != null && route.isCurrent) {
                                        AppToast.show(
                                          sheetContext,
                                          '翻译失败：$e',
                                          icon: Icons.error_outline,
                                          color: AppTheme.danger,
                                        );
                                      }
                                    }
                                  },
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    minimumSize: const Size(0, 30),
                                  ),
                                  onPressed: () {
                                    Navigator.pop(sheetContext);
                                    _apply(item, options, translatedName);
                                  },
                                  child: const Text(
                                    '应用',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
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

  Future<void> _showManualSearch() async {
    // 勾选项默认取设置页「搜刮选项」中保存的内容。
    final preset = await PreferencesService.scrapeFields;
    if (!mounted) return;
    final controller = TextEditingController(text: _name.text);
    String? error;
    var translating = false;
    final selected = <String>{...preset};
    // 记录搜索框内容是否来自「翻译」，用于搜刮前询问是否应用译名。
    String? translatedName;

    final result = await showDialog<_ManualSearchResult>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '按名称搜索',
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  style: TextStyle(color: AppTheme.textPrimary),
                  decoration: const InputDecoration(hintText: '输入游戏名称'),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: translating
                          ? null
                          : () async {
                              final text = controller.text.trim();
                              if (text.isEmpty) return;
                              final route = ModalRoute.of(context);
                              setDialogState(() {
                                translating = true;
                                error = null;
                              });
                              try {
                                final translated =
                                    await TranslationService.autoTranslate(
                                      text,
                                    );
                                if (route != null && !route.isCurrent) return;
                                if (!mounted) return;
                                // 弹窗确认（可修改）后再写回输入框。
                                final applied =
                                    await showTranslationResultDialog(
                                      context,
                                      original: text,
                                      translated: translated,
                                      title: '翻译搜索结果',
                                      directionLabel:
                                          TranslationService.containsChinese(
                                            text,
                                          )
                                          ? '译文：英文'
                                          : '译文：中文',
                                      maxLines: 2,
                                    );
                                if (applied != null && applied.isNotEmpty) {
                                  controller.text = applied;
                                  translatedName = applied;
                                }
                              } catch (e) {
                                error = e.toString();
                              } finally {
                                if (route == null || route.isCurrent) {
                                  setDialogState(() => translating = false);
                                }
                              }
                            },
                      icon: translating
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.accent,
                              ),
                            )
                          : const Icon(Icons.translate, size: 16),
                      label: const Text('翻译'),
                    ),
                    Expanded(
                      child: Text(
                        '含中文译英，否则译中',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '选择要搜刮的内容',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                ),
                ...ResourceFields.all.map(
                  (field) => CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: AppTheme.accent,
                    title: Text(
                      ResourceFields.labelOf(field),
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 13,
                      ),
                    ),
                    value: selected.contains(field),
                    onChanged: (v) => setDialogState(() {
                      if (v == true) {
                        selected.add(field);
                      } else {
                        selected.remove(field);
                      }
                    }),
                  ),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      error!,
                      style: TextStyle(color: AppTheme.danger, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                final query = controller.text.trim();
                if (query.isEmpty) return;
                if (selected.isEmpty) {
                  setDialogState(() => error = '请至少选择一项要搜刮的内容');
                  return;
                }
                // 只有翻译出英文名时才在选定结果后询问是否应用为游戏名。
                final translated =
                    translatedName != null &&
                        !TranslationService.containsChinese(query)
                    ? query
                    : null;
                Navigator.pop(
                  dialogContext,
                  _ManualSearchResult(
                    query,
                    ScrapeOptions.of(selected),
                    translated,
                  ),
                );
              },
              child: const Text('搜索'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    await _scrape(
      manualQuery: result.query,
      options: result.options,
      translatedName: result.translatedName,
    );
  }
}

/// 输入框焦点光晕。
///
/// [TextField] 的焦点反馈只有描边变色（[InputDecorationTheme] 里那 2px），
/// 在深色毛玻璃 + 密集表单里很容易看丢。这里在输入框外面再罩一层强调色发光，
/// 焦点位置一眼可见；内部节点由调用方通过 builder 拿到，便于把焦点送进来。
class _FieldFocusGlow extends StatefulWidget {
  const _FieldFocusGlow({required this.builder});

  /// 用传入的焦点节点构建输入框。
  final Widget Function(FocusNode focusNode) builder;

  @override
  State<_FieldFocusGlow> createState() => _FieldFocusGlowState();
}

class _FieldFocusGlowState extends State<_FieldFocusGlow> {
  final FocusNode _node = FocusNode(debugLabel: 'edit-field');
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: AppFocusRing.duration,
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: _focused
            ? <BoxShadow>[
                BoxShadow(
                  color: AppTheme.accent.withValues(alpha: 0.38),
                  blurRadius: 14,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) {
          if (focused == _focused) return;
          setState(() => _focused = focused);
        },
        child: widget.builder(_node),
      ),
    );
  }
}
