import 'package:flutter/foundation.dart';

import '../models/save_snapshot.dart';
import 'preferences_service.dart';

/// 同步冲突中心。
///
/// 之前冲突只按全局策略静默处理，用户事后完全看不到「哪一端的哪个文件被覆盖
/// 了」。这里把每次冲突记录下来，未处理的可逐个选择保留本地／云端／两者都保留，
/// 已处理的保留历史，便于回溯。
class ConflictCenter extends ChangeNotifier {
  ConflictCenter._();

  static final ConflictCenter instance = ConflictCenter._();

  /// 记录上限，避免长期使用后无限增长。
  static const int _maxEntries = 200;

  List<SaveConflict> _conflicts = <SaveConflict>[];
  bool _loaded = false;

  List<SaveConflict> get conflicts => List<SaveConflict>.unmodifiable(_conflicts);

  /// 待处理冲突（最新在前）。
  List<SaveConflict> get pending =>
      _conflicts.where((c) => !c.resolved).toList();

  bool get hasPending => _conflicts.any((c) => !c.resolved);

  int get pendingCount => _conflicts.where((c) => !c.resolved).length;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    _conflicts = decodeConflicts(await PreferencesService.cloudSaveConflicts);
    _loaded = true;
    notifyListeners();
  }

  /// 记录一条冲突；同一文件的旧记录被替换。
  Future<void> record(SaveConflict conflict) async {
    await load();
    _conflicts.removeWhere((c) => c.id == conflict.id);
    _conflicts.insert(0, conflict);
    if (_conflicts.length > _maxEntries) {
      _conflicts = _conflicts.sublist(0, _maxEntries);
    }
    await _persist();
  }

  Future<void> resolve(String id, ConflictResolution choice) async {
    await load();
    final index = _conflicts.indexWhere((c) => c.id == id);
    if (index < 0) return;
    _conflicts[index] = _conflicts[index].resolve(choice);
    await _persist();
  }

  /// 移除单条记录（处理完不再需要展示时）。
  Future<void> remove(String id) async {
    await load();
    _conflicts.removeWhere((c) => c.id == id);
    await _persist();
  }

  Future<void> clearResolved() async {
    await load();
    _conflicts.removeWhere((c) => c.resolved);
    await _persist();
  }

  Future<void> clearAll() async {
    _conflicts = <SaveConflict>[];
    _loaded = true;
    await PreferencesService.setCloudSaveConflicts('');
    notifyListeners();
  }

  Future<void> _persist() async {
    await PreferencesService.setCloudSaveConflicts(encodeConflicts(_conflicts));
    notifyListeners();
  }
}