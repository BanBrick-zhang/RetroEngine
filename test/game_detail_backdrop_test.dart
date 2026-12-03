import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:retroengine/models/library.dart';
import 'package:retroengine/screens/game_detail_screen.dart';
import 'package:retroengine/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 详情页同人图铺底：必须铺满整屏（含状态栏区域），且可以由设置关闭。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late PlatformLibrary platform;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('retroengine_detail_bg_');
    final dir = Directory(p.join(root.path, 'GBA'))..createSync();
    File(p.join(dir.path, 'Mario.gba')).writeAsStringSync('rom');
    // 内容不要求是真实图片：解码失败会走 errorBuilder，
    // 这里只验证铺底层的位置与开关行为。
    File(p.join(dir.path, 'fanart.png')).writeAsStringSync('fanart');
    platform = PlatformLibrary(
      directory: dir.path,
      platform: 'GBA',
      games: [
        GameEntry(
          name: 'Super Mario Advance',
          file: 'Mario.gba',
          developer: 'Nintendo',
          releaseDate: '2001-03-21',
          fanart: 'fanart.png',
        ),
      ],
    );
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
    AppTheme.detailFanartBackdrop.value = true;
    AppTheme.detailBlur.value = 60;
  });

  Future<void> pumpDetail(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: GameDetailScreen(
          platform: platform,
          game: platform.games.first,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('同人图铺底覆盖整屏（含状态栏），关闭开关后立即消失', (tester) async {
    AppTheme.detailBlur.value = 60;
    AppTheme.detailFanartBackdrop.value = true;
    await pumpDetail(tester);

    // 模糊层就是铺底层；它的矩形必须从屏幕顶部（y=0）开始，
    // 也就是盖住状态栏，而不是从工具栏下方留一条白边。
    final Finder backdrop = find.byType(ImageFiltered);
    expect(backdrop, findsOneWidget);
    final Rect rect = tester.getRect(backdrop);
    expect(rect.top, lessThanOrEqualTo(0.5), reason: '铺底层要盖住状态栏');
    expect(rect.left, lessThanOrEqualTo(0.5));
    expect(rect.width, greaterThanOrEqualTo(400));
    expect(rect.height, greaterThanOrEqualTo(800));

    // 状态栏图标在图片上改用浅色。
    final AnnotatedRegion<SystemUiOverlayStyle> region = tester
        .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
        );
    expect(region.value.statusBarIconBrightness, Brightness.light);

    // 关闭开关：铺底层立即移除，无需重新进入详情页。
    AppTheme.detailFanartBackdrop.value = false;
    await tester.pump();
    expect(find.byType(ImageFiltered), findsNothing);
  });
}