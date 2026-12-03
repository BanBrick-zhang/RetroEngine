import 'package:flutter/foundation.dart';

import '../models/profile_sync.dart';

/// 本机设置变更事件总线。
///
/// 收藏 / 分类 / 界面 / 模拟器 / 游玩统计等落盘位置都经过
/// `PreferencesService`，在那里统一广播变更范围，账号同步服务订阅后做
/// 防抖 push。这样新增设置项时不用在几十个调用点逐一埋点。
///
/// 从云端应用设置时必须用 [suspend] 包住，否则「应用远端值」会被当成
/// 本机改动，形成「同步 → 又变脏 → 再同步」的死循环。
class ProfileChangeBus {
  ProfileChangeBus._();

  static final ProfileChangeBus instance = ProfileChangeBus._();

  final Set<SyncScope> _pending = <SyncScope>{};
  final List<VoidCallback> _listeners = <VoidCallback>[];

  int _suspendDepth = 0;

  bool get isSuspended => _suspendDepth > 0;

  /// 尚未被同步消费的变更范围。
  Set<SyncScope> get pending => Set<SyncScope>.unmodifiable(_pending);

  bool get hasPending => _pending.isNotEmpty;

  void addListener(VoidCallback listener) => _listeners.add(listener);

  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  /// 广播一次本机变更。挂起期间（应用远端数据）直接忽略。
  void mark(SyncScope scope) {
    if (isSuspended) return;
    _pending.add(scope);
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }

  /// 取走并清空待同步范围。
  Set<SyncScope> takePending() {
    final result = Set<SyncScope>.of(_pending);
    _pending.clear();
    return result;
  }

  /// 这些范围已经同步成功，可以从待同步队列里去掉。
  void consume(Iterable<SyncScope> scopes) => _pending.removeAll(scopes);

  /// 把尚未同步的范围放回队列（上传失败时保留，下次启动继续）。
  void restore(Iterable<SyncScope> scopes) {
    if (isSuspended) return;
    _pending.addAll(scopes);
  }

  void clear() => _pending.clear();

  /// 挂起广播并在结束后恢复；用于「把远端数据写入本机」。
  Future<T> suspend<T>(Future<T> Function() body) async {
    _suspendDepth++;
    try {
      return await body();
    } finally {
      _suspendDepth--;
    }
  }
}