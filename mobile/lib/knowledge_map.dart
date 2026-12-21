import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'knowledge_tree.dart';
import 'models.dart';

String knowledgeMapVirtualId(KnowledgeTree tree, String prefix) {
  var value = prefix;
  while (tree.byId.containsKey(value)) {
    value += '\u0000';
  }
  return value;
}

class KnowledgeMapGeometry {
  final Map<String, Rect> boxes;
  final List<(String, String)> lines;
  final Size size;
  KnowledgeMapGeometry(this.boxes, this.lines, this.size);

  static KnowledgeMapGeometry layout(
    String root,
    Map<String, List<String>> children,
    double Function(String id) measure, {
    double Function(String id)? measureHeight,
  }) {
    final heights = <String, double>{};
    final widths = <String, double>{};
    final columns = <double>[];
    final parents = <String, String>{};
    final visited = <String>{root};
    final visibleChildren = <String, List<String>>{};
    final order = <(String, int)>[];
    final stack = [(root, 0)];
    while (stack.isNotEmpty) {
      final (id, depth) = stack.removeLast();
      final width = measure(id);
      widths[id] = width;
      heights[id] = measureHeight?.call(id) ?? 46;
      if (depth == columns.length) columns.add(0);
      columns[depth] = math.max(columns[depth], width);
      order.add((id, depth));
      final descendants = (children[id] ?? <String>[])
          .where(visited.add)
          .toList();
      visibleChildren[id] = descendants;
      for (final child in descendants.reversed) {
        parents[child] = id;
        stack.add((child, depth + 1));
      }
    }
    final spans = <String, double>{};
    final childSpans = <String, double>{};
    for (final (id, _) in order.reversed) {
      final total = visibleChildren[id]!.fold<double>(
        0,
        (sum, child) => sum + spans[child]!,
      );
      childSpans[id] = total;
      spans[id] = math.max(heights[id]! + 18, total);
    }
    final tops = {root: 15.0};
    final centers = <String, double>{};
    for (final (id, _) in order) {
      final center = tops[id]! + spans[id]! / 2;
      centers[id] = center;
      var top = center - childSpans[id]! / 2;
      for (final child in visibleChildren[id]!) {
        tops[child] = top;
        top += spans[child]!;
      }
    }
    var x = 24.0;
    final offsets = <double>[];
    for (final width in columns) {
      offsets.add(x);
      x += width + 64;
    }
    final boxes = {
      for (final (id, depth) in order)
        id: Rect.fromLTWH(
          offsets[depth],
          centers[id]! - heights[id]! / 2,
          widths[id]!,
          heights[id]!,
        ),
    };
    return KnowledgeMapGeometry(
      boxes,
      parents.entries.map((entry) => (entry.value, entry.key)).toList(),
      Size(x, spans[root]! + 30),
    );
  }
}

// Clamp gesture, fling and restored positions alike, including when a branch
// becomes smaller than the viewport. Keep the scale chosen by the reader.
class KnowledgeMapController extends TransformationController {
  Size? viewport;
  KnowledgeMapGeometry? geometry;

  @override
  set value(Matrix4 next) {
    final view = viewport;
    final area = geometry;
    if (view == null || area == null || view.isEmpty) {
      super.value = next;
      return;
    }
    final scale = next.entry(0, 0);
    double limit(double offset, double window, double extent) {
      final margin = math.min(window * .38, extent * scale / 2);
      return offset.clamp(margin - extent * scale, window - margin);
    }

    final x = limit(next.entry(0, 3), view.width, area.size.width);
    final y = limit(next.entry(1, 3), view.height, area.size.height);
    // A sparse tree can have blank corners inside its bounding rectangle.
    // Keep at least one node within reach after a diagonal fling.
    final inset = math.min(36.0, view.shortestSide * .2);
    var distance = double.infinity;
    var correction = Offset.zero;
    for (final box in area.boxes.values) {
      final dx = 0.0.clamp(
        inset - box.right * scale - x,
        view.width - inset - box.left * scale - x,
      );
      final dy = 0.0.clamp(
        inset - box.bottom * scale - y,
        view.height - inset - box.top * scale - y,
      );
      final squared = dx * dx + dy * dy;
      if (squared < distance) {
        distance = squared;
        correction = Offset(dx, dy);
        if (distance == 0) break;
      }
    }
    super.value = next.clone()
      ..setTranslationRaw(x + correction.dx, y + correction.dy, 0);
  }
}

