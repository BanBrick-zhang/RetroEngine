import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/audio_preferences.dart';
import '../services/preferences_service.dart';
import '../theme.dart';

/// 内嵌视频小窗：自动播本地视频，无视频时显示占位。
class VideoPreview extends StatefulWidget {
  final String? path;

  /// 占位提示高度，详情页列表视图与轮播视图使用不同尺寸。
  final double placeholderHeight;

  const VideoPreview({
    super.key,
    required this.path,
    this.placeholderHeight = 120,
  });

  @override
  State<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<VideoPreview>
    with WidgetsBindingObserver {
  VideoPlayerController? _controller;
  Timer? _autoPlayTimer;
  bool _failed = false;

  /// 本引擎是否处于前台（主屏就是 App 是否可见，副屏就是这个副屏 Activity
  /// 是否可见）。与 [AudioPreferences.hostForeground] 任一为 false 都要暂停。
  bool _lifecycleActive = true;

  /// 是否是「因为后台而没在播」（切后台暂停 / 自动播放到点时人在后台）。
  /// 回到前台时只补播这种暂停，用户自己按暂停的不动。
  bool _pausedByBackground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AudioPreferences.instance.mediaSound.addListener(_applyVolume);
    AudioPreferences.instance.hostForeground.addListener(_applyPlayback);
    _initialize();
  }

  @override
  void didUpdateWidget(covariant VideoPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
      _controller?.dispose();
      _controller = null;
      _failed = false;
      // 换片源：上一个视频的暂停状态不能带到新视频上。
      _pausedByBackground = false;
      _initialize();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleActive = state == AppLifecycleState.resumed;
    _applyPlayback();
  }

  /// 媒体声音开关变化：视频继续播放，只调整音量。
  void _applyVolume() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    controller.setVolume(AudioPreferences.instance.mediaSound.value ? 1 : 0);
  }

  /// 前台状态变化：离开前台就暂停，回来后恢复「因后台暂停」的播放。
  ///
  /// 这是「进模拟器后媒体视频还在后台出声」的修复点：主屏拉起模拟器后
  /// 会进入 paused，副屏引擎则由主屏通过原生通道通知，两边都会停。
  void _applyPlayback() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final shouldPause =
        !_lifecycleActive || !AudioPreferences.instance.hostForeground.value;
    if (shouldPause) {
      if (controller.value.isPlaying) {
        _pausedByBackground = true;
        controller.pause();
      }
    } else if (_pausedByBackground) {
      _pausedByBackground = false;
      controller.play();
    }
  }

  Future<void> _initialize() async {
    final path = widget.path;
    if (path == null || path.isEmpty) return;
    final file = File(path);
    if (!file.existsSync()) return;
    final controller = VideoPlayerController.file(file);
    _controller = controller;
    try {
      await controller.initialize();
    } catch (_) {
      controller.dispose();
      if (!mounted) return;
      setState(() {
        _failed = true;
        _controller = null;
      });
      return;
    }
    if (!mounted) {
      controller.dispose();
      return;
    }
    // 初始化完成后立即对齐声音开关，避免开关关闭时视频先出声再静音。
    await controller.setVolume(
      AudioPreferences.instance.mediaSound.value ? 1 : 0,
    );
    setState(() {});

    final delay = await PreferencesService.videoAutoPlayDelay;
    // 负数表示「不自动播放」；0 表示初始化完成后立即播放。
    if (delay < 0 || !mounted) return;
    _autoPlayTimer = Timer(Duration(seconds: delay), () {
      if (!mounted || !controller.value.isInitialized) return;
      if (controller.value.isPlaying) return;
      // 到点时人在后台：先记下「本该自动播放」，回到前台再补播，
      // 而不是让自动播放被后台吞掉后再也不播。
      if (!_lifecycleActive ||
          !AudioPreferences.instance.hostForeground.value) {
        _pausedByBackground = true;
        return;
      }
      controller.play();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AudioPreferences.instance.mediaSound.removeListener(_applyVolume);
    AudioPreferences.instance.hostForeground.removeListener(_applyPlayback);
    _autoPlayTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  Widget _placeholder(String text) => Container(
    width: double.infinity,
    height: widget.placeholderHeight,
    decoration: BoxDecoration(
      color: AppTheme.subtleFill,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Icon(Icons.movie_outlined, size: 26, color: AppTheme.textSecondary),
        const SizedBox(height: 6),
        Text(
          text,
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return _placeholder(_failed ? '视频无法播放' : '暂无视频（搜刮后自动显示）');
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        if (!value.isInitialized) return _placeholder('视频加载中…');
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              AspectRatio(
                aspectRatio: value.aspectRatio == 0
                    ? 16 / 9
                    : value.aspectRatio,
                child: VideoPlayer(controller),
              ),
              Positioned(
                left: 8,
                bottom: 12,
                child: GestureDetector(
                  onTap: () {
                    if (value.isPlaying) {
                      controller.pause();
                    } else {
                      controller.play();
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      value.isPlaying ? Icons.pause : Icons.play_arrow,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: VideoProgressIndicator(
                  controller,
                  allowScrubbing: true,
                  colors: VideoProgressColors(
                    playedColor: AppTheme.accent,
                    bufferedColor: AppTheme.border,
                    backgroundColor: Color(0x33FFFFFF),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
