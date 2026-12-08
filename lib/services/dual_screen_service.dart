import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'preferences_service.dart';

/// 副屏需要渲染的内容类型。
enum SecondaryPanelKind {
  /// 没有需要展示的内容时的待机界面。
  idle,

  /// 主界面：没有锁定任何游戏卡片时，居中显示 logo 与应用名。
  brand,

  /// 主界面：焦点所在游戏卡片的简介与视频。
  gameBrief,

  /// 游戏详情界面：右侧媒体资源轮播图。
  gameMedia,

  /// 设置界面：当前选定设置项的展开内容。
  settingsDetail,
}

/// 副屏媒体轮播图中的一个资源。
class SecondaryMediaItem {
  const SecondaryMediaItem({
    required this.label,
    required this.path,
    this.isVideo = false,
    this.caption = '',
  });

  final String label;
  final String path;
  final bool isVideo;
  final String caption;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'label': label,
    'path': path,
    'isVideo': isVideo,
    'caption': caption,
  };

  factory SecondaryMediaItem.fromJson(Map<String, dynamic> json) {
    return SecondaryMediaItem(
      label: (json['label'] as String?) ?? '',
      path: (json['path'] as String?) ?? '',
      isVideo: (json['isVideo'] as bool?) ?? false,
      caption: (json['caption'] as String?) ?? '',
    );
  }
}

/// 推送到副屏的一份内容描述。
///
/// 副屏运行在独立的 Flutter 引擎里，无法直接传递 Widget，
/// 因此这里只承载可序列化的结构化数据。
class SecondaryPanel {
  const SecondaryPanel({
    required this.kind,
    this.title = '',
    this.subtitle = '',
    this.body = '',
    this.coverPath,
    this.videoPath,
    this.facts = const <String>[],
    this.media = const <SecondaryMediaItem>[],
    this.initialIndex = 0,
    this.hint = '',
  });

  final SecondaryPanelKind kind;
  final String title;
  final String subtitle;
  final String body;
  final String? coverPath;
  final String? videoPath;
  final List<String> facts;
  final List<SecondaryMediaItem> media;
  final int initialIndex;
  final String hint;

  const SecondaryPanel.idle({this.hint = '副屏已连接，等待内容'})
    : kind = SecondaryPanelKind.idle,
      title = '',
      subtitle = '',
      body = '',
      coverPath = null,
      videoPath = null,
      facts = const <String>[],
      media = const <SecondaryMediaItem>[],
      initialIndex = 0;

  /// 主界面品牌页：没有任何游戏卡片被焦点锁定时使用。
  ///
  /// logo 与应用名由副屏自己渲染（与主界面共用同一份品牌资源），
  /// 结构体侧只留一句提示，避免每次投放都要搬运图片数据。
  const SecondaryPanel.brand({this.hint = '主界面 · 未选中游戏'})
    : kind = SecondaryPanelKind.brand,
      title = '',
      subtitle = '',
      body = '',
      coverPath = null,
      videoPath = null,
      facts = const <String>[],
      media = const <SecondaryMediaItem>[],
      initialIndex = 0;

  /// 主界面焦点卡片：游戏简介 + 游戏视频。
  const SecondaryPanel.gameBrief({
    required this.title,
    required this.subtitle,
    required this.body,
    this.coverPath,
    this.videoPath,
    this.facts = const <String>[],
    this.hint = '主界面 · 焦点游戏',
  }) : kind = SecondaryPanelKind.gameBrief,
       media = const <SecondaryMediaItem>[],
       initialIndex = 0;

  /// 详情界面：右侧媒体资源轮播图。
  const SecondaryPanel.gameMedia({
    required this.title,
    required this.media,
    this.subtitle = '',
    this.initialIndex = 0,
    this.hint = '游戏详情 · 媒体资源',
  }) : kind = SecondaryPanelKind.gameMedia,
       body = '',
       coverPath = null,
       videoPath = null,
       facts = const <String>[];

