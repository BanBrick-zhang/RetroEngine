import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/data/emulator_catalog.dart';
import 'package:retroengine/data/pinyin_initials.dart';
import 'package:retroengine/models/emulator.dart';

void main() {
  group('拼音首字母', () {
    test('汉字取第一个字的拼音首字母', () {
      expect(PinyinInitials.of('最终幻想'), 'Z');
      expect(PinyinInitials.of('塞尔达传说'), 'S');
      expect(PinyinInitials.of('口袋妖怪'), 'K');
      expect(PinyinInitials.of('勇者斗恶龙'), 'Y');
    });

    test('拉丁字母大写、数字与符号归入 #', () {
      expect(PinyinInitials.of('mario'), 'M');
      expect(PinyinInitials.of('  Zelda'), 'Z');
      expect(PinyinInitials.of('123'), '#');
      expect(PinyinInitials.of(''), '#');
      expect(PinyinInitials.of('★'), '#');
    });

    test('混合文本跳过无法识别的字符', () {
      expect(PinyinInitials.of('★最终幻想'), 'Z');
      expect(PinyinInitials.of('3 马里奥'), '#');
    });
  });

  group('模拟器目录', () {
    test('平台别名归一到标准平台名', () {
      expect(emulatorPlatformKey('GBA'), 'GBA');
      expect(emulatorPlatformKey('gba'), 'GBA');
    });

    test('GBA/GB/GBC/FC/SFC 默认推荐 RetroArch', () {
      for (final platform in <String>['GBA', 'GB', 'GBC', 'FC', 'SFC']) {
        final candidates = emulatorCandidates(platform);
        expect(candidates.any((c) => c.mode == LaunchMode.retroArch), isTrue,
            reason: platform);
      }
      expect(coresFor('GBA').first, 'mgba_libretro_android.so');
    });

    test('PS1 同时提供 RetroArch 与 DuckStation', () {
      final packages = emulatorCandidates('PSX').map((c) => c.packageName);
      expect(packages.any((p) => p.startsWith('com.retroarch')), isTrue);
      expect(packages, contains('com.github.stenzek.duckstation'));
    });

    test('3DS/PS2/PSP 的推荐模拟器', () {
      final n3ds = emulatorCandidates('3DS');
      expect(n3ds.map((c) => c.packageName), contains('org.citra_emu.citra'));
      expect(n3ds.map((c) => c.packageName), contains('org.azahar_emu.azahar'));
      // Citra 系必须走 EmulationActivity + content:// + SelectedGame。
      for (final candidate in n3ds) {
        if (citraFamilyPackages.contains(candidate.packageName)) {
          expect(candidate.mode, LaunchMode.citra);
          expect(candidate.activity, citraEmulationActivity);
        }
      }

      final ps2 = emulatorCandidates('PS2');
      expect(ps2.map((c) => c.packageName), contains('org.pcsx2.pcsx2'));
      expect(ps2.map((c) => c.packageName), contains('xyz.aethersx2.android'));
      // ARMSX2 走 ACTION_VIEW，不能归到 AetherSX2 的 bootPath 方式。
      final armsx2 = ps2.firstWhere((c) => c.packageName == 'com.armsx2');
      expect(armsx2.mode, LaunchMode.view);
      expect(
        ps2.map((c) => c.packageName),
        contains('come.nanodata.armsx2'),
      );
      // PCSX2 / AetherSX2 只认 bootPath，不能退化成 ACTION_VIEW。
      for (final candidate in ps2) {
        if (candidate.packageName == 'org.pcsx2.pcsx2' ||
            candidate.packageName == 'xyz.aethersx2.android') {
          expect(candidate.mode, LaunchMode.aetherSx2);
        }
      }

      final psp = emulatorCandidates('PSP').map((c) => c.packageName);
      expect(psp, contains('org.ppsspp.ppsspp'));
    });

    test('ROM 扩展名映射 MIME', () {
      expect(mimeTypeForRom('/a/b/game.gba'), 'application/x-gba-rom');
      expect(mimeTypeForRom('/a/b/game.iso'), 'application/octet-stream');
      expect(mimeTypeForRom('/a/b/game.unknown'), '*/*');
    });
  });

  group('EmulatorConfig 序列化', () {
    test('JSON 往返保留核心与启动方式', () {
      const config = EmulatorConfig(
        label: 'RetroArch (64 位)',
        packageName: 'com.retroarch.aarch64',
        activity: retroArchActivity,
        mode: LaunchMode.retroArch,
        core: 'mgba_libretro_android.so',
      );
      final restored = EmulatorConfig.fromJson(config.toJson());
      expect(restored.label, config.label);
      expect(restored.packageName, config.packageName);
      expect(restored.activity, config.activity);
      expect(restored.mode, LaunchMode.retroArch);
      expect(restored.core, config.core);
    });

    test('未知启动方式退回直接打开应用', () {
      final config = EmulatorConfig.fromJson(<String, dynamic>{
        'label': 'PPSSPP',
        'package': 'org.ppsspp.ppsspp',
        'mode': 'unknown',
      });
      expect(config.mode, LaunchMode.app);
    });

    test('启动方式线上标识为全小写，且能双向解析', () {
      expect(LaunchMode.retroArch.wireName, 'retroarch');
      expect(LaunchMode.aetherSx2.wireName, 'aethersx2');
      expect(LaunchMode.citra.wireName, 'citra');
      expect(LaunchMode.view.wireName, 'view');
      expect(LaunchMode.app.wireName, 'app');

      for (final mode in LaunchMode.values) {
        expect(launchModeFromName(mode.wireName), mode);
        expect(launchModeFromName(mode.name), mode);
      }
      // 旧版本把 Citra 系存成 gamepath，读回时应升级为 citra。
      expect(launchModeFromName('gamepath'), LaunchMode.citra);
    });

    test('游戏级覆盖只替换指定字段，其余沿用平台默认', () {
      const platform = EmulatorConfig(
        label: 'RetroArch (64 位)',
        packageName: 'com.retroarch.aarch64',
        activity: retroArchActivity,
        mode: LaunchMode.retroArch,
        core: 'mgba_libretro_android.so',
        args: 'CONFIGFILE=/sdcard/retroarch.cfg',
      );
      const coreOnly = GameEmulatorOverride(core: 'gambatte_libretro_android.so');
      final resolved = coreOnly.resolve(platform)!;
      expect(resolved.packageName, platform.packageName);
      expect(resolved.core, 'gambatte_libretro_android.so');
      expect(resolved.args, platform.args);

      // 没有平台默认时，只有核心覆盖无法独立构成配置。
      expect(const GameEmulatorOverride(core: 'x.so').resolve(null), isNull);

      const other = EmulatorConfig(
        label: 'Gambatte',
        packageName: 'com.example.gambatte',
        mode: LaunchMode.app,
      );
      final switched = const GameEmulatorOverride(
        emulator: other,
        args: 'FAST_FORWARD=true',
      ).resolve(platform)!;
      expect(switched.label, 'Gambatte');
      expect(switched.args, 'FAST_FORWARD=true');
      expect(switched.core, isNull);
    });

    test('游戏级覆盖的空判断与 JSON 往返', () {
      expect(const GameEmulatorOverride().isEmpty, isTrue);
      expect(const GameEmulatorOverride(core: '  ').isEmpty, isTrue);

      const override = GameEmulatorOverride(
        emulator: EmulatorConfig(
          label: 'DuckStation',
          packageName: 'com.github.stenzek.duckstation',
          mode: LaunchMode.view,
        ),
        core: null,
        args: 'A=1\nB=2',
      );
      expect(override.isEmpty, isFalse);
      final restored = GameEmulatorOverride.fromJson(override.toJson());
      expect(restored.emulator?.packageName, override.emulator?.packageName);
      expect(restored.core, isNull);
      expect(restored.args, override.args);
    });

    test('旧配置中的 ACTION_VIEW 升级为 AetherSX2 启动方式', () {
      const legacy = EmulatorConfig(
        label: 'AetherSX2',
        packageName: 'xyz.aethersx2.android',
        mode: LaunchMode.view,
      );
      final upgraded = upgradeLegacyConfig(legacy);
      expect(upgraded, isNotNull);
      expect(upgraded!.mode, LaunchMode.aetherSx2);
      expect(upgraded.packageName, legacy.packageName);

      // ARMSX2 曾被错误归入 AetherSX2 系，需要纠正回 ACTION_VIEW。
      const wrongArmsx2 = EmulatorConfig(
        label: 'ARMSX2',
        packageName: 'com.armsx2',
        mode: LaunchMode.aetherSx2,
      );
      expect(upgradeLegacyConfig(wrongArmsx2)?.mode, LaunchMode.view);
      // 「仅打开应用」是用户显式选择，迁移不能覆盖。
      const appOnly = EmulatorConfig(
        label: 'Azahar',
        packageName: 'org.azahar_emu.azahar',
        mode: LaunchMode.app,
      );
      expect(upgradeLegacyConfig(appOnly), isNull);

      const ppsspp = EmulatorConfig(
        label: 'PPSSPP',
        packageName: 'org.ppsspp.ppsspp',
        mode: LaunchMode.view,
      );
      expect(upgradeLegacyConfig(ppsspp), isNull);
    });
  });
}