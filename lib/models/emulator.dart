/// 模拟器启动配置与相关模型。
library;

/// 模拟器的启动方式。
enum LaunchMode {
  /// RetroArch：通过 RetroActivityFuture 组件 + ROM/LIBRETRO 额外参数启动。
  retroArch,

  /// AetherSX2 系（含 PCSX2 Android）：EmulationActivity + bootPath 文档 URI。
  aetherSx2,

  /// Citra / Azahar / Lime3DS 系：EmulationActivity + content:// + `SelectedGame`。
  ///
  /// 这类模拟器的主 Activity 只负责游戏列表，收到 content:// 的 ACTION_VIEW
  /// 会直接忽略并停在主界面；真正能直载游戏的是 `EmulationActivity`。
  /// 它读取的是 Intent 的 data（content:// 文档 URI），并通过
  /// `contentResolver.openFileDescriptor` 打开文件；`SelectedGame` /
  /// `SelectedTitle` 两个 extra 用于回显游戏名。只传 `GamePath` 绝对路径
  /// 不会被识别，表现就是停在模拟器主界面。
  citra,

  /// DraStic：DraSticActivity + ACTION_VIEW + `file://` 本地路径 data。
  ///
  /// DraStic 会把 data 里的字符串当路径解析，拿到我们 FileProvider 的
  /// content://（`content://com.retroengine.app.fileprovider/...`）时解析不出
  /// 真实路径，直接弹「unable to open game」；换成 file:// 绝对路径才行。
  fileUri,

  /// 通用 ACTION_VIEW：把 ROM 以 content:// 形式交给目标应用。
  view,

  /// 仅拉起目标应用主界面。
  app,
}

/// 传给原生层的启动方式标识。
///
/// 原生侧按小写字符串分支（`retroarch` / `aethersx2` / `citra` / `view` / `app`），
/// 这里统一转换，避免枚举名大小写与原生判断不一致导致启动方式被忽略。
extension LaunchModeWire on LaunchMode {
  String get wireName {
    switch (this) {
      case LaunchMode.retroArch:
        return 'retroarch';
      case LaunchMode.aetherSx2:
        return 'aethersx2';
      case LaunchMode.citra:
        return 'citra';
      case LaunchMode.fileUri:
        return 'fileuri';
      case LaunchMode.view:
        return 'view';
      case LaunchMode.app:
        return 'app';
    }
  }

  /// 展示用名称。
  String get label {
    switch (this) {
      case LaunchMode.retroArch:
        return 'RetroArch 组件';
      case LaunchMode.aetherSx2:
        return 'AetherSX2 组件';
      case LaunchMode.citra:
        return '直接加载（Citra/Azahar 组件）';
      case LaunchMode.fileUri:
        return '直接加载（文件路径）';
      case LaunchMode.view:
        return '直接加载 ROM';
      case LaunchMode.app:
        return '仅打开应用';
    }
  }
}

LaunchMode launchModeFromName(String? value) {
  switch ((value ?? '').trim().toLowerCase()) {
    case 'retroarch':
      return LaunchMode.retroArch;
    case 'aethersx2':
      return LaunchMode.aetherSx2;
    case 'citra':
      return LaunchMode.citra;
    // 旧版本把 Citra 系写成 gamepath（误以为它们读 GamePath），
    // 这里保留别名，保证历史配置能正常升级到新启动方式。
    case 'gamepath':
      return LaunchMode.citra;
    case 'fileuri':
      return LaunchMode.fileUri;
    case 'view':
      return LaunchMode.view;
    default:
      return LaunchMode.app;
  }
}

/// 把「key=value」形式的启动参数解析为 Intent extras。
///
/// 支持换行、分号或逗号分隔；没有 `=` 的片段被忽略，避免把随手输入的
/// 文本当成参数传给模拟器导致启动异常。
Map<String, String> parseLaunchArgs(String? raw) {
  final result = <String, String>{};
  if (raw == null) return result;
  for (final line in raw.split(RegExp(r'[\n;,]'))) {
    final text = line.trim();
    if (text.isEmpty || text.startsWith('#')) continue;
    final index = text.indexOf('=');
    if (index <= 0) continue;
    final key = text.substring(0, index).trim();
    final value = text.substring(index + 1).trim();
    if (key.isEmpty) continue;
    result[key] = value;
  }
  return result;
}

