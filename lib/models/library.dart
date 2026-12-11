/// 游戏库数据模型与平台目录。
library;

import '../data/pinyin_initials.dart';
import '../data/platform_extensions.dart';
import '../data/screenscraper_systems.dart';

/// 单个游戏条目，对应 retroengine.toml 中一个 [[games]] 区块。
class GameEntry {
  String name;
  String file;
  String? sort;
  String? id;
  String? description;
  String? cover;
  String? video;
  String? launch;

  /// 开发商（ScreenScraper `developpeur`）。
  String? developer;

  /// 发售日期（ScreenScraper `dates`，优先 jp、us）。
  String? releaseDate;

  /// 游戏类型/分类（多个用 `/`、`,` 或 `|` 分隔，如 `Action/Platform`）。
  String? genre;

  /// ROM 文件大小（字节）。由扫描索引在运行时填充，不写入 TOML。
  int? sizeBytes;

  /// 搜索索引缓存：名称 / 文件名 / 开发商 / 类型 / 日期 + 拼音首字母。
  String? _searchIndex;

  /// 以下为 ScreenScraper 附加媒体资源，路径形如 `media/<游戏>/<标签>.png`。
  String? wheel;
  String? boxTexture; // box-texture
  String? box3D; // box-3D
  String? support2D; // support-2D
  String? fanart;
  String? mixrbv;

  /// 保留配置中出现的其他字段，避免回写时丢失。
  Map<String, dynamic> extras;

  /// 附加媒体资源标签（同时用于 TOML 键与文件名）。
  static const List<String> resourceTags = <String>[
    'wheel',
    'box-texture',
    'box-3D',
    'support-2D',
    'fanart',
    'mixrbv',
  ];

  /// 按标签读取媒体路径。
  String? resourcePath(String tag) {
    switch (tag) {
      case 'wheel':
        return wheel;
      case 'box-texture':
        return boxTexture;
      case 'box-3D':
        return box3D;
      case 'support-2D':
        return support2D;
      case 'fanart':
        return fanart;
      case 'mixrbv':
        return mixrbv;
    }
    return null;
  }

  GameEntry({
    required this.name,
    required this.file,
    this.sort,
    this.id,
    this.description,
    this.cover,
    this.video,
    this.launch,
    this.developer,
    this.releaseDate,
    this.genre,
    this.sizeBytes,
    this.wheel,
    this.boxTexture,
    this.box3D,
    this.support2D,
    this.fanart,
    this.mixrbv,
    Map<String, dynamic>? extras,
  }) : extras = extras ?? <String, dynamic>{};

  factory GameEntry.fromMap(Map<String, dynamic> map) {
    final extras = <String, dynamic>{};
    String str(String key) => (map[key] ?? '').toString();
    String? opt(String key) =>
        map.containsKey(key) ? map[key]?.toString() : null;

    for (final entry in map.entries) {
      if (!_known.contains(entry.key)) extras[entry.key] = entry.value;
    }

    return GameEntry(
      name: str('name'),
      file: str('file'),
      sort: opt('sort'),
      id: opt('id'),
      description: opt('description'),
      cover: opt('cover'),
      video: opt('video'),
      launch: opt('launch'),
      developer: opt('developpeur'),
      releaseDate: opt('dates'),
      // 兼容 `genres`（ScreenScraper 原始字段名）与 `genre`（本项目写法）。
      genre: opt('genre') ?? opt('genres'),
      wheel: opt('wheel'),
      boxTexture: opt('box-texture'),
      box3D: opt('box-3D'),
      support2D: opt('support-2D'),
      fanart: opt('fanart'),
      mixrbv: opt('mixrbv'),
      extras: extras,
    );
  }

  static const Set<String> _known = <String>{
    'name',
    'file',
    'sort',
    'id',
    'description',
    'cover',
    'video',
    'launch',
    'developpeur',
    'dates',
    'genre',
    'genres',
    'wheel',
    'box-texture',
    'box-3D',
    'support-2D',
    'fanart',
    'mixrbv',
  };

  Map<String, dynamic> toMap() {
    final map = <String, dynamic>{'name': name, 'file': file};
    if (sort != null && sort!.isNotEmpty) map['sort'] = sort;
    if (id != null && id!.isNotEmpty) map['id'] = id;
    if (description != null && description!.isNotEmpty) {
      map['description'] = description;
    }
    if (cover != null && cover!.isNotEmpty) map['cover'] = cover;
    if (video != null && video!.isNotEmpty) map['video'] = video;
    if (launch != null && launch!.isNotEmpty) map['launch'] = launch;
    if (developer != null && developer!.isNotEmpty) {
      map['developpeur'] = developer;
    }
    if (releaseDate != null && releaseDate!.isNotEmpty) {
      map['dates'] = releaseDate;
    }
    if (genre != null && genre!.isNotEmpty) map['genre'] = genre;
    if (wheel != null && wheel!.isNotEmpty) map['wheel'] = wheel;
    if (boxTexture != null && boxTexture!.isNotEmpty) {
      map['box-texture'] = boxTexture;
    }
    if (box3D != null && box3D!.isNotEmpty) map['box-3D'] = box3D;
    if (support2D != null && support2D!.isNotEmpty) {
      map['support-2D'] = support2D;
    }
    if (fanart != null && fanart!.isNotEmpty) map['fanart'] = fanart;
    if (mixrbv != null && mixrbv!.isNotEmpty) map['mixrbv'] = mixrbv;
    map.addAll(extras);
    return map;
  }

  GameEntry copyWith({
    String? name,
    String? file,
    String? sort,
    String? id,
    String? description,
    String? cover,
    String? video,
    String? launch,
    String? developer,
    String? releaseDate,
    String? genre,
    int? sizeBytes,
    String? wheel,
    String? boxTexture,
    String? box3D,
    String? support2D,
    String? fanart,
    String? mixrbv,
    bool clearSort = false,
    bool clearDescription = false,
    bool clearCover = false,
    bool clearVideo = false,
    bool clearLaunch = false,
    bool clearDeveloper = false,
    bool clearReleaseDate = false,
    bool clearGenre = false,
    bool clearWheel = false,
    bool clearBoxTexture = false,
    bool clearBox3D = false,
    bool clearSupport2D = false,
    bool clearFanart = false,
    bool clearMixrbv = false,
  }) {
    return GameEntry(
      name: name ?? this.name,
      file: file ?? this.file,
      sort: clearSort ? null : (sort ?? this.sort),
      id: id ?? this.id,
      description: clearDescription ? null : (description ?? this.description),
      cover: clearCover ? null : (cover ?? this.cover),
      video: clearVideo ? null : (video ?? this.video),
      launch: clearLaunch ? null : (launch ?? this.launch),
      developer: clearDeveloper ? null : (developer ?? this.developer),
      releaseDate: clearReleaseDate ? null : (releaseDate ?? this.releaseDate),
      genre: clearGenre ? null : (genre ?? this.genre),
      sizeBytes: sizeBytes ?? this.sizeBytes,
      wheel: clearWheel ? null : (wheel ?? this.wheel),
      boxTexture: clearBoxTexture ? null : (boxTexture ?? this.boxTexture),
      box3D: clearBox3D ? null : (box3D ?? this.box3D),
      support2D: clearSupport2D ? null : (support2D ?? this.support2D),
      fanart: clearFanart ? null : (fanart ?? this.fanart),
      mixrbv: clearMixrbv ? null : (mixrbv ?? this.mixrbv),
      extras: Map<String, dynamic>.from(extras),
    );
  }

  /// 搜索用索引串（全部转小写，含拼音首字母），首次访问时构建后缓存。
  String get searchIndex => _searchIndex ??= <String>[
    name,
    file,
    developer ?? '',
    genre ?? '',
    releaseDate ?? '',
    id ?? '',
    PinyinInitials.initialsOf(name),
    PinyinInitials.initialsOf(file),
    PinyinInitials.initialsOf(developer ?? ''),
    PinyinInitials.initialsOf(genre ?? ''),
  ].join(' ').toLowerCase();

  /// 文件大小的展示文本（未知时返回 `--`）。
  String get sizeLabel => formatBytes(sizeBytes);

  /// 发售年份：从 `dates` 中提取 19xx/20xx，无法解析时返回 null。
  int? get year {
    final raw = releaseDate?.trim();
    if (raw == null || raw.isEmpty) return null;
    final match = RegExp(r'(?:19|20)\d{2}').firstMatch(raw);
    return match == null ? null : int.tryParse(match.group(0)!);
  }

  /// 类型列表：把 `Action/Platform`、`动作, 平台` 等写法拆成去重后的标签。
  List<String> get genreList {
    final raw = genre?.trim();
    if (raw == null || raw.isEmpty) return const <String>[];
    return raw
        .split(RegExp(r'[/,;|、]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }
}

/// ScreenScraper 的一件媒体资源（URL + 格式 + 原始类型）。
class ScrapeMedia {
  final String url;
  final String format;
  final String type;

  const ScrapeMedia({required this.url, this.format = '', this.type = ''});

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'format': format,
    'type': type,
  };

  factory ScrapeMedia.fromJson(Map<dynamic, dynamic> map) => ScrapeMedia(
    url: (map['url'] ?? '').toString(),
    format: (map['format'] ?? '').toString(),
    type: (map['type'] ?? '').toString(),
  );
}

/// 一个平台目录及其 retroengine.toml 配置。
class PlatformLibrary {
  /// 平台目录绝对路径。
  final String directory;

  String platform;
  int formatVersion;
  String? sort;
  String? launch;
  List<GameEntry> games;
  Map<String, dynamic> extras;
  bool gamesInlineEmpty;

  /// 保存时记录的文件修改时间，用于检测外部改动。
  DateTime? tomlModified;

  /// 目录是否存在 retroengine.toml。为 false 时条目由 ROM 文件自动识别生成。
  bool hasToml;

  /// 加载配置时的错误信息，用于诊断（正常为 null）。
  String? loadError;

  PlatformLibrary({
    required this.directory,
    required this.platform,
    this.formatVersion = 1,
    this.sort,
    this.launch,
    List<GameEntry>? games,
    Map<String, dynamic>? extras,
    this.gamesInlineEmpty = false,
    this.tomlModified,
    this.hasToml = true,
    this.loadError,
  }) : games = games ?? <GameEntry>[],
       extras = extras ?? <String, dynamic>{};

  String get name => platform;
}

/// 把字节数格式化成便于阅读的文本（KB / MB / GB），未知时返回 `--`。
String formatBytes(int? bytes) {
  if (bytes == null || bytes < 0) return '--';
  if (bytes < 1024) return '$bytes B';
  const units = <String>['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = value >= 100 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

/// 目录访问权限的真实检测结果。
class DirectoryAccessResult {
  final bool exists;
  final bool canRead;
  final bool canWrite;
  final bool? manageGranted;
  final bool? legacyGranted;

  const DirectoryAccessResult({
    required this.exists,
    required this.canRead,
    required this.canWrite,
    this.manageGranted,
    this.legacyGranted,
  });

  bool get ok => exists && canRead && canWrite;
}

/// ScreenScraper 搜索结果（尚未下载媒体）。
class ScrapeCandidate {
  final String gameId;
  final String name;
  final String? description;
  final String? coverUrl;
  final String? coverFormat;
  final String? videoUrl;
  final String? videoFormat;

  /// 视频媒体类型（如 `video-normalized`、`video`），用于判断是否需要重新获取详情。
  final String? videoType;
  final String? region;
  final String? systemName;

  /// 开发商（`developpeur`）。
  final String? developer;

  /// 发售日期（`dates`，优先 jp、us）。
  final String? releaseDate;

  /// 附加媒体资源，键为 TOML 标签（wheel、box-texture 等）。
  final Map<String, ScrapeMedia> resources;

  /// 是否来自 `jeuInfos.php` 完整详情。搜索接口字段有限，需要补拉详情。
  final bool detailed;

  const ScrapeCandidate({
    required this.gameId,
    required this.name,
    this.description,
    this.coverUrl,
    this.coverFormat,
    this.videoUrl,
    this.videoFormat,
    this.videoType,
    this.region,
    this.systemName,
    this.developer,
    this.releaseDate,
    this.resources = const <String, ScrapeMedia>{},
    this.detailed = false,
  });

  /// 仅替换视频字段，保留其余候选信息（用于用详情里的归一化视频覆盖搜索结果）。
  ScrapeCandidate copyWithVideo({
    String? videoUrl,
    String? videoFormat,
    String? videoType,
  }) {
    return ScrapeCandidate(
      gameId: gameId,
      name: name,
      description: description,
      coverUrl: coverUrl,
      coverFormat: coverFormat,
      videoUrl: videoUrl ?? this.videoUrl,
      videoFormat: videoFormat ?? this.videoFormat,
      videoType: videoType ?? this.videoType,
      region: region,
      systemName: systemName,
      developer: developer,
      releaseDate: releaseDate,
      resources: resources,
      detailed: detailed,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'gameId': gameId,
    'name': name,
    'description': description,
    'coverUrl': coverUrl,
    'coverFormat': coverFormat,
    'videoUrl': videoUrl,
    'videoFormat': videoFormat,
    'videoType': videoType,
    'region': region,
    'systemName': systemName,
    'developer': developer,
    'releaseDate': releaseDate,
    'detailed': detailed,
    'resources': <String, dynamic>{
      for (final e in resources.entries) e.key: e.value.toJson(),
    },
  };

  factory ScrapeCandidate.fromJson(Map<dynamic, dynamic> map) =>
      ScrapeCandidate(
        gameId: (map['gameId'] ?? '').toString(),
        name: (map['name'] ?? '').toString(),
        description: map['description']?.toString(),
        coverUrl: map['coverUrl']?.toString(),
        coverFormat: map['coverFormat']?.toString(),
        videoUrl: map['videoUrl']?.toString(),
        videoFormat: map['videoFormat']?.toString(),
        videoType: map['videoType']?.toString(),
        region: map['region']?.toString(),
        systemName: map['systemName']?.toString(),
        developer: map['developer']?.toString(),
        releaseDate: map['releaseDate']?.toString(),
        detailed: map['detailed'] == true,
        resources: <String, ScrapeMedia>{
          if (map['resources'] is Map)
            for (final e in (map['resources'] as Map).entries)
              if (e.value is Map)
                e.key.toString(): ScrapeMedia.fromJson(e.value as Map),
        },
      );
}

/// 平台信息：显示名、别名、ScreenScraper 系统 ID 与常见 ROM 扩展名。
class PlatformInfo {
  final String name;
  final List<String> aliases;
  final int ssId;
  final List<String> extensions;

  const PlatformInfo(this.name, this.aliases, this.ssId, this.extensions);
}

/// 常见平台目录及对应的 ScreenScraper systemeid。
class PlatformCatalog {
  static const List<PlatformInfo> all = <PlatformInfo>[
    PlatformInfo(
      'FC',
      ['fc', 'nes', 'famicom', '红白机', '任天堂'],
      3,
      ['nes', 'fc', 'fds'],
    ),
    PlatformInfo(
      'SFC',
      ['sfc', 'snes', 'super nintendo', '超任'],
      4,
      ['sfc', 'snes', 'smc'],
    ),
    PlatformInfo('GB', ['gb', 'gameboy', 'game boy'], 9, ['gb']),
    PlatformInfo('GBC', ['gbc', 'gameboycolor', 'game boy color'], 10, ['gbc']),
    PlatformInfo(
      'GBA',
      ['gba', 'gameboyadvance', 'game boy advance'],
      12,
      ['gba'],
    ),
    PlatformInfo('N64', ['n64', 'nintendo64'], 14, ['n64', 'z64', 'v64']),
    PlatformInfo('NDS', ['nds', 'ds', 'nintendods'], 15, ['nds']),
    PlatformInfo('Wii', ['wii'], 16, ['iso', 'wbfs', 'rvz']),
    PlatformInfo('3DS', ['3ds'], 17, ['3ds', 'cci', 'cxi']),
    PlatformInfo('WiiU', ['wiiu', 'wii u'], 18, ['iso', 'wud', 'wux']),
    PlatformInfo(
      'MD',
      ['md', 'megadrive', 'genesis', 'genesis/megadrive'],
      1,
      ['md', 'gen', 'bin'],
    ),
    PlatformInfo('SMS', ['sms', 'mastersystem', 'master system'], 2, ['sms']),
    PlatformInfo('GG', ['gg', 'gamegear', 'game gear'], 21, ['gg']),
    PlatformInfo(
      'PSX',
      ['psx', 'ps1', 'playstation', 'playstation1'],
      57,
      ['bin', 'cue', 'chd', 'pbp', 'iso'],
    ),
    PlatformInfo(
      'PS2',
      ['ps2', 'playstation2'],
      58,
      ['iso', 'chd', 'bin', 'cue'],
    ),
    PlatformInfo('PSP', ['psp'], 61, ['iso', 'cso', 'chd', 'pbp']),
    PlatformInfo('Vita', ['vita', 'psvita', 'psv'], 62, ['iso', 'vpk']),
    PlatformInfo('NGC', ['ngc', 'gamecube', 'gc'], 13, ['iso', 'gcm', 'rvz']),
    PlatformInfo('Saturn', ['saturn', 'ss'], 22, ['bin', 'cue', 'chd', 'iso']),
    PlatformInfo(
      'DC',
      ['dc', 'dreamcast'],
      23,
      ['bin', 'cue', 'chd', 'gdi', 'iso'],
    ),
    PlatformInfo(
      'PCE',
      ['pce', 'pcengine', 'turbografx', 'turbo grafx'],
      31,
      ['pce', 'bin', 'cue'],
    ),
    PlatformInfo(
      'NeoGeo',
      ['neogeo', 'neogeo', 'ng'],
      142,
      ['zip', 'bin', 'iso'],
    ),
    PlatformInfo(
      'A2600',
      ['a2600', 'atari2600', 'atari 2600'],
      26,
      ['a26', 'bin'],
    ),
    PlatformInfo('MAME', ['mame', 'arcade', '街机'], 142, ['zip']),
  ];

  static PlatformInfo? byFolderName(String name) {
    final key = name.trim().toLowerCase();
    for (final info in all) {
      if (info.name.toLowerCase() == key) return info;
      if (info.aliases.any((a) => a.toLowerCase() == key)) return info;
    }
    // ES-DE / RetroArch 常见系统目录名（nes、n3ds、psvita、megadrive 等）
    final esdePlatform = PlatformExtensions.esdeAliases[key];
    if (esdePlatform != null) return byName(esdePlatform);
    return null;
  }

  static PlatformInfo? byName(String platformName) {
    final key = platformName.trim().toLowerCase();
    for (final info in all) {
      if (info.name.toLowerCase() == key) return info;
    }
    return null;
  }

  /// 可作为 ROM 识别的全部扩展名（合并 ES-DE 192 个平台 + 压缩格式）。
  static Set<String> get romExtensions => PlatformExtensions.all;

  /// 判断某个文件是否为 ROM。
  ///
  /// 压缩格式（zip/7z/rar 等）一律视为 ROM；其余扩展名匹配 ES-DE 平台扩展名表。
  static bool isRomFile(String filePath) {
    final ext = _extension(filePath);
    if (ext.isEmpty) return false;
    if (PlatformExtensions.archives.contains(ext)) return true;
    return PlatformExtensions.all.contains(ext);
  }

  /// 针对具体平台判断文件是否为 ROM（优先使用该平台的扩展名列表）。
  ///
  /// 识别顺序：压缩格式 -> 该平台扩展名 -> 全局扩展名 -> 兜底（非已知杂项文件即 ROM）。
  static bool isRomForPlatform(String filePath, String? platformName) {
    final ext = _extension(filePath);
    if (ext.isEmpty) return false;
    if (PlatformExtensions.archives.contains(ext)) return true;

    final info = platformName == null ? null : byFolderName(platformName);
    if (info != null) {
      final platformExts = PlatformExtensions.byPlatform[info.name];
      // 该平台明确的扩展名优先（如 Pico8 的 .png 就是合法 ROM）。
      if (platformExts != null && platformExts.contains(ext)) return true;
    }

    // 明确的非 ROM 文件（文档/图片/音视频/系统文件）直接排除。
    if (PlatformExtensions.nonRomExtensions.contains(ext)) return false;
    if (PlatformExtensions.all.contains(ext)) return true;

    // 兜底：平台目录内其余未知格式都按 ROM 处理，避免漏掉罕见格式。
    return true;
  }

  static String _extension(String filePath) {
    final name = filePath.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  static PlatformInfo? byExtension(String filePath) {
    final ext = _extension(filePath);
    if (ext.isEmpty || PlatformExtensions.archives.contains(ext)) return null;

    // 扩展名可能对应多个平台，交由目录名优先判断；这里只给出没有歧义的项。
    const unique = <String, String>{
      'nes': 'FC',
      'fds': 'FC',
      'unf': 'FC',
      'unif': 'FC',
      'sfc': 'SFC',
      'snes': 'SFC',
      'smc': 'SFC',
      'swc': 'SFC',
      'fig': 'SFC',
      'gb': 'GB',
      'gbc': 'GBC',
      'gba': 'GBA',
      'agb': 'GBA',
      'n64': 'N64',
      'z64': 'N64',
      'v64': 'N64',
      'ndd': 'N64',
      'nds': 'NDS',
      '3ds': '3DS',
      'cci': '3DS',
      'cxi': '3DS',
      'sms': 'SMS',
      'gg': 'GG',
      'pce': 'PCE',
      'md': 'MD',
      'gen': 'MD',
      'smd': 'MD',
      'gdi': 'DC',
      'vpk': 'Vita',
      'a26': 'A2600',
      'wbfs': 'Wii',
      'wud': 'WiiU',
      'wux': 'WiiU',
      'xci': 'Switch',
      'nsp': 'Switch',
      'chd': 'PSX',
      'pbp': 'PSP',
      'cso': 'PSP',
      'bin': 'PSX',
      'cue': 'PSX',
      'iso': 'PSX',
    };
    final name = unique[ext];
    if (name != null) return byName(name);

    for (final entry in PlatformExtensions.byPlatform.entries) {
      if (entry.value.contains(ext)) return byName(entry.key);
    }
    return null;
  }

  /// 根据目录名与 ROM 扩展名推断平台；目录名优先，扩展名按出现次数投票。
  static PlatformInfo? detectPlatform(
    String directoryName,
    Iterable<String> romPaths,
  ) {
    final byNameInfo = byFolderName(directoryName);
    if (byNameInfo != null) return byNameInfo;

    final votes = <String, int>{};
    for (final path in romPaths) {
      final info = byExtension(path);
      if (info != null) votes[info.name] = (votes[info.name] ?? 0) + 1;
    }
    if (votes.isEmpty) return null;
    final winner = votes.entries.reduce((a, b) => a.value >= b.value ? a : b);
    return byName(winner.key);
  }

  /// 根据目录名推断 ScreenScraper 系统 ID。
  ///
  /// 优先使用 `assets/screenscraper_systems.json`（由 systemesListe.php 生成，
  /// 覆盖更全）；未加载或未匹配时回退到内置平台表。
  static int? ssIdFor(String folderName) =>
      ScreenscraperSystems.resolveId(folderName) ??
      byFolderName(folderName)?.ssId;
}