class KnowledgeMap extends StatefulWidget {
  final KnowledgeTree tree;
  final String? branch;
  final String? selected;
  final KnowledgeMapController transform;
  final Set<String> collapsed;
  final ValueChanged<String> toggle;
  final bool firstView;
  final bool focusOnOpen;
  final ValueChanged<KnowledgeNode> select;
  final ValueChanged<KnowledgeNode> edit;
  final bool Function(KnowledgeNode source, String? target) canMove;
  final void Function(KnowledgeNode source, String? target) move;
  final VoidCallback onInteractionEnd;

  const KnowledgeMap({
    super.key,
    required this.tree,
    required this.branch,
    required this.selected,
    required this.transform,
    required this.collapsed,
    required this.toggle,
    required this.firstView,
    required this.focusOnOpen,
    required this.select,
    required this.edit,
    required this.canMove,
    required this.move,
    required this.onInteractionEnd,
  });

  @override
  State<KnowledgeMap> createState() => _KnowledgeMapState();
}

class _KnowledgeMapState extends State<KnowledgeMap> {
  bool _positioned = false;
  String? _requestedNode;
  KnowledgeMapGeometry? _layout;
  KnowledgeTree? _layoutTree;
  Object? _layoutKey;
  final _accents = <String, Color>{};
  (String, Offset)? _anchor;
  static const _palette = [
    Color(0xff3668c9),
    Color(0xff138278),
    Color(0xff8861b2),
    Color(0xffb36824),
    Color(0xffad5271),
  ];

  void _toggle(String id) {
    final rect = _layout!.boxes[id]!;
    _anchor = (
      id,
      MatrixUtils.transformPoint(widget.transform.value, rect.centerRight),
    );
    widget.toggle(id);
  }

