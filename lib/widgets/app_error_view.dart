import 'package:flutter/material.dart';

import '../theme.dart';

/// 统一的错误占位页：原因 + 重试 + 查看日志。
///
/// 错误文案本身往往不足以定位问题，所以固定提供「查看日志」入口，
/// 让用户能把最近的失败记录复制出来，而不是只能反复重试。
class AppErrorView extends StatelessWidget {
  const AppErrorView({
    super.key,
    required this.title,
    this.message,
    this.detail,
    this.onRetry,
    this.onViewLogs,
    this.icon = Icons.error_outline_rounded,
    this.retryLabel = '重试',
  });

  /// 一句话说明发生了什么，例如「游戏库加载失败」。
  final String title;

  /// 面向用户的补充说明 / 建议操作。
  final String? message;

  /// 原始异常文本，按等宽小字展示。
  final String? detail;
  final VoidCallback? onRetry;
  final VoidCallback? onViewLogs;
  final IconData icon;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final hasActions = onRetry != null || onViewLogs != null;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: GlassCard(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: AppTheme.danger, size: 40),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (message != null && message!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 12.5,
                    height: 1.55,
                  ),
                ),
              ],
              if (detail != null && detail!.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 132),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.background.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppTheme.border.withValues(alpha: 0.8),
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      detail!,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                        height: 1.5,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ),
              ],
              if (hasActions) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (onRetry != null)
                      FilledButton.icon(
                        onPressed: onRetry,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          padding:
                              const EdgeInsets.symmetric(horizontal: 18),
                        ),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(retryLabel),
                      ),
                    if (onViewLogs != null)
                      OutlinedButton.icon(
                        onPressed: onViewLogs,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          padding:
                              const EdgeInsets.symmetric(horizontal: 18),
                          foregroundColor: AppTheme.textPrimary,
                          side: BorderSide(color: AppTheme.border),
                        ),
                        icon: const Icon(Icons.receipt_long_outlined, size: 18),
                        label: const Text('查看日志'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}