import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/dual_screen_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 双屏桥接服务：没有原生实现（桌面 / 测试环境）时必须安全降级，
/// 并且能按偏好重新应用开关状态（备份导入、恢复默认都会走这条路）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'dual_screen_enabled': true,
    });
  });

  test('无原生实现时降级为单屏，且按偏好重新应用开关', () async {
    final service = DualScreenService.instance;
    await service.load();

    // 偏好里是开启的，但拿不到原生屏幕信息 → 视为只有主屏。
    expect(service.enabled.value, isTrue);
    expect(service.displayCount.value, 1);
    expect(service.hasSecondaryDisplay, isFalse);
    expect(service.active.value, isFalse, reason: '没有副屏时不应处于展示状态');

    // 模拟备份导入把开关改成关闭：reload 后立即生效。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'dual_screen_enabled': false,
    });
    await service.reload();
    expect(service.enabled.value, isFalse);
    expect(service.active.value, isFalse);
  });

  test('副屏窗口建不起来时保留原因，建起来后才算激活', () async {
    const channel = MethodChannel('com.retroengine.app/dual_screen');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final showArguments = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'displayCount':
          return 2;
        case 'diagnose':
          // 主屏 + 两块副屏候选：只有 usable 的那块应当被显式传给原生。
          return <String, Object?>{
            'count': 3,
            'displays': <Object?>[
              <String, Object?>{'id': 0, 'name': '主屏', 'usable': true},
              <String, Object?>{
                'id': 5,
                'name': '镜像屏',
                'usable': false,
                'mirror': true,
              },
              <String, Object?>{'id': 7, 'name': '副屏', 'usable': true},
            ],
          };
        case 'show':
          showArguments.add(call.arguments);
          return <String, Object?>{
            'ok': false,
            'reason': 'mirror_display',
            'message': '该副屏当前是主屏的镜像显示，无法显示独立内容',
            'count': 3,
          };
        case 'hide':
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });

    final service = DualScreenService.instance;
    await service.setEnabled(false);
    await service.setEnabled(true);

    expect(service.displayCount.value, 3);
    expect(service.active.value, isFalse, reason: '窗口没显示出来就不算激活');
    expect(service.error.value, contains('镜像'));
    final arguments = showArguments.last as Map<Object?, Object?>;
    expect(arguments['displayId'], 7, reason: '应挑出 usable 的副屏，镜像屏不能传给原生');

    // 副屏真的展示成功后：清空错误并按激活处理。
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'displayCount':
          return 2;
        case 'show':
          return <String, Object?>{'ok': true, 'count': 2};
        case 'hide':
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });

    await service.setEnabled(false);
    await service.setEnabled(true);

    expect(service.active.value, isTrue);
    expect(service.error.value, isNull);
  });

  test('主屏退到后台时收起副屏，且重复调用幂等', () async {
    const channel = MethodChannel('com.retroengine.app/dual_screen');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    var suspendCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'displayCount':
          return 2;
        case 'show':
          return <String, Object?>{'ok': true, 'count': 2};
        case 'hide':
          return <String, Object?>{'ok': true};
        case 'suspend':
          suspendCalls++;
          return null;
        default:
          return null;
      }
    });

    final service = DualScreenService.instance;
    await service.setEnabled(false);
    await service.setEnabled(true);
    expect(service.active.value, isTrue, reason: '副屏应先处于展示状态');

    // 退到后台：向原生发 suspend，把副屏收回到系统桌面，本屏不再算激活。
    await service.suspendForBackground();
    expect(suspendCalls, 1);
    expect(service.active.value, isFalse, reason: '收起后不应再算展示中');

    // 幂等：模拟器挂起 + 随后主屏进后台会先后各调一次，只应真正挂起一次。
    await service.suspendForBackground();
    await service.suspendForGame();
    expect(suspendCalls, 1, reason: '已挂起时不应重复 finish 副屏 Activity');

    await service.setEnabled(false);
  });

  test('面板内容按类型编码，非法输入退回待机或空', () {
    expect(SecondaryPanel.decode(''), isNull, reason: '空输入返回 null');
    expect(SecondaryPanel.decode('not json'), isNull);

    final panel = SecondaryPanel.decode('{"kind":"unknown"}');
    expect(panel, isNotNull);
    expect(panel!.kind, SecondaryPanelKind.idle);
  });
}
