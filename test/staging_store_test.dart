import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/services/preferences_service.dart';
import 'package:retroengine/services/staging_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;

  setUp(() async {
    docsDir = await Directory.systemTemp.createTemp('staging_test');
    // path_provider 在测试环境走 MethodChannel，这里统一返回临时目录。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => docsDir.path,
        );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 默认开启持久化。
    await PreferencesService.setStagingPersist(true);
    await StagingStore.clear();
  });

  tearDown(() async {
    if (await docsDir.exists()) await docsDir.delete(recursive: true);
  });

  ScrapeCandidate buildCandidate(String name) => ScrapeCandidate(
    gameId: '12345',
    name: name,
    description: '简介',
    developer: '开发商',
    releaseDate: '2020-01-01',
    resources: <String, ScrapeMedia>{
      'video': const ScrapeMedia(
        url: 'https://x/v.mp4',
        format: 'mp4',
        type: 'video',
      ),
    },
  );

  test('暂存按 uuid 落盘，重启（清缓存）后仍可加载', () async {
    await StagingStore.save('g1', buildCandidate('最终幻想'));

    final file = File(p.join(docsDir.path, 'scrape_staging.json'));
    expect(await file.exists(), isTrue);

    // 模拟冷启动：清内存缓存后从磁盘重新加载。
    await StagingStore.clear();
    await file.writeAsString(
      const JsonEncoder().convert(<String, dynamic>{
        'version': 1,
        'entries': <String, dynamic>{'g1': buildCandidate('最终幻想').toJson()},
      }),
    );
    final loaded = await StagingStore.loadAll();
    expect(loaded['g1']?.name, '最终幻想');
    expect(loaded['g1']?.developer, '开发商');
    expect(loaded['g1']?.resources['video']?.url, 'https://x/v.mp4');
  });

  test('关闭持久化开关后不再写盘', () async {
    await PreferencesService.setStagingPersist(false);
    await StagingStore.save('g1', buildCandidate('怪物猎人'));
    final file = File(p.join(docsDir.path, 'scrape_staging.json'));
    expect(await file.exists(), isFalse);
  });

  test('一键清空删除磁盘文件并递增变化计数', () async {
    await StagingStore.save('g1', buildCandidate('战神'));
    final file = File(p.join(docsDir.path, 'scrape_staging.json'));
    expect(await file.exists(), isTrue);

    final revisionBefore = StagingStore.revision.value;
    await StagingStore.clear();
    expect(await file.exists(), isFalse);
    expect((await StagingStore.loadAll()).isEmpty, isTrue);
    expect(StagingStore.revision.value, greaterThan(revisionBefore));
  });
}
