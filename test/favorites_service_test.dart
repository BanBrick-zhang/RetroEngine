import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:savedeck_toolkit/models/library.dart';
import 'package:savedeck_toolkit/services/favorites_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PlatformLibrary buildPlatform() => PlatformLibrary(
        directory: '/lib/PSP',
        platform: 'PSP',
        games: <GameEntry>[
          GameEntry(name: '最终幻想', file: 'ff.iso', id: 'g1'),
          GameEntry(name: '怪物猎人', file: 'mh.iso' /* 无 id */),
        ],
      );

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('gameKeyOf 优先使用 UUID，缺失时回退平台与 ROM 路径', () {
    final platform = buildPlatform();
    expect(FavoritesService.gameKeyOf(platform, platform.games[0]), 'id:g1');
    expect(FavoritesService.gameKeyOf(platform, platform.games[1]),
        'rom:PSP/mh.iso');
  });

  test('切换收藏并持久化，监听者收到通知', () async {
    final service = FavoritesService.instance;
    final platform = buildPlatform();
    final key = FavoritesService.gameKeyOf(platform, platform.games[0]);

    var notified = 0;
    service.addListener(() => notified++);

    expect(service.isFavorite(key), isFalse);
    final added = await service.toggle(key);
    expect(added, isTrue);
    expect(service.isFavorite(key), isTrue);
    expect(notified, 1);

    // 持久化到 SharedPreferences。
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('favorite_games'), contains(key));

    // 再次点击取消收藏。
    final removed = await service.toggle(key);
    expect(removed, isFalse);
    expect(service.isFavorite(key), isFalse);
    expect(notified, 2);
    expect(prefs.getStringList('favorite_games'), isEmpty);

    service.removeListener(() {});
  });

  test('收藏写入偏好存储，键名与服务约定一致以便重启恢复', () async {
    final platform = buildPlatform();
    final key = FavoritesService.gameKeyOf(platform, platform.games[1]);

    await FavoritesService.instance.toggle(key);

    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList('favorite_games');
    expect(stored, <String>['rom:PSP/mh.iso']);
  });
}
