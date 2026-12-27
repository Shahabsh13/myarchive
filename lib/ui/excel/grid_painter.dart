import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/formula_engine.dart';
import 'selection.dart';
import 'workbook_model.dart';

/// Excel's colors.
const Color kExcelGreen = Color(0xFF217346);
const Color kGridLine = Color(0xFFE1E1E1);
const Color kHeaderBg = Color(0xFFF3F3F3);
const Color kHeaderSelectedBg = Color(0xFFD2E9DC);
const Color kHeaderFullBg = Color(0xFF9FD5B7);
const Color kHeaderLine = Color(0xFFD4D4D4);
const Color kHeaderText = Color(0xFF444444);
const Color kFindHighlight = Color(0xFFFFE58A);

/// Excel column width (characters) to pixels at 100%: width * 7 + 5.
double excelWidthToPx(double width) => width <= 0 ? 0 : width * 7 + 5;

/// Pixels to Excel column width (characters).
double pxToExcelWidth(double px) => math.max(0, (px - 5) / 7);

/// Points to pixels (96 dpi).
double pointsToPx(double points) => points * 96 / 72;

/// Pixels to points.
double pxToPoints(double px) => px * 72 / 96;

/// Default Excel column: 8.43 characters = 64 px; default row: 15 pt = 20 px.
const double kDefaultColumnPx = 64;
const double kDefaultRowPx = 20;

/// Phones need bigger cells than a desktop: at zoom 1 a default column is
/// about 80 logical pixels.
const double kBaseScale = 1.25;

/// Row/column sizes of one sheet, zoom-independent (Excel pixels), with
/// prefix sums for fast lookups. Rows are indexed by *display* position so
/// a filter can hide rows.
class GridLayout {
  GridLayout({
    required this.columnCount,
    required this.rowCount,
    required double Function(int column) columnPx,
    required double Function(int row) rowPx,
    this.displayRows,
    required this.scale,
    required this.showHeadings,
    required this.frozenRows,
    required this.frozenColumns,
    required this.rtl,
  })  : _colPrefix = _prefix(columnCount, columnPx),
        _rowPrefix = _prefix(
          displayRows?.length ?? rowCount,
          displayRows == null ? rowPx : (d) => rowPx(displayRows[d]),
        ) {
    if (displayRows != null) {
      for (var d = 0; d < displayRows!.length; d++) {
        _displayOf[displayRows![d]] = d;
      }
    }
    final digits = '${(displayRows?.isEmpty ?? true) ? rowCount : displayRows!.last + 1}'.length;
    headerFont = (11 * scale).clamp(9.0, 15.0).toDouble();
    headerHeight = showHeadings ? (20 * scale).clamp(18.0, 30.0).toDouble() : 0;
    headerWidth = showHeadings
        ? math.max(26.0, digits * headerFont * 0.62 + 14)
        : 0;
  }

  final int columnCount;
  final int rowCount;

  /// Actual row index for each display position; `null` = all rows shown.
  final List<int>? displayRows;
  final double scale;
  final bool showHeadings;
  final int frozenRows;
  final int frozenColumns;
  final bool rtl;
  final List<double> _colPrefix;
  final List<double> _rowPrefix;
  final Map<int, int> _displayOf = {};
  late final double headerFont;
  late final double headerHeight;
  late final double headerWidth;

  static List<double> _prefix(int count, double Function(int) size) {
    final out = List<double>.filled(count + 1, 0);
    for (var i = 0; i < count; i++) {
      out[i + 1] = out[i] + size(i);
    }
    return out;
  }

  int get displayRowCount => _rowPrefix.length - 1;

  /// Actual row of a display position.
  int rowOf(int display) => displayRows == null
      ? display
      : (display >= 0 && display < displayRows!.length ? displayRows![display] : -1);

  /// Display position of an actual row, or -1 when it is filtered out.
  int displayOf(int row) =>
      displayRows == null ? row : (_displayOf[row] ?? -1);

