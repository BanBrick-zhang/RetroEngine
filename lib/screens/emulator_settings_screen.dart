import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/emulator_catalog.dart';
import '../models/emulator.dart';
import '../services/device_service.dart';
import '../services/emulator_preflight.dart';
import '../services/emulator_service.dart';
import '../services/library_service.dart';
import '../services/version_service.dart';
import '../theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/emulator_picker.dart';

/// 模拟器管理：已安装模拟器（图标 / 版本 / 推荐 / 已配置 / 不可用）、
/// 默认配置、测试启动与一键复制诊断信息。
class EmulatorSettingsScreen extends StatefulWidget {
  const EmulatorSettingsScreen({super.key});

  @override
  State<EmulatorSettingsScreen> createState() => _EmulatorSettingsScreenState();
}

class _EmulatorSettingsScreenState extends State<EmulatorSettingsScreen> {
  final EmulatorService _service = EmulatorService.instance;

  Map<String, EmulatorConfig> _configs = <String, EmulatorConfig>{};
  Map<String, List<EmulatorEntry>> _entries = <String, List<EmulatorEntry>>{};
  Map<String, dynamic> _deviceInfo = <String, dynamic>{};
  String _deviceName = '';
  String _appVersion = '';
  bool _storageOk = false;
  bool _loading = true;
  String? _busyPlatform;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refreshApps = false}) async {
    if (!mounted) return;
    if (refreshApps) setState(() => _loading = true);
    final configs = await _service.loadConfigs();
    // 只在需要时重新读取应用列表，其余情况复用缓存，避免频繁查询。
    if (refreshApps) {
      await _service.installedApps(refresh: true);
    }
    final deviceInfo = await EmulatorService.deviceInfo();
    final device = await DeviceService.instance.current();
    final storageOk = await LibraryService.hasStorageAccess();
    String version = '';
    try {
      version = await VersionService.load();
    } catch (_) {
      version = '';
    }
    final platforms = <String>{...presetPlatformKeys(), ...configs.keys}.toList()
      ..sort();

    final entries = <String, List<EmulatorEntry>>{};
    for (final platform in platforms) {
      entries[platform] = await _service.entriesFor(platform);
    }
    if (!mounted) return;
    setState(() {
      _configs = configs;
      _entries = entries;
      _deviceInfo = deviceInfo;
      _deviceName = device.name;
      _appVersion = version;
      _storageOk = storageOk;
      _loading = false;
    });
  }

  EmulatorConfig? _configFor(String platform) {
    final key = emulatorPlatformKey(platform);
    return _configs[key];
  }

  Future<void> _chooseEmulator(String platform) async {
    final result = await showEmulatorPicker(
      context,
      platformName: platform,
      initial: _configFor(platform),
    );
    if (result == null || !mounted) return;
    await _service.saveConfig(
      platform,
      result.removed ? null : result.config,
    );
    await _load();
    if (!mounted) return;
    AppToast.show(
      context,
      result.removed ? '已清除 $platform 的默认模拟器' : '$platform 的默认模拟器已更新',
      icon: Icons.check_circle_outline,
    );
  }

  Future<void> _testLaunch(String platform, EmulatorConfig config) async {
    setState(() => _busyPlatform = platform);
    try {
      final outcome = await _service.testLaunch(
        platformName: platform,
        config: config,
      );
      final diagnostics = await EmulatorPreflight.run(
        platformName: platform,
        config: config,
        romPath: '',
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Row(
            children: [
              Icon(
                outcome.success ? Icons.check_circle_outline : Icons.error_outline,
                size: 20,
                color: outcome.success ? AppTheme.success : AppTheme.danger,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(outcome.reasonLabel)),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    outcome.message.isEmpty
                        ? '已向 ${config.label} 发送启动请求'
                        : outcome.message,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 12.5,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final check in diagnostics.checks)
                    _checkRow(check),
                ],
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => _copy(
                '${outcome.toDiagnosticText()}\n\n${diagnostics.toText()}',
              ),
              icon: const Icon(Icons.copy_all_outlined, size: 15),
              label: const Text('复制诊断'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } on EmulatorException catch (e) {
      if (mounted) {
        AppToast.show(context, e.message,
            icon: Icons.error_outline, color: AppTheme.danger);
      }
    } finally {
      if (mounted) setState(() => _busyPlatform = null);
    }
  }

  Future<void> _copy(String text, [String message = '诊断信息已复制']) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppToast.show(context, message, icon: Icons.copy_all_outlined);
  }

  /// 汇总所有平台的诊断信息，便于一次性反馈问题。
  Future<void> _copyAllDiagnostics() async {
    final buffer = StringBuffer()
      ..writeln('== 模拟器环境 ==')
      ..writeln('设备：$_deviceName')
      ..writeln(
        '机型：${_deviceInfo['manufacturer'] ?? ''} ${_deviceInfo['model'] ?? ''}'
        ' · Android ${_deviceInfo['release'] ?? ''}（API ${_deviceInfo['sdkInt'] ?? ''}）',
      )
      ..writeln('应用版本：${_appVersion.isEmpty ? "-" : _appVersion}')
      ..writeln('存储权限：${_storageOk ? "已授予" : "未授予"}')
      ..writeln('时间：${DateTime.now().toIso8601String()}');
    for (final platform in _entries.keys) {
      final entries = _entries[platform] ?? const <EmulatorEntry>[];
      final config = _configFor(platform);
      final installed = entries.where((e) => e.usable).toList();
      buffer
        ..writeln()
        ..writeln('--- $platform ---')
        ..writeln('当前配置：${config == null ? "未配置" : config.summary}')
        ..writeln(
          '已安装：${installed.isEmpty ? "无" : installed.map((e) => "${e.candidate.label}${e.versionLabel.isEmpty ? "" : " ${e.versionLabel}"}").join("、")}',
        )
        ..writeln(
          '未安装：${entries.where((e) => !e.usable).map((e) => e.candidate.label).join("、")}',
        );
      if (config != null) {
        final diagnostics = await EmulatorPreflight.run(
          platformName: platform,
          config: config,
          romPath: '',
        );
        for (final check in diagnostics.checks) {
          buffer.writeln(
            '  [${check.statusLabel}] ${check.label}：${check.detail}',
          );
        }
      }
    }
    await _copy(buffer.toString(), '全部诊断信息已复制');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text('模拟器'),
        actions: [
          IconButton(
            tooltip: '刷新已安装模拟器',
            onPressed: _loading ? null : () => _load(refreshApps: true),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '复制全部诊断信息',
            onPressed: _loading ? null : _copyAllDiagnostics,
            icon: const Icon(Icons.copy_all_outlined),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                _deviceCard(),
                const SizedBox(height: 14),
                for (final platform in _entries.keys) ...[
                  _platformCard(platform),
                  const SizedBox(height: 12),
                ],
                Text(
                  '「已配置」表示该平台当前默认使用此模拟器；「不可用」表示已安装但'
                  '缺少可用核心，无法通过前端直接加载游戏。',
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 10.5,
                    height: 1.6,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _deviceCard() {
    final installedCount = _entries.values
        .expand((list) => list)
        .where((e) => e.usable)
        .map((e) => e.candidate.packageName)
        .toSet()
        .length;
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.phone_android, size: 17, color: AppTheme.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _deviceName.isEmpty ? '本机' : _deviceName,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                _appVersion.isEmpty ? '' : 'v$_appVersion',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 11,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _infoPill(
                Icons.memory,
                '已安装 $installedCount 个模拟器',
                AppTheme.accent,
              ),
              _infoPill(
                _storageOk ? Icons.folder_open : Icons.folder_off_outlined,
                _storageOk ? '存储权限已授予' : '缺少存储权限',
                _storageOk ? AppTheme.success : AppTheme.danger,
              ),
              _infoPill(
                Icons.android,
                'Android ${_deviceInfo['release'] ?? '-'}',
                AppTheme.textSecondary,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _infoPill(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(color: color, fontSize: 10.5)),
        ],
      ),
    );
  }

  Widget _platformCard(String platform) {
    final entries = _entries[platform] ?? const <EmulatorEntry>[];
    final config = _configFor(platform);
    final usable = entries.where((e) => e.usable).toList();
    // 已安装的排前面，未安装的作为「可安装」提示，避免列表过长。
    final shown = <EmulatorEntry>[
      ...usable,
      ...entries.where((e) => !e.usable).take(3),
    ];
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                platform,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  config == null
                      ? '未设置默认模拟器'
                      : '${config.label}'
                          '${(config.core ?? "").isEmpty ? "" : " · ${config.core}"}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _chooseEmulator(platform),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(
                  config == null ? '选择' : '更换',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '目录里没有该平台的推荐模拟器，可点「选择」手动指定任意应用。',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 10.5,
                ),
              ),
            )
          else
            for (final entry in shown) _entryRow(platform, entry, config),
        ],
      ),
    );
  }

  Widget _entryRow(
    String platform,
    EmulatorEntry entry,
    EmulatorConfig? config,
  ) {
    final candidate = entry.candidate;
    final installed = entry.usable;
    final selected = config != null &&
        config.packageName == candidate.packageName;
    final busy = _busyPlatform == platform;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          _icon(candidate.packageName, installed),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        candidate.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: installed
                              ? AppTheme.textPrimary
                              : AppTheme.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (candidate.recommended && installed) ...[
                      const SizedBox(width: 5),
                      _badge('推荐', AppTheme.accent),
                    ],
                    if (selected) ...[
                      const SizedBox(width: 5),
                      _badge('已配置', AppTheme.success),
                    ],
                    if (!installed) ...[
                      const SizedBox(width: 5),
                      _badge(
                        entry.availability == EmulatorAvailability.notInstalled
                            ? '未安装'
                            : '不可用',
                        AppTheme.danger,
                      ),
                    ],
                  ],
                ),
                Text(
                  <String>[
                    candidate.packageName,
                    if (entry.versionLabel.isNotEmpty) entry.versionLabel,
                    if (candidate.isRetroArch && entry.effectiveCore != null)
                      entry.effectiveCore!,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          if (installed)
            IconButton(
              tooltip: '测试启动',
              onPressed: busy
                  ? null
                  : () => _testLaunch(platform, candidate.toConfig()),
              visualDensity: VisualDensity.compact,
              icon: busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    )
                  : const Icon(Icons.play_circle_outline, size: 18),
            ),
          if (installed && !selected)
            TextButton(
              onPressed: () async {
                await _service.saveConfig(platform, candidate.toConfig());
                await _load();
                if (!mounted) return;
                AppToast.show(context, '$platform 默认使用 ${candidate.label}',
                    icon: Icons.check_circle_outline);
              },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              child: const Text('设为默认', style: TextStyle(fontSize: 11)),
            ),
        ],
      ),
    );
  }

  Widget _icon(String packageName, bool installed) {
    final base64 = EmulatorService.instance.iconOf(packageName);
    if (base64 != null && base64.isNotEmpty) {
      try {
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.memory(
            base64Decode(base64),
            width: 30,
            height: 30,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => _iconFallback(installed),
          ),
        );
      } catch (_) {
        // Base64 损坏时退回占位图标。
      }
    }
    return _iconFallback(installed);
  }

  Widget _iconFallback(bool installed) => Container(
    width: 30,
    height: 30,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: AppTheme.subtleFill,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppTheme.border),
    ),
    child: Icon(
      Icons.videogame_asset_outlined,
      size: 15,
      color: installed ? AppTheme.accent : AppTheme.textSecondary,
    ),
  );

  Widget _badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(text, style: TextStyle(color: color, fontSize: 9)),
  );

  Widget _checkRow(LaunchCheck check) {
    late final IconData icon;
    late final Color color;
    switch (check.status) {
      case LaunchCheckStatus.ok:
        icon = Icons.check_circle_outline;
        color = AppTheme.success;
      case LaunchCheckStatus.warn:
        icon = Icons.warning_amber_rounded;
        color = AppTheme.warning;
      case LaunchCheckStatus.fail:
        icon = Icons.cancel_outlined;
        color = AppTheme.danger;
      case LaunchCheckStatus.unknown:
        icon = Icons.help_outline;
        color = AppTheme.textSecondary;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  check.label,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  check.detail,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                    height: 1.45,
                  ),
                ),
                if (check.hint != null)
                  Text(
                    check.hint!,
                    style: TextStyle(color: color, fontSize: 10.5),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}