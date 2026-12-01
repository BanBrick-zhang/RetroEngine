import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../data/pinyin_initials.dart';
import '../models/library.dart';
import '../models/play_stats.dart';
import '../services/playtime_service.dart';
import '../theme.dart';
import 'decoded_file_image.dart';

/// 游戏库轮播视图：正方形封面卡片，信息直接叠加在封面上。
///
/// 采用“书柜”式布局：居中卡片完整显示，左右相邻卡片略微缩小并下沉露出两侧；
/// 切换时卡片一升一降，形成上浮/下沉的过渡。卡片不使用投影，也不渲染背景
/// 毛玻璃铺底，直接使用页面背景，避免切换时模糊层反复重建造成的闪烁。
class LibraryCarousel extends StatefulWidget {
  final PlatformLibrary platform;

  /// 父级（游戏库页）已经加载好的游玩统计（gameKey -> PlayStats）。
  ///
  /// 轮播不再自己读取统计：同一批数据此前被库页与轮播各加载一遍，
  /// 现在统一由库页批量加载并下发，切平台 / 次数变化都随父级重建刷新。
  final Map<String, PlayStats> stats;

  final ValueChanged<GameEntry> onOpen;

  /// 当前居中页变化回调，供外部（如手柄 A 键）知道打开哪一款。
  final ValueChanged<int>? onIndexChanged;

  const LibraryCarousel({
    super.key,
    required this.platform,
    required this.onOpen,
    this.stats = const <String, PlayStats>{},
    this.onIndexChanged,
  });

  @override
  State<LibraryCarousel> createState() => _LibraryCarouselState();
}

class _LibraryCarouselState extends State<LibraryCarousel> {
  /// 视口比例同时决定中间卡片宽度与两侧露出比例。
  ///
  /// 竖屏保持一枚卡片居中、两侧露出窄边；横屏卡片受高度约束、实际宽度变小，
  /// 因此放大视口比例并配合更轻的景深缩放，让相邻卡片一个挨一个、同屏可见多张。
  PageController _controller = PageController(viewportFraction: 0.82);
  double _fraction = 0.82;
  int _index = 0;

  /// 首字母指示条内容层，用于把拖动坐标换算成字母下标。
  final GlobalKey _letterStripKey = GlobalKey();

  /// 字母条横向滚动控制器，用于把当前字母自动滚动到窗口中央。
  final ScrollController _letterScroll = ScrollController();

  /// 接收手柄左右方向键，切换上一款 / 下一款游戏。
  final FocusNode _focusNode = FocusNode(debugLabel: 'carousel');

  /// 上一次居中的字母下标，仅在切换字母时触发滚动，避免每帧重复滚动。
  int _centeredMarker = -1;

  /// 当前封面实际显示边长（首帧布局后由 [_pageItem] 写入）。
  ///
  /// 封面按该尺寸解码，`precacheImage` 也复用同一尺寸，二者才能命中
  /// 同一份解码缓存；未布局前为 0，此时跳过预解码。
  double _cardSide = 0;

