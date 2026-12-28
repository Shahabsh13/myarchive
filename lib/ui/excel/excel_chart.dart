import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/formula_engine.dart';
import 'selection.dart';
import 'workbook_model.dart';
import 'drawing_xml.dart' show kChartPalettes, chartLegendPos;
import 'xlsx_io.dart' show resolveRefValues, isLiteralSeriesName, literalSeriesName;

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
      final name = refs[0].isEmpty
          ? ''
          : (isLiteralSeriesName(refs[0]) ? literalSeriesName(refs[0]) : (resolveRefValues(book, refs[0], home).firstOrNull ?? ''));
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

/// Draws a chart (column, bar, line, pie, doughnut, area, scatter) with
/// its subtype, legend, axis titles, data labels and color style.
class ExcelChartView extends StatelessWidget {
  const ExcelChartView({super.key, required this.type, required this.title, required this.data, this.options, this.scale = 1});

  final String type;
  final String title;
  final ChartData data;

  /// The chart object for its options (subtype, legend, ...).
  final SheetObject? options;

  /// Text size factor (full-screen view).
  final double scale;

  List<Color> get colors {
    final style = options?.colorStyle ?? 0;
    final hex = kChartPalettes[style.clamp(0, kChartPalettes.length - 1)].$2;
    return [for (final h in hex) Color(0xFF000000 | int.parse(h, radix: 16))];
  }

