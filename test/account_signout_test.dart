import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/account_service.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 账号退出只应清理账号自身的凭据，不能牵动云存档配置与已同步数据。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('退出账号清空账号信息，但保留 WebDAV 与云存档数据', () async {
    await PreferencesService.setAccountUsername('player');
    await PreferencesService.setAccountLastBackupMs(1700000000000);
    await PreferencesService.setWebdavUrl('https://dav.example.com/dav');
    await PreferencesService.setWebdavUsername('player');
    await PreferencesService.setWebdavRoot('RetroEngine');
    await PreferencesService.setCloudSaveBindings('{"GBA":[["saves","/sdcard/saves"]]}');
    await PreferencesService.setCloudSaveSnapshots('{"saves":{}}');

    await AccountService.signOut();

    expect(await PreferencesService.accountUsername, isNull);
    expect(await PreferencesService.accountLastBackupMs, isNull);

    // 云存档依赖的 WebDAV 配置与绑定关系必须原样保留。
    expect(await PreferencesService.webdavUrl, 'https://dav.example.com/dav');
    expect(await PreferencesService.webdavUsername, 'player');
    expect(await PreferencesService.webdavRoot, 'RetroEngine');
    expect(await PreferencesService.cloudSaveBindings, isNotNull);
    expect(await PreferencesService.cloudSaveSnapshots, isNotNull);
  });

  test('退出账号不影响库路径、收藏与本地设置', () async {
    await PreferencesService.setAccountUsername('player');
    await PreferencesService.setLibraryPath('/sdcard/RetroEngine');
    await PreferencesService.setFavorites(<String>['gba:Mario', 'fc:Contra']);
    await PreferencesService.setThemeMode('dark');
    await PreferencesService.setMotionLevel('balanced');

    await AccountService.signOut();

    expect(await PreferencesService.libraryPath, '/sdcard/RetroEngine');
    expect(await PreferencesService.favorites, <String>['gba:Mario', 'fc:Contra']);
    expect(await PreferencesService.themeMode, 'dark');
    expect(await PreferencesService.motionLevel, 'balanced');
  });

  test('未登录时退出账号是幂等的不抛错', () async {
    await AccountService.signOut();
    await AccountService.signOut();
    expect(await PreferencesService.accountUsername, isNull);
  });
}