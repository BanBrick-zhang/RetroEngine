import 'dart:io';

import 'package:flutter/material.dart';

import '../services/thumbnail_cache.dart';

/// 按实际显示尺寸解码的本地图片，并优先使用磁盘缩略图缓存。
///
/// 直接 `Image.file` 会按原始分辨率解码：库里高分辨率封面 / 3D 盒图在网格中
/// 往往只显示一百多逻辑像素，却按 4K 解码，既拖慢首帧也容易 OOM。
///
/// 这里做两层优化：
/// 1. 首次显示：把显示尺寸（逻辑像素）乘以设备像素比后作为解码上限传给
///    [ResizeImage]，并用 [ResizeImagePolicy.fit] 保持原始宽高比。
/// 2. 之后显示：命中 [ThumbnailCache] 落在应用私有目录里的缩略图，只读几十 KB
///    的小图即可，冷启动不必再解码整张大图。
class DecodedFileImage extends StatefulWidget {
  /// 本地图片绝对路径。
  final String path;

  /// 图片在屏幕上的逻辑宽 / 高；为空表示该方向不限制。
  ///
  /// 已知显示尺寸时务必传入（网格可用 `LayoutBuilder` 取约束），
  /// 才能真正避免按原图分辨率解码。
  final double? displayWidth;
  final double? displayHeight;

  final BoxFit fit;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final ImageErrorWidgetBuilder? errorBuilder;

  const DecodedFileImage(
    this.path, {
    super.key,
    this.displayWidth,
    this.displayHeight,
    this.fit = BoxFit.cover,
    this.filterQuality = FilterQuality.medium,
    this.gaplessPlayback = true,
    this.errorBuilder,
  });

  /// 单边解码像素上限，避免异常尺寸一次占满内存。
  static const int _maxDecodeEdge = 4096;

  /// `cover` 的溢采样系数。
  ///
  /// cover 会裁切后填满显示框，非正方形图片在被裁切的方向上可能还要
  /// 放大 1.2~1.5 倍；解码框略放大可保住锐度，面积代价仍远小于原图。
  static const double _coverOverscan = 1.4;

  /// 解码尺寸按该步进取整：相近的显示尺寸落到同一档，可提高
  /// `precacheImage` 与正式构建之间的缓存命中率，多出的几十像素可忽略。
  static const int _decodeStep = 32;

  static int? _pixels(double? logical, double devicePixelRatio) {
    if (logical == null || !logical.isFinite || logical <= 0) return null;
    final raw = (logical * devicePixelRatio).round();
    if (raw <= _decodeStep) return _decodeStep;
    final stepped = (raw / _decodeStep).ceil() * _decodeStep;
    return stepped > _maxDecodeEdge ? _maxDecodeEdge : stepped;
  }

  /// 构造与 [build] 完全相同的图片提供者。
  ///
  /// 供 `precacheImage` 预热使用：只有尺寸计算一致才能命中同一解码缓存。
  static ImageProvider providerFor(
    String path, {
    double? displayWidth,
    double? displayHeight,
    required double devicePixelRatio,
    BoxFit fit = BoxFit.cover,
  }) {
    final overscan = fit == BoxFit.cover ? _coverOverscan : 1.0;
    final width = _pixels(
      displayWidth == null ? null : displayWidth * overscan,
      devicePixelRatio,
    );
    final height = _pixels(
      displayHeight == null ? null : displayHeight * overscan,
      devicePixelRatio,
    );
    final file = File(path);
    if (width == null && height == null) return FileImage(file);
    return ResizeImage(
      FileImage(file),
      width: width,
      height: height,
      policy: ResizeImagePolicy.fit,
      allowUpscaling: false,
    );
  }

  @override
  State<DecodedFileImage> createState() => _DecodedFileImageState();
}

class _DecodedFileImageState extends State<DecodedFileImage> {
  /// 已命中的磁盘缩略图路径；为空时回退到原图 + 就地解码。
  String? _thumbPath;

  /// 上次解析时 [ThumbnailCache.revision]，用于感知源图被替换。
  int? _resolvedRevision;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveThumbnail();
  }

  @override
  void didUpdateWidget(covariant DecodedFileImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.displayWidth != widget.displayWidth ||
        oldWidget.displayHeight != widget.displayHeight ||
        _resolvedRevision != ThumbnailCache.instance.revision) {
      _thumbPath = null;
      _resolveThumbnail();
    }
  }

  /// 查询缩略图缓存：命中则直接用；未命中则在后台生成，完成后触发一次重建。
  void _resolveThumbnail() {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context);
    if (dpr == null) return;
    final overscan = widget.fit == BoxFit.cover
        ? DecodedFileImage._coverOverscan
        : 1.0;
    final width = DecodedFileImage._pixels(
      widget.displayWidth == null ? null : widget.displayWidth! * overscan,
      dpr,
    );
    final height = DecodedFileImage._pixels(
      widget.displayHeight == null ? null : widget.displayHeight! * overscan,
      dpr,
    );
    // 两个方向都未知时无法确定缩略图尺寸，直接用原图的按需解码。
    if (width == null || height == null) return;
    _resolvedRevision = ThumbnailCache.instance.revision;

    final cached = ThumbnailCache.instance.cachedPathFor(
      widget.path,
      width: width,
      height: height,
    );
    if (cached != null) {
      _thumbPath = cached;
      return;
    }

    final path = widget.path;
    ThumbnailCache.instance.ensure(path, width: width, height: height).then((
      thumb,
    ) {
      if (!mounted || thumb == null || widget.path != path) return;
      setState(() => _thumbPath = thumb);
    });
  }

  @override
  Widget build(BuildContext context) {
    final thumb = _thumbPath;
    final image = thumb != null
        ? FileImage(File(thumb))
        : DecodedFileImage.providerFor(
            widget.path,
            displayWidth: widget.displayWidth,
            displayHeight: widget.displayHeight,
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            fit: widget.fit,
          );
    return Image(
      image: image,
      fit: widget.fit,
      filterQuality: widget.filterQuality,
      gaplessPlayback: widget.gaplessPlayback,
      errorBuilder: widget.errorBuilder,
    );
  }
}
