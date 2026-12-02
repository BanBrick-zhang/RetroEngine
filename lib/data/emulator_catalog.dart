/// 预置模拟器目录：按平台给出推荐模拟器、RetroArch 核心，以及常见包名。
library;
import '../models/emulator.dart';
import '../models/library.dart';

/// RetroArch 启动游戏所用的 Activity（32/64 位版本的类名相同）。
const String retroArchActivity =
    'com.retroarch.browser.retroactivity.RetroActivityFuture';

/// RetroArch 的发行包名（依次为 64 位、通用、32 位）。
///
/// 顺序即推荐优先级：64 位能力最强、覆盖设备最广，排在最前。
const List<String> retroArchPackages = <String>[
  'com.retroarch.aarch64',
  'com.retroarch',
  'com.retroarch.ra32',
];

/// AetherSX2 系模拟器包名（PCSX2 Android 沿用同一套启动方式）。
///
/// 这些应用不响应普通的 ACTION_VIEW，而是由 EmulationActivity 接收 `bootPath`
/// 额外参数（file:// 本地文件 URI），因此单独使用 [LaunchMode.aetherSx2] 启动。
const List<String> aetherSx2Packages = <String>[
  'xyz.aethersx2.android',
  'org.pcsx2.pcsx2',
];

/// 是否为 AetherSX2 系模拟器（旧配置里可能仍记为 [LaunchMode.view]）。
bool isAetherSx2Package(String packageName) =>
    aetherSx2Packages.contains(packageName.trim());

/// 包名是否属于某个 RetroArch 变体（共享同一启动 Activity，仅包名不同）。
bool isRetroArchPackage(String packageName) =>
    packageName.trim().startsWith('com.retroarch');

/// 把旧配置中误记为 ACTION_VIEW 的 AetherSX2 系配置升级为专用启动方式。
EmulatorConfig? upgradeLegacyConfig(EmulatorConfig config) {
  if (config.mode != LaunchMode.view) return null;
  if (!isAetherSx2Package(config.packageName)) return null;
  return config.copyWith(mode: LaunchMode.aetherSx2);
}

/// 各平台常用的 RetroArch 核心（第一个作为默认值）。
///
/// 命名遵循 RetroArch Android 构建机器人的 `<core>_libretro_android.so` 规则；
/// 原生侧会按顺序在多个核心目录中挑选真实存在的文件，因此即使个别核心未安装，
/// 也会自动回退到列表中的下一个。
const Map<String, List<String>> retroArchCores = <String, List<String>>{
  'FC': <String>[
    'fceumm_libretro_android.so',
    'nestopia_libretro_android.so',
    'quicknes_libretro_android.so',
  ],
  'SFC': <String>[
    'snes9x2005_plus_libretro_android.so',
    'snes9x_libretro_android.so',
    'bsnes_libretro_android.so',
  ],
  'GB': <String>[
    'gambatte_libretro_android.so',
    'sameboy_libretro_android.so',
  ],
  'GBC': <String>[
    'gambatte_libretro_android.so',
    'sameboy_libretro_android.so',
  ],
  'GBA': <String>[
    'mgba_libretro_android.so',
    'gpsp_libretro_android.so',
    'vba_next_libretro_android.so',
  ],
  'N64': <String>[
    'mupen64plus_next_libretro_android.so',
    'parallel_n64_libretro_android.so',
  ],
  'NDS': <String>[
    'melonds_libretro_android.so',
    'desmume2015_libretro_android.so',
  ],
  'PSP': <String>[
    'ppsspp_libretro_android.so',
  ],
  'PSX': <String>[
    'pcsx_rearmed_libretro_android.so',
    'swanstation_libretro_android.so',
    'mednafen_psx_libretro_android.so',
  ],
  'PS2': <String>[
    // Android 端没有 pcsx2 核心，PS2 实际可用的是 Play!。
    'play_libretro_android.so',
  ],
  'MD': <String>[
    'genesis_plus_gx_libretro_android.so',
    'picodrive_libretro_android.so',
  ],
  'SMS': <String>[
    'gearsystem_libretro_android.so',
    'genesis_plus_gx_libretro_android.so',
  ],
  'GG': <String>[
    'gearsystem_libretro_android.so',
    'genesis_plus_gx_libretro_android.so',
  ],
  'PCE': <String>[
    'mednafen_pce_fast_libretro_android.so',
  ],
  'NeoGeo': <String>[
    'fbneo_libretro_android.so',
    'fbalpha2012_libretro_android.so',
  ],
  'MAME': <String>[
    'mame2003_plus_libretro_android.so',
    'fbneo_libretro_android.so',
  ],
  'DC': <String>[
    'flycast_libretro_android.so',
  ],
  'Saturn': <String>[
    'yabause_libretro_android.so',
  ],
  'NGC': <String>[
    'dolphin_libretro_android.so',
  ],
  'Wii': <String>[
    'dolphin_libretro_android.so',
  ],
  'A2600': <String>[
    'stella_libretro_android.so',
    'stella2014_libretro_android.so',
  ],
};

