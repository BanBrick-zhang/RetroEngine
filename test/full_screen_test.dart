import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/system_service.dart';

/// 全屏：启动 / 回到前台时下发沉浸式系统栏设置，界面不再为状态栏让出顶部空间。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('进入全屏时下发 immersiveSticky 与透明系统栏样式', () async {
    final List<MethodCall> calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      calls.add(call);
      return null;
    });

    await SystemService.enterFullScreen();
    // 系统栏样式是由微任务异步下发的，等它跑完再断言。
    await Future<void>.delayed(Duration.zero);

    final MethodCall mode = calls.firstWhere(
      (MethodCall call) => call.method == 'SystemChrome.setEnabledSystemUIMode',
    );
    expect(mode.arguments, 'SystemUiMode.immersiveSticky');

    final MethodCall style = calls.firstWhere(
      (MethodCall call) =>
          call.method == 'SystemChrome.setSystemUIOverlayStyle',
    );
    final Map<Object?, Object?> args = style.arguments as Map<Object?, Object?>;
    // 系统栏透明 + 浅色图标：从屏幕边缘滑出系统栏时不破坏深色界面的观感。
    expect(args['statusBarColor'], 0);
    expect(args['systemNavigationBarColor'], 0);
    expect(args['statusBarIconBrightness'], 'Brightness.light');
    expect(args['systemNavigationBarIconBrightness'], 'Brightness.light');
  });
}
