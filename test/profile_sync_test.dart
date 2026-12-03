import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/profile_sync.dart';

ProfilePayload payload({
  String deviceId = 'a',
  String deviceName = '本机',
  List<String> favorites = const <String>[],
  CategoryPrefs categories = const CategoryPrefs(),
  UiPrefs ui = const UiPrefs(),
  Map<String, dynamic> emulators = const <String, dynamic>{},
  Map<String, dynamic> overrides = const <String, dynamic>{},
  Map<String, dynamic> stats = const <String, dynamic>{},
}) => ProfilePayload(
  deviceId: deviceId,
  deviceName: deviceName,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
  favorites: favorites,
  categories: categories,
  ui: ui,
  emulators: emulators,
  gameOverrides: overrides,
  playStats: stats,
);

void main() {
  group('同步范围', () {
    test('默认覆盖收藏、分类、界面、模拟器、按游戏覆盖与统计', () {
      expect(defaultSyncScopes, containsAll(SyncScope.values));
      expect(defaultSyncScopes.length, SyncScope.values.length);
    });

    test('id 与范围双向映射，未知 id 返回 null', () {
      for (final scope in SyncScope.values) {
        expect(syncScopeFromId(scope.id), scope);
        expect(scope.label, isNotEmpty);
        expect(scope.description, isNotEmpty);
      }
      expect(syncScopeFromId('nope'), isNull);
      expect(syncScopeFromId(null), isNull);
    });
  });

  group('载荷序列化', () {
    test('JSON 往返保留各范围内容', () {
      final source = payload(
        favorites: <String>['gba/super-mario'],
        categories: const CategoryPrefs(showRecent: false),
        ui: const UiPrefs(themeMode: 'dark', fontScale: 1.2, reduceMotion: true),
        emulators: <String, dynamic>{
          'GBA': <String, dynamic>{'label': 'RetroArch'},
        },
        overrides: <String, dynamic>{
          'gba/x': <String, dynamic>{'core': 'mgba.so'},
        },
        stats: <String, dynamic>{
          'gba/x': <String, dynamic>{'play_seconds': 60},
        },
      );
      final restored = ProfilePayload.fromJson(source.toJson());
      expect(restored.favorites, source.favorites);
      expect(restored.categories, source.categories);
      expect(restored.ui.themeMode, 'dark');
      expect(restored.ui.reduceMotion, isTrue);
      expect(restored.emulators.keys, contains('GBA'));
      expect(restored.gameOverrides.keys, contains('gba/x'));
      expect(restored.playStats.keys, contains('gba/x'));
    });

    test('缺失字段回退到安全默认值', () {
      final empty = ProfilePayload.fromJson(const <String, dynamic>{});
      expect(empty.favorites, isEmpty);
      expect(empty.categories.showRecent, isTrue);
      expect(empty.ui.themeMode, 'system');
      expect(empty.emulators, isEmpty);
    });

    test('摘要文案覆盖每个范围', () {
      final empty = payload();
      for (final scope in SyncScope.values) {
        expect(empty.summaryFor(scope), isNotEmpty);
      }
    });
  });

  group('本机与云端对比', () {
    test('云端缺失时所有范围都算不一致', () {
      final compare = ProfileCompare(local: payload());
      expect(compare.hasRemote, isFalse);
      expect(compare.differingScopes.length, SyncScope.values.length);
    });

    test('相同内容不产生差异，收藏顺序不影响比较', () {
      final compare = ProfileCompare(
        local: payload(favorites: <String>['a', 'b']),
        remote: payload(favorites: <String>['b', 'a'], deviceId: 'b'),
      );
      expect(compare.differs(SyncScope.favorites), isFalse);
      expect(compare.differingScopes, isEmpty);
    });

    test('界面字段差异单独计入界面范围', () {
      final compare = ProfileCompare(
        local: payload(ui: const UiPrefs(themeMode: 'dark')),
        remote: payload(ui: const UiPrefs(themeMode: 'light')),
      );
      expect(compare.differs(SyncScope.ui), isTrue);
      expect(compare.differs(SyncScope.favorites), isFalse);
      expect(compare.differingScopes, <SyncScope>{SyncScope.ui});
    });
  });

  group('差异预览', () {
    test('逐条列出收藏、界面与游玩统计的差异', () {
      final compare = ProfileCompare(
        local: payload(
          favorites: <String>['a', 'b'],
          ui: const UiPrefs(themeMode: 'dark', fontScale: 1.2),
          stats: <String, dynamic>{
            'psp/ff': <String, dynamic>{
              'play_seconds': 3600,
              'play_count': 2,
              'game_name': '最终幻想',
            },
          },
        ),
        remote: payload(
          deviceId: 'b',
          favorites: <String>['b', 'c'],
          ui: const UiPrefs(themeMode: 'light', fontScale: 1.2),
          stats: <String, dynamic>{
            'psp/ff': <String, dynamic>{
              'play_seconds': 1800,
              'play_count': 1,
              'game_name': '最终幻想',
            },
          },
        ),
      );

      final items = compare.diffItems();
      final keys = items.map((item) => item.key).toList();
      expect(keys, contains('收藏清单'));
      expect(keys, contains('明暗模式'));
      // 字号一致，不应出现在差异里。
      expect(keys, isNot(contains('字号')));
      expect(keys, contains('最终幻想'));

      final mode = items.firstWhere((item) => item.key == '明暗模式');
      expect(mode.localValue, 'dark');
      expect(mode.remoteValue, 'light');
      expect(mode.line, contains('dark'));

      final stats = items.firstWhere((item) => item.key == '最终幻想');
      expect(stats.localValue, contains('1 小时'));
      expect(stats.remoteValue, contains('30 分钟'));
    });

    test('只预览选中的范围', () {
      final compare = ProfileCompare(
        local: payload(ui: const UiPrefs(themeMode: 'dark')),
        remote: payload(deviceId: 'b', ui: const UiPrefs(themeMode: 'light')),
      );
      expect(compare.diffItems(<SyncScope>{SyncScope.favorites}), isEmpty);
      expect(compare.diffItems(<SyncScope>{SyncScope.ui}), hasLength(1));
    });

    test('云端缺失时没有可预览的差异', () {
      final compare = ProfileCompare(local: payload());
      expect(compare.diffItems(), isEmpty);
    });

    test('差异条目可持久化', () {
      const item = ProfileDiffItem(
        scope: SyncScope.playStats,
        key: '最终幻想',
        localValue: '2 小时',
        remoteValue: '1 小时',
      );
      final restored = ProfileDiffItem.fromJson(item.toJson());
      expect(restored.scope, SyncScope.playStats);
      expect(restored.key, '最终幻想');
      expect(restored.localValue, '2 小时');
      expect(restored.compactLine, '最终幻想：2 小时 → 1 小时');
    });
  });

  group('同步报告', () {
    test('JSON 往返保留改动、冲突与文案', () {
      final report = ProfileSyncReport(
        atMs: 1700000000000,
        direction: '智能合并',
        reason: 'auto',
        username: 'neo',
        scopeCount: 6,
        changes: const <ProfileDiffItem>[
          ProfileDiffItem(
            scope: SyncScope.favorites,
            key: '收藏清单',
            localValue: '3 个（独有 1）',
            remoteValue: '2 个（独有 0）',
          ),
        ],
        conflicts: const <ProfileConflict>[
          ProfileConflict(
            scope: 'ui',
            key: '明暗模式',
            localValue: 'dark',
            remoteValue: 'light',
            resolution: 'kept_local',
            atMs: 1,
          ),
        ],
        message: '已合并 6 项设置',
      );

      final restored = ProfileSyncReport.fromJson(report.toJson());
      expect(restored.atMs, 1700000000000);
      expect(restored.reasonLabel, '自动同步');
      expect(restored.changes.single.key, '收藏清单');
      expect(restored.conflicts.single.resolutionLabel, '保留本机');
      expect(restored.summary, contains('1 处差异'));
      expect(restored.summary, contains('1 处冲突已解决'));
    });

    test('失败报告以错误信息作为摘要', () {
      final report = ProfileSyncReport(
        atMs: 1,
        direction: '智能合并',
        reason: 'sign_in',
        username: 'neo',
        message: '网络不可用',
        success: false,
      );
      expect(report.summary, '网络不可用');
      expect(report.reasonLabel, '登录后同步');
      expect(
        ProfileSyncReport.fromJson(report.toJson()).success,
        isFalse,
      );
    });
  });

  group('冲突记录', () {
    test('JSON 往返与处理方式文案', () {
      const conflict = ProfileConflict(
        scope: 'ui',
        key: '明暗模式',
        localValue: 'dark',
        remoteValue: 'light',
        resolution: 'kept_remote',
        atMs: 42,
      );
      final restored = ProfileConflict.fromJson(conflict.toJson());
      expect(restored.scope, 'ui');
      expect(restored.key, '明暗模式');
      expect(restored.localValue, 'dark');
      expect(restored.remoteValue, 'light');
      expect(restored.atMs, 42);
      expect(restored.resolutionLabel, '保留云端');
      expect(
        const ProfileConflict(
          scope: 'x',
          key: 'y',
          localValue: '',
          remoteValue: '',
          resolution: 'union',
          atMs: 0,
        ).resolutionLabel,
        '两端合并',
      );
    });

    test('同步方向文案', () {
      expect(SyncDirection.pushLocal.label, '以本机为准');
      expect(SyncDirection.pullRemote.label, '以云端为准');
      expect(SyncDirection.merge.label, '智能合并');
    });
  });
}