  /// Display position of the first shown row at or after [row].
  int displayAtOrAfter(int row) {
    if (displayRows == null) return row;
    for (var d = 0; d < displayRows!.length; d++) {
      if (displayRows![d] >= row) return d;
    }
    return displayRows!.length - 1;
  }

  /// Display position of the last shown row at or before [row].
  int displayAtOrBefore(int row) {
    if (displayRows == null) return row;
    for (var d = displayRows!.length - 1; d >= 0; d--) {
      if (displayRows![d] <= row) return d;
    }
    return 0;
  }

  double colStart(int c) {
    if (c <= 0) return 0;
    if (c >= _colPrefix.length) return _colPrefix.last * scale;
    return _colPrefix[c] * scale;
  }

  double colWidth(int c) => colStart(c + 1) - colStart(c);

  double rowStart(int d) {
    if (d <= 0) return 0;
    if (d >= _rowPrefix.length) return _rowPrefix.last * scale;
    return _rowPrefix[d] * scale;
  }

  double rowHeight(int d) => rowStart(d + 1) - rowStart(d);

  static int _search(List<double> prefix, double pos) {
    var lo = 0;
    var hi = prefix.length - 2;
    if (hi < 0) return 0;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (prefix[mid] <= pos) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Column at a content x (unscrolled, from the first column).
  int colAt(double x) => _search(_colPrefix, x / scale);

  /// Display row at a content y.
  int rowAt(double y) => _search(_rowPrefix, y / scale);

  double get frozenWidth => colStart(frozenColumns);
  double get frozenHeight => rowStart(frozenRows);
  double get contentWidth => colStart(columnCount);
  double get contentHeight => rowStart(displayRowCount);

  /// Screen x (left-to-right logical space) of a column's left edge.
  double xOf(int c, double scrollX) =>
      headerWidth + colStart(c) - (c >= frozenColumns ? scrollX : 0);

  /// Screen y of a display row's top edge.
  double yOf(int d, double scrollY) =>
      headerHeight + rowStart(d) - (d >= frozenRows ? scrollY : 0);

  double maxScrollX(Size viewport) => math.max(
        0,
        contentWidth - frozenWidth - (viewport.width - headerWidth - frozenWidth),
      );

  double maxScrollY(Size viewport) => math.max(
        0,
        contentHeight - frozenHeight - (viewport.height - headerHeight - frozenHeight),
      );

  /// Column under a logical screen x, honoring frozen columns.
  int columnAtScreen(double x, double scrollX) {
    final content = x - headerWidth;
    if (content < frozenWidth) return colAt(math.max(0, content));
    return colAt(content + scrollX);
  }

  /// Display row under a screen y, honoring frozen rows.
  int displayRowAtScreen(double y, double scrollY) {
    final content = y - headerHeight;
    if (content < frozenHeight) return rowAt(math.max(0, content));
    return rowAt(content + scrollY);
  }
}

/// What the painter reads; implemented by the grid's state so scrolling
/// only repaints instead of rebuilding widgets.
abstract class GridSource {
  SheetModel get sheet;
  GridLayout get layout;
  double get scrollX;
  double get scrollY;
  CellRange get selection;
  int get activeRow;
  int get activeColumn;
  bool get showGrid;
  bool get showFormulas;
  String? get highlight;
  bool get showHandles;
  int? get editingRow;
  int? get editingColumn;