  /// 设置界面：选定设置项的展开内容。
  const SecondaryPanel.settingsDetail({
    required this.title,
    this.subtitle = '',
    this.body = '',
    this.facts = const <String>[],
    this.hint = '设置 · 当前选中项',
  }) : kind = SecondaryPanelKind.settingsDetail,
       coverPath = null,
       videoPath = null,
       media = const <SecondaryMediaItem>[],
       initialIndex = 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind.name,
    'title': title,
    'subtitle': subtitle,
    'body': body,
    'coverPath': coverPath,
    'videoPath': videoPath,
    'facts': facts,
    'media': media.map((item) => item.toJson()).toList(growable: false),
    'initialIndex': initialIndex,
    'hint': hint,
  };

  factory SecondaryPanel.fromJson(Map<String, dynamic> json) {
    final kindName = (json['kind'] as String?) ?? SecondaryPanelKind.idle.name;
    final kind = SecondaryPanelKind.values.firstWhere(
      (value) => value.name == kindName,
      orElse: () => SecondaryPanelKind.idle,
    );
    final rawMedia = json['media'];
    return SecondaryPanel(
      kind: kind,
      title: (json['title'] as String?) ?? '',
      subtitle: (json['subtitle'] as String?) ?? '',
      body: (json['body'] as String?) ?? '',
      coverPath: json['coverPath'] as String?,
      videoPath: json['videoPath'] as String?,
      facts: (json['facts'] as List<dynamic>? ?? const <dynamic>[])
          .map((value) => '$value')
          .toList(growable: false),
      media: rawMedia is List
          ? rawMedia
                .whereType<Map<dynamic, dynamic>>()
                .map(
                  (item) => SecondaryMediaItem.fromJson(
                    item.map((key, value) => MapEntry('$key', value)),
                  ),
                )
                .toList(growable: false)
          : const <SecondaryMediaItem>[],
      initialIndex: (json['initialIndex'] as int?) ?? 0,
      hint: (json['hint'] as String?) ?? '',
    );
  }

  String encode() => jsonEncode(toJson());

  static SecondaryPanel? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return SecondaryPanel.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  /// 从同一条推送里取出主屏外观快照（没有则返回 null）。
  static Map<String, dynamic>? decodeTheme(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final theme = decoded['theme'];
      if (theme is! Map) return null;
      return theme.map((key, value) => MapEntry('$key', value));
    } catch (_) {
      return null;
    }
  }
}

/// 安卓双屏设备“副屏异显”的桥接服务。
///
/// 原生侧在第二块屏幕上启动独立 Activity 承载第二个 Flutter 引擎，
/// 本服务负责：检测屏幕数量、开关副屏、以及把主屏当前内容同步过去。
class DualScreenService {
  DualScreenService._();

  static final DualScreenService instance = DualScreenService._();

  static const MethodChannel _channel = MethodChannel(
    'com.retroengine.app/dual_screen',
  );

