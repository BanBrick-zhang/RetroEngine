import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../data/pinyin_initials.dart';
import '../models/gamepad_binding.dart';
import '../models/library.dart';
import '../models/play_stats.dart';
import '../services/playtime_service.dart';
import '../theme.dart';
import 'decoded_file_image.dart';

/// 轮播里的一页：某个平台下的一款游戏。
///
/// 轮播既要能展示单个平台，也要能展示「最近游玩 / 收藏」这种跨平台集合，
/// 因此每一页都自带所属平台，不再依赖单一 `platform` 字段。
class CarouselEntry {
  const CarouselEntry({required this.platform, required this.game});

  final PlatformLibrary platform;
  final GameEntry game;

  /// 用于判断列表是否真的换了内容（父级每次 build 都会新建列表）。
  String get signature =>
      '${platform.directory}\u0000${game.file}\u0000${game.name}';
}

/// 外部控制轮播翻页（手柄左右键、键盘方向键）。
class LibraryCarouselController {
  _LibraryCarouselState? _state;

  /// 当前居中页下标。
  int get index => _state?._index ?? 0;

  /// 向前 / 向后翻一页。
  void jump(int delta) => _state?._jump(delta);

  /// 是否存在可用的轮播实例。
  bool get isAttached => _state != null;
}

/// 游戏库轮播视图：正方形封面卡片，信息直接叠加在封面上。
///
/// 采用“书柜”式布局：居中卡片完整显示，左右相邻卡片缩小、下沉并虚化；
/// 切换时卡片一升一降，形成上浮/下沉的过渡。只有两侧卡片带投影与模糊，
/// 中间卡片保持干净，既强化层次，也避免模糊层反复重建造成闪烁。
class LibraryCarousel extends StatefulWidget {
  /// 轮播内容。单平台视图传入该平台的游戏，分类视图传入跨平台集合。
  final List<CarouselEntry> entries;

  /// 父级（游戏库页）已经加载好的游玩统计（gameKey -> PlayStats）。
  ///
  /// 轮播不再自己读取统计：同一批数据此前被库页与轮播各加载一遍，
  /// 现在统一由库页批量加载并下发，切平台 / 次数变化都随父级重建刷新。
  final Map<String, PlayStats> stats;

  final ValueChanged<CarouselEntry> onOpen;

  /// 当前居中页变化回调，供外部（如手柄 A 键）知道打开哪一款。
  final ValueChanged<int>? onIndexChanged;

  /// 手柄映射：左右键的动作由设置页决定，这里按映射解析。
  final GamepadBindings? bindings;

  /// 外部翻页控制器（手柄在网格的标题栏按钮上时也能翻页）。
  final LibraryCarouselController? controller;

  /// 在首 / 尾页继续向后 / 向前翻时触发，参数为方向（+1 向后，-1 向前）。
  ///
  /// 库页据此切换到下一个 / 上一个标签（平台或分类），并由新视图决定
  /// 从第一页还是最后一页开始，形成「滑到底再滑就换平台」的连续感。
  final ValueChanged<int>? onOverflow;

  /// 初始居中页：从上一个标签的末尾绕过来时传入最后一页。
  final int initialIndex;

  const LibraryCarousel({
    super.key,
    required this.entries,
    required this.onOpen,
    this.stats = const <String, PlayStats>{},
    this.onIndexChanged,
    this.bindings,
    this.controller,
    this.onOverflow,
    this.initialIndex = 0,
  });

  @override
  State<LibraryCarousel> createState() => _LibraryCarouselState();
}

class _LibraryCarouselState extends State<LibraryCarousel> {
  /// 相邻两张卡片之间的缝隙；视口比例按「卡片边长 + 该缝隙」换算，
  /// 保证中间卡片左右两侧的卡片紧贴着它，而不是隔开一整屏。
  static const double _cardGap = 10;

  /// 视口比例同时决定中间卡片宽度与两侧露出比例，由可用区域动态换算。
  late PageController _controller;
  double _fraction = 0.82;
  int _index = 0;

