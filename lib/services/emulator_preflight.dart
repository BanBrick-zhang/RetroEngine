import 'dart:io';

import '../data/emulator_catalog.dart';
import '../models/emulator.dart';
import 'emulator_service.dart';
import 'library_service.dart';

/// 单项启动前检查的结论。
enum LaunchCheckStatus {
  /// 通过。
  ok,

  /// 可以继续，但有需要用户注意的地方。
  warn,

  /// 一定会启动失败，应先修复。
  fail,

  /// 无法判断（例如无法探测其它应用的私有目录）。
  unknown,
}

/// 一条启动前检查项。
class LaunchCheck {
  final String id;
  final String label;
  final LaunchCheckStatus status;
  final String detail;

  /// 可选的修复建议。
  final String? hint;

  const LaunchCheck({
    required this.id,
    required this.label,
    required this.status,
    required this.detail,
    this.hint,
  });

  bool get blocking => status == LaunchCheckStatus.fail;

  String get statusLabel {
    switch (status) {
      case LaunchCheckStatus.ok:
        return '通过';
      case LaunchCheckStatus.warn:
        return '注意';
      case LaunchCheckStatus.fail:
        return '不通过';
      case LaunchCheckStatus.unknown:
        return '无法判断';
    }
  }
}

/// 一次启动前检查的完整结果，可直接复制成诊断信息。
class LaunchDiagnostics {
  final String platformKey;
  final EmulatorConfig? config;
  final String romPath;
  final List<LaunchCheck> checks;

  const LaunchDiagnostics({
    required this.platformKey,
    required this.config,
    required this.romPath,
    required this.checks,
  });

  bool get blocked => checks.any((c) => c.blocking);

  LaunchCheck? get firstFailure {
    for (final check in checks) {
      if (check.blocking) return check;
    }
    return null;
  }

  List<LaunchCheck> get warnings => checks
      .where((c) => c.status == LaunchCheckStatus.warn ||
          c.status == LaunchCheckStatus.unknown)
      .toList();

  /// 供「一键复制诊断信息」使用的纯文本。
  String toText() {
    final buffer = StringBuffer()
      ..writeln('== 启动诊断 ==')
      ..writeln('平台：$platformKey')
      ..writeln('模拟器：${config?.label ?? "未配置"}'
          '${config != null ? "（${config!.packageName}）" : ""}')
      ..writeln('启动方式：${config?.mode.label ?? "-"}')
      ..writeln('核心：${config?.core ?? "-"}')
      ..writeln('启动参数：${config?.args?.trim().isNotEmpty == true ? config!.args : "-"}')
      ..writeln('游戏文件：${romPath.isEmpty ? "-" : romPath}')
      ..writeln('时间：${DateTime.now().toIso8601String()}');
    for (final check in checks) {
      buffer.writeln(
        '[${check.statusLabel}] ${check.label}：${check.detail}'
        '${check.hint == null ? "" : "（${check.hint}）"}',
      );
    }
    return buffer.toString();
  }
}

/// 启动前的依赖检查。
///
/// 目标是「启动前就能说清楚为什么启动不了」：ROM、核心、BIOS、存储权限、
/// 模拟器是否安装、启动参数是否合法，全部转成可展示的检查项。
class EmulatorPreflight {
  EmulatorPreflight._();

  static const String _storageRoot = '/storage/emulated/0';

