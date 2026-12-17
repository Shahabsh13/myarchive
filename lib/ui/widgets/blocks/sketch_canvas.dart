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

/// باز کردن ویرایشگر تمام‌صفحهٔ طرح، روی همان صفحه (بدون تغییر مسیر).
///
/// نتیجه: خط‌های نهایی؛ `null` یعنی کاربر بدون ذخیره بست.
Future<List<SketchStroke>?> showSketchEditor(
  BuildContext context,
  List<SketchStroke> initial,
) {
  return showGeneralDialog<List<SketchStroke>>(
    context: context,
    barrierDismissible: false,
    barrierColor: const Color(0xCC0E1F17),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (dialogContext, _, __) =>
        _SketchEditorOverlay(strokes: initial),
    transitionBuilder: (_, animation, __, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _SketchEditorOverlay extends StatefulWidget {
  const _SketchEditorOverlay({required this.strokes});

  final List<SketchStroke> strokes;

  @override
  State<_SketchEditorOverlay> createState() => _SketchEditorOverlayState();
}

class _SketchEditorOverlayState extends State<_SketchEditorOverlay> {
  late List<SketchStroke> _strokes = List<SketchStroke>.from(widget.strokes);

  @override
  Widget build(BuildContext context) {
    return PopScope<List<SketchStroke>>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_strokes);
      },
      child: Material(
        color: const Color(0xFFFBF7EE),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            title: const Text(
              'طرح',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(_strokes),
                child: const Text('تمام'),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
            child: SketchCanvas(
              strokes: _strokes,
              height: null,
              onChanged: (value) =>
                  _strokes = List<SketchStroke>.from(value),
            ),
          ),
        ),
      ),
    );
  }
}

/// بوم دست‌نویس سبک برای کروکی و امضا.
///
/// اگر [height] null باشد بوم بقیهٔ ارتفاع موجود را پر می‌کند (حالت تمام‌صفحه).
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
  final double? height;

  @override
  State<SketchCanvas> createState() => _SketchCanvasState();
}

class _SketchCanvasState extends State<SketchCanvas> {
  static const List<int> _palette = [
    0xFF1B1D24,
    0xFF6B7280,
    0xFFB34A4A,
    0xFFD9772E,
    0xFFB08A3E,
    0xFF2E7D4F,
    0xFF2E9E8F,
    0xFF3B5BA5,
    0xFF7C4DBE,
    0xFFC2478B,
  ];

  static const List<double> _widths = [1.6, 2.8, 5.0, 8.0];

  late List<SketchStroke> _strokes;
  final List<List<SketchStroke>> _undoStack = [];
  final List<List<SketchStroke>> _redoStack = [];

  /// خط در حال کشیده‌شدن.
  List<double>? _current;

  int _color = _palette.first;
  double _width = 2.8;
  bool _erasing = false;
  bool _eraseTouched = false;

  @override
  void initState() {
    super.initState();
    _strokes = List<SketchStroke>.from(widget.strokes);
  }