/// 独立模拟器（自带内核，不依赖 RetroArch）的预置定义。
///
/// 每个平台列表中的第一个视为该平台的首推独立模拟器。
class _StandaloneDef {
  final String label;
  final String packageName;
  final LaunchMode mode;

  const _StandaloneDef(this.label, this.packageName, this.mode);
}

/// 各平台的独立模拟器候选。
///
/// 绝大多数第三方模拟器通过 ACTION_VIEW + content URI 接收 ROM；
/// AetherSX2/PCSX2 必须走专用的 bootPath 启动方式。
const Map<String, List<_StandaloneDef>> _standaloneEmulators =
    <String, List<_StandaloneDef>>{
  '3DS': <_StandaloneDef>[
    _StandaloneDef('Citra', 'org.citra_emu.citra', LaunchMode.view),
    _StandaloneDef(
        'Citra Canary', 'org.citra_emu.citra.canary', LaunchMode.view),
    _StandaloneDef(
        'Azahar', 'org.azahar_emu.azahar', LaunchMode.view),
    // Azahar 早期版本沿用 Lime3DS 的包名。
    _StandaloneDef('Azahar / Lime3DS（旧包名）',
        'io.github.lime3ds.android', LaunchMode.view),
  ],
  'PS2': <_StandaloneDef>[
    // PCSX2 / AetherSX2 不支持 ACTION_VIEW，必须用 EmulationActivity 接收
    // bootPath（file:// 本地文件 URI），否则只会打开应用主界面。
    _StandaloneDef('PCSX2', 'org.pcsx2.pcsx2', LaunchMode.aetherSx2),
    _StandaloneDef(
        'AetherSX2', 'xyz.aethersx2.android', LaunchMode.aetherSx2),
  ],
  'PSP': <_StandaloneDef>[
    _StandaloneDef('PPSSPP', 'org.ppsspp.ppsspp', LaunchMode.view),
    _StandaloneDef('PPSSPP Gold', 'org.ppsspp.ppssppgold', LaunchMode.view),
  ],
  'PSX': <_StandaloneDef>[
    _StandaloneDef(
        'DuckStation', 'com.github.stenzek.duckstation', LaunchMode.view),
    _StandaloneDef('ePSXe', 'com.epsxe.ePSXe', LaunchMode.view),
  ],
  'N64': <_StandaloneDef>[
    _StandaloneDef(
        'Mupen64Plus FZ', 'org.mupen64plusae.v3.alpha', LaunchMode.view),
  ],
  'NDS': <_StandaloneDef>[
    _StandaloneDef('melonDS', 'me.magnum.melonds', LaunchMode.view),
    _StandaloneDef('DraStic', 'com.dsemu.drastic', LaunchMode.view),
  ],
  'DC': <_StandaloneDef>[
    _StandaloneDef('Redream', 'io.recompiled.redream', LaunchMode.view),
    _StandaloneDef('Flycast', 'org.flycast.emulator', LaunchMode.view),
  ],
  'Saturn': <_StandaloneDef>[
    _StandaloneDef(
        'Yaba Sanshiro 2', 'org.devmiyax.yabasanshioro2', LaunchMode.view),
  ],
  'NGC': <_StandaloneDef>[
    _StandaloneDef('Dolphin', 'org.dolphinemu.dolphinemu', LaunchMode.view),
  ],
  'Wii': <_StandaloneDef>[
    _StandaloneDef('Dolphin', 'org.dolphinemu.dolphinemu', LaunchMode.view),
  ],
  'MAME': <_StandaloneDef>[
    _StandaloneDef(
        'MAME4droid', 'com.seleuco.mame4droid', LaunchMode.view),
  ],
  // Robert Broglia 的 .emu 系列均通过 ACTION_VIEW 接收 ROM。
  'FC': <_StandaloneDef>[
    _StandaloneDef('NES.emu', 'com.explusalpha.NesEmu', LaunchMode.view),
  ],
  'SFC': <_StandaloneDef>[
    _StandaloneDef(
        'Snes9x EX+', 'com.explusalpha.Snes9xPlus', LaunchMode.view),
  ],
  'GBA': <_StandaloneDef>[
    _StandaloneDef('My Boy!', 'com.fastemulator.gba', LaunchMode.view),
  ],
  'GB': <_StandaloneDef>[
    _StandaloneDef('My OldBoy!', 'com.fastemulator.gbc', LaunchMode.view),
  ],
  'GBC': <_StandaloneDef>[
    _StandaloneDef('My OldBoy!', 'com.fastemulator.gbc', LaunchMode.view),
  ],
  'MD': <_StandaloneDef>[
    _StandaloneDef('MD.emu', 'com.explusalpha.MdEmu', LaunchMode.view),
  ],
  'SMS': <_StandaloneDef>[
    _StandaloneDef('MD.emu', 'com.explusalpha.MdEmu', LaunchMode.view),
  ],
  'GG': <_StandaloneDef>[
    _StandaloneDef('MD.emu', 'com.explusalpha.MdEmu', LaunchMode.view),
  ],
  'PCE': <_StandaloneDef>[
    _StandaloneDef('PCE.emu', 'com.explusalpha.PceEmu', LaunchMode.view),
  ],
  'A2600': <_StandaloneDef>[
    _StandaloneDef('2600.emu', 'com.explusalpha.A2600Emu', LaunchMode.view),
  ],
};