  /// 执行检查。
  ///
  /// [file] / [directory] 用于拼接 ROM 绝对路径（与启动逻辑保持一致）；
  /// [romPath] 优先，通常由调用方直接给出绝对路径。
  static Future<LaunchDiagnostics> run({
    required String platformName,
    required EmulatorConfig? config,
    required String romPath,
  }) async {
    final platformKey = emulatorPlatformKey(platformName);
    final checks = <LaunchCheck>[];

    // 1. 模拟器是否安装
    if (config == null) {
      checks.add(
        const LaunchCheck(
          id: 'emulator',
          label: '模拟器',
          status: LaunchCheckStatus.fail,
          detail: '尚未为该平台设置默认模拟器',
          hint: '先选择一个模拟器',
        ),
      );
    } else {
      final app = await EmulatorService.instance.appInfo(config.packageName);
      checks.add(
        LaunchCheck(
          id: 'emulator',
          label: '模拟器',
          status: app == null
              ? LaunchCheckStatus.fail
              : LaunchCheckStatus.ok,
          detail: app == null
              ? '${config.label} 未安装'
              : '${config.label} 已安装'
                  '${app.versionName.isEmpty ? "" : "（v${app.versionName}）"}',
          hint: app == null ? '前往应用商店安装，或换一个已安装的模拟器' : null,
        ),
      );
    }

    // 2. 存储权限
    final hasStorage = await LibraryService.hasStorageAccess();
    checks.add(
      LaunchCheck(
        id: 'storage',
        label: '存储权限',
        status: hasStorage ? LaunchCheckStatus.ok : LaunchCheckStatus.fail,
        detail: hasStorage ? '已获得文件访问权限' : '未获得「所有文件访问权限」',
        hint: hasStorage ? null : '在系统设置中授予本应用所有文件访问权限',
      ),
    );

    // 3. ROM 文件
    if (romPath.trim().isEmpty) {
      checks.add(
        const LaunchCheck(
          id: 'rom',
          label: '游戏文件',
          status: LaunchCheckStatus.unknown,
          detail: '未指定游戏文件（仅测试模拟器启动）',
        ),
      );
    } else {
      final file = File(romPath);
      bool exists = false;
      try {
        exists = file.existsSync();
      } catch (_) {
        exists = false;
      }
      checks.add(
        LaunchCheck(
          id: 'rom',
          label: '游戏文件',
          status: exists ? LaunchCheckStatus.ok : LaunchCheckStatus.fail,
          detail: exists ? '已找到 $romPath' : '文件不存在：$romPath',
          hint: exists ? null : '确认游戏库目录是否被移动，或重新扫描',
        ),
      );
    }

    // 4. 核心（RetroArch 才有）
    if (config != null && config.mode == LaunchMode.retroArch) {
      final cores = <String>[
        if ((config.core ?? '').trim().isNotEmpty) config.core!.trim(),
        ...coresFor(platformKey),
      ];
      final found = _probeCores(config.packageName, cores);
      checks.add(
        LaunchCheck(
          id: 'core',
          label: 'libretro 核心',
          status: found != null
              ? LaunchCheckStatus.ok
              : LaunchCheckStatus.unknown,
          detail: found != null
              ? '已找到 $found'
              : '在常见核心目录中未找到 ${cores.isEmpty ? "（该平台无推荐核心）" : cores.first}',
          hint: found != null
              ? null
              : '若模拟器内已下载核心可忽略；否则请先在 RetroArch 中下载核心',
        ),
      );
    } else if (config != null && config.core != null) {
      checks.add(
        LaunchCheck(
          id: 'core',
          label: '核心',
          status: LaunchCheckStatus.ok,
          detail: '独立模拟器使用自带内核，忽略核心设置',
        ),
      );
    }

    // 5. BIOS
    final requirement = biosRequirementFor(platformKey);
    if (requirement == null) {
      checks.add(
        const LaunchCheck(
          id: 'bios',
          label: 'BIOS',
          status: LaunchCheckStatus.ok,
          detail: '该平台无需额外 BIOS',
        ),
      );
    } else {
      final found = _probeBios(requirement.files);
      LaunchCheckStatus status;
      String detail;
      if (found != null) {
        status = LaunchCheckStatus.ok;
        detail = '已找到 $found';
      } else if (requirement.required) {
        status = LaunchCheckStatus.warn;
        detail = '未在常见目录找到 BIOS（${requirement.files.first} 等）';
      } else {
        status = LaunchCheckStatus.warn;
        detail = '未探测到 BIOS，部分游戏可能无法启动';
      }
      checks.add(
        LaunchCheck(
          id: 'bios',
          label: 'BIOS',
          status: status,
          detail: detail,
          hint: found == null ? '把 BIOS 放到 ${commonBiosDirs.first} 或模拟器自己的 system 目录' : null,
        ),
      );
    }

    // 6. 启动参数合法性
    if (config != null && (config.args ?? '').trim().isNotEmpty) {
      final parsed = config.launchArgs;
      final lines = config.args!
          .split(RegExp(r'[\n;,]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty && !e.startsWith('#'))
          .length;
      checks.add(
        LaunchCheck(
          id: 'args',
          label: '启动参数',
          status: parsed.length == lines
              ? LaunchCheckStatus.ok
              : LaunchCheckStatus.warn,
          detail: parsed.isEmpty
              ? '未识别到 key=value 形式的参数'
              : '已解析 ${parsed.length} 项：${parsed.keys.join("、")}',
          hint: parsed.length == lines ? null : '每行一个 key=value，例如 CONFIGFILE=/sdcard/retroarch.cfg',
        ),
      );
    }

    return LaunchDiagnostics(
      platformKey: platformKey,
      config: config,
      romPath: romPath,
      checks: checks,
    );
  }

  /// 在常见核心目录里查找第一个真实存在的核心文件。
  static String? _probeCores(String packageName, List<String> cores) {
    final dirs = <String>[
      '$_storageRoot/Android/data/$packageName/cores',
      '$_storageRoot/Android/data/$packageName/files/cores',
      '$_storageRoot/RetroArch/cores',
    ];
    for (final raw in cores.map((e) => e.trim()).where((e) => e.isNotEmpty)) {
      final names = <String>{raw};
      if (!raw.endsWith('.so')) names.add('${raw}_libretro_android.so');
      for (final dir in dirs) {
        for (final name in names) {
          try {
            if (File('$dir/$name').existsSync()) return '$dir/$name';
          } catch (_) {
            // 分区存储下探测其它应用目录可能抛异常，忽略。
          }
        }
      }
    }
    return null;
  }

  /// 在常见 BIOS 目录里查找第一个匹配的文件。
  static String? _probeBios(List<String> files) {
    for (final dir in commonBiosDirs) {
      for (final name in files) {
        try {
          if (File('$_storageRoot/$dir/$name').existsSync()) {
            return '$dir/$name';
          }
        } catch (_) {
          // 同上：无法探测时按未找到处理。
        }
      }
    }
    return null;
  }
}