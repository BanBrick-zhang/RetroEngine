import '../data/pinyin_initials.dart';
import '../models/library.dart';

/// 游戏列表排序方式。
enum GameSortMode {
  platform,
  name,
  year,
  genre,
  favorite,
  completed,
  unplayed,
  lastPlayed,
  size,
  developer,
  playTime,
}

extension GameSortModeLabel on GameSortMode {
  String get label => switch (this) {
    GameSortMode.platform => '默认顺序',
    GameSortMode.name => '名称',
    GameSortMode.year => '年份',
    GameSortMode.genre => '类型',
    GameSortMode.favorite => '收藏',
    GameSortMode.completed => '已通关',
    GameSortMode.unplayed => '未游玩',
    GameSortMode.lastPlayed => '最近游玩',
    GameSortMode.size => '文件大小',
    GameSortMode.developer => '开发商',
    GameSortMode.playTime => '累计时长',
  };

  /// 该排序的默认方向：名称/开发商/类型/平台升序，其余（时间、大小、
  /// 收藏/通关标记）降序更符合直觉。
  bool get defaultAscending => switch (this) {
    GameSortMode.name => true,
    GameSortMode.developer => true,
    GameSortMode.genre => true,
    GameSortMode.platform => true,
    // 「未游玩」优先展示没有游玩记录的游戏，因此默认升序。
    GameSortMode.unplayed => true,
    _ => false,
  };
}

/// 游玩状态筛选。
enum GamePlayedFilter { all, played, unplayed, recent }

/// 游戏列表筛选条件集合（与界面无关，便于单元测试）。
class GameQueryFilter {
  /// 平台名筛选（空集合表示不限）。
  final Set<String> platforms;

  /// 发售年份筛选（空集合表示不限）。
  final Set<int> years;

  /// 游戏类型筛选（空集合表示不限）。
  final Set<String> genres;

  final bool favoriteOnly;
  final bool completedOnly;
  final bool uncompletedOnly;
  final GamePlayedFilter played;

  /// 是否只看已搜刮（有封面）。
  final bool? scraped;

  /// 「最近游玩」的时间窗口。
  final int recentDays;

  const GameQueryFilter({
    this.platforms = const <String>{},
    this.years = const <int>{},
    this.genres = const <String>{},
    this.favoriteOnly = false,
    this.completedOnly = false,
    this.uncompletedOnly = false,
    this.played = GamePlayedFilter.all,
    this.scraped,
    this.recentDays = 7,
  });

  /// 生效中的筛选组数量，用于在筛选按钮上显示角标。
  int get activeCount =>
      (platforms.isEmpty ? 0 : 1) +
      (years.isEmpty ? 0 : 1) +
      (genres.isEmpty ? 0 : 1) +
      (favoriteOnly ? 1 : 0) +
      (completedOnly || uncompletedOnly ? 1 : 0) +
      (played != GamePlayedFilter.all ? 1 : 0) +
      (scraped == null ? 0 : 1);

  bool get isActive => activeCount > 0;

  GameQueryFilter copyWith({
    Set<String>? platforms,
    Set<int>? years,
    Set<String>? genres,
    bool? favoriteOnly,
    bool? completedOnly,
    bool? uncompletedOnly,
    GamePlayedFilter? played,
    bool? scraped,
    bool clearScraped = false,
    int? recentDays,
  }) {
    // 「已通关 / 未通关」互斥，设置其中一个时清掉另一个。
    var nextCompleted = completedOnly ?? this.completedOnly;
    var nextUncompleted = uncompletedOnly ?? this.uncompletedOnly;
    if (completedOnly == true) nextUncompleted = false;
    if (uncompletedOnly == true) nextCompleted = false;

    return GameQueryFilter(
      platforms: platforms ?? this.platforms,
      years: years ?? this.years,
      genres: genres ?? this.genres,
      favoriteOnly: favoriteOnly ?? this.favoriteOnly,
      completedOnly: nextCompleted,
      uncompletedOnly: nextUncompleted,
      played: played ?? this.played,
      scraped: clearScraped ? null : (scraped ?? this.scraped),
      recentDays: recentDays ?? this.recentDays,
    );
  }
}

/// 参与筛选 / 排序的一条游戏记录快照。
class GameQueryItem {
  final GameEntry game;
  final String platformName;
  final String key;
  final bool favorite;
  final bool completed;
  final int playCount;
  final int playSeconds;
  final DateTime? lastPlayedAt;

  const GameQueryItem({
    required this.game,
    required this.platformName,
    required this.key,
    this.favorite = false,
    this.completed = false,
    this.playCount = 0,
    this.playSeconds = 0,
    this.lastPlayedAt,
  });

  /// 展示名称：名称缺失时回退到文件名。
  String get name => displayNameOf(game);

  int get year => game.year ?? 0;
  int get sizeBytes => game.sizeBytes ?? 0;
  String get primaryGenre => game.genreList.isEmpty ? '' : game.genreList.first;
}

/// 取游戏的展示名称（名称缺失时回退到文件名）。
String displayNameOf(GameEntry game) =>
    game.name.trim().isEmpty ? game.file : game.name;

/// 把搜索框内容拆成小写关键字（空格分隔，全部需命中）。
List<String> splitQueryTerms(String query) => query
    .trim()
    .toLowerCase()
    .split(RegExp(r'\s+'))
    .where((term) => term.isNotEmpty)
    .toList(growable: false);

/// 平台名的搜索索引缓存（平台数量很少，用简单 Map 即可）。
final Map<String, String> _platformIndexCache = <String, String>{};

