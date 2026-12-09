import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/cloud_save.dart';
import '../models/profile_sync.dart';
import '../models/resource_fields.dart';
import 'emulator_save_service.dart';
import 'profile_change_bus.dart';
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
  static const _videoAutoPlayDelayMigrated =
      'video_auto_play_delay_migrated';
  static const _libraryViewMode = 'library_view_mode';
  static const _detailViewMode = 'detail_view_mode';
  static const _webdavUrl = 'cloud_webdav_url';
  static const _webdavUser = 'cloud_webdav_user';
  static const _webdavPassword = 'cloud_webdav_password';
  static const _webdavRoot = 'cloud_webdav_root';
  static const _cloudSaveFolders = 'cloud_save_folders';
  static const _cloudSaveAutoSync = 'cloud_save_auto_sync';
  static const _cloudSaveConflictPolicy = 'cloud_save_conflict_policy';
  static const _cloudSaveMaxBackups = 'cloud_save_max_backups';
  static const _cloudSaveSnapshots = 'cloud_save_snapshots';
  static const _cloudSaveBindings = 'cloud_save_bindings';
  static const _cloudSaveConflicts = 'cloud_save_conflicts';
  static const _cloudSaveWifiOnly = 'cloud_save_wifi_only';
  static const _cloudSaveOnlyWhenChanged = 'cloud_save_only_when_changed';
  static const _cloudSaveNotify = 'cloud_save_notify';
  static const _scrapeIntervalMs = 'scrape_interval_ms';
  static const _emulatorConfigs = 'emulator_configs';

  /// 收藏的游戏稳定 ID 列表（gameKey）。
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

  /// 主页面是否显示「已安装应用」分类（默认显示）。
  static const _showAppsCategory = 'show_apps_category';

  /// 网格视图每行卡片数：0 表示按屏幕宽度自动计算。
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

  /// 配置备份的手动导出目录（为空表示使用应用默认目录）。
  static const _exportDir = 'backup_export_dir';

  /// 是否减少动态效果（无障碍设置）。
  static const _reduceMotion = 'reduce_motion';

  /// 是否开启双屏异显（副屏展示额外内容，仅本机生效）。
  static const _dualScreen = 'dual_screen_enabled';

  /// 按键音：手柄 / 键盘导航时是否播放点击反馈音。
  static const _uiSounds = 'ui_sounds_enabled';

  /// 媒体资源声音：简介视频、媒体轮播视频是否播放声音。
  static const _mediaSound = 'media_sound_enabled';

  /// 首次启动向导完成标记。
  static const _onboardingDone = 'onboarding_done';

  /// 最近一次扫描完成时间（毫秒时间戳）。
  static const _lastScanMs = 'last_scan_ms';

  /// 动效强度：full / balanced / reduced / off。
  static const _motionLevel = 'motion_level';

  /// 手柄按键映射（JSON）。
  static const _gamepadBindings = 'gamepad_bindings';

  /// 可导出 / 导入的设置项。
  ///
  /// 只包含「外观与行为」偏好：账号、密码、库目录、收藏与游玩统计属于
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
    _gamepadBindings,
    _showRecentCategory,
    _showFavoriteCategory,
    _showAppsCategory,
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
    _emulatorConfigs,
    _gameEmulatorOverrides,
    _cloudSaveAutoSync,
    _cloudSaveConflictPolicy,
    _cloudSaveMaxBackups,
    _cloudSaveWifiOnly,
    _cloudSaveOnlyWhenChanged,
    _cloudSaveNotify,
    _playtimeMinSessionSeconds,
    _playtimeMaxSessionMinutes,
    _dualScreen,
    _uiSounds,
    _mediaSound,
  ];

  /// 全部游戏的游玩统计（JSON）：游戏稳定 ID -> 统计对象。
  static const _playStats = 'play_stats';

  /// 当前进行中的会话快照（JSON），用于应用被系统杀死后的时长恢复。
  static const _activePlaySession = 'active_play_session';

  /// 按日游玩活动（JSON）：日期 -> 游戏键 -> 毫秒数，供生涯页图表使用。
  static const _playDailyActivity = 'play_daily_activity';

  /// 短于该秒数的会话视为误启动，不计入统计。
  static const _playtimeMinSessionSeconds = 'playtime_min_session_seconds';

  /// 单次会话的计时上限（分钟），防止忘记退出 / 挂机导致时长虚高。
  static const _playtimeMaxSessionMinutes = 'playtime_max_session_minutes';

  /// 是否已经提示过「使用情况访问」权限（只提示一次）。
  static const _playtimeUsagePrompted = 'playtime_usage_prompted';

  /// 应用账号用户名（基于 WebDAV 登录）。
  static const _accountUsername = 'account_username';

  /// 应用账号自己的密码，与云存档的 WebDAV 密码相互独立。
  static const _accountPassword = 'account_password';

  /// 账号最近一次云端备份时间（毫秒时间戳）。
  static const _accountLastBackupMs = 'account_last_backup_ms';

  /// 本机设备标识与显示名（多设备同步用）。
  static const _deviceId = 'sync_device_id';
  static const _deviceName = 'sync_device_name';

  /// 设置（收藏 / 分类 / 界面 / 模拟器）最近一次同步时间。
  static const _profileSyncMs = 'profile_sync_ms';

  /// 本机设置最近一次真正被改动的时间（毫秒时间戳）。
  ///
  /// 与 [_profileSyncMs] 配合判断「谁更新」：两端都自上次同步后改过时，
  /// 用这两个时间戳决定自动同步采用哪一端，而不是无条件让云端覆盖本机。
  static const _profileLocalChangeMs = 'profile_local_change_ms';

  /// 参与同步的设置范围（逗号分隔的 scope 名）。
  static const _profileSyncScopes = 'profile_sync_scopes';

  /// 设置同步的冲突合并记录（JSON）。
  static const _profileConflicts = 'profile_conflicts';

  /// 是否在设置变更后自动同步（默认开启）。
  static const _profileAutoSync = 'profile_auto_sync';

  /// 自动同步是否只在 Wi-Fi 下进行（默认关闭）。
  static const _profileWifiOnly = 'profile_wifi_only';

  /// 各账号最近一次同步成功时的内容哈希（JSON：username -> hash）。
  ///
  /// 用哈希而不是时间戳判断脏数据：时间戳无法区分「真的改了」和
  /// 「应用了远端值后又写回同样内容」。
  static const _profileSyncedHashes = 'profile_synced_hashes';

  /// 最近一次同步报告（JSON）。
  static const _profileLastReport = 'profile_last_report';

  /// 读取删除墓碑：`'范围|键'` -> 删除时间戳（毫秒）。
  static Future<Map<String, int>> get profileDeletedEntries async {
    final raw = (await _prefs).getString(_profileDeletedEntries);
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, int>{};
      final result = <String, int>{};
      decoded.forEach((key, value) {
        final ms = value is int
            ? value
            : int.tryParse(value?.toString() ?? '');
        if (ms != null && ms > 0) result[key.toString()] = ms;
      });
      return result;
    } catch (_) {
      return <String, int>{};
    }
  }

  static Future<void> setProfileDeletedEntries(Map<String, int> value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_profileDeletedEntries);
    } else {
      await prefs.setString(_profileDeletedEntries, jsonEncode(value));
    }
  }

  /// 记下一条删除墓碑（`scope` 用同步范围名，如 `emulators`）。
  ///
  /// 写设置是高频动作，这里只在真的删过东西时落盘，且条目有上限，
  /// 避免时间戳无限增长。
  static Future<void> markProfileEntryDeleted(String scope, String key) async {
    if (key.isEmpty) return;
    final entries = await profileDeletedEntries;
    final id = '$scope|$key';
    entries[id] = DateTime.now().millisecondsSinceEpoch;
    if (entries.length > 400) {
      final ordered = entries.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      ordered.removeRange(0, ordered.length - 400);
      entries
        ..clear()
        ..addAll({for (final e in ordered) e.key: e.value});
    }
    await setProfileDeletedEntries(entries);
  }

  /// 撤销删除墓碑：用户又把同一个键设了值，历史删除记录就该作废。
  static Future<void> clearProfileEntryDeleted(String scope, String key) async {
    if (key.isEmpty) return;
    final entries = await profileDeletedEntries;
    if (entries.remove('$scope|$key') == null) return;
    await setProfileDeletedEntries(entries);
  }

  /// 批量丢弃已过期的墓碑（`maxAge` 之外的不再有意义）。
  static Future<void> pruneProfileDeletedEntries(Duration maxAge) async {
    final entries = await profileDeletedEntries;
    if (entries.isEmpty) return;
    final cutoff = DateTime.now().subtract(maxAge).millisecondsSinceEpoch;
    // 用 <=：时间戳精确到毫秒，刚写入的墓碑与同一毫秒算出的 cutoff 相等，
    // 严格小于会让「刚好到期」的那条永远清不掉。
    entries.removeWhere((_, value) => value <= cutoff);
    await setProfileDeletedEntries(entries);
  }

  /// 上次退出时还有未 push 的改动，启动后补同步。
  static const _profilePendingAuto = 'profile_pending_auto';

  /// 已被用户移除的设备 ID：导入云端统计时跳过它们的归属，
  /// 避免「删了又回来」。
  static const _profileForgottenDevices = 'profile_forgotten_devices';

  /// 用户主动删除过的按键条目（墓碑）：`'范围|键'` -> 删除时间戳（毫秒）。
  ///
  /// 设置同步的 merge 方向是「两端独有 key 都保留」的并集，删除本身不留痕迹，
  /// 于是云端残留的旧条目会在下一次合并时把用户刚清掉的值带回来（典型现象：
  /// 游戏库里清除某平台的默认模拟器，过一会儿又变回来了）。这里记下删除时间，
  /// 合并时据此判定「对端那条是历史残留」还是「对方后来又真的设过」。
  static const _profileDeletedEntries = 'profile_deleted_entries';

  /// 游戏级模拟器覆盖（JSON）：gameKey -> {emulator, core, args}。
  static const _gameEmulatorOverrides = 'game_emulator_overrides';

  /// 类型安全的读取：配置被外部改写（如导入了类型不符的值）时回落默认，
  /// 而不是让 `getBool` / `getDouble` 抛类型错误导致页面白屏。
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
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 游戏库首页的展示模式：`list` / `grid` / `carousel`。
  static Future<String> get libraryViewMode async =>
      (await _prefs).getString(_libraryViewMode) ?? 'grid';
  static Future<void> setLibraryViewMode(String value) async {
    await (await _prefs).setString(_libraryViewMode, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 游戏详情页的展示模式：`list` / `carousel`。
  static Future<String> get detailViewMode async =>
      (await _prefs).getString(_detailViewMode) ?? 'list';
  static Future<void> setDetailViewMode(String value) async {
    await (await _prefs).setString(_detailViewMode, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 翻译服务 API Key（加密存储）。
  static Future<String> get translateKey async =>
      SecureStore.read(_translateKey, legacyPrefsKey: _translateKey);
  static Future<void> setTranslateKey(String value) async =>
      SecureStore.write(_translateKey, value, legacyPrefsKey: _translateKey);

  // ---------------------------------------------------------------------------
  // 云存档 / WebDAV
  // ---------------------------------------------------------------------------

  static Future<String> get webdavUrl async =>
      (await _prefs).getString(_webdavUrl) ?? '';
  static Future<void> setWebdavUrl(String value) async =>
      (await _prefs).setString(_webdavUrl, value);

  static Future<String> get webdavUsername async =>
      (await _prefs).getString(_webdavUser) ?? '';
  static Future<void> setWebdavUsername(String value) async =>
      (await _prefs).setString(_webdavUser, value);

  /// WebDAV 密码（加密存储，不进入 SharedPreferences 与系统备份）。
  static Future<String> get webdavPassword async =>
      SecureStore.read(_webdavPassword, legacyPrefsKey: _webdavPassword);
  static Future<void> setWebdavPassword(String value) async =>
      SecureStore.write(
        _webdavPassword,
        value,
        legacyPrefsKey: _webdavPassword,
      );

  static Future<String> get webdavRoot async =>
      (await _prefs).getString(_webdavRoot) ?? 'RetroEngine';
  static Future<void> setWebdavRoot(String value) async =>
      (await _prefs).setString(_webdavRoot, value);

  // ---------------------------------------------------------------------------
  // 账号 / 服务凭据导出
  // ---------------------------------------------------------------------------

  /// 凭据类配置的键：密码存在安全存储（[SecureStore]）里，不能像普通偏好
  /// 那样直接从 [SharedPreferences] 读出，导出 / 导入时单独打包。
  static const List<String> credentialKeys = <String>[
    _ssUsername,
    _ssDevId,
    _ssPassword,
    _ssDevPassword,
    _translateKey,
    _webdavUrl,
    _webdavUser,
    _webdavPassword,
    _webdavRoot,
  ];

  /// 收集当前账号 / 服务凭据，供配置备份一起导出。
  static Future<Map<String, String>> exportCredentials() async =>
      <String, String>{
        _ssUsername: (await ssUsername) ?? '',
        _ssDevId: await ssDevId,
        _ssPassword: await ssPassword,
        _ssDevPassword: await ssDevPassword,
        _translateKey: await translateKey,
        _webdavUrl: await webdavUrl,
        _webdavUser: await webdavUsername,
        _webdavPassword: await webdavPassword,
        _webdavRoot: await webdavRoot,
      };

  /// 写入备份里的账号 / 服务凭据，返回实际写入的条目数。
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
    await apply(_webdavUrl, setWebdavUrl);
    await apply(_webdavUser, setWebdavUsername);
    await apply(_webdavPassword, setWebdavPassword);
    await apply(_webdavRoot, setWebdavRoot);
    return applied;
  }

  /// 云同步的存档目录列表。
  ///
  /// 读取时按真实路径去重：`/sdcard/x` 与 `/storage/emulated/0/x` 是同一个
  /// 目录，历史数据里可能同时存在，重复会让自动同步对同一目录跑两遍。
  static Future<List<CloudSaveFolder>> get cloudSaveFolders async =>
      EmulatorSaveService.dedupeFolders(
        decodeFolders((await _prefs).getString(_cloudSaveFolders)),
      );

  static Future<void> setCloudSaveFolders(
    List<CloudSaveFolder> folders,
  ) async =>
      (await _prefs).setString(_cloudSaveFolders, encodeFolders(folders));

  /// 启动应用时自动执行一次双向同步。
  static Future<bool> get cloudSaveAutoSync async =>
      _boolOf(await _prefs, _cloudSaveAutoSync, false);
  static Future<void> setCloudSaveAutoSync(bool value) async =>
      (await _prefs).setBool(_cloudSaveAutoSync, value);

  static Future<String> get cloudSaveConflictPolicy async =>
      (await _prefs).getString(_cloudSaveConflictPolicy) ??
      ConflictPolicy.keepBoth.name;
  static Future<void> setCloudSaveConflictPolicy(String value) async =>
      (await _prefs).setString(_cloudSaveConflictPolicy, value);

  /// 每个目录保留的本地备份份数（按时间倒序）。
  static Future<int> get cloudSaveMaxBackups async =>
      _intOf(await _prefs, _cloudSaveMaxBackups) ?? 5;
  static Future<void> setCloudSaveMaxBackups(int value) async =>
      (await _prefs).setInt(_cloudSaveMaxBackups, value);

  /// 同步时间戳快照（JSON），用于判断哪一端发生了修改。
  static Future<String?> get cloudSaveSnapshots async =>
      (await _prefs).getString(_cloudSaveSnapshots);
  static Future<void> setCloudSaveSnapshots(String value) async =>
      (await _prefs).setString(_cloudSaveSnapshots, value);

  /// 「游戏 → 存档文件」映射（JSON）。为空表示尚未建立任何映射。
  static Future<String?> get cloudSaveBindings async =>
      (await _prefs).getString(_cloudSaveBindings);
  static Future<void> setCloudSaveBindings(String value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_cloudSaveBindings);
    } else {
      await prefs.setString(_cloudSaveBindings, value);
    }
  }

  /// 同步冲突记录（JSON）。
  static Future<String?> get cloudSaveConflicts async =>
      (await _prefs).getString(_cloudSaveConflicts);
  static Future<void> setCloudSaveConflicts(String value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_cloudSaveConflicts);
    } else {
      await prefs.setString(_cloudSaveConflicts, value);
    }
  }

  /// 自动同步只在 Wi-Fi 下执行（默认开启，避免移动数据偷跑）。
  static Future<bool> get cloudSaveWifiOnly async =>
      _boolOf(await _prefs, _cloudSaveWifiOnly, true);
  static Future<void> setCloudSaveWifiOnly(bool value) async =>
      (await _prefs).setBool(_cloudSaveWifiOnly, value);

  /// 自动同步只在检测到存档变化时执行（默认开启）。
  static Future<bool> get cloudSaveOnlyWhenChanged async =>
      _boolOf(await _prefs, _cloudSaveOnlyWhenChanged, true);
  static Future<void> setCloudSaveOnlyWhenChanged(bool value) async =>
      (await _prefs).setBool(_cloudSaveOnlyWhenChanged, value);

  /// 同步结束后是否在通知栏展示结果（默认开启）。
  static Future<bool> get cloudSaveNotifyResult async =>
      _boolOf(await _prefs, _cloudSaveNotify, true);
  static Future<void> setCloudSaveNotifyResult(bool value) async =>
      (await _prefs).setBool(_cloudSaveNotify, value);

  /// 后台搜刮每个任务之间的间隔（毫秒），用于给接口限速。
  static Future<int> get scrapeIntervalMs async =>
      _intOf(await _prefs, _scrapeIntervalMs) ?? 700;
  static Future<void> setScrapeIntervalMs(int value) async =>
      (await _prefs).setInt(_scrapeIntervalMs, value);

  /// 各平台默认模拟器配置（JSON）：平台名 -> 配置对象。
  static Future<String?> get emulatorConfigs async =>
      (await _prefs).getString(_emulatorConfigs);
  static Future<void> setEmulatorConfigs(String value) async {
    await (await _prefs).setString(_emulatorConfigs, value);
    ProfileChangeBus.instance.mark(SyncScope.emulators);
  }

  // ---------------------------------------------------------------------------
  // 收藏与首页分类
  // ---------------------------------------------------------------------------

  /// 收藏的游戏稳定 ID（gameKey）列表。
  static Future<List<String>> get favorites async =>
      (await _prefs).getStringList(_favorites) ?? <String>[];

  static Future<void> setFavorites(List<String> keys) async {
    await (await _prefs).setStringList(_favorites, keys);
    ProfileChangeBus.instance.mark(SyncScope.favorites);
  }

  /// 顶部「最近游玩」分类是否显示（默认显示）。
  static Future<bool> get showRecentCategory async =>
      _boolOf(await _prefs, _showRecentCategory, true);
  static Future<void> setShowRecentCategory(bool value) async {
    await (await _prefs).setBool(_showRecentCategory, value);
    ProfileChangeBus.instance.mark(SyncScope.categories);
  }

  /// 顶部「收藏」分类是否显示（默认显示）。
  static Future<bool> get showFavoriteCategory async =>
      _boolOf(await _prefs, _showFavoriteCategory, true);
  static Future<void> setShowFavoriteCategory(bool value) async {
    await (await _prefs).setBool(_showFavoriteCategory, value);
    ProfileChangeBus.instance.mark(SyncScope.categories);
  }

  /// 顶部「已安装应用」分类是否显示（默认显示）。
  static Future<bool> get showAppsCategory async =>
      _boolOf(await _prefs, _showAppsCategory, true);
  static Future<void> setShowAppsCategory(bool value) async =>
      (await _prefs).setBool(_showAppsCategory, value);

  /// 网格视图每行卡片数：0 表示自动。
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
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 主题色（ARGB 整数），默认石墨 #5B6B85。
  static Future<int> get accentColor async =>
      _intOf(await _prefs, _accentColor) ?? 0xFF5B6B85;
  static Future<void> setAccentColor(int value) async {
    await (await _prefs).setInt(_accentColor, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 应用内字号倍率（1.0 为标准），与系统字号相乘后生效。
  static Future<double> get fontScale async =>
      _doubleOf(await _prefs, _fontScale, 1.0);
  static Future<void> setFontScale(double value) async {
    await (await _prefs).setDouble(_fontScale, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 手柄按键提示：`auto`（检测到手柄后显示，默认）/ `always` / `off`。
  static Future<String> get gamepadHint async =>
      (await _prefs).getString(_gamepadHint) ?? 'auto';
  static Future<void> setGamepadHint(String value) async {
    await (await _prefs).setString(_gamepadHint, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 是否播放背景光斑动画（默认开启；关闭后背景静止）。
  static Future<bool> get backgroundMotion async =>
      _boolOf(await _prefs, _backgroundMotion, true);
  static Future<void> setBackgroundMotion(bool value) async {
    await (await _prefs).setBool(_backgroundMotion, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 是否开启双屏异显（默认关闭）。
  ///
  /// 属于外观设置，随配置导入 / 导出；没有副屏的设备上会自行降级。
  static Future<bool> get dualScreenEnabled async =>
      _boolOf(await _prefs, _dualScreen, false);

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
  static Future<void> setDualScreenEnabled(bool value) async {
    await (await _prefs).setBool(_dualScreen, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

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

  /// 配置备份的手动导出目录，null 表示使用应用默认目录。
  static Future<String?> get backupExportDir async {
    final value = (await _prefs).getString(_exportDir);
    if (value == null || value.isEmpty) return null;
    return value;
  }

  static Future<void> setBackupExportDir(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_exportDir);
    } else {
      await prefs.setString(_exportDir, value);
    }
  }

  /// 是否减少动态效果（默认关闭；开启后转场/加载/背景动画全部静止）。
  static Future<bool> get reduceMotion async =>
      _boolOf(await _prefs, _reduceMotion, false);
  static Future<void> setReduceMotion(bool value) async {
    await (await _prefs).setBool(_reduceMotion, value);
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 全部游戏的游玩统计（JSON 字符串）。
  static Future<String?> get playStats async =>
      (await _prefs).getString(_playStats);
  static Future<void> setPlayStats(String value) async {
    await (await _prefs).setString(_playStats, value);
    ProfileChangeBus.instance.mark(SyncScope.playStats);
  }

  /// 当前进行中的会话快照（JSON 字符串），无会话时为 null。
  static Future<String?> get activePlaySession async =>
      (await _prefs).getString(_activePlaySession);
  static Future<void> setActivePlaySession(String? value) async {
    final prefs = await _prefs;
    if (value == null) {
      await prefs.remove(_activePlaySession);
    } else {
      await prefs.setString(_activePlaySession, value);
    }
  }

  /// 按日的游玩活动（JSON 字符串）：日期 -> 游戏键 -> 毫秒数。
  ///
  /// 只用于本机生涯页的柱状图 / 热力图，不参与账号同步，避免把每天的
  /// 明细塞进云端载荷。
  static Future<String?> get playDailyActivity async =>
      (await _prefs).getString(_playDailyActivity);
  static Future<void> setPlayDailyActivity(String value) async =>
      (await _prefs).setString(_playDailyActivity, value);

  /// 短于该秒数的会话计入统计的下限（默认 5 秒，0 表示全部计数）。
  static Future<int> get playtimeMinSessionSeconds async =>
      _intOf(await _prefs, _playtimeMinSessionSeconds) ?? 5;
  static Future<void> setPlaytimeMinSessionSeconds(int value) async =>
      (await _prefs).setInt(_playtimeMinSessionSeconds, value.clamp(0, 600));

  /// 单次会话的计时上限（分钟，默认 8 小时）。
  static Future<int> get playtimeMaxSessionMinutes async =>
      _intOf(await _prefs, _playtimeMaxSessionMinutes) ?? 8 * 60;
  static Future<void> setPlaytimeMaxSessionMinutes(int value) async =>
      (await _prefs).setInt(
        _playtimeMaxSessionMinutes,
        value.clamp(1, 24 * 60),
      );

  /// 是否已经提示过「使用情况访问」权限。
  static Future<bool> get playtimeUsagePrompted async =>
      _boolOf(await _prefs, _playtimeUsagePrompted, false);
  static Future<void> setPlaytimeUsagePrompted(bool value) async =>
      (await _prefs).setBool(_playtimeUsagePrompted, value);

  static Future<void> clearAccount() async {
    final prefs = await _prefs;
    await prefs.remove(_ssUsername);
    await SecureStore.delete(_ssPassword, legacyPrefsKey: _ssPassword);
  }

  // 应用账号（基于 WebDAV 的云端账户）
  /// 当前登录的应用账号用户名，未登录时为 null。
  static Future<String?> get accountUsername async =>
      (await _prefs).getString(_accountUsername);
  static Future<void> setAccountUsername(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_accountUsername);
    } else {
      await prefs.setString(_accountUsername, value);
    }
  }

  /// 账号最近一次云端备份时间（毫秒时间戳）。
  static Future<int?> get accountLastBackupMs async =>
      _intOf(await _prefs, _accountLastBackupMs);
  static Future<void> setAccountLastBackupMs(int? value) async {
    final prefs = await _prefs;
    if (value == null) {
      await prefs.remove(_accountLastBackupMs);
    } else {
      await prefs.setInt(_accountLastBackupMs, value);
    }
  }

  /// 应用账号自己的密码（与云存档的 WebDAV 密码分离）。
  static Future<String> get accountPassword async =>
      SecureStore.read(_accountPassword, legacyPrefsKey: _accountPassword);
  static Future<void> setAccountPassword(String value) async =>
      SecureStore.write(
        _accountPassword,
        value,
        legacyPrefsKey: _accountPassword,
      );

  // ---------------------------------------------------------------------------
  // 多设备与设置同步
  // ---------------------------------------------------------------------------

  /// 本机设备标识（首次访问时由 [DeviceService] 生成）。
  static Future<String?> get deviceId async =>
      (await _prefs).getString(_deviceId);
  static Future<void> setDeviceId(String value) async =>
      (await _prefs).setString(_deviceId, value);

  /// 用户自定义的设备名；为空时由运行时按「品牌 + 型号」生成。
  static Future<String?> get deviceName async =>
      (await _prefs).getString(_deviceName);
  static Future<void> setDeviceName(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.trim().isEmpty) {
      await prefs.remove(_deviceName);
    } else {
      await prefs.setString(_deviceName, value.trim());
    }
  }

  /// 设置同步的最近一次成功时间（毫秒时间戳）。
  static Future<int?> get profileSyncMs async =>
      _intOf(await _prefs, _profileSyncMs);
  static Future<void> setProfileSyncMs(int? value) async {
    final prefs = await _prefs;
    if (value == null) {
      await prefs.remove(_profileSyncMs);
    } else {
      await prefs.setInt(_profileSyncMs, value);
    }
  }

  /// 本机设置最近一次改动时间（毫秒时间戳，从未改动过时为 null）。
  static Future<int?> get profileLocalChangeMs async =>
      _intOf(await _prefs, _profileLocalChangeMs);
  static Future<void> setProfileLocalChangeMs(int? value) async {
    final prefs = await _prefs;
    if (value == null) {
      await prefs.remove(_profileLocalChangeMs);
    } else {
      await prefs.setInt(_profileLocalChangeMs, value);
    }
  }

  /// 参与同步的设置范围（scope 名列表）。
  static Future<List<String>?> get profileSyncScopes async =>
      (await _prefs).getStringList(_profileSyncScopes);
  static Future<void> setProfileSyncScopes(List<String> scopes) async =>
      (await _prefs).setStringList(_profileSyncScopes, scopes);

  /// 设置同步的冲突合并记录（JSON）。
  static Future<String?> get profileConflicts async =>
      (await _prefs).getString(_profileConflicts);
  static Future<void> setProfileConflicts(String value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_profileConflicts);
    } else {
      await prefs.setString(_profileConflicts, value);
    }
  }

  /// 设置变更后是否自动同步（默认开启）。
  static Future<bool> get profileAutoSync async =>
      _boolOf(await _prefs, _profileAutoSync, true);
  static Future<void> setProfileAutoSync(bool value) async =>
      (await _prefs).setBool(_profileAutoSync, value);

  /// 自动同步是否仅限 Wi-Fi（默认关闭，允许蜂窝网络下同步）。
  static Future<bool> get profileWifiOnly async =>
      _boolOf(await _prefs, _profileWifiOnly, false);
  static Future<void> setProfileWifiOnly(bool value) async =>
      (await _prefs).setBool(_profileWifiOnly, value);

  /// 各账号最近一次同步成功时的内容哈希。
  static Future<Map<String, String>> get profileSyncedHashes async {
    final raw = (await _prefs).getString(_profileSyncedHashes);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      final result = <String, String>{};
      decoded.forEach((key, value) {
        final text = value?.toString() ?? '';
        if (text.isNotEmpty) result[key.toString()] = text;
      });
      return result;
    } catch (_) {
      return <String, String>{};
    }
  }

  static Future<void> setProfileSyncedHashes(Map<String, String> value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_profileSyncedHashes);
    } else {
      await prefs.setString(_profileSyncedHashes, jsonEncode(value));
    }
  }

  /// 最近一次同步报告（JSON），无记录时为 null。
  static Future<String?> get profileLastReport async =>
      (await _prefs).getString(_profileLastReport);  static Future<void> setProfileLastReport(String? value) async {
    final prefs = await _prefs;
    if (value == null || value.isEmpty) {
      await prefs.remove(_profileLastReport);
    } else {
      await prefs.setString(_profileLastReport, value);
    }
  }

  /// 退出应用时是否仍有未 push 的设置改动。
  static Future<bool> get profilePendingAuto async =>
      _boolOf(await _prefs, _profilePendingAuto, false);

  /// 已被移除的设备 ID 黑名单。
  static Future<List<String>> get profileForgottenDevices async =>
      (await _prefs).getStringList(_profileForgottenDevices) ??
      const <String>[];

  static Future<void> addProfileForgottenDevice(String deviceId) async {
    final prefs = await _prefs;
    final current = prefs.getStringList(_profileForgottenDevices) ?? <String>[];
    if (current.contains(deviceId)) return;
    await prefs.setStringList(_profileForgottenDevices, <String>[
      ...current,
      deviceId,
    ]);
  }

  static Future<void> setProfilePendingAuto(bool value) async =>
      (await _prefs).setBool(_profilePendingAuto, value);

  /// 游戏级模拟器覆盖（JSON）：gameKey -> {emulator, core, args}。
  static Future<String?> get gameEmulatorOverrides async =>
      (await _prefs).getString(_gameEmulatorOverrides);
  static Future<void> setGameEmulatorOverrides(String value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_gameEmulatorOverrides);
    } else {
      await prefs.setString(_gameEmulatorOverrides, value);
    }
    ProfileChangeBus.instance.mark(SyncScope.gameOverrides);
  }

  // ---------------------------------------------------------------------------
  // 首次启动向导 / 扫描状态 / 动效 / 手柄映射
  // ---------------------------------------------------------------------------

  /// 首次启动向导是否已完成（用户主动跳过也算完成）。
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
    ProfileChangeBus.instance.mark(SyncScope.ui);
  }

  /// 手柄按键映射（JSON）：动作名 -> Flutter 逻辑键名。
  static Future<String?> get gamepadBindings async =>
      (await _prefs).getString(_gamepadBindings);
  static Future<void> setGamepadBindings(String value) async {
    final prefs = await _prefs;
    if (value.isEmpty) {
      await prefs.remove(_gamepadBindings);
    } else {
      await prefs.setString(_gamepadBindings, value);
    }
  }
}
