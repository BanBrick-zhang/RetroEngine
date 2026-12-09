import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../data/emulator_catalog.dart';
import '../models/emulator.dart';
import '../models/library.dart';
import 'dual_screen_service.dart';
import 'preferences_service.dart';

/// 模拟器相关错误（未配置、未安装、启动失败等）。
class EmulatorException implements Exception {
  final String message;

  /// 机器可读的原因标识，便于界面区分「未安装 / 未配置 / 启动失败」。
  final String reason;

  const EmulatorException(this.message, {this.reason = 'error'});

  @override
  String toString() => message;
}

/// 尚未为平台指定默认模拟器，界面可据此直接弹出选择框。
class EmulatorNotConfiguredException extends EmulatorException {
  final String platformKey;

  const EmulatorNotConfiguredException(this.platformKey)
    : super('尚未为该平台设置默认模拟器', reason: 'not_configured');
}

/// 一次启动的结果。
///
/// [success] 为 false 表示**没有**把游戏交给模拟器（原生层回传了具体原因）；
/// [direct] 为 false 表示游戏未直接加载，只是打开了模拟器主界面。
class EmulatorLaunchOutcome {
  final EmulatorConfig config;
  final bool success;
  final bool direct;

  /// 结果原因：`ok` / `app_only` / `fallback` / `core_unresolved` /
  /// `rom_missing` / `not_installed` / `start_failed` / `missing_package`。
  final String reason;

  /// 面向用户的说明。
  final String message;

  final String? activity;
  final String? corePath;
  final String? configPath;
  final String platformKey;
  final String romPath;
  final Map<String, String> extras;

  const EmulatorLaunchOutcome({
    required this.config,
    required this.success,
    required this.direct,
    required this.reason,
    required this.message,
    required this.platformKey,
    required this.romPath,
    this.activity,
    this.corePath,
    this.configPath,
    this.extras = const <String, String>{},
  });

  /// 仅仅打开了模拟器主界面（没进游戏）。
  bool get opensMainScreenOnly => success && !direct;

  /// 原因的中文短标签。
  String get reasonLabel {
    switch (reason) {
      case 'ok':
        return '已直接加载游戏';
      case 'app_only':
        return '只打开了模拟器主界面';
      case 'fallback':
        return '模拟器不接受直接加载，已打开主界面';
      case 'core_unresolved':
        return '未找到可用核心';
      case 'rom_missing':
        return '游戏文件不存在';
      case 'not_installed':
      case 'missing_package':
        return '模拟器未安装';
      case 'start_failed':
        return '系统拒绝启动';
      default:
        return message.isEmpty ? '启动结果未知' : message;
    }
  }

  /// 复制到剪贴板的诊断文本。
  String toDiagnosticText() {
    final lines = <String>[
      '模拟器：${config.label}（${config.packageName}）',
      '平台：$platformKey',
      '启动方式：${config.mode.label}',
      '游戏文件：$romPath',
      '核心：${config.core ?? corePath ?? '未指定'}',
      if (corePath != null) '核心路径：$corePath',
      if (configPath != null) '配置文件：$configPath',
      if (activity != null) '组件：$activity',
      if (extras.isNotEmpty) '附加参数：${extras.entries.map((e) => '${e.key}=${e.value}').join(', ')}',
      '结果：${success ? "成功" : "失败"} · $reasonLabel',
      if (message.isNotEmpty) '说明：$message',
      '时间：${DateTime.now().toIso8601String()}',
    ];
    return lines.join('\n');
  }
}

/// 通过 Android 原生层启动外部模拟器。
class EmulatorService {
  EmulatorService._();

  static final EmulatorService instance = EmulatorService._();

  static const MethodChannel _channel = MethodChannel(
    'com.retroengine.app/launcher',
  );

  Future<List<InstalledApp>>? _appsFuture;
  final Map<String, String> _iconCache = <String, String>{};