  /// Ranges of the formula being typed, drawn in color like Excel.
  List<(CellRange, Color)> get referenceHighlights;
}

/// Display text of a stored cell value under its number format.
String formatCellDisplay(String value, Map<String, dynamic>? style) {
  if (value.isEmpty) return value;
  final number = parseNumber(value);
  if (number == null) return value;
  final code = style?['formatCode'] as String?;
  if (code != null && code != '@' && code.toLowerCase() != 'general') {
    try {
      return formatWithPattern(number, code);
    } catch (_) {}
  }
  switch (style?['numberFormat'] as String?) {
    case 'percent':
      return formatWithPattern(number, '0.##%');
    case 'thousands':
      return formatWithPattern(number, '#,##0');
    case 'decimal':
      return formatWithPattern(number, '0.00');
    case 'currency':
      return formatWithPattern(number, r'"$"#,##0.00');
    case 'date':
      return formatWithPattern(number, 'yyyy/mm/dd');
  }
  // General: up to 11 characters like Excel's default column.
  final text = formatNumber(number);
  if (text.length > 11 && text.contains('.') && !text.contains('E')) {
    final precise = number.toStringAsPrecision(10);
    if (!precise.contains('e')) {
      return precise.contains('.')
          ? precise.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
          : precise;
    }
  }
  return text;
}

bool _isRtlText(String text) {
  for (final rune in text.runes) {
    if ((rune >= 0x0590 && rune <= 0x08FF) || (rune >= 0xFB1D && rune <= 0xFEFF)) {
      return true;
    }
    if ((rune >= 65 && rune <= 90) || (rune >= 97 && rune <= 122)) return false;
  }
  return false;
}

Color? hexToColor(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(value)) {
    return null;
  }
  return Color(int.parse('FF$value', radix: 16));
}

/// Cache of laid-out text: scrolling reuses layouts instead of measuring
/// every visible cell again each frame.
class _TextCache {
  final Map<String, TextPainter> _map = {};

  TextPainter get(String text, TextStyle style, double? maxWidth, TextDirection direction) {
    final key = '${style.hashCode}|${maxWidth?.round()}|${direction.index}|$text';
    final hit = _map[key];
    if (hit != null) return hit;
    if (_map.length > 3000) {
      for (final p in _map.values) {
        p.dispose();
      }
      _map.clear();
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      maxLines: maxWidth == null ? 1 : null,
    )..layout(maxWidth: maxWidth ?? double.infinity);
    _map[key] = painter;
    return painter;
  }
}

final _TextCache _textCache = _TextCache();

/// Paints the whole sheet: cells, merged cells, overflowing text, borders,
/// the selection with its handles, frozen panes and the headers.
class GridPainter extends CustomPainter {
  GridPainter(this.src, {super.repaint});

  final GridSource src;

  late double _w;
  late bool _rtl;

  Rect _m(Rect r) => _rtl ? Rect.fromLTRB(_w - r.right, r.top, _w - r.left, r.bottom) : r;
  double _mx(double x) => _rtl ? _w - x : x;

  @override
  void paint(Canvas canvas, Size size) {
    final l = src.layout;
    _w = size.width;
    _rtl = l.rtl;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final hw = l.headerWidth;
    final hh = l.headerHeight;
    final fw = l.frozenWidth;
    final fh = l.frozenHeight;
    final sx = src.scrollX;
    final sy = src.scrollY;
    final w = size.width;
    final h = size.height;
    final lastCol = l.columnCount - 1;
    final lastRow = l.displayRowCount - 1;
    if (lastCol < 0 || lastRow < 0) return;
    final mc0 = math.max(l.frozenColumns, l.colAt(fw + sx));
    final mc1 = math.min(lastCol, l.colAt(fw + sx + math.max(0, w - hw - fw)));
    final mr0 = math.max(l.frozenRows, l.rowAt(fh + sy));
    final mr1 = math.min(lastRow, l.rowAt(fh + sy + math.max(0, h - hh - fh)));
    final fc1 = math.min(l.frozenColumns - 1, lastCol);
    final fr1 = math.min(l.frozenRows - 1, lastRow);

    _paintCells(canvas, Rect.fromLTRB(hw + fw, hh + fh, w, h), mr0, mr1, mc0, mc1, l.frozenColumns);
    if (fr1 >= 0) {
      _paintCells(canvas, Rect.fromLTRB(hw + fw, hh, w, hh + fh), 0, fr1, mc0, mc1, l.frozenColumns);
    }
    if (fc1 >= 0) {
      _paintCells(canvas, Rect.fromLTRB(hw, hh + fh, hw + fw, h), mr0, mr1, 0, fc1, 0);
    }
    if (fr1 >= 0 && fc1 >= 0) {
      _paintCells(canvas, Rect.fromLTRB(hw, hh, hw + fw, hh + fh), 0, fr1, 0, fc1, 0);
    }
    _paintSelection(canvas, Rect.fromLTRB(hw, hh, w, h));
    // Freeze lines.
    final freeze = Paint()
      ..color = const Color(0xFF8E8E8E)
      ..strokeWidth = 1;
    if (l.frozenColumns > 0) {
      final x = _mx(hw + fw - 0.5);
      canvas.drawLine(Offset(x, hh), Offset(x, h), freeze);
    }
    if (l.frozenRows > 0) {
      canvas.drawLine(Offset(_mx(hw), hh + fh - 0.5), Offset(_mx(w), hh + fh - 0.5), freeze);
    }
    if (l.showHeadings) _paintHeaders(canvas, size, mc0, mc1, mr0, mr1, fc1, fr1);
  }

