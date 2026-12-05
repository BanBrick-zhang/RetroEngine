import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/services/dual_screen_service.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/secondary/secondary_display_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 副屏渲染界面：四种内容都要能在两种屏幕比例下正常显示。
///
/// 副屏跑在独立引擎里，这里直接把它当普通 Widget 渲染，覆盖布局回归。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpPanel(
    WidgetTester tester,
    SecondaryPanel? panel, {
    Size size = const Size(800, 480),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: SecondaryDisplayView(panel: panel),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
  }

  const panels = <SecondaryPanel>[
    SecondaryPanel.idle(),
    SecondaryPanel.gameBrief(
      title: 'Super Mario Advance',
      subtitle: 'Nintendo · 2001-03-21',
      body: '经典平台跳跃游戏的重制版，包含四个可选角色。',
      facts: <String>['动作', 'GBA', '已游玩 1 小时'],
    ),
    SecondaryPanel.gameMedia(
      title: 'Super Mario Advance',
      subtitle: 'Nintendo',
      media: <SecondaryMediaItem>[
        SecondaryMediaItem(label: '封面', path: '/nonexistent/box.png'),
        SecondaryMediaItem(label: '标题', path: '/nonexistent/title.png'),
      ],
    ),
    SecondaryPanel.settingsDetail(
      title: '主题模式',
      subtitle: '深色',
      body: '在主屏展开该项可调整主题模式与强调色。',
      facts: <String>['跟随系统', '浅色', '深色'],
    ),
  ];

  testWidgets('四种内容在横屏 / 竖屏下都能渲染', (tester) async {
    for (final size in <Size>[const Size(800, 480), const Size(480, 800)]) {
      for (final panel in panels) {
        await pumpPanel(tester, panel, size: size);
        expect(tester.takeException(), isNull, reason: '${panel.kind} @ $size');
      }
    }
  });

  testWidgets('待机界面提示副屏已连接', (tester) async {
    await pumpPanel(tester, null);
    expect(find.text('副屏已连接'), findsOneWidget);
  });

  testWidgets('设置项内容随面板切换', (tester) async {
    await pumpPanel(tester, panels[3]);
    expect(find.text('主题模式'), findsOneWidget);
    expect(find.text('深色'), findsWidgets);
    expect(find.textContaining('强调色'), findsOneWidget);
  });

  test('面板 JSON 往返后内容一致（主副屏靠它通信）', () {
    for (final panel in panels) {
      final decoded = SecondaryPanel.decode(panel.encode());
      expect(decoded, isNotNull);
      expect(decoded!.kind, panel.kind);
      expect(decoded.title, panel.title);
      expect(decoded.subtitle, panel.subtitle);
      expect(decoded.body, panel.body);
      expect(decoded.facts, panel.facts);
      expect(decoded.media.length, panel.media.length);
      if (panel.media.isNotEmpty) {
        expect(decoded.media.first.path, panel.media.first.path);
        expect(decoded.media.first.isVideo, panel.media.first.isVideo);
      }
    }
  });
}
