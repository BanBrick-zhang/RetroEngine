import 'package:flutter/material.dart';

import '../../models/library.dart';
import '../../models/play_stats.dart';
import '../../services/favorites_service.dart';
import '../../theme.dart';
import '../decoded_file_image.dart';

/// 游戏网格卡片。
///
/// 从库页面抽出：只接收「已解析好的封面路径、游玩时长」等展示数据，
/// 自身不读磁盘、不查服务，避免每张卡片各自发起 IO。
class GameGridCard extends StatelessWidget {
  const GameGridCard({
    super.key,
    required this.platform,
    required this.game,
    required this.coverPath,
    required this.playSeconds,
    required this.onTap,
    required this.onFocusChange,
    this.coverFit = BoxFit.contain,
  });

  final PlatformLibrary platform;
  final GameEntry game;

  /// 已校验存在的封面绝对路径；为空时显示占位图与「待搜刮」角标。
  final String? coverPath;
  final int playSeconds;
  final VoidCallback onTap;
  final ValueChanged<bool> onFocusChange;

  /// 封面填充方式。
  ///
  /// 单平台列表里卡片尺寸已按该平台封面的常见比例算好，用 `contain`
  /// 既贴合又不会裁掉个别异常比例的封面；跨平台分类（最近游玩 / 收藏）
  /// 混排多种比例，改用 `cover` 统一裁切，保证每张卡的封面大小一致。
  final BoxFit coverFit;

  @override
  Widget build(BuildContext context) {
    final name = game.name.isEmpty ? game.file : game.name;
    final developer = game.developer;
    final releaseDate = game.releaseDate;
    return GlassCard(
      onTap: onTap,
      onFocusChange: onFocusChange,
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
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
                        // 单平台列表用 contain 兜住个别异常比例的封面；
                        // 跨平台分类改用 cover，把不同比例裁成同一尺寸。
                        ColoredBox(
                          color: AppTheme.surface,
                          child: DecodedFileImage(
                            coverPath!,
                            displayWidth: constraints.maxWidth,
                            displayHeight: constraints.maxHeight,
                            fit: coverFit,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) =>
                                const _CoverPlaceholder(),
                          ),
                        )
                      else
                        const _CoverPlaceholder(),
                      if (coverPath == null)
                        const Positioned(
                          left: 8,
                          top: 8,
                          child: GameBadge(text: '待搜刮'),
                        ),
                      Positioned(
                        left: 6,
                        bottom: 6,
                        child: FavoriteBadge(platform: platform, game: game),
                      ),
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
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            [
              if (developer != null && developer.isNotEmpty) developer,
              if (releaseDate != null && releaseDate.isNotEmpty) releaseDate,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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

/// 封面左上角的角标。
class GameBadge extends StatelessWidget {
  const GameBadge({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.accent,
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(
          text,
          style: TextStyle(color: AppTheme.onAccent, fontSize: 11),
        ),
      ),
    );
  }
}

/// 封面上的收藏爱心按钮，点击切换收藏并即时刷新。
class FavoriteBadge extends StatelessWidget {
  const FavoriteBadge({super.key, required this.platform, required this.game});

  final PlatformLibrary platform;
  final GameEntry game;

  @override
  Widget build(BuildContext context) {
    final service = FavoritesService.instance;
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final key = FavoritesService.gameKeyOf(platform, game);
        final favorite = service.isFavorite(key);
        return Material(
          color: Colors.black.withValues(alpha: 0.36),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => service.toggle(key),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Icon(
                favorite ? Icons.favorite : Icons.favorite_border,
                size: 15,
                color: favorite ? const Color(0xFFE06A6A) : Colors.white,
              ),
            ),
          ),
        );
      },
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