  @override
  void didUpdateWidget(KnowledgeMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branch != widget.branch) {
      _requestedNode =
          widget.branch ?? knowledgeMapVirtualId(widget.tree, '\u0001');
    } else if (oldWidget.tree != widget.tree &&
        oldWidget.selected != widget.selected) {
      _requestedNode = widget.selected;
    }
  }

  void _fit(Size viewport, KnowledgeMapGeometry geometry) {
    final zoom = math
        .min(
          1.0,
          math.min(
            viewport.width / geometry.size.width,
            viewport.height / geometry.size.height,
          ),
        )
        .clamp(0.0001, 1.0);
    widget.transform.value = Matrix4.diagonal3Values(zoom, zoom, zoom)
      ..setTranslationRaw(
        math.max(0, (viewport.width - geometry.size.width * zoom) / 2),
        math.max(0, (viewport.height - geometry.size.height * zoom) / 2),
        0,
      );
    widget.onInteractionEnd();
  }

  void _focus(Size view, Rect box) {
    final scale = widget.transform.value.entry(0, 0).abs().clamp(0.85, 2.5);
    widget.transform.value = Matrix4.diagonal3Values(scale, scale, scale)
      ..setTranslationRaw(
        view.width / 2 - box.center.dx * scale,
        math.max(16, (view.height - box.height * scale) / 2) - box.top * scale,
        0,
      );
    widget.onInteractionEnd();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paperRoot = knowledgeMapVirtualId(widget.tree, '\u0001');
    final pendingRoot = knowledgeMapVirtualId(widget.tree, '\u0002');
    final root = widget.branch ?? paperRoot;
    final nodes = widget.tree.byId;
    final pending = widget.tree.pending;
    final options = widget.tree.children;
    String label(String id) => switch (id) {
      final value when value == paperRoot =>
        widget.tree.paper.title.isEmpty ? '知识纸片' : widget.tree.paper.title,
      final value when value == pendingRoot => '待整理 ${pending.length}',
      _ => knowledgeText(nodes[id]!),
    };
    List<String> childrenOf(String id) => switch (id) {
      final value when value == paperRoot => [
        for (final child in options[null] ?? <KnowledgeNode>[]) child.id,
        if (pending.isNotEmpty) pendingRoot,
      ],
      final value when value == pendingRoot => pending.toList()..sort(),
      _ => (options[id] ?? <KnowledgeNode>[]).map((node) => node.id).toList(),
    };
    final scaler = MediaQuery.textScalerOf(context);
    final style = theme.textTheme.bodyMedium!.copyWith(
      height: 1.5,
      fontSize: 15,
    );
    TextStyle styleFor(String id) => style.copyWith(
      fontWeight: id == root || childrenOf(id).isNotEmpty
          ? FontWeight.w600
          : FontWeight.normal,
    );
    final direction = Directionality.of(context);
    final maxWidth = (MediaQuery.sizeOf(context).width * .64).clamp(
      160.0,
      268.0,
    );
    final layoutKey = (
      root,
      scaler,
      direction,
      style,
      maxWidth,
      widget.collapsed,
    );
    if (_layoutTree != widget.tree || _layoutKey != layoutKey) {
      final heights = <String, double>{};
      final children = {
        for (final id in [paperRoot, pendingRoot, ...nodes.keys])
          id: widget.collapsed.contains(id) ? <String>[] : childrenOf(id),
      };
      _layout = KnowledgeMapGeometry.layout(root, children, (id) {
        final painter = TextPainter(
          text: TextSpan(text: label(id), style: styleFor(id)),
          textDirection: direction,
          textScaler: scaler,
        )..layout(maxWidth: maxWidth);
        heights[id] = math.max(48, painter.height.ceilToDouble() + 22);
        final width = math.max(88.0, painter.width.ceilToDouble() + 28);
        painter.dispose();
        return width;
      }, measureHeight: (id) => heights[id]!);
      _accents.clear();
      _accents[root] = theme.colorScheme.primary;
      var branchIndex = 0;
      for (final (parent, child) in _layout!.lines) {
        _accents[child] = parent == root
            ? _palette[branchIndex++ % _palette.length]
            : _accents[parent]!;
      }
      _layoutTree = widget.tree;
      _layoutKey = layoutKey;
    }
    final geometry = _layout!;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        final controller = widget.transform;
        final resized =
            controller.viewport != viewport || controller.geometry != geometry;
        controller.viewport = viewport;
        controller.geometry = geometry;
        final anchor = _anchor;
        _anchor = null;
        if (anchor != null && geometry.boxes.containsKey(anchor.$1)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || geometry != _layout) return;
            final now = MatrixUtils.transformPoint(
              controller.value,
              geometry.boxes[anchor.$1]!.centerRight,
            );
            final delta = anchor.$2 - now;
            final old = controller.value;
            controller.value = old.clone()
              ..setTranslationRaw(
                old.entry(0, 3) + delta.dx,
                old.entry(1, 3) + delta.dy,
                0,
              );
            widget.onInteractionEnd();
          });
        } else if ((!_positioned && (widget.firstView || widget.focusOnOpen)) ||
            _requestedNode != null) {
          final selected = geometry.boxes[_requestedNode ?? widget.selected];
          _requestedNode = null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _focus(viewport, selected ?? geometry.boxes[root]!);
          });
        } else if (resized) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && geometry == _layout) {
              controller.value = controller.value;
            }
          });
        }
        _positioned = true;
        final viewportRect = Offset.zero & viewport;
        return Stack(
          children: [
            InteractiveViewer(
              transformationController: widget.transform,
              constrained: false,
              boundaryMargin: EdgeInsets.symmetric(
                horizontal:
                    viewport.width / math.min(controller.value.entry(0, 0), .5),
                vertical:
                    viewport.height /
                    math.min(controller.value.entry(0, 0), .5),
              ),
              minScale: 0.0001,
              maxScale: 2.5,
              onInteractionEnd: (_) => widget.onInteractionEnd(),
              child: SizedBox(
                width: geometry.size.width,
                height: geometry.size.height,
                child: ValueListenableBuilder<Matrix4>(
                  valueListenable: widget.transform,
                  builder: (context, matrix, _) {
                    final visible = Rect.fromPoints(
                      widget.transform.toScene(viewportRect.topLeft),
                      widget.transform.toScene(viewportRect.bottomRight),
                    ).inflate(40);
                    return Stack(
                      children: [
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _KnowledgeLinks(
                              geometry,
                              _accents,
                              visible,
                            ),
                          ),
                        ),
                        for (final entry in geometry.boxes.entries)
                          if (visible.overlaps(entry.value))
                            Positioned.fromRect(
                              key: ValueKey(entry.key),
                              rect: entry.value,
                              child: _node(
                                context,
                                entry.key,
                                nodes[entry.key],
                                label(entry.key),
                                styleFor(entry.key),
                                entry.key == root,
                                canReceive: entry.key != pendingRoot,
                              ),
                            ),
                        for (final entry in geometry.boxes.entries)
                          if (visible.overlaps(entry.value) &&
                              childrenOf(entry.key).isNotEmpty)
                            Positioned(
                              left: entry.value.right,
                              top: entry.value.center.dy - 22,
                              child: IconButton(
                                tooltip: widget.collapsed.contains(entry.key)
                                    ? '展开分支'
                                    : '折叠分支',
                                constraints: const BoxConstraints.tightFor(
                                  width: 44,
                                  height: 44,
                                ),
                                onPressed: () => _toggle(entry.key),
                                icon: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: theme.colorScheme.surface,
                                    border: Border.all(
                                      color: _accents[entry.key]!,
                                    ),
                                  ),
                                  child: Icon(
                                    widget.collapsed.contains(entry.key)
                                        ? Icons.add
                                        : Icons.remove,
                                    size: 20,
                                    color: _accents[entry.key],
                                  ),
                                ),
                              ),
                            ),
                      ],
                    );
                  },
                ),
              ),
            ),
            Positioned(
              right: 12,
              bottom: 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FloatingActionButton.small(
                    heroTag: null,
                    tooltip: '定位节点',
                    onPressed: () => _focus(
                      viewport,
                      geometry.boxes[widget.selected] ?? geometry.boxes[root]!,
                    ),
                    child: const Icon(Icons.my_location_outlined),
                  ),
                  const SizedBox(height: 6),
                  FloatingActionButton.small(
                    heroTag: null,
                    tooltip: '适应窗口',
                    onPressed: () => _fit(viewport, geometry),
                    child: const Icon(Icons.fit_screen_outlined),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _node(
    BuildContext context,
    String id,
    KnowledgeNode? node,
    String label,
    TextStyle style,
    bool root, {
    required bool canReceive,
  }) {
    final colors = Theme.of(context).colorScheme;
    final chosen = widget.selected == id;
    final accent = _accents[id]!;
    final pill = DragTarget<KnowledgeNode>(
      onWillAcceptWithDetails: (value) =>
          canReceive && widget.canMove(value.data, node?.id),
      onAcceptWithDetails: (value) => widget.move(value.data, node?.id),
      builder: (context, possible, _) => Material(
        color: root
            ? accent
            : Color.alphaBlend(
                accent.withValues(
                  alpha: chosen || possible.isNotEmpty ? .14 : .045,
                ),
                colors.surface,
              ),
        elevation: chosen ? 2 : 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: chosen ? accent : accent.withValues(alpha: .33),
            width: chosen ? 1.8 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: node == null ? null : () => widget.select(node),
          onDoubleTap: node == null ? null : () => widget.edit(node),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                label,
                style: style.copyWith(
                  color: root ? colors.onPrimary : colors.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return node == null
        ? pill
        : LongPressDraggable<KnowledgeNode>(
            data: node,
            feedback: Material(
              elevation: 4,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: SizedBox(
                  width: 200,
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            child: pill,
          );
  }
}

class _KnowledgeLinks extends CustomPainter {
  final KnowledgeMapGeometry geometry;
  final Map<String, Color> accents;
  final Rect visible;
  _KnowledgeLinks(this.geometry, this.accents, this.visible);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 1.7
      ..style = PaintingStyle.stroke;
    for (final (parent, child) in geometry.lines) {
      paint.color = accents[child]!.withValues(alpha: .58);
      final from = geometry.boxes[parent]!.centerRight;
      final to = geometry.boxes[child]!.centerLeft;
      if (!visible.overlaps(Rect.fromPoints(from, to).inflate(1))) continue;
      final half = (from.dx + to.dx) / 2;
      canvas.drawPath(
        Path()
          ..moveTo(from.dx, from.dy)
          ..cubicTo(half, from.dy, half, to.dy, to.dx, to.dy),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_KnowledgeLinks oldDelegate) =>
      geometry != oldDelegate.geometry ||
      accents != oldDelegate.accents ||
      visible != oldDelegate.visible;
}
