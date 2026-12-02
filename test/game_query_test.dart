import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/library.dart';
import 'package:retroengine/services/game_query.dart';

GameEntry _game(
  String name, {
  String? file,
  String? developer,
  String? releaseDate,
  String? genre,
  String? cover,
  int? sizeBytes,
}) {
  return GameEntry(
    name: name,
    file: file ?? '$name.nes',
    developer: developer,
    releaseDate: releaseDate,
    genre: genre,
    cover: cover,
    sizeBytes: sizeBytes,
  );
}

GameQueryItem _item(
  GameEntry game, {
  String platform = 'FC',
  bool favorite = false,
  bool completed = false,
  int playCount = 0,
  int playSeconds = 0,
  DateTime? lastPlayedAt,
}) {
  return GameQueryItem(
    game: game,
    platformName: platform,
    key: '$platform/${game.file}',
    favorite: favorite,
    completed: completed,
    playCount: playCount,
    playSeconds: playSeconds,
    lastPlayedAt: lastPlayedAt,
  );
}

void main() {
  group('搜索', () {
    test('关键字命中名称、文件名与开发商', () {
      final game = _game(
        '超级马里奥',
        file: 'Super Mario Bros.nes',
        developer: 'Nintendo',
      );
      expect(matchesQuery(game, 'FC', splitQueryTerms('马里奥')), isTrue);
      expect(matchesQuery(game, 'FC', splitQueryTerms('mario')), isTrue);
      expect(matchesQuery(game, 'FC', splitQueryTerms('nintendo')), isTrue);
      expect(matchesQuery(game, 'FC', splitQueryTerms('塞尔达')), isFalse);
    });

    test('支持拼音首字母与平台名搜索', () {
      final game = _game('超级马里奥');
      expect(
        matchesQuery(game, 'FC', splitQueryTerms('cjmario'.substring(0, 2))),
        isTrue,
      );
      // 平台名同样进入搜索索引。
      expect(
        matchesQuery(game, 'Nintendo 64', splitQueryTerms('nintendo')),
        isTrue,
      );
    });

    test('多个关键字之间是与的关系', () {
      final game = _game('Final Fantasy', developer: 'Square');
      expect(
        matchesQuery(game, 'SFC', splitQueryTerms('final square')),
        isTrue,
      );
      expect(
        matchesQuery(game, 'SFC', splitQueryTerms('final nintendo')),
        isFalse,
      );
    });

    test('空关键字表示不过滤', () {
      expect(matchesQuery(_game('任意'), 'FC', splitQueryTerms('   ')), isTrue);
    });
  });

  group('筛选', () {
    test('年份 / 类型 / 平台多选之间是与的关系', () {
      final game = _game(
        'Chrono Trigger',
        releaseDate: '1995-03-11',
        genre: 'RPG',
      );
      final item = _item(game, platform: 'SFC');
      expect(
        matchesFilter(
          item,
          const GameQueryFilter(
            platforms: {'SFC'},
            years: {1995},
            genres: {'rpg'},
          ),
        ),
        isTrue,
      );
      expect(
        matchesFilter(item, const GameQueryFilter(years: {1994})),
        isFalse,
      );
      expect(
        matchesFilter(item, const GameQueryFilter(platforms: {'FC'})),
        isFalse,
      );
    });

    test('通关状态与收藏', () {
      final item = _item(_game('Mario'), favorite: true, completed: false);
      expect(
        matchesFilter(item, const GameQueryFilter(favoriteOnly: true)),
        isTrue,
      );
      expect(
        matchesFilter(item, const GameQueryFilter(completedOnly: true)),
        isFalse,
      );
      expect(
        matchesFilter(item, const GameQueryFilter(uncompletedOnly: true)),
        isTrue,
      );
    });

    test('游玩状态与最近游玩窗口', () {
      final now = DateTime(2026, 1, 20);
      final played = _item(
        _game('A'),
        playCount: 3,
        lastPlayedAt: DateTime(2026, 1, 18),
      );
      final old = _item(
        _game('B'),
        playCount: 1,
        lastPlayedAt: DateTime(2025, 12, 1),
      );
      final never = _item(_game('C'));

      expect(
        matchesFilter(
          played,
          const GameQueryFilter(played: GamePlayedFilter.played),
          now: now,
        ),
        isTrue,
      );
      expect(
        matchesFilter(
          never,
          const GameQueryFilter(played: GamePlayedFilter.played),
          now: now,
        ),
        isFalse,
      );
      expect(
        matchesFilter(
          never,
          const GameQueryFilter(played: GamePlayedFilter.unplayed),
          now: now,
        ),
        isTrue,
      );
      expect(
        matchesFilter(
          played,
          const GameQueryFilter(played: GamePlayedFilter.recent),
          now: now,
        ),
        isTrue,
      );
      expect(
        matchesFilter(
          old,
          const GameQueryFilter(played: GamePlayedFilter.recent),
          now: now,
        ),
        isFalse,
      );
    });

    test('搜刮状态以封面是否存在为准', () {
      final scraped = _item(_game('A', cover: 'media/a/cover.png'));
      final pending = _item(_game('B'));
      expect(
        matchesFilter(scraped, const GameQueryFilter(scraped: true)),
        isTrue,
      );
      expect(
        matchesFilter(pending, const GameQueryFilter(scraped: true)),
        isFalse,
      );
      expect(
        matchesFilter(pending, const GameQueryFilter(scraped: false)),
        isTrue,
      );
    });

    test('copyWith 保证已通关 / 未通关互斥，并可清除搜刮条件', () {
      const filter = GameQueryFilter(completedOnly: true, scraped: true);
      final next = filter.copyWith(uncompletedOnly: true);
      expect(next.uncompletedOnly, isTrue);
      expect(next.completedOnly, isFalse);
      expect(next.copyWith(clearScraped: true).scraped, isNull);

      expect(const GameQueryFilter().activeCount, 0);
      expect(
        const GameQueryFilter(platforms: {'FC'}, genres: {'RPG'}).activeCount,
        2,
      );
    });
  });

  group('排序', () {
    test('文件大小降序时最大的排在最前', () {
      final small = _item(_game('A', sizeBytes: 1024));
      final big = _item(_game('B', sizeBytes: 2048));
      final list = [small, big]
        ..sort(
          (a, b) => compareGameItems(GameSortMode.size, a, b, ascending: false),
        );
      expect(list.first.game.name, 'B');
    });

    test('名称升序忽略大小写', () {
      final a = _item(_game('apple'));
      final b = _item(_game('Banana'));
      final list = [b, a]
        ..sort(
          (x, y) => compareGameItems(GameSortMode.name, x, y, ascending: true),
        );
      expect(list.map((e) => e.game.name).toList(), ['apple', 'Banana']);
    });

    test('未游玩排序默认把没有记录的游戏排在前面', () {
      final played = _item(_game('A'), playCount: 2);
      final never = _item(_game('B'));
      final list = [played, never]
        ..sort(
          (a, b) => compareGameItems(
            GameSortMode.unplayed,
            a,
            b,
            ascending: GameSortMode.unplayed.defaultAscending,
          ),
        );
      expect(list.first.game.name, 'B');
    });

    test('主键相同时用名称兜底，保证顺序稳定', () {
      final a = _item(_game('B', sizeBytes: 0));
      final b = _item(_game('A', sizeBytes: 0));
      final list = [a, b]
        ..sort(
          (x, y) => compareGameItems(GameSortMode.size, x, y, ascending: true),
        );
      expect(list.map((e) => e.game.name).toList(), ['A', 'B']);
    });

    test('每种排序都有明确的中文名与默认方向', () {
      for (final mode in GameSortMode.values) {
        expect(mode.label, isNotEmpty);
      }
      expect(GameSortMode.name.defaultAscending, isTrue);
      expect(GameSortMode.size.defaultAscending, isFalse);
    });
  });

  group('筛选项', () {
    test('年份倒序、类型按出现次数倒序、平台按名称排序', () {
      final facets = GameFacets.collect(<(String, GameEntry)>[
        ('FC', _game('A', releaseDate: '1990-01-01', genre: 'ACT')),
        ('FC', _game('B', releaseDate: '1995-01-01', genre: 'RPG')),
        ('SFC', _game('C', releaseDate: '1995-01-01', genre: 'RPG')),
      ]);
      expect(facets.years, [1995, 1990]);
      expect(facets.genres, ['RPG', 'ACT']);
      expect(facets.platforms, ['FC', 'SFC']);
    });

    test('没有日期与类型的游戏不会出现在可选项里', () {
      final facets = GameFacets.collect(<(String, GameEntry)>[
        ('FC', _game('A')),
      ]);
      expect(facets.years, isEmpty);
      expect(facets.genres, isEmpty);
      expect(facets.platforms, ['FC']);
    });
  });
}
