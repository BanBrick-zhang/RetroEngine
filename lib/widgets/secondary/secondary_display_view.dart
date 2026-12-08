import 'dart:io';

import 'package:flutter/material.dart';

import '../../services/dual_screen_service.dart';
import '../../theme.dart';
import '../decoded_file_image.dart';
import '../video_preview.dart';

/// 应用 Logo 资源（与主界面选项菜单、Android 启动图标同源）。
const String _kAppIconAsset = 'img/RetroEngine.png';

/// 副屏（第二块屏幕）的渲染界面。
///
/// 该 Widget 同时被副屏引擎（`secondary_main.dart`）使用，
/// 因此只依赖可序列化的 [SecondaryPanel]，不引用主屏页面状态。
class SecondaryDisplayView extends StatelessWidget {
  const SecondaryDisplayView({super.key, required this.panel});

  final SecondaryPanel? panel;

  @override
  Widget build(BuildContext context) {
    final current = panel;
    final kind = current?.kind ?? SecondaryPanelKind.idle;
    // 必须挂在 Material 上：MaterialApp 在没有 Material 祖先时会把兜底文本
    // 样式（红字 + 双黄下划线，见 material/app.dart 的 _errorTextStyle）一路
    // 继承下来，于是副屏每一行字下面都贴着两条黄线。这里用透明 Material 提供
    // 正常的文本样式，背景仍由渐变决定。
    return Material(
      type: MaterialType.transparency,
      child: DecoratedBox(
        // 背景跟随当前主题，不再写死深色，浅色主题下副屏与主屏观感一致。
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: AppTheme.palette.backdropColors,
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _SecondaryHeader(
                  hint: current?.hint ?? '副屏',
                  trailing: kind == SecondaryPanelKind.gameMedia
                      ? '${current?.media.length ?? 0} 项媒体'
                      : null,
                ),
                const SizedBox(height: 14),
                Expanded(child: _buildBody(context, current, kind)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    SecondaryPanel? current,
    SecondaryPanelKind kind,
  ) {
    switch (kind) {
      case SecondaryPanelKind.idle:
        return const _IdleBody();
      case SecondaryPanelKind.brand:
        return const _BrandBody();
      case SecondaryPanelKind.gameBrief:
        return SecondaryGameBrief(panel: current!);
      case SecondaryPanelKind.gameMedia:
        return SecondaryMediaSlideshow(
          title: current?.title ?? '',
          subtitle: current?.subtitle ?? '',
          media: current?.media ?? const <SecondaryMediaItem>[],
          initialIndex: current?.initialIndex ?? 0,
        );
      case SecondaryPanelKind.settingsDetail:
        return SecondarySettingsDetail(panel: current!);
    }
  }
}

class _SecondaryHeader extends StatelessWidget {
  const _SecondaryHeader({required this.hint, this.trailing});

  final String hint;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        // 副屏就是副屏，不再在左上角贴「副屏」胶囊标签。
        Expanded(
          child: Text(
            hint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.2,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        if (trailing != null)
          Text(
            trailing!,
            style: TextStyle(
              fontSize: 11,
              height: 1.2,
              color: AppTheme.textSecondary,
            ),
          ),
      ],
    );
  }
}

class _IdleBody extends StatelessWidget {
  const _IdleBody();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.connected_tv_outlined,
            size: 42,
            color: AppTheme.textSecondary.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 12),
          Text(
            '副屏已连接',
            style: TextStyle(
              fontSize: 15,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '在主界面移动焦点，或在游戏详情、设置中选择项目后，\n这里会同步展示对应内容。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// 主界面没有任何游戏卡片被焦点锁定时的品牌页：logo + 应用名居中。
class _BrandBody extends StatelessWidget {
  const _BrandBody();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              image: const DecorationImage(
                image: AssetImage(_kAppIconAsset),
                fit: BoxFit.cover,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: AppTheme.accent.withValues(alpha: 0.28),
                  blurRadius: 22,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'RetroEngine',
            style: TextStyle(
              fontSize: 24,
              height: 1.2,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '复古游戏库',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              letterSpacing: 2,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// 主界面焦点卡片的游戏简介 + 游戏视频。
class SecondaryGameBrief extends StatelessWidget {
  const SecondaryGameBrief({super.key, required this.panel});

  final SecondaryPanel panel;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final landscape = constraints.maxWidth >= constraints.maxHeight;
        final media = _GameVideo(
          path: panel.videoPath,
          coverPath: panel.coverPath,
        );
        final info = _GameBriefInfo(panel: panel);
        if (landscape) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(flex: 55, child: media),
              const SizedBox(width: 18),
              Expanded(flex: 45, child: info),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(flex: 5, child: media),
            const SizedBox(height: 16),
            Expanded(flex: 6, child: info),
          ],
        );
      },
    );
  }
}

class _GameVideo extends StatelessWidget {
  const _GameVideo({required this.path, this.coverPath});

  final String? path;

  /// 没有视频时退回的静态封面（轮播视图只看不播时就走到这里）。
  final String? coverPath;

  @override
  Widget build(BuildContext context) {
    final value = path;
    if (value == null || value.isEmpty) {
      final cover = coverPath;
      if (cover != null && cover.isNotEmpty) {
        return Container(
          decoration: BoxDecoration(
            color: AppTheme.subtleFill,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppTheme.border),
          ),
          clipBehavior: Clip.antiAlias,
          alignment: Alignment.center,
          child: LayoutBuilder(
            builder: (context, constraints) => DecodedFileImage(
              cover,
              displayWidth: constraints.maxWidth,
              displayHeight: constraints.maxHeight,
              fit: BoxFit.contain,
            ),
          ),
        );
      }
      return Container(
        decoration: BoxDecoration(
          color: AppTheme.subtleFill,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.border),
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.movie_outlined,
              size: 34,
              color: AppTheme.textSecondary.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 8),
            Text(
              '暂无预览',
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.border),
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: VideoPreview(path: value, placeholderHeight: 160),
    );
  }
}

class _GameBriefInfo extends StatelessWidget {
  const _GameBriefInfo({required this.panel});

