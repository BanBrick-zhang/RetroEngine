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
/// 信息只保留四项：封面右上角的累计游玩时长，以及底部居中的游戏名、
/// 开发商与发售日期。其余角标不再显示，卡片保持干净。
class GameGridCard extends StatelessWidget {
  const GameGridCard({
    super.key,
    required this.platform,
    required this.game,
    required this.coverPath,
    required this.playSeconds,
    required this.onTap,
    required this.onFocusChange,
  });

  /// 所属平台（网格卡片当前不展示，保留给卡片上的平台相关交互）。
  final PlatformLibrary platform;
  final GameEntry game;

  /// 已校验存在的封面绝对路径；为空时显示占位图。
  final String? coverPath;
  final int playSeconds;
  final VoidCallback onTap;
  final ValueChanged<bool> onFocusChange;

  @override
  Widget build(BuildContext context) {
    final name = game.name.isEmpty ? game.file : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    final meta = [
      if (developer != null && developer.isNotEmpty) developer,
      if (releaseDate != null && releaseDate.isNotEmpty) releaseDate,
    ].join(' · ');
    return GlassCard(
      onTap: onTap,
      onFocusChange: onFocusChange,
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            // 用实际约束计算解码尺寸：网格封面只按卡片大小解码，
            // 不再把高分辨率盒图整张读入内存。
            child: LayoutBuilder(
              builder: (context, constraints) => ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: double.infinity,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (coverPath != null)
                        // 各平台封面比例差异很大（GBA 接近方形、PSP 偏竖长），
                        // 统一用 cover 裁切填满封面区：卡片尺寸一致，且封面
                        // 四周不会出现上下或左右的黑边留白。
                        ColoredBox(
                          color: AppTheme.surface,
                          child: DecodedFileImage(
                            coverPath!,
                            displayWidth: constraints.maxWidth,
                            displayHeight: constraints.maxHeight,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) =>
                                const _CoverPlaceholder(),
                          ),
                        )
                      else
                        const _CoverPlaceholder(),
                      // 游玩时长固定在封面右上角。
                      if (playSeconds > 0)
                        Positioned(
                          right: 6,
                          top: 6,
                          child: PlaytimePill(seconds: playSeconds),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          // 没有开发商 / 发售日期时留一行空白占位：这一行的高度必须与
          // 有信息的卡片一致，否则封面区会被撑高、游戏名上下跳动，
          // 同一行网格里卡片内部排版参差不齐。
          Text(
            meta.isEmpty ? ' ' : meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
          ),
        ],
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
