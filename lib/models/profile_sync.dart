/// 账号设置同步：范围、载荷、比较结果与冲突记录。
library;

import 'play_stats.dart';

/// 可随账号同步的设置范围。
enum SyncScope {
  /// 收藏的游戏。
  favorites,

  /// 首页分类（最近游玩 / 收藏）的显隐。
  categories,

  /// 界面设置：主题、主题色、字号、列表模式、动态背景等。
  ui,

  /// 各平台的默认模拟器配置。
  emulators,

  /// 按游戏覆盖的模拟器 / 核心 / 启动参数。
  gameOverrides,

  /// 游玩统计与通关记录。
  playStats,
}

extension SyncScopeInfo on SyncScope {
  String get id {
    switch (this) {
      case SyncScope.favorites:
        return 'favorites';
      case SyncScope.categories:
        return 'categories';
      case SyncScope.ui:
        return 'ui';
      case SyncScope.emulators:
        return 'emulators';
      case SyncScope.gameOverrides:
        return 'game_overrides';
      case SyncScope.playStats:
        return 'play_stats';
    }
  }

  String get label {
    switch (this) {
      case SyncScope.favorites:
        return '收藏';
      case SyncScope.categories:
        return '分类显隐';
      case SyncScope.ui:
        return '界面设置';
      case SyncScope.emulators:
        return '模拟器配置';
      case SyncScope.gameOverrides:
        return '按游戏覆盖';
      case SyncScope.playStats:
        return '游玩统计';
    }
  }

  String get description {
    switch (this) {
      case SyncScope.favorites:
        return '收藏的游戏清单，多端取并集';
      case SyncScope.categories:
        return '首页「最近游玩」「收藏」分类是否显示';
      case SyncScope.ui:
        return '主题、主题色、字号、列表与详情展示模式';
      case SyncScope.emulators:
        return '每个平台的默认模拟器、核心与启动参数';
      case SyncScope.gameOverrides:
        return '单个游戏单独指定的模拟器、核心与参数';
      case SyncScope.playStats:
        return '游玩时长与通关标记';
    }
  }
}

SyncScope? syncScopeFromId(String? id) {
  final value = (id ?? '').trim();
  for (final scope in SyncScope.values) {
    if (scope.id == value) return scope;
  }
  return null;
}

/// 全选（默认同步范围）。
Set<SyncScope> get defaultSyncScopes => <SyncScope>{
  SyncScope.favorites,
  SyncScope.categories,
  SyncScope.ui,
  SyncScope.emulators,
  SyncScope.gameOverrides,
  SyncScope.playStats,
};

/// 分类显隐设置。
class CategoryPrefs {
  final bool showRecent;
  final bool showFavorite;

  const CategoryPrefs({this.showRecent = true, this.showFavorite = true});

  int get visibleCount => (showRecent ? 1 : 0) + (showFavorite ? 1 : 0);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'show_recent': showRecent,
    'show_favorite': showFavorite,
  };

  factory CategoryPrefs.fromJson(Map<String, dynamic> json) => CategoryPrefs(
    showRecent: json['show_recent'] != false,
    showFavorite: json['show_favorite'] != false,
  );

  @override
  bool operator ==(Object other) =>
      other is CategoryPrefs &&
      other.showRecent == showRecent &&
      other.showFavorite == showFavorite;

  @override
  int get hashCode => Object.hash(showRecent, showFavorite);
}

/// 界面设置。
class UiPrefs {
  final String themeMode;
  final int accentColor;
  final double fontScale;
  final String libraryViewMode;
  final String detailViewMode;
  final String gamepadHint;
  final bool backgroundMotion;
  final bool reduceMotion;
  final int videoAutoPlayDelay;

