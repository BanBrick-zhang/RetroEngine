import 'package:flutter/material.dart';

import '../data/emulator_catalog.dart';
import '../models/emulator.dart';
import '../services/emulator_service.dart';
import '../theme.dart';

/// 按游戏覆盖模拟器 / 核心 / 启动参数。
///
/// 返回 null 表示取消；返回空覆盖（[GameEmulatorOverride.isEmpty]）表示
/// 「恢复为平台默认」。
Future<GameEmulatorOverride?> showGameEmulatorOverrideDialog(
  BuildContext context, {
  required String platformName,
  required GameEmulatorOverride? initial,
}) {
  return showDialog<GameEmulatorOverride>(
    context: context,
    builder: (context) => _GameEmulatorOverrideDialog(
      platformName: platformName,
      initial: initial,
    ),
  );
}

class _GameEmulatorOverrideDialog extends StatefulWidget {
  const _GameEmulatorOverrideDialog({
    required this.platformName,
    required this.initial,
  });

  final String platformName;
  final GameEmulatorOverride? initial;

  @override
  State<_GameEmulatorOverrideDialog> createState() =>
      _GameEmulatorOverrideDialogState();
}

class _GameEmulatorOverrideDialogState
    extends State<_GameEmulatorOverrideDialog> {
  late final TextEditingController _coreCtrl;
  late final TextEditingController _argsCtrl;
  List<EmulatorEntry> _entries = const <EmulatorEntry>[];
  String? _package;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _coreCtrl = TextEditingController(text: widget.initial?.core ?? '');
    _argsCtrl = TextEditingController(text: widget.initial?.args ?? '');
    _package = widget.initial?.emulator?.packageName;
    _load();
  }

  @override
  void dispose() {
    _coreCtrl.dispose();
    _argsCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final entries = await EmulatorService.instance.entriesFor(
      widget.platformName,
    );
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final platformKey = emulatorPlatformKey(widget.platformName);
    final cores = coresFor(platformKey);
    final recommended = _entries.where((e) => e.candidate.recommended).toList();
    // 平台默认模拟器可能是用户从「其它应用」里手动指定的，不在预置候选里；
    // 单独补一项，否则下拉框会因为值不在 items 中触发断言。
    final custom = _package != null &&
            !_entries.any((e) => e.candidate.packageName == _package)
        ? widget.initial?.emulator
        : null;
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Text('本游戏的启动设置'),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '只影响这一个游戏；未选择的项目沿用平台默认配置。',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11.5,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '模拟器',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<String?>(
                      initialValue: _package,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: '沿用平台默认',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('沿用平台默认'),
                        ),
                        for (final entry in _entries)
                          DropdownMenuItem<String?>(
                            value: entry.candidate.packageName,
                            child: Text(
                              '${entry.candidate.label}'
                              '${entry.versionLabel.isEmpty ? "" : " · ${entry.versionLabel}"}'
                              '${entry.usable ? "" : "（未安装）"}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        if (custom != null)
                          DropdownMenuItem<String?>(
                            value: custom.packageName,
                            child: Text(
                              '${custom.label}（自定义）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) => setState(() => _package = value),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '核心（RetroArch 专用）',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _coreCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: cores.isEmpty
                            ? '例如 mgba_libretro_android.so'
                            : cores.first,
                      ),
                    ),
                    if (cores.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final core in cores.take(4))
                            ActionChip(
                              label: Text(core, style: const TextStyle(fontSize: 10)),
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  setState(() => _coreCtrl.text = core),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      '启动参数',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _argsCtrl,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: '每行一个 key=value，例如\nCONFIGFILE=/sdcard/retroarch.cfg',
                      ),
                    ),
                    if (recommended.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        '推荐：${recommended.map((e) => e.candidate.label).join("、")}',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(const GameEmulatorOverride()),
          child: const Text('恢复平台默认'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: () {
            EmulatorConfig? emulator;
            if (_package != null) {
              for (final entry in _entries) {
                if (entry.candidate.packageName == _package) {
                  emulator = entry.candidate.toConfig();
                  break;
                }
              }
              // 选中的是手动指定的应用：沿用原配置，避免保存后丢失模拟器。
              if (emulator == null &&
                  custom != null &&
                  custom.packageName == _package) {
                emulator = custom;
              }
            }
            Navigator.of(context).pop(
              GameEmulatorOverride(
                emulator: emulator,
                core: _coreCtrl.text.trim().isEmpty
                    ? null
                    : _coreCtrl.text.trim(),
                args: _argsCtrl.text.trim().isEmpty
                    ? null
                    : _argsCtrl.text.trim(),
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}