/// 平台别名 -> 目录中使用的标准平台名。
String emulatorPlatformKey(String platformName) {
  final info = PlatformCatalog.byFolderName(platformName);
  return info?.name ?? platformName.trim().toUpperCase();
}

/// 该平台是否有预置推荐（决定界面上是否显示「推荐模拟器」分组）。
bool hasEmulatorPreset(String platformKey) =>
    emulatorCandidates(platformKey).isNotEmpty;

/// 该平台的默认 RetroArch 核心（核心列表的第一个）；无预置时返回 null。
String? defaultCoreFor(String platformKey) {
  final cores = retroArchCores[emulatorPlatformKey(platformKey)];
  if (cores == null || cores.isEmpty) return null;
  return cores.first;
}

/// 指定平台的模拟器候选列表（含包名不同的多个变体）。
///
/// 排列顺序：独立模拟器在前（首推项带推荐标记），随后是 RetroArch 变体；
/// 当平台没有独立模拟器时，RetroArch 64 位版本作为首推项。
List<EmulatorCandidate> emulatorCandidates(String platformKey) {
  final key = emulatorPlatformKey(platformKey);
  final cores = retroArchCores[key] ?? const <String>[];
  final standalone = _standaloneEmulators[key] ?? const <_StandaloneDef>[];
  final list = <EmulatorCandidate>[];

  // 1. 独立模拟器：第一个标记为推荐。
  for (var i = 0; i < standalone.length; i++) {
    final def = standalone[i];
    list.add(EmulatorCandidate(
      label: def.label,
      packageName: def.packageName,
      mode: def.mode,
      kind: EmulatorKind.standalone,
      recommended: i == 0,
    ));
  }

  // 2. RetroArch 变体：仅在知道可用核心时推荐，避免列出无法直接启动的选项。
  // 无预置核心的平台仍可从「其他已安装应用」中手动选择。
  if (cores.isNotEmpty) {
    final hasStandalone = standalone.isNotEmpty;
    for (var i = 0; i < retroArchPackages.length; i++) {
      final pkg = retroArchPackages[i];
      list.add(EmulatorCandidate(
        label: 'RetroArch (${_archLabel(pkg)})',
        packageName: pkg,
        activity: retroArchActivity,
        mode: LaunchMode.retroArch,
        core: cores.first,
        kind: EmulatorKind.retroArch,
        // 没有独立模拟器时，64 位 RetroArch 作为首推项。
        recommended: !hasStandalone && i == 0,
      ));
    }
  }

  return list;
}

