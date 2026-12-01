import 'package:flutter/foundation.dart';

/// 日志级别。
enum AppLogLevel { info, warning, error }

/// 一条应用内日志。
class AppLogEntry {
  AppLogEntry({
    required this.time,
    required this.level,
    required this.scope,
    required this.message,
  });

  final DateTime time;
  final AppLogLevel level;

  /// 来源模块，例如「游戏库」「云存档」。
  final String scope;
  final String message;

  String get levelLabel => switch (level) {
        AppLogLevel.info => '信息',
        AppLogLevel.warning => '警告',
        AppLogLevel.error => '错误',
      };

  String format() {
    final t = time;
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
    return '[$stamp][$levelLabel][$scope] $message';
  }
}

/// 应用级日志缓冲。
///
/// 用于给错误页提供「查看日志」入口：失败原因不会随弹窗消失，
/// 用户可以把最近一段时间的错误复制出来反馈。仅保留最近 [maxEntries] 条，
/// 不做落盘，避免无谓的磁盘与隐私负担。
class AppLogService extends ChangeNotifier {
  AppLogService._();

  static final AppLogService instance = AppLogService._();

  /// 最多保留的日志条数。
  static const int maxEntries = 300;

  /// 最新的在最前面。
  final List<AppLogEntry> _entries = <AppLogEntry>[];

  List<AppLogEntry> get entries => List<AppLogEntry>.unmodifiable(_entries);

  bool get isEmpty => _entries.isEmpty;

  /// 错误条数（用于入口角标）。
  int get errorCount =>
      _entries.where((e) => e.level == AppLogLevel.error).length;

  void info(String scope, String message) =>
      _add(AppLogLevel.info, scope, message);

  void warning(String scope, String message) =>
      _add(AppLogLevel.warning, scope, message);

  /// 记录一次异常；[stackTrace] 有值时附带首帧信息，便于定位。
  void error(String scope, Object error, {StackTrace? stackTrace}) {
    final buffer = StringBuffer(_describe(error));
    if (stackTrace != null) {
      final firstLine = stackTrace.toString().split('\n').first.trim();
      if (firstLine.isNotEmpty) buffer.write('（$firstLine）');
    }
    _add(AppLogLevel.error, scope, buffer.toString());
  }

  /// 导出全部日志（按时间正序，便于粘贴反馈）。
  String exportText() =>
      _entries.reversed.map((e) => e.format()).join('\n');

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  void _add(AppLogLevel level, String scope, String message) {
    _entries.insert(
      0,
      AppLogEntry(
        time: DateTime.now(),
        level: level,
        scope: scope,
        message: message,
      ),
    );
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    // 调试期同时打到控制台，方便 flutter logs 直接看到。
    debugPrint('[${level.name}][$scope] $message');
    notifyListeners();
  }

  static String _describe(Object error) {
    final text = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
    return text.isEmpty ? error.runtimeType.toString() : text;
  }
}