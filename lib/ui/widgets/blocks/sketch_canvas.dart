import 'package:flutter/material.dart';

/// یک خط دست‌نویس با رنگ و ضخامت خودش.
///
/// نقاط به‌صورت تخت `[x1,y1,x2,y2,...]` ذخیره می‌شوند تا در JSON بلوک
/// قابل نگهداری باشند و طرح با همان اندازه در دستگاه‌های مختلف باز شود.
class SketchStroke {
  SketchStroke({
    required this.points,
    this.color = 0xFF1B1D24,
    this.width = 2.2,
  });

  final List<double> points;
  final int color;
  final double width;

  /// خواندن از JSON بلوک.
  ///
  /// بلوک‌های قدیمی نقاط را بدون رنگ و ضخامت ذخیره کرده‌اند؛ همان‌ها با
  /// مقدار پیش‌فرض خوانده می‌شوند تا طرح قبلی از بین نرود.
  factory SketchStroke.fromDynamic(Object? raw) {
    if (raw is List) {
      return SketchStroke(
        points: raw.whereType<num>().map((v) => v.toDouble()).toList(),
      );
    }
    if (raw is Map) {
      final points = (raw['p'] as List?) ?? const <Object?>[];
      return SketchStroke(
        points: points.whereType<num>().map((v) => v.toDouble()).toList(),
        color: (raw['c'] as num?)?.toInt() ?? 0xFF1B1D24,
        width: (raw['w'] as num?)?.toDouble() ?? 2.2,
      );
    }
    return SketchStroke(points: const <double>[]);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'p': points,
    'c': color,
    'w': width,
  };
}

/// بوم دست‌نویس سبک برای کروکی و امضا.
class SketchCanvas extends StatefulWidget {
  const SketchCanvas({
    super.key,
    required this.strokes,
    required this.onChanged,
    this.readOnly = false,
    this.height = 190,
  });

  final List<SketchStroke> strokes;
  final ValueChanged<List<SketchStroke>> onChanged;
  final bool readOnly;
  final double height;

  @override
  State<SketchCanvas> createState() => _SketchCanvasState();
}

class _SketchCanvasState extends State<SketchCanvas> {
  static const List<int> _palette = [
    0xFF1B1D24,
    0xFFB08A3E,
    0xFF2E6F5E,
    0xFF3B5BA5,
    0xFFB34A4A,
  ];

  late List<SketchStroke> _strokes;

  /// خط در حال کشیده‌شدن.
  List<double>? _current;

  int _color = _palette.first;
  double _width = 2.2;
  bool _erasing = false;

  @override
  void initState() {
    super.initState();
    _strokes = List<SketchStroke>.from(widget.strokes);
  }

  bool _hitTest(Offset point) {
    const radius = 18.0;
    final before = _strokes.length;
    _strokes.removeWhere((stroke) {
      for (var i = 0; i + 1 < stroke.points.length; i += 2) {
        final dx = stroke.points[i] - point.dx;
        final dy = stroke.points[i + 1] - point.dy;
        if (dx * dx + dy * dy <= radius * radius) return true;
      }
      return false;
    });
    return _strokes.length != before;
  }

  void _start(Offset point) {
    if (widget.readOnly) return;
    if (_erasing) {
      setState(() => _hitTest(point));
      widget.onChanged(_strokes);
      return;
    }
    setState(() => _current = <double>[point.dx, point.dy]);
  }

  void _extend(Offset point) {
    if (widget.readOnly) return;
    if (_erasing) {
      setState(() => _hitTest(point));
      return;
    }
    if (_current == null) return;
    setState(() => _current = <double>[..._current!, point.dx, point.dy]);
  }

