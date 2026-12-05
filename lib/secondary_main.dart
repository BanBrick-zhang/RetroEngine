import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'services/audio_preferences.dart';
import 'services/dual_screen_service.dart';
import 'theme.dart';
import 'theme_controller.dart';
import 'widgets/secondary/secondary_display_view.dart';

/// 副屏引擎与主屏引擎之间的通道（原生侧负责互相转发）。
const MethodChannel _channel = MethodChannel(
  'com.retroengine.app/dual_screen_secondary',
);

/// 副屏 Flutter 引擎的启动体。
///
/// 注意：真正的入口函数 `secondaryMain()` 必须写在 **root library**
/// （`lib/main.dart`）里，由它调用本函数。原因在 Flutter 引擎侧：
///
/// ```cc
/// auto library_handle = library_name.empty() ? Dart_RootLibrary()
///                                             : Dart_LookupLibrary(...);
/// auto fn = Dart_GetField(library_handle, entrypoint);
/// if (!InvokeMainEntrypoint(fn, args)) return false;
/// ```
///
/// 原生用 `DartEntrypoint(bundlePath, "secondaryMain")` 启动时
/// `dartEntrypointLibrary` 为 null，引擎只会在 root library 里按名字取字段。
/// 入口定义在别的库里 → 取到的是 error 对象 → `InvokeMainEntrypoint` 失败 →
/// 引擎对象、Activity、FlutterView 全都正常，但一行 Dart 代码都没执行，
/// 表现就是「副屏界面已显示，但一直没画面」。所以这里只放实现，入口放 root library。
void runSecondaryApp() {
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      // 起来后的第一件事就报到。原生只要收到 `boot`，就能确定 isolate 真的
      // 跑起来了，从而把「没画面」定位到渲染阶段而不是引擎启动阶段。
      _notifyBoot();
      // 副屏引擎跑在独立 isolate 里：异常没人接住时 isolate 会静默退出，现象是
      // 「副屏窗口已显示但一帧画面都没有」，原生侧完全无从判断原因。这里把致命
      // 异常报给原生，会拼进「副屏未出首帧」的诊断里。
      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        _reportEngineError('渲染异常：${details.exceptionAsString()}');
      };
      runApp(const SecondaryDisplayApp());
    },
    (error, stack) => _reportEngineError('启动异常：$error'),
  );
}

/// 报到：证明 isolate 已被引擎成功拉起。
///
/// 通道还没挂好时静默失败即可，原生侧 `ready` 同样能证明启动成功。
Future<void> _notifyBoot() async {
  try {
    await _channel.invokeMethod<bool>('boot');
  } on MissingPluginException {
    // 独立预览时没有原生侧。
  } on PlatformException {
    // 忽略。
  }
}

/// 把副屏引擎的异常上报给原生（通道未就绪时静默失败，不影响启动）。
void _reportEngineError(Object error) {
  debugPrint('副屏引擎异常：$error');
  _channel.invokeMethod<void>('error', '$error').catchError((Object _) {});
}

class SecondaryDisplayApp extends StatefulWidget {
  const SecondaryDisplayApp({super.key});

  @override
  State<SecondaryDisplayApp> createState() => _SecondaryDisplayAppState();
}

class _SecondaryDisplayAppState extends State<SecondaryDisplayApp> {
  SecondaryPanel? _panel;

  /// 最近一次收到的主屏外观快照（偏好异步读完后再补一次，避免被旧值覆盖）。
  Map<String, dynamic>? _remoteTheme;

  void _applyTheme(String? raw) {
    final snapshot = SecondaryPanel.decodeTheme(raw);
    if (snapshot == null) return;
    _remoteTheme = snapshot;
    ThemeController.instance.applyRemote(snapshot);
  }

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_handleCall);
    // 副屏引擎的插件是单独注册的，读偏好仍有极小概率失败（首次冷启动时
    // shared_preferences 尚未就绪）。失败就退回默认外观，不能因此让副屏
    // 停在黑屏或主题与主屏不一致。
    ThemeController.instance
        .load(
          systemBrightness:
              WidgetsBinding.instance.platformDispatcher.platformBrightness,
        )
        .catchError((Object error) {
          debugPrint('副屏读取主题偏好失败，使用默认外观：$error');
        })
        .whenComplete(() {
          // 偏好是异步读的，可能晚于主屏推来的快照落地。此时以主屏为准，
          // 否则刚切好的主题会被旧的偏好值覆盖回去。
          final remote = _remoteTheme;
          if (remote != null) ThemeController.instance.applyRemote(remote);
          if (mounted) setState(() {});
        });
    // 副屏引擎有自己的 isolate，声音开关要从共享偏好里独立读一次；
    // 主屏之后改动会通过原生 `mediaSound` 消息实时同步过来。
    unawaited(
      AudioPreferences.instance.load(syncToSecondary: false).catchError((
        Object error,
      ) {
        debugPrint('副屏读取声音偏好失败，使用默认值：$error');
      }),
    );
    _requestCurrent();
    // 通道处理器已挂好，再向原生报到，避免首屏内容丢失。
    unawaited(_notifyReady());
  }

  Future<void> _requestCurrent() async {
    try {
      final raw = await _channel.invokeMethod<String>('requestUpdate');
      final panel = SecondaryPanel.decode(raw);
      _applyTheme(raw);
        if (panel != null && mounted) {
          setState(() => _panel = panel);
        }
    } on MissingPluginException {
      // 独立预览时没有原生侧，显示待机界面即可。
    } on PlatformException {
      // 忽略。
    }
  }

  /// 主动向原生报到。
  ///
  /// 主屏推送内容通常早于副屏引擎启动完成，那一次 `update` 会因为没有
  /// 处理器而静默丢失，副屏就停在「待机」画面（看起来像没内容/黑屏）。
  /// 报到后原生会把当前内容重放一遍，并记录「副屏已就绪」。
  Future<void> _notifyReady() async {
    try {
      await _channel.invokeMethod<bool>('ready');
    } on MissingPluginException {
      // 独立预览时没有原生侧。
    } on PlatformException {
      // 忽略。
    }
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'update':
        final raw = call.arguments;
        final text = raw is Map && raw['payload'] is String
            ? raw['payload'] as String
            : raw is String
            ? raw
            : null;
        final panel = SecondaryPanel.decode(text);
        _applyTheme(text);
        if (mounted) setState(() => _panel = panel);
        return null;
      case 'idle':
        if (mounted) setState(() => _panel = null);
        return null;
      // 主屏的声音开关 / 前台状态：副屏是独立引擎，必须显式接收。
      case 'mediaSound':
        final sound = call.arguments;
        if (sound is bool) AudioPreferences.instance.mediaSound.value = sound;
        return null;
      case 'hostForeground':
        final foreground = call.arguments;
        if (foreground is bool) {
          AudioPreferences.instance.hostForeground.value = foreground;
        }
        return null;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final controller = ThemeController.instance;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'RetroEngine 副屏',
      theme: AppTheme.theme,
      darkTheme: AppTheme.darkTheme,
      themeMode: controller.themeMode,
      // 字号 / 动效与主屏保持同一套规则，副屏文字才不会比主屏大一号或小一号。
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final appScale = controller.fontScale;
        final textScaler = appScale == 1.0
            ? media.textScaler
            : TextScaler.linear(
                (media.textScaler.scale(1) * appScale).clamp(0.85, 2.0),
              );
        return MediaQuery(
          data: media.copyWith(
            textScaler: textScaler,
            disableAnimations:
                media.disableAnimations || AppTheme.reduceMotion.value,
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: SecondaryDisplayView(panel: _panel),
    );
  }
}