  TextStyle _cellTextStyle(Map<String, dynamic>? style, bool link) {
    final l = src.layout;
    final pt = (style?['fontSize'] as num?)?.toDouble() ?? 11;
    return TextStyle(
      fontSize: pt * l.scale,
      height: 1.15,
      fontFamily: style?['fontFamily'] as String?,
      color: link ? const Color(0xFF0563C1) : (hexToColor(style?['color']) ?? Colors.black),
      fontWeight: style?['bold'] == true ? FontWeight.w700 : FontWeight.w400,
      fontStyle: style?['italic'] == true ? FontStyle.italic : FontStyle.normal,
      decoration: (style?['underline'] == true || link) ? TextDecoration.underline : TextDecoration.none,
      decorationColor: link ? const Color(0xFF0563C1) : null,
    );
  }

  void _paintCells(Canvas canvas, Rect clip, int r0, int r1, int c0, int c1, int minCol) {
    if (clip.width <= 0 || clip.height <= 0 || r0 > r1 || c0 > c1) return;
    final l = src.layout;
    final sheet = src.sheet;
    final sx = src.scrollX;
    final sy = src.scrollY;
    canvas.save();
    canvas.clipRect(_m(clip));

    if (src.showGrid) {
      final grid = Paint()
        ..color = kGridLine
        ..strokeWidth = 1;
      for (var c = c0; c <= c1; c++) {
        final x = _mx(l.xOf(c + 1, sx) - 0.5);
        canvas.drawLine(Offset(x, clip.top), Offset(x, clip.bottom), grid);
      }
      for (var d = r0; d <= r1; d++) {
        final y = l.yOf(d + 1, sy) - 0.5;
        canvas.drawLine(Offset(_mx(clip.left), y), Offset(_mx(clip.right), y), grid);
      }
    }

    final query = src.highlight?.trim().toLowerCase() ?? '';
    final merges = <CellRange>{};
    final fillPaint = Paint();
    for (var d = r0; d <= r1; d++) {
      final row = l.rowOf(d);
      final y0 = l.yOf(d, sy);
      final y1 = l.yOf(d + 1, sy);
      if (y1 - y0 <= 0) continue;
      for (var c = c0; c <= c1; c++) {
        final x0 = l.xOf(c, sx);
        final x1 = l.xOf(c + 1, sx);
        if (x1 - x0 <= 0) continue;
        final merge = sheet.mergeAt(row, c);
        if (merge != null) {
          merges.add(merge);
          continue;
        }
        final fill = _fillFor(row, c, query);
        if (fill != null) {
          canvas.drawRect(_m(Rect.fromLTRB(x0, y0, x1, y1)), fillPaint..color = fill);
        }
      }
    }
    // Merged areas: one cell covering the gridlines inside.
    for (final m in merges) {
      final rect = _rangeRect(m);
      if (rect == null) continue;
      final fill = _fillFor(m.top, m.left, query) ?? Colors.white;
      canvas.drawRect(_m(rect.deflate(0.5)), fillPaint..color = fill);
    }

    // Text, with overflow into empty neighbors.
    for (var d = r0; d <= r1; d++) {
      final row = l.rowOf(d);
      final y0 = l.yOf(d, sy);
      final y1 = l.yOf(d + 1, sy);
      if (y1 - y0 <= 0) continue;
      final start = math.max(minCol, c0 - 12);
      for (var c = start; c <= c1; c++) {
        if (sheet.mergeAt(row, c) != null) continue;
        if (src.editingRow == row && src.editingColumn == c) continue;
        final x0 = l.xOf(c, sx);
        final x1 = l.xOf(c + 1, sx);
        if (x1 - x0 <= 0) continue;
        final text = _cellDisplay(row, c);
        if (text == null) continue;
        _drawText(canvas, row, c, d, text, Rect.fromLTRB(x0, y0, x1, y1), allowOverflow: true, maxCol: c1 + 12, minCol: minCol);
      }
    }
    for (final m in merges) {
      final rect = _rangeRect(m);
      if (rect == null) continue;
      if (src.editingRow == m.top && src.editingColumn == m.left) continue;
      final text = _cellDisplay(m.top, m.left);
      if (text == null) continue;
      _drawText(canvas, m.top, m.left, -1, text, rect, allowOverflow: false, maxCol: 0, minCol: 0);
    }

    // Borders.
    final border = Paint()
      ..color = const Color(0xFF404040)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (var d = r0; d <= r1; d++) {
      final row = l.rowOf(d);
      for (var c = c0; c <= c1; c++) {
        final style = sheet.style(row, c);
        if (style?['border'] != true) continue;
        final merge = sheet.mergeAt(row, c);
        final rect = merge != null
            ? _rangeRect(merge)
            : Rect.fromLTRB(l.xOf(c, sx), l.yOf(d, sy), l.xOf(c + 1, sx), l.yOf(d + 1, sy));
        if (rect == null) continue;
        canvas.drawRect(_m(rect.deflate(0.5)), border);
      }
    }
    canvas.restore();
  }

