import 'package:flutter/material.dart';

import '../data/emulator_catalog.dart';
import '../models/emulator.dart';
import '../models/gamepad_binding.dart';
import '../services/emulator_service.dart';
import '../theme.dart';
import 'console_panel.dart';
import 'gamepad_dialog.dart';

/// 选择结果：`config == null && removed == true` 表示清除该平台的默认模拟器。
class EmulatorPickResult {
  final EmulatorConfig? config;
  final bool removed;

  const EmulatorPickResult({this.config, this.removed = false});
}

/// 弹出模拟器选择框；用户取消时返回 null。
///
/// 走 [showGamepadDialog]：这个弹窗常在「启动游戏」时被拉起，手柄用户必须
/// 能直接上下选模拟器，而不是拿焦点去撞背景页面。
Future<EmulatorPickResult?> showEmulatorPicker(
  BuildContext context, {
  required String platformName,
  EmulatorConfig? initial,
}) {
  return showGamepadDialog<EmulatorPickResult>(
    context: context,
    // 面板顶部有「重新扫描」，按几何顺序抢焦点会落到它上面；
    // 这里等列表加载完，由 _focusFirstOption 把焦点直接交给第一行。
    autofocusFirst: false,
    builder: (context) =>
        _EmulatorPickerDialog(platformName: platformName, initial: initial),
  );
}

class _EmulatorPickerDialog extends StatefulWidget {
  final String platformName;
  final EmulatorConfig? initial;

  const _EmulatorPickerDialog({required this.platformName, this.initial});

  @override
  State<_EmulatorPickerDialog> createState() => _EmulatorPickerDialogState();
}

class _EmulatorPickerDialogState extends State<_EmulatorPickerDialog> {
  final EmulatorService _service = EmulatorService.instance;
  final TextEditingController _coreController = TextEditingController();

  EmulatorConfig? _selected;
  List<EmulatorCandidate> _candidates = <EmulatorCandidate>[];
  List<EmulatorCandidate> _notInstalled = <EmulatorCandidate>[];
  List<InstalledApp> _otherApps = <InstalledApp>[];
  bool _loading = true;
  bool _passRom = true;

  /// 每行的焦点节点按包名缓存：选中项变化会重建整棵列表，
  /// 节点跟着重建的话焦点会瞬间掉到对话框作用域上（表现为「手柄按了就没了」）。
  final Map<String, FocusNode> _rowNodes = <String, FocusNode>{};

