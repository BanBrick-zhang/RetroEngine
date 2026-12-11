import 'package:shared_preferences/shared_preferences.dart';

import '../models/resource_fields.dart';
import 'secure_store.dart';

/// 应用设置持久化。
class PreferencesService {
  static const _libraryPath = 'library_path';
  static const _ssUsername = 'ss_username';

  /// ScreenScraper 开发者 ID（非机密，可明文保存）。
  static const _ssDevId = 'ss_dev_id';
  static const _ssPassword = 'ss_password';
  static const _ssDevPassword = 'ss_dev_password';
  static const _language = 'preferred_language';
  static const _downloadCover = 'download_cover';
  static const _downloadVideo = 'download_video';
  static const _overwriteDescription = 'overwrite_description';
  static const _scrapeFields = 'scrape_fields';
  static const _autoId = 'auto_id';
  static const _renameRomOnSave = 'rename_rom_on_save';
  static const _renameMediaOnSave = 'rename_media_on_save';
  static const _translateKey = 'translate_key';
  static const _videoAutoPlayDelay = 'video_auto_play_delay';

  /// 旧版用 `0` 表示「不自动播放」，新版改用 `-1`，这里记录是否已迁移。
  static const _videoAutoPlayDelayMigrated = 'video_auto_play_delay_migrated';
  static const _libraryViewMode = 'library_view_mode';
  static const _detailViewMode = 'detail_view_mode';

  /// 主界面工作模式：edit（编辑）/ showcase（展示）。
  static const _appMode = 'app_mode';
  static const _scrapeIntervalMs = 'scrape_interval_ms';
  static const _favorites = 'favorite_games';

  /// 外观：明暗模式（system / light / dark）、主题色（ARGB）、字号倍率。
  static const _themeMode = 'theme_mode';
  static const _accentColor = 'accent_color';
  static const _fontScale = 'font_scale';

  /// 手柄按键提示：auto（检测到手柄后显示）/ always / off。
  static const _gamepadHint = 'gamepad_hint';

  /// 顶部「最近游玩」「收藏」分类是否显示。
  static const _showRecentCategory = 'show_recent_category';
  static const _showFavoriteCategory = 'show_favorite_category';

  static const _gridColumns = 'grid_columns';

  /// 主页面「选项」菜单是否常驻左侧（仅显示图标，点击直接进入对应界面）。
  static const _pinnedSideMenu = 'pinned_side_menu';

  /// 主界面右侧是否显示悬浮的后台任务进度竖条。
  static const _scrapeRail = 'scrape_rail_visible';

  /// 是否播放背景光斑动画（关闭即「简洁模式」，省电并降低发热）。
  static const _backgroundMotion = 'background_motion';

  /// 主界面自定义背景图的绝对路径（为空表示使用默认背景）。
  static const _bgImagePath = 'background_image_path';

  /// 自定义背景图的模糊度（0–100 百分比，0 即原图）。
  static const _bgImageBlur = 'background_image_blur';

  /// 游戏详情页同人图背景的模糊度（0–100 百分比，0 即原图）。
  static const _detailBlur = 'detail_background_blur';

  /// 游戏详情页是否用同人图铺底（默认开启）。
  static const _detailFanartBackdrop = 'detail_fanart_backdrop';

  /// 轮播视图下主界面背景是否跟随中间卡片的同人图（默认开启）。
  static const _carouselFollowBackdrop = 'carousel_follow_backdrop';

  /// 轮播视图卡片大小（占可用区域的百分比，60–100，默认 100）。
  static const _carouselCardScale = 'carousel_card_scale';

  /// 是否减少动态效果（无障碍设置）。
  static const _reduceMotion = 'reduce_motion';

  /// 按键音：手柄 / 键盘导航时是否播放点击反馈音。
  static const _uiSounds = 'ui_sounds_enabled';

  /// 媒体资源声音：简介视频、媒体轮播视频是否播放声音。
  static const _mediaSound = 'media_sound_enabled';

  /// 搜刮暂存是否本地持久化（设置 → 搜刮与翻译 → 搜刮选项）。
  static const _stagingPersist = 'staging_persist';