  Color? _fillFor(int row, int column, String query) {
    final sheet = src.sheet;
    if (query.isNotEmpty) {
      final value = sheet.value(row, column).toLowerCase();
      if (value.isNotEmpty && value.contains(query)) return kFindHighlight;
    }
    return hexToColor(sheet.style(row, column)?['fill']);
  }

  /// The text to show in a cell, or `null` when it is empty.
  String? _cellDisplay(int row, int column) {
    final sheet = src.sheet;
    if (src.showFormulas) {
      final f = sheet.formula(row, column);
      if (f != null) return f;
    }
    final value = sheet.value(row, column);
    if (value.isEmpty) {
      final link = sheet.link(row, column);
      return (link == null || link.isEmpty) ? null : link;
    }
    if (src.showFormulas) return value;
    return formatCellDisplay(value, sheet.style(row, column));
  }

  bool _isEmptyCell(int row, int column) {
    final sheet = src.sheet;
    if (sheet.mergeAt(row, column) != null) return false;
    if (sheet.value(row, column).isNotEmpty) return false;
    if (src.showFormulas && sheet.formula(row, column) != null) return false;
    final link = sheet.link(row, column);
    if (link != null && link.isNotEmpty) return false;
    if (src.editingRow == row && src.editingColumn == column) return false;
    return true;
  }

  Rect? _rangeRect(CellRange r) {
    final l = src.layout;
    final dTop = l.displayAtOrAfter(r.top);
    final dBottom = l.displayAtOrBefore(r.bottom);
    if (dBottom < dTop) return null;
    return Rect.fromLTRB(
      l.xOf(r.left, src.scrollX),
      l.yOf(dTop, src.scrollY),
      l.xOf(r.right + 1, src.scrollX),
      l.yOf(dBottom + 1, src.scrollY),
    );
  }

