import 'package:shared_preferences/shared_preferences.dart';

import '../models/cloud_save.dart';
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
  static const _detailFields = 'detail_fields';
  static const _autoId = 'auto_id';
  static const _renameRomOnSave = 'rename_rom_on_save';
  static const _renameMediaOnSave = 'rename_media_on_save';
  static const _translateKey = 'translate_key';
  static const _videoAutoPlayDelay = 'video_auto_play_delay';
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

  /// 是否播放背景光斑动画（关闭即「简洁模式」，省电并降低发热）。
  static const _backgroundMotion = 'background_motion';

  /// 是否减少动态效果（无障碍设置）。
  static const _reduceMotion = 'reduce_motion';

  /// 全部游戏的游玩统计（JSON）：游戏稳定 ID -> 统计对象。
  static const _playStats = 'play_stats';

  /// 当前进行中的会话快照（JSON），用于应用被系统杀死后的时长恢复。
  static const _activePlaySession = 'active_play_session';

  /// 应用账号用户名（基于 WebDAV 登录）。
  static const _accountUsername = 'account_username';

  /// 应用账号自己的密码，与云存档的 WebDAV 密码相互独立。
  static const _accountPassword = 'account_password';

  /// 账号最近一次云端备份时间（毫秒时间戳）。
  static const _accountLastBackupMs = 'account_last_backup_ms';

  static Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  static Future<String?> get libraryPath async => (await _prefs).getString(_libraryPath);
  static Future<void> setLibraryPath(String path) async =>
      (await _prefs).setString(_libraryPath, path);

  static Future<String?> get ssUsername async => (await _prefs).getString(_ssUsername);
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
      (await _prefs).getBool(_downloadCover) ?? true;
  static Future<void> setDownloadCover(bool value) async =>
      (await _prefs).setBool(_downloadCover, value);

  static Future<bool> get downloadVideo async =>
      (await _prefs).getBool(_downloadVideo) ?? true;
  static Future<void> setDownloadVideo(bool value) async =>
      (await _prefs).setBool(_downloadVideo, value);

  static Future<bool> get overwriteDescription async =>
      (await _prefs).getBool(_overwriteDescription) ?? true;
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
    final fields = <String>{
      ...ResourceFields.defaults,
    };
    if (!(prefs.getBool(_downloadCover) ?? true)) {
      fields.remove(ResourceFields.cover);
    }
    if (!(prefs.getBool(_downloadVideo) ?? true)) {
      fields.remove(ResourceFields.video);
    }
    if (!(prefs.getBool(_overwriteDescription) ?? true)) {
      fields.remove(ResourceFields.description);
    }
    return fields;
  }

  static Future<void> setScrapeFields(Set<String> fields) async =>
      (await _prefs).setStringList(_scrapeFields, fields.toList());

  /// 游戏详情页展示的资源字段集合。
  ///
  /// 未保存过时默认展示开发商、发行日期、box2D、简介、视频。
  static Future<Set<String>> get detailFields async {
    final stored = (await _prefs).getStringList(_detailFields);
    if (stored == null) return <String>{...ResourceFields.defaults};
    return stored.where(ResourceFields.all.contains).toSet();
  }

  static Future<void> setDetailFields(Set<String> fields) async =>
      (await _prefs).setStringList(_detailFields, fields.toList());

  static Future<bool> get autoId async => (await _prefs).getBool(_autoId) ?? true;
  static Future<void> setAutoId(bool value) async =>
      (await _prefs).setBool(_autoId, value);

  /// 保存时是否把 ROM 文件重命名为游戏名（保留扩展名）。
  ///
  /// 默认开启：改名后 ROM 与 `media/游戏名/` 目录保持一致，
  /// 避免 TOML 中的 `file`/`cover` 与磁盘实际文件名脱节。
  static Future<bool> get renameRomOnSave async =>
      (await _prefs).getBool(_renameRomOnSave) ?? true;
  static Future<void> setRenameRomOnSave(bool value) async =>
      (await _prefs).setBool(_renameRomOnSave, value);

  /// 保存时是否把 media 媒体目录重命名为游戏名。
  static Future<bool> get renameMediaOnSave async =>
      (await _prefs).getBool(_renameMediaOnSave) ?? true;
  static Future<void> setRenameMediaOnSave(bool value) async =>
      (await _prefs).setBool(_renameMediaOnSave, value);

  /// 视频小窗自动播放延迟（秒）：0 表示不自动播放。
  static Future<int> get videoAutoPlayDelay async =>
      (await _prefs).getInt(_videoAutoPlayDelay) ?? 2;
  static Future<void> setVideoAutoPlayDelay(int seconds) async =>
      (await _prefs).setInt(_videoAutoPlayDelay, seconds);

  /// 游戏库首页的展示模式：`list` / `grid` / `carousel`。
  static Future<String> get libraryViewMode async =>
      (await _prefs).getString(_libraryViewMode) ?? 'grid';
  static Future<void> setLibraryViewMode(String value) async =>
      (await _prefs).setString(_libraryViewMode, value);

  /// 游戏详情页的展示模式：`list` / `carousel`。
  static Future<String> get detailViewMode async =>
      (await _prefs).getString(_detailViewMode) ?? 'list';
  static Future<void> setDetailViewMode(String value) async =>
      (await _prefs).setString(_detailViewMode, value);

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
      SecureStore.write(_webdavPassword, value, legacyPrefsKey: _webdavPassword);

  static Future<String> get webdavRoot async =>
      (await _prefs).getString(_webdavRoot) ?? 'RetroEngine';
  static Future<void> setWebdavRoot(String value) async =>
      (await _prefs).setString(_webdavRoot, value);

  static Future<List<CloudSaveFolder>> get cloudSaveFolders async =>
      decodeFolders((await _prefs).getString(_cloudSaveFolders));

  static Future<void> setCloudSaveFolders(List<CloudSaveFolder> folders) async =>
      (await _prefs).setString(_cloudSaveFolders, encodeFolders(folders));

  /// 启动应用时自动执行一次双向同步。
  static Future<bool> get cloudSaveAutoSync async =>
      (await _prefs).getBool(_cloudSaveAutoSync) ?? false;
  static Future<void> setCloudSaveAutoSync(bool value) async =>
      (await _prefs).setBool(_cloudSaveAutoSync, value);

  static Future<String> get cloudSaveConflictPolicy async =>
      (await _prefs).getString(_cloudSaveConflictPolicy) ??
      ConflictPolicy.keepBoth.name;
  static Future<void> setCloudSaveConflictPolicy(String value) async =>
      (await _prefs).setString(_cloudSaveConflictPolicy, value);

  /// 每个目录保留的本地备份份数（按时间倒序）。
  static Future<int> get cloudSaveMaxBackups async =>
      (await _prefs).getInt(_cloudSaveMaxBackups) ?? 5;
  static Future<void> setCloudSaveMaxBackups(int value) async =>
      (await _prefs).setInt(_cloudSaveMaxBackups, value);

  /// 同步时间戳快照（JSON），用于判断哪一端发生了修改。
  static Future<String?> get cloudSaveSnapshots async =>
      (await _prefs).getString(_cloudSaveSnapshots);
  static Future<void> setCloudSaveSnapshots(String value) async =>
      (await _prefs).setString(_cloudSaveSnapshots, value);

  /// 各平台默认模拟器配置（JSON）：平台名 -> 配置对象。
  static Future<String?> get emulatorConfigs async =>
      (await _prefs).getString(_emulatorConfigs);
  static Future<void> setEmulatorConfigs(String value) async =>
      (await _prefs).setString(_emulatorConfigs, value);

  // ---------------------------------------------------------------------------
  // 收藏与首页分类
  // ---------------------------------------------------------------------------

  /// 收藏的游戏稳定 ID（gameKey）列表。
  static Future<List<String>> get favorites async =>
      (await _prefs).getStringList(_favorites) ?? <String>[];

  static Future<void> setFavorites(List<String> keys) async =>
      (await _prefs).setStringList(_favorites, keys);

  /// 顶部「最近游玩」分类是否显示（默认显示）。
  static Future<bool> get showRecentCategory async =>
      (await _prefs).getBool(_showRecentCategory) ?? true;
  static Future<void> setShowRecentCategory(bool value) async =>
      (await _prefs).setBool(_showRecentCategory, value);

  /// 顶部「收藏」分类是否显示（默认显示）。
  static Future<bool> get showFavoriteCategory async =>
      (await _prefs).getBool(_showFavoriteCategory) ?? true;
  static Future<void> setShowFavoriteCategory(bool value) async =>
      (await _prefs).setBool(_showFavoriteCategory, value);

  // ---------------------------------------------------------------------------
  // 外观 / 可读性
  // ---------------------------------------------------------------------------

  /// 明暗模式：`system`（默认，跟随系统）/ `light` / `dark`。
  static Future<String> get themeMode async =>
      (await _prefs).getString(_themeMode) ?? 'system';
  static Future<void> setThemeMode(String value) async =>
      (await _prefs).setString(_themeMode, value);

  /// 主题色（ARGB 整数），默认石墨 #5B6B85。
  static Future<int> get accentColor async =>
      (await _prefs).getInt(_accentColor) ?? 0xFF5B6B85;
  static Future<void> setAccentColor(int value) async =>
      (await _prefs).setInt(_accentColor, value);

  /// 应用内字号倍率（1.0 为标准），与系统字号相乘后生效。
  static Future<double> get fontScale async =>
      (await _prefs).getDouble(_fontScale) ?? 1.0;
  static Future<void> setFontScale(double value) async =>
      (await _prefs).setDouble(_fontScale, value);

  /// 手柄按键提示：`auto`（检测到手柄后显示，默认）/ `always` / `off`。
  static Future<String> get gamepadHint async =>
      (await _prefs).getString(_gamepadHint) ?? 'auto';
  static Future<void> setGamepadHint(String value) async =>
      (await _prefs).setString(_gamepadHint, value);

  /// 是否播放背景光斑动画（默认开启；关闭后背景静止）。
  static Future<bool> get backgroundMotion async =>
      (await _prefs).getBool(_backgroundMotion) ?? true;
  static Future<void> setBackgroundMotion(bool value) async =>
      (await _prefs).setBool(_backgroundMotion, value);

  /// 是否减少动态效果（默认关闭；开启后转场/加载/背景动画全部静止）。
  static Future<bool> get reduceMotion async =>
      (await _prefs).getBool(_reduceMotion) ?? false;
  static Future<void> setReduceMotion(bool value) async =>
      (await _prefs).setBool(_reduceMotion, value);

  /// 全部游戏的游玩统计（JSON 字符串）。
  static Future<String?> get playStats async =>
      (await _prefs).getString(_playStats);
  static Future<void> setPlayStats(String value) async =>
      (await _prefs).setString(_playStats, value);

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
      (await _prefs).getInt(_accountLastBackupMs);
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
      SecureStore.write(_accountPassword, value, legacyPrefsKey: _accountPassword);
}