/// 某个平台的默认模拟器配置（持久化到 SharedPreferences）。
class EmulatorConfig {
  /// 展示名称，例如「RetroArch (mgba)」「PPSSPP」。
  final String label;

  /// 目标应用包名。
  final String packageName;

  /// 指定 Activity 类名（不带包名的相对或全限定名，可空）。
  final String? activity;

  final LaunchMode mode;

  /// RetroArch 核心文件（形如 `mgba_libretro_android.so`，也允许绝对路径）。
  final String? core;

  /// 额外启动参数：每行一个 `key=value`，作为 Intent 附加参数传给模拟器。
  ///
  /// 例如 RetroArch 的 `CONFIGFILE=/sdcard/retroarch.cfg`；
  /// 不填表示使用原生层默认值。
  final String? args;

  const EmulatorConfig({
    required this.label,
    required this.packageName,
    this.activity,
    this.mode = LaunchMode.app,
    this.core,
    this.args,
  });

  EmulatorConfig copyWith({
    String? label,
    String? packageName,
    String? activity,
    LaunchMode? mode,
    String? core,
    String? args,
    bool clearActivity = false,
    bool clearCore = false,
    bool clearArgs = false,
  }) {
    return EmulatorConfig(
      label: label ?? this.label,
      packageName: packageName ?? this.packageName,
      activity: clearActivity ? null : (activity ?? this.activity),
      mode: mode ?? this.mode,
      core: clearCore ? null : (core ?? this.core),
      args: clearArgs ? null : (args ?? this.args),
    );
  }

  /// 解析后的启动参数（空字符串视为未设置）。
  Map<String, String> get launchArgs => parseLaunchArgs(args);

  /// 是否是「只打开主界面」的配置。
  bool get opensAppOnly => mode == LaunchMode.app;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'label': label,
    'package': packageName,
    'activity': activity,
    'mode': mode.name,
    'core': core,
    'args': args,
  };

  factory EmulatorConfig.fromJson(Map<String, dynamic> json) {
    String? optional(String key) {
      final value = json[key]?.toString();
      if (value == null || value.trim().isEmpty || value == 'null') return null;
      return value;
    }

    return EmulatorConfig(
      label: (json['label'] ?? '').toString(),
      packageName: (json['package'] ?? '').toString(),
      activity: optional('activity'),
      mode: launchModeFromName(json['mode']?.toString()),
      core: optional('core'),
      args: optional('args'),
    );
  }

  /// 配置摘要，用于列表与诊断信息。
  String get summary {
    final parts = <String>[label];
    final c = (core ?? '').trim();
    if (c.isNotEmpty) parts.add(c);
    return parts.join(' · ');
  }
}

/// 按游戏覆盖的启动配置。
///
/// 平台级配置只解决「这个平台用哪个模拟器」，同一平台里不同游戏可能需要
/// 不同核心或额外参数（例如某个 PSX 游戏必须用 swanstation）。这里保存
/// 差异部分，未设置的字段继续沿用平台配置。
class GameEmulatorOverride {
  /// 覆盖的模拟器；为 null 时沿用平台默认。
  final EmulatorConfig? emulator;

  /// 覆盖的核心；为 null 时沿用模拟器自带/平台推荐核心。
  final String? core;

  /// 覆盖的额外启动参数；为 null 时沿用模拟器配置里的参数。
  final String? args;

  const GameEmulatorOverride({this.emulator, this.core, this.args});

  bool get isEmpty =>
      emulator == null &&
      (core == null || core!.trim().isEmpty) &&
      (args == null || args!.trim().isEmpty);

  /// 应用到平台配置后的最终配置；两端都没有可用配置时返回 null。
  EmulatorConfig? resolve(EmulatorConfig? platformConfig) {
    final base = emulator ?? platformConfig;
    if (base == null) return null;
    final coreText = (core ?? '').trim();
    final argsText = (args ?? '').trim();
    return base.copyWith(
      core: coreText.isEmpty ? base.core : coreText,
      args: argsText.isEmpty ? base.args : argsText,
    );
  }

