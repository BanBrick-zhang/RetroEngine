import 'package:flutter/material.dart';

import '../models/library.dart';
import '../services/gamepad_binding_service.dart';
import '../theme.dart';
import '../widgets/gamepad_navigation.dart';
import '../widgets/library_carousel.dart';

/// 展示模式工作区：以轮播图浏览各平台游戏的封面。
///
/// 单屏布局：全幅封面轮播（[LibraryCarousel]），滑到平台首/尾继续越界即
/// 切换平台，形成跨平台的连续浏览；主屏只显示轮播图，不内嵌媒体轮播。
class ShowcaseWorkspace extends StatefulWidget {
  const ShowcaseWorkspace({
    super.key,
    required this.platform,
    this.filter = '',
    this.initialGameKey,
    this.onGameChanged,
    this.onOverflow,
    this.onOpen,
  });

  final PlatformLibrary platform;

  /// 顶栏搜索关键字：展示视图同样按游戏名 / ROM 文件名过滤。
  final String filter;

  /// 冷启动 / 模式切换时优先定位到该游戏键（uuid，退回 ROM 文件名）。
  final String? initialGameKey;

  /// 轮播当前居中的游戏变化时回调（外壳据此记录离开位置）。
  final void Function(GameEntry game)? onGameChanged;

  /// 在首/尾页继续越界（外壳切换平台）。
  final ValueChanged<int>? onOverflow;

  /// 打开游戏详情。
  final ValueChanged<GameEntry>? onOpen;

  @override
  State<ShowcaseWorkspace> createState() => _ShowcaseWorkspaceState();
}

class _ShowcaseWorkspaceState extends State<ShowcaseWorkspace> {
  final LibraryCarouselController _carouselController =
      LibraryCarouselController();
  int _index = 0;
  bool _autoPlay = true;

  List<GameEntry> get _games {
    final query = widget.filter.trim().toLowerCase();
    final games = widget.platform.games;
    if (query.isEmpty) return games;
    return games
        .where(
          (g) =>
              g.name.toLowerCase().contains(query) ||
              g.file.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  /// 按游戏键（uuid / ROM 文件名）在可见列表里定位初始下标。
  int _resolveInitialIndex() {
    final key = widget.initialGameKey;
    if (key == null || key.isEmpty) return 0;
    final games = _games;
    for (var i = 0; i < games.length; i++) {
      final g = games[i];
      final id = g.id;
      if ((id != null && id.isNotEmpty && id == key) || g.file == key) {
        return i;
      }
    }
    return 0;
  }

  @override
  void initState() {
    super.initState();
    _index = _resolveInitialIndex();
    // 部分手柄把十字键报成原生轴事件（不产生 KeyEvent），轮播自身的
    // onKeyEvent 收不到，需要在全局方向钩子里把它接成翻页。
    GamepadDirectionHooks.add(_handleAxisDirection);
  }

  @override
  void dispose() {
    GamepadDirectionHooks.remove(_handleAxisDirection);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ShowcaseWorkspace old) {
    super.didUpdateWidget(old);
    if (old.platform.directory != widget.platform.directory ||
        old.filter != widget.filter) {
      _index = 0;
    }
  }

  /// 十字键被报成轴（hat / 摇杆轴）时，左右即封面轮播翻页。
  ///
  /// 返回 true 表示已消费，[GamepadNavigationHandler] 不再退回方向遍历
  /// （否则方向会把焦点从轮播上移走，表现为「按左右翻不动页」）。
  bool _handleAxisDirection(TraversalDirection direction) {
    if (!mounted || !_carouselController.isAttached) return false;
    if (direction == TraversalDirection.left) {
      _carouselController.jump(-1);
      return true;
    }
    if (direction == TraversalDirection.right) {
      _carouselController.jump(1);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final entries = <CarouselEntry>[
      for (final game in _games)
        CarouselEntry(platform: widget.platform, game: game),
    ];
    if (entries.isEmpty) {
      final filtering = widget.filter.trim().isNotEmpty;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              filtering ? Icons.search_off : Icons.movie_filter_outlined,
              size: 48,
              color: AppTheme.textSecondary,
            ),
            const SizedBox(height: 12),
            Text(
              filtering
                  ? '没有匹配「${widget.filter.trim()}」的游戏'
                  : '${widget.platform.platform} 还没有游戏',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
            if (!filtering) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '切到编辑模式先做一次搜刮吧',
                style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
            ],
          ],
        ),
      );
    }
    final carousel = Stack(
      children: <Widget>[
        Positioned.fill(
          child: LibraryCarousel(
            key: ValueKey('${widget.platform.directory}/${widget.filter}'),
            entries: entries,
            bindings: GamepadBindingService.instance.bindings,
            controller: _carouselController,
            initialIndex: _index,
            onIndexChanged: (i) {
              setState(() => _index = i);
              final games = _games;
              if (i >= 0 && i < games.length) {
                widget.onGameChanged?.call(games[i]);
              }
            },
            onOverflow: widget.onOverflow,
            onOpen: (entry) => widget.onOpen?.call(entry.game),
          ),
        ),
        Positioned(
          right: 12,
          top: 8,
          child: Row(
            children: <Widget>[
              IconButton(
                tooltip: '上一页',
                iconSize: 18,
                onPressed: () => _carouselController.jump(-1),
                icon: Icon(Icons.chevron_left, color: AppTheme.textPrimary),
              ),
              IconButton(
                tooltip: _autoPlay ? '暂停自动轮播' : '开启自动轮播',
                iconSize: 18,
                onPressed: () => setState(() => _autoPlay = !_autoPlay),
                icon: Icon(
                  _autoPlay
                      ? Icons.pause_circle_outline
                      : Icons.play_circle_outline,
                  color: AppTheme.textPrimary,
                ),
              ),
              IconButton(
                tooltip: '下一页',
                iconSize: 18,
                onPressed: () => _carouselController.jump(1),
                icon: Icon(Icons.chevron_right, color: AppTheme.textPrimary),
              ),
            ],
          ),
        ),
      ],
    );
    // 主屏只显示全幅封面轮播，不内嵌媒体轮播区。
    return carousel;
  }
}
