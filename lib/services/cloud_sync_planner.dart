import '../models/cloud_save.dart';

/// 单个文件在本次同步中应执行的动作。
enum SyncAction {
  /// 两端一致，无需处理。
  skip,

  /// 上传本地版本。
  upload,

  /// 下载云端版本。
  download,

  /// 两端都改过，需要按冲突策略处理。
  conflict,
}

/// 判定结果，附带判定依据，便于写入日志排查。
class SyncDecision {
  final SyncAction action;

  /// 人类可读的判定说明（例如「内容哈希一致」）。
  final String reason;

  /// 本地相对上次基线是否变化。
  final bool localChanged;

  /// 云端相对上次基线是否变化。
  final bool remoteChanged;

  const SyncDecision(
    this.action, {
    this.reason = '',
    this.localChanged = false,
    this.remoteChanged = false,
  });

  @override
  String toString() => 'SyncDecision($action, $reason)';
}

/// 时间戳比较的容差：服务端保存时间时可能丢精度，1 秒内的差异不算改动。
///
/// 注意：这里只作为「没有 hash / ETag 可比」时的兜底，跨设备时钟漂移
/// 不会再影响判定结果。
const int syncTimeToleranceMs = 1000;

/// 判断单个文件的同步动作。
///
/// 决策顺序（从最可靠到最不可靠）：
/// 1. 内容哈希：本地 hash 与云端基线 hash 相同 → 直接跳过，无视时间戳；
/// 2. ETag：云端 ETag 与基线不同 → 云端确实变过；
/// 3. 时间戳 + 大小：仅在缺少 hash/ETag 的旧数据上使用。
SyncDecision decideSyncAction({
  required SyncMode mode,
  required bool hasLocal,
  required bool hasRemote,
  required String? localHash,
  required int localSize,
  required int localMs,
  required int remoteSize,
  required String? remoteEtag,
  required int? remoteMs,
  required CloudFileSnapshot? snapshot,
  required String? manifestHash,
  required String? manifestEtag,
  required bool localTruncated,
  required bool remoteTruncated,
}) {
  if (!hasLocal && !hasRemote) {
    return const SyncDecision(SyncAction.skip, reason: '两端都没有该文件');
  }

  if (hasLocal && !hasRemote) {
    if (mode == SyncMode.download) {
      return const SyncDecision(SyncAction.skip, reason: '仅下载模式，跳过新增本地文件');
    }
    return const SyncDecision(
      SyncAction.upload,
      reason: '云端不存在该文件',
      localChanged: true,
    );
  }

  if (!hasLocal && hasRemote) {
    if (mode == SyncMode.upload) {
      return const SyncDecision(SyncAction.skip, reason: '仅上传模式，跳过新增云端文件');
    }
    return const SyncDecision(
      SyncAction.download,
      reason: '本地不存在该文件',
      remoteChanged: true,
    );
  }

  // 两端都有：先判断内容是否本来一致。
  final sameSize = localSize == remoteSize;
  // manifest 只有在「描述的正是当前云端版本」时才能作为内容基线：
  // ETag 已经变了说明别的设备改过云端，此时不能再拿旧 hash 下结论。
  final manifestIsCurrent = manifestHash != null &&
      (manifestEtag == null || remoteEtag == null || manifestEtag == remoteEtag);
  if (sameSize && localHash != null) {
    if (localHash == manifestHash && manifestIsCurrent) {
      return const SyncDecision(
        SyncAction.skip,
        reason: '内容哈希与云端基线一致',
      );
    }
    if (localHash == snapshot?.hash) {
      // 本地没变；云端 ETag 也没变就是真的不用动。
      final remoteSame = _remoteUnchanged(
        snapshot: snapshot,
        remoteEtag: remoteEtag,
        remoteSize: remoteSize,
        remoteMs: remoteMs,
        manifestEtag: manifestEtag,
      );
      if (remoteSame) {
        return const SyncDecision(SyncAction.skip, reason: '两端内容均未变化');
      }
    }
  }

  final localChanged = _localChanged(
    snapshot: snapshot,
    localHash: localHash,
    localSize: localSize,
    localMs: localMs,
    manifestHash: manifestHash,
    truncated: localTruncated,
  );
  final remoteChanged = _remoteChanged(
    snapshot: snapshot,
    remoteEtag: remoteEtag,
    remoteSize: remoteSize,
    remoteMs: remoteMs,
    manifestEtag: manifestEtag,
    truncated: remoteTruncated,
  );

  if (!localChanged && !remoteChanged) {
    return const SyncDecision(SyncAction.skip, reason: '两端均未超过基线');
  }

  if (localChanged && remoteChanged) {
    return const SyncDecision(
      SyncAction.conflict,
      reason: '本地与云端均有修改',
      localChanged: true,
      remoteChanged: true,
    );
  }

  if (localChanged) {
    if (mode == SyncMode.download) {
      return const SyncDecision(
        SyncAction.skip,
        reason: '仅下载模式，忽略本地修改',
        localChanged: true,
      );
    }
    return const SyncDecision(
      SyncAction.upload,
      reason: '本地已修改',
      localChanged: true,
    );
  }

  if (mode == SyncMode.upload) {
    return const SyncDecision(
      SyncAction.skip,
      reason: '仅上传模式，忽略云端修改',
      remoteChanged: true,
    );
  }
  return const SyncDecision(
    SyncAction.download,
    reason: '云端已修改',
    remoteChanged: true,
  );
}

bool _localChanged({
  required CloudFileSnapshot? snapshot,
  required String? localHash,
  required int localSize,
  required int localMs,
  required String? manifestHash,
  required bool truncated,
}) {
  if (truncated) return true;
  if (snapshot?.hash != null) return localHash != snapshot!.hash;
  if (manifestHash != null) return localHash != manifestHash;
  if (snapshot == null) return true;
  if (snapshot.size != 0 && snapshot.size != localSize) return true;
  return (localMs - snapshot.localMs).abs() > syncTimeToleranceMs;
}

bool _remoteChanged({
  required CloudFileSnapshot? snapshot,
  required String? remoteEtag,
  required int remoteSize,
  required int? remoteMs,
  required String? manifestEtag,
  required bool truncated,
}) {
  if (truncated) return true;
  final baselineEtag = snapshot?.etag ?? manifestEtag;
  if (remoteEtag != null && baselineEtag != null) {
    return remoteEtag != baselineEtag;
  }
  if (snapshot == null) return true;
  if (snapshot.size != 0 && snapshot.size != remoteSize) return true;
  final base = remoteMs ?? snapshot.remoteMs;
  return (base - snapshot.remoteMs).abs() > syncTimeToleranceMs;
}

bool _remoteUnchanged({
  required CloudFileSnapshot? snapshot,
  required String? remoteEtag,
  required int remoteSize,
  required int? remoteMs,
  required String? manifestEtag,
}) {
  if (snapshot == null) return false;
  final baselineEtag = snapshot.etag ?? manifestEtag;
  if (remoteEtag != null && baselineEtag != null) {
    return remoteEtag == baselineEtag;
  }
  if (snapshot.size != 0 && snapshot.size != remoteSize) return false;
  final base = remoteMs ?? snapshot.remoteMs;
  return (base - snapshot.remoteMs).abs() <= syncTimeToleranceMs;
}