  GameEmulatorOverride copyWith({
    EmulatorConfig? emulator,
    String? core,
    String? args,
    bool clearEmulator = false,
    bool clearCore = false,
    bool clearArgs = false,
  }) {
    return GameEmulatorOverride(
      emulator: clearEmulator ? null : (emulator ?? this.emulator),
      core: clearCore ? null : (core ?? this.core),
      args: clearArgs ? null : (args ?? this.args),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'emulator': emulator?.toJson(),
    'core': core,
    'args': args,
  };

  factory GameEmulatorOverride.fromJson(Map<String, dynamic> json) {
    final raw = json['emulator'];
    String? optional(String key) {
      final value = json[key]?.toString();
      if (value == null || value.trim().isEmpty || value == 'null') return null;
      return value;
    }

    return GameEmulatorOverride(
      emulator: raw is Map
          ? EmulatorConfig.fromJson(Map<String, dynamic>.from(raw))
          : null,
      core: optional('core'),
      args: optional('args'),
    );
  }
}

/// 手机上已安装的可启动应用。
class InstalledApp {
  final String packageName;
  final String label;

  /// 版本名（如 1.19.0）；原生层读取失败时为空串。
  final String versionName;

  /// 应用图标（PNG 的 Base64），未请求或读取失败时为 null。
  final String? iconBase64;

  const InstalledApp({
    required this.packageName,
    required this.label,
    this.versionName = '',
    this.iconBase64,
  });

  static InstalledApp fromMap(Map<dynamic, dynamic> map) => InstalledApp(
    packageName: (map['package'] ?? '').toString(),
    label: (map['label'] ?? '').toString(),
    versionName: (map['version'] ?? '').toString(),
    iconBase64: (map['icon']?.toString().isNotEmpty ?? false)
        ? map['icon'].toString()
        : null,
  );
}

/// 模拟器的大类，用于选择界面分组与徽标展示。
enum EmulatorKind {
  /// RetroArch 发行版，通过 libretro 核心运行游戏。
  retroArch,

  /// 独立模拟器应用（PPSSPP、DuckStation 等），自带内核。
  standalone,
}

/// 目录里预置的模拟器候选（用于过滤「已安装」与生成默认配置）。
class EmulatorCandidate {
  final String label;
  final String packageName;
  final String? activity;
  final LaunchMode mode;
  final String? core;

  /// 模拟器大类（RetroArch / 独立模拟器）。
  final EmulatorKind kind;

  /// 是否为该平台的首推项（界面上展示「推荐」徽标并排在最前）。
  final bool recommended;

  const EmulatorCandidate({
    required this.label,
    required this.packageName,
    this.activity,
    this.mode = LaunchMode.app,
    this.core,
    this.kind = EmulatorKind.standalone,
    this.recommended = false,
  });

  /// 是否为 RetroArch 变体（共享同一启动 Activity，仅包名不同）。
  bool get isRetroArch => kind == EmulatorKind.retroArch;

  EmulatorConfig toConfig() => EmulatorConfig(
    label: label,
    packageName: packageName,
    activity: activity,
    mode: mode,
    core: core,
  );
}

/// 模拟器在当前设备上的可用状态。
enum EmulatorAvailability {
  /// 已安装且可启动。
  installed,

  /// 包名不存在于设备上。
  notInstalled,

  /// 已安装但当前平台无法用预置方式启动（没有可用核心 / 启动方式不匹配）。
  unavailable,
}

/// 模拟器管理页里的一行：候选 + 安装信息 + 当前配置状态。
class EmulatorEntry {
  final EmulatorCandidate candidate;

  /// 设备上对应的已安装应用；未安装时为 null。
  final InstalledApp? app;

  /// 是否为该平台当前保存的默认模拟器。
  final bool configured;

  /// 该平台正在生效的核心（已应用游戏级覆盖）。
  final String? effectiveCore;

  const EmulatorEntry({
    required this.candidate,
    required this.app,
    required this.configured,
    this.effectiveCore,
  });

  EmulatorAvailability get availability {
    if (app == null) return EmulatorAvailability.notInstalled;
    if (candidate.mode == LaunchMode.retroArch &&
        (candidate.core ?? '').trim().isEmpty) {
      return EmulatorAvailability.unavailable;
    }
    return EmulatorAvailability.installed;
  }

  bool get usable => availability == EmulatorAvailability.installed;

  String get versionLabel {
    final version = app?.versionName ?? '';
    return version.isEmpty ? '' : 'v$version';
  }
}
