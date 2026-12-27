import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/formula_engine.dart';
import 'workbook_model.dart';
import 'xlsx_io.dart' show resolveRefValues;

/// Excel's default series colors (Office theme accents).
const List<Color> kChartColors = [
  Color(0xFF4472C4), Color(0xFFED7D31), Color(0xFFA5A5A5), Color(0xFFFFC000), //
  Color(0xFF5B9BD5), Color(0xFF70AD47), Color(0xFF264478), Color(0xFF9E480E),
];

/// Values of a chart, read from the workbook.
class ChartData {
  ChartData(this.categories, this.series);
  final List<String> categories;
  final List<(String, List<double?>)> series;

  static ChartData of(WorkbookModel book, SheetObject o, int homeSheet) {
    final home = o.dataSheet.isEmpty ? homeSheet : math.max(0, book.sheetIndex(o.dataSheet));
    var categories = <String>[];
    final series = <(String, List<double?>)>[];
    for (final refs in o.seriesRefs) {
      final name = refs[0].isEmpty ? '' : (resolveRefValues(book, refs[0], home).firstOrNull ?? '');
      if (categories.isEmpty && refs[1].isNotEmpty) categories = resolveRefValues(book, refs[1], home);
      final values = [for (final v in resolveRefValues(book, refs[2], home)) parseNumber(v)];
      series.add((name.isEmpty ? 'Series${series.length + 1}' : name, values));
    }
    final count = series.fold<int>(0, (m, s) => math.max(m, s.$2.length));
    if (categories.length < count) {
      categories = [...categories, for (var i = categories.length; i < count; i++) '${i + 1}'];
    }
    return ChartData(categories, series);
  }
}

/// Builds series references from a data range like Excel's quick charts:
/// the first column holds categories and the first row series names when
/// they are text. With [byRows] each row is a series.
List<List<String>> seriesRefsForRange(WorkbookModel book, int sheet, int top, int left, int bottom, int right, {bool byRows = false}) {
  final model = book.sheets[sheet];
  String q(int r, int c) => '\$${columnName(c)}\$${r + 1}';
  final name = quoteSheetName(model.name);
  bool isText(int r, int c) {
    final v = model.value(r, c);
    return v.isNotEmpty && parseNumber(v) == null;
  }

  final headerRow = right > left && List.generate(right - left, (i) => left + 1 + i).any((c) => isText(top, c));
  final labelCol = bottom > top && List.generate(bottom - top, (i) => top + 1 + i).any((r) => isText(r, left));
  final dataTop = headerRow ? top + 1 : top;
  final dataLeft = labelCol ? left + 1 : left;
  final refs = <List<String>>[];
  if (!byRows) {
    for (var c = dataLeft; c <= right; c++) {
      refs.add([
        headerRow ? '$name!${q(top, c)}' : '',
        labelCol ? '$name!${q(dataTop, left)}:${q(bottom, left)}' : '',
        '$name!${q(dataTop, c)}:${q(bottom, c)}',
      ]);
    }
  } else {
    for (var r = dataTop; r <= bottom; r++) {
      refs.add([
        labelCol ? '$name!${q(r, left)}' : '',
        headerRow ? '$name!${q(top, dataLeft)}:${q(top, right)}' : '',
        '$name!${q(r, dataLeft)}:${q(r, right)}',
      ]);
    }
  }
  return refs;
}

/// Draws a chart (column, bar, line, pie, area, scatter).
class ExcelChartView extends StatelessWidget {
  const ExcelChartView({super.key, required this.type, required this.title, required this.data});

