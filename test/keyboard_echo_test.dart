import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/theme.dart';
import 'package:retroengine/widgets/keyboard_echo.dart';

/// 「键盘回声条」：输入法弹出时把当前正在编辑的文本镜像到屏幕最上方，
/// 解决输入框被输入法挡住、看不到正在输入/删除什么的问题。
void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      theme: AppTheme.theme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.dark,
      builder: (context, navigator) =>
          KeyboardEchoHost(child: navigator ?? const SizedBox.shrink()),
      home: child,
    );
  }

  Finder barFinder() => find.byKey(const ValueKey('keyboard-echo-bar'));

  /// 回声条里显示的纯文本（去掉光标竖线）。
  ///
  /// 图标本身也是 RichText，用「光标竖线」这个回声文本独有的标记来定位。
  String echoedText(WidgetTester tester) {
    final Iterable<RichText> texts = tester.widgetList<RichText>(
      find.descendant(of: barFinder(), matching: find.byType(RichText)),
    );
    for (final rich in texts) {
      final plain = rich.text.toPlainText();
      if (plain.contains('\u258F')) return plain.replaceAll('\u258F', '');
    }
    fail('回声条里没有找到带光标的文本');
  }

  testWidgets('键盘弹出时在顶部镜像输入内容，收起后消失', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      wrap(
        const Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.only(bottom: 40),
              child: TextField(autofocus: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 没有输入法弹出（viewInsets 为 0）时不显示。
    expect(barFinder(), findsNothing);

    // 模拟输入法弹出 300px。
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();

    expect(barFinder(), findsOneWidget);
    expect(find.text('正在输入…'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '马里奥赛车');
    await tester.pump();

    expect(echoedText(tester), '马里奥赛车');

    // 删除字符后回声同步更新。
    await tester.enterText(find.byType(TextField), '马里奥');
    await tester.pump();
    expect(echoedText(tester), '马里奥');

    // 收起键盘后回声条消失。
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(barFinder(), findsNothing);
  });

  testWidgets('密码框不做镜像，避免明文泄露', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      wrap(
        const Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.only(bottom: 40),
              child: TextField(autofocus: true, obscureText: true),
            ),
          ),
        ),
      ),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'secret');
    await tester.pump();

    expect(barFinder(), findsNothing);
  });
}