  @override
  void initState() {
    super.initState();
    // 首帧后预解码相邻封面，减少左右切换时图片从占位符跳出的闪烁。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _precacheAround(0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.of(context).size;
    final landscape = size.width > size.height;
    // 横屏卡片受高度约束、实际宽度较小，放大视口比例让相邻卡片紧挨、同屏
    // 可见多张；竖屏保持居中卡片 + 两侧窄边。
    final fraction = landscape ? 0.94 : 0.82;
    if ((fraction - _fraction).abs() < 0.02) return;
    final previous = _controller;
    _fraction = fraction;
    _controller = PageController(
      viewportFraction: fraction,
      initialPage: _index,
    );
    // 旧控制器可能仍被当前帧的 PageView 引用，下一帧再释放。
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  @override
  void didUpdateWidget(covariant LibraryCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切换平台后游戏列表完全不同，重置页码与字母条滚动位置，避免残留上一
    // 个平台的偏移；首字母居中逻辑会在 build 时按新列表重新计算。
    if (oldWidget.platform != widget.platform) {
      _index = 0;
      _centeredMarker = -1;
      if (_letterScroll.hasClients) _letterScroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _letterScroll.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 预解码相邻封面，必须与卡片使用同一解码尺寸，才能真正复用缓存。
  void _precacheAround(int index) {
    final side = _cardSide;
    if (side <= 0) return;
    final games = widget.platform.games;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    for (final offset in const <int>[1, -1]) {
      final target = index + offset;
      if (target < 0 || target >= games.length) continue;
      final relative = games[target].cover;
      if (relative == null || relative.isEmpty) continue;
      final file = File(p.join(widget.platform.directory, relative));
      if (!file.existsSync()) continue;
      precacheImage(
        DecodedFileImage.providerFor(
          file.path,
          displayWidth: side,
          displayHeight: side,
          devicePixelRatio: ratio,
        ),
        context,
      );
    }
  }

  void _jump(int delta) {
    final count = widget.platform.games.length;
    if (count <= 1) return;
    final target = (_index + delta).clamp(0, count - 1);
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final games = widget.platform.games;
    if (games.isEmpty) return const SizedBox.shrink();

    // 条目被外部删除后页码可能越界，取当前有效页。
    final index = _index.clamp(0, games.length - 1);

    return Padding(
      padding: EdgeInsets.fromLTRB(
          6, 4, 6, AppTheme.bottomNavClearance + 8),
      child: Column(
        children: [
          Expanded(
            // 手柄左右方向键切换上一款 / 下一款；点击卡片仍由卡片自身处理。
            child: Focus(
              focusNode: _focusNode,
              autofocus: true,
              onKeyEvent: _handleKeyEvent,
              child: PageView.builder(
                controller: _controller,
                itemCount: games.length,
                allowImplicitScrolling: true,
                onPageChanged: (i) {
                  setState(() => _index = i);
                  widget.onIndexChanged?.call(i);
                  _precacheAround(i);
                },
                itemBuilder: (context, i) => _pageItem(games[i], i),
              ),
            ),
          ),
          if (games.length > 1) ...[
            const SizedBox(height: 6),
            _letterStrip(games, index),
          ],
        ],
      ),
    );
  }

  /// 手柄 / 键盘左右方向键：切换上一款、下一款游戏。
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.gameButtonLeft1 ||
        key == LogicalKeyboardKey.gameButtonLeft2) {
      _jump(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.gameButtonRight1 ||
        key == LogicalKeyboardKey.gameButtonRight2) {
      _jump(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 单页：在可用区域内保持 1:1 的方形卡片并居中。
  ///
  /// 卡片本身只构建一次，滚动时仅由 [_BookshelfPage] 调整位移与缩放。
  /// 页内留白只保留很小的一圈，避免相邻卡片之间出现过大的空隙。
  Widget _pageItem(GameEntry game, int index) {
    final size = MediaQuery.of(context).size;
    final landscape = size.width > size.height;
    return RepaintBoundary(
      child: _BookshelfPage(
        controller: _controller,
        index: index,
        landscape: landscape,
        // 按页面约束算出正方形边长，封面即按该尺寸解码。
        child: LayoutBuilder(
          builder: (context, constraints) {
            final cardSide =
                math.min(constraints.maxWidth - 2, constraints.maxHeight - 8);
            // 封面显示区域要再减去卡片自身 8 的内边距。
            final coverSide = cardSide > 16 ? cardSide - 16 : 0.0;
            if (coverSide > 0 && coverSide != _cardSide) _cardSide = coverSide;
            return Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: _gameCard(game, index, coverSide),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _gameCard(GameEntry game, int index, double coverSide) {
    final total = widget.platform.games.length;
    final name = game.name.isEmpty ? p.basename(game.file) : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    final meta = [
      if (developer != null && developer.isNotEmpty) developer,
      if (releaseDate != null && releaseDate.isNotEmpty) releaseDate,
    ].join(' · ');
    final hasCover = game.cover != null && game.cover!.isNotEmpty;
    final hasVideo = game.video != null && game.video!.isNotEmpty;
    final romExists =
        File(p.join(widget.platform.directory, game.file)).existsSync();

    return GlassCard(
      padding: const EdgeInsets.all(8),
      radius: 22,
      blur: 0,
      onTap: () {
        // 点击两侧露出的卡片时先聚焦，再点一次才打开，避免误触。
        if (index != _index) {
          _controller.animateToPage(
            index,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
          );
        } else {
          widget.onOpen(game);
        }
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _cover(game, coverSide),
            // 顶部轻渐变保证页码与状态图标在亮色封面上可读。
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: Container(
                height: 66,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.34),
                      Colors.black.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            // 底部信息层：名称、厂商与发行日期，不展示简介。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 46, 14, 13),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0),
                      Colors.black.withValues(alpha: 0.78),
                    ],
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.86),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (!hasCover)
              const Positioned(
                left: 12,
                top: 12,
                child: _Badge(text: '待搜刮'),
              ),
            Positioned(
              right: 12,
              top: 12,
              child: Row(
                children: [
                  if (_playSeconds(game) > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: _Pill(
                        icon: Icons.schedule_rounded,
                        text: PlayTimeFormat.compact(_playSeconds(game)),
                      ),
                    ),
                  if (hasVideo)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Icon(Icons.movie_outlined,
                          size: 16, color: Colors.white),
                    ),
                  if (!romExists)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Icon(Icons.warning_amber_rounded,
                          size: 16, color: Colors.white),
                    ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.38),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${index + 1}/$total',
                      style: const TextStyle(
                          color: Colors.white, fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 单个字母格的宽度（含左右各 3 的间距），窗口按 3 个字母的宽度固定。
  static const double _letterCellWidth = 34;
  static const double _letterWindowWidth = _letterCellWidth * 3;

  /// 底部首字母指示条：按库内顺序取出首字母（重复的只保留第一次出现）。
  ///
  /// 不渲染左右箭头，整体居中且只露出约 3 个字母的窗口，其余字母可手动横向
  /// 拖动查看；点按或拖动字母即可跳到该首字母的第一个游戏，当前字母会自动
  /// 滚动到窗口中央。手柄左右切换游戏时同样会跟随居中。
  Widget _letterStrip(List<GameEntry> games, int index) {
    final markers = _buildMarkers(games);
    if (markers.isEmpty) return const SizedBox(height: 30);
    final current = PinyinInitials.of(_nameOf(games[index]));
    final currentMarker =
        markers.indexWhere((m) => m.letter == current).clamp(0, markers.length - 1);

    // 当前字母变化时把它滚动到窗口中央（首尾受滚动边界约束自然靠边）。
    if (currentMarker != _centeredMarker) {
      _centeredMarker = currentMarker;
      WidgetsBinding.instance.addPostFrameCallback((_) => _centerLetter(markers.length));
    }

    return Center(
      child: SizedBox(
        width: _letterWindowWidth,
        height: 30,
        child: Listener(
          onPointerMove: (event) => _hitLetterStrip(event.position, markers),
          child: SingleChildScrollView(
            controller: _letterScroll,
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            child: Row(
              key: _letterStripKey,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final marker in markers)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _animateTo(marker.index),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 28,
                      height: 28,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: marker.letter == current
                            ? AppTheme.accent
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        marker.letter,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: marker.letter == current
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: marker.letter == current
                              ? Colors.white
                              : AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 把当前字母格滚动到窗口中央，并限制在合法滚动范围内。
  void _centerLetter(int markerCount) {
    if (!_letterScroll.hasClients) return;
    final max = _letterScroll.position.maxScrollExtent;
    final target =
        (_centeredMarker * _letterCellWidth - (_letterWindowWidth - _letterCellWidth) / 2)
            .clamp(0.0, max);
    _letterScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  List<_InitialMarker> _buildMarkers(List<GameEntry> games) {
    final markers = <_InitialMarker>[];
    final seen = <String>{};
    for (var i = 0; i < games.length; i++) {
      final letter = PinyinInitials.of(_nameOf(games[i]));
      if (!seen.add(letter)) continue;
      markers.add(_InitialMarker(letter: letter, index: i));
    }
    return markers;
  }

  String _nameOf(GameEntry game) =>
      game.name.isEmpty ? p.basename(game.file) : game.name;

  /// 把拖动坐标映射到字母，触发对应页的跳转。
  void _hitLetterStrip(Offset globalPosition, List<_InitialMarker> markers) {
    final box =
        _letterStripKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(globalPosition);
    // 每个字母占 28 宽 + 左右各 3 的间距，共 34。
    var target = (local.dx / _letterCellWidth).floor();
    if (target < 0 || target >= markers.length) return;
    _animateTo(markers[target].index);
  }

  void _animateTo(int target) {
    if (target == _index) return;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  int _playSeconds(GameEntry game) {
    final key = PlaytimeService.gameKeyOf(widget.platform, game);
    return widget.stats[key]?.playSeconds ?? 0;
  }

  Widget _cover(GameEntry game, double side) {
    final relative = game.cover;
    if (relative == null || relative.isEmpty) return _coverPlaceholder();
    final file = File(p.join(widget.platform.directory, relative));
    if (!file.existsSync()) return _coverPlaceholder();

    return DecodedFileImage(
      file.path,
      displayWidth: side > 0 ? side : null,
      displayHeight: side > 0 ? side : null,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => _coverPlaceholder(),
    );
  }

  Widget _coverPlaceholder() => Container(
        color: AppTheme.subtleFill,
        child: Center(
          child: Icon(Icons.gamepad_outlined,
              size: 44, color: AppTheme.textSecondary),
        ),
      );
}

/// 书柜式单页：随滚动位置在“上浮聚焦”和“下沉”之间过渡。
///
/// [child] 在外部构建并缓存，这里只调整位移与缩放，避免滚动时重建封面图片。
class _BookshelfPage extends StatelessWidget {
  final PageController controller;
  final int index;
  final Widget child;

  /// 横屏时弱化景深缩放与下沉，让相邻卡片一个挨一个、同屏可见多张。
  final bool landscape;

  const _BookshelfPage({
    required this.controller,
    required this.index,
    required this.child,
    this.landscape = false,
  });

  double get _page {
    if (controller.hasClients && controller.position.haveDimensions) {
      return controller.page ?? controller.initialPage.toDouble();
    }
    return controller.initialPage.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      child: child,
      builder: (context, child) {
        final delta = (_page - index);
        final distance = delta.abs().clamp(0.0, 1.0);
        final focus = 1.0 - distance;
        // 景深：中心卡片最大最清晰，两侧卡片缩小、下沉并轻微向中心倾斜，
        // 同时降低透明度形成层次。卡片不使用投影。
        // 横屏弱化缩放/下沉/倾斜，使相邻卡片紧挨且同屏可见多张。
        final scale = landscape
            ? 0.95 + 0.05 * focus
            : 0.86 + 0.14 * focus;
        final dy = (landscape ? 4.0 : 10.0) * distance;
        final opacity = landscape
            ? 0.7 + 0.3 * focus
            : 0.45 + 0.55 * focus;
        // 沿 Y 轴做轻微 3D 倾斜，方向跟随滑动方向，增强翻页立体感。
        final rotationY = (landscape ? 0.05 : 0.12) * delta.clamp(-1.0, 1.0);

        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, dy),
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0012)
                ..rotateY(rotationY)
                ..scaleByDouble(scale, scale, scale, 1),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// 底部字母条上的一个首字母及其对应页。
class _InitialMarker {
  final String letter;
  final int index;

  const _InitialMarker({required this.letter, required this.index});
}

/// 封面左上角的角标。
class _Badge extends StatelessWidget {
  final String text;

  const _Badge({required this.text});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.accent,
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(text,
            style: TextStyle(color: AppTheme.onAccent, fontSize: 11)),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Pill({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.38),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Text(text,
              style: const TextStyle(color: Colors.white, fontSize: 11)),
        ],
      ),
    );
  }
}