  void _pushHistory() {
    _undoStack.add(List<SketchStroke>.of(_strokes));
    if (_undoStack.length > 40) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  /// پاک کردن فقط همان بخشی از خط که زیر انگشت است.
  ///
  /// خط به چند تکه تقسیم می‌شود و فقط نقطه‌های نزدیک انگشت حذف می‌شوند؛
  /// بقیهٔ خط سر جایش می‌ماند.
  void _eraseAt(Offset point) {
    const radius = 16.0;
    final r2 = radius * radius;
    var changed = false;
    final next = <SketchStroke>[];
    for (final stroke in _strokes) {
      if (stroke.points.length < 4) continue;
      var touched = false;
      for (var i = 0; i + 1 < stroke.points.length; i += 2) {
        final dx = stroke.points[i] - point.dx;
        final dy = stroke.points[i + 1] - point.dy;
        if (dx * dx + dy * dy <= r2) {
          touched = true;
          break;
        }
      }
      if (!touched) {
        next.add(stroke);
        continue;
      }
      changed = true;
      // تکه‌های سالم خط را نگه می‌داریم.
      final run = <double>[];
      void flushRun() {
        if (run.length >= 4) {
          next.add(
            SketchStroke(
              points: List<double>.of(run),
              color: stroke.color,
              width: stroke.width,
            ),
          );
        }
        run.clear();
      }

      for (var i = 0; i + 1 < stroke.points.length; i += 2) {
        final x = stroke.points[i];
        final y = stroke.points[i + 1];
        final dx = x - point.dx;
        final dy = y - point.dy;
        if (dx * dx + dy * dy <= r2) {
          flushRun();
        } else {
          run
            ..add(x)
            ..add(y);
        }
      }
      flushRun();
    }
    if (changed) {
      setState(() => _strokes = next);
      _eraseTouched = true;
    }
  }

  void _start(Offset point) {
    if (widget.readOnly) return;
    if (_erasing) {
      _pushHistory();
      _eraseTouched = false;
      _eraseAt(point);
      return;
    }
    setState(() => _current = <double>[point.dx, point.dy]);
  }

  void _extend(Offset point) {
    if (widget.readOnly) return;
    if (_erasing) {
      _eraseAt(point);
      return;
    }
    if (_current == null) return;
    // نقطه‌های خیلی نزدیک را نگه نمی‌داریم تا خط سبک بماند.
    final lastX = _current![_current!.length - 2];
    final lastY = _current![_current!.length - 1];
    if ((lastX - point.dx).abs() < 1.2 && (lastY - point.dy).abs() < 1.2) {
      return;
    }
    setState(() => _current = <double>[..._current!, point.dx, point.dy]);
  }

  void _end() {
    if (widget.readOnly) return;
    if (_erasing) {
      if (_eraseTouched) widget.onChanged(_strokes);
      _eraseTouched = false;
      return;
    }
    final stroke = _current;
    if (stroke == null) return;
    if (stroke.length >= 4) {
      _pushHistory();
      setState(() {
        _strokes.add(
          SketchStroke(points: stroke, color: _color, width: _width),
        );
        _current = null;
      });
      widget.onChanged(_strokes);
    } else {
      setState(() => _current = null);
    }
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    setState(() {
      _redoStack.add(List<SketchStroke>.of(_strokes));
      _strokes = _undoStack.removeLast();
    });
    widget.onChanged(_strokes);
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    setState(() {
      _undoStack.add(List<SketchStroke>.of(_strokes));
      _strokes = _redoStack.removeLast();
    });
    widget.onChanged(_strokes);
  }

  void _clear() {
    if (_strokes.isEmpty) return;
    _pushHistory();
    setState(() => _strokes = <SketchStroke>[]);
    widget.onChanged(_strokes);
  }

  Future<void> _pickAnyColor() async {
    final picked = await showDialog<int>(
      context: context,
      builder: (_) => _ColorPickerDialog(initial: _color),
    );
    if (picked == null) return;
    setState(() {
      _color = picked;
      _erasing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final visible = <SketchStroke>[
      ..._strokes,
      if (_current != null)
        SketchStroke(points: _current!, color: _color, width: _width),
    ];

    final board = Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFEDEBE5)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x140E2418),
            blurRadius: 16,
            offset: Offset(0, 5),
          ),
        ],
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
          onPanCancel: _end,
          child: CustomPaint(
            painter: _SketchPainter(strokes: visible),
            size: Size.infinite,
          ),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.height != null)
          SizedBox(height: widget.height, child: board)
        else
          Expanded(child: board),
        if (!widget.readOnly)
          SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 14),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 40,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final color in _palette)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: _swatch(color),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Tooltip(
                            message: 'انتخاب هر رنگ',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: _pickAnyColor,
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: const SweepGradient(
                                    colors: [
                                      Color(0xFFE53935),
                                      Color(0xFFFB8C00),
                                      Color(0xFFFDD835),
                                      Color(0xFF43A047),
                                      Color(0xFF00ACC1),
                                      Color(0xFF3949AB),
                                      Color(0xFF8E24AA),
                                      Color(0xFFE53935),
                                    ],
                                  ),
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 2,
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x33000000),
                                      blurRadius: 4,
                                      offset: Offset(0, 1),
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.palette_outlined,
                                  size: 16,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: const Color(0xFFEDEBE5)),
                    ),
                    child: Row(
                      children: [
                        for (final width in _widths)
                          _widthDot(width),
                        const SizedBox(width: 4),
                        Container(
                          width: 1,
                          height: 22,
                          color: const Color(0xFFE6E1D6),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'پاک‌کن',
                          onPressed: () => setState(() => _erasing = !_erasing),
                          isSelected: _erasing,
                          color: _erasing
                              ? const Color(0xFFB34A4A)
                              : const Color(0xFF4B5A52),
                          icon: const Icon(Icons.auto_fix_normal, size: 20),
                        ),
                        const Spacer(),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'واپس',
                          onPressed: _undoStack.isEmpty ? null : _undo,
                          icon: const Icon(Icons.undo, size: 20),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'جلو',
                          onPressed: _redoStack.isEmpty ? null : _redo,
                          icon: const Icon(Icons.redo, size: 20),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'پاک کردن همه',
                          onPressed: _clear,
                          icon: const Icon(Icons.delete_outline, size: 20),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _swatch(int color) {
    final selected = color == _color && !_erasing;
    return GestureDetector(
      onTap: () => setState(() {
        _color = color;
        _erasing = false;
      }),
      child: Container(
        width: 30,
        height: 30,
        margin: const EdgeInsets.symmetric(vertical: 5),
        decoration: BoxDecoration(
          color: Color(color),
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? const Color(0xFF1B1D24) : Colors.white,
            width: selected ? 2.5 : 1.5,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x22000000),
              blurRadius: 3,
              offset: Offset(0, 1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _widthDot(double width) {
    final selected = width == _width && !_erasing;
    return Tooltip(
      message: 'ضخامت قلم',
      child: GestureDetector(
        onTap: () => setState(() {
          _width = width;
          _erasing = false;
        }),
        child: Container(
          width: 32,
          height: 32,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected
                ? const Color(0xFFDDEBE2)
                : Colors.transparent,
          ),
          alignment: Alignment.center,
          child: Container(
            width: width + 3,
            height: width + 3,
            decoration: BoxDecoration(
              color: Color(_color),
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }
}

/// انتخابگر رنگ دلخواه با سه لغزنده (رنگ، اشباع، روشنایی).
class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({required this.initial});

  final int initial;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late HSVColor _hsv = HSVColor.fromColor(Color(widget.initial));

  @override
  Widget build(BuildContext context) {
    final color = _hsv.toColor();
    return AlertDialog(
      title: const Text('انتخاب رنگ'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 46,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFEDEBE5)),
            ),
          ),
          const SizedBox(height: 10),
          const Text('رنگ', style: TextStyle(fontSize: 12)),
          Slider(
            value: _hsv.hue,
            max: 360,
            activeColor: color,
            onChanged: (value) =>
                setState(() => _hsv = _hsv.withHue(value)),
          ),
          const Text('پررنگی', style: TextStyle(fontSize: 12)),
          Slider(
            value: _hsv.saturation,
            activeColor: color,
            onChanged: (value) =>
                setState(() => _hsv = _hsv.withSaturation(value)),
          ),
          const Text('روشنایی', style: TextStyle(fontSize: 12)),
          Slider(
            value: _hsv.value,
            activeColor: color,
            onChanged: (value) =>
                setState(() => _hsv = _hsv.withValue(value)),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, color.value),
          child: const Text('انتخاب'),
        ),
      ],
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
        ..strokeJoin = StrokeJoin.round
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