  /// 用户是否在「外观与动效」里开启了双屏异显。
  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);

  /// 系统检测到的屏幕数量（含主屏）。
  final ValueNotifier<int> displayCount = ValueNotifier<int>(0);

  /// 副屏当前是否真的在显示内容（已开启 + 有副屏 + 原生已展示）。
  final ValueNotifier<bool> active = ValueNotifier<bool>(false);

  /// 最近一次推送到副屏的内容，便于副屏引擎重连后回填。
  final ValueNotifier<SecondaryPanel?> panel = ValueNotifier<SecondaryPanel?>(
    null,
  );

  /// 最近一次副屏展示失败的原因；成功或关闭时为 null。
  final ValueNotifier<String?> error = ValueNotifier<String?>(null);

  /// 最近一次失败对应的诊断错误码（E01…E11）。
  ///
  /// 文案只描述现象，错误码才是定位依据：
  /// E01 无副屏 · E02 系统拒绝启动 · E03 启动抛异常 · E04 启动超时 ·
  /// E05 引擎创建失败 · E06 Dart 入口未执行 · E07 通道未就绪 ·
  /// E08 未渲染首帧 · E09 屏幕不符 · E10 连续失败停止重试 · E11 引擎已回收。
  final ValueNotifier<String?> errorCode = ValueNotifier<String?>(null);

  /// 原生侧上报的显示器清单（id / 名称 / 分辨率 / 是否支持独立画面）。
  ///
  /// 双屏掌机（RP Duo、AYN Thor 等）的系统「镜像 / 扩展」模式差异很大，
  /// 把真实探测结果摊在设置页里，用户一眼就能看出系统到底给了几块屏。
  final ValueNotifier<List<Map<String, Object?>>> displays =
      ValueNotifier<List<Map<String, Object?>>>(const <Map<String, Object?>>[]);

  bool _loaded = false;
  bool _presenting = false;
  String? _lastSent;

  /// 已为「拉起模拟器」收起副屏、还没回到前台。
  ///
  /// 游戏期间显示器事件（副屏休眠等）会触发 [onDisplaysChanged] → [_present]，
  /// 若不挡住就会把副屏重新拉到前台，等于本次收起白做。原生在回到前台时会
  /// 自动恢复；副屏重新报到（ready / 首帧）时这里同步复位。
  bool _suspendedForGame = false;

  /// 是否检测到可用的副屏。
  bool get hasSecondaryDisplay => displayCount.value > 1;

  Future<void> load() async {
    await _start(defer: false);
  }

  /// 冷启动专用：先让主界面出帧、恢复输入通路，再按需拉起副屏。
  ///
  /// 原生拉起副屏时会创建第二个 Flutter 引擎，这是主线程上的同步重活。
  /// 如果放在 `runApp` 之前（以前就是 `await load()` 挡在首帧前面），窗口
  /// 迟迟画不出来，此时按手柄，系统会判定「没有窗口响应输入」→ 等待超时
  /// → 弹出「RetroEngine 没有反应」。把手柄按键全卡住，用户只能强杀应用。
  Future<void> loadAfterFirstFrame() async {
    await _start(defer: true);
  }

  Future<void> _start({required bool defer}) async {
    if (_loaded) return;
    _loaded = true;
    enabled.value = await PreferencesService.dualScreenEnabled;
    _channel.setMethodCallHandler(_handleNativeCall);
    await refreshDisplays();
    if (!enabled.value) return;
    if (defer) {
      await _waitForInteractive();
      if (!enabled.value) return;
    }
    // 即使只探测到一块屏也走一遍，把「系统处于镜像模式」这类原因写进
    // error，设置页才能给出可操作的提示。
    await _present();
  }

  /// 等首帧画完，再给输入通路留一点余量。
  ///
  /// [SchedulerBinding.endOfFrame] 在帧结束后完成，没有排帧时会主动排一帧。
  Future<void> _waitForInteractive() async {
    try {
      await SchedulerBinding.instance.endOfFrame;
    } catch (_) {
      // 退到固定延时，启动流程不能因为调度异常直接断掉。
    }
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }

  /// 退出整个应用（主界面「连按两次 B」）。
  ///
  /// 副屏是独立任务里的另一个 Activity，`SystemNavigator.pop()` 只结束主屏，
  /// 下屏会继续留在屏幕上，看起来像「退不出去」。真正的收尾交给原生：
  /// 关副屏 → 结束主界面任务栈。
  Future<void> quitApp() async {
    if (!Platform.isAndroid) {
      await SystemNavigator.pop();
      return;
    }
    try {
      await _channel.invokeMethod<void>('quit');
      return;
    } on MissingPluginException {
      // 没有原生实现，走下面的兜底。
    } on PlatformException {
      // 原生侧失败也走兜底，至少把主界面关掉。
    }
    await SystemNavigator.pop();
  }

  /// 备份导入 / 恢复默认设置后，按当前偏好重新应用副屏状态。
  Future<void> reload() async {
    final target = await PreferencesService.dualScreenEnabled;
    if (target == enabled.value) {
      await refreshDisplays();
      return;
    }
    await setEnabled(target);
  }

  /// 重新向原生查询屏幕数量，返回副屏数量。
  Future<int> refreshDisplays() async {
    int count = displayCount.value;
    try {
      final result = await _channel.invokeMethod<int>('displayCount');
      if (result != null) count = result;
    } on MissingPluginException {
      count = 1;
    } on PlatformException {
      count = 1;
    }
    displayCount.value = count;
    await refreshDiagnostics();
    _syncActive();
    return count;
  }

  /// 拉取显示器清单（设置页用来展示真实探测结果）。
  Future<void> refreshDiagnostics() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('diagnose');
      final result = raw is Map
          ? raw.map((key, value) => MapEntry('$key', value))
          : const <String, dynamic>{};
      _applyDisplays(result['displays']);
      final count = result['count'];
      if (count is int) displayCount.value = count;
    } on MissingPluginException {
      displays.value = const <Map<String, Object?>>[];
    } on PlatformException {
      // 保留上一次的探测结果。
    }
  }

  /// 拉取完整诊断快照：错误码、各阶段时间戳、引擎状态、时间线。
  ///
  /// 副屏黑屏时，靠它把「卡在引擎 / 卡在 Dart / 卡在渲染」区分开。
  Future<Map<String, Object?>> fetchDiagnostics() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('diagnostics');
      final data = _normalizeMap(raw);
      final code = data['errorCode'];
      if (code is String && code.isNotEmpty) errorCode.value = code;
      return data;
    } on MissingPluginException {
      return const <String, Object?>{};
    } on PlatformException {
      return const <String, Object?>{};
    }
  }

  Map<String, Object?> _normalizeMap(Object? raw) {
    if (raw is! Map) return <String, Object?>{};
    return <String, Object?>{
      for (final entry in raw.entries)
        '${entry.key}': _normalizeValue(entry.value),
    };
  }

  Object? _normalizeValue(Object? value) {
    if (value == null || value is num || value is String || value is bool) {
      return value;
    }
    if (value is Map) return _normalizeMap(value);
    if (value is List) {
      return <Object?>[for (final item in value) _normalizeValue(item)];
    }
    return '$value';
  }

  /// 把诊断快照拼成可直接粘贴的纯文本。
  String buildDiagnosticsReport(Map<String, Object?> data) {
    final buffer = StringBuffer('=== RetroEngine 双屏诊断 ===\n');
    buffer.writeln('生成时间：${DateTime.now()}');
    void dump(String prefix, Map<String, Object?> map) {
      map.forEach((key, value) {
        if (value is Map<String, Object?>) {
          buffer.writeln('$prefix$key:');
          dump('$prefix  ', value);
        } else if (value is List) {
          buffer.writeln('$prefix$key: (${value.length} 条)');
          for (final item in value) {
            buffer.writeln('$prefix  - $item');
          }
        } else {
          buffer.writeln('$prefix$key: ${value ?? '—'}');
        }
      });
    }

    dump('', data);
    return buffer.toString();
  }

  /// 把原生回传的显示器列表转成不可变结构，避免界面拿到可变引用。
  void _applyDisplays(Object? raw) {
    if (raw is! List) return;
    final parsed = <Map<String, Object?>>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = <String, Object?>{};
      item.forEach((key, value) {
        map['$key'] = value is num || value is String || value is bool
            ? value
            : '$value';
      });
      parsed.add(Map<String, Object?>.unmodifiable(map));
    }
    displays.value = List<Map<String, Object?>>.unmodifiable(parsed);
  }

  /// 一行式显示器摘要，例如「2 块屏：主屏 960×544 · 副屏 1240×1080」。
  String? get displaySummary {
    final list = displays.value;
    if (list.isEmpty) return null;
    final parts = <String>[];
    for (final display in list) {
      final id = display['id'];
      final width = display['width'];
      final height = display['height'];
      final kind = id == 0 ? '主屏' : '副屏';
      final size = (width is num && height is num) ? '$width×$height' : '—';
      parts.add('$kind$size');
    }
    return '${list.length} 块屏：${parts.join(' · ')}';
  }

  /// 从原生诊断结果里挑出要展示的副屏 id（null 表示交给原生自动挑选）。
  ///
  /// 候选口径必须和原生一致：`candidate`（所有非主屏，含 private 屏）。
  /// 双屏掌机的副屏常由厂商双屏服务持有，flags 带 private 但就是物理下屏，
  /// 用 `usable` 去卡会把这块屏筛掉，于是「有副屏但不展示」→ 下屏黑屏。
  ///
  /// 只有**唯一**一块候选时才显式指定；多块时返回 null，让原生按自己的
  /// 「可信度排序」挨个尝试（哪块才是真副屏由展示结果裁决），免得两边
  /// 对「第几块才是副屏」判断不一致。
  int? _pickDisplayId() {
    final candidates = <int>[];
    for (final display in displays.value) {
      final id = display['id'];
      if (id is! int || id == 0) continue;
      // candidate 缺省（旧原生实现）时退回 usable 判断。
      final candidate = display['candidate'] ?? display['usable'];
      if (candidate != true) continue;
      candidates.add(id);
    }
    // 只有一块候选时才显式指定；多块时交给原生排序（rank），
    // 免得两边对「第几块才是副屏」判断不一致。
    if (candidates.length == 1) return candidates.first;
    return null;
  }

  Future<void> setEnabled(bool value) async {
    if (enabled.value == value) return;
    // 用户手动开关代表明确意图：清掉「游戏期间临时收起」的标记。
    _suspendedForGame = false;
    enabled.value = value;
    await PreferencesService.setDualScreenEnabled(value);
    if (value) {
      await refreshDisplays();
      await _present();
    } else {
      await _dismiss();
    }
  }

  /// 当前拥有副屏内容权的界面（用 `this` 作为令牌）。
  ///
  /// 多个页面都会往副屏推内容，而路由切换时「新页面接管」与「旧页面销毁」
  /// 的先后顺序并不确定；用内容权判断可以避免被覆盖的旧页面把新内容清掉。
  Object? _owner;

  /// 主屏内容变化时调用；副屏会按结构重建界面。
  void publish(SecondaryPanel? next) {
    panel.value = next;
    _flush();
  }

  /// 页面进入前台时夺取内容权，并立即推送自己的内容。
  void claim(Object owner, SecondaryPanel? next) {
    _owner = owner;
    publish(next);
  }

  /// 内容权持有者更新内容；非持有者的调用会被忽略。
  void update(Object owner, SecondaryPanel? next) {
    if (!identical(_owner, owner)) return;
    publish(next);
  }

  /// 页面退出时释放内容权（已被其它页面接管时什么也不做）。
  void release(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    publish(null);
  }

  void clear() => publish(null);

  /// 把「媒体资源声音」开关同步给副屏引擎。
  ///
  /// 两个引擎是独立 isolate，`ValueNotifier` 不共享；不显式转发的话，主屏
  /// 关掉声音后副屏正在播放的视频还会继续出声。
  Future<void> syncMediaSound(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('mediaSound', enabled);
    } on MissingPluginException {
      // 非安卓 / 无原生实现。
    } on PlatformException {
      // 副屏未启动时原生侧可能还没挂通道，下次开关或就绪时会再同步。
    }
  }

  /// 通知副屏「主屏是否在前台」。
  ///
  /// 副屏 Activity 在另一块屏上，主屏进后台时它不会收到 pause；拉起模拟器
  /// 后如果不同步这一步，副屏视频的音频会在后台一直响。
  Future<void> setHostForeground(bool foreground) async {
    try {
      await _channel.invokeMethod<void>('hostForeground', foreground);
    } on MissingPluginException {
      // 非安卓 / 无原生实现。
    } on PlatformException {
      // 忽略：不影响主流程。
    }
  }

  /// 拉起模拟器前临时收起副屏：把副屏窗口还给系统桌面。
  ///
  /// 和 [setEnabled] 不同，这里不改用户偏好（[enabled] 保持 true），只是让
  /// 副屏在游戏期间显示安卓桌面，避免一直停留在 App 的固定画面上；主屏回到
  /// 前台时原生会自动恢复副屏。
  Future<void> suspendForGame() => _suspendSecondary();

  /// 主屏退到后台时收起副屏：让副屏也回到系统桌面 / 其它应用。
  ///
  /// 副屏 Activity 在另一块屏上，主屏退后台时它不会自动 pause，会一直停在
  /// 最后一帧的静止画面。这里复用 [_suspendSecondary]，主屏回到前台后由原生
  /// `onHostResume` 自动恢复。
  Future<void> suspendForBackground() => _suspendSecondary();

  /// 收起副屏的公共实现（游戏挂起 / 后台挂起共用）。
  ///
  /// 幂等：已经处于挂起态时直接返回，避免「模拟器先挂起、随后主屏又进后台」
  /// 时重复 finish 副屏 Activity。
  Future<void> _suspendSecondary() async {
    if (!enabled.value) return;
    if (_suspendedForGame) return;
    _suspendedForGame = true;
    _presenting = false;
    // 副屏已经不在展示，恢复时要整份重推。
    _lastSent = null;
    error.value = null;
    errorCode.value = null;
    _syncActive();
    try {
      await _channel.invokeMethod<void>('suspend');
    } on MissingPluginException {
      // 非安卓 / 无原生实现。
    } on PlatformException {
      // 忽略：不影响启动游戏。
    }
  }

  /// 模拟器没能起来时立刻恢复副屏（正常情况由原生在回到前台时自动恢复）。
  Future<void> restoreAfterGame() async {
    _suspendedForGame = false;
    if (!enabled.value) return;
    await _present();
  }

  Future<void> _present() async {
    if (!enabled.value) return;
    // 游戏期间不主动拉起副屏：恢复交给原生在回到前台时做。
    if (_suspendedForGame) return;
    if (!hasSecondaryDisplay) {
      _presenting = false;
      // 只探测到一块屏时不再静默失败：双屏掌机常见的原因是系统把副屏设成
      // 「镜像」而不是「扩展」，那样系统根本不会向应用暴露第二块屏。
      error.value = '未检测到第二块屏幕。若掌机有副屏，请把系统双屏模式从「镜像」切换为「扩展」后重试。';
      errorCode.value = 'E01';
      _syncActive();
      return;
    }
    try {
      // 原生返回 {ok, reason, message, displayId, count}：窗口建不起来时
      // （例如副屏处于镜像模式）把原因留给设置页展示，而不是静默失败。
      // 显式带上挑好的显示器 id：系统同时暴露多块候选屏时，原生据此排序，
      // 避免两边对「用第几块屏」的理解不一致。
      final displayId = _pickDisplayId();
      final raw = await _channel.invokeMethod<dynamic>(
        'show',
        displayId == null ? null : <String, dynamic>{'displayId': displayId},
      );
      final result = raw is Map
          ? raw.map((key, value) => MapEntry('$key', value))
          : const <String, dynamic>{};
      final count = result['count'];
      if (count is int) displayCount.value = count;
      _applyDisplays(result['displays']);
      _presenting = result['ok'] == true || raw == true;
      error.value = _presenting
          ? null
          : (result['message'] as String?) ?? '副屏窗口创建失败';
      if (_presenting) errorCode.value = null;
      // show 被原生直接拒绝时（例如 no_display），原生会带回 errorCode。
      if (!_presenting) {
        final code = result['errorCode'];
        if (code is String && code.isNotEmpty) errorCode.value = code;
      }
    } on MissingPluginException {
      _presenting = false;
      error.value = null;
      errorCode.value = null;
    } on PlatformException catch (exception) {
      _presenting = false;
      error.value = exception.message ?? '副屏窗口创建失败';
    }
    _lastSent = null;
    _syncActive();
    _flush();
  }

  Future<void> _dismiss() async {
    _presenting = false;
    error.value = null;
    errorCode.value = null;
    _syncActive();
    try {
      await _channel.invokeMethod<void>('hide');
    } on MissingPluginException {
      // 非安卓平台/无原生实现时忽略。
    } on PlatformException {
      // 忽略。
    }
  }

  void _syncActive() {
    active.value = enabled.value && hasSecondaryDisplay && _presenting;
  }

  /// 主屏当前外观快照（明暗 / 主题色 / 字号 / 动效）。
  ///
  /// 副屏跑在独立引擎里，`AppTheme` 这类静态状态、`ValueNotifier` 都不共享，
  /// 只推内容不推外观的话，副屏会一直停在启动时的配色上。
  Map<String, Object?> _theme = const <String, Object?>{};

  /// 主屏外观变化后调用：把快照带上并强制重推一次。
  void syncTheme(Map<String, Object?> theme) {
    _theme = theme;
    _lastSent = null;
    _flush();
  }

  void _flush() {
    if (!active.value) return;
    final json = (panel.value ?? const SecondaryPanel.idle()).toJson();
    if (_theme.isNotEmpty) json['theme'] = _theme;
    final payload = jsonEncode(json);
    if (payload == _lastSent) return;
    _lastSent = payload;
    try {
      _channel.invokeMethod<void>('update', <String, dynamic>{
        'payload': payload,
      });
    } on MissingPluginException {
      // 忽略。
    } on PlatformException {
      // 忽略。
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onDisplaysChanged':
        final count = call.arguments as int?;
        if (count != null) displayCount.value = count;
        // 插拔副屏后诊断清单会变，重新拉一次，_present 才能挑对显示器。
        await refreshDiagnostics();
        if (enabled.value && hasSecondaryDisplay) {
          await _present();
        } else {
          _presenting = false;
          error.value = null;
          errorCode.value = null;
          _syncActive();
        }
        return null;
      case 'onSecondaryReady':
        // 副屏重新报到：说明已经回到前台并恢复展示。
        _suspendedForGame = false;
        _presenting = true;
        _syncActive();
        _lastSent = null;
        _flush();
        return null;
      // 副屏真的画出第一帧了：确认「不是黑屏」，并清掉之前的告警。
      case 'onSecondaryFrame':
        _presenting = true;
        error.value = null;
        errorCode.value = null;
        _syncActive();
        _lastSent = null;
        _flush();
        return null;
      // 窗口挂上了但迟迟没有画面：原生会自己重建引擎重试，这里先把
      // 「黑屏」如实告诉用户，而不是继续显示「已开启」。
      case 'onSecondaryFrameMissing':
        // 原生会同时给出错误码与文案：{code: E0x, message: ...}。
        // 旧版本只回字符串，这里兼容两种形态。
        String? code;
        String? message;
        final args = call.arguments;
        if (args is Map) {
          final rawCode = args['code'];
          if (rawCode is String) code = rawCode;
          final rawMessage = args['message'];
          if (rawMessage is String) message = rawMessage;
        } else if (args is String) {
          message = args;
        }
        errorCode.value = code;
        _presenting = false;
        error.value = message ?? '副屏窗口已显示但没有画面，请重试。';
        _syncActive();
        return null;
      case 'onSecondaryHidden':
        // 系统关闭了副屏窗口（休眠 / 拔线），退出分屏布局；
        // 下次展示时 _lastSent 已清空，会重新推送内容。
        _presenting = false;
        _lastSent = null;
        error.value = null;
        errorCode.value = null;
        _syncActive();
        return null;
    }
    return null;
  }
}
