import 'package:flutter_test/flutter_test.dart';
import 'package:savedeck_toolkit/models/library.dart';
import 'package:savedeck_toolkit/services/background_scrape_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 后台搜刮队列：失败可追溯、可重试、可取消。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = BackgroundScrapeService.instance;

  setUp(() {
    // 空设置 = 没有配置 ScreenScraper 开发者凭据，任务会在发请求前失败，
    // 正好用来验证「失败原因被记录」而不是真的联网。
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() async {
    await _waitIdle(service);
    service.clear();
  });

  ScrapeJob job(String name) => ScrapeJob(
        platform: PlatformLibrary(directory: '/library/psx', platform: 'psx'),
        game: GameEntry(name: name, file: '$name.bin'),
      );

  test('未配置凭据时逐条失败并保留失败原因', () async {
    service.enqueue(<ScrapeJob>[job('恶魔城'), job('最终幻想')]);
    await _waitIdle(service);

    expect(service.tasks.length, 2);
    expect(service.failedCount, 2);
    expect(service.isRunning, isFalse);

    final status = service.status;
    expect(status.failed, 2);
    expect(status.running, isFalse);
    expect(
      status.statuses.values.every((value) => value.startsWith('失败')),
      isTrue,
    );
    // 失败原因写入任务，任务中心才能展示明细。
    expect(service.tasks.first.error, isNotNull);
    expect(service.tasks.first.error, contains('ScreenScraper'));
  });

  test('重试失败任务先退回排队态，再重新执行', () async {
    service.enqueue(<ScrapeJob>[job('A')]);
    await _waitIdle(service);
    expect(service.failedCount, 1);

    service.retryFailed();
    // 重试瞬间失败数归零（回到排队中），随后再次失败。
    expect(service.failedCount, 0);
    expect(service.isRunning, isTrue);

    await _waitIdle(service);
    expect(service.failedCount, 1);
  });

  test('取消会立刻清空排队中的任务', () async {
    service.enqueue(<ScrapeJob>[job('A'), job('B'), job('C')]);
    service.cancelAll();
    await _waitIdle(service);

    expect(service.isRunning, isFalse);
    expect(service.canceledCount, 3);
    expect(service.tasks.every((task) => !task.isRunning), isTrue);
    expect(
      service.tasks.every((task) => task.state == ScrapeTaskState.canceled),
      isTrue,
    );
  });

  test('清理只移除已结束的任务', () async {
    service.enqueue(<ScrapeJob>[job('A')]);
    await _waitIdle(service);
    expect(service.hasFinished, isTrue);

    service.clearFinished();
    expect(service.tasks, isEmpty);
    expect(service.status.total, 0);
  });
}

Future<void> _waitIdle(BackgroundScrapeService service) async {
  for (var i = 0; i < 300; i++) {
    if (!service.isRunning) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}