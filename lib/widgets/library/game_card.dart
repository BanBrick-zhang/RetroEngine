import 'package:flutter/material.dart';

import '../../models/library.dart';
import '../../models/play_stats.dart';
import '../../theme.dart';
import '../decoded_file_image.dart';

/// 游戏网格卡片。
///
/// 从库页面抽出：只接收「已解析好的封面路径、游玩时长」等展示数据，
/// 自身不读磁盘、不查服务，避免每张卡片各自发起 IO。
///
/// 卡片整体是一个正方形封面：游戏名、开发商与发售日期叠在封面内侧底部
/// （加一层自下而上的渐变遮罩保证可读），不再额外占用封面下方的文字区。
/// 这样同一行卡片更矮，一屏能放下两行以上；信息仍然只保留这四项。
class GameGridCard extends StatefulWidget {
  const GameGridCard({
    super.key,
    required this.platform,
    required this.game,
    required this.coverPath,
    required this.playSeconds,
    required this.onTap,
    required this.onFocusChange,
    this.index = 0,
    this.total = 0,
  });

  /// 所属平台（网格卡片当前不展示，保留给卡片上的平台相关交互）。
  final PlatformLibrary platform;
  final GameEntry game;

  /// 已校验存在的封面绝对路径；为空时显示占位图。
  final String? coverPath;
  final int playSeconds;
  final VoidCallback onTap;
  final ValueChanged<bool> onFocusChange;

  /// 在所属平台游戏列表中的位置（0 起）与列表总数。
  ///
  /// [total] 为 0 时不显示序号角标（例如列表类组件复用卡片时）。
  final int index;
  final int total;

  @override
  State<GameGridCard> createState() => _GameGridCardState();
}

class _GameGridCardState extends State<GameGridCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final game = widget.game;
    final name = game.name.isEmpty ? game.file : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    final meta = [
      if (developer != null && developer.isNotEmpty) developer,
      if (releaseDate != null && releaseDate.isNotEmpty) releaseDate,
    ].join(' · ');
    return GlassCard(
      onTap: widget.onTap,
      onFocusChange: (focused) {
        // 本组件要记住焦点状态来显示序号角标，同时继续向上汇报。
        if (_focused != focused) setState(() => _focused = focused);
        widget.onFocusChange(focused);
      },
      // 封面铺满整张卡片，内边距为 0 才是正方形；毛玻璃底在整张封面下
      // 看不出效果却要额外做一次背景模糊，这里直接关掉。
      padding: EdgeInsets.zero,
      radius: 14,
      blur: 0,
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          fit: StackFit.expand,
          children: [
            if (widget.coverPath != null)
              // 各平台封面比例差异很大（GBA 接近方形、PSP 偏竖长），
              // 统一用 cover 裁切填满正方形：卡片尺寸一致，且封面四周
              // 不会出现上下或左右的黑边留白。解码尺寸按实际约束计算，
              // 不再把高分辨率盒图整张读入内存。
              ColoredBox(
                color: AppTheme.surface,
                child: DecodedFileImage(
                  widget.coverPath!,
                  displayWidth: constraints.maxWidth,
                  displayHeight: constraints.maxHeight,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => const _CoverPlaceholder(),
                ),
              )
            else
              const _CoverPlaceholder(),
            // 底部渐变遮罩：封面可能是任意亮度，没有它白色文字会糊在图上。
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.center,
                      colors: [
                        Colors.black.withValues(alpha: 0.80),
                        Colors.black.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 游戏名 / 开发商 / 发售日期叠在封面内侧底部。
            Positioned(
              left: 9,
              right: 9,
              bottom: 8,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 封面上的文字统一用数值 height，避免不同字号下基线抖动。
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  // 没有开发商 / 发售日期时留一行空白占位：这一行的高度
                  // 必须与有信息的卡片一致，否则同一行卡片里的游戏名
                  // 会上下错位。
                  Text(
                    meta.isEmpty ? ' ' : meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.82),
                      fontSize: 10.5,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            // 手柄选中时在封面左上角标出「第几款 / 共几款」：网格视图里
            // 卡片铺满整屏，只有序号能告诉用户当前选中的是平台下第几个。
            if (_focused && widget.total > 0)
              Positioned(
                left: 6,
                top: 6,
                child: _IndexPill(
                  position: widget.index + 1,
                  total: widget.total,
                ),
              ),
            // 游玩时长固定在封面右上角。
            if (widget.playSeconds > 0)
              Positioned(
                right: 6,
                top: 6,
                child: PlaytimePill(seconds: widget.playSeconds),
              ),
          ],
        ),
      ),
    );
  }
}

/// 游戏列表行（列表布局）。
class GameListRow extends StatelessWidget {
  const GameListRow({
    super.key,
    required this.platform,
    required this.game,
    required this.coverPath,
    required this.playSeconds,
    required this.onTap,
    required this.onFocusChange,
  });

  /// 所属平台（列表行当前不展示，保留给卡片上的平台相关交互）。
  final PlatformLibrary platform;
  final GameEntry game;
  final String? coverPath;
  final int playSeconds;
  final VoidCallback onTap;
  final ValueChanged<bool> onFocusChange;

  @override
  Widget build(BuildContext context) {
    final name = game.name.isEmpty ? game.file : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    return GlassCard(
      onTap: onTap,
      onFocusChange: onFocusChange,
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 46,
              height: 60,
              child: coverPath != null
                  ? DecodedFileImage(
                      coverPath!,
                      displayWidth: 46,
                      displayHeight: 60,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => const _CoverPlaceholder(),
                    )
                  : const _CoverPlaceholder(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (developer != null && developer.isNotEmpty) developer,
                    if (releaseDate != null && releaseDate.isNotEmpty)
                      releaseDate,
                    if (game.sizeBytes != null) game.sizeLabel,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
                const SizedBox(height: 6),
                Text(
                  game.file,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
                if (playSeconds > 0) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 13,
                        color: AppTheme.accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '累计 ${PlayTimeFormat.compact(playSeconds)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Icon(Icons.chevron_right, size: 18, color: AppTheme.textSecondary),
        ],
      ),
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder();

  @override
  Widget build(BuildContext context) => Container(
    color: AppTheme.subtleFill,
    child: Center(
      child: Icon(
        Icons.gamepad_outlined,
        size: 32,
        color: AppTheme.textSecondary,
      ),
    ),
  );
}

/// 封面上的「第几款 / 共几款」角标（仅手柄选中时显示）。
class _IndexPill extends StatelessWidget {
  const _IndexPill({required this.position, required this.total});

  final int position;
  final int total;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.75)),
      ),
      child: Text(
        '$position / $total',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 封面上的累计游玩时长角标。
class PlaytimePill extends StatelessWidget {
  const PlaytimePill({super.key, required this.seconds});

  final int seconds;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.schedule_rounded, size: 11, color: Colors.white),
          const SizedBox(width: 3),
          Text(
            PlayTimeFormat.compact(seconds),
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
