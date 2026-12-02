import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/services/library_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retroengine_ctrl_test_');
    LibraryController.instance.clear();
  });

  tearDown(() {
    LibraryController.instance.clear();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  void writeRom(String platform, String file) {
    final dir = Directory(p.join(root.path, platform))
      ..createSync(recursive: true);
    File(p.join(dir.path, file)).writeAsStringSync('rom');
  }

  test('扫描发布不可变快照并递增 revision', () async {
    writeRom('GBA', 'Mario.gba');
    writeRom('GBA', 'Zelda.gba');

    final controller = LibraryController.instance;
    final before = controller.snapshot.revision;
    final snapshot = await controller.load(path: root.path);

    expect(snapshot.revision, greaterThan(before));
    expect(snapshot.rootPath, root.path);
    expect(snapshot.loading, isFalse);
    expect(snapshot.error, isNull);
    expect(snapshot.platformCount, 1);
    expect(snapshot.gameCount, 2);
    expect(snapshot.scannedDirs, 1);
    // 页面只能读，不能改：平台列表是不可变视图。
    expect(
      () => snapshot.platforms.add(snapshot.platforms.first),
      throwsUnsupportedError,
    );
  });

  test('按目录与 UUID / 文件名查游戏', () async {
    writeRom('GBA', 'Mario.gba');
    final controller = LibraryController.instance;
    final snapshot = await controller.load(path: root.path);
    final platform = snapshot.platforms.first;

    expect(snapshot.platformOf(platform.directory), same(platform));
    expect(snapshot.platformOf('不存在的目录'), isNull);

    final game = platform.games.first;
    expect(
      snapshot.gameOf(platform.directory, file: game.file),
      same(game),
    );
    expect(snapshot.gameOf(platform.directory, id: game.id), same(game));
    expect(snapshot.gameOf(platform.directory, file: 'Missing.gba'), isNull);
  });

  test('扫描失败后再次加载可以恢复（加载失败重试）', () async {
    writeRom('GBA', 'Mario.gba');
    final controller = LibraryController.instance;
    await controller.load(path: root.path);
    expect(controller.snapshot.platformCount, 1);

    // 模拟一次失败：清空快照后再用同一个目录重试。
    controller.clear();
    expect(controller.snapshot.platforms, isEmpty);
    expect(controller.snapshot.rootPath, isNull);

    final retried = await controller.load(path: root.path);
    expect(retried.platformCount, 1);
    expect(retried.error, isNull);
  });

  test('markChanged 只递增 revision，不重复扫描磁盘', () async {
    writeRom('GBA', 'Mario.gba');
    final controller = LibraryController.instance;
    final first = await controller.load(path: root.path);

    // 就地修改后通知：平台对象应保持同一实例，说明没有重新扫描。
    final platform = first.platforms.first;
    platform.games.first.name = '改名后的游戏';
    controller.markChanged();

    final second = controller.snapshot;
    expect(second.revision, greaterThan(first.revision));
    expect(second.platforms.first, same(platform));
    expect(second.platforms.first.games.first.name, '改名后的游戏');
  });

  test('未绑定目录时加载得到空快照且不保留旧根目录', () async {
    writeRom('GBA', 'Mario.gba');
    final controller = LibraryController.instance;
    await controller.load(path: root.path);
    expect(controller.snapshot.rootPath, isNotNull);

    final empty = await controller.load(path: '');
    expect(empty.platforms, isEmpty);
    expect(empty.rootPath, isNull);
    expect(empty.hasRoot, isFalse);
  });

  test('订阅方在每次发布时收到通知', () async {
    writeRom('GBA', 'Mario.gba');
    final controller = LibraryController.instance;
    var notified = 0;
    void listener() => notified++;
    controller.addListener(listener);
    addTearDown(() => controller.removeListener(listener));

    await controller.load(path: root.path);
    // 非静默加载会先发 loading 快照，再发结果快照。
    expect(notified, greaterThanOrEqualTo(2));

    notified = 0;
    controller.markChanged();
    expect(notified, 1);
  });

  test('快照 gameCount / allGames 覆盖全部平台', () async {
    writeRom('GBA', 'Mario.gba');
    writeRom('NES', 'Contra.nes');
    final snapshot = await LibraryController.instance.load(path: root.path);

    expect(snapshot.platformCount, 2);
    expect(snapshot.gameCount, 2);
    expect(snapshot.allGames.length, 2);
    expect(
      snapshot.allGames
          .map((item) => p.basename(item.$1.directory))
          .toSet(),
      <String>{'GBA', 'NES'},
    );
  });
}