  const UiPrefs({
    this.themeMode = 'system',
    this.accentColor = 0xFF5B6B85,
    this.fontScale = 1.0,
    this.libraryViewMode = 'grid',
    this.detailViewMode = 'list',
    this.gamepadHint = 'auto',
    this.backgroundMotion = true,
    this.reduceMotion = false,
    this.videoAutoPlayDelay = 2,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'theme_mode': themeMode,
    'accent_color': accentColor,
    'font_scale': fontScale,
    'library_view_mode': libraryViewMode,
    'detail_view_mode': detailViewMode,
    'gamepad_hint': gamepadHint,
    'background_motion': backgroundMotion,
    'reduce_motion': reduceMotion,
    'video_auto_play_delay': videoAutoPlayDelay,
  };

  factory UiPrefs.fromJson(Map<String, dynamic> json) {
    double asDouble(dynamic v, double fallback) =>
        double.tryParse(v?.toString() ?? '') ?? fallback;
    int asInt(dynamic v, int fallback) =>
        int.tryParse(v?.toString() ?? '') ?? fallback;
    return UiPrefs(
      themeMode: (json['theme_mode'] ?? 'system').toString(),
      accentColor: asInt(json['accent_color'], 0xFF5B6B85),
      fontScale: asDouble(json['font_scale'], 1.0),
      libraryViewMode: (json['library_view_mode'] ?? 'grid').toString(),
      detailViewMode: (json['detail_view_mode'] ?? 'list').toString(),
      gamepadHint: (json['gamepad_hint'] ?? 'auto').toString(),
      backgroundMotion: json['background_motion'] != false,
      reduceMotion: json['reduce_motion'] == true,
      videoAutoPlayDelay: asInt(json['video_auto_play_delay'], 2),
    );
  }

  /// 逐字段比较，返回「本机与云端不一致」的字段中文名。
  List<String> differencesFrom(UiPrefs other) {
    final diffs = <String>[];
    if (themeMode != other.themeMode) diffs.add('明暗模式');
    if (accentColor != other.accentColor) diffs.add('主题色');
    if ((fontScale - other.fontScale).abs() > 0.001) diffs.add('字号');
    if (libraryViewMode != other.libraryViewMode) diffs.add('游戏库视图');
    if (detailViewMode != other.detailViewMode) diffs.add('详情视图');
    if (gamepadHint != other.gamepadHint) diffs.add('手柄提示');
    if (backgroundMotion != other.backgroundMotion) diffs.add('动态背景');
    if (reduceMotion != other.reduceMotion) diffs.add('减少动效');
    if (videoAutoPlayDelay != other.videoAutoPlayDelay) diffs.add('视频延迟');
    return diffs;
  }
}

/// 一次设置同步的完整载荷。
class ProfilePayload {
  final int version;

  /// 上传该载荷的设备。
  final String deviceId;
  final String deviceName;

  /// 载荷生成时间。
  final DateTime updatedAt;

  final List<String> favorites;
  final CategoryPrefs categories;
  final UiPrefs ui;

  /// 平台名 -> 模拟器配置 JSON。
  final Map<String, dynamic> emulators;

  /// gameKey -> 游戏级覆盖 JSON。
  final Map<String, dynamic> gameOverrides;

  /// gameKey -> 游玩统计 JSON。
  final Map<String, dynamic> playStats;