  final SecondaryPanel panel;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            panel.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 20,
              height: 1.25,
              fontWeight: FontWeight.w700,
              color: AppTheme.textPrimary,
            ),
          ),
          if (panel.subtitle.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              panel.subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.3,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
          if (panel.facts.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: panel.facts
                  .map(
                    (fact) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.subtleFill,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        fact,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.2,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  )
                  .toList(growable: false),
            ),
          ],
          const SizedBox(height: 14),
          Expanded(
            child: SingleChildScrollView(
              child: Text(
                panel.body.isEmpty ? '暂无游戏简介。' : panel.body,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.65,
                  color: AppTheme.textPrimary.withValues(alpha: 0.88),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 详情页右侧媒体资源轮播图（整组内容在副屏循环展示）。
class SecondaryMediaSlideshow extends StatefulWidget {
  const SecondaryMediaSlideshow({
    super.key,
    required this.title,
    required this.media,
    this.subtitle = '',
    this.initialIndex = 0,
  });

  final String title;
  final String subtitle;
  final List<SecondaryMediaItem> media;
  final int initialIndex;

  @override
  State<SecondaryMediaSlideshow> createState() =>
      _SecondaryMediaSlideshowState();
}

class _SecondaryMediaSlideshowState extends State<SecondaryMediaSlideshow> {
  late final PageController _controller;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    final start = widget.media.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.media.length - 1);
    _index = start;
    _controller = PageController(initialPage: start);
  }

  @override
  void didUpdateWidget(covariant SecondaryMediaSlideshow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media.length != widget.media.length ||
        oldWidget.title != widget.title) {
      _index = widget.media.isEmpty
          ? 0
          : widget.initialIndex.clamp(0, widget.media.length - 1);
      if (_controller.hasClients) {
        _controller.jumpToPage(_index);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _step(int delta) {
    if (widget.media.length < 2) return;
    final next = (_index + delta) % widget.media.length;
    _controller.animateToPage(
      next,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.media.isEmpty) {
      return Center(
        child: Text(
          '该游戏暂无媒体资源',
          style: TextStyle(
            fontSize: 13,
            height: 1.3,
            color: AppTheme.textSecondary,
          ),
        ),
      );
    }
    final current = widget.media[_index.clamp(0, widget.media.length - 1)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  if (widget.subtitle.isNotEmpty)
                    Text(
                      widget.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.3,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            Text(
              '${_index + 1} / ${widget.media.length}',
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: PageView.builder(
                    controller: _controller,
                    itemCount: widget.media.length,
                    onPageChanged: (value) => setState(() => _index = value),
                    itemBuilder: (context, index) =>
                        _MediaSlide(item: widget.media[index]),
                  ),
                ),
              ),
              Positioned(
                left: 12,
                top: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        current.isVideo
                            ? Icons.play_circle_outline
                            : Icons.image_outlined,
                        size: 13,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        current.label.isEmpty ? '媒体资源' : current.label,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.2,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.media.length > 1) ...<Widget>[
                Positioned(
                  left: 8,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _SlideArrow(
                      icon: Icons.chevron_left,
                      onTap: () => _step(-1),
                    ),
                  ),
                ),
                Positioned(
                  right: 8,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _SlideArrow(
                      icon: Icons.chevron_right,
                      onTap: () => _step(1),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List<Widget>.generate(widget.media.length, (index) {
            final selected = index == _index;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: selected ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: selected ? AppTheme.accent : AppTheme.border,
                borderRadius: BorderRadius.circular(999),
              ),
            );
          }),
        ),
      ],
    );
  }
}

class _MediaSlide extends StatelessWidget {
  const _MediaSlide({required this.item});

  final SecondaryMediaItem item;

  @override
  Widget build(BuildContext context) {
    if (item.isVideo) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: VideoPreview(path: item.path, placeholderHeight: 160),
        ),
      );
    }
    final file = File(item.path);
    if (!file.existsSync()) {
      return ColoredBox(
        color: AppTheme.subtleFill,
        child: Center(
          child: Text(
            '资源文件不存在',
            style: TextStyle(
              fontSize: 12,
              height: 1.2,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
      );
    }
    // 按展示区域解码，避免 4K 封面整张进内存。
    return ColoredBox(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) => DecodedFileImage(
          item.path,
          displayWidth: constraints.maxWidth,
          displayHeight: constraints.maxHeight,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => Center(
            child: Text(
              '图片无法解码',
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SlideArrow extends StatelessWidget {
  const _SlideArrow({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 20, color: Colors.white),
      ),
    );
  }
}

/// 设置界面：当前选中设置项的展开内容。
class SecondarySettingsDetail extends StatelessWidget {
  const SecondarySettingsDetail({super.key, required this.panel});

  final SecondaryPanel panel;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: AppTheme.surface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              panel.title,
              style: TextStyle(
                fontSize: 19,
                height: 1.25,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            if (panel.subtitle.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                panel.subtitle,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
            if (panel.facts.isNotEmpty) ...<Widget>[
              const SizedBox(height: 16),
              ...panel.facts.map(
                (fact) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: AppTheme.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          fact,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: AppTheme.textPrimary.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (panel.body.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.subtleFill,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  panel.body,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
