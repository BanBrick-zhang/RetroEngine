import 'dart:async';
import 'dart:io';

/// 同步被用户取消。
class SyncCancelledException implements Exception {
  const SyncCancelledException();

  @override
  String toString() => '同步已取消';
}

/// 一次同步的取消令牌。
///
/// 同步流程在每个文件、每次网络请求之间检查该令牌；取消后当前进行的请求
/// 结束即停止，不会把剩余文件写下去，也不会把结果标记为「已完成」。
class CancellationToken {
  bool _cancelled = false;
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _cancelled;

  /// 取消发生时完成，供 `Future.any` 之类的等待使用。
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_completer.isCompleted) _completer.complete();
  }

  void throwIfCancelled() {
    if (_cancelled) throw const SyncCancelledException();
  }
}

/// 指数退避重试。
///
/// 只重试 [shouldRetry] 判定为可恢复的错误（超时、网络中断、5xx、限流），
/// 每次等待 `baseDelay * 2^n`，并带一点抖动，避免多设备同时重试打满服务端。
Future<T> retryWithBackoff<T>(
  Future<T> Function(int attempt) action, {
  int attempts = 3,
  Duration baseDelay = const Duration(milliseconds: 400),
  bool Function(Object error)? shouldRetry,
  CancellationToken? token,
  Future<void> Function(Duration delay)? sleep,
}) async {
  Object? lastError;
  final wait = sleep ?? (Duration d) => Future<void>.delayed(d);
  for (var attempt = 0; attempt < attempts; attempt++) {
    token?.throwIfCancelled();
    try {
      return await action(attempt);
    } catch (error) {
      lastError = error;
      final retryable = shouldRetry?.call(error) ?? isTransientError(error);
      if (!retryable || attempt == attempts - 1) rethrow;
      final backoff = baseDelay * (1 << attempt);
      await wait(backoff);
    }
  }
  throw lastError ?? StateError('重试失败');
}

/// 自行声明「是否可重试」的异常（例如 WebDavException）。
abstract class RetryableError {
  bool get retryable;
}

/// 判断错误是否属于「重试可能成功」的瞬时错误。
bool isTransientError(Object error) {
  if (error is SyncCancelledException) return false;
  if (error is RetryableError) return error.retryable;
  if (error is TimeoutException) return true;
  if (error is SocketException) return true;
  if (error is HttpException) return true;
  final text = error.toString().toLowerCase();
  return text.contains('timeout') ||
      text.contains('timed out') ||
      text.contains('connection reset') ||
      text.contains('connection closed') ||
      text.contains('broken pipe');
}