  FocusNode _rowNode(String id) => _rowNodes.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'emulator-pick-$id'),
  );

  String get _platformKey => emulatorPlatformKey(widget.platformName);

  @override
  void initState() {
    super.initState();
    _selected = widget.initial;
    _coreController.text = widget.initial?.core ?? '';
    _load();
  }

  @override
  void dispose() {
    for (final node in _rowNodes.values) {
      node.dispose();
    }
    _rowNodes.clear();
    _coreController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final allPreset = emulatorCandidates(widget.platformName);
    final candidates = await _service.installedCandidates(widget.platformName);
    final apps = await _service.installedApps(refresh: true);
    if (!mounted) return;
    final installedPkgs = apps.map((a) => a.packageName).toSet();
    final presetPackages = allPreset.map((c) => c.packageName).toSet();
    setState(() {
      _candidates = candidates;
      _notInstalled = allPreset
          .where((c) => !installedPkgs.contains(c.packageName))
          .toList();
      _otherApps = apps
          .where((app) => !presetPackages.contains(app.packageName))
          .toList();
      _loading = false;
    });
    // 加载完成前没有任何可聚焦项，手柄按 A 只会落到「取消」上；
    // 列表出来后帧尾把焦点交给第一行，用户按方向键即可继续。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _loading) return;
      _focusFirstOption();
    });
  }

  /// 把焦点交给列表里第一行可选项（有选中项时优先回到选中那一行）。
  ///
  /// 面板顶部还有「重新扫描」等工具按钮，只按几何位置取最靠前的控件会落到
  /// 它们身上，手柄用户打开弹窗后得先往下按两下才开始选模拟器。
  ///
  /// 这里不再判断 `highlightMode`：手柄只报轴、不产生 KeyEvent 时它一直停在
  /// touch 模式，于是焦点永远留在对话框作用域上，方向键只能把选中丢给按钮栏。
  void _focusFirstOption() {
    final scope = FocusManager.instance.primaryFocus?.nearestScope;
    if (scope == null) return;
    final rows = <FocusNode>[
      for (final node in scope.traversalDescendants)
        if (node is! FocusScopeNode &&
            node.canRequestFocus &&
            node.context != null &&
            (node.debugLabel?.startsWith('emulator-pick-') ?? false))
          node,
    ];
    final selectedPackage = _selected?.packageName;
    final preferred = selectedPackage == null
        ? null
        : rows.cast<FocusNode?>().firstWhere(
            (node) => node?.debugLabel == 'emulator-pick-$selectedPackage',
            orElse: () => null,
          );
    if (preferred != null) {
      preferred.requestFocus();
      return;
    }
    if (rows.isNotEmpty) {
      rows.first.requestFocus();
      return;
    }
    FocusNode? best;
    var bestTop = double.infinity;
    var bestLeft = double.infinity;
    for (final node in scope.traversalDescendants) {
      if (node is FocusScopeNode) continue;
      if (!node.canRequestFocus || node.context == null) continue;
      final rect = node.rect;
      if (rect.isEmpty) continue;
      if (rect.top > bestTop + 0.5) continue;
      if ((rect.top - bestTop).abs() <= 0.5 && rect.left >= bestLeft) continue;
      best = node;
      bestTop = rect.top;
      bestLeft = rect.left;
    }
    best?.requestFocus();
  }

  void _selectCandidate(EmulatorCandidate candidate) {
    setState(() {
      _selected = candidate.toConfig();
      _passRom = true;
      _coreController.text = candidate.core ?? '';
    });
  }

  void _selectApp(InstalledApp app) {
    setState(() {
      _selected = EmulatorConfig(
        label: app.label,
        packageName: app.packageName,
        // DraStic / Citra 系 / ARMSX2 这类模拟器不接受通用的 content://，
        // 手选后也要落到它们各自的直载方式上，否则只会打开主界面。
        mode: _passRom
            ? (preferredLaunchModeForPackage(app.packageName) ??
                  LaunchMode.view)
            : LaunchMode.app,
      );
    });
  }

  void _applyCore(String core) {
    final selected = _selected;
    if (selected == null || selected.mode != LaunchMode.retroArch) return;
    setState(() => _selected = selected.copyWith(core: core));
  }

  bool _isSelectedPackage(String packageName) =>
      _selected?.packageName == packageName;

  Future<void> _rescan() async {
    setState(() => _loading = true);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return ConsolePanel(
      title: '默认模拟器',
      subtitle: '${widget.platformName} · 启动该平台游戏时使用的应用',
      icon: Icons.gamepad_rounded,
      headerActions: [
        ConsoleActionButton(
          label: _loading ? '扫描中' : '重新扫描',
          icon: Icons.refresh_rounded,
          enabled: !_loading,
          onTap: _rescan,
        ),
      ],
      body: _loading
          ? const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : ListView(
              padding: EdgeInsets.zero,
              children: [
                if (_candidates.isNotEmpty) ...[
                  ConsoleSectionHeader(
                    '已安装的推荐模拟器',
                    subtitle: '${_candidates.length} 个',
                  ),
                  for (final candidate in _candidates)
                    _candidateTile(candidate),
                ] else if (emulatorCandidates(widget.platformName).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                    child: Text(
                      '未检测到该平台的推荐模拟器，请先安装，'
                      '或从下方已安装应用中选择',
                      style: TextStyle(
                        color: AppTheme.warning.withValues(alpha: 0.9),
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (_notInstalled.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  const ConsoleSectionHeader(
                    '未安装的推荐模拟器',
                    icon: Icons.download_for_offline_outlined,
                  ),
                  for (final candidate in _notInstalled)
                    _candidateTile(candidate, installed: false),
                ],
                if (_selected?.mode == LaunchMode.retroArch) ...[
                  const SizedBox(height: 8),
                  const ConsoleSectionHeader(
                    'RetroArch 核心',
                    icon: Icons.memory_rounded,
                  ),
                  _coreSelector(),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 8),
                ConsoleSectionHeader(
                  '其他已安装应用',
                  subtitle: _otherApps.isEmpty
                      ? null
                      : '${_otherApps.length} 个',
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      '把游戏文件传给所选应用',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 12,
                      ),
                    ),
                    subtitle: Text(
                      '关闭后仅打开应用主界面',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                    value: _passRom,
                    onChanged: (value) {
                      setState(() {
                        _passRom = value;
                        final selected = _selected;
                        if (selected != null &&
                            selected.mode != LaunchMode.retroArch) {
                          _selected = selected.copyWith(
                            mode: value
                                ? (preferredLaunchModeForPackage(
                                        selected.packageName,
                                      ) ??
                                      LaunchMode.view)
                                : LaunchMode.app,
                          );
                        }
                      });
                    },
                  ),
                ),
                if (_otherApps.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      '未读取到其他应用',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  )
                else
                  for (final app in _otherApps)
                    _optionTile(
                      title: app.label,
                      subtitle: app.packageName,
                      selected: _isSelectedPackage(app.packageName),
                      onTap: () => _selectApp(app),
                      focusNode: _rowNode(app.packageName),
                    ),
              ],
            ),
      actions: [
        if (widget.initial != null)
          ConsoleActionButton(
            label: '清除设置',
            icon: Icons.delete_outline_rounded,
            variant: ConsoleButtonVariant.danger,
            tooltip: '清除后不再同步回本机',
            onTap: () =>
                Navigator.pop(context, const EmulatorPickResult(removed: true)),
          ),
        ConsoleActionButton(
          label: '取消',
          action: GamepadAction.back,
          onTap: () => Navigator.pop(context),
        ),
        ConsoleActionButton(
          label: '保存',
          action: GamepadAction.open,
          variant: ConsoleButtonVariant.primary,
          enabled: _selected != null,
          onTap: () => Navigator.pop(
            context,
            EmulatorPickResult(config: _normalizedSelection()),
          ),
        ),
      ],
      hints: const [
        GamepadHint('选择', glyph: '↑↓'),
        GamepadHint('保存', action: GamepadAction.open),
        GamepadHint('取消', action: GamepadAction.back),
      ],
    );
  }

  /// RetroArch 未指定核心时补上该平台的推荐核心，避免启动后停在菜单。
  EmulatorConfig _normalizedSelection() {
    final selected = _selected!;
    if (selected.mode != LaunchMode.retroArch) return selected;
    final core = (selected.core ?? '').trim();
    if (core.isNotEmpty) return selected;
    final cores = coresFor(_platformKey);
    return selected.copyWith(core: cores.isEmpty ? null : cores.first);
  }

  Widget _candidateTile(EmulatorCandidate c, {bool installed = true}) {
    return Opacity(
      opacity: installed ? 1 : 0.6,
      child: _optionTile(
        title: c.label,
        subtitle: c.packageName,
        selected: _isSelectedPackage(c.packageName),
        onTap: installed ? () => _selectCandidate(c) : () {},
        enabled: installed,
        kind: c.kind,
        recommended: c.recommended,
        focusNode: installed ? _rowNode(c.packageName) : null,
      ),
    );
  }

  Widget _optionTile({
    required String title,
    required String subtitle,
    required bool selected,
    required VoidCallback onTap,
    String? trailing,
    bool enabled = true,
    EmulatorKind? kind,
    bool recommended = false,
    FocusNode? focusNode,
  }) {
    return InkWell(
      focusNode: focusNode,
      focusColor: AppFocusRing.fill(),
      borderRadius: BorderRadius.circular(10),
      onTap: enabled ? onTap : null,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 2),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppTheme.accent : AppTheme.border,
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 16,
              color: selected ? AppTheme.accent : AppTheme.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (recommended) ...[
                        const SizedBox(width: 6),
                        const _Tag(text: '推荐', highlight: true),
                      ],
                      if (kind != null) ...[
                        const SizedBox(width: 5),
                        _Tag(
                          text: kind == EmulatorKind.retroArch
                              ? 'RetroArch'
                              : '独立',
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (!enabled)
              Padding(
                padding: EdgeInsets.only(left: 6),
                child: Text(
                  '未安装',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
                ),
              )
            else if (trailing != null)
              Text(
                trailing,
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
          ],
        ),
      ),
    );
  }

  Widget _coreSelector() {
    final cores = coresFor(_platformKey);
    final current = _selected?.core ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (var i = 0; i < cores.length; i++)
              ChoiceChip(
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      cores[i].replaceAll('_libretro_android.so', ''),
                      style: const TextStyle(fontSize: 11),
                    ),
                    if (i == 0) ...[
                      const SizedBox(width: 5),
                      Text(
                        '默认',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppTheme.accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
                selected: current == cores[i],
                onSelected: (_) {
                  _coreController.text = cores[i];
                  _applyCore(cores[i]);
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _coreController,
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
          decoration: const InputDecoration(
            isDense: true,
            labelText: '核心文件',
            hintText: '例如 mgba_libretro_android.so 或绝对路径',
          ),
          onSubmitted: _applyCore,
          onChanged: _applyCore,
        ),
      ],
    );
  }
}

/// 模拟器类型 / 推荐状态的小徽标。
class _Tag extends StatelessWidget {
  final String text;
  final bool highlight;

  const _Tag({required this.text, this.highlight = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: highlight
            ? AppTheme.accent.withValues(alpha: 0.16)
            : AppTheme.subtleFill,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: highlight ? AppTheme.accent : AppTheme.border,
          width: 0.8,
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: highlight ? AppTheme.accent : AppTheme.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