String _platformIndex(String platformName) {
  return _platformIndexCache.putIfAbsent(
    platformName,
    () => '$platformName ${PinyinInitials.initialsOf(platformName)}'
        .toLowerCase(),
  );
}

/// 搜索匹配：名称、文件名、开发商、类型、日期、平台名，全部支持拼音首字母。
///
/// [terms] 由 [splitQueryTerms] 生成；多个关键字之间是「与」的关系。
bool matchesQuery(GameEntry game, String platformName, List<String> terms) {
  if (terms.isEmpty) return true;
  final haystack = '${game.searchIndex} ${_platformIndex(platformName)}';
  for (final term in terms) {
    if (!haystack.contains(term)) return false;
  }
  return true;
}

/// 按筛选条件判断单条记录是否命中。
bool matchesFilter(
  GameQueryItem item,
  GameQueryFilter filter, {
  DateTime? now,
}) {
  if (filter.platforms.isNotEmpty &&
      !filter.platforms.contains(item.platformName)) {
    return false;
  }

  if (filter.years.isNotEmpty) {
    final year = item.game.year;
    if (year == null || !filter.years.contains(year)) return false;
  }

  if (filter.genres.isNotEmpty) {
    final genres = item.game.genreList.map((e) => e.toLowerCase()).toSet();
    final hit = filter.genres.any(
      (genre) => genres.contains(genre.toLowerCase()),
    );
    if (!hit) return false;
  }

  if (filter.favoriteOnly && !item.favorite) return false;

  if (filter.completedOnly && !item.completed) return false;
  if (filter.uncompletedOnly && item.completed) return false;

  final scraped = item.game.cover != null && item.game.cover!.isNotEmpty;
  if (filter.scraped != null && filter.scraped != scraped) return false;

  switch (filter.played) {
    case GamePlayedFilter.all:
      break;
    case GamePlayedFilter.played:
      if (item.playCount <= 0) return false;
      break;
    case GamePlayedFilter.unplayed:
      if (item.playCount > 0) return false;
      break;
    case GamePlayedFilter.recent:
      final last = item.lastPlayedAt;
      if (last == null) return false;
      final current = now ?? DateTime.now();
      final days = filter.recentDays <= 0 ? 7 : filter.recentDays;
      if (current.difference(last) > Duration(days: days)) return false;
      break;
  }

  return true;
}

int _compareText(String a, String b) =>
    a.toLowerCase().compareTo(b.toLowerCase());

/// 比较两个条目。[GameSortMode.platform] 表示保持原始顺序，调用方不应进入排序。
int compareGameItems(
  GameSortMode mode,
  GameQueryItem a,
  GameQueryItem b, {
  required bool ascending,
}) {
  int base;
  switch (mode) {
    case GameSortMode.platform:
      base = _compareText(a.platformName, b.platformName);
      break;
    case GameSortMode.name:
      base = _compareText(a.name, b.name);
      break;
    case GameSortMode.year:
      base = a.year.compareTo(b.year);
      break;
    case GameSortMode.genre:
      base = _compareText(a.primaryGenre, b.primaryGenre);
      break;
    case GameSortMode.favorite:
      base = (a.favorite ? 1 : 0).compareTo(b.favorite ? 1 : 0);
      break;
    case GameSortMode.completed:
      base = (a.completed ? 1 : 0).compareTo(b.completed ? 1 : 0);
      break;
    case GameSortMode.unplayed:
      base = (a.playCount > 0 ? 1 : 0).compareTo(b.playCount > 0 ? 1 : 0);
      break;
    case GameSortMode.lastPlayed:
      base = (a.lastPlayedAt?.millisecondsSinceEpoch ?? 0).compareTo(
        b.lastPlayedAt?.millisecondsSinceEpoch ?? 0,
      );
      break;
    case GameSortMode.size:
      base = a.sizeBytes.compareTo(b.sizeBytes);
      break;
    case GameSortMode.developer:
      base = _compareText(a.game.developer ?? '', b.game.developer ?? '');
      break;
    case GameSortMode.playTime:
      base = a.playSeconds.compareTo(b.playSeconds);
      break;
  }

  // 主键相同按名称兜底，保证顺序稳定可预期。
  if (base == 0) base = _compareText(a.name, b.name);
  return ascending ? base : -base;
}

/// 提供筛选面板可选的年份（倒序）与类型（按出现次数倒序）。
class GameFacets {
  final List<int> years;
  final List<String> genres;
  final List<String> platforms;

  const GameFacets({
    required this.years,
    required this.genres,
    required this.platforms,
  });

  /// 从整库游戏里收集筛选项。每条记录为 `(平台名, 游戏)`。
  static GameFacets collect(Iterable<(String, GameEntry)> entries) {
    final years = <int>{};
    final genres = <String, int>{};
    final platforms = <String>{};
    for (final (platformName, game) in entries) {
      final year = game.year;
      if (year != null) years.add(year);
      for (final genre in game.genreList) {
        genres[genre] = (genres[genre] ?? 0) + 1;
      }
      platforms.add(platformName);
    }
    final sortedGenres = genres.keys.toList()
      ..sort((a, b) {
        final byCount = genres[b]!.compareTo(genres[a]!);
        return byCount != 0 ? byCount : a.compareTo(b);
      });
    final sortedYears = years.toList()..sort((a, b) => b.compareTo(a));
    final sortedPlatforms = platforms.toList()..sort();
    return GameFacets(
      years: sortedYears,
      genres: sortedGenres,
      platforms: sortedPlatforms,
    );
  }
}
