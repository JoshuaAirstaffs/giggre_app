import 'package:flutter/material.dart';

import 'active_gig_theme.dart';

/// A gig's description on the in-progress screens (worker and host): 3
/// lines, then "Show more".
class GigDescriptionBlock extends StatefulWidget {
  final String text;
  /// "Show more" link color — the role accent (worker blue / host gold).
  final Color accent;
  const GigDescriptionBlock({super.key, required this.text, required this.accent});

  @override
  State<GigDescriptionBlock> createState() => _GigDescriptionBlockState();
}

class _GigDescriptionBlockState extends State<GigDescriptionBlock> {
  bool _expanded = false;
  static const _collapsedLines = 3;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final style = TextStyle(
      color: activeGigTextSecondary(isDark),
      fontSize: 13,
      height: 1.4,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'DESCRIPTION',
          style: TextStyle(
            fontSize: 10.5,
            letterSpacing: 0.8,
            fontWeight: FontWeight.w700,
            color: activeGigTextMuted(isDark),
          ),
        ),
        const SizedBox(height: 4),
        LayoutBuilder(
          builder: (context, constraints) {
            final overflows = (TextPainter(
              text: TextSpan(text: widget.text, style: style),
              maxLines: _collapsedLines,
              textDirection: Directionality.of(context),
            )..layout(maxWidth: constraints.maxWidth))
                .didExceedMaxLines;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.text,
                  style: style,
                  maxLines: _expanded ? null : _collapsedLines,
                  overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                ),
                if (overflows)
                  GestureDetector(
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _expanded ? 'Show less' : 'Show more',
                        style: TextStyle(
                          color: widget.accent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

