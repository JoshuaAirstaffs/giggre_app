import 'package:flutter/material.dart';

/// Builds [builder] only once this spot comes within about one screen of
/// the visible area (then keeps it, rebuilding normally with its parent).
/// Until then it's a [placeholderHeight]-tall empty block, so content below
/// doesn't jump much. For sections below the first screen of a scrolling
/// page: their widgets, images and live database listeners start on scroll
/// instead of the moment the page opens.
///
/// Outside a scrollable it builds straight away.
class LazySection extends StatefulWidget {
  final WidgetBuilder builder;
  final double placeholderHeight;

  /// How far below the screen's bottom edge to start building, as a
  /// fraction of the screen height (1.0 = one screen ahead).
  final double preloadScreens;

  const LazySection({
    super.key,
    required this.builder,
    this.placeholderHeight = 200,
    this.preloadScreens = 1.0,
  });

  @override
  State<LazySection> createState() => _LazySectionState();
}

class _LazySectionState extends State<LazySection> {
  bool _show = false;
  ScrollPosition? _position;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_show) return;
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null) {
      _show = true;
      return;
    }
    if (position != _position) {
      _position?.removeListener(_check);
      _position = position..addListener(_check);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    if (_show || !mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final screen = MediaQuery.sizeOf(context).height;
    if (top < screen * (1 + widget.preloadScreens)) {
      _position?.removeListener(_check);
      _position = null;
      setState(() => _show = true);
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_check);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_show) return widget.builder(context);
    return SizedBox(height: widget.placeholderHeight, width: double.infinity);
  }
}