/// 该平台的推荐核心列表；无预置时返回空列表。
List<String> coresFor(String platformKey) =>
    retroArchCores[emulatorPlatformKey(platformKey)] ?? const <String>[];

String _archLabel(String packageName) {
  if (packageName.endsWith('aarch64')) return '64 位';
  if (packageName.endsWith('ra32')) return '32 位';
  return '通用';
}

/// 目录中出现过的全部模拟器包名。
///
/// 原生层「列出已安装应用」时只对这些包名编码图标，避免上百个应用的
/// 图标一起走平台通道。
Set<String> allEmulatorPackages() {
  final packages = <String>{...retroArchPackages, ...aetherSx2Packages};
  for (final list in _standaloneEmulators.values) {
    for (final def in list) {
      packages.add(def.packageName);
    }
  }
  return packages;
}

/// 目录中有预置候选的平台（用于模拟器管理页的分组列表）。
List<String> presetPlatformKeys() =>
    <String>{...retroArchCores.keys, ..._standaloneEmulators.keys}.toList()
      ..sort();

/// 平台对 BIOS 的依赖说明与常见文件名。
///
/// 这里只做「提示 + 尽力探测」：模拟器也可能把 BIOS 放在私有目录里，
/// 探测不到时按“未知”提示用户自行确认，而不是直接判定为不可用。
class BiosRequirement {
  /// 平台展示名（与目录中的平台名一致）。
  final String platform;

  /// 常见 BIOS 文件名（任选其一即可）。
  final List<String> files;

  /// 是否必须（部分平台没有 BIOS 也能运行，只是兼容性差）。
  final bool required;

  const BiosRequirement({
    required this.platform,
    required this.files,
    this.required = true,
  });
}

const List<BiosRequirement> _biosRequirements = <BiosRequirement>[
  BiosRequirement(
    platform: 'PSX',
    files: <String>[
      'scph5500.bin',
      'scph5501.bin',
      'scph5502.bin',
      'scph1001.bin',
      'scph7001.bin',
    ],
  ),
  BiosRequirement(
    platform: 'PS2',
    files: <String>['scph30004r.bin', 'scph39001.bin', 'scph70012.bin'],
  ),
  BiosRequirement(
    platform: 'Saturn',
    files: <String>['sega_101.bin', 'mpr-17933.bin'],
  ),
  BiosRequirement(
    platform: 'DC',
    files: <String>['dc_boot.bin', 'dc_flash.bin'],
  ),
  BiosRequirement(
    platform: 'PCE',
    files: <String>['syscard3.pce', 'syscard2.pce', 'syscard1.pce'],
    required: false,
  ),
];

/// 指定平台的 BIOS 要求；无要求时返回 null。
BiosRequirement? biosRequirementFor(String platformKey) {
  final key = emulatorPlatformKey(platformKey);
  for (final requirement in _biosRequirements) {
    if (requirement.platform == key) return requirement;
  }
  return null;
}

/// 常见 BIOS 目录（相对共享存储根目录）。
const List<String> commonBiosDirs = <String>[
  'RetroArch/system',
  'RetroArch/bios',
  'Android/data/com.retroarch.aarch64/files/system',
  'Android/data/com.retroarch/files/system',
  'bios',
  'BIOS',
];

/// 根据 ROM 扩展名给出 ACTION_VIEW 的 MIME 类型。
String mimeTypeForRom(String filePath) {
  final dot = filePath.lastIndexOf('.');
  final ext = dot < 0 ? '' : filePath.substring(dot + 1).toLowerCase();
  switch (ext) {
    case 'zip':
      return 'application/zip';
    case '7z':
      return 'application/x-7z-compressed';
    case 'iso':
    case 'cso':
    case 'chd':
    case 'gdi':
      return 'application/octet-stream';
    case '3ds':
    case 'cci':
    case 'cxi':
    case 'cia':
      return 'application/x-nintendo-3ds-rom';
    case 'nes':
      return 'application/x-nes-rom';
    case 'sfc':
    case 'smc':
      return 'application/x-snes-rom';
    case 'gba':
      return 'application/x-gba-rom';
    case 'gb':
    case 'gbc':
      return 'application/x-gameboy-rom';
    case 'n64':
    case 'z64':
      return 'application/x-n64-rom';
    case 'nds':
      return 'application/x-nds-rom';
  }
  return '*/*';
}