  const ProfilePayload({
    this.version = 1,
    required this.deviceId,
    required this.deviceName,
    required this.updatedAt,
    this.favorites = const <String>[],
    this.categories = const CategoryPrefs(),
    this.ui = const UiPrefs(),
    this.emulators = const <String, dynamic>{},
    this.gameOverrides = const <String, dynamic>{},
    this.playStats = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'device_id': deviceId,
    'device_name': deviceName,
    'updated_at': updatedAt.toIso8601String(),
    'favorites': favorites,
    'categories': categories.toJson(),
    'ui': ui.toJson(),
    'emulators': emulators,
    'game_overrides': gameOverrides,
    'play_stats': playStats,
  };

  factory ProfilePayload.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> asMap(dynamic value) =>
        value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
    final favorites = <String>[];
    final rawFavorites = json['favorites'];
    if (rawFavorites is List) {
      for (final item in rawFavorites) {
        final text = item?.toString() ?? '';
        if (text.isNotEmpty) favorites.add(text);
      }
    }
    return ProfilePayload(
      version: int.tryParse(json['version']?.toString() ?? '') ?? 1,
      deviceId: (json['device_id'] ?? '').toString(),
      deviceName: (json['device_name'] ?? '').toString(),
      updatedAt:
          DateTime.tryParse((json['updated_at'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      favorites: favorites,
      categories: CategoryPrefs.fromJson(asMap(json['categories'])),
      ui: UiPrefs.fromJson(asMap(json['ui'])),
      emulators: asMap(json['emulators']),
      gameOverrides: asMap(json['game_overrides']),
      playStats: asMap(json['play_stats']),
    );
  }

  /// 某个范围的条目数量，用于「以本机为准 / 以云端为准」的对比展示。
  int countFor(SyncScope scope) {
    switch (scope) {
      case SyncScope.favorites:
        return favorites.length;
      case SyncScope.categories:
        return categories.visibleCount;
      case SyncScope.ui:
        return 9;
      case SyncScope.emulators:
        return emulators.length;
      case SyncScope.gameOverrides:
        return gameOverrides.length;
      case SyncScope.playStats:
        return playStats.length;
    }
  }

  /// 某个范围的摘要文案（对比卡片里的一行）。
  String summaryFor(SyncScope scope) {
    switch (scope) {
      case SyncScope.favorites:
        return favorites.isEmpty ? '无收藏' : '${favorites.length} 个收藏';
      case SyncScope.categories:
        final parts = <String>[
          if (categories.showRecent) '最近游玩',
          if (categories.showFavorite) '收藏',
        ];
        return parts.isEmpty ? '两个分类都隐藏' : '显示：${parts.join("、")}';
      case SyncScope.ui:
        final mode = ui.themeMode == 'dark'
            ? '深色'
            : ui.themeMode == 'light'
            ? '浅色'
            : '跟随系统';
        return '$mode · 字号 ${(ui.fontScale * 100).round()}% · ${ui.libraryViewMode == 'grid' ? "网格" : ui.libraryViewMode == 'list' ? "列表" : "轮播"}';
      case SyncScope.emulators:
        return emulators.isEmpty ? '未配置模拟器' : '${emulators.length} 个平台已配置';
      case SyncScope.gameOverrides:
        return gameOverrides.isEmpty
            ? '无按游戏覆盖'
            : '${gameOverrides.length} 个游戏已覆盖';
      case SyncScope.playStats:
        return playStats.isEmpty ? '无游玩记录' : '${playStats.length} 个游戏有记录';
    }
  }
}

/// 本机与云端的对比结果。
class ProfileCompare {
  final ProfilePayload local;
  final ProfilePayload? remote;

  const ProfileCompare({required this.local, this.remote});

  bool get hasRemote => remote != null;

  /// 某个范围两端是否一致（云端缺失时视为不一致）。
  bool differs(SyncScope scope) {
    final other = remote;
    if (other == null) return true;
    switch (scope) {
      case SyncScope.favorites:
        return !_sameSet(local.favorites, other.favorites);
      case SyncScope.categories:
        return local.categories != other.categories;
      case SyncScope.ui:
        return local.ui.differencesFrom(other.ui).isNotEmpty;
      case SyncScope.emulators:
        return _json(local.emulators) != _json(other.emulators);
      case SyncScope.gameOverrides:
        return _json(local.gameOverrides) != _json(other.gameOverrides);
      case SyncScope.playStats:
        return _json(local.playStats) != _json(other.playStats);
    }
  }

  /// 不一致的范围列表。
  Set<SyncScope> get differingScopes =>
      SyncScope.values.where(differs).toSet();

  /// 合并前的差异预览：把「本机会被云端覆盖什么 / 云端会被本机改什么」
  /// 逐条列出来，避免用户只能盲选「合并」。
  ///
  /// [scopes] 为空时预览全部范围。
  List<ProfileDiffItem> diffItems([Set<SyncScope>? scopes]) {
    final other = remote;
    if (other == null) return const <ProfileDiffItem>[];
    final selected = scopes == null || scopes.isEmpty
        ? SyncScope.values.toSet()
        : scopes;
    final items = <ProfileDiffItem>[];
    for (final scope in SyncScope.values) {
      if (!selected.contains(scope) || !differs(scope)) continue;
      switch (scope) {
        case SyncScope.favorites:
          final onlyLocal = local.favorites
              .where((key) => !other.favorites.contains(key))
              .length;
          final onlyRemote = other.favorites
              .where((key) => !local.favorites.contains(key))
              .length;
          items.add(
            ProfileDiffItem(
              scope: scope,
              key: '收藏清单',
              localValue: '${local.favorites.length} 个（独有 $onlyLocal）',
              remoteValue: '${other.favorites.length} 个（独有 $onlyRemote）',
            ),
          );
        case SyncScope.categories:
          if (local.categories.showRecent != other.categories.showRecent) {
            items.add(
              ProfileDiffItem(
                scope: scope,
                key: '最近游玩分类',
                localValue: local.categories.showRecent ? '显示' : '隐藏',
                remoteValue: other.categories.showRecent ? '显示' : '隐藏',
              ),
            );
          }
          if (local.categories.showFavorite != other.categories.showFavorite) {
            items.add(
              ProfileDiffItem(
                scope: scope,
                key: '收藏分类',
                localValue: local.categories.showFavorite ? '显示' : '隐藏',
                remoteValue: other.categories.showFavorite ? '显示' : '隐藏',
              ),
            );
          }
        case SyncScope.ui:
          items.addAll(_uiDiffItems(local.ui, other.ui));
        case SyncScope.emulators:
          items.addAll(
            _mapDiffItems(
              scope,
              local.emulators,
              other.emulators,
              (key) => '平台 $key 的模拟器配置',
            ),
          );
        case SyncScope.gameOverrides:
          items.addAll(
            _mapDiffItems(
              scope,
              local.gameOverrides,
              other.gameOverrides,
              (key) => '$key 的覆盖配置',
            ),
          );
        case SyncScope.playStats:
          items.addAll(_playStatsDiffItems(local.playStats, other.playStats));
      }
    }
    return items;
  }

  static List<ProfileDiffItem> _uiDiffItems(UiPrefs a, UiPrefs b) {
    final items = <ProfileDiffItem>[];
    void add(String key, String localValue, String remoteValue) {
      if (localValue == remoteValue) return;
      items.add(
        ProfileDiffItem(
          scope: SyncScope.ui,
          key: key,
          localValue: localValue,
          remoteValue: remoteValue,
        ),
      );
    }

    add('明暗模式', a.themeMode, b.themeMode);
    add(
      '主题色',
      '#${(a.accentColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
      '#${(b.accentColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
    );
    add('字号', '${(a.fontScale * 100).round()}%', '${(b.fontScale * 100).round()}%');
    add('游戏库视图', a.libraryViewMode, b.libraryViewMode);
    add('详情视图', a.detailViewMode, b.detailViewMode);
    add('手柄提示', a.gamepadHint, b.gamepadHint);
    add('动态背景', a.backgroundMotion ? '开' : '关', b.backgroundMotion ? '开' : '关');
    add('减少动效', a.reduceMotion ? '开' : '关', b.reduceMotion ? '开' : '关');
    add(
      '视频自动播放延迟',
      _videoDelayLabel(a.videoAutoPlayDelay),
      _videoDelayLabel(b.videoAutoPlayDelay),
    );
    return items;
  }

  /// 自动播放延迟的展示文案：负数不自动播放，0 立即播放。
  static String _videoDelayLabel(int seconds) {
    if (seconds < 0) return '不自动播放';
    if (seconds == 0) return '立即播放';
    return '$seconds 秒后';
  }

  static List<ProfileDiffItem> _mapDiffItems(
    SyncScope scope,
    Map<String, dynamic> local,
    Map<String, dynamic> remote,
    String Function(String key) labelOf,
  ) {
    final keys = <String>{...local.keys, ...remote.keys}.toList()..sort();
    final items = <ProfileDiffItem>[];
    for (final key in keys) {
      final a = local[key];
      final b = remote[key];
      final left = a == null ? '未配置' : _compactJson(a);
      final right = b == null ? '未配置' : _compactJson(b);
      if (left == right) continue;
      items.add(
        ProfileDiffItem(
          scope: scope,
          key: labelOf(key),
          localValue: left,
          remoteValue: right,
        ),
      );
    }
    return items;
  }

  static List<ProfileDiffItem> _playStatsDiffItems(
    Map<String, dynamic> local,
    Map<String, dynamic> remote,
  ) {
    final keys = <String>{...local.keys, ...remote.keys}.toList()..sort();
    final items = <ProfileDiffItem>[];
    for (final key in keys) {
      final left = _PlayStatView.of(local[key]);
      final right = _PlayStatView.of(remote[key]);
      if (left.seconds == right.seconds && left.count == right.count) continue;
      final name = left.name ?? right.name ?? key;
      items.add(
        ProfileDiffItem(
          scope: SyncScope.playStats,
          key: name,
          localValue: left.describe(),
          remoteValue: right.describe(),
        ),
      );
    }
    return items;
  }

  static String _compactJson(dynamic value) {
    final text = value.toString();
    return text.length <= 60 ? text : '${text.substring(0, 57)}…';
  }

  static bool _sameSet(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final setA = a.toSet();
    return b.every(setA.contains);
  }

  static String _json(Map<String, dynamic> value) {
    final keys = value.keys.toList()..sort();
    final buffer = StringBuffer();
    for (final key in keys) {
      buffer
        ..write(key)
        ..write('=')
        ..write(value[key].toString())
        ..write(';');
    }
    return buffer.toString();
  }
}

/// 一条设置同步冲突（合并时被取舍的差异）。
class ProfileConflict {
  final String scope;

  /// 冲突的条目（例如平台名、设置字段名）。
  final String key;
  final String localValue;
  final String remoteValue;

  /// 处理方式：`kept_local` / `kept_remote` / `union`。
  final String resolution;
  final int atMs;

  const ProfileConflict({
    required this.scope,
    required this.key,
    required this.localValue,
    required this.remoteValue,
    required this.resolution,
    required this.atMs,
  });

  String get resolutionLabel {
    switch (resolution) {
      case 'kept_local':
        return '保留本机';
      case 'kept_remote':
        return '保留云端';
      case 'union':
        return '两端合并';
      default:
        return resolution;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'scope': scope,
    'key': key,
    'local': localValue,
    'remote': remoteValue,
    'resolution': resolution,
    'at': atMs,
  };

  factory ProfileConflict.fromJson(Map<String, dynamic> json) => ProfileConflict(
    scope: (json['scope'] ?? '').toString(),
    key: (json['key'] ?? '').toString(),
    localValue: (json['local'] ?? '').toString(),
    remoteValue: (json['remote'] ?? '').toString(),
    resolution: (json['resolution'] ?? '').toString(),
    atMs: int.tryParse(json['at']?.toString() ?? '') ?? 0,
  );
}

/// 同步方向。
enum SyncDirection {
  /// 以本机为准：上传并覆盖云端。
  pushLocal,

  /// 以云端为准：下载并覆盖本机。
  pullRemote,

  /// 智能合并：收藏取并集，其余按范围规则合并。
  merge,
}

extension SyncDirectionInfo on SyncDirection {
  String get label {
    switch (this) {
      case SyncDirection.pushLocal:
        return '以本机为准';
      case SyncDirection.pullRemote:
        return '以云端为准';
      case SyncDirection.merge:
        return '智能合并';
    }
  }
}

/// 同步结果。
class ProfileSyncResult {
  final SyncDirection direction;
  final Set<SyncScope> scopes;
  final List<ProfileConflict> conflicts;
  final DateTime? remoteUpdatedAt;
  final String message;

  const ProfileSyncResult({
    required this.direction,
    required this.scopes,
    this.conflicts = const <ProfileConflict>[],
    this.remoteUpdatedAt,
    this.message = '',
  });

  bool get hasConflicts => conflicts.isNotEmpty;
}

/// 一条「本机值 / 云端值」差异，用于合并前的预览。
class ProfileDiffItem {
  final SyncScope scope;

  /// 差异对象（字段名、游戏名或平台名）。
  final String key;
  final String localValue;
  final String remoteValue;

  const ProfileDiffItem({
    required this.scope,
    required this.key,
    required this.localValue,
    required this.remoteValue,
  });

  String get line => '$key：本机 $localValue / 云端 $remoteValue';

  String get compactLine => '$key：$localValue → $remoteValue';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'scope': scope.id,
    'key': key,
    'local': localValue,
    'remote': remoteValue,
  };

  factory ProfileDiffItem.fromJson(Map<String, dynamic> json) => ProfileDiffItem(
    scope: syncScopeFromId(json['scope']?.toString()) ?? SyncScope.ui,
    key: (json['key'] ?? '').toString(),
    localValue: (json['local'] ?? '').toString(),
    remoteValue: (json['remote'] ?? '').toString(),
  );
}

/// 把云端 play_stats 的原始 JSON 解析成可比较的视图。
class _PlayStatView {
  final int seconds;
  final int count;
  final String? name;

  const _PlayStatView(this.seconds, this.count, this.name);

  factory _PlayStatView.of(dynamic raw) {
    if (raw is! Map) return const _PlayStatView(0, 0, null);
    final map = Map<String, dynamic>.from(raw);
    final devices = map['per_device'];
    if (devices is Map && devices.isNotEmpty) {
      var seconds = 0;
      var count = 0;
      devices.forEach((_, value) {
        if (value is! Map) return;
        seconds += int.tryParse('${value['seconds']}') ?? 0;
        count += int.tryParse('${value['count']}') ?? 0;
      });
      return _PlayStatView(
        seconds,
        count,
        map['game_name']?.toString(),
      );
    }
    return _PlayStatView(
      int.tryParse(map['play_seconds']?.toString() ?? '') ?? 0,
      int.tryParse(map['play_count']?.toString() ?? '') ?? 0,
      map['game_name']?.toString(),
    );
  }

  String describe() {
    if (seconds <= 0 && count <= 0) return '无记录';
    final time = PlayTimeFormat.format(seconds);
    return count > 0 ? '$time · $count 次' : time;
  }
}

/// 一次同步的报告（持久化，供账号页「上次同步」详情与明细分页展示）。
class ProfileSyncReport {
  final int atMs;

  /// 同步方向文案，例如「智能合并」。
  final String direction;

  /// 触发原因：`manual` / `auto` / `sign_in` / `resume`。
  final String reason;
  final String username;
  final int scopeCount;

  /// 本次实际发生变化的差异条目（最多保留 60 条，避免报告无限增长）。
  final List<ProfileDiffItem> changes;
  final List<ProfileConflict> conflicts;
  final String message;
  final bool success;

  const ProfileSyncReport({
    required this.atMs,
    required this.direction,
    required this.reason,
    required this.username,
    this.scopeCount = 0,
    this.changes = const <ProfileDiffItem>[],
    this.conflicts = const <ProfileConflict>[],
    this.message = '',
    this.success = true,
  });

  DateTime get at => DateTime.fromMillisecondsSinceEpoch(atMs);

  String get reasonLabel {
    switch (reason) {
      case 'auto':
        return '自动同步';
      case 'sign_in':
        return '登录后同步';
      case 'resume':
        return '回到前台补同步';
      default:
        return '手动同步';
    }
  }

  String get summary {
    if (!success) return message.isEmpty ? '同步失败' : message;
    final parts = <String>[
      '$direction · ${scopeCount} 项范围',
      if (changes.isNotEmpty) '${changes.length} 处差异',
      if (conflicts.isNotEmpty) '${conflicts.length} 处冲突已解决',
    ];
    return parts.join('，');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'at': atMs,
    'direction': direction,
    'reason': reason,
    'username': username,
    'scope_count': scopeCount,
    'changes': changes.map((item) => item.toJson()).toList(),
    'conflicts': conflicts.map((item) => item.toJson()).toList(),
    'message': message,
    'success': success,
  };

  factory ProfileSyncReport.fromJson(Map<String, dynamic> json) {
    List<T> parseList<T>(
      dynamic raw,
      T Function(Map<String, dynamic>) build,
    ) {
      final result = <T>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) result.add(build(Map<String, dynamic>.from(item)));
        }
      }
      return result;
    }

    return ProfileSyncReport(
      atMs: int.tryParse(json['at']?.toString() ?? '') ?? 0,
      direction: (json['direction'] ?? '').toString(),
      reason: (json['reason'] ?? 'manual').toString(),
      username: (json['username'] ?? '').toString(),
      scopeCount: int.tryParse(json['scope_count']?.toString() ?? '') ?? 0,
      changes: parseList(json['changes'], ProfileDiffItem.fromJson),
      conflicts: parseList(json['conflicts'], ProfileConflict.fromJson),
      message: (json['message'] ?? '').toString(),
      success: json['success'] != false,
    );
  }
}