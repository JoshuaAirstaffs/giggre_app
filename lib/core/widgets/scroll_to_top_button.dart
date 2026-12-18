import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Round "back to top" button for the dashboards. Fades and scales in while
/// [visible] is true; ignores taps while hidden.
class ScrollToTopButton extends StatelessWidget {
  const ScrollToTopButton({
    super.key,
    required this.visible,
    required this.onPressed,
    required this.color,
    this.iconColor = Colors.white,
  });

  final ValueListenable<bool> visible;
  final VoidCallback onPressed;
  final Color color;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, child) => IgnorePointer(
        ignoring: !show,
        child: AnimatedScale(
          scale: show ? 1 : 0.6,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutBack,
          child: AnimatedOpacity(
            opacity: show ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: child,
          ),
        ),
      ),
      child: Semantics(
        button: true,
        label: 'Back to top',
        child: Material(
          color: color,
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: Colors.black38,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: 46,
              height: 46,
              child: Icon(
                Icons.keyboard_arrow_up_rounded,
                color: iconColor,
                size: 28,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
