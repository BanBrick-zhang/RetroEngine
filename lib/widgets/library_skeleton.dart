import 'package:flutter/material.dart';

import '../theme.dart';

/// 首次扫描游戏库时的骨架屏。
///
/// 用与真实网格一致的卡片轮廓占位：用户一眼能看出「内容正在加载、布局已就绪」，
/// 比整屏灰底 + 单个转圈更接近最终界面，也让首次扫描的等待时间显得更短。
class LibrarySkeleton extends StatefulWidget {
  const LibrarySkeleton({super.key});

  @override
  State<LibrarySkeleton> createState() => _LibrarySkeletonState();
}

class _LibrarySkeletonState extends State<LibrarySkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1050),
  );

  @override
  void initState() {
    super.initState();
    // 用户在系统里关闭动画时保持静态占位，避免不必要的闪烁。
    if (!AppTheme.reduceMotion.value) _pulse.repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  /// 与库页网格相同的断点，保证骨架卡片尺寸与真实卡片一致。
  int _columnsFor(double width) {
    if (width >= 1400) return 7;
    if (width >= 1100) return 6;
    if (width >= 860) return 5;
    if (width >= 640) return 4;
    if (width >= 420) return 3;
    return 2;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(constraints.maxWidth);
        final rows = constraints.maxHeight.isFinite
            ? ((constraints.maxHeight - 96) / 190).ceil().clamp(2, 6)
            : 3;
        return AnimatedBuilder(
          animation: _pulse,
          builder: (context, _) {
            final t = Curves.easeInOut.transform(_pulse.value);
            final fill = Color.lerp(
              AppTheme.subtleFill,
              AppTheme.border,
              0.25 + 0.35 * t,
            )!;
            final line = Color.lerp(
              AppTheme.subtleFill.withValues(alpha: 0.9),
              AppTheme.border,
              0.2 + 0.3 * t,
            )!;
            return ListView(
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                12,
                6,
                12,
                AppTheme.bottomNavClearance + 12,
              ),
              children: [
                _header(fill),
                const SizedBox(height: 16),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.78,
                  ),
                  itemCount: columns * rows,
                  itemBuilder: (context, index) =>
                      _card(fill: fill, line: line, index: index),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _header(Color fill) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.hourglass_top_rounded, size: 16, color: AppTheme.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '正在扫描游戏库…',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '首次扫描会读取封面与 retroengine.toml，之后会走缓存',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _card({
    required Color fill,
    required Color line,
    required int index,
  }) {
    // 每行稍微错开，避免整屏像一块静止的色板。
    final offset = (index % 4) * 0.04;
    final cardFill = Color.lerp(fill, AppTheme.border, offset)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: cardFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.border.withValues(alpha: 0.5)),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          height: 10,
          width: double.infinity,
          decoration: BoxDecoration(
            color: line,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(height: 6),
        FractionallySizedBox(
          widthFactor: 0.55,
          child: Container(
            height: 8,
            decoration: BoxDecoration(
              color: line.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ],
    );
  }
}