  @override
  Widget build(BuildContext context) {
    final pie = type == 'pie' || type == 'doughnut';
    final o = options;
    final legendPos = o == null ? (data.series.length > 1 || pie ? 'r' : 'none') : chartLegendPos(o, data.series.length);
    final palette = colors;
    final legendItems = [
      for (var i = 0; i < (pie ? data.categories.length : data.series.length) && i < 12; i++)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8 * scale, height: 8 * scale, color: palette[i % palette.length]),
          SizedBox(width: 3 * scale),
          Flexible(child: Text(pie ? data.categories[i] : data.series[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 9.5 * scale))),
        ]),
    ];
    Widget plot = CustomPaint(
      painter: _ChartPainter(type, data,
          grouping: o?.grouping ?? 'standard', markers: o?.markers ?? false, labels: o?.dataLabels ?? false, colors: palette, scale: scale),
      size: Size.infinite,
    );
    final xTitle = o?.xTitle ?? '', yTitle = o?.yTitle ?? '';
    if (!pie && (xTitle.isNotEmpty || yTitle.isNotEmpty)) {
      final axisStyle = TextStyle(fontSize: 9.5 * scale, color: const Color(0xFF595959), fontWeight: FontWeight.w600);
      // On a bar chart categories run vertically.
      final vertical = type == 'bar' ? xTitle : yTitle;
      final horizontal = type == 'bar' ? yTitle : xTitle;
      plot = Column(children: [
        Expanded(
          child: Row(children: [
            if (vertical.isNotEmpty) RotatedBox(quarterTurns: 3, child: Text(vertical, style: axisStyle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Expanded(child: plot),
          ]),
        ),
        if (horizontal.isNotEmpty) Text(horizontal, style: axisStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
      ]);
    }
    final legendSide = legendPos == 'r' || legendPos == 'l';
    final legend = legendPos == 'none'
        ? null
        : (legendSide
            ? SizedBox(
                width: 70 * scale,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final item in legendItems) Padding(padding: const EdgeInsets.symmetric(vertical: 1), child: item),
                ]),
              )
            : Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Wrap(alignment: WrapAlignment.center, spacing: 10, children: legendItems),
              ));
    Widget body = plot;
    if (legend != null) {
      body = switch (legendPos) {
        'r' => Row(children: [Expanded(child: plot), legend]),
        'l' => Row(children: [legend, Expanded(child: plot)]),
        't' => Column(children: [legend, Expanded(child: plot)]),
        _ => Column(children: [Expanded(child: plot), legend]),
      };
    }
    return Container(
      color: Colors.white,
      padding: EdgeInsets.all(6 * scale),
      child: Column(
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13 * scale, fontWeight: FontWeight.w600)),
            ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.type, this.data, {this.grouping = 'standard', this.markers = false, this.labels = false, this.colors = kChartColors, this.scale = 1});
  final String type;
  final ChartData data;
  final String grouping;
  final bool markers;
  final bool labels;
  final List<Color> colors;
  final double scale;

  bool get stacked => grouping == 'stacked' || grouping == 'percentStacked';
  bool get percent => grouping == 'percentStacked';

  Color _color(int i) => colors[i % colors.length];

  void _label(Canvas canvas, String text, Offset at) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(fontSize: 8 * scale, color: const Color(0xFF404040))),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
  }

  String _fmt(double v) => percent ? '${(v * 100).round()}%' : formatNumber(double.parse(v.toStringAsPrecision(8)));

  @override
  void paint(Canvas canvas, Size size) {
    if (data.series.isEmpty || size.width < 20 || size.height < 20) return;
    final all = [for (final s in data.series) ...s.$2.whereType<double>()];
    if (all.isEmpty) return;
    if (type == 'pie' || type == 'doughnut') {
      _pie(canvas, size);
      return;
    }
    final n0 = data.categories.length;
    // Stacked charts: each value sits on the sum of the series before it.
    List<List<(double, double)?>> spans = [];
    if (stacked && type != 'scatter') {
      final pos = List<double>.filled(n0, 0), neg = List<double>.filled(n0, 0);
      final totals = List<double>.filled(n0, 0);
      for (final s in data.series) {
        for (var i = 0; i < s.$2.length && i < n0; i++) {
          totals[i] += (s.$2[i] ?? 0).abs();
        }
      }
      for (final s in data.series) {
        final row = <(double, double)?>[];
        for (var i = 0; i < n0; i++) {
          final raw = i < s.$2.length ? s.$2[i] : null;
          if (raw == null) {
            row.add(null);
            continue;
          }
          final v = percent ? (totals[i] == 0 ? 0.0 : raw / totals[i]) : raw;
          if (v >= 0) {
            row.add((pos[i], pos[i] + v));
            pos[i] += v;
          } else {
            row.add((neg[i] + v, neg[i]));
            neg[i] += v;
          }
        }
        spans.add(row);
      }
    }
    final values = stacked && spans.isNotEmpty ? [for (final r in spans) for (final p in r) if (p != null) ...[p.$1, p.$2]] : all;
    var minV = math.min(0.0, values.reduce(math.min));
    var maxV = math.max(0.0, values.reduce(math.max));
    if (maxV == minV) maxV = minV + 1;
    final step = percent ? (maxV - minV > 0.6 ? 0.2 : 0.1) : _niceStep((maxV - minV) / 4);
    minV = (minV / step - 1e-9).floorToDouble() * step;
    maxV = (maxV / step - 1e-9).ceilToDouble() * step;
    final leftPad = 34.0 * scale, bottomPad = 16.0 * scale;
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
        text: TextSpan(text: _fmt(v), style: TextStyle(fontSize: 8.5 * scale, color: const Color(0xFF595959))),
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
    final n = n0;
    if (n == 0) return;
    if (type == 'scatter') {
      final xs = [for (final c in data.categories) parseNumber(c)];
      final numericX = xs.every((x) => x != null) && xs.isNotEmpty;
      var minX = numericX ? xs.map((x) => x!).reduce(math.min) : 0.0;
      var maxX = numericX ? xs.map((x) => x!).reduce(math.max) : (n - 1).toDouble();
      if (maxX == minX) maxX = minX + 1;
      for (var s = 0; s < data.series.length; s++) {
        final paint = Paint()..color = _color(s);
        final values = data.series[s].$2;
        for (var i = 0; i < values.length && i < n; i++) {
          final v = values[i];
          if (v == null) continue;
          final xv = numericX ? xs[i]! : i.toDouble();
          final x = plot.left + (xv - minX) / (maxX - minX) * plot.width;
          canvas.drawCircle(Offset(x, pos(v)), 3 * scale, paint);
          if (labels) _label(canvas, _fmt(v), Offset(x, pos(v) - 9 * scale));
        }
      }
      return;
    }
    final band = (horizontal ? plot.height : plot.width) / n;
    for (var i = 0; i < n; i++) {
      final label = TextPainter(
        text: TextSpan(text: data.categories[i], style: TextStyle(fontSize: 8.5 * scale, color: const Color(0xFF595959))),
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
      final barSize = stacked ? band * 0.6 : band * 0.7 / groups;
      for (var s = 0; s < groups; s++) {
        final paint = Paint()..color = _color(s);
        final values = data.series[s].$2;
        for (var i = 0; i < values.length && i < n; i++) {
          final v = values[i];
          if (v == null) continue;
          final (a, b) = stacked ? (spans[s][i] ?? (0.0, 0.0)) : (0.0, v);
          final start = stacked ? band * i + band * 0.2 : band * i + band * 0.15 + barSize * s;
          final p1 = pos(a), p2 = pos(b);
          final rect = horizontal
              ? Rect.fromLTRB(math.min(p1, p2), plot.top + start, math.max(p1, p2), plot.top + start + barSize)
              : Rect.fromLTRB(plot.left + start, math.min(p1, p2), plot.left + start + barSize, math.max(p1, p2));
          canvas.drawRect(rect, paint);
          if (labels) {
            final shown = stacked ? (percent ? b - a : v) : v;
            _label(canvas, _fmt(shown), stacked ? rect.center : (horizontal ? Offset(rect.right + 10 * scale, rect.center.dy) : Offset(rect.center.dx, rect.top - 6 * scale)));
          }
        }
      }
      return;
    }
    List<double>? previous;
    for (var s = 0; s < data.series.length; s++) {
      final color = _color(s);
      final values = data.series[s].$2;
      final path = Path();
      var started = false;
      final points = <Offset>[];
      final tops = List<double>.filled(n, 0);
      for (var i = 0; i < values.length && i < n; i++) {
        final v = values[i];
        if (v == null) continue;
        final top = stacked ? (spans[s][i]?.$2 ?? 0) : v;
        tops[i] = top;
        final p = Offset(plot.left + band * i + band / 2, pos(top));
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
        final area = Path.from(path);
        if (stacked && previous != null) {
          for (var i = points.length - 1; i >= 0; i--) {
            area.lineTo(points[i].dx, pos(previous[i]));
          }
        } else {
          area
            ..lineTo(points.last.dx, zero)
            ..lineTo(points.first.dx, zero);
        }
        area.close();
        canvas.drawPath(area, Paint()..color = color.withValues(alpha: stacked ? 0.9 : 0.75));
      } else {
        canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2 * scale,
        );
        if (markers) {
          for (final p in points) {
            canvas.drawCircle(p, 3.2 * scale, Paint()..color = color);
            canvas.drawCircle(p, 3.2 * scale, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 0.8);
          }
        }
      }
      if (labels) {
        for (var i = 0; i < points.length && i < values.length; i++) {
          final v = values[i];
          if (v == null) continue;
          _label(canvas, _fmt(percent ? (spans[s][i]!.$2 - spans[s][i]!.$1) : v), points[i] - Offset(0, 8 * scale));
        }
      }
      previous = tops;
    }
  }

  void _pie(Canvas canvas, Size size) {
    final doughnut = type == 'doughnut';
    final rings = doughnut ? data.series.length : 1;
    final outer = math.min(size.width, size.height) / 2 - 4;
    final center = size.center(Offset.zero);
    final hole = doughnut ? outer * 0.5 : 0.0;
    final ringWidth = (outer - hole) / math.max(1, rings);
    for (var ring = 0; ring < rings; ring++) {
      final values = data.series[ring].$2.map((v) => v == null || v < 0 ? 0.0 : v).toList();
      final total = values.fold<double>(0, (a, b) => a + b);
      if (total <= 0) continue;
      final radius = hole + ringWidth * (ring + 1);
      var start = -math.pi / 2;
      for (var i = 0; i < values.length; i++) {
        final sweep = values[i] / total * math.pi * 2;
        final rect = Rect.fromCircle(center: center, radius: doughnut ? radius - ringWidth / 2 : radius);
        if (doughnut) {
          canvas.drawArc(rect, start, sweep, false, Paint()..color = _color(i)..style = PaintingStyle.stroke..strokeWidth = ringWidth - 1);
        } else {
          canvas.drawArc(rect, start, sweep, true, Paint()..color = _color(i));
          canvas.drawArc(rect, start, sweep, true, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 1.2);
        }
        if (labels && values[i] > 0) {
          final mid = start + sweep / 2;
          final r = doughnut ? radius - ringWidth / 2 : radius * 0.65;
          _label(canvas, formatNumber(values[i]), center + Offset(math.cos(mid) * r, math.sin(mid) * r));
        }
        start += sweep;
      }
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


/// The block of cells a chart's series come from (the union of their
/// references on one sheet) and that sheet's name.
(String, CellRange)? chartDataRange(SheetObject o) {
  CellRange? range;
  String? sheet;
  for (final refs in o.seriesRefs) {
    for (final ref in refs) {
      if (ref.isEmpty || isLiteralSeriesName(ref)) continue;
      final bang = ref.lastIndexOf('!');
      final name = bang < 0 ? o.dataSheet : ref.substring(0, bang).replaceAll(RegExp(r"^'|'$"), '').replaceAll("''", "'");
      final r = CellRange.tryParse(bang < 0 ? ref : ref.substring(bang + 1));
      if (r == null) continue;
      if (sheet != null && name.toLowerCase() != sheet.toLowerCase()) continue;
      sheet ??= name;
      range = range == null ? r : range.union(r);
    }
  }
  return range == null ? null : (sheet ?? o.dataSheet, range);
}
