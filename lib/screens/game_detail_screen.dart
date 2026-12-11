import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/resource_fields.dart';
import '../services/background_scrape_service.dart';
import '../services/rom_rename_service.dart';
import '../services/gamepad_binding_service.dart';
import '../services/library_controller.dart';
import '../theme.dart';
import '../widgets/a11y.dart';
import '../widgets/app_toast.dart';
import '../widgets/decoded_file_image.dart';
import '../widgets/game_edit_dialog.dart';
import '../widgets/gamepad_dialog.dart';
import '../widgets/gamepad_navigation.dart';
import '../widgets/video_preview.dart';

/// 游戏详情页：只负责展示，所有修改都通过右上角「编辑」弹窗完成。
///
/// 采用轮播视图：左侧展示封面、开发商、发行日期与简介，
/// 右侧依次轮播全家福、视频、Logo、卡带盒、卡带、同人图与 3D 封面；
/// 有同人图时整页以虚化同人图作为铺底。
class GameDetailScreen extends StatefulWidget {
  final PlatformLibrary platform;
  final GameEntry game;

  /// 添加 ROM 后立即弹出编辑弹窗（用于新增条目后的搜刮/补全）。
  final bool editOnOpen;

  const GameDetailScreen({
    super.key,
    required this.platform,
    required this.game,
    this.editOnOpen = false,
  });

  @override
  State<GameDetailScreen> createState() => _GameDetailScreenState();
}

