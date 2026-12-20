import 'package:flutter/material.dart';

/// One reversible transition keeps the same list and editor mounted in flight.
class PaperTransition extends StatefulWidget {
  const PaperTransition({
    super.key,
    required this.overviewBuilder,
    required this.detail,
    required this.origin,
    required this.preview,
    required this.focusOnOpen,
    required this.disableAnimations,
  });

  final WidgetBuilder overviewBuilder;
  final Widget? detail;
  final Rect? origin;
  final Widget? preview;
  final FocusNode? focusOnOpen;
  final bool disableAnimations;

  @override
  State<PaperTransition> createState() => _PaperTransitionState();
}

class _PaperTransitionState extends State<PaperTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 540),
    reverseDuration: const Duration(milliseconds: 440),
  );
  // CurvedAnimation keeps the active curve when reversing mid-flight.
  late final _motion = CurvedAnimation(
    parent: _controller,
    curve: const Cubic(.28, .08, .22, 1),
    reverseCurve: const Cubic(.28, .06, .26, 1).flipped,
  );
  // Preserve the list element and avoid sorting/filtering it on every autosave.
  late Widget _overview;
  Widget? _page;

  @override
  void initState() {
    super.initState();
    _overview = Builder(builder: widget.overviewBuilder);
    _controller.addStatusListener(_onStatus);
    _updatePage();
  }

  @override
  void didUpdateWidget(PaperTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.detail == null) {
      _overview = Builder(builder: widget.overviewBuilder);
    }
    _updatePage();
  }

  void _updatePage() {
    final detail = widget.detail;
    if (detail != null) _page = detail;
    if (widget.disableAnimations) {
      final target = detail == null ? 0.0 : 1.0;
      if (_controller.value != target || _controller.isAnimating) {
        _controller.value = target;
      }
      _page = detail;
    } else if (detail != null && !_controller.isForwardOrCompleted) {
      _controller.forward();
    } else if (detail == null && _controller.isForwardOrCompleted) {
      _controller.reverse();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      setState(() => _page = null);
    } else if (status == AnimationStatus.completed) {
      setState(() {});
      final focus = widget.focusOnOpen;
      if (focus != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _controller.isCompleted &&
              widget.focusOnOpen == focus) {
            focus.requestFocus();
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    _controller.dispose();
    super.dispose();
  }

  Widget _previewLayer(Widget preview, Rect start, Rect bounds, double reveal) {
    final content = RepaintBoundary(child: preview);
    // Let the add button's background fill the mask without stretching its icon.
    final fromButton = start.width < 90;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: Opacity(
          opacity: 1 - reveal,
          child: fromButton
              ? content
              : OverflowBox(
                  alignment: Alignment.topCenter,
                  minWidth: start.width,
                  maxWidth: start.width,
                  minHeight: start.height,
                  maxHeight: start.height,
                  child: Transform.scale(
                    alignment: Alignment.topCenter,
                    scale: bounds.width / start.width,
                    child: content,
                  ),
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final preview = widget.preview;
    final overview = TickerMode(
      enabled: !_controller.isCompleted,
      child: Offstage(
        offstage: _controller.isCompleted,
        child: ExcludeFocus(
          excluding: page != null,
          child: IgnorePointer(
            ignoring: page != null,
            child: RepaintBoundary(child: _overview),
          ),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final screen = Offset.zero & constraints.biggest;
        final origin = widget.origin;
        final start =
            origin != null && !origin.isEmpty && origin.overlaps(screen)
            ? origin
            : Rect.fromCenter(
                center: screen.center,
                width: screen.width * .9,
                height: screen.height * .76,
              );
        return AnimatedBuilder(
          animation: _motion,
          child: page == null ? null : RepaintBoundary(child: page),
          builder: (context, editor) {
            final t = _motion.value;
            final bounds = Rect.lerp(start, screen, t)!;
            final reveal = const Interval(
              .08,
              .68,
              curve: Curves.easeInOut,
            ).transform(t);
            return Stack(
              fit: StackFit.expand,
              children: [
                Transform.scale(scale: 1 - .025 * t, child: overview),
                if (editor != null) ...[
                  ColoredBox(color: Colors.black.withValues(alpha: .105 * t)),
                  Positioned.fromRect(
                    rect: bounds,
                    child: IgnorePointer(
                      ignoring: widget.detail == null,
                      child: ClipRRect(
                        key: const ValueKey('paper-expansion'),
                        borderRadius: BorderRadius.circular(
                          16 * (1 - t) + 48 * t * (1 - t),
                        ),
                        child: ColoredBox(
                          color: Theme.of(context).colorScheme.surface,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (preview != null && reveal < 1)
                                _previewLayer(preview, start, bounds, reveal),
                              // Fixed constraints keep text and scrollables out of the
                              // per-frame layout path while the rounded mask grows.
                              OverflowBox(
                                alignment: Alignment.topCenter,
                                minWidth: screen.width,
                                maxWidth: screen.width,
                                minHeight: screen.height,
                                maxHeight: screen.height,
                                child: Transform.scale(
                                  alignment: Alignment.topCenter,
                                  scale: bounds.width / screen.width,
                                  child: Opacity(
                                    opacity: reveal,
                                    child: editor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }
}