  /// 首 / 尾页继续拖动时累计的越界距离，超过阈值即交给上层切换标签。
  double _edgePull = 0;
  bool _overflowHandled = false;
  static const double _overflowThreshold = 46;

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

  /// 上一次的内容签名：父级重建会新建列表，只在内容真的变化时重置页码。
  String _signature = '';

  @override
  void initState() {
    super.initState();
    final count = widget.entries.length;
    _index = count == 0 ? 0 : widget.initialIndex.clamp(0, count - 1);
    _controller = PageController(
      viewportFraction: _fraction,
      initialPage: _index,
    );
    _signature = _signatureOf(widget.entries);
    _attachController();
    // 首帧后预解码相邻封面，减少左右切换时图片从占位符跳出的闪烁。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _precacheAround(_index);
    });
  }

  void _attachController() {
    widget.controller?._state = this;
  }

  static String _signatureOf(List<CarouselEntry> entries) {
    if (entries.isEmpty) return '';
    final buffer = StringBuffer()..write(entries.length);
    for (final entry in entries) {
      buffer
        ..write('|')
        ..write(entry.signature);
    }
    return buffer.toString();
  }

  /// 按轮播可用区域换算视口比例。
  ///
  /// 卡片固定为正方形，边长受可用高度约束：横屏时高度远小于屏宽，若仍按
  /// 屏宽比例分页，一页会占掉整屏宽、把相邻卡片推到屏幕外，于是出现
  /// 「一屏只显示一张、左右空一大片」。这里改为让一页刚好等于
  /// 「卡片边长 + 一条缝隙」，相邻卡片便紧贴中间卡片、同屏可见多张。
  void _syncViewport(BoxConstraints constraints) {
    final width = constraints.maxWidth;
    final height = constraints.maxHeight;
    if (width <= 0 || height <= 0) return;
    final landscape = width > height * 1.2;
    // 竖屏卡片占屏宽 82%（受高度约束时收窄）；横屏则把高度用满。
    final side = landscape
        ? math.min(height - 6, width * 0.5)
        : math.min(width * 0.82, height - 6);
    final fraction = ((side + _cardGap) / width).clamp(0.2, 0.92);
    if ((fraction - _fraction).abs() < 0.01) return;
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
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._state = null;
      _attachController();
    }
    // 内容真正变化（换平台 / 分类增删）时才重置页码与字母条滚动位置，
    // 父级普通的重建（统计刷新）不应该把用户翻到的页打回第一页。
    //
    // 父级复用同一个列表实例时内容必然没变：直接跳过 O(n) 的签名计算。
    if (identical(widget.entries, oldWidget.entries)) return;
    final signature = _signatureOf(widget.entries);
    if (signature == _signature) return;
    _signature = signature;
    _index = 0;
    _centeredMarker = -1;
    // 列表内容变了：首字母条与封面存在性都要重新计算。
    _markerEntries = null;
    _existsCache.clear();
    if (_letterScroll.hasClients) _letterScroll.jumpTo(0);
    // 换成另一个平台的列表时，PageView 会沿用旧的滚动偏移，必须显式回到
    // 第一页，否则「切到新平台却停在该平台第 N 款」的错位会一直存在。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      _controller.jumpToPage(0);
      _precacheAround(0);
    });
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller?._state = null;
    _controller.dispose();
    _letterScroll.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 预解码相邻封面，必须与卡片使用同一解码尺寸，才能真正复用缓存。
  void _precacheAround(int index) {
    final side = _cardSide;
    if (side <= 0) return;
    final entries = widget.entries;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    for (final offset in const <int>[1, -1]) {
      final target = index + offset;
      if (target < 0 || target >= entries.length) continue;
      final file = _coverFile(entries[target]);
      if (file == null || !_exists(file)) continue;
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

  /// 拖动越过首 / 尾页时切换标签。
  ///
  /// 通知发生在滚动位置更新过程中（布局阶段），直接回调父级 `setState`
  /// 会触发「build 期间 markNeedsBuild」，因此统一推到帧尾执行。
  bool _handleScrollNotification(ScrollNotification notification) {
    if (widget.onOverflow == null) return false;
    if (notification is ScrollStartNotification ||
        notification is ScrollEndNotification) {
      _edgePull = 0;
      _overflowHandled = false;
      return false;
    }
    if (notification is! OverscrollNotification || _overflowHandled) {
      return false;
    }
    final metrics = notification.metrics;
    final forward = notification.overscroll > 0;
    final atEnd = metrics.pixels >= metrics.maxScrollExtent - 0.5;
    final atStart = metrics.pixels <= metrics.minScrollExtent + 0.5;
    // 只有「已经在端点还继续往后拉」才算越界，普通拖动不触发切换。
    if ((forward && !atEnd) || (!forward && !atStart)) return false;
    _edgePull += notification.overscroll.abs();
    if (_edgePull < _overflowThreshold) return false;
    _overflowHandled = true;
    _edgePull = 0;
    final delta = forward ? 1 : -1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onOverflow?.call(delta);
    });
    return false;
  }

  void _jump(int delta) {
    final count = widget.entries.length;
    if (count == 0) return;
    final target = _index + delta;
    // 已经在首 / 尾页：把「继续翻」的意思交给上层，用于切换标签。
    if (target < 0 || target >= count) {
      widget.onOverflow?.call(delta);
      return;
    }
    if (target == _index) return;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    if (entries.isEmpty) return const SizedBox.shrink();

    // 条目被外部删除后页码可能越界，取当前有效页。
    final index = _index.clamp(0, entries.length - 1);

    return Padding(
      padding: EdgeInsets.fromLTRB(6, 4, 6, AppTheme.bottomNavClearance + 8),
      child: Column(
        children: [
          Expanded(
            // 先拿到实际可用区域再换算视口比例：横屏 / 分屏 / 平板都按同一
            // 规则得到「卡片贴卡片」的排布。
            child: LayoutBuilder(
              builder: (context, constraints) {
                _syncViewport(constraints);
                // 手柄左右方向键切换上一款 / 下一款；点击卡片仍由卡片自身处理。
                return Focus(
                  focusNode: _focusNode,
                  autofocus: true,
                  onKeyEvent: _handleKeyEvent,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _handleScrollNotification,
                    child: PageView.builder(
                      controller: _controller,
                      itemCount: entries.length,
                      allowImplicitScrolling: true,
                      onPageChanged: (i) {
                        setState(() => _index = i);
                        widget.onIndexChanged?.call(i);
                        _precacheAround(i);
                      },
                      itemBuilder: (context, i) => _pageItem(entries[i], i),
                    ),
                  ),
                );
              },
            ),
          ),
          if (entries.length > 1) ...[
            // 字母条整体下移并缩小，把中间区域尽量留给封面卡片。
            const SizedBox(height: 12),
            _letterStrip(entries, index),
          ],
        ],
      ),
    );
  }

  /// 手柄 / 键盘左右键：切换上一款、下一款游戏。
  ///
  /// L/R 在库页表示「切换平台」，这里不再拦截，交给上层处理。
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final action = widget.bindings?.actionOf(key);
    if (action == GamepadAction.prevGame) {
      _jump(-1);
      return KeyEventResult.handled;
    }
    if (action == GamepadAction.nextGame) {
      _jump(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 单页：在可用区域内保持 1:1 的方形卡片并居中。
  ///
  /// 卡片本身只构建一次，滚动时仅由 [_BookshelfPage] 调整位移与缩放。
  /// 页内留白只保留很小的一圈，避免相邻卡片之间出现过大的空隙。
  Widget _pageItem(CarouselEntry entry, int index) {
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
            // 一页宽度已经等于「卡片边长 + 缝隙」，这里减去缝隙两侧的留白，
            // 卡片就能把高度用满，同时与相邻卡片只隔一条窄缝。
            final cardSide = math.min(
              constraints.maxWidth - _cardGap,
              constraints.maxHeight - 6,
            );
            // 封面显示区域要再减去卡片自身 8 的内边距。
            final coverSide = cardSide > 16 ? cardSide - 16 : 0.0;
            if (coverSide > 0 && coverSide != _cardSide) _cardSide = coverSide;
            return Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: _cardGap / 2,
                  vertical: 3,
                ),
                child: SizedBox.square(
                  dimension: cardSide,
                  child: _gameCard(entry, index, coverSide),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _gameCard(CarouselEntry entry, int index, double coverSide) {
    final game = entry.game;
    // 横屏卡片边长更小，标题同步收紧，避免文字把封面盖掉大半。
    final compact = coverSide > 0 && coverSide < 260;
    final name = _nameOf(game);
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    final meta = [
      if (developer != null && developer.isNotEmpty) developer,
      if (releaseDate != null && releaseDate.isNotEmpty) releaseDate,
    ].join(' · ');
    // 时长角标与显示条件共用一次计算，避免重复拼统计键。
    final playSeconds = _playSeconds(entry);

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
          widget.onOpen(entry);
        }
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _cover(entry, coverSide),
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
            // 底部信息层：游戏名、开发商与发售日期，居中显示，不展示简介。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(
                  compact ? 11 : 14,
                  compact ? 34 : 46,
                  compact ? 11 : 14,
                  compact ? 9 : 13,
                ),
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
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: compact ? 1 : 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: compact ? 13.5 : 17,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 4),
                    // 没有开发商 / 发售日期时留一行空白占位：这一行必须一直存在，
                    // 否则同人图卡片会被撑高、游戏名整体下移，和其他卡片对不齐。
                    Text(
                      meta.isEmpty ? ' ' : meta,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.86),
                        fontSize: compact ? 10.5 : 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // 游玩时长固定在封面右上角；其余角标（待搜刮 / 视频 / 缺 ROM /
            // 页码）不再显示，卡片只保留这四项信息。
            if (playSeconds > 0)
              Positioned(
                right: 12,
                top: 12,
                child: _Pill(
                  icon: Icons.schedule_rounded,
                  text: PlayTimeFormat.compact(playSeconds),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 单个字母格的宽度（22 的字母 + 左右各 2 的间距），窗口按 3 个字母固定。
  static const double _letterCellWidth = 26;
  static const double _letterWindowWidth = _letterCellWidth * 3;

  /// 底部首字母指示条：按库内顺序取出首字母（重复的只保留第一次出现）。
  ///
  /// 不渲染左右箭头，整体居中且只露出约 3 个字母的窗口，其余字母可手动横向
  /// 拖动查看；点按或拖动字母即可跳到该首字母的第一个游戏，当前字母会自动
  /// 滚动到窗口中央。手柄左右切换游戏时同样会跟随居中。
  Widget _letterStrip(List<CarouselEntry> entries, int index) {
    final markers = _markersFor(entries);
    if (markers.isEmpty) return const SizedBox(height: 24);
    final current = PinyinInitials.of(_nameOf(entries[index].game));
    final currentMarker = markers
        .indexWhere((m) => m.letter == current)
        .clamp(0, markers.length - 1);

    // 当前字母变化时把它滚动到窗口中央（首尾受滚动边界约束自然靠边）。
    if (currentMarker != _centeredMarker) {
      _centeredMarker = currentMarker;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _centerLetter(markers.length),
      );
    }

    return Center(
      child: SizedBox(
        width: _letterWindowWidth,
        height: 24,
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
                      width: 22,
                      height: 22,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: marker.letter == current
                            ? AppTheme.accent
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        marker.letter,
                        style: TextStyle(
                          fontSize: 10.5,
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
        (_centeredMarker * _letterCellWidth -
                (_letterWindowWidth - _letterCellWidth) / 2)
            .clamp(0.0, max);
    _letterScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  List<_InitialMarker> _buildMarkers(List<CarouselEntry> entries) {
    final markers = <_InitialMarker>[];
    final seen = <String>{};
    for (var i = 0; i < entries.length; i++) {
      final letter = PinyinInitials.of(_nameOf(entries[i].game));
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
    // 每个字母占 22 宽 + 左右各 2 的间距，共 26。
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

  int _playSeconds(CarouselEntry entry) {
    final key = PlaytimeService.gameKeyOf(entry.platform, entry.game);
    return widget.stats[key]?.playSeconds ?? 0;
  }

  /// 首字母条缓存。
  ///
  /// 每次 build 都对整库做一次拼音首字母提取，在千级列表上足够卡掉一帧；
  /// 父级已保证 entries 列表实例稳定，这里按对象标识直接复用。
  List<CarouselEntry>? _markerEntries;
  List<_InitialMarker> _markerCache = const <_InitialMarker>[];

  List<_InitialMarker> _markersFor(List<CarouselEntry> entries) {
    if (identical(entries, _markerEntries)) return _markerCache;
    _markerEntries = entries;
    _markerCache = _buildMarkers(entries);
    return _markerCache;
  }

  /// 封面 / 同人图存在性缓存：拖动时每帧都会重建 3 页卡片，
  /// 每页一次 `existsSync` 会持续占用同步 I/O。
  final Map<String, bool> _existsCache = <String, bool>{};

  bool _exists(File file) {
    final cached = _existsCache[file.path];
    if (cached != null) return cached;
    if (_existsCache.length > 1024) _existsCache.clear();
    final exists = file.existsSync();
    _existsCache[file.path] = exists;
    return exists;
  }

  /// 封面文件；应用分类的封面本身就是原生写好的绝对路径。
  File? _coverFile(CarouselEntry entry) {
    final cover = entry.game.cover;
    if (cover == null || cover.isEmpty) return null;
    // '@' 开头的是虚拟平台目录（如已安装应用），不能拿来拼路径。
    if (entry.platform.directory.startsWith('@')) return File(cover);
    return File(p.join(entry.platform.directory, cover));
  }

  Widget _cover(CarouselEntry entry, double side) {
    final file = _coverFile(entry);
    if (file == null || !_exists(file)) return _coverPlaceholder();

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
      child: Icon(
        Icons.gamepad_outlined,
        size: 44,
        color: AppTheme.textSecondary,
      ),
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
        // 景深：中心卡片最大最清晰，两侧卡片缩小、下沉、虚化并轻微向中心倾斜，
        // 同时降低透明度并叠一层投影，让「当前卡」与「邻卡」一眼可辨。
        // 横屏几乎不做缩放/下沉/倾斜：卡片本身已经贴着中间那张，再有明显的
        // 缩放下沉就会重新拉开间距。
        final scale = landscape ? 0.99 + 0.01 * focus : 0.84 + 0.16 * focus;
        final dy = (landscape ? 1.0 : 12.0) * distance;
        final opacity = landscape ? 0.78 + 0.22 * focus : 0.42 + 0.58 * focus;
        // 沿 Y 轴做轻微 3D 倾斜，方向跟随滑动方向，增强翻页立体感。
        final rotationY = (landscape ? 0.02 : 0.12) * delta.clamp(-1.0, 1.0);
        // 失焦程度随距离增长：邻卡轻微发虚，滑动中更远的卡片明显模糊。
        // 模糊只作用在卡片本身上，不参与投影，避免阴影跟着糊成一片。
        final blur = (landscape ? 2.5 : 6.0) * distance;
        // 投影同样按距离加深：中间卡片保持干净，两侧卡片下沉后带出落影。
        final shadowAlpha = (landscape ? 0.18 : 0.34) * distance;

        Widget card = child!;
        if (blur > 0.05) {
          card = ImageFiltered(
            imageFilter: ImageFilter.blur(
              sigmaX: blur,
              sigmaY: blur,
              tileMode: TileMode.decal,
            ),
            child: card,
          );
        }
        if (shadowAlpha > 0.01) {
          card = DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: shadowAlpha),
                  blurRadius: 24 * distance + 10,
                  spreadRadius: 3 * distance,
                  offset: Offset(0, 10 * distance + 2),
                ),
              ],
            ),
            child: card,
          );
        }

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
              child: card,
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
          Text(text, style: const TextStyle(color: Colors.white, fontSize: 11)),
        ],
      ),
    );
  }
}