  void _drawText(
    Canvas canvas,
    int row,
    int column,
    int display,
    String text,
    Rect cell, {
    required bool allowOverflow,
    required int maxCol,
    required int minCol,
  }) {
    final l = src.layout;
    final sheet = src.sheet;
    final style = sheet.style(row, column);
    final link = sheet.link(row, column);
    final hasLink = link != null && link.isNotEmpty;
    final raw = sheet.value(row, column);
    final value = parseCellValue(raw);
    final isNumber = !src.showFormulas && value is double;
    final centered = value is bool || value is FormulaError;
    final textStyle = _cellTextStyle(style, hasLink);
    final pad = 2.5 * l.scale;
    final wrap = style?['wrap'] == true;
    final direction = _isRtlText(text) ? TextDirection.rtl : TextDirection.ltr;
    // Logical alignment: -1 start, 0 center, 1 end.
    var align = isNumber ? 1 : (centered ? 0 : -1);
    switch (style?['align']) {
      case 'left':
        align = -1;
      case 'center':
        align = 0;
      case 'right':
        align = 1;
    }
    final available = math.max(0.0, cell.width - pad * 2);
    TextPainter painter;
    if (wrap) {
      painter = _textCache.get(text, textStyle, math.max(1, available), direction);
    } else {
      painter = _textCache.get(text, textStyle, null, direction);
      if (isNumber && painter.width > available && !src.showFormulas) {
        // Numbers that do not fit show ### like Excel.
        final hash = _textCache.get('#', textStyle, null, TextDirection.ltr);
        final count = math.max(1, (available / math.max(1, hash.width)).floor());
        painter = _textCache.get('#' * count, textStyle, null, TextDirection.ltr);
      }
    }
    var spanLeft = cell.left;
    var spanRight = cell.right;
    if (allowOverflow && !wrap && !isNumber && painter.width > available) {
      final sx = src.scrollX;
      var need = painter.width + pad * 2;
      if (align == -1) {
        var k = column + 1;
        while (spanRight - spanLeft < need && k < l.columnCount && k <= maxCol && _isEmptyCell(row, k)) {
          spanRight = l.xOf(k + 1, sx);
          k++;
        }
      } else if (align == 1) {
        var k = column - 1;
        while (spanRight - spanLeft < need && k >= minCol && _isEmptyCell(row, k)) {
          spanLeft = l.xOf(k, sx);
          k--;
        }
      } else {
        var right = column + 1;
        var left = column - 1;
        var grew = true;
        while (spanRight - spanLeft < need && grew) {
          grew = false;
          if (right < l.columnCount && right <= maxCol && _isEmptyCell(row, right)) {
            spanRight = l.xOf(right + 1, sx);
            right++;
            grew = true;
          }
          if (left >= minCol && _isEmptyCell(row, left)) {
            spanLeft = l.xOf(left, sx);
            left--;
            grew = true;
          }
        }
      }
      // Hide the gridlines the text passes over.
      final wipe = Paint()..color = Colors.white;
      if (spanLeft < cell.left) {
        canvas.drawRect(_m(Rect.fromLTRB(spanLeft, cell.top, cell.left + 0.5, cell.bottom - 1)), wipe);
      }
      if (spanRight > cell.right) {
        canvas.drawRect(_m(Rect.fromLTRB(cell.right - 1, cell.top, spanRight, cell.bottom - 1)), wipe);
      }
      need = 0;
    }
    final span = Rect.fromLTRB(spanLeft, cell.top, spanRight, cell.bottom);
    double tx;
    if (align == -1) {
      tx = span.left + pad;
    } else if (align == 1) {
      tx = span.right - pad - painter.width;
    } else {
      tx = (cell.left + cell.right) / 2 - painter.width / 2;
    }
    if (wrap && align == -1) tx = cell.left + pad;
    double ty;
    switch (style?['valign']) {
      case 'top':
        ty = cell.top + pad * 0.6;
      case 'center':
        ty = cell.top + (cell.height - painter.height) / 2;
      default:
        ty = cell.bottom - pad * 0.6 - painter.height;
    }
    if (!wrap && painter.height > cell.height) ty = cell.top + (cell.height - painter.height) / 2;
    canvas.save();
    canvas.clipRect(_m(span));
    final screenX = _rtl ? _w - (tx + painter.width) : tx;
    painter.paint(canvas, Offset(screenX, ty));
    canvas.restore();
  }