  /// 读取全部平台配置（平台标准名 -> 配置）。
  ///
  /// 旧版本会把 AetherSX2 系模拟器存成 ACTION_VIEW，这里就地升级，
  /// 避免升级应用后已有的 PS2 默认模拟器仍然启动不到游戏。
  Future<Map<String, EmulatorConfig>> loadConfigs() async {
    final raw = await PreferencesService.emulatorConfigs;
    if (raw == null || raw.isEmpty) return <String, EmulatorConfig>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, EmulatorConfig>{};
      final result = <String, EmulatorConfig>{};
      decoded.forEach((key, value) {
        if (value is Map) {
          final config = EmulatorConfig.fromJson(
            Map<String, dynamic>.from(value),
          );
          result[key.toString()] = upgradeLegacyConfig(config) ?? config;
        }
      });
      return result;
    } catch (_) {
      return <String, EmulatorConfig>{};
    }
  }

  Future<void> _saveConfigs(Map<String, EmulatorConfig> configs) async {
    final map = <String, dynamic>{
      for (final entry in configs.entries) entry.key: entry.value.toJson(),
    };
    await PreferencesService.setEmulatorConfigs(jsonEncode(map));
  }

  Future<EmulatorConfig?> configFor(String platformName) async {
    final configs = await loadConfigs();
    return configs[emulatorPlatformKey(platformName)];
  }

  Future<void> saveConfig(String platformName, EmulatorConfig? config) async {
    final key = emulatorPlatformKey(platformName);
    final configs = await loadConfigs();
    final had = configs.containsKey(key);
    if (config == null) {
      configs.remove(key);
    } else {
      configs[key] = config;
    }
    await _saveConfigs(configs);
    // 云端合并是「两端独有的 key 都保留」，删除本身不留痕迹就会被对端的旧值
    // 复活（清除平台默认模拟器后过一会儿又变回来）。这里显式记一笔墓碑，
    // 重新设置时再销掉。
    if (config == null) {
      if (had) {
        await PreferencesService.markProfileEntryDeleted('emulators', key);
      }
    } else {
      await PreferencesService.clearProfileEntryDeleted('emulators', key);
    }
  }

  /// 已安装的桌面应用（含包名、版本与预置模拟器的图标）。
  ///
  /// [withIcons] 为 true 时只向原生层请求目录里预置的包名（外加已配置的
  /// 包名），避免一次编码上百个应用图标。
  Future<List<InstalledApp>> installedApps({
    bool refresh = false,
    bool withIcons = true,
  }) {
    if (refresh || _appsFuture == null) {
      _appsFuture = _queryInstalledApps(withIcons);
    }
    return _appsFuture!;
  }

  Future<List<InstalledApp>> _queryInstalledApps(bool withIcons) async {
    try {
      final iconPackages = <String>{...allEmulatorPackages()};
      if (withIcons) {
        for (final config in (await loadConfigs()).values) {
          iconPackages.add(config.packageName);
        }
      }
      final result = await _channel.invokeListMethod<dynamic>(
        'listApps',
        <String, dynamic>{'icons': iconPackages.toList()},
      );
      if (result == null) return <InstalledApp>[];
      final apps = <InstalledApp>[];
      for (final item in result) {
        if (item is Map) {
          final app = InstalledApp.fromMap(item);
          if (app.packageName.isEmpty) continue;
          if (app.iconBase64 != null) {
            _iconCache[app.packageName] = app.iconBase64!;
          }
          apps.add(app);
        }
      }
      apps.sort(
        (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
      );
      return apps;
    } on MissingPluginException {
      return <InstalledApp>[];
    } on PlatformException {
      return <InstalledApp>[];
    }
  }

  /// 已缓存的图标（Base64 PNG）；没有则返回 null。
  String? iconOf(String packageName) => _iconCache[packageName];

  /// 查询单个应用的安装信息（强制刷新图标缓存）。
  Future<InstalledApp?> appInfo(String packageName) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'packageInfo',
        <String, dynamic>{'package': packageName},
      );
      if (result == null || result['installed'] != true) return null;
      final app = InstalledApp.fromMap(result);
      if (app.iconBase64 != null) {
        _iconCache[app.packageName] = app.iconBase64!;
      }
      return app;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 设备信息（厂商 / 型号 / SDK / 系统版本）。
  static Future<Map<String, dynamic>> deviceInfo() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'deviceInfo',
      );
      return result ?? <String, dynamic>{};
    } on MissingPluginException {
      return <String, dynamic>{};
    } on PlatformException {
      return <String, dynamic>{};
    }
  }

  /// 过滤出该平台已安装的推荐模拟器。
  Future<List<EmulatorCandidate>> installedCandidates(
    String platformName,
  ) async {
    final candidates = emulatorCandidates(platformName);
    if (candidates.isEmpty) return <EmulatorCandidate>[];
    final installed = await installedApps();
    final packages = installed.map((a) => a.packageName).toSet();
    return candidates.where((c) => packages.contains(c.packageName)).toList();
  }

  /// 某平台的全部候选模拟器及其安装/配置状态（供模拟器管理页展示）。
  Future<List<EmulatorEntry>> entriesFor(String platformName) async {
    final platformKey = emulatorPlatformKey(platformName);
    final candidates = emulatorCandidates(platformKey);
    final installed = await installedApps();
    final byPackage = <String, InstalledApp>{
      for (final app in installed) app.packageName: app,
    };
    final config = await configFor(platformName);
    final cores = coresFor(platformKey);
    return <EmulatorEntry>[
      for (final candidate in candidates)
        EmulatorEntry(
          candidate: candidate,
          app: byPackage[candidate.packageName],
          configured:
              config != null && config.packageName == candidate.packageName,
          effectiveCore: candidate.isRetroArch
              ? (config?.core ?? candidate.core ?? (cores.isEmpty ? null : cores.first))
              : null,
        ),
    ];
  }

  /// 按游戏覆盖 + 平台默认解析出最终配置。
  Future<EmulatorConfig?> resolveConfig({
    required String platformName,
    GameEmulatorOverride? override,
  }) async {
    final platformConfig = await configFor(platformName);
    if (override == null || override.isEmpty) return platformConfig;
    return override.resolve(platformConfig);
  }

  /// 启动游戏；未配置或目标应用未安装时抛出 [EmulatorException]。
  ///
  /// [override] 为游戏级覆盖（模拟器 / 核心 / 启动参数），优先于平台配置。
  /// 返回结果里带有原生的详细回执（核心路径、组件、原因），界面应据此
  /// 提示用户，而不是无脑报“正在启动”。
  Future<EmulatorLaunchOutcome> launchGame({
    required PlatformLibrary platform,
    required GameEntry game,
    GameEmulatorOverride? override,
  }) async {
    final platformKey = emulatorPlatformKey(platform.platform);
    final config = await resolveConfig(
      platformName: platform.platform,
      override: override,
    );
    if (config == null) {
      throw EmulatorNotConfiguredException(platformKey);
    }
    final installed = await installedApps();
    if (installed.isNotEmpty &&
        !installed.any((a) => a.packageName == config.packageName)) {
      throw EmulatorException(
        '「${config.label}」未安装，请在设置的「游戏库」中重新选择',
        reason: 'not_installed',
      );
    }
    final romPath = _absolutePath(platform.directory, game.file);
    return _invokeLaunch(
      config: config,
      platformKey: platformKey,
      romPath: romPath,
    );
  }

  /// 用指定配置启动（供「测试启动」与手动指定 ROM 的场景使用）。
  Future<EmulatorLaunchOutcome> launchWith({
    required String platformName,
    required EmulatorConfig config,
    required String romPath,
  }) async {
    return _invokeLaunch(
      config: config,
      platformKey: emulatorPlatformKey(platformName),
      romPath: romPath,
    );
  }

  /// 测试启动：只验证「能否拉起模拟器」，不依赖真实 ROM。
  ///
  /// [romPath] 为空时按仅打开应用的方式测试，避免用不存在的文件把失败
  /// 归因到 ROM 上。
  Future<EmulatorLaunchOutcome> testLaunch({
    required String platformName,
    required EmulatorConfig config,
    String? romPath,
  }) async {
    final installed = await installedApps();
    if (installed.isNotEmpty &&
        !installed.any((a) => a.packageName == config.packageName)) {
      return EmulatorLaunchOutcome(
        config: config,
        success: false,
        direct: false,
        reason: 'not_installed',
        message: '「${config.label}」未安装',
        platformKey: emulatorPlatformKey(platformName),
        romPath: romPath ?? '',
      );
    }
    final testConfig = (romPath == null || romPath.trim().isEmpty)
        ? config.copyWith(mode: LaunchMode.app)
        : config;
    return _invokeLaunch(
      config: testConfig,
      platformKey: emulatorPlatformKey(platformName),
      romPath: (romPath ?? '').trim(),
      testing: true,
    );
  }

  Future<EmulatorLaunchOutcome> _invokeLaunch({
    required EmulatorConfig config,
    required String platformKey,
    required String romPath,
    bool testing = false,
  }) async {
    final extras = config.launchArgs;
    final args = <String, dynamic>{
      'package': config.packageName,
      'activity': config.activity,
      // 使用稳定的线上标识，避免 Dart 枚举名与原生分支大小写不一致。
      'mode': config.mode.wireName,
      'filePath': romPath,
      'mime': mimeTypeForRom(romPath),
      'core': config.core,
      // 该平台的核心候选：原生层按顺序挑选实际存在的核心文件。
      'cores': coresFor(platformKey),
      'platform': platformKey,
      'extras': extras,
    };
    // 拉起模拟器前把副屏还给系统桌面：否则副屏会一直停在 App 的固定画面上。
    // 主屏回到前台时原生会自动恢复副屏，这里只负责「启动前收起」。
    await DualScreenService.instance.suspendForGame();
    try {
      final result = await _channel.invokeMethod<dynamic>('launch', args);
      final outcome = _parseOutcome(
        result,
        config: config,
        platformKey: platformKey,
        romPath: romPath,
        extras: extras,
        testing: testing,
      );
      // 模拟器根本没起来：立刻把副屏恢复回来，否则它会一直停在系统桌面上。
      if (!outcome.success) {
        unawaited(DualScreenService.instance.restoreAfterGame());
      }
      return outcome;
    } on MissingPluginException {
      unawaited(DualScreenService.instance.restoreAfterGame());
      throw const EmulatorException('当前平台不支持启动外部模拟器', reason: 'unsupported');
    } on PlatformException catch (e) {
      unawaited(DualScreenService.instance.restoreAfterGame());
      throw EmulatorException(
        e.message ?? '启动失败（${e.code}）',
        reason: 'start_failed',
      );
    }
  }

  EmulatorLaunchOutcome _parseOutcome(
    dynamic result, {
    required EmulatorConfig config,
    required String platformKey,
    required String romPath,
    required Map<String, String> extras,
    required bool testing,
  }) {
    // 兼容旧实现：返回 bool 表示是否已启动。
    if (result is bool) {
      return EmulatorLaunchOutcome(
        config: config,
        success: true,
        direct: result,
        reason: result ? 'ok' : 'app_only',
        message: result ? '' : '模拟器只被打开了主界面',
        platformKey: platformKey,
        romPath: romPath,
        extras: extras,
      );
    }
    if (result is! Map) {
      return EmulatorLaunchOutcome(
        config: config,
        success: false,
        direct: false,
        reason: 'unknown',
        message: '原生层没有返回启动结果',
        platformKey: platformKey,
        romPath: romPath,
        extras: extras,
      );
    }
    final map = Map<dynamic, dynamic>.from(result);
    final success = map['success'] != false;
    final direct = map['direct'] == true;
    final reason = (map['reason'] ?? (success ? 'ok' : 'unknown')).toString();
    final message = (map['message'] ?? '').toString();
    return EmulatorLaunchOutcome(
      config: config,
      success: success,
      direct: direct,
      reason: reason,
      message: message,
      activity: map['activity']?.toString(),
      corePath: map['corePath']?.toString(),
      configPath: map['configPath']?.toString(),
      platformKey: platformKey,
      romPath: romPath,
      extras: extras,
    );
  }

  /// 检查包是否已安装（用于界面提示）。
  Future<bool> isInstalled(String packageName) async {
    final apps = await installedApps();
    if (apps.isEmpty) return false;
    return apps.any((a) => a.packageName == packageName);
  }

  static String _absolutePath(String directory, String file) {
    if (file.startsWith('/')) return file;
    return p.join(directory, file);
  }
}