  /// 会话恢复：离开应用时的平台目录、选中游戏键与详情页打开标记。
  static const _sessionPlatform = 'session_platform_dir';
  static const _sessionGame = 'session_game_key';
  static const _sessionDetailOpen = 'session_detail_open';

  /// 首次启动向导完成标记。
  static const _onboardingDone = 'onboarding_done';

  /// 最近一次扫描完成时间（毫秒时间戳）。
  static const _lastScanMs = 'last_scan_ms';

  /// 动效强度：full / balanced / reduced / off。
  static const _motionLevel = 'motion_level';

  /// 配置备份的手动导出目录（为空表示使用应用默认目录）。
  static const _exportDir = 'backup_export_dir';

  /// 可导出 / 导入的设置项。
  ///
  /// 只包含「外观与行为」偏好：账号、密码、库目录、收藏与会话恢复数据属于
  /// 设备或个人数据，跨设备导入会带来隐私与路径失效问题，因此不在此列。
  static const List<String> exportableKeys = <String>[
    _themeMode,
    _accentColor,
    _fontScale,
    _motionLevel,
    _backgroundMotion,
    _bgImagePath,
    _bgImageBlur,
    _detailBlur,
    _detailFanartBackdrop,
    _carouselFollowBackdrop,
    _carouselCardScale,
    _reduceMotion,
    _gamepadHint,
    _showRecentCategory,
    _showFavoriteCategory,
    _gridColumns,
    _pinnedSideMenu,
    _scrapeRail,
    _downloadCover,
    _downloadVideo,
    _overwriteDescription,
    _scrapeFields,
    _autoId,
    _renameRomOnSave,
    _renameMediaOnSave,
    _videoAutoPlayDelay,
    _language,
    _scrapeIntervalMs,
    _libraryViewMode,
    _detailViewMode,
    _stagingPersist,
    _uiSounds,
    _mediaSound,
  ];

  static bool _boolOf(SharedPreferences prefs, String key, bool fallback) {
    final value = prefs.get(key);
    return value is bool ? value : fallback;
  }

  static int? _intOf(SharedPreferences prefs, String key) {
    final value = prefs.get(key);
    return value is int ? value : null;
  }