  final String type;
  final String title;
  final ChartData data;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          Expanded(child: CustomPaint(painter: _ChartPainter(type, data), size: Size.infinite)),
          if (data.series.length > 1 || type == 'pie')
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 10,
                children: [
                  for (var i = 0; i < (type == 'pie' ? data.categories.length : data.series.length) && i < 8; i++)
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 8, height: 8, color: kChartColors[i % kChartColors.length]),
                      const SizedBox(width: 3),
                      Text(type == 'pie' ? data.categories[i] : data.series[i].$1, style: const TextStyle(fontSize: 9.5)),
                    ]),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.type, this.data);
  final String type;
  final ChartData data;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.series.isEmpty || size.width < 20 || size.height < 20) return;
    final all = [for (final s in data.series) ...s.$2.whereType<double>()];
    if (all.isEmpty) return;
    if (type == 'pie') {
      _pie(canvas, size);
      return;
    }
    var minV = math.min(0.0, all.reduce(math.min));
    var maxV = math.max(0.0, all.reduce(math.max));
    if (maxV == minV) maxV = minV + 1;
    final step = _niceStep((maxV - minV) / 4);
    minV = (minV / step).floorToDouble() * step;
    maxV = (maxV / step).ceilToDouble() * step;
    const leftPad = 34.0, bottomPad = 16.0;
    final plot = Rect.fromLTRB(leftPad, 4, size.width - 4, size.height - bottomPad);
    final grid = Paint()
      ..color = const Color(0xFFD9D9D9)
      ..strokeWidth = 1;
    final horizontal = type == 'bar';
    double pos(double v) => horizontal
        ? plot.left + (v - minV) / (maxV - minV) * plot.width
        : plot.bottom - (v - minV) / (maxV - minV) * plot.height;
    for (var v = minV; v <= maxV + step / 2; v += step) {
      final label = TextPainter(
        text: TextSpan(text: formatNumber(double.parse(v.toStringAsPrecision(10))), style: const TextStyle(fontSize: 8.5, color: Color(0xFF595959))),
        textDirection: TextDirection.ltr,
      )..layout();
      if (horizontal) {
        final x = pos(v);
        canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), grid);
        label.paint(canvas, Offset(x - label.width / 2, plot.bottom + 2));
      } else {
        final y = pos(v);
        canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
        label.paint(canvas, Offset(plot.left - label.width - 3, y - label.height / 2));
      }
    }
    final n = data.categories.length;
    if (n == 0) return;
    if (type == 'scatter') {
      final xs = [for (final c in data.categories) parseNumber(c)];
      final numericX = xs.every((x) => x != null) && xs.isNotEmpty;
      var minX = numericX ? xs.map((x) => x!).reduce(math.min) : 0.0;
      var maxX = numericX ? xs.map((x) => x!).reduce(math.max) : (n - 1).toDouble();
      if (maxX == minX) maxX = minX + 1;
      for (var s = 0; s < data.series.length; s++) {
        final paint = Paint()..color = kChartColors[s % kChartColors.length];
        final values = data.series[s].$2;
        for (var i = 0; i < values.length && i < n; i++) {
          final v = values[i];
          if (v == null) continue;
          final xv = numericX ? xs[i]! : i.toDouble();
          final x = plot.left + (xv - minX) / (maxX - minX) * plot.width;
          canvas.drawCircle(Offset(x, pos(v)), 3, paint);
        }
      }
      return;
    }
    final band = (horizontal ? plot.height : plot.width) / n;
    for (var i = 0; i < n; i++) {
      final label = TextPainter(
        text: TextSpan(text: data.categories[i], style: const TextStyle(fontSize: 8.5, color: Color(0xFF595959))),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: horizontal ? leftPad - 2 : math.max(10, band - 2));
      if (horizontal) {
        label.paint(canvas, Offset(2, plot.top + band * i + band / 2 - label.height / 2));
      } else {
        label.paint(canvas, Offset(plot.left + band * i + band / 2 - label.width / 2, plot.bottom + 2));
      }
    }
    final zero = pos(0);
    if (type == 'column' || type == 'bar') {
      final groups = data.series.length;
      final barSize = band * 0.7 / groups;
      for (var s = 0; s < groups; s++) {
        final paint = Paint()..color = kChartColors[s % kChartColors.length];
        final values = data.series[s].$2;
        for (var i = 0; i < values.length && i < n; i++) {
          final v = values[i];
          if (v == null) continue;
          final start = band * i + band * 0.15 + barSize * s;
          final rect = horizontal
              ? Rect.fromLTRB(math.min(zero, pos(v)), plot.top + start, math.max(zero, pos(v)), plot.top + start + barSize)
              : Rect.fromLTRB(plot.left + start, math.min(zero, pos(v)), plot.left + start + barSize, math.max(zero, pos(v)));
          canvas.drawRect(rect, paint);
        }
      }
      return;
    }
    for (var s = 0; s < data.series.length; s++) {
      final color = kChartColors[s % kChartColors.length];
      final values = data.series[s].$2;
      final path = Path();
      var started = false;
      final points = <Offset>[];
      for (var i = 0; i < values.length && i < n; i++) {
        final v = values[i];
        if (v == null) continue;
        final p = Offset(plot.left + band * i + band / 2, pos(v));
        points.add(p);
        if (!started) {
          path.moveTo(p.dx, p.dy);
          started = true;
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      if (points.isEmpty) continue;
      if (type == 'area') {
        final area = Path.from(path)
          ..lineTo(points.last.dx, zero)
          ..lineTo(points.first.dx, zero)
          ..close();
        canvas.drawPath(area, Paint()..color = color.withValues(alpha: 0.75));
      } else {
        canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2,
        );
      }
    }
  }

  void _pie(Canvas canvas, Size size) {
    final values = data.series.first.$2.map((v) => v == null || v < 0 ? 0.0 : v).toList();
    final total = values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return;
    final radius = math.min(size.width, size.height) / 2 - 4;
    final center = size.center(Offset.zero);
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = values[i] / total * math.pi * 2;
      canvas.drawArc(Rect.fromCircle(center: center, radius: radius), start, sweep, true,
          Paint()..color = kChartColors[i % kChartColors.length]);
      canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          start,
          sweep,
          true,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2);
      start += sweep;
    }
  }

  static double _niceStep(double raw) {
    if (raw <= 0) return 1;
    final exp = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final f = raw / exp;
    final nice = f <= 1 ? 1 : (f <= 2 ? 2 : (f <= 5 ? 5 : 10));
    return nice * exp;
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) => true;
}
