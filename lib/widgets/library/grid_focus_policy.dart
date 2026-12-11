import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// 游戏网格的方向键遍历策略：上下左右都只走到「正对着」的那张卡。
///
/// 默认的 [ReadingOrderTraversalPolicy] 有两处不适合密集的卡片网格：
///
/// 1. 它维护一份「反向按键恢复历史」：刚按过 ↓ 再按 ↑，会先把焦点交还给
///    上一次离开的节点。于是从第二行第一列往上按，会落到第一行最后一列，
///    而不是正上方那张；
/// 2. 跨行时用「投影带」取候选，卡片尺寸 / 间距一变就容易选到同行末尾。
///
/// 这里换成纯几何判定：先在按键方向上筛出候选，再按
/// `主轴距离 + 垂直偏移` 打分取最小。正上方 / 正下方 / 正左 / 正右
/// 的卡片主轴距离最小、偏移为 0，因此永远优先命中，四个方向逻辑一致。
class GridTraversalPolicy extends FocusTraversalPolicy {
  const GridTraversalPolicy();

  @override
  Iterable<FocusNode> sortDescendants(
    Iterable<FocusNode> descendants,
    FocusNode currentNode,
  ) {
    final nodes = descendants.toList();
    // 阅读顺序：行优先，同一行内按列。焦点遍历（Tab / nextFocus）用它，
    // 保证顺序与卡片在网格里的视觉顺序一致。
    mergeSort<FocusNode>(
      nodes,
      compare: (a, b) {
        final ra = a.rect;
        final rb = b.rect;
        final dy = ra.center.dy - rb.center.dy;
        if (dy.abs() > ra.height / 2) return dy < 0 ? -1 : 1;
        final dx = ra.center.dx - rb.center.dx;
        if (dx == 0) return 0;
        return dx < 0 ? -1 : 1;
      },
    );
    return nodes;
  }

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    final target = findFirstFocusInDirection(currentNode, direction);
    if (target == null) return false;
    requestFocusCallback(target);
    return true;
  }

  @override
  FocusNode? findFirstFocusInDirection(
    FocusNode currentNode,
    TraversalDirection direction,
  ) {
    final context = currentNode.context;
    if (context == null) return null;
    final scope = currentNode.nearestScope;
    if (scope == null) return null;

    // 只在同一个滚动容器内部找候选：网格之外的顶栏、标签条不参与方向遍历，
    // 否则往上按会莫名其妙跳到顶栏按钮上。
    final scrollable = Scrollable.maybeOf(context);
    final origin = currentNode.rect.center;

    FocusNode? best;
    var bestScore = double.infinity;
    for (final node in scope.traversalDescendants) {
      if (node == currentNode) continue;
      if (!node.canRequestFocus || node.skipTraversal) continue;
      final nodeContext = node.context;
      if (nodeContext == null) continue;
      if (!identical(Scrollable.maybeOf(nodeContext), scrollable)) continue;

      final rect = node.rect;
      if (rect.isEmpty) continue;
      final dx = rect.center.dx - origin.dx;
      final dy = rect.center.dy - origin.dy;

      double primary;
      double cross;
      switch (direction) {
        case TraversalDirection.up:
          if (dy >= -1) continue;
          primary = -dy;
          cross = dx.abs();
        case TraversalDirection.down:
          if (dy <= 1) continue;
          primary = dy;
          cross = dx.abs();
        case TraversalDirection.left:
          if (dx >= -1) continue;
          primary = -dx;
          cross = dy.abs();
        case TraversalDirection.right:
          if (dx <= 1) continue;
          primary = dx;
          cross = dy.abs();
      }

      // 主轴距离 + 垂直偏移：正对的卡片偏移为 0，永远比同方向里错位的那张
      // 得分低；没有正对候选时才退而求其次，取偏移最小的一张。
      final score = primary + cross;
      if (score < bestScore) {
        bestScore = score;
        best = node;
      }
    }
    return best;
  }
}
