import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';
import '../theme.dart';
import 'a11y.dart';
import 'app_toast.dart';

/// 打开「运行日志」浮层。
Future<void> showAppLogSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => const _LogViewerSheet(),
  );
}

class _LogViewerSheet extends StatelessWidget {
  const _LogViewerSheet();

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: AnimatedBuilder(
          animation: AppLogService.instance,
          builder: (context, _) {
            final entries = AppLogService.instance.entries;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '运行日志',
                              style: TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              entries.isEmpty
                                  ? '暂无记录'
                                  : '最近 ${entries.length} 条，含 '
                                        '${AppLogService.instance.errorCount} 条错误',
                              style: TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      AppIconButton(
                        icon: Icons.copy_all_outlined,
                        label: '复制全部日志',
                        onPressed: entries.isEmpty
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  ClipboardData(
                                    text: AppLogService.instance.exportText(),
                                  ),
                                );
                                if (!context.mounted) return;
                                AppToast.show(context, '日志已复制到剪贴板');
                              },
                      ),
                      AppIconButton(
                        icon: Icons.delete_sweep_outlined,
                        label: '清空日志',
                        onPressed: entries.isEmpty
                            ? null
                            : AppLogService.instance.clear,
                      ),
                      AppIconButton(
                        icon: Icons.close_rounded,
                        label: '关闭日志',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: AppTheme.border),
                Flexible(
                  child: entries.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Text(
                            '还没有任何日志。\n出现错误后从这里可以复制详细信息。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 12,
                              height: 1.6,
                            ),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          itemCount: entries.length,
                          separatorBuilder: (_, __) =>
                              Divider(height: 1, color: AppTheme.border),
                          itemBuilder: (context, index) {
                            final entry = entries[index];
                            final color = switch (entry.level) {
                              AppLogLevel.error => AppTheme.danger,
                              AppLogLevel.warning => AppTheme.warning,
                              AppLogLevel.info => AppTheme.textSecondary,
                            };
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    margin: const EdgeInsets.only(top: 5),
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: color,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${_time(entry.time)} · '
                                          '${entry.scope} · ${entry.levelLabel}',
                                          style: TextStyle(
                                            color: AppTheme.textSecondary,
                                            fontSize: 10.5,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          entry.message,
                                          style: TextStyle(
                                            color: AppTheme.textPrimary,
                                            fontSize: 12,
                                            height: 1.45,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  static String _time(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }
}
