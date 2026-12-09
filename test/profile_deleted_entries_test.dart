import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/emulator.dart';
import 'package:retroengine/models/profile_sync.dart';
import 'package:retroengine/services/emulator_service.dart';
import 'package:retroengine/services/game_emulator_service.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:retroengine/services/profile_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 清除平台默认模拟器后，云端合并不能把旧值带回来。
///
/// 合并是「两端独有 key 都保留」的并集，删除本身不留痕迹就会被复活，
/// 因此删除要写墓碑，合并要读墓碑。
ProfilePayload _payload({
  required int updatedAtMs,
  Map<String, dynamic> emulators = const <String, dynamic>{},
  Map<String, dynamic> gameOverrides = const <String, dynamic>{},
}) =>
    ProfilePayload(
      deviceId: 'remote',
      deviceName: '另一台',
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
      favorites: const <String>[],
      categories: const CategoryPrefs(),
      ui: const UiPrefs(),
      emulators: emulators,
      gameOverrides: gameOverrides,
      playStats: const <String, dynamic>{},
    );

const _gbaConfig = EmulatorConfig(
  label: 'RetroArch',
  packageName: 'com.retroarch',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('删除墓碑存储', () {
    test('写入、读取、撤销、过期清理', () async {
      await PreferencesService.markProfileEntryDeleted('emulators', 'GBA');
      var tombstones = await PreferencesService.profileDeletedEntries;
      expect(tombstones.containsKey('emulators|GBA'), isTrue);

      await PreferencesService.clearProfileEntryDeleted('emulators', 'GBA');
      tombstones = await PreferencesService.profileDeletedEntries;
      expect(tombstones, isEmpty);

      await PreferencesService.markProfileEntryDeleted('emulators', 'NDS');
      await PreferencesService.pruneProfileDeletedEntries(Duration.zero);
      tombstones = await PreferencesService.profileDeletedEntries;
      expect(tombstones, isEmpty);
    });

    test('空键不落盘，避免无意义记录', () async {
      await PreferencesService.markProfileEntryDeleted('emulators', '');
      expect(await PreferencesService.profileDeletedEntries, isEmpty);
    });
  });

  group('清除默认模拟器', () {
    test('清除平台配置会写墓碑，重新设置会销掉', () async {
      final service = EmulatorService.instance;
      await service.saveConfig('GBA', _gbaConfig);
      expect(await PreferencesService.profileDeletedEntries, isEmpty);

      await service.saveConfig('GBA', null);
      expect(
        (await PreferencesService.profileDeletedEntries)
            .containsKey('emulators|GBA'),
        isTrue,
      );

      await service.saveConfig('GBA', _gbaConfig);
      expect(await PreferencesService.profileDeletedEntries, isEmpty);
    });

    test('清除一个本来就没配过的平台不会留下墓碑', () async {
      await EmulatorService.instance.saveConfig('3DO', null);
      expect(await PreferencesService.profileDeletedEntries, isEmpty);
    });

    test('清除按游戏覆盖同样留墓碑', () async {
      final service = GameEmulatorService.instance;
      await service.save(
        'gba/game',
        const GameEmulatorOverride(core: 'mgba.so'),
      );
      await service.save('gba/game', null);
      expect(
        (await PreferencesService.profileDeletedEntries)
            .containsKey('gameOverrides|gba/game'),
        isTrue,
      );
    });
  });

  group('合并尊重删除', () {
    test('本端胜出时，云端残留的旧条目被剔掉', () async {
      await PreferencesService.markProfileEntryDeleted('emulators', 'GBA');
      final tombstones = await PreferencesService.profileDeletedEntries;
      final deletedAt = tombstones['emulators|GBA']!;

      final merged = await ProfileSyncService.instance.mergeForTest(
        _payload(updatedAtMs: deletedAt + 5000),
        _payload(
          updatedAtMs: deletedAt - 5000,
          emulators: <String, dynamic>{'GBA': _gbaConfig, 'NDS': _gbaConfig},
        ),
        <SyncScope>{SyncScope.emulators},
        localWins: true,
      );

      expect(merged.emulators.containsKey('GBA'), isFalse,
          reason: '删除过的平台不应被云端旧值复活');
      expect(merged.emulators.containsKey('NDS'), isTrue,
          reason: '云端独有的其它条目仍要保留');
    });

    test('云端在删除之后又设过，则保留云端值并销掉墓碑', () async {
      await PreferencesService.markProfileEntryDeleted('emulators', 'GBA');
      final tombstones = await PreferencesService.profileDeletedEntries;
      final deletedAt = tombstones['emulators|GBA']!;

      final merged = await ProfileSyncService.instance.mergeForTest(
        _payload(updatedAtMs: deletedAt),
        _payload(
          updatedAtMs: deletedAt + 60000,
          emulators: <String, dynamic>{'GBA': _gbaConfig},
        ),
        <SyncScope>{SyncScope.emulators},
        localWins: true,
      );

      expect(merged.emulators.containsKey('GBA'), isTrue);
      expect(await PreferencesService.profileDeletedEntries, isEmpty);
    });

    test('本端落败说明用户选了云端，删除意愿作废', () async {
      await PreferencesService.markProfileEntryDeleted('emulators', 'GBA');
      final tombstones = await PreferencesService.profileDeletedEntries;
      final deletedAt = tombstones['emulators|GBA']!;

      final merged = await ProfileSyncService.instance.mergeForTest(
        _payload(updatedAtMs: deletedAt + 5000),
        _payload(
          updatedAtMs: deletedAt + 10000,
          emulators: <String, dynamic>{'GBA': _gbaConfig},
        ),
        <SyncScope>{SyncScope.emulators},
        localWins: false,
      );

      expect(merged.emulators.containsKey('GBA'), isTrue);
      expect(await PreferencesService.profileDeletedEntries, isEmpty);
    });

    test('按游戏覆盖的删除也会被尊重', () async {
      await PreferencesService.markProfileEntryDeleted('gameOverrides', 'gba/x');
      final tombstones = await PreferencesService.profileDeletedEntries;
      final deletedAt = tombstones['gameOverrides|gba/x']!;

      final merged = await ProfileSyncService.instance.mergeForTest(
        _payload(updatedAtMs: deletedAt + 5000),
        _payload(
          updatedAtMs: deletedAt - 5000,
          gameOverrides: <String, dynamic>{
            'gba/x': <String, dynamic>{'core': 'mgba.so'},
            'gba/y': <String, dynamic>{'core': 'vba.so'},
          },
        ),
        <SyncScope>{SyncScope.gameOverrides},
        localWins: true,
      );

      expect(merged.gameOverrides.containsKey('gba/x'), isFalse);
      expect(merged.gameOverrides.containsKey('gba/y'), isTrue);
    });
  });
}
