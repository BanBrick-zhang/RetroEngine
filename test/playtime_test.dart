import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:savedeck_toolkit/data/emulator_catalog.dart';
import 'package:savedeck_toolkit/models/emulator.dart';
import 'package:savedeck_toolkit/models/library.dart';
import 'package:savedeck_toolkit/models/play_stats.dart';
import 'package:savedeck_toolkit/services/playtime_meter.dart';
import 'package:savedeck_toolkit/services/playtime_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 构造一个带可控墙钟的统计服务，并清空持久化存储。
  PlaytimeService buildService({required DateTime Function() clock}) {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    return PlaytimeService.test(clock: clock);
  }

  /// 模拟应用重启：保留持久化存储，只换一个新的服务实例。
  PlaytimeService restartService({required DateTime Function() clock}) {
    return PlaytimeService.test(clock: clock);
  }

  PlatformLibrary buildPlatform() => PlatformLibrary(
        directory: '/lib/PSP',
        platform: 'PSP',
        games: <GameEntry>[
          GameEntry(name: '最终幻想', file: 'ff.iso', id: 'g1'),
        ],
      );
  group('PlayTimeFormat', () {
    test('秒 / 分 / 小时的中文格式化', () {
      expect(PlayTimeFormat.format(0), '0 秒');
      expect(PlayTimeFormat.format(45), '45 秒');
      expect(PlayTimeFormat.format(120), '2 分钟');
      expect(PlayTimeFormat.format(95), '1 分钟 35 秒');
      expect(PlayTimeFormat.format(3600), '1 小时');
      expect(PlayTimeFormat.format(3900), '1 小时 5 分钟');
    });

    test('紧凑格式用于卡片角标', () {
      expect(PlayTimeFormat.compact(0), '0秒');
      expect(PlayTimeFormat.compact(45), '45秒');
      expect(PlayTimeFormat.compact(120), '2分');
      expect(PlayTimeFormat.compact(3900), '1时5分');
      expect(PlayTimeFormat.compact(3600), '1时');
    });

    test('最近游玩时间的友好标签', () {
      expect(PlayTimeFormat.lastPlayedLabel(null), '尚未游玩');
      final now = DateTime.now();
      expect(PlayTimeFormat.lastPlayedLabel(now), '今天游玩');
      expect(
          PlayTimeFormat.lastPlayedLabel(now.subtract(const Duration(days: 1))),
          '昨天游玩');
      expect(
          PlayTimeFormat.lastPlayedLabel(now.subtract(const Duration(days: 3))),
          '3 天前游玩');
    });
  });

  group('PlayStats', () {
    test('JSON 往返保留全部字段（含游戏名与平台）', () {
      const stats = PlayStats(
        playSeconds: 3600,
        playCount: 5,
        lastPlayed: '2026-01-01T10:00:00.000',
        gameName: '最终幻想',
        platform: 'PSP',
      );
      final restored = PlayStats.fromJson(stats.toJson());
      expect(restored.playSeconds, 3600);
      expect(restored.playCount, 5);
      expect(restored.lastPlayed, stats.lastPlayed);
      expect(restored.gameName, '最终幻想');
      expect(restored.platform, 'PSP');
      expect(restored.lastPlayedAt, DateTime.parse('2026-01-01T10:00:00.000'));
    });

    test('addSession 累加时长、次数并刷新展示名', () {
      const initial = PlayStats();
      final updated = initial.addSession(
        100,
        DateTime(2026, 1, 1),
        gameName: '马里奥',
        platform: 'FC',
      );
      expect(updated.playSeconds, 100);
      expect(updated.playCount, 1);
      expect(updated.gameName, '马里奥');
      expect(updated.platform, 'FC');

      final again = updated.addSession(50, DateTime(2026, 1, 2));
      expect(again.playSeconds, 150);
      expect(again.playCount, 2);
      // 未传新名字时保留旧名字。
      expect(again.gameName, '马里奥');
    });

    test('负数时长不累加，但仍计为一次启动', () {
      final updated = const PlayStats().addSession(-5, DateTime(2026, 1, 1));
      expect(updated.playSeconds, 0);
      expect(updated.playCount, 1);
    });
  });

  group('PlaytimeMeter', () {
    test('用可控时钟验证 start/pause/resume 的累计时长', () {
      var now = Duration.zero;
      final meter = PlaytimeMeter(clock: () => now);

      meter.start();
      now = const Duration(seconds: 10);
      expect(meter.isRunning, isTrue);

      meter.pause();
      now = const Duration(seconds: 30); // 暂停期间不计入。
      expect(meter.elapsed.inSeconds, 10);

      meter.resume();
      now = const Duration(seconds: 35);
      expect(meter.elapsed.inSeconds, 15);
    });

    test('takeUnreported 只返回新增的整秒数', () {
      var now = Duration.zero;
      final meter = PlaytimeMeter(clock: () => now);
      meter.start();
      now = const Duration(seconds: 5);
      expect(meter.takeUnreported(), 5);
      now = const Duration(seconds: 8);
      expect(meter.takeUnreported(), 3);
      expect(meter.takeUnreported(), 0);
    });

    test('以暂停状态 start 时不计时，resume 后才开始', () {
      var now = Duration.zero;
      final meter = PlaytimeMeter(clock: () => now);
      meter.start(paused: true);
      expect(meter.isRunning, isFalse);
      now = const Duration(seconds: 10);
      expect(meter.elapsed.inSeconds, 0);
      meter.resume();
      now = const Duration(seconds: 13);
      expect(meter.elapsed.inSeconds, 3);
    });
  });

  group('PlaytimeService 墙钟计时', () {
    test('退到后台再回前台期间仍按墙钟累计时长', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();
      final game = platform.games.first;
      final key = PlaytimeService.gameKeyOf(platform, game);

      await service.startSession(platform, game);
      // 模拟器在前台运行：本应用退后台、再回前台，期间过去 20 分钟。
      current = current.add(const Duration(minutes: 2));
      await service.onAppPaused();
      current = current.add(const Duration(minutes: 18));
      service.onAppResumed();
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playSeconds, 20 * 60);
      expect(stats.playCount, 1);
      expect(stats.gameName, '最终幻想');
      expect(stats.platform, 'PSP');
    });

    test('短于 5 秒的会话视为误启动，不计入时长但仍清空快照', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      current = current.add(const Duration(seconds: 3));
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playSeconds, 0);
      expect(stats.playCount, 0);
      final raw = await SharedPreferences.getInstance();
      expect(raw.getString('active_play_session'), isNull);
    });

    test('abandon 只清理会话不计入时长', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      current = current.add(const Duration(minutes: 10));
      await service.endSession(abandon: true);

      final stats = await service.statsFor(key);
      expect(stats.playSeconds, 0);
      expect(stats.playCount, 0);
    });

    test('进程被杀后按快照保存的秒数补登，不按墙钟跨度计算', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      var service = buildService(clock: () => current);
      final platform = buildPlatform();
      final game = platform.games.first;
      final key = PlaytimeService.gameKeyOf(platform, game);

      await service.startSession(platform, game);
      current = current.add(const Duration(minutes: 4));
      await service.onAppPaused(); // 落盘快照，saved_seconds = 240。

      // 模拟应用 / 模拟器被任务管理器杀死：很久以后才重新打开应用。
      // 重启不能清空持久化存储，否则快照会丢失。
      current = current.add(const Duration(hours: 5));
      service = restartService(clock: () => current);
      await service.recoverInterruptedSession();

      final stats = await service.statsFor(key);
      expect(stats.playSeconds, 4 * 60);
      expect(stats.playCount, 1);
      // 恢复后快照已被清空，再次恢复不会重复计入。
      await service.recoverInterruptedSession();
      final again = await service.statsFor(key);
      expect(again.playSeconds, 4 * 60);
      expect(again.playCount, 1);
    });

    test('单次会话时长受 8 小时上限约束，避免挂机虚高', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      current = current.add(const Duration(hours: 12));
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playSeconds, PlaytimeService.maxSessionSeconds);
    });

    test('批量读取统计：整库一次取回，未知游戏返回零值', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();
      final game = platform.games.first;
      final key = PlaytimeService.gameKeyOf(platform, game);

      await service.startSession(platform, game);
      current = current.add(const Duration(minutes: 5));
      await service.endSession();

      final batch = await service.statsForKeys(<String>[
        key,
        'id:missing',
        'rom:PSP/unknown.iso',
      ]);

      expect(batch.length, 3);
      expect(batch[key]!.playSeconds, 5 * 60);
      expect(batch[key]!.playCount, 1);
      // 无记录的键必须有零值占位，调用方无需再判空。
      expect(batch['id:missing']!.playSeconds, 0);
      expect(batch['id:missing']!.playCount, 0);
      expect(batch['rom:PSP/unknown.iso']!.playSeconds, 0);
      // 批量接口复用同一份内存缓存，不会重复读盘。
      expect(await service.statsFor(key), same(batch[key]));
    });
  });

  group('模拟器目录增强', () {
    test('候选区分 RetroArch 与独立模拟器类型', () {
      final psp = emulatorCandidates('PSP');
      final standalone =
          psp.where((c) => c.kind == EmulatorKind.standalone).toList();
      final retro =
          psp.where((c) => c.kind == EmulatorKind.retroArch).toList();
      expect(standalone, isNotEmpty);
      expect(retro, isNotEmpty);
      expect(standalone.first.isRetroArch, isFalse);
      expect(retro.first.isRetroArch, isTrue);
    });

    test('每个平台至多一个推荐项，且排在列表最前', () {
      for (final platform in <String>['PSP', 'PS2', 'GBA', 'PSX', '3DS']) {
        final candidates = emulatorCandidates(platform);
        final recommended =
            candidates.where((c) => c.recommended).toList();
        expect(recommended.length, 1, reason: platform);
        expect(candidates.first.recommended, isTrue, reason: platform);
      }
    });

    test('无独立模拟器的平台由 RetroArch 64 位作为推荐项', () {
      // FC 有独立模拟器 NES.emu，推荐项是独立模拟器。
      final fc = emulatorCandidates('FC');
      expect(fc.first.kind, EmulatorKind.standalone);

      // NeoGeo 只有 RetroArch 核心，推荐项应为 64 位 RetroArch。
      final neo = emulatorCandidates('NeoGeo');
      expect(neo.first.kind, EmulatorKind.retroArch);
      expect(neo.first.packageName, 'com.retroarch.aarch64');
      expect(neo.first.recommended, isTrue);
    });

    test('defaultCoreFor 返回核心列表首项，未知平台返回 null', () {
      expect(defaultCoreFor('GBA'), 'mgba_libretro_android.so');
      expect(defaultCoreFor('未知平台'), isNull);
      expect(coresFor('GBA').first, defaultCoreFor('GBA'));
    });

    test('RetroArch 候选携带默认核心与启动 Activity', () {
      final gba = emulatorCandidates('GBA')
          .firstWhere((c) => c.kind == EmulatorKind.retroArch);
      expect(gba.core, defaultCoreFor('GBA'));
      expect(gba.activity, retroArchActivity);
      expect(gba.mode, LaunchMode.retroArch);
    });
  });
}
