import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/gamepad_binding.dart';
import '../models/resource_fields.dart';
import '../services/gamepad_binding_service.dart';
import '../services/library_controller.dart';
import '../services/library_service.dart';
import '../services/preferences_service.dart';
import '../services/screenscraper_service.dart';
import '../services/settings_backup_service.dart';
import '../theme.dart';
import '../theme_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/permission_dialog.dart';
import '../widgets/settings/settings_nav.dart';
import 'file_browser_screen.dart';
import 'library_edit_screen.dart';
import 'storage_analysis_screen.dart';

class SettingsScreen extends StatefulWidget {
  final ValueChanged<String> onLibraryChanged;

  const SettingsScreen({super.key, required this.onLibraryChanged});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  final _devIdController = TextEditingController();
  final _devPasswordController = TextEditingController();
  final _userController = TextEditingController();
  final _passwordController = TextEditingController();
  final _translateKeyController = TextEditingController();
  String? _libraryPath;
  String? _language;
  Set<String> _scrapeFields = <String>{...ResourceFields.defaults};
  Set<String> _detailFields = <String>{...ResourceFields.defaults};
  bool _autoId = true;
  bool _renameRom = true;
  bool _renameMedia = true;
  bool _showRecentCategory = true;
  bool _showFavoriteCategory = true;
  MotionLevel _motion = MotionLevel.full;
  GamepadBindings _bindings = GamepadBindings.defaults;
  String _gamepadHint = 'auto';
  bool _obscure = true;
  bool _obscureDev = true;
  bool _testing = false;
  int _videoDelay = 2;

  /// 主界面自定义背景图的绝对路径；null 表示使用默认背景。
  String? _backgroundImage;

  /// 当前分组，默认落在「游戏库」——首次配置完向导后回来最常看的状态。
  SettingsGroup _group = SettingsGroup.library;

  /// 设置卡片列表的滚动控制：切换分组时回到顶部，
  /// 否则从「高级」这类短分组切回长分组会停在上一次的滚动位置。
  final ScrollController _scrollController = ScrollController();