  static double _doubleOf(
    SharedPreferences prefs,
    String key,
    double fallback,
  ) {
    final value = prefs.get(key);
    if (value is double) return value;
    if (value is int) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  static Future<SharedPreferences> get _prefs =>
      SharedPreferences.getInstance();

  static Future<String?> get libraryPath async =>
      (await _prefs).getString(_libraryPath);
  static Future<void> setLibraryPath(String path) async =>
      (await _prefs).setString(_libraryPath, path);

  static Future<String?> get ssUsername async =>
      (await _prefs).getString(_ssUsername);
  static Future<void> setSsUsername(String value) async =>
      (await _prefs).setString(_ssUsername, value);

  /// ScreenScraper 开发者 ID：注册开发者账号后由官网下发，每个用户自带。
  static Future<String> get ssDevId async =>
      (await _prefs).getString(_ssDevId) ?? '';
  static Future<void> setSsDevId(String value) async =>
      (await _prefs).setString(_ssDevId, value);

  /// ScreenScraper 用户密码（加密存储）。
  static Future<String> get ssPassword async =>
      SecureStore.read(_ssPassword, legacyPrefsKey: _ssPassword);
  static Future<void> setSsPassword(String value) async =>
      SecureStore.write(_ssPassword, value, legacyPrefsKey: _ssPassword);

  /// ScreenScraper 开发者密码（加密存储）。
  static Future<String> get ssDevPassword async =>
      SecureStore.read(_ssDevPassword, legacyPrefsKey: _ssDevPassword);
  static Future<void> setSsDevPassword(String value) async =>
      SecureStore.write(_ssDevPassword, value, legacyPrefsKey: _ssDevPassword);

  static Future<String> get language async =>
      (await _prefs).getString(_language) ?? 'en';
  static Future<void> setLanguage(String value) async =>
      (await _prefs).setString(_language, value);

  static Future<bool> get downloadCover async =>
      _boolOf(await _prefs, _downloadCover, true);
  static Future<void> setDownloadCover(bool value) async =>
      (await _prefs).setBool(_downloadCover, value);

  static Future<bool> get downloadVideo async =>
      _boolOf(await _prefs, _downloadVideo, true);
  static Future<void> setDownloadVideo(bool value) async =>
      (await _prefs).setBool(_downloadVideo, value);

  static Future<bool> get overwriteDescription async =>
      _boolOf(await _prefs, _overwriteDescription, true);
  static Future<void> setOverwriteDescription(bool value) async =>
      (await _prefs).setBool(_overwriteDescription, value);

  /// 搜刮时需要获取并写入 TOML 的字段集合。
  ///
  /// 未保存过时按默认值（开发商、发行日期、box2D、简介、视频）返回，
  /// 并兼容旧版本单独保存的封面/视频/简介开关。
  static Future<Set<String>> get scrapeFields async {
    final prefs = await _prefs;
    final stored = prefs.getStringList(_scrapeFields);
    if (stored != null) {
      return stored.where(ResourceFields.all.contains).toSet();
    }
    final fields = <String>{...ResourceFields.defaults};
    if (!(_boolOf(prefs, _downloadCover, true))) {
      fields.remove(ResourceFields.cover);
    }
    if (!(_boolOf(prefs, _downloadVideo, true))) {
      fields.remove(ResourceFields.video);
    }
    if (!(_boolOf(prefs, _overwriteDescription, true))) {
      fields.remove(ResourceFields.description);
    }
    return fields;
  }

  static Future<void> setScrapeFields(Set<String> fields) async =>
      (await _prefs).setStringList(_scrapeFields, fields.toList());

  static Future<bool> get autoId async => _boolOf(await _prefs, _autoId, true);
  static Future<void> setAutoId(bool value) async =>
      (await _prefs).setBool(_autoId, value);

  /// 保存时是否把 ROM 文件重命名为游戏名（保留扩展名）。
  ///
  /// 默认开启：改名后 ROM 与 `media/游戏名/` 目录保持一致，
  /// 避免 TOML 中的 `file`/`cover` 与磁盘实际文件名脱节。
  static Future<bool> get renameRomOnSave async =>
      _boolOf(await _prefs, _renameRomOnSave, true);
  static Future<void> setRenameRomOnSave(bool value) async =>
      (await _prefs).setBool(_renameRomOnSave, value);

  /// 保存时是否把 media 媒体目录重命名为游戏名。
  static Future<bool> get renameMediaOnSave async =>
      _boolOf(await _prefs, _renameMediaOnSave, true);
  static Future<void> setRenameMediaOnSave(bool value) async =>
      (await _prefs).setBool(_renameMediaOnSave, value);

  /// 视频小窗自动播放延迟（秒）：`-1` 不自动播放，`0` 立即播放。
  ///
  /// 旧版本用 `0` 表示「不自动播放」。升级后 `0` 的含义变成「立即播放」，
  /// 所以首次读取时把旧值一次性迁移成 `-1`，避免老用户升级后突然自动播放。
  static Future<int> get videoAutoPlayDelay async {
    final prefs = await _prefs;
    final value = _intOf(prefs, _videoAutoPlayDelay);
    if (prefs.getBool(_videoAutoPlayDelayMigrated) ?? false) {
      return value ?? 2;
    }
    await prefs.setBool(_videoAutoPlayDelayMigrated, true);
    if (value == null) return 2;
    if (value == 0) {
      await prefs.setInt(_videoAutoPlayDelay, -1);
      return -1;
    }
    return value;
  }

  static Future<void> setVideoAutoPlayDelay(int seconds) async {
    await (await _prefs).setInt(_videoAutoPlayDelay, seconds);
  }

  /// 游戏库首页的展示模式：`list` / `grid` / `carousel`。
  static Future<String> get libraryViewMode async =>
      (await _prefs).getString(_libraryViewMode) ?? 'grid';
  static Future<void> setLibraryViewMode(String value) async {
    await (await _prefs).setString(_libraryViewMode, value);
  }

  /// 游戏详情页的展示模式：`list` / `carousel`。
  static Future<String> get detailViewMode async =>
      (await _prefs).getString(_detailViewMode) ?? 'list';
  static Future<void> setDetailViewMode(String value) async {
    await (await _prefs).setString(_detailViewMode, value);
  }

  /// 主界面工作模式：`edit`（编辑）/ `showcase`（展示）。
  static Future<String> get appMode async =>
      (await _prefs).getString(_appMode) ?? 'showcase';
  static Future<void> setAppMode(String value) async {
    await (await _prefs).setString(_appMode, value);
  }

  /// 翻译服务 API Key（加密存储）。
  static Future<String> get translateKey async =>
      SecureStore.read(_translateKey, legacyPrefsKey: _translateKey);
  static Future<void> setTranslateKey(String value) async =>
      SecureStore.write(_translateKey, value, legacyPrefsKey: _translateKey);

  static const List<String> credentialKeys = <String>[
    _ssUsername,
    _ssDevId,
    _ssPassword,
    _ssDevPassword,
    _translateKey,
  ];

  /// 收集当前账号 / 服务凭据，供配置备份一起导出。
  static Future<Map<String, String>> exportCredentials() async =>
      <String, String>{
        _ssUsername: (await ssUsername) ?? '',
        _ssDevId: await ssDevId,
        _ssPassword: await ssPassword,
        _ssDevPassword: await ssDevPassword,
        _translateKey: await translateKey,
      };

  /// 写入备份里的服务凭据，返回实际写入的条目数。
  ///
  /// 空字符串视为「备份里没填」，保留设备上已有的值，避免一份残缺备份把
  /// 已经登录好的账号清空。
  static Future<int> importCredentials(Map<dynamic, dynamic> values) async {
    var applied = 0;
    Future<void> apply(String key, Future<void> Function(String) setter) async {
      final value = values[key];
      if (value is! String || value.isEmpty) return;
      await setter(value);
      applied++;
    }

    await apply(_ssUsername, setSsUsername);
    await apply(_ssDevId, setSsDevId);
    await apply(_ssPassword, setSsPassword);
    await apply(_ssDevPassword, setSsDevPassword);
    await apply(_translateKey, setTranslateKey);
    return applied;
  }

  /// 后台搜刮每个任务之间的间隔（毫秒），用于给接口限速。
  static Future<int> get scrapeIntervalMs async =>
      _intOf(await _prefs, _scrapeIntervalMs) ?? 700;
  static Future<void> setScrapeIntervalMs(int value) async =>
      (await _prefs).setInt(_scrapeIntervalMs, value);

  static Future<List<String>> get favorites async =>
      (await _prefs).getStringList(_favorites) ?? <String>[];

  static Future<void> setFavorites(List<String> keys) async {
    await (await _prefs).setStringList(_favorites, keys);
  }

  /// 顶部「最近游玩」分类是否显示（默认显示）。
  static Future<bool> get showRecentCategory async =>
      _boolOf(await _prefs, _showRecentCategory, true);
  static Future<void> setShowRecentCategory(bool value) async {
    await (await _prefs).setBool(_showRecentCategory, value);
  }

  /// 顶部「收藏」分类是否显示（默认显示）。
  static Future<bool> get showFavoriteCategory async =>
      _boolOf(await _prefs, _showFavoriteCategory, true);
  static Future<void> setShowFavoriteCategory(bool value) async {
    await (await _prefs).setBool(_showFavoriteCategory, value);
  }

  static Future<int> get gridColumns async {
    final value = _intOf(await _prefs, _gridColumns) ?? 0;
    // 只接受合理范围，避免被外部写入的异常值撑坏布局。
    return value < 0 || value > 8 ? 0 : value;
  }

  static Future<void> setGridColumns(int value) async =>
      (await _prefs).setInt(_gridColumns, value);

  /// 主页面「选项」菜单是否常驻左侧（默认关闭，使用弹窗）。
  static Future<bool> get pinnedSideMenu async =>
      _boolOf(await _prefs, _pinnedSideMenu, false);
  static Future<void> setPinnedSideMenu(bool value) async =>
      (await _prefs).setBool(_pinnedSideMenu, value);

  /// 主界面右侧是否显示后台任务进度竖条（默认显示）。
  static Future<bool> get scrapeRailVisible async =>
      _boolOf(await _prefs, _scrapeRail, true);
  static Future<void> setScrapeRailVisible(bool value) async =>
      (await _prefs).setBool(_scrapeRail, value);

  // ---------------------------------------------------------------------------
  // 外观 / 可读性
  // ---------------------------------------------------------------------------

  /// 明暗模式：`system`（默认，跟随系统）/ `light` / `dark`。
  static Future<String> get themeMode async =>
      (await _prefs).getString(_themeMode) ?? 'system';
  static Future<void> setThemeMode(String value) async {
    await (await _prefs).setString(_themeMode, value);
  }

  /// 主题色（ARGB 整数），默认石墨 #5B6B85。
  static Future<int> get accentColor async =>
      _intOf(await _prefs, _accentColor) ?? 0xFF5B6B85;
  static Future<void> setAccentColor(int value) async {
    await (await _prefs).setInt(_accentColor, value);
  }

  /// 应用内字号倍率（1.0 为标准），与系统字号相乘后生效。
  static Future<double> get fontScale async =>
      _doubleOf(await _prefs, _fontScale, 1.0);
  static Future<void> setFontScale(double value) async {
    await (await _prefs).setDouble(_fontScale, value);
  }

  /// 手柄按键提示：`auto`（检测到手柄后显示，默认）/ `always` / `off`。
  static Future<String> get gamepadHint async =>
      (await _prefs).getString(_gamepadHint) ?? 'auto';
  static Future<void> setGamepadHint(String value) async {
    await (await _prefs).setString(_gamepadHint, value);
  }

  /// 是否播放背景光斑动画（默认开启；关闭后背景静止）。
  static Future<bool> get backgroundMotion async =>
      _boolOf(await _prefs, _backgroundMotion, true);
  static Future<void> setBackgroundMotion(bool value) async {
    await (await _prefs).setBool(_backgroundMotion, value);
  }

  /// 按键音开关（默认开启：掌机导航时给一点声音反馈）。
  static Future<bool> get uiSoundsEnabled async =>
      _boolOf(await _prefs, _uiSounds, true);

  static Future<void> setUiSoundsEnabled(bool value) async =>
      (await _prefs).setBool(_uiSounds, value);

  /// 媒体资源声音开关（默认开启）。关闭后视频仍然播放，只是静音。
  static Future<bool> get mediaSoundEnabled async =>
      _boolOf(await _prefs, _mediaSound, true);

  static Future<void> setMediaSoundEnabled(bool value) async =>
      (await _prefs).setBool(_mediaSound, value);

  /// 搜刮暂存是否本地持久化（默认开启）。关闭后暂存只在本次会话有效。
  static Future<bool> get stagingPersist async =>
      _boolOf(await _prefs, _stagingPersist, true);
  static Future<void> setStagingPersist(bool value) async =>
      (await _prefs).setBool(_stagingPersist, value);

  // ---------------------------------------------------------------- 会话恢复

  /// 离开时的平台目录（跨冷启动回到同一平台）。
  static Future<String?> get sessionPlatform async =>
      (await _prefs).getString(_sessionPlatform);
  static Future<void> setSessionPlatform(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_sessionPlatform);
    } else {
      await prefs.setString(_sessionPlatform, value);
    }
  }

  /// 离开时选中 / 打开的游戏键（uuid，老数据退回 ROM 文件名）。
  static Future<String?> get sessionGameKey async =>
      (await _prefs).getString(_sessionGame);
  static Future<void> setSessionGameKey(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_sessionGame);
    } else {
      await prefs.setString(_sessionGame, value);
    }
  }

  /// 离开时是否停留在游戏详情页（冷启动后直接回到详情页）。
  static Future<bool> get sessionDetailOpen async =>
      _boolOf(await _prefs, _sessionDetailOpen, false);
  static Future<void> setSessionDetailOpen(bool value) async =>
      (await _prefs).setBool(_sessionDetailOpen, value);

  /// 主界面自定义背景图路径，null 表示使用默认渐变背景。
  ///
  /// 路径属于设备本地数据，跨设备导入后会失效，因此读取时需要校验文件
  /// 是否仍然存在（见 `AppTheme` 的背景渲染），不存在即回落到默认背景。
  static Future<String?> get backgroundImage async {
    final value = (await _prefs).getString(_bgImagePath);
    if (value == null || value.isEmpty) return null;
    return value;
  }

  static Future<void> setBackgroundImage(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_bgImagePath);
    } else {
      await prefs.setString(_bgImagePath, value);
    }
  }

  /// 自定义背景图模糊度（0–100 百分比），默认 60，0 表示原图不模糊。
  static Future<double> get backgroundImageBlur async =>
      _doubleOf(await _prefs, _bgImageBlur, 60).clamp(0.0, 100.0).toDouble();
  static Future<void> setBackgroundImageBlur(double value) async =>
      (await _prefs).setDouble(
        _bgImageBlur,
        value.clamp(0.0, 100.0).toDouble(),
      );

  /// 游戏详情页背景模糊度（0–100 百分比），默认 60，0 表示原图不模糊。
  static Future<double> get gameDetailBlur async =>
      _doubleOf(await _prefs, _detailBlur, 60).clamp(0.0, 100.0).toDouble();
  static Future<void> setGameDetailBlur(double value) async =>
      (await _prefs).setDouble(_detailBlur, value.clamp(0.0, 100.0).toDouble());

  /// 详情页是否用同人图铺底，默认开启。
  static Future<bool> get gameDetailFanartBackdrop async =>
      _boolOf(await _prefs, _detailFanartBackdrop, true);
  static Future<void> setGameDetailFanartBackdrop(bool value) async =>
      (await _prefs).setBool(_detailFanartBackdrop, value);

  /// 轮播视图下背景是否随卡片同人图变化（默认开启）。
  static Future<bool> get carouselFollowBackdrop async =>
      _boolOf(await _prefs, _carouselFollowBackdrop, true);
  static Future<void> setCarouselFollowBackdrop(bool value) async =>
      (await _prefs).setBool(_carouselFollowBackdrop, value);

  /// 轮播视图卡片大小（占可用区域的百分比，60–100），默认 100 即铺满。
  static Future<double> get carouselCardScale async => _doubleOf(
    await _prefs,
    _carouselCardScale,
    100,
  ).clamp(60.0, 100.0).toDouble();
  static Future<void> setCarouselCardScale(double value) async => (await _prefs)
      .setDouble(_carouselCardScale, value.clamp(60.0, 100.0).toDouble());

  /// 是否减少动态效果（默认关闭；开启后转场/加载/背景动画全部静止）。
  static Future<bool> get reduceMotion async =>
      _boolOf(await _prefs, _reduceMotion, false);
  static Future<void> setReduceMotion(bool value) async {
    await (await _prefs).setBool(_reduceMotion, value);
  }

  static Future<bool> get onboardingDone async =>
      _boolOf(await _prefs, _onboardingDone, false);
  static Future<void> setOnboardingDone(bool value) async =>
      (await _prefs).setBool(_onboardingDone, value);

  /// 最近一次成功扫描完成的时间（毫秒时间戳）。
  static Future<int?> get lastScanMs async => _intOf(await _prefs, _lastScanMs);
  static Future<void> setLastScanMs(int? value) async {
    final prefs = await _prefs;
    if (value == null) {
      await prefs.remove(_lastScanMs);
    } else {
      await prefs.setInt(_lastScanMs, value);
    }
  }

  /// 动效强度：`full`（默认）/ `balanced` / `reduced` / `off`。
  ///
  /// 旧版本用 [reduceMotion] 与 [backgroundMotion] 两个布尔表达同一件事，
  /// 读取时会做兼容映射，写入时同时更新旧键，保证老版本降级也能读懂。
  static Future<String> get motionLevel async {
    final stored = (await _prefs).getString(_motionLevel);
    if (stored != null && stored.isNotEmpty) return stored;
    if (_boolOf(await _prefs, _reduceMotion, false)) return 'reduced';
    if (!(_boolOf(await _prefs, _backgroundMotion, true))) return 'balanced';
    return 'full';
  }

  static Future<void> setMotionLevel(String value) async {
    final prefs = await _prefs;
    await prefs.setString(_motionLevel, value);
    // 兼容写入旧键：reduced/off 视为「减少动效」。
    final reduced = value == 'reduced' || value == 'off';
    await prefs.setBool(_reduceMotion, reduced);
    await prefs.setBool(_backgroundMotion, value == 'full');
  }

  static Future<String?> get backupExportDir async {
    final value = (await _prefs).getString(_exportDir);
    return (value == null || value.isEmpty) ? null : value;
  }

  static Future<void> setBackupExportDir(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_exportDir);
    } else {
      await prefs.setString(_exportDir, value);
    }
  }
}
