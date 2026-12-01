import 'package:flutter/foundation.dart';

import '../models/library.dart';
import 'preferences_service.dart';

/// 游戏收藏管理（单例）。
///
/// 收藏以游戏稳定 ID（[PlaytimeService.gameKeyOf] 同款 gameKey）持久化到
/// SharedPreferences，跨平台、跨重启保持。界面通过 [addListener] 在收藏变化
/// （如详情页点亮爱心）后即时刷新。
class FavoritesService extends ChangeNotifier {
  FavoritesService._();

  static final FavoritesService instance = FavoritesService._();

  final Set<String> _keys = <String>{};
  bool _loaded = false;

  /// 生成游戏的稳定标识：优先 UUID，缺失时退回 平台 + ROM 相对路径。
  static String gameKeyOf(PlatformLibrary platform, GameEntry game) {
    final id = game.id;
    if (id != null && id.trim().isNotEmpty) return 'id:${id.trim()}';
    return 'rom:${platform.platform}/${game.file}';
  }

  Future<Set<String>> _all() async {
    if (_loaded) return _keys;
    final stored = await PreferencesService.favorites;
    _keys
      ..clear()
      ..addAll(stored);
    _loaded = true;
    return _keys;
  }

  /// 预加载收藏，供界面在首帧前准备数据。
  Future<void> load() => _all();

  bool isFavorite(String gameKey) => _keys.contains(gameKey);

  /// 切换收藏状态，返回切换后的状态。
  Future<bool> toggle(String gameKey) async {
    await _all();
    final added = _keys.add(gameKey);
    if (!added) _keys.remove(gameKey);
    await PreferencesService.setFavorites(_keys.toList());
    notifyListeners();
    return added;
  }

  /// 直接设置单款游戏的收藏状态（批量操作需要明确的目标状态）。
  Future<void> setFavorite(String gameKey, bool favorite) async {
    await _all();
    final changed = favorite ? _keys.add(gameKey) : _keys.remove(gameKey);
    if (!changed) return;
    await PreferencesService.setFavorites(_keys.toList());
    notifyListeners();
  }

  /// 批量设置收藏状态：只写一次存储、只通知一次，避免逐条刷盘。
  Future<void> setMany(Iterable<String> gameKeys, bool favorite) async {
    await _all();
    var changed = false;
    for (final key in gameKeys) {
      if (favorite) {
        if (_keys.add(key)) changed = true;
      } else if (_keys.remove(key)) {
        changed = true;
      }
    }
    if (!changed) return;
    await PreferencesService.setFavorites(_keys.toList());
    notifyListeners();
  }

  /// 当前收藏的全部 gameKey（需先 [load]）。
  Set<String> get keys => _keys;
}
