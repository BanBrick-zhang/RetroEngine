import 'package:flutter/material.dart';

import '../theme.dart';
import 'gamepad_dialog.dart';

/// 打开「自定义主题色」色盘，返回用户确认的颜色；取消时返回 null。
Future<Color?> showAccentColorPicker(
  BuildContext context, {
  required Color initial,
}) {
  return showGamepadDialog<Color>(
    context: context,
    builder: (_) => _AccentColorPickerDialog(initial: initial),
  );
}

/// 色盘：上方饱和度 / 明度方块 + 下方色相条。
///
/// 不依赖任何第三方取色库：两层线性渐变叠出 HSV 平面，手势位置直接换
/// 算成饱和度与明度，拖动即时预览。
class _AccentColorPickerDialog extends StatefulWidget {
  const _AccentColorPickerDialog({required this.initial});

  final Color initial;

  @override
  State<_AccentColorPickerDialog> createState() =>
      _AccentColorPickerDialogState();
}

class _AccentColorPickerDialogState extends State<_AccentColorPickerDialog> {
  late HSVColor _hsv;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.initial);
  }

  Color get _color => _hsv.toColor();

  String get _hex {
    final argb = _color.toARGB32();
    return '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  void _setSaturationValue(Offset position, Size size) {
    final w = size.width <= 0 ? 1.0 : size.width;
    final h = size.height <= 0 ? 1.0 : size.height;
    setState(() {
      _hsv = _hsv
          .withSaturation((position.dx / w).clamp(0.0, 1.0))
          .withValue((1 - position.dy / h).clamp(0.0, 1.0));
    });
  }

  void _setHue(double dx, double width) {
    final w = width <= 0 ? 1.0 : width;
    setState(() {
      _hsv = _hsv.withHue((dx / w).clamp(0.0, 1.0) * 359.0);
    });
  }

  @override
  Widget build(BuildContext context) {
    // 色盘尽量占满对话框宽度：手机上宽度基本等于屏宽 - 左右留白，
    // 平板上限 560，避免色块被拉得过大反而不好点。矮屏（横屏、分屏）
    // 通过滚动兜底，色相条不会被挤出可点区域。
    final screen = MediaQuery.sizeOf(context);
    final contentWidth = (screen.width - 88).clamp(240.0, 560.0);
    final svHeight = ((screen.height - 260) * 0.6).clamp(140.0, 360.0);
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      // 取消 / 确定收到右下角，尽量少占纵向空间，把高度留给色盘。
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 12, 6),
      title: Text(
        '自定义主题色',
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: contentWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _previewDot(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _hex,
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                          ),
                        ),
                        Text(
                          '在色盘上拖动选择颜色',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _saturationValueBox(svHeight),
              const SizedBox(height: 12),
              _hueBar(),
              // 底部不再放常用色：空间全部让给色盘与色相条。
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
      actions: [
        _compactButton(
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              foregroundColor: AppTheme.textSecondary,
            ),
            child: const Text('取消', style: TextStyle(fontSize: 13)),
          ),
        ),
        _compactButton(
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_color),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 16),
            ),
            child: const Text('确定', style: TextStyle(fontSize: 13)),
          ),
        ),
      ],
    );
  }

  /// 按钮本身已经收紧，外面再包一层小内边距，避免两个按钮贴在一起。
  Widget _compactButton(Widget child) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: child,
  );

  Widget _previewDot() {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: _color,
        shape: BoxShape.circle,
        border: Border.all(color: AppTheme.border),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: _color.withValues(alpha: 0.35),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
    );
  }

  Widget _saturationValueBox(double height) {
    return SizedBox(
      key: const ValueKey('accent-sv-box'),
      height: height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          // 用 Listener 直接跟踪指针：不参与手势竞技场，
          // 即使外层是可滚动对话框，按下 / 拖动也不会被滚动手势抢走。
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) =>
                _setSaturationValue(event.localPosition, size),
            onPointerMove: (event) =>
                _setSaturationValue(event.localPosition, size),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                children: [
                  // 当前色相为底，再叠白（左→右）与黑（上→下）。
                  Positioned.fill(
                    child: ColoredBox(
                      color: HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor(),
                    ),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          colors: <Color>[Colors.white, Colors.transparent],
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[Colors.transparent, Colors.black],
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppTheme.border),
                      ),
                    ),
                  ),
                  Positioned(
                    left: (_hsv.saturation * size.width - 9).clamp(
                      0.0,
                      (size.width - 18).clamp(0.0, double.infinity),
                    ),
                    top: ((1 - _hsv.value) * size.height - 9).clamp(
                      0.0,
                      (size.height - 18).clamp(0.0, double.infinity),
                    ),
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: _color,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const <BoxShadow>[
                          BoxShadow(color: Colors.black38, blurRadius: 4),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _hueBar() {
    // 触摸区比色条本身高一点（46 vs 38），上下各有余量：
    // 一来手指更容易按中，二来滑块不会被 Stack 裁掉。
    return SizedBox(
      key: const ValueKey('accent-hue-bar'),
      height: 46,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          // 同色盘：用 Listener 跟踪指针，滚动容器里也能正常拖动。
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) => _setHue(event.localPosition.dx, width),
            onPointerMove: (event) => _setHue(event.localPosition.dx, width),
            child: Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: [
                Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(19),
                    child: Container(
                      height: 38,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          colors: <Color>[
                            Color(0xFFFF3B30),
                            Color(0xFFFFCC00),
                            Color(0xFF34C759),
                            Color(0xFF32ADE6),
                            Color(0xFF5856D6),
                            Color(0xFFAF52DE),
                            Color(0xFFFF3B30),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: ((_hsv.hue / 359.0) * width - 9).clamp(
                    0.0,
                    (width - 18).clamp(0.0, double.infinity),
                  ),
                  child: Container(
                    width: 18,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.black26),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(color: Colors.black26, blurRadius: 4),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  }