  void _end() {
    if (widget.readOnly) return;
    if (_erasing) {
      widget.onChanged(_strokes);
      return;
    }
    final stroke = _current;
    if (stroke == null) return;
    setState(() {
      if (stroke.length >= 4) {
        _strokes.add(
          SketchStroke(points: stroke, color: _color, width: _width),
        );
      }
      _current = null;
    });
    widget.onChanged(_strokes);
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() => _strokes.removeLast());
    widget.onChanged(_strokes);
  }

  void _clear() {
    setState(() => _strokes = <SketchStroke>[]);
    widget.onChanged(_strokes);
  }

  @override
  Widget build(BuildContext context) {
    final visible = <SketchStroke>[
      ..._strokes,
      if (_current != null)
        SketchStroke(points: _current!, color: _color, width: _width),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: widget.height,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFEDEBE5)),
          ),
          clipBehavior: Clip.antiAlias,
          child: MouseRegion(
            cursor: _erasing
                ? SystemMouseCursors.cell
                : SystemMouseCursors.precise,
            child: GestureDetector(
              onPanStart: (details) => _start(details.localPosition),
              onPanUpdate: (details) => _extend(details.localPosition),
              onPanEnd: (_) => _end(),
              child: CustomPaint(
                painter: _SketchPainter(strokes: visible),
                size: Size.infinite,
              ),
            ),
          ),
        ),
        if (!widget.readOnly)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final color in _palette)
                  _swatch(color),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'پاک‌کن',
                  onPressed: () => setState(() => _erasing = !_erasing),
                  isSelected: _erasing,
                  selectedIcon: const Icon(Icons.auto_fix_high, size: 18),
                  icon: const Icon(Icons.auto_fix_normal, size: 18),
                ),
                SegmentedButton<double>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  segments: const [
                    ButtonSegment(value: 1.4, label: Text('نازک')),
                    ButtonSegment(value: 2.6, label: Text('متوسط')),
                    ButtonSegment(value: 5.0, label: Text('ضخیم')),
                  ],
                  selected: {_width},
                  onSelectionChanged: (value) {
                    setState(() {
                      _width = value.first;
                      _erasing = false;
                    });
                  },
                ),
                TextButton.icon(
                  onPressed: _undo,
                  icon: const Icon(Icons.undo, size: 16),
                  label: const Text('واپس'),
                ),
                TextButton.icon(
                  onPressed: _clear,
                  icon: const Icon(Icons.delete_outline, size: 16),
                  label: const Text('پاک کردن'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _swatch(int color) {
    final selected = color == _color;
    return GestureDetector(
      onTap: () => setState(() {
        _color = color;
        _erasing = false;
      }),
      child: Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: Color(color),
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? const Color(0xFF1B1D24) : Colors.transparent,
            width: 2,
          ),
        ),
      ),
    );
  }
}

/// تصویر کوچک طرح برای چیپ کنار متن؛ نقاط را در کادر کوچک جا می‌دهد.
class SketchThumbnail extends StatelessWidget {
  const SketchThumbnail({
    super.key,
    required this.strokes,
    this.width = 26,
    this.height = 16,
  });

  final List<SketchStroke> strokes;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(painter: _SketchThumbPainter(strokes)),
    );
  }
}

class _SketchThumbPainter extends CustomPainter {
  const _SketchThumbPainter(this.strokes);

  final List<SketchStroke> strokes;

  @override
  void paint(Canvas canvas, Size size) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final stroke in strokes) {
      for (var i = 0; i + 1 < stroke.points.length; i += 2) {
        final x = stroke.points[i];
        final y = stroke.points[i + 1];
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
    if (!minX.isFinite || !minY.isFinite) return;

    final w = (maxX - minX).clamp(1.0, double.infinity);
    final h = (maxY - minY).clamp(1.0, double.infinity);
    final scale = [
      (size.width - 2) / w,
      (size.height - 2) / h,
    ].reduce((a, b) => a < b ? a : b);
    final dx = (size.width - w * scale) / 2 - minX * scale;
    final dy = (size.height - h * scale) / 2 - minY * scale;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);
    for (final stroke in strokes) {
      if (stroke.points.length < 4) continue;
      final paint = Paint()
        ..color = Color(stroke.color)
        ..strokeWidth = (stroke.width / scale).clamp(0.5, 6.0)
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      final path = Path()
        ..moveTo(stroke.points[0], stroke.points[1]);
      for (var i = 2; i + 1 < stroke.points.length; i += 2) {
        path.lineTo(stroke.points[i], stroke.points[i + 1]);
      }
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SketchThumbPainter oldDelegate) => true;
}

class _SketchPainter extends CustomPainter {
  const _SketchPainter({required this.strokes});

  final List<SketchStroke> strokes;

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in strokes) {
      if (stroke.points.length < 4) continue;
      final paint = Paint()
        ..color = Color(stroke.color)
        ..strokeWidth = stroke.width
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;

      final path = Path()
        ..moveTo(stroke.points[0], stroke.points[1]);
      for (var i = 2; i + 1 < stroke.points.length; i += 2) {
        path.lineTo(stroke.points[i], stroke.points[i + 1]);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_SketchPainter oldDelegate) => true;
}
