import 'dart:io';
import 'dart:typed_data';

/// 封面图片比例探测。
///
/// 网格视图需要按封面本身的比例决定卡片高度：GB/GBA 的方图、PSP 的竖图、
/// 街机的横图比例差别很大，统一按 1:1.35 留白就会在方图下露出上下白边。
/// 这里只读文件头（几十字节）拿到宽高，无需解码整张图片，也不占内存。
class CoverAspect {
  CoverAspect._();

  /// 文件路径 → 宽高比（宽 / 高），读不到时为 null。
  static final Map<String, (int length, int modified, double? aspect)> _cache =
      <String, (int, int, double?)>{};

  /// 常见竖版盒图的宽高比，作为无法探测时的兜底。
  static const double fallback = 0.72;

  /// 返回单张封面的宽高比；文件缺失或格式不支持时返回 null。
  static double? of(String? path) {
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    if (!file.existsSync()) return null;
    final stat = file.statSync();
    final cached = _cache[path];
    if (cached != null &&
        cached.$1 == stat.size &&
        cached.$2 == stat.modified.millisecondsSinceEpoch) {
      return cached.$3;
    }
    double? aspect;
    try {
      aspect = _probe(file);
    } catch (_) {
      aspect = null;
    }
    if (aspect != null && (!aspect.isFinite || aspect <= 0)) aspect = null;
    _cache[path] = (stat.size, stat.modified.millisecondsSinceEpoch, aspect);
    return aspect;
  }

  /// 一组封面里最常见（众数）的宽高比。
  ///
  /// 同一平台的封面比例基本一致，取众数可以让整屏卡片贴合实际封面，
  /// 少量比例异常的封面再回退到 `contain` 显示。
  static double dominant(Iterable<String?> paths, {double? fallbackAspect}) {
    final counts = <double, int>{};
    for (final path in paths) {
      final aspect = of(path);
      if (aspect == null) continue;
      // 按 0.05 分桶，避免浮点误差把同一比例拆成两桶。
      final bucket = (aspect * 20).round() / 20;
      counts[bucket] = (counts[bucket] ?? 0) + 1;
    }
    final base = fallbackAspect ?? fallback;
    if (counts.isEmpty) return base;
    var best = base;
    var bestCount = 0;
    counts.forEach((aspect, count) {
      if (count > bestCount) {
        best = aspect;
        bestCount = count;
      }
    });
    return best.clamp(0.5, 1.8);
  }

  /// 清空缓存（媒体目录被重写后调用）。
  static void clear() => _cache.clear();

  static double? _probe(File file) {
    final raf = file.openSync();
    try {
      final head = raf.readSync(32);
      if (head.length < 24) return null;

      // PNG：签名 + IHDR 中的宽高。
      if (_startsWith(head, <int>[0x89, 0x50, 0x4E, 0x47])) {
        return _ratio(_be32(head, 16), _be32(head, 20));
      }

      // GIF：逻辑屏幕宽高（小端）。
      if (_startsWith(head, <int>[0x47, 0x49, 0x46])) {
        return _ratio(_le16(head, 6), _le16(head, 8));
      }

      // BMP：信息头里的宽高（小端，高度可能为负）。
      if (head[0] == 0x42 && head[1] == 0x4D) {
        return _ratio(_le32(head, 18).abs(), _le32(head, 22).abs());
      }

      // WebP：三种子格式的宽高位置各不相同。
      if (_startsWith(head, <int>[0x52, 0x49, 0x46, 0x46]) &&
          head.length >= 30 &&
          head[12] == 0x56 &&
          head[13] == 0x50 &&
          head[14] == 0x38) {
        final kind = String.fromCharCodes(head.sublist(12, 16));
        if (kind == 'VP8 ') {
          return _ratio(_le16(head, 26) & 0x3FFF, _le16(head, 28) & 0x3FFF);
        }
        if (kind == 'VP8L') {
          final bits =
              head[21] | (head[22] << 8) | (head[23] << 16) | (head[24] << 24);
          return _ratio((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
        }
        if (kind == 'VP8X') {
          final w = (head[24] | (head[25] << 8) | (head[26] << 16)) + 1;
          final h = (head[27] | (head[28] << 8) | (head[29] << 16)) + 1;
          return _ratio(w, h);
        }
      }

      // JPEG：扫描 SOF 段落读取宽高。
      if (head[0] == 0xFF && head[1] == 0xD8) {
        return _probeJpeg(raf);
      }
    } finally {
      raf.closeSync();
    }
    return null;
  }

  static double? _probeJpeg(RandomAccessFile raf) {
    raf.setPositionSync(2);
    // 头部段一般不会超过 64KB，限制读取量避免读到大图数据。
    final data = raf.readSync(64 * 1024);
    var index = 0;
    while (index + 9 < data.length) {
      if (data[index] != 0xFF) {
        index++;
        continue;
      }
      final marker = data[index + 1];
      if (marker == 0xD8 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        index += 2;
        continue;
      }
      final length = _be16(data, index + 2);
      if (length < 2) return null;
      // SOF0 ~ SOF15（排除 DHT/JPG/DAC）里带有宽高。
      final isSof =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isSof) {
        return _ratio(_be16(data, index + 7), _be16(data, index + 5));
      }
      index += 2 + length;
    }
    return null;
  }

  static double? _ratio(int width, int height) {
    if (width <= 0 || height <= 0) return null;
    return width / height;
  }

  static bool _startsWith(Uint8List data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  static int _be32(Uint8List data, int offset) =>
      (data[offset] << 24) |
      (data[offset + 1] << 16) |
      (data[offset + 2] << 8) |
      data[offset + 3];

  static int _be16(Uint8List data, int offset) =>
      (data[offset] << 8) | data[offset + 1];

  static int _le16(Uint8List data, int offset) =>
      data[offset] | (data[offset + 1] << 8);

  static int _le32(Uint8List data, int offset) =>
      data[offset] |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24);
}
