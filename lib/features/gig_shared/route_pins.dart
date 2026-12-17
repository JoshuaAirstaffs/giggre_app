import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

// ── Pick-up / drop-off map pins ─────────────────────────────────────────────
//
// Delivery gigs show two points on the worker's and the host's maps. Each
// gets its own pin with a symbol, not just a color: a box for the pick-up
// (where the item is collected) and a flag for the drop-off (where it ends).
//
//   routePinIcon(...)    BitmapDescriptor for Google Maps (drawn once, cached)
//   RoutePinMarker(...)  the same pin as a widget, for the OSM fallback map

enum RoutePin { pickup, dropoff }

extension RoutePinStyle on RoutePin {
  Color get color => this == RoutePin.pickup
      ? const Color(0xFFF59E0B) // amber
      : const Color(0xFF16A34A); // green
  IconData get icon => this == RoutePin.pickup
      ? Icons.inventory_2_rounded
      : Icons.flag_rounded;
  String get label => this == RoutePin.pickup ? 'Pick-up' : 'Drop-off';
}

/// Pin size in logical pixels (the point of the pin is the location).
const double kRoutePinWidth = 38;
const double kRoutePinHeight = 48;

/// Where the pin's tip sits, as a fraction of its size (Google Maps anchor).
const Offset kRoutePinAnchor = Offset(0.5, 1.0);

final Map<RoutePin, Future<BitmapDescriptor>> _cache = {};

/// The Google Maps icon for [pin]. Fade a completed point with the marker's
/// own `alpha` rather than a separate icon.
Future<BitmapDescriptor> routePinIcon(RoutePin pin) =>
    _cache[pin] ??= _draw(pin);

Future<BitmapDescriptor> _draw(RoutePin pin) async {
  const scale = 3.0; // drawn sharp for high-density screens
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(scale);
  const size = Size(kRoutePinWidth, kRoutePinHeight);
  _paintPin(canvas, size, pin.color);
  _paintGlyph(canvas, size, pin.icon);
  final img = await recorder.endRecording().toImage(
    (size.width * scale).ceil(),
    (size.height * scale).ceil(),
  );
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return BitmapDescriptor.bytes(
    bytes!.buffer.asUint8List(),
    width: kRoutePinWidth,
    height: kRoutePinHeight,
  );
}

/// Teardrop pin: a round head with the point at the bottom centre, white
/// outline and a soft shadow so it reads on any map style.
void _paintPin(Canvas canvas, Size size, Color color) {
  final w = size.width;
  final r = w / 2 - 2; // head radius (inside the outline)
  final cx = w / 2, cy = r + 2;
  final tip = Offset(cx, size.height - 1);

  final path = Path()
    ..moveTo(tip.dx, tip.dy)
    ..quadraticBezierTo(cx - r * 0.55, cy + r * 1.05, cx - r * 0.95, cy + r * 0.3)
    ..arcToPoint(
      Offset(cx + r * 0.95, cy + r * 0.3),
      radius: Radius.circular(r),
      largeArc: true,
    )
    ..quadraticBezierTo(cx + r * 0.55, cy + r * 1.05, tip.dx, tip.dy)
    ..close();

  canvas.drawShadow(path, Colors.black, 2, false);
  canvas.drawPath(path, Paint()..color = color);
  canvas.drawPath(
    path,
    Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );
}

void _paintGlyph(Canvas canvas, Size size, IconData icon) {
  final r = size.width / 2 - 2;
  final tp = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontSize: r * 1.15,
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        color: Colors.white,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(
    canvas,
    Offset(size.width / 2 - tp.width / 2, r + 2 - tp.height / 2),
  );
}

final Map<int, Future<BitmapDescriptor>> _numberedCache = {};

/// A numbered drop-off pin for multi-stop delivery gigs (stop 1, 2, 3…) —
/// same green pin shape as [RoutePin.dropoff], with the stop number instead
/// of the flag glyph.
Future<BitmapDescriptor> dropNumberPinIcon(int stopNumber) =>
    _numberedCache[stopNumber] ??= _drawNumbered(stopNumber);

Future<BitmapDescriptor> _drawNumbered(int stopNumber) async {
  const scale = 3.0;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(scale);
  const size = Size(kRoutePinWidth, kRoutePinHeight);
  _paintPin(canvas, size, RoutePin.dropoff.color);
  _paintNumber(canvas, size, stopNumber);
  final img = await recorder.endRecording().toImage(
    (size.width * scale).ceil(),
    (size.height * scale).ceil(),
  );
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return BitmapDescriptor.bytes(
    bytes!.buffer.asUint8List(),
    width: kRoutePinWidth,
    height: kRoutePinHeight,
  );
}

void _paintNumber(Canvas canvas, Size size, int stopNumber) {
  final r = size.width / 2 - 2;
  final tp = TextPainter(
    text: TextSpan(
      text: '$stopNumber',
      style: TextStyle(
        fontSize: r * 1.1,
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(
    canvas,
    Offset(size.width / 2 - tp.width / 2, r + 2 - tp.height / 2),
  );
}

/// The same pin as a widget (OSM fallback map). Place it with its bottom
/// centre on the point, e.g. `fm.Marker(width: kRoutePinWidth, height:
/// kRoutePinHeight, alignment: Alignment.topCenter, …)`.
class RoutePinMarker extends StatelessWidget {
  const RoutePinMarker({super.key, required this.pin, this.faded = false});

  final RoutePin pin;
  final bool faded;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: faded ? 0.45 : 1,
      child: CustomPaint(
        size: const Size(kRoutePinWidth, kRoutePinHeight),
        painter: _PinPainter(pin),
      ),
    );
  }
}

class _PinPainter extends CustomPainter {
  _PinPainter(this.pin);
  final RoutePin pin;

  @override
  void paint(Canvas canvas, Size size) {
    _paintPin(canvas, size, pin.color);
    _paintGlyph(canvas, size, pin.icon);
  }

  @override
  bool shouldRepaint(_PinPainter old) => old.pin != pin;
}
