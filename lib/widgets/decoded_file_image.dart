import 'dart:io';

import 'package:flutter/material.dart';

/// 按实际显示尺寸解码的本地图片。
///
/// 直接 `Image.file` 会按原始分辨率解码：库里高分辨率封面 / 3D 盒图在网格中
/// 往往只显示一百多逻辑像素，却按 4K 解码，既拖慢首帧也容易 OOM。
///
/// 这里把显示尺寸（逻辑像素）乘以设备像素比后作为解码上限传给
/// [ResizeImage]，并用 [ResizeImagePolicy.fit] 保持原始宽高比，再交给
/// [BoxFit] 处理裁切 / 留白，视觉结果与不压缩时基本一致。
class DecodedFileImage extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final image = providerFor(
      path,
      displayWidth: displayWidth,
      displayHeight: displayHeight,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      fit: fit,
    );
    return Image(
      image: image,
      fit: fit,
      filterQuality: filterQuality,
      gaplessPlayback: gaplessPlayback,
      errorBuilder: errorBuilder,
    );
  }
}
