import 'package:path/path.dart' as p;

/// 按游戏名在存档目录里匹配属于该游戏的文件。
///
/// 多数模拟器用游戏名命名存档（RetroArch 的 `Game Name.srm`、
/// `states/Game Name.state1`、以及部分模拟器的 `saves/Game Name/` 目录），
/// 因此这里把路径的每一级与「去掉地区/版本标注后的游戏名」做子串比对。
/// 名字过短（少于 3 个有效字符）时返回 null，调用方应退回全量同步前先征得确认。
class GameSaveMatcher {
  GameSaveMatcher._(this.gameName, this._keys);

  final String gameName;
  final List<String> _keys;

  static final RegExp _tagPattern =
      RegExp(r'[\(\[（【][^\)\]）】]*[\)\]）】]');
  // 保留拉丁字母、数字、中日文假名、汉字与韩文，其余（空格/标点/符号）视为噪声。
  static final RegExp _noisePattern =
      RegExp(r'[^0-9a-z\u3040-\u30ff\u4e00-\u9fff\uac00-\ud7af]+');

  static String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(_tagPattern, ' ')
      .replaceAll(_noisePattern, '');

  static GameSaveMatcher? forGame(String gameName) {
    final raw = gameName.trim();
    if (raw.isEmpty) return null;
    final keys = <String>{_normalize(raw)}
      ..removeWhere((key) => key.length < 3);
    if (keys.isEmpty) return null;
    return GameSaveMatcher._(raw, keys.toList());
  }

  /// 允许游戏名后带存档槽位标记，如 `Game Name.state1`、`Game Name slot 2`。
  ///
  /// 不接受裸数字后缀，否则「Game」会连「Game 2」这种续作一起匹配。
  static final RegExp _slotSuffix = RegExp(r'^(slot|state|save|srm)[0-9]{0,2}$');

  /// 匹配存档相对路径：文件名或任一级目录名与游戏名一致即视为该游戏的存档。
  ///
  /// 这里刻意不用「包含」判断，否则名字里带通用词的条目（如 `Mario`）
  /// 会把同系列其它游戏的存档一起同步，反而带来误覆盖风险。
  bool matches(String relativePath) {
    final lower = relativePath.toLowerCase();
    if (lower.isEmpty) return false;
    for (final segment in lower.split('/')) {
      if (segment.isEmpty) continue;
      final stem = _normalize(p.basenameWithoutExtension(segment));
      if (stem.isEmpty) continue;
      for (final key in _keys) {
        if (stem == key) return true;
        if (stem.startsWith(key) &&
            _slotSuffix.hasMatch(stem.substring(key.length))) {
          return true;
        }
      }
    }
    return false;
  }
}