class _GameDetailScreenState extends State<GameDetailScreen>
    with WidgetsBindingObserver {
  late GameEntry _game = widget.game;

  /// 顶栏（返回 / 更多菜单）的焦点承接节点：内容区按 ↑ 走到头时的落点。
  ///
  /// 落在这里，按 ← 是返回、按 → 是「更多」菜单，顶栏按钮都能走到。
  final FocusNode _chromeFocus = FocusNode(debugLabel: 'detail-chrome');

  /// 平台对象始终来自 [LibraryController] 的最新快照：重新扫描后平台与游戏
  /// 都会是新对象，本页随之重新指向新对象，不会停留在旧数据上。
  late PlatformLibrary _platform = widget.platform;

  /// 库中数据是否发生变化，退出时回传给游戏库以触发刷新。
  bool _changed = false;
  bool _deleted = false;

  /// 已解析的媒体资源（封面 / 同人图 / 视频）绝对路径与轮播项列表。
  ///
  /// 每条资源都要 `File.existsSync()` 校验一次；放在数据变化时集中解析，
  /// build 只读缓存，避免每次重建都做同步磁盘查询。
  String? _coverPath;
  String? _fanartPath;
  String? _videoPath;
  List<_MediaItem> _mediaItems = const <_MediaItem>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resolveMedia();
    BackgroundScrapeService.instance.addListener(_onBackgroundScrape);
    LibraryController.instance.addListener(_onLibraryChanged);
    _onLibraryChanged();
    if (widget.editOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openEditor());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    BackgroundScrapeService.instance.removeListener(_onBackgroundScrape);
    LibraryController.instance.removeListener(_onLibraryChanged);
    _chromeFocus.dispose();
    super.dispose();
  }

  /// 快照更新后按「目录 + UUID/文件名」重新定位本页展示的游戏。
  void _onLibraryChanged() {
    final snapshot = LibraryController.instance.snapshot;
    final platform =
        snapshot.platformOf(_platform.directory) ??
        snapshot.platformOf(widget.platform.directory);
    if (platform == null) return;
    final game = snapshot.gameOf(
      platform.directory,
      id: _game.id,
      file: _game.file,
    );
    if (game == null) return;
    if (identical(platform, _platform) && identical(game, _game)) return;
    _platform = platform;
    if (!mounted) {
      _game = game;
      return;
    }
    setState(() => _game = game);
    _resolveMedia();
  }

  /// 就地修改数据后统一标记：本页退出时回传「有变更」，并让订阅方重绘。
  void _markChanged() {
    _changed = true;
    LibraryController.instance.markChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 回到前台时按稳定标识重新解析当前条目，避免继续展示旧对象。
    _refreshGameFromLibrary();
  }

  /// 按稳定标识（优先 UUID，其次 ROM 相对路径）从游戏库重新解析当前条目。
  ///
  /// 游戏库的静默刷新只就地更新平台对象，所以这里需要主动比对一次；
  /// 找不到对应条目时保留当前数据，避免误判为已删除。
  void _refreshGameFromLibrary() {
    if (!mounted) return;
    final games = _platform.games;
    final id = _game.id;
    var index = -1;
    if (id != null && id.isNotEmpty) {
      index = games.indexWhere((g) => g.id == id);
    }
    if (index < 0) index = games.indexWhere((g) => g.file == _game.file);
    if (index < 0) return;
    final latest = games[index];
    final changed =
        latest.name != _game.name ||
        latest.file != _game.file ||
        latest.cover != _game.cover;
    setState(() {
      _game = latest;
      _resolveMedia();
      if (changed) _markChanged();
    });
  }

  /// 后台搜刮会直接改写 platform.games，这里同步最新的条目内容。
  void _syncFromLibrary() {
    final games = _platform.games;
    var index = -1;
    final id = _game.id;
    // 改名会同时改变 ROM 文件名，因此优先用稳定的 UUID 定位。
    if (id != null && id.isNotEmpty) {
      index = games.indexWhere((g) => g.id == id);
    }
    if (index < 0) index = games.indexWhere((g) => g.file == _game.file);
    if (index < 0) {
      _deleted = true;
      return;
    }
    _game = games[index];
    // 条目内容（含媒体相对路径）可能已变化，重新校验并刷新媒体缓存。
    // 只在保存 / 搜刮回调时执行，与构建频率无关。
    _resolveMedia();
  }

  /// 解析当前游戏的媒体资源，供 build 直接读取。
  ///
  /// 路径拼装与存在性校验都涉及磁盘 IO，只在初始化 / 编辑保存 / 后台搜刮
  /// 同步等数据变化时执行一次，避免构建期反复 `File.existsSync()`。
  void _resolveMedia() {
    final dir = _platform.directory;
    String? existing(String? relative) {
      if (relative == null || relative.isEmpty) return null;
      final path = p.join(dir, relative);
      return File(path).existsSync() ? path : null;
    }

    _coverPath = existing(_game.cover);
    _fanartPath = existing(_game.fanart);
    _videoPath = existing(_game.video);

    final items = <_MediaItem>[];
    // 全家福固定第一个展示，视频固定第二个。
    final mixrbv = existing(_game.mixrbv);
    if (mixrbv != null) {
      items.add(
        _MediaItem(label: ResourceFields.labelOf('mixrbv'), path: mixrbv),
      );
    }
    final video = _videoPath;
    if (video != null) {
      items.add(_MediaItem(label: '游戏视频', path: video, isVideo: true));
    }
    const order = <String>[
      'wheel',
      'box-texture',
      'support-2D',
      'fanart',
      'box-3D',
    ];
    for (final tag in order) {
      final path = existing(_resourcePathOf(tag));
      if (path == null) continue;
      items.add(_MediaItem(label: ResourceFields.labelOf(tag), path: path));
    }
    _mediaItems = items;
  }

  void _onBackgroundScrape() {
    if (!mounted) return;
    final previous = _game;
    setState(() {
      _syncFromLibrary();
      if (_game.name != previous.name ||
          _game.file != previous.file ||
          _game.cover != previous.cover) {
        _markChanged();
      }
    });
  }

  /// 重命名 ROM：改磁盘文件名 + 迁移 media 目录 + 回写 savedeck.toml。
  Future<void> _renameRom() async {
    final controller = TextEditingController(text: _game.name);
    final confirmed = await showGamepadDialog<String>(
      context: context,
      builder: (dialogContext) => Stack(
        children: [
          // 键盘不默认弹出；弹出后加深背景遮罩，聚焦输入。
          const Positioned.fill(child: KeyboardScrim()),
          AlertDialog(
            backgroundColor: AppTheme.surface,
            title: const KeyboardDimmed(child: Text('重命名 ROM')),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '当前文件：${_game.file}\n'
                    '会同时迁移 media/ 目录并更新 savedeck.toml，'
                    '多碟镜像的同伴文件一并改名。',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FocusEditField(controller: controller, label: '新名字'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(controller.text.trim()),
                child: const Text('重命名'),
              ),
            ],
          ),
        ],
      ),
    );
    if (confirmed == null || confirmed.isEmpty) {
      controller.dispose();
      return;
    }
    controller.dispose();
    try {
      final updated = await RomRenameService.instance.rename(
        _platform,
        _game,
        newName: confirmed,
      );
      if (!mounted) return;
      setState(() => _game = updated);
      _resolveMedia();
      _markChanged();
      AppToast.show(
        context,
        '已重命名为 ${p.basename(updated.file)}',
        icon: Icons.drive_file_rename_outline,
      );
    } on RomRenameException catch (e) {
      if (mounted) AppToast.show(context, e.message);
    } catch (e) {
      if (mounted) AppToast.show(context, '重命名失败：$e');
    }
  }

  /// 溢出菜单：重命名 ROM 与编辑条目等低频操作收进这里。
  Widget _moreActionMenu(bool overImage) {
    return FocusGlow(
      radius: 24,
      child: PopupMenuButton<_DetailAction>(
        tooltip: '更多操作',
        // 与其它顶栏元素同高：默认的图标按钮有 48dp 最小点击高度，
        // 会比标题行高出一截，这里收紧到统一规格。
        padding: EdgeInsets.zero,
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll(
            const Size(kDetailHeaderChipHeight, kDetailHeaderChipHeight),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Icon(
          Icons.more_vert_rounded,
          size: 20,
          color: overImage ? Colors.white : null,
          shadows: overImage
              ? const <Shadow>[Shadow(color: Color(0x99000000), blurRadius: 6)]
              : null,
        ),
        onSelected: _handleDetailAction,
        itemBuilder: (context) {
          return <PopupMenuEntry<_DetailAction>>[
            PopupMenuItem<_DetailAction>(
              value: _DetailAction.renameRom,
              child: _menuRow(Icons.drive_file_rename_outline, '重命名 ROM…'),
            ),
            PopupMenuItem<_DetailAction>(
              value: _DetailAction.edit,
              child: _menuRow(Icons.edit_outlined, '编辑游戏'),
            ),
          ];
        },
      ),
    );
  }

  Widget _menuRow(IconData icon, String label, [Color? color]) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color ?? AppTheme.accent),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }

  Future<void> _handleDetailAction(_DetailAction action) async {
    switch (action) {
      case _DetailAction.renameRom:
        await _renameRom();
        break;
      case _DetailAction.edit:
        await _openEditor();
        break;
    }
  }

  /// 打开编辑弹窗：条目内容与资源路径都在这里改。
  Future<void> _openEditor() async {
    if (_deleted) return;
    final outcome = await GameEditDialog.show(
      context,
      platform: _platform,
      game: _game,
    );
    if (!mounted) return;
    if (outcome == GameEditOutcome.deleted) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _syncFromLibrary();
      if (outcome == GameEditOutcome.saved) _markChanged();
    });
  }

  /// 整页虚化铺底：有同人图时放大、按设置的模糊度虚化，保证前景可读；
  /// 没有同人图时返回 null，由页面回退到默认背景。
  ///
  /// 模糊度来自设置页（0–100%，0 即原图），用 notifier 驱动，
  /// 改完返回详情页立刻生效，不必重新进入。
  Widget? _fanartBackdrop() {
    final path = _fanartPath;
    if (path == null) return null;
    final screen = MediaQuery.sizeOf(context);
    // 顶部压暗区要盖住状态栏 + 工具栏，标题与统计才在亮色同人图上也清晰。
    final headerHeight = MediaQuery.paddingOf(context).top + 116;
    return Positioned.fill(
      child: ValueListenableBuilder<double>(
        valueListenable: AppTheme.detailBlur,
        builder: (context, percent, _) {
          final sigma = AppTheme.detailBlurSigma(percent);
          final blurred = sigma > 0.01;
          // 高斯模糊会抹掉细节，模糊时按半分辨率解码省内存；
          // 0%（原图）时按屏幕分辨率解码，否则会明显发糊。
          final image = DecodedFileImage(
            path,
            displayWidth: screen.width * (blurred ? 0.5 : 1),
            displayHeight: screen.height * (blurred ? 0.5 : 1),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) =>
                ColoredBox(color: AppTheme.background),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              Transform.scale(
                // 放大一点再裁切，虚化边缘不会露出底色；不模糊时保持原尺寸。
                scale: blurred ? 1.2 : 1.0,
                child: blurred
                    ? ImageFiltered(
                        imageFilter: ImageFilter.blur(
                          sigmaX: sigma,
                          sigmaY: sigma,
                          tileMode: TileMode.clamp,
                        ),
                        child: image,
                      )
                    : image,
              ),
              // 同人图可能很亮、细节很杂，整页先压暗一层保证前景可读。
              ColoredBox(color: Colors.black.withValues(alpha: 0.3)),
              // 顶部再叠一层更深的渐变：返回按钮与游戏名在图上更醒目。
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: headerHeight,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.55),
                        Colors.black.withValues(alpha: 0.16),
                        Colors.black.withValues(alpha: 0),
                      ],
                      stops: const <double>[0.0, 0.6, 1.0],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 左上角返回按钮：有同人图铺底时加半透明圆底 + 白图标，避免和背景糊在一起。
  Widget _backButton(bool overImage) {
    if (!overImage) {
      return FocusGlow(
        radius: 24,
        child: IconButton(
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(_changed),
        ),
      );
    }
    return Center(
      child: FocusGlow(
        radius: 19,
        child: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).pop(_changed),
          style: IconButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.black.withValues(alpha: 0.38),
            shape: const CircleBorder(),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.22)),
            padding: EdgeInsets.zero,
            fixedSize: const Size(38, 38),
            minimumSize: const Size(38, 38),
          ),
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
        ),
      ),
    );
  }

  String? _resourcePathOf(String tag) {
    switch (tag) {
      case 'wheel':
        return _game.wheel;
      case 'box-texture':
        return _game.boxTexture;
      case 'box-3D':
        return _game.box3D;
      case 'support-2D':
        return _game.support2D;
      case 'fanart':
        return _game.fanart;
      case 'mixrbv':
        return _game.mixrbv;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    // 设置页可以随时切换「详情页背景」，监听 notifier 让本页立即跟随。
    return ValueListenableBuilder<bool>(
      valueListenable: AppTheme.detailFanartBackdrop,
      builder: (context, showFanart, _) => _buildPage(showFanart),
    );
  }

  Widget _buildPage(bool showFanart) {
    // 用可用高度判断工具栏是否收窄（分屏、手机横屏都适用），
    // 不再单独依赖 orientation。
    final compactToolbar = MediaQuery.sizeOf(context).height < 480;
    // 铺底只在这里构造一次，避免重复创建整页模糊层。
    final backdrop = showFanart ? _fanartBackdrop() : null;
    final overImage = backdrop != null;
    // 同人图铺底后顶部是深色渐变，状态栏图标改用浅色才看得清。
    final overlayStyle = overImage
        ? SystemUiOverlayStyle.light
        : AppTheme.isDark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_changed);
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
        ),
        // 铺底层放在 Scaffold 外面：状态栏区域也由它填满，整屏不再留白边。
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (backdrop != null) backdrop,
            Scaffold(
              backgroundColor: overImage
                  ? Colors.transparent
                  : AppTheme.background,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                scrolledUnderElevation: 0,
                // 标题字号收小、工具栏同步压矮：长游戏名更不容易被截断，
                // 顶部这一行也不会显得过高占地方。
                toolbarHeight: compactToolbar ? 44 : 52,
                leading: _backButton(overImage),
                title: LayoutBuilder(
                  builder: (context, constraints) => Row(
                    children: [
                      Expanded(
                        child: Text(
                          _game.name.isEmpty ? _game.file : _game.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: overImage
                                ? Colors.white
                                : AppTheme.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            // 图片背景上给标题加一点投影，浅色同人图也不糊。
                            shadows: overImage
                                ? const <Shadow>[
                                    Shadow(
                                      color: Color(0x99000000),
                                      blurRadius: 6,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // 重命名 / 编辑收进溢出菜单；收藏与搜刮在信息栏底部。
                actions: [_moreActionMenu(overImage), const SizedBox(width: 4)],
              ),
              // 手柄：进页面后焦点落在详情内容上，方向键 / A 键可直接操作。
              // 手柄作用域只包 body：包住 AppBar 会让第一下 ↓ 落到返回按钮上。
              // 顶栏（返回 / 更多）由 chromeFocusNode 承接 —— 内容区按 ↑
              // 走到顶后焦点交给「更多」，再按 ← 是返回。
              body: GamepadPageScope(
                chromeFocusNode: _chromeFocus,
                child: Stack(
                  children: [Positioned.fill(child: _carouselBody())],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 名称下方小字：开发商 · 发售日期。
  String _metaLine() {
    final parts = <String>[];
    final dev = _game.developer;
    final date = _game.releaseDate;
    if (dev != null && dev.isNotEmpty) parts.add(dev);
    if (date != null && date.isNotEmpty) parts.add(date);
    return parts.join(' · ');
  }

  Widget _placeholderBox() => Container(
    color: AppTheme.subtleFill,
    child: Center(
      child: Icon(
        Icons.image_outlined,
        size: 24,
        color: AppTheme.textSecondary,
      ),
    ),
  );

  // ---------------------------------------------------------------------------
  // 轮播视图
  // ---------------------------------------------------------------------------

  /// 响应式主视图：按**可用宽度**选择布局，而不是只看 orientation。
  ///
  /// * `< 600`：手机竖屏 —— 封面 + 「信息 / 媒体」两个 Tab。
  ///   原先固定 240 高的信息区在大字号下会把媒体区挤到只剩一条缝，
  ///   改成 Tab 后两块内容各自占满，互不挤压。
  /// * `600 ~ 900`：平板竖屏 / 手机横屏 —— 左右分栏，信息栏独立滚动。
  /// * `>= 900`：平板横屏、电视等大屏 —— 分栏加宽。
  ///
  /// 横屏时高度紧张、宽度富余，因此信息栏进一步收窄、留白压到最小，
  /// 把横向空间让给右侧媒体轮播；信息栏只保留封面 / 名称 / 简介。
  Widget _carouselBody() {
    final items = _mediaItems;
    final size = MediaQuery.sizeOf(context);
    if (size.width < 600) return _compactBody(items, size);

    final landscape = size.width > size.height;
    final infoWidth = landscape
        ? (size.width * 0.24).clamp(196.0, 280.0)
        : (size.width * (size.width >= 900 ? 0.3 : 0.36)).clamp(260.0, 380.0);
    final coverHeight = landscape
        ? ((size.height - 150) * 0.46).clamp(72.0, 190.0)
        : ((size.height - 110) * 0.42).clamp(96.0, 220.0);
    return Padding(
      padding: landscape
          ? const EdgeInsets.fromLTRB(10, 4, 12, 10)
          : const EdgeInsets.fromLTRB(18, 8, 18, 16),
      child: Column(
        children: [
          _progressBar(),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: infoWidth,
                  child: _carouselInfoPanel(coverHeight: coverHeight),
                ),
                const SizedBox(width: 16),
                Expanded(child: _MediaCarousel(items: items)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 窄屏：封面信息卡 + Tab（信息 / 媒体）。
  Widget _compactBody(List<_MediaItem> items, Size size) {
    final coverHeight = (size.height * 0.2).clamp(96.0, 190.0);
    return DefaultTabController(
      length: 2,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          children: [
            _progressBar(),
            // 封面区高度封顶并可滚动：字号放大后不会把下面的 Tab 顶掉。
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: size.height * 0.42),
              child: SingleChildScrollView(
                child: GlassCard(
                  padding: const EdgeInsets.all(14),
                  // 里面的启动 / 收藏 / 同步按钮各自带焦点环，卡片不再重复点亮。
                  highlightFocus: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _coverSection(coverHeight: coverHeight),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: GlassCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    TabBar(
                      labelColor: AppTheme.accent,
                      unselectedLabelColor: AppTheme.textSecondary,
                      indicatorColor: AppTheme.accent,
                      indicatorSize: TabBarIndicatorSize.label,
                      dividerColor: AppTheme.border,
                      labelStyle: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      unselectedLabelStyle: const TextStyle(fontSize: 13),
                      tabs: [
                        const Tab(text: '信息'),
                        Tab(text: '媒体（${items.length}）'),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          _infoTab(),
                          Padding(
                            padding: const EdgeInsets.all(10),
                            child: _MediaCarousel(items: items),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _carouselInfoPanel({required double coverHeight}) {
    final description = (_game.description ?? '').trim();
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏分栏时信息栏只有 190~280dp：同步收窄内边距与标题字号，
        // 把行宽留给文字，避免短句被折成多行、撑高整栏。
        final dense = constraints.maxWidth < 240;
        return GlassCard(
          padding: EdgeInsets.all(dense ? 11 : 14),
          // 面板自身只当容器：焦点环由里面的按钮自己画，否则内外会套两圈。
          highlightFocus: false,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ..._coverSection(coverHeight: coverHeight, dense: dense),
                ..._detailSection(description, dense: dense),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 封面 / 名称 / 元信息 / 启动按钮：分栏与窄屏共用。
  List<Widget> _coverSection({
    required double coverHeight,
    bool dense = false,
  }) {
    final cover = _coverPath;
    return [
      ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          height: coverHeight,
          width: double.infinity,
          child: cover != null
              ? LayoutBuilder(
                  builder: (context, constraints) => DecodedFileImage(
                    cover,
                    displayWidth: constraints.maxWidth,
                    displayHeight: coverHeight,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => _placeholderBox(),
                  ),
                )
              : _placeholderBox(),
        ),
      ),
      SizedBox(height: dense ? 9 : 12),
      SizedBox(
        width: double.infinity,
        child: Text(
          _game.name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: dense ? 14 : 15.5,
            fontWeight: FontWeight.w700,
            height: 1.25,
          ),
        ),
      ),
      if (_metaLine().isNotEmpty) ...[
        const SizedBox(height: 3),
        SizedBox(
          width: double.infinity,
          child: Text(
            _metaLine(),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.2,
            ),
          ),
        ),
      ],
    ];
  }

  /// 简介（本地存档时间卡片已移除：同步时间改在信息栏的云同步按钮里）。
  List<Widget> _detailSection(String description, {bool dense = false}) {
    if (description.isEmpty) return const <Widget>[];
    return [
      SizedBox(height: dense ? 12 : 16),
      Text(
        '游戏简介',
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: dense ? 12.5 : 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 6),
      SelectableText(
        description,
        style: TextStyle(
          color: AppTheme.textSecondary,
          fontSize: dense ? 12.5 : 13,
          height: 1.65,
        ),
      ),
    ];
  }

  Widget _infoTab() {
    final description = (_game.description ?? '').trim();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _detailSection(description),
      ),
    );
  }

  // 轮播内容的顺序见 [_resolveMedia]：全家福 → 视频 → Logo → 卡带盒 →
  // 卡带 → 同人图 → 3D 封面。轮播用于浏览库中已有的全部媒体，
  // 不按「详情页设置」过滤；左侧信息栏仍按设置勾选展示。

  // ---------------------------------------------------------------------------
  // 后台搜刮进度
  // ---------------------------------------------------------------------------

  Widget _progressBar() {
    final service = BackgroundScrapeService.instance;
    if (!service.isRunning) return const SizedBox.shrink();
    final key = '${_platform.directory}/${_game.file}';
    final snapshot = service.status;
    final state = snapshot.statuses[key];
    if (state == null) return const SizedBox.shrink();
    final progress = snapshot.progresses[key] ?? 0;
    final failed = state.startsWith('失败');
    final done = state == '已完成';
    if (done) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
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
                  failed ? Icons.error_outline : Icons.download,
                  size: 15,
                  color: failed ? AppTheme.danger : AppTheme.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: failed ? AppTheme.danger : AppTheme.textPrimary,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            if (!failed) ...[
              const SizedBox(height: 7),
              LinearProgressIndicator(
                value: progress > 0 ? progress : null,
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
}

/// 轮播中的一项媒体资源。
class _MediaItem {
  final String label;
  final String path;
  final bool isVideo;

  const _MediaItem({
    required this.label,
    required this.path,
    this.isVideo = false,
  });
}

/// 媒体轮播：一次展示一项，带左右箭头与页码指示。
class _MediaCarousel extends StatefulWidget {
  final List<_MediaItem> items;

  const _MediaCarousel({required this.items});

  @override
  State<_MediaCarousel> createState() => _MediaCarouselState();
}

class _MediaCarouselState extends State<_MediaCarousel> {
  final PageController _controller = PageController();

  /// 媒体区自己的焦点节点：手柄要在「信息栏」和「媒体资源」之间来回走，
  /// 所以这里必须是一个可聚焦节点，而不是只能摸的 PageView。
  final FocusNode _focusNode = FocusNode(debugLabel: 'media-carousel');

  /// 翻页箭头不参与手柄遍历，避免方向键停在两个小箭头上。
  final FocusNode _arrowFocus = FocusNode(
    debugLabel: 'media-arrow',
    skipTraversal: true,
    canRequestFocus: false,
  );
  int _index = 0;

  @override
  void dispose() {
    _arrowFocus.dispose();
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 手柄：左右翻页，A 看大图。
  ///
  /// 翻到头之后不再吃掉左右键，把它交还给焦点遍历，
  /// 这样从媒体区还能继续走到左侧信息栏或顶栏。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bindings = GamepadBindingService.instance.bindings;
    final key = event.logicalKey;
    final prev =
        key == bindings.keyOf(GamepadAction.prevGame) ||
        key == LogicalKeyboardKey.arrowLeft;
    final next =
        key == bindings.keyOf(GamepadAction.nextGame) ||
        key == LogicalKeyboardKey.arrowRight;
    if (prev || next) {
      if (widget.items.length <= 1) return KeyEventResult.ignored;
      final target = prev ? _index - 1 : _index + 1;
      if (target < 0 || target >= widget.items.length) {
        return KeyEventResult.ignored;
      }
      _jump(prev ? -1 : 1);
      return KeyEventResult.handled;
    }
    final open =
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.gameButtonA;
    if (open) {
      if (widget.items.isEmpty) return KeyEventResult.ignored;
      _openViewer(widget.items[_index.clamp(0, widget.items.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 全屏查看当前媒体：手柄 A 打开，A / B / 点击任意处关闭。
  void _openViewer(_MediaItem item) {
    if (item.isVideo) return;
    showGamepadDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.9),
      builder: (_) => _MediaViewer(item: item),
    );
  }

  @override
  void didUpdateWidget(covariant _MediaCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.items, widget.items)) return;

    // 条目被删除后重新解析列表：优先停留在原来那一项（按路径匹配），
    // 否则把页码夹回合法范围，避免停在已被删除的项上。
    final oldPath = _index < oldWidget.items.length
        ? oldWidget.items[_index].path
        : null;
    var next = oldPath == null
        ? -1
        : widget.items.indexWhere((it) => it.path == oldPath);
    if (next < 0) next = _index;
    final maxIndex = widget.items.isEmpty ? 0 : widget.items.length - 1;
    if (next > maxIndex) next = maxIndex;
    _index = next;

    // PageController 的页位置不会随条目数自动收缩：条目减少而页仍停在
    // 越界位置时，PageView 会显示空白。下一帧（列表重建后）跳回合法页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      if (_controller.page?.round() == _index) return;
      _controller.jumpToPage(_index);
    });
  }

  void _jump(int delta) {
    if (widget.items.length <= 1) return;
    final next = (_index + delta) % widget.items.length;
    final target = next < 0 ? next + widget.items.length : next;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return GlassCard(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.photo_library_outlined,
                size: 42,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                '暂无媒体资源',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              ),
              const SizedBox(height: 6),
              Text(
                '点击右上角编辑按钮可搜刮 Logo、卡带盒、卡带、全家福等资源。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 不再额外占用底部空间放页码标志点：资源区直接铺满，与右侧简介区等高。
    return FocusGlow(
      radius: 14,
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        child: Stack(
          children: [
            PageView.builder(
              controller: _controller,
              itemCount: widget.items.length,
              onPageChanged: (i) => _index = i,
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: _MediaPage(
                  item: widget.items[i],
                  index: i,
                  total: widget.items.length,
                ),
              ),
            ),
            if (widget.items.length > 1) ...[
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Center(child: _arrow(Icons.chevron_left, -1)),
              ),
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                child: Center(child: _arrow(Icons.chevron_right, 1)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 左右翻页箭头：无底色的小箭头，低透明度，需要时才被注意到。
  Widget _arrow(IconData icon, int delta) {
    return IconButton(
      tooltip: delta > 0 ? '下一张' : '上一张',
      // 箭头只服务手指：手柄翻页由媒体区的焦点节点统一处理，
      // 否则方向键会先落在这两个小箭头上，看起来像「卡住」。
      focusNode: _arrowFocus,
      iconSize: 18,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 26, height: 44),
      color: AppTheme.textSecondary.withValues(alpha: 0.38),
      highlightColor: AppTheme.accent.withValues(alpha: 0.08),
      splashColor: Colors.transparent,
      icon: Icon(icon),
      onPressed: () => _jump(delta),
    );
  }
}

class _MediaPage extends StatelessWidget {
  final _MediaItem item;
  final int index;
  final int total;

  const _MediaPage({
    required this.item,
    required this.index,
    required this.total,
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.all(10),
      child: Column(
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                // 与外层毛玻璃卡片同为白色，取消原来的灰色窗口底。
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder: (context, constraints) => item.isVideo
                    ? Center(
                        child: VideoPreview(
                          path: item.path,
                          placeholderHeight: 160,
                        ),
                      )
                    // 高清媒体图按展示区域解码，避免原图整张进内存。
                    : DecodedFileImage(
                        item.path,
                        displayWidth: constraints.maxWidth,
                        displayHeight: constraints.maxHeight,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Center(
                          child: Icon(
                            Icons.broken_image_outlined,
                            size: 32,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                item.label,
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
              ),
              const SizedBox(width: 8),
              Text(
                '${index + 1} / $total',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 媒体全屏查看：手柄 A / B、Esc 或点击任意处关闭。
class _MediaViewer extends StatelessWidget {
  const _MediaViewer({required this.item});

  final _MediaItem item;

  KeyEventResult _onKey(BuildContext context, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bindings = GamepadBindingService.instance.bindings;
    final key = event.logicalKey;
    final close =
        key == bindings.keyOf(GamepadAction.back) ||
        key == bindings.keyOf(GamepadAction.open) ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.gameButtonB ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select;
    if (!close) return KeyEventResult.ignored;
    Navigator.of(context).maybePop();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) => _onKey(context, event),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        child: Center(
          child: InteractiveViewer(
            maxScale: 4,
            child: DecodedFileImage(
              item.path,
              displayWidth: MediaQuery.sizeOf(context).width,
              displayHeight: MediaQuery.sizeOf(context).height,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Icon(
                Icons.broken_image_outlined,
                size: 48,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶栏元素（标题行、溢出菜单）的统一高度。
///
/// 高度不一致会让整行高低不齐，这里抽成常量统一约束。
const double kDetailHeaderChipHeight = 34;

/// 详情页溢出菜单中的操作：重命名 ROM 与编辑条目等低频操作收进这里。
enum _DetailAction { renameRom, edit }