  void _paintSelection(Canvas canvas, Rect area) {
    final l = src.layout;
    canvas.save();
    canvas.clipRect(_m(area));
    for (final (range, color) in src.referenceHighlights) {
      final rect = _rangeRect(range);
      if (rect == null) continue;
      canvas.drawRect(_m(rect), Paint()..color = color.withValues(alpha: 0.10));
      canvas.drawRect(
        _m(rect.deflate(0.75)),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    final range = src.selection;
    final rect = _rangeRect(range);
    if (rect != null) {
      final activeMerge = src.sheet.mergeAt(src.activeRow, src.activeColumn);
      final activeRect = _rangeRect(activeMerge ?? CellRange.cell(src.activeRow, src.activeColumn));
      final single = range.isSingle || (activeMerge != null && activeMerge == range);
      if (!single) {
        final path = Path()..addRect(_m(rect));
        if (activeRect != null) {
          final cut = Path()..addRect(_m(activeRect));
          canvas.drawPath(
            Path.combine(PathOperation.difference, path, cut),
            Paint()..color = const Color(0x2A217346),
          );
        } else {
          canvas.drawPath(path, Paint()..color = const Color(0x2A217346));
        }
      }
      canvas.drawRect(
        _m(rect),
        Paint()
          ..color = kExcelGreen
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      if (src.showHandles) {
        final fill = Paint()..color = Colors.white;
        final stroke = Paint()
          ..color = kExcelGreen
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2;
        for (final p in [rect.topLeft, rect.bottomRight]) {
          final c = Offset(_mx(p.dx), p.dy);
          canvas.drawCircle(c, 6.5, fill);
          canvas.drawCircle(c, 6.5, stroke);
        }
      }
    }
    canvas.restore();
    // Keep the handles visible at the grid edges.
    if (l.headerHeight == 0 && l.headerWidth == 0) return;
  }

  void _paintHeaders(Canvas canvas, Size size, int mc0, int mc1, int mr0, int mr1, int fc1, int fr1) {
    final l = src.layout;
    final hw = l.headerWidth;
    final hh = l.headerHeight;
    final w = size.width;
    final h = size.height;
    final sx = src.scrollX;
    final sy = src.scrollY;
    final range = src.selection;
    final fullColumns = range.top == 0 && range.bottom >= l.rowOf(l.displayRowCount - 1);
    final fullRows = range.left == 0 && range.right >= l.columnCount - 1;
    final bg = Paint()..color = kHeaderBg;
    final line = Paint()
      ..color = kHeaderLine
      ..strokeWidth = 1;
    final selectedBg = Paint()..color = kHeaderSelectedBg;
    final fullBg = Paint()..color = kHeaderFullBg;
    final green = Paint()
      ..color = kExcelGreen
      ..strokeWidth = 2;

    TextPainter label(String text, bool selected, bool full) => _textCache.get(
          text,
          TextStyle(
            fontSize: l.headerFont,
            height: 1.1,
            color: full ? const Color(0xFF0E4D2B) : (selected ? kExcelGreen : kHeaderText),
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
          ),
          null,
          TextDirection.ltr,
        );

    // Column headers.
    canvas.drawRect(_m(Rect.fromLTRB(hw, 0, w, hh)), bg);
    void column(int c, Rect clip) {
      final x0 = l.xOf(c, sx);
      final x1 = l.xOf(c + 1, sx);
      if (x1 - x0 <= 0) return;
      final selected = c >= range.left && c <= range.right;
      final rect = Rect.fromLTRB(x0, 0, x1, hh);
      if (selected) canvas.drawRect(_m(rect), fullColumns ? fullBg : selectedBg);
      final tp = label(columnName(c), selected, selected && fullColumns);
      if (tp.width < rect.width) {
        final cx = (x0 + x1) / 2 - tp.width / 2;
        tp.paint(canvas, Offset(_rtl ? _w - cx - tp.width : cx, (hh - tp.height) / 2));
      }
      canvas.drawLine(Offset(_mx(x1 - 0.5), 0), Offset(_mx(x1 - 0.5), hh), line);
      if (selected) {
        canvas.drawLine(Offset(_mx(x0), hh - 1), Offset(_mx(x1), hh - 1), green);
      }
    }

    canvas.save();
    canvas.clipRect(_m(Rect.fromLTRB(hw + l.frozenWidth, 0, w, hh)));
    for (var c = mc0; c <= mc1; c++) {
      column(c, Rect.zero);
    }
    canvas.restore();
    if (fc1 >= 0) {
      canvas.save();
      canvas.clipRect(_m(Rect.fromLTRB(hw, 0, hw + l.frozenWidth, hh)));
      for (var c = 0; c <= fc1; c++) {
        column(c, Rect.zero);
      }
      canvas.restore();
    }
    canvas.drawLine(Offset(_mx(hw), hh - 0.5), Offset(_mx(w), hh - 0.5), line);

    // Row headers.
    canvas.drawRect(_m(Rect.fromLTRB(0, hh, hw, h)), bg);
    void rowHeader(int d) {
      final y0 = l.yOf(d, sy);
      final y1 = l.yOf(d + 1, sy);
      if (y1 - y0 <= 0) return;
      final row = l.rowOf(d);
      final selected = row >= range.top && row <= range.bottom;
      final rect = Rect.fromLTRB(0, y0, hw, y1);
      if (selected) canvas.drawRect(_m(rect), fullRows ? fullBg : selectedBg);
      final tp = label('${row + 1}', selected, selected && fullRows);
      if (tp.height <= rect.height + 2) {
        final cx = hw / 2 - tp.width / 2;
        tp.paint(canvas, Offset(_rtl ? _w - cx - tp.width : cx, y0 + (rect.height - tp.height) / 2));
      }
      canvas.drawLine(Offset(_mx(0), y1 - 0.5), Offset(_mx(hw), y1 - 0.5), line);
      if (selected) {
        final x = _rtl ? _w - hw + 1 : hw - 1;
        canvas.drawLine(Offset(x, y0), Offset(x, y1), green);
      }
    }

    canvas.save();
    canvas.clipRect(_m(Rect.fromLTRB(0, hh + l.frozenHeight, hw, h)));
    for (var d = mr0; d <= mr1; d++) {
      rowHeader(d);
    }
    canvas.restore();
    if (fr1 >= 0) {
      canvas.save();
      canvas.clipRect(_m(Rect.fromLTRB(0, hh, hw, hh + l.frozenHeight)));
      for (var d = 0; d <= fr1; d++) {
        rowHeader(d);
      }
      canvas.restore();
    }
    canvas.drawLine(Offset(_mx(hw - 0.5), hh), Offset(_mx(hw - 0.5), h), line);

    // Select-all corner with Excel's triangle.
    canvas.drawRect(_m(Rect.fromLTRB(0, 0, hw, hh)), bg);
    final s = math.min(hw, hh) * 0.45;
    final tri = Path()
      ..moveTo(_mx(hw - 3), hh - 3 - s)
      ..lineTo(_mx(hw - 3), hh - 3)
      ..lineTo(_mx(hw - 3 - s), hh - 3)
      ..close();
    canvas.drawPath(tri, Paint()..color = const Color(0xFFB9B9B9));
    canvas.drawLine(Offset(_mx(hw - 0.5), 0), Offset(_mx(hw - 0.5), hh), line);
    canvas.drawLine(Offset(_mx(0), hh - 0.5), Offset(_mx(hw), hh - 0.5), line);
  }

  @override
  bool shouldRepaint(covariant GridPainter oldDelegate) => true;
}
