import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:retroengine/data/emulator_catalog.dart';
import 'package:retroengine/models/emulator.dart';
import 'package:retroengine/models/library.dart';
import 'package:retroengine/models/play_stats.dart';
import 'package:retroengine/services/playtime_meter.dart';
import 'package:retroengine/services/playtime_service.dart';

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

    test('分设备记录各自累计，总量为各设备之和', () {
      final first = const PlayStats().addSession(
        100,
        DateTime(2026, 1, 1),
        deviceId: 'device-a',
      );
      final second = first.addSession(
        50,
        DateTime(2026, 1, 2),
        deviceId: 'device-b',
      );
      expect(second.playSeconds, 150);
      expect(second.playCount, 2);
      expect(second.secondsOf('device-a'), 100);
      expect(second.secondsOf('device-b'), 50);
    });

    test('跨设备合并求和，而不是对总量取最大值', () {
      // A 设备玩了 10 小时，B 设备独立玩了 5 小时。
      final local = const PlayStats().addSession(
        10 * 3600,
        DateTime(2026, 1, 1),
        deviceId: 'device-a',
      );
      final remote = const PlayStats().addSession(
        5 * 3600,
        DateTime(2026, 1, 2),
        deviceId: 'device-b',
      );

      final merged = local.mergeWith(remote);
      expect(merged.playSeconds, 15 * 3600);
      expect(merged.playCount, 2);
      expect(merged.secondsOf('device-a'), 10 * 3600);
      expect(merged.secondsOf('device-b'), 5 * 3600);

      // 幂等：重复合并同一份数据不会把时长翻倍。
      expect(merged.mergeWith(remote).playSeconds, 15 * 3600);
    });

    test('旧版无设备明细的数据迁移为 legacy 记录', () {
      final legacy = PlayStats.fromJson(<String, dynamic>{
        'play_seconds': 600,
        'play_count': 3,
        'game_name': '旧游戏',
      });
      expect(legacy.deviceBreakdown.keys, <String>[legacyDeviceId]);
      expect(legacy.hasLegacyData, isTrue);

      final updated = legacy.addSession(
        60,
        DateTime(2026, 1, 1),
        deviceId: 'device-new',
      );
      expect(updated.playSeconds, 660);
      expect(updated.playCount, 4);
      expect(updated.secondsOf(legacyDeviceId), 600);
      expect(updated.secondsOf('device-new'), 60);
    });

    test('移除设备只扣减其自身贡献的时长', () {
      final stats = const PlayStats()
          .addSession(100, DateTime(2026, 1, 1), deviceId: 'a')
          .addSession(40, DateTime(2026, 1, 2), deviceId: 'b');
      final withoutB = stats.withoutDevice('b');
      expect(withoutB.playSeconds, 100);
      expect(withoutB.playCount, 1);
      expect(withoutB.deviceBreakdown.keys, <String>['a']);
      // 不存在的设备不影响原值。
      expect(withoutB.withoutDevice('missing').playSeconds, 100);
    });

    test('毫秒精度：多次短会话不再被整秒截断', () {
      final stats = const PlayStats()
          .addSessionMs(700, DateTime(2026, 1, 1), deviceId: 'a')
          .addSessionMs(700, DateTime(2026, 1, 2), deviceId: 'a');
      expect(stats.playMs, 1400);
      expect(stats.playSeconds, 1);
      expect(stats.perDevice['a']!.ms, 1400);
      expect(stats.playCount, 2);
      // 旧接口按秒写入仍然可用。
      final legacyApi = const PlayStats().addSession(2, DateTime(2026, 1, 1));
      expect(legacyApi.playMs, 2000);
    });

    test('旧版 per_device 只有秒时按毫秒迁移，新数据同时写 play_ms', () {
      final legacy = PlayStats.fromJson(<String, dynamic>{
        'play_seconds': 42,
        'per_device': <String, dynamic>{
          'a': <String, dynamic>{'seconds': 30, 'count': 2},
          'b': <String, dynamic>{'seconds': 12, 'count': 1},
        },
      });
      expect(legacy.playMs, 42000);
      expect(legacy.msOf('a'), 30000);
      expect(legacy.playSeconds, 42);

      final json = legacy.toJson();
      expect(json['play_ms'], 42000);
      expect(json['play_seconds'], 42);
      final devices = json['per_device'] as Map<String, dynamic>;
      expect((devices['a'] as Map<String, dynamic>)['ms'], 30000);
    });

    test('带设备明细的 JSON 往返保留归属', () {
      final stats = const PlayStats()
          .addSession(120, DateTime(2026, 1, 1), deviceId: 'a')
          .addSession(30, DateTime(2026, 1, 2), deviceId: 'b');
      final restored = PlayStats.fromJson(stats.toJson());
      expect(restored.playSeconds, 150);
      expect(restored.playCount, 2);
      expect(restored.secondsOf('a'), 120);
      expect(restored.countOf('b'), 1);
      expect(restored.playSeconds, stats.playSeconds);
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

    test('墙钟回拨时按单调时钟计时，不丢已游玩时长', () async {
      var wall = DateTime(2026, 1, 1, 12, 0, 0);
      var elapsed = 0;
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = PlaytimeService.test(
        clock: () => wall,
        monotonic: () => elapsed,
      );
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      elapsed = 20 * 60 * 1000;
      // 用户手动把系统时间回拨 2 小时：墙钟差值为负，旧实现会直接丢时长。
      wall = wall.subtract(const Duration(hours: 2));
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playMs, 20 * 60 * 1000);
      expect(stats.playSeconds, 20 * 60);
      expect(stats.playCount, 1);
    });

    test('墙钟向前跳变（NTP 校时）不会虚增时长', () async {
      var wall = DateTime(2026, 1, 1, 12, 0, 0);
      var elapsed = 0;
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = PlaytimeService.test(
        clock: () => wall,
        monotonic: () => elapsed,
      );
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      elapsed = 90 * 1000;
      wall = wall.add(const Duration(hours: 3));
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playMs, 90 * 1000);
    });

    test('恢复会话时最近游玩时间为「开始时间 + 已游玩时长」', () async {
      final started = DateTime(2026, 1, 1, 10, 0, 0);
      const key = 'id:g1';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'active_play_session': jsonEncode(<String, dynamic>{
          'version': 2,
          'game_key': key,
          'platform': 'PSP',
          'game_name': '最终幻想',
          'started_at': started.toIso8601String(),
          'start_wall_ms': started.millisecondsSinceEpoch,
          'saved_ms': 240000,
          'saved_seconds': 240,
        }),
      });
      // 恢复时刻远晚于游玩结束：lastPlayed 不应被写成「现在」。
      final service = PlaytimeService.test(
        clock: () => DateTime(2026, 1, 1, 18, 0, 0),
      );

      await service.recoverInterruptedSession();

      final stats = await service.statsFor(key);
      expect(stats.playMs, 240000);
      expect(
        stats.lastPlayedAt,
        started.add(const Duration(milliseconds: 240000)),
      );
    });

    test('恢复会话优先使用最后一次落盘的墙钟时刻作为最近游玩时间', () async {
      final started = DateTime(2026, 1, 1, 22, 0, 0);
      // 快照最后一次落盘在 22:12，之后进程被杀，第二天才重新打开应用。
      final lastPersist = started.add(const Duration(minutes: 12));
      const key = 'id:g1';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'active_play_session': jsonEncode(<String, dynamic>{
          'version': 2,
          'game_key': key,
          'platform': 'PSP',
          'game_name': '最终幻想',
          'started_at': started.toIso8601String(),
          'start_wall_ms': started.millisecondsSinceEpoch,
          'saved_ms': 12 * 60 * 1000,
          'saved_wall_ms': lastPersist.millisecondsSinceEpoch,
        }),
      });
      final service = PlaytimeService.test(
        clock: () => DateTime(2026, 1, 2, 9, 0, 0),
      );

      await service.recoverInterruptedSession();

      final stats = await service.statsFor(key);
      expect(stats.playMs, 12 * 60 * 1000);
      expect(stats.lastPlayedAt, lastPersist);
      // 时间线不能落到第二天重新打开应用的时刻。
      expect(stats.lastPlayedAt!.day, 1);
    });

    test('逐日活动按天记录游戏时长，供生涯页图表使用', () async {
      var current = DateTime(2026, 1, 1, 23, 50, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();
      final game = platform.games.first;
      final key = PlaytimeService.gameKeyOf(platform, game);

      await service.startSession(platform, game);
      current = current.add(const Duration(minutes: 5));
      await service.endSession();

      final daily = await service.dailyActivity();
      expect(daily['2026-01-01'], <String, int>{key: 5 * 60 * 1000});

      // 同一天再玩一次会累加到同一个桶里。
      await service.startSession(platform, game);
      current = current.add(const Duration(minutes: 2));
      await service.endSession();
      final again = await service.dailyActivity();
      expect(again['2026-01-01']![key], 7 * 60 * 1000);
    });

    test('平台分布按累计时长聚合，且排除零时长记录', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      final service = buildService(clock: () => current);
      final platform = buildPlatform();

      await service.startSession(platform, platform.games.first);
      current = current.add(const Duration(minutes: 3));
      await service.endSession();

      final totals = await service.platformTotals();
      expect(totals, <String, int>{'PSP': 3 * 60});
    });

    test('设置里的最短计入时长对会话生效', () async {
      var current = DateTime(2026, 1, 1, 10, 0, 0);
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playtime_min_session_seconds': 10,
      });
      final service = PlaytimeService.test(clock: () => current);
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      expect(service.minSessionMs, 10000);
      current = current.add(const Duration(seconds: 8));
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playCount, 0);
      expect(stats.playMs, 0);
    });

    test('设置里的单次上限对会话生效', () async {
      var elapsed = 0;
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playtime_max_session_minutes': 120,
      });
      final service = PlaytimeService.test(
        clock: () => DateTime(2026, 1, 1, 10, 0, 0),
        monotonic: () => elapsed,
      );
      final platform = buildPlatform();
      final key = PlaytimeService.gameKeyOf(platform, platform.games.first);

      await service.startSession(platform, platform.games.first);
      expect(service.maxSessionMs, 2 * 60 * 60 * 1000);
      elapsed = 10 * 60 * 60 * 1000; // 挂机 10 小时
      await service.endSession();

      final stats = await service.statsFor(key);
      expect(stats.playMs, 2 * 60 * 60 * 1000);
    });

    test('导入云端统计时跳过已移除设备的归属', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'profile_forgotten_devices': <String>['device-x'],
      });
      final service = PlaytimeService.test(
        clock: () => DateTime(2026, 1, 1),
      );
      final incoming = const PlayStats()
          .addSession(100, DateTime(2026, 1, 1), deviceId: 'device-x')
          .addSession(60, DateTime(2026, 1, 1), deviceId: 'device-y');

      await service.importStats(<String, dynamic>{'psp/ff': incoming.toJson()});

      final loaded = await service.statsFor('psp/ff');
      expect(loaded.playSeconds, 60);
      expect(loaded.playCount, 1);
      expect(loaded.secondsOf('device-x'), 0);
      expect(loaded.secondsOf('device-y'), 60);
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