  /// 是否因缺少权限而等待用户从系统设置返回后自动继续选择目录。
  bool _pendingPick = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _devIdController.dispose();
    _devPasswordController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _translateKeyController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _pendingPick) {
      _pendingPick = false;
      _resumePickLibrary();
    }
  }

  /// 授权返回后：已授权则自动继续打开目录选择器，否则提示一次。
  Future<void> _resumePickLibrary() async {
    if (!mounted) return;
    if (!await LibraryService.hasStorageAccess()) {
      if (mounted) _showMessage('尚未开启“所有文件访问权限”，请重试');
      return;
    }
    if (mounted) await _pickLibrary();
  }

  Future<void> _load() async {
    final path = await PreferencesService.libraryPath;
    final devId = await PreferencesService.ssDevId;
    final devPassword = await PreferencesService.ssDevPassword;
    final user = await PreferencesService.ssUsername;
    final password = await PreferencesService.ssPassword;
    final language = await PreferencesService.language;
    final scrapeFields = await PreferencesService.scrapeFields;
    final detailFields = await PreferencesService.detailFields;
    final autoId = await PreferencesService.autoId;
    final renameRom = await PreferencesService.renameRomOnSave;
    final renameMedia = await PreferencesService.renameMediaOnSave;
    final showRecent = await PreferencesService.showRecentCategory;
    final showFavorite = await PreferencesService.showFavoriteCategory;
    final motion = MotionLevel.fromId(await PreferencesService.motionLevel);
    final bindings = await GamepadBindingService.instance.load();
    final gamepadHint = await PreferencesService.gamepadHint;
    final translateKey = await PreferencesService.translateKey;
    final videoDelay = await PreferencesService.videoAutoPlayDelay;
    final backgroundImage = await PreferencesService.backgroundImage;
    if (!mounted) return;
    // 偏好是权威值：以它为准，避免全局状态与设置页展示不一致。
    ThemeController.instance.motionLevel = motion;
    AppTheme.motionScale.value = motion.scale;
    AppTheme.reduceMotion.value = motion.disablesAnimation;
    AppTheme.backgroundMotion.value = motion == MotionLevel.full;
    setState(() {
      _libraryPath = path;
      _devIdController.text = devId;
      _devPasswordController.text = devPassword;
      _userController.text = user ?? '';
      _passwordController.text = password;
      _translateKeyController.text = translateKey;
      _language = language;
      _scrapeFields = scrapeFields;
      _detailFields = detailFields;
      _autoId = autoId;
      _renameRom = renameRom;
      _renameMedia = renameMedia;
      _showRecentCategory = showRecent;
      _showFavoriteCategory = showFavorite;
      _motion = motion;
      _bindings = bindings;
      _gamepadHint = gamepadHint;
      _videoDelay = videoDelay;
      _backgroundImage = backgroundImage;
    });
    // 背景图是全局状态，由主界面背景直接监听，改完立即生效。
    AppTheme.backgroundImage.value = backgroundImage;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('设置'),
        actions: [
          IconButton(
            tooltip: '恢复默认设置',
            onPressed: _restoreDefaults,
            icon: const Icon(Icons.settings_backup_restore),
          ),
        ],
      ),
      body: SafeArea(
        child: AppTheme.backdrop(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 宽屏（平板 / 横屏）用左侧分组栏，窄屏用横向分组条，
              // 360dp 竖屏下不牺牲正文宽度。
              final wide = constraints.maxWidth >= 700;
              final content = _contentList(showStrip: !wide);
              if (!wide) return content;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 188,
                    child: SettingsGroupRail(
                      value: _group,
                      onChanged: _selectGroup,
                    ),
                  ),
                  Expanded(child: content),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _contentList({required bool showStrip}) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 设置卡片大多只有一两行，单列排布会把纵向空间全部浪费在留白上。
        // 宽度足够时改为双列：矮卡片并排，长卡片（带路径、列表、多按钮）仍独占整行。
        final twoColumn = constraints.maxWidth >= 640;
        return ListView(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 110),
          children: [
            if (showStrip)
              SettingsGroupStrip(value: _group, onChanged: _selectGroup),
            ..._layoutCards(_groupCards(), twoColumn: twoColumn),
          ],
        );
      },
    );
  }

  /// 切换设置分组：回到列表顶部，避免从短分组切回长分组时停在中间。
  void _selectGroup(SettingsGroup value) {
    if (value == _group) return;
    setState(() => _group = value);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  /// 当前分组对应的卡片（不含间距，由 [_layoutCards] 统一排布）。
  List<_SettingCard> _groupCards() {
    switch (_group) {
      case SettingsGroup.library:
        return [
          _SettingCard(_libraryCard(), fullWidth: true, weight: 6),
          _SettingCard(_storageCard(), fullWidth: true, weight: 3),
        ];
      case SettingsGroup.appearance:
        return [
          _SettingCard(_appearanceCard(), weight: 9),
          _SettingCard(_motionCard(), weight: 4),
          // 按键映射是一长串列表，双列会挤到换行，独占整行。
          _SettingCard(_gamepadCard(), fullWidth: true, weight: 8),
        ];
      case SettingsGroup.scrape:
        return [
          _SettingCard(_accountCard(), weight: 5),
          _SettingCard(_translateCard(), weight: 5),
          _SettingCard(_optionsCard(), fullWidth: true, weight: 9),
        ];
      case SettingsGroup.detail:
        return [_SettingCard(_detailCard(), fullWidth: true, weight: 6)];
      case SettingsGroup.advanced:
        return [_SettingCard(_backupCard(), weight: 5)];
    }
  }

  /// 把卡片排成单列或双列。
  ///
  /// 双列时只对相邻的「矮卡片」并排：遇到 [fullWidth] 卡片先结束当前双列块，
  /// 再输出整行卡片，保持原有先后顺序。
  List<Widget> _layoutCards(
    List<_SettingCard> cards, {
    required bool twoColumn,
  }) {
    if (!twoColumn) {
      return [
        for (var i = 0; i < cards.length; i++) ...[
          if (i > 0) const SizedBox(height: 14),
          cards[i].child,
        ],
      ];
    }
    final out = <Widget>[];
    var pending = <_SettingCard>[];
    void flush() {
      if (pending.isEmpty) return;
      if (out.isNotEmpty) out.add(const SizedBox(height: 14));
      out.add(_twoColumnRow(pending));
      pending = <_SettingCard>[];
    }

    for (final card in cards) {
      if (card.fullWidth) {
        flush();
        if (out.isNotEmpty) out.add(const SizedBox(height: 14));
        out.add(card.child);
      } else {
        pending.add(card);
      }
    }
    flush();
    return out;
  }

  /// 双列块：按估算高度把卡片分到较矮的一列，避免一列很长、另一列空荡。
  Widget _twoColumnRow(List<_SettingCard> cards) {
    final columns = <List<_SettingCard>>[<_SettingCard>[], <_SettingCard>[]];
    final heights = <int>[0, 0];
    for (final card in cards) {
      final target = heights[0] <= heights[1] ? 0 : 1;
      columns[target].add(card);
      heights[target] += card.weight;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < columns.length; i++) ...[
          if (i > 0) const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var j = 0; j < columns[i].length; j++) ...[
                  if (j > 0) const SizedBox(height: 14),
                  columns[i][j].child,
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 游戏库相关设置默认展开，减少每次进入后还要手动点开折叠卡片的操作。
  Widget _libraryCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-library'),
      title: '游戏库',
      icon: Icons.folder_shared_outlined,
      initiallyExpanded: true,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            _libraryPath ?? '尚未绑定游戏库总目录',
            style: TextStyle(
              color: _libraryPath == null
                  ? AppTheme.textSecondary
                  : AppTheme.textPrimary,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _pickLibrary,
              icon: const Icon(Icons.folder_open, size: 16),
              label: const Text('选择目录'),
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
            ),
            const SizedBox(width: 10),
            TextButton.icon(
              onPressed: _libraryPath == null ? null : _rescanLibrary,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('重新扫描'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '选择目录后立即生效；「重新扫描」用于手动发现新增或删除的 ROM。',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
        const SizedBox(height: 12),
        Material(
          color: AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _libraryPath == null ? null : _openLibraryEdit,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(Icons.tune, size: 18, color: AppTheme.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '平台与排序',
                          style: TextStyle(
                            color: _libraryPath == null
                                ? AppTheme.textSecondary
                                : AppTheme.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '重命名、排序、添加平台、导入 ROM',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppTheme.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 存储分析：统计 ROM / 媒体 / 存档占用，并可清理应用缓存。
  /// 原先位于「选项 → 库工具」，现移入设置中的游戏库分组。
  Widget _storageCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-storage'),
      title: '存储分析',
      icon: Icons.pie_chart_outline_rounded,
      initiallyExpanded: true,
      children: [
        Text(
          '按平台 / 游戏统计 ROM、媒体与存档的磁盘占用，并可清理应用缓存。'
          '需要先绑定游戏库。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _openStorageAnalysis,
              icon: const Icon(Icons.pie_chart_outline_rounded, size: 16),
              label: const Text('打开存储分析'),
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openStorageAnalysis() async {
    // 复用 LibraryController 已加载的平台数据，避免进入页面时全量重扫。
    final libraries = LibraryController.instance.snapshot.platforms;
    if (libraries.isEmpty) {
      _showMessage('请先绑定游戏库');
      return;
    }
    await Navigator.of(context).push<void>(
      AppPageRoute<void>(
        settings: const RouteSettings(name: 'storage-analysis'),
        builder: (_) => StorageAnalysisScreen(libraries: libraries),
      ),
    );
  }

  Future<void> _openLibraryEdit() async {
    await Navigator.of(context).push<void>(
      // 平台 / 模拟器变更后同样回传，让游戏库页无需重进立即刷新。
      AppPageRoute(
        builder: (_) => LibraryEditScreen(onChanged: widget.onLibraryChanged),
      ),
    );
    if (mounted) await _load();
  }

  Widget _appearanceCard() {
    final controller = ThemeController.instance;
    final fontOptions = <double, String>{1.0: '标准', 1.15: '较大', 1.3: '特大'};
    return GlassExpansionCard(
      key: const ValueKey('settings-appearance'),
      title: '外观与可读性',
      icon: Icons.palette_outlined,
      children: [
        Text(
          '明暗主题、主题色与字号。开启「跟随系统」后随设备深色模式自动切换。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 14),
        _appearanceLabel('明暗主题'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in AppThemeMode.values)
              GlassChip(
                label: mode.label,
                selected: controller.mode == mode,
                onTap: () async {
                  // 等调色板应用完成再重建，避免先用旧颜色画一帧。
                  await controller.setMode(mode);
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
        const SizedBox(height: 16),
        _appearanceLabel('主题色'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in ThemeController.accents)
              _accentChip(
                option,
                controller.accent.toARGB32() == option.color.toARGB32(),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _appearanceLabel('字体大小'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in fontOptions.entries)
              GlassChip(
                label: entry.value,
                selected: (controller.fontScale - entry.key).abs() < 0.01,
                onTap: () async {
                  await controller.setFontScale(entry.key);
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '会与系统字号设置叠加，上限 2 倍，避免超大字号把列表挤坏。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 16),
        _appearanceLabel('手柄按键提示'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in const <String, String>{
              'auto': '自动',
              'always': '始终显示',
              'off': '关闭',
            }.entries)
              GlassChip(
                label: option.value,
                selected: _gamepadHint == option.key,
                onTap: () {
                  setState(() => _gamepadHint = option.key);
                  PreferencesService.setGamepadHint(option.key);
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '「自动」只在检测到手柄按键后显示底栏提示，手机 / 平板上不占用空间。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 16),
        _appearanceLabel('主界面背景图'),
        const SizedBox(height: 8),
        Text(
          _backgroundImage == null
              ? '当前使用默认渐变背景。可选一张自己的图片铺满主界面。'
              : '已使用自定义图片：自动铺满全屏，并做虚化压暗，不遮挡卡片与文字。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        // 设置页看不到主界面，这里给一张缩略图确认当前选中的是哪张。
        if (_backgroundImage != null) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              height: 64,
              width: double.infinity,
              child: Image.file(
                File(_backgroundImage!),
                // 缩略图按显示宽度解码，避免为了 64 高的预览解码整张大图。
                cacheWidth: 640,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    ColoredBox(color: AppTheme.subtleFill),
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _pickBackgroundImage,
              icon: const Icon(Icons.image_outlined, size: 16),
              label: Text(_backgroundImage == null ? '选择图片' : '更换图片'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
            if (_backgroundImage != null)
              TextButton.icon(
                onPressed: _clearBackgroundImage,
                icon: const Icon(Icons.close, size: 16),
                label: const Text('恢复默认'),
              ),
          ],
        ),
      ],
    );
  }

  /// 选择自定义主界面背景图：拷贝到应用私有目录后写入偏好并立即生效。
  Future<void> _pickBackgroundImage() async {
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    // 再次选择时从上次图片所在目录开始，通常就是用户放壁纸的地方。
    final current = _backgroundImage == null ? null : File(_backgroundImage!);
    final start = current != null && current.parent.existsSync()
        ? current.parent.path
        : root;
    final picked = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: start,
          mode: FileBrowserMode.file,
          extensions: const <String>['jpg', 'jpeg', 'png', 'webp'],
          title: '选择背景图片',
        ),
      ),
    );
    if (picked == null || !mounted) return;
    try {
      // 拷贝到应用私有目录：原图被移动或删除后背景仍然可用。
      final dir = await getApplicationSupportDirectory();
      final target = Directory(p.join(dir.path, 'background'));
      await target.create(recursive: true);
      final ext = p.extension(picked).toLowerCase();
      // 固定文件名，换图直接覆盖，不在私有目录堆积旧副本。
      final file = File(
        p.join(target.path, ext.isEmpty ? 'main.png' : 'main$ext'),
      );
      await File(picked).copy(file.path);
      // 换了扩展名时旧副本会留在同一目录，顺手清掉。
      final previous = _backgroundImage;
      if (previous != null && previous != file.path) {
        try {
          await File(previous).delete();
        } catch (_) {}
      }
      await PreferencesService.setBackgroundImage(file.path);
      AppTheme.backgroundImage.value = file.path;
      if (!mounted) return;
      setState(() => _backgroundImage = file.path);
      _showMessage('背景图已更新');
    } catch (e) {
      if (mounted) _showMessage('设置背景图失败：$e');
    }
  }

  /// 清除自定义背景图，回到默认渐变背景。
  Future<void> _clearBackgroundImage() async {
    final previous = _backgroundImage;
    await PreferencesService.setBackgroundImage(null);
    AppTheme.backgroundImage.value = null;
    if (previous != null) {
      // 副本只服务背景图，删掉即可；失败也无副作用。
      try {
        await File(previous).delete();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _backgroundImage = null);
    _showMessage('已恢复默认背景');
  }

  /// 动效强度：完整 / 均衡 / 精简 / 关闭，修改立即作用于全局动画。
  Widget _motionCard() {
    final controller = ThemeController.instance;
    return GlassExpansionCard(
      key: const ValueKey('settings-motion'),
      title: '动效强度',
      icon: Icons.animation,
      children: [
        Text(
          '统一控制页面转场、背景光斑与加载动画。修改立即生效，'
          '「关闭」后所有动画一步到位，适合晕动症或低性能设备。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final level in MotionLevel.values)
              GlassChip(
                label: level.label,
                selected: _motion == level,
                onTap: () async {
                  await controller.setMotionLevel(level);
                  if (!mounted) return;
                  setState(() => _motion = level);
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          _motion.description,
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  /// 手柄按键映射：每个动作可单独重新绑定，立即生效。
  Widget _gamepadCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-gamepad'),
      title: '手柄按键映射',
      icon: Icons.sports_esports_outlined,
      children: [
        Text(
          '点击「重新绑定」后按下手柄或键盘上的目标按键即可。'
          '映射保存后立即生效，无需重启；键盘的 Enter / Esc 等默认操作仍然保留。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 6),
        for (final action in GamepadAction.values) _bindingRow(action),
        const SizedBox(height: 6),
        Row(
          children: [
            TextButton.icon(
              onPressed: _bindings.isDefault ? null : _resetBindings,
              icon: const Icon(Icons.restore, size: 16),
              label: const Text('恢复默认映射'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _bindingRow(GamepadAction action) {
    final key = _bindings.keyOf(action);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  action.label,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  action.description,
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: AppTheme.subtleFill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppTheme.border),
            ),
            child: Text(
              GamepadBindings.labelOf(key),
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 4),
          TextButton(
            onPressed: () => _rebind(action),
            child: const Text('重新绑定'),
          ),
        ],
      ),
    );
  }

  Future<void> _rebind(GamepadAction action) async {
    final key = await showDialog<LogicalKeyboardKey>(
      context: context,
      builder: (_) => GamepadRebindDialog(action: action),
    );
    if (key == null || !mounted) return;
    final next = _bindings.rebind(action, key);
    await GamepadBindingService.instance.save(next);
    if (!mounted) return;
    setState(() => _bindings = next);
    _showMessage('「${action.label}」已绑定到 ${GamepadBindings.labelOf(key)}');
  }

  Future<void> _resetBindings() async {
    await GamepadBindingService.instance.reset();
    if (!mounted) return;
    setState(() => _bindings = GamepadBindingService.instance.bindings);
    _showMessage('手柄映射已恢复默认');
  }

  /// 配置备份：导出 / 导入 / 恢复默认。
  Widget _backupCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-backup'),
      title: '配置备份',
      icon: Icons.save_outlined,
      children: [
        Text(
          '只备份外观与行为设置（主题、字号、动效、手柄映射、搜刮选项等）。'
          '账号密码、WebDAV 密码与库目录属于设备数据，不会随配置导出。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _exportSettings,
              icon: const Icon(Icons.ios_share, size: 16),
              label: const Text('导出配置'),
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
            ),
            OutlinedButton.icon(
              onPressed: _importSettingsFromFile,
              icon: const Icon(Icons.file_open_outlined, size: 16),
              label: const Text('从文件导入'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _importSettingsFromClipboard,
              icon: const Icon(Icons.content_paste, size: 16),
              label: const Text('从剪贴板导入'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: BorderSide(color: AppTheme.border),
              ),
            ),
            TextButton.icon(
              onPressed: _restoreDefaults,
              icon: const Icon(Icons.settings_backup_restore, size: 16),
              label: const Text('恢复默认'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _exportSettings() async {
    try {
      final path = await SettingsBackupService.exportToFile();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '配置已导出',
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
          ),
          content: SelectableText(
            '已保存到：\n$path\n\n可复制该文件到其它设备，在「从文件导入」中选择它。',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 13,
              height: 1.6,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) _showMessage('导出失败：$e');
    }
  }

  Future<void> _importSettingsFromFile() async {
    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(
          initialPath: root,
          mode: FileBrowserMode.file,
          extensions: const <String>['json'],
          title: '选择配置文件',
        ),
      ),
    );
    if (path == null || !mounted) return;
    try {
      final text = await File(path).readAsString();
      await _applyImport(text);
    } catch (e) {
      if (mounted) _showMessage('导入失败：$e');
    }
  }

  Future<void> _importSettingsFromClipboard() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '粘贴配置 JSON',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: TextField(
          controller: controller,
          maxLines: 8,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
          decoration: const InputDecoration(hintText: '粘贴导出的 JSON 内容'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.trim().isEmpty || !mounted) return;
    await _applyImport(text);
  }

  Future<void> _applyImport(String text) async {
    try {
      final applied = await SettingsBackupService.importJson(text);
      if (!mounted) return;
      await _load();
      _showMessage('已导入 $applied 项设置');
    } catch (e) {
      if (mounted) _showMessage('导入失败：$e');
    }
  }

  Future<void> _restoreDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          '恢复默认设置？',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: Text(
          '将重置主题、字号、动效、手柄映射、搜刮选项与详情页字段等外观与行为设置。'
          '游戏库目录、账号凭据、收藏与游玩统计不受影响。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 13,
            height: 1.6,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await SettingsBackupService.restoreDefaults();
    if (!mounted) return;
    await ThemeController.instance.load();
    await _load();
    _showMessage('已恢复默认设置');
  }

  Widget _appearanceLabel(String text) {
    return Text(
      text,
      style: TextStyle(
        color: AppTheme.textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  /// 主题色选项：色点 + 名称，选中时附加对勾。
  Widget _accentChip(AccentOption option, bool selected) {
    final swatch = AppTheme.isDark
        ? Color.lerp(option.color, Colors.white, 0.24)!
        : option.color;
    final foreground = selected ? AppTheme.onAccent : AppTheme.textSecondary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: () async {
          await ThemeController.instance.setAccent(option.color);
          if (mounted) setState(() {});
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.accent : AppTheme.palette.glassFill,
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: selected ? AppTheme.accent : AppTheme.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: swatch,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? AppTheme.onAccent.withValues(alpha: 0.4)
                        : AppTheme.border,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                option.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: foreground,
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 4),
                Icon(Icons.check_rounded, size: 16, color: foreground),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _accountCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-scraper'),
      title: 'ScreenScraper 账号',
      icon: Icons.account_circle_outlined,
      children: [
        Text(
          'ScreenScraper 的 API 要求调用方携带自己的开发者凭据。'
          '请在 screenscraper.fr 注册开发者账号（免费）后，把获得的 '
          '开发者 ID / 密码填在下面。应用内不内置、也不随安装包分发任何'
          '开发者凭据，每个用户使用自己的配额。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _devIdController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '开发者 ID（devid）',
            prefixIcon: Icon(
              Icons.badge_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _devPasswordController,
          obscureText: _obscureDev,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '开发者密码（devpassword）',
            prefixIcon: Icon(
              Icons.vpn_key_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
            suffixIcon: IconButton(
              tooltip: _obscureDev ? '显示开发者密码' : '隐藏开发者密码',
              icon: Icon(
                _obscureDev
                  ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () => setState(() => _obscureDev = !_obscureDev),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          '以下为可选的个人账号，填写后可提升每日请求配额；留空则以匿名访客身份调用。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _userController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '用户名 / SSID',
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
            labelText: '密码',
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
        const SizedBox(height: 14),
        Row(
          children: [
            FilledButton.tonal(
              onPressed: _saveAccount,
              style: FilledButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                backgroundColor: AppTheme.subtleFill,
              ),
              child: const Text('保存凭据'),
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

  Widget _translateCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-translate'),
      title: '翻译',
      icon: Icons.translate,
      children: [
        Text(
          '用于翻译游戏名与简介。请填写接口盒子（apihz.cn）用户中心的通讯密钥；'
          '开发者 ID 10021309 已内置。免费账号约 10 次/分钟，请勿频繁请求。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _translateKeyController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            labelText: '翻译接口 KEY',
            prefixIcon: Icon(
              Icons.vpn_key_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.tonal(
          onPressed: _saveTranslateKey,
          style: FilledButton.styleFrom(
            foregroundColor: AppTheme.textPrimary,
            backgroundColor: AppTheme.subtleFill,
          ),
          child: const Text('保存 KEY'),
        ),
      ],
    );
  }

  Widget _optionsCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-options'),
      title: '搜刮选项',
      icon: Icons.tune,
      children: [
        Row(
          children: [
            Icon(
              Icons.translate_outlined,
              size: 18,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(width: 10),
            Text(
              '首选语言',
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
            ),
            const Spacer(),
            DropdownButton<String>(
              value: _language ?? 'en',
              dropdownColor: AppTheme.surface,
              style: TextStyle(color: AppTheme.textPrimary),
              underline: const SizedBox(),
              items: const <DropdownMenuItem<String>>[
                DropdownMenuItem(value: 'zh', child: Text('中文')),
                DropdownMenuItem(value: 'en', child: Text('English')),
                DropdownMenuItem(value: 'ja', child: Text('日本語')),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _language = value);
                PreferencesService.setLanguage(value);
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Icon(
              Icons.play_circle_outline,
              size: 18,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '视频自动播放',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              ),
            ),
            DropdownButton<int>(
              value: _videoDelay,
              dropdownColor: AppTheme.surface,
              style: TextStyle(color: AppTheme.textPrimary),
              underline: const SizedBox(),
              items: const <DropdownMenuItem<int>>[
                DropdownMenuItem(value: 0, child: Text('不自动播放')),
                DropdownMenuItem(value: 2, child: Text('2 秒后')),
                DropdownMenuItem(value: 5, child: Text('5 秒后')),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _videoDelay = value);
                PreferencesService.setVideoAutoPlayDelay(value);
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        _sectionLabel('搜刮内容（未勾选的字段不会被下载/写入）'),
        ..._scrapeTiles(),
        const SizedBox(height: 12),
        _sectionLabel('保存'),
        _switchTile(
          '新游戏自动生成 UUID',
          _autoId,
          (v) => setState(() => _autoId = v),
          (v) => PreferencesService.setAutoId(v),
        ),
        _switchTile(
          '保存时按游戏名重命名 ROM 文件（保留扩展名）',
          _renameRom,
            (v) => setState(() => _renameRom = v),
          (v) => PreferencesService.setRenameRomOnSave(v),
        ),
        _switchTile(
          '保存时同步重命名 media 媒体文件夹',
          _renameMedia,
            (v) => setState(() => _renameMedia = v),
          (v) => PreferencesService.setRenameMediaOnSave(v),
        ),
        const SizedBox(height: 12),
        _sectionLabel('首页分类'),
        _switchTile(
          '顶部显示「最近游玩」分类',
          _showRecentCategory,
            (v) => setState(() => _showRecentCategory = v),
          (v) => PreferencesService.setShowRecentCategory(v),
        ),
        _switchTile(
          '顶部显示「收藏」分类',
          _showFavoriteCategory,
            (v) => setState(() => _showFavoriteCategory = v),
          (v) => PreferencesService.setShowFavoriteCategory(v),
        ),
        const SizedBox(height: 12),
        Text(
          '动态背景与转场动画统一在「外观与动效 → 动效强度」中调整。',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
        ),
      ],
    );
  }

  Widget _detailCard() {
    return GlassExpansionCard(
      key: const ValueKey('settings-detail'),
      title: '游戏详情页设置',
      icon: Icons.dashboard_customize_outlined,
      children: [
        Text(
          '勾选需要在游戏详情页轮播视图左侧信息栏中展示的内容；'
          '轮播视图右侧会展示全部已下载的媒体资源，未勾选的内容仍可随时在右上角「编辑」弹窗中修改。'
          '媒体文件保存为 media/游戏名/<类型>-<游戏UUID>.<扩展名>，例如 '
          'cover-fae1c5a6-dbac-419a-868d-53de1945c484.webp。',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 8),
        ..._detailTiles(),
      ],
    );
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Text(
        text,
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  List<Widget> _scrapeTiles() => ResourceFields.all
      .map(
        (field) => _checkTile(
            field,
            checked: _scrapeFields.contains(field),
            onChanged: (value) {
              final next = <String>{..._scrapeFields};
              if (value) {
                next.add(field);
              } else {
                next.remove(field);
              }
              setState(() => _scrapeFields = next);
              PreferencesService.setScrapeFields(next);
            },
        ),
      )
      .toList();

  List<Widget> _detailTiles() => ResourceFields.all
      .map(
        (field) => _checkTile(
            field,
            checked: _detailFields.contains(field),
            onChanged: (value) {
              final next = <String>{..._detailFields};
              if (value) {
                next.add(field);
              } else {
                next.remove(field);
              }
              setState(() => _detailFields = next);
              PreferencesService.setDetailFields(next);
            },
        ),
      )
      .toList();

  Widget _checkTile(
    String field, {
    required bool checked,
    required ValueChanged<bool> onChanged,
  }) {
    return CheckboxListTile(
      value: checked,
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      activeColor: AppTheme.accent,
      title: Text(
        ResourceFields.labelOf(field),
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
      ),
      onChanged: (value) => onChanged(value ?? false),
    );
  }

  Widget _switchTile(
    String label,
    bool value,
    ValueChanged<bool> onUiChanged,
    Future<void> Function(bool) persist,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: AppTheme.accent,
            onChanged: (v) {
              onUiChanged(v);
              persist(v);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _pickLibrary() async {
    // Android 11+ 无“所有文件访问权限”时文件浏览器读不到共享存储，先引导授权；
    // 用户从系统设置返回后自动继续选择目录。
    final access = await ensureStorageAccessPrompt(
      context,
      isMounted: () => mounted,
    );
    if (!mounted) return;
    if (access == StorageAccessPrompt.openedSettings) {
      _pendingPick = true;
      return;
    }
    if (access != StorageAccessPrompt.granted) return;

    final root = await LibraryService.defaultRoot();
    if (!mounted) return;
    final path = await Navigator.of(context).push<String>(
      AppPageRoute(
        builder: (_) => FileBrowserScreen(initialPath: root, title: '选择游戏库总目录'),
      ),
    );
    if (path == null || !mounted) return;

    // 1. 先持久化路径，保证从系统设置授权返回后无需重新选择。
    await PreferencesService.setLibraryPath(path);
    if (!mounted) return;
    setState(() => _libraryPath = path);

    // 2. 在通知父级（会重建本页、销毁 State）之前完成授权引导，
    //    否则对话框会随 State 一起消失。
    final outcome = await ensureDirectoryAccess(
      context,
      path,
      isMounted: () => mounted,
    );
    if (!mounted) return;
    if (outcome == DirectoryAccessOutcome.awaitingSettings) {
      _showMessage('目录已保存，开启“所有文件访问权限”后返回应用会自动读取');
    }

    // 3. 再同步给主页面。
    widget.onLibraryChanged(path);
  }

  /// 「重新扫描」：按当前目录通知游戏库重新扫描，并给出明确反馈。
  ///
  /// 目录变更本身已即时生效，这里只承担「手动重新发现 ROM」的职责，
  /// 避免再出现点了没反应的“应用绑定”式按钮。
  void _rescanLibrary() {
    final path = _libraryPath;
    if (path == null || path.isEmpty) return;
    _showMessage('正在按当前目录重新扫描游戏库');
    // 统一走 LibraryController：订阅方会自动收到新快照。
    LibraryController.instance.load(path: path, incremental: false);
  }

  Future<void> _saveAccount() async {
    final devId = _devIdController.text.trim();
    final devPassword = _devPasswordController.text.trim();
    if (devId.isEmpty != devPassword.isEmpty) {
      _showMessage('开发者 ID 与开发者密码需要成对填写');
      return;
    }
    try {
      await PreferencesService.setSsDevId(devId);
      await PreferencesService.setSsDevPassword(devPassword);
      await PreferencesService.setSsUsername(_userController.text.trim());
      await PreferencesService.setSsPassword(_passwordController.text.trim());
    } catch (e) {
      debugPrint('[Settings] 保存凭据失败：$e');
      if (mounted) _showMessage('保存失败：设备加密存储不可用');
      return;
    }
    if (mounted) {
      AppToast.show(
        context,
        '凭据已保存',
        icon: Icons.check_circle_outline,
        color: AppTheme.success,
      );
    }
  }

  Future<void> _saveTranslateKey() async {
    try {
      await PreferencesService.setTranslateKey(
        _translateKeyController.text.trim(),
      );
    } catch (e) {
      debugPrint('[Settings] 保存翻译 KEY 失败：$e');
      if (mounted) _showMessage('保存失败：设备加密存储不可用');
      return;
    }
    if (mounted) {
      _showMessage('翻译 KEY 已保存');
    }
  }

  Future<void> _testConnection() async {
    final devId = _devIdController.text.trim();
    final devPassword = _devPasswordController.text.trim();
    if (devId.isEmpty || devPassword.isEmpty) {
      _showMessage('请先填写并保存 ScreenScraper 开发者 ID / 密码');
      return;
    }
    setState(() => _testing = true);
    final service = ScreenscraperService(
      devId: devId,
      devPassword: devPassword,
      username: _userController.text.trim(),
      password: _passwordController.text.trim(),
      preferredLanguage: _language ?? ScreenscraperConfig.defaultLanguage,
    );
    try {
      // 采用 ssuserInfos.php 做凭据校验（与 neostation-frontend 一致）。
      final info = await service.verifyCredentials(
        _userController.text.trim(),
        _passwordController.text.trim(),
      );
      final user = info['response']?['ssuser'] as Map?;
      final level = user?['niveau']?.toString();
      final requestsToday = user?['requeststoday']?.toString();
      if (mounted) {
        _showMessage(
          level == null
              ? '连接成功，凭据有效'
              : '连接成功，凭据有效（等级 $level，今日请求 $requestsToday）',
        );
      }
    } catch (e) {
      if (!mounted) return;
      // 附加脱敏的实际请求与原始响应，便于判断是参数还是凭据问题。
      var detail = e.toString();
      try {
        final diag = await service.diagnose(
          _userController.text.trim(),
          _passwordController.text.trim(),
        );
        detail +=
            '\n\n--- 请求诊断 ---\n'
            'URL: ${diag['url']}\n'
            '状态码: ${diag['status']}\n'
            '响应: ${diag['body']}';
      } catch (_) {}
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '连接失败',
            style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
          ),
          content: SingleChildScrollView(
            child: SelectableText(
              detail,
                style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 13,
                height: 1.6,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    AppToast.show(context, message);
  }
}

/// 设置页的一张卡片及其在双列布局中的占位方式。
///
/// [weight] 只是估算的相对高度，用于把卡片分配到较矮的一列，
/// 避免一列堆满、另一列空荡。
class _SettingCard {
  final Widget child;
  final bool fullWidth;
  final int weight;

  const _SettingCard(this.child, {this.fullWidth = false, this.weight = 4});
}
