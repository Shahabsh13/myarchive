import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../services/formula_engine.dart';
import 'selection.dart';
import 'sheet_ops.dart' show cellDisplayText;
import 'table_ops.dart' show computeTableFormats;
import 'workbook_model.dart';
import 'xml_util.dart';

/// Fonts used in the PDF (a font with Persian and Latin glyphs).
class PdfFonts {
  const PdfFonts(this.regular, this.bold);

  final pw.Font regular;
  final pw.Font bold;

  /// Loads TrueType bytes (e.g. Vazirmatn from the app's assets).
  static PdfFonts fromBytes(ByteData regular, ByteData bold) => PdfFonts(pw.Font.ttf(regular), pw.Font.ttf(bold));
}

/// Page settings of one sheet as stored in its `pageSetup`, `pageMargins`,
/// `printOptions` and print defined names.
class SheetPrintSettings {
  SheetPrintSettings({
    required this.paper,
    required this.landscape,
    required this.margins,
    required this.fitWidth,
    required this.fitHeight,
    required this.scale,
    required this.gridLines,
    required this.headings,
    required this.centerHorizontally,
    required this.area,
    required this.titleRows,
    required this.titleColumns,
  });

  /// Paper size in points (portrait).
  final PdfPageFormat paper;
  final bool landscape;

  /// left, right, top, bottom in points.
  final (double, double, double, double) margins;

  /// Fit to N pages wide/tall (0 = automatic, null = not fitting).
  final int? fitWidth;
  final int? fitHeight;

  /// Percent scale when not fitting.
  final int scale;
  final bool gridLines;
  final bool headings;
  final bool centerHorizontally;

  /// Print area (null = used range).
  final CellRange? area;

  /// Rows/columns repeated on every page (inclusive spans), or null.
  final (int, int)? titleRows;
  final (int, int)? titleColumns;

  PdfPageFormat get format => landscape ? paper.landscape : paper.portrait;
}

/// Paper sizes by Excel's paperSize code.
PdfPageFormat paperOf(int code) {
  switch (code) {
    case 5:
      return PdfPageFormat.legal;
    case 8:
      return PdfPageFormat.a3;
    case 9:
      return PdfPageFormat.a4;
    case 11:
      return PdfPageFormat.a5;
    default:
      return PdfPageFormat.letter;
  }
}

/// Reads a sheet's print settings.
SheetPrintSettings printSettingsOf(WorkbookModel book, int sheetIndex) {
  final sheet = book.sheets[sheetIndex];
  final setup = RegExp(r'<pageSetup\b([^>]*?)/?>').firstMatch(sheet.raw['pageSetup'] ?? '')?.group(1) ?? '';
  final marginsXml = RegExp(r'<pageMargins\b([^>]*?)/?>').firstMatch(sheet.raw['pageMargins'] ?? '')?.group(1) ?? '';
  final options = RegExp(r'<printOptions\b([^>]*?)/?>').firstMatch(sheet.raw['printOptions'] ?? '')?.group(1) ?? '';
  final fitToPage = RegExp(r'<pageSetUpPr\b[^>]*\bfitToPage="(1|true)"').hasMatch(sheet.raw['sheetPr'] ?? '');
  double inch(String name, double fallback) => (double.tryParse(xmlAttr(marginsXml, name)) ?? fallback) * 72;
  bool on(String name) => xmlAttr(options, name) == '1' || xmlAttr(options, name) == 'true';
  CellRange? area;
  (int, int)? titleRows;
  (int, int)? titleColumns;
  for (final d in book.definedNames) {
    if (d.localSheet != sheetIndex) continue;
    if (d.name == '_xlnm.Print_Area') {
      final first = d.value.split(',').first;
      final body = first.contains('!') ? first.substring(first.lastIndexOf('!') + 1) : first;
      area = CellRange.tryParse(body);
    } else if (d.name == '_xlnm.Print_Titles') {
      for (final part in d.value.split(',')) {
        final body = part.contains('!') ? part.substring(part.lastIndexOf('!') + 1) : part;
        final rows = RegExp(r'^\$?(\d+):\$?(\d+)$').firstMatch(body.trim());
        final cols = RegExp(r'^\$?([A-Za-z]{1,3}):\$?([A-Za-z]{1,3})$').firstMatch(body.trim());
        if (rows != null) titleRows = (int.parse(rows.group(1)!) - 1, int.parse(rows.group(2)!) - 1);
        if (cols != null) titleColumns = (columnIndex(cols.group(1)!), columnIndex(cols.group(2)!));
      }
    }
  }
  return SheetPrintSettings(
    paper: paperOf(int.tryParse(xmlAttr(setup, 'paperSize')) ?? 1),
    landscape: xmlAttr(setup, 'orientation') == 'landscape',
    margins: (inch('left', 0.7), inch('right', 0.7), inch('top', 0.75), inch('bottom', 0.75)),
    fitWidth: fitToPage ? (int.tryParse(xmlAttr(setup, 'fitToWidth')) ?? 1) : null,
    fitHeight: fitToPage ? (int.tryParse(xmlAttr(setup, 'fitToHeight')) ?? 1) : null,
    scale: (int.tryParse(xmlAttr(setup, 'scale')) ?? 100).clamp(10, 400),
    gridLines: on('gridLines'),
    headings: on('headings'),
    centerHorizontally: on('horizontalCentered'),
    area: area,
    titleRows: titleRows,
    titleColumns: titleColumns,
  );
}

/// The block of cells that prints when no print area is set: every cell
/// with a value, a fill or a border, and every merge.
CellRange? usedPrintRange(SheetModel sheet) {
  CellRange? r;
  void add(int row, int column) {
    final c = CellRange.cell(row, column);
    r = r == null ? c : r!.union(c);
  }

  for (var row = 0; row < sheet.rows.length; row++) {
    final cells = sheet.rows[row];
    for (var c = 0; c < cells.length; c++) {
      if (cells[c].isNotEmpty) add(row, c);
    }
  }
  sheet.styles.forEach((key, style) {
    if (style['fill'] == null && style['borders'] == null) return;
    final p = parseCellName(key);
    if (p != null) add(p.$1, p.$2);
  });
  for (final m in sheet.merges) {
    add(m.top, m.left);
    add(m.bottom, m.right);
  }
  return r;
}

double _colPt(SheetModel s, int c) {
  if (s.hiddenCols.contains(c)) return 0;
  final w = s.colWidths[c] ?? s.defaultColWidth ?? 8.43;
  return w <= 0 ? 0 : (w * 7 + 5) * 72 / 96;
}

/// Rows without a set height grow for big fonts and line breaks, as Excel
/// auto-fits them.
final Expando<Map<int, double>> _autoHeights = Expando<Map<int, double>>();

Map<int, double> _autoRowHeights(SheetModel s) {
  final cached = _autoHeights[s];
  if (cached != null) return cached;
  final out = <int, double>{};
  final base = s.defaultRowHeight ?? 15;
  s.styles.forEach((key, style) {
    final size = (style['fontSize'] as num?)?.toDouble() ?? 11;
    final p = parseCellName(key);
    if (p == null || s.rowHeights.containsKey(p.$1)) return;
    final lines = style['wrap'] == true ? '\n'.allMatches(s.value(p.$1, p.$2)).length + 1 : 1;
    final h = size * 1.32 * lines;
    if (h > base && h > (out[p.$1] ?? 0)) out[p.$1] = h;
  });
  _autoHeights[s] = out;
  return out;
}

double _rowPt(SheetModel s, int r) {
  if (s.hiddenRows.contains(r)) return 0;
  return s.rowHeights[r] ?? _autoRowHeights(s)[r] ?? s.defaultRowHeight ?? 15;
}

PdfColor? _color(dynamic hex) {
  if (hex is! String || !RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(hex)) return null;
  return PdfColor.fromInt(0xFF000000 | int.parse(hex, radix: 16));
}

bool _rtlText(String text) {
  for (final rune in text.runes) {
    if ((rune >= 0x0590 && rune <= 0x08FF) || (rune >= 0xFB1D && rune <= 0xFEFF)) return true;
    if ((rune >= 65 && rune <= 90) || (rune >= 97 && rune <= 122)) return false;
  }
  return false;
}

/// One printed page of a sheet: the rows and columns it shows (title rows
/// and columns first).
class _PageCells {
  _PageCells(this.rows, this.columns);

  final List<int> rows;
  final List<int> columns;
}

/// Builds a PDF of the given sheets (all visible sheets by default),
/// honouring each sheet's page setup. [selection] prints only that range
/// of the first sheet in [sheets].
Future<Uint8List> buildWorkbookPdf(
  WorkbookModel book, {
  List<int>? sheets,
  CellRange? selection,
  PdfFonts? fonts,
  int maxPages = 500,
}) async {
  final doc = pw.Document(
    title: 'Workbook',
    creator: 'myarchive',
    theme: fonts == null ? null : pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold, fontFallback: [fonts.regular]),
  );
  final indexes = sheets ??
      [
        for (var i = 0; i < book.sheets.length; i++)
          if (book.sheets[i].state == 'visible' && book.sheets[i].raw['__foreign'] != '1') i,
      ];
  for (final s in book.sheets) {
    _autoHeights[s] = null;
  }
  var pages = 0;
  for (final index in indexes) {
    if (pages >= maxPages) break;
    pages += _addSheet(doc, book, index, selection: identical(index, indexes.first) ? selection : null, fonts: fonts, budget: maxPages - pages);
  }
  if (pages == 0) {
    doc.addPage(pw.Page(build: (_) => pw.SizedBox()));
  }
  return doc.save();
}

int _addSheet(pw.Document doc, WorkbookModel book, int index, {CellRange? selection, PdfFonts? fonts, required int budget}) {
  final sheet = book.sheets[index];
  final settings = printSettingsOf(book, index);
  final range = selection ?? settings.area ?? usedPrintRange(sheet);
  if (range == null) return 0;
  final format = settings.format;
  final (ml, mr, mt, mb) = settings.margins;
  final availW = math.max(36.0, format.width - ml - mr);
  final availH = math.max(36.0, format.height - mt - mb);

  final columns = [for (var c = range.left; c <= range.right; c++) if (_colPt(sheet, c) > 0) c];
  final rows = [for (var r = range.top; r <= range.bottom; r++) if (_rowPt(sheet, r) > 0) r];
  if (columns.isEmpty || rows.isEmpty) return 0;

  final headW = settings.headings ? 28.0 : 0.0;
  final headH = settings.headings ? 14.0 : 0.0;
  final titleRows = settings.titleRows == null
      ? <int>[]
      : [for (var r = settings.titleRows!.$1; r <= settings.titleRows!.$2; r++) if (_rowPt(sheet, r) > 0) r];
  final titleCols = settings.titleColumns == null
      ? <int>[]
      : [for (var c = settings.titleColumns!.$1; c <= settings.titleColumns!.$2; c++) if (_colPt(sheet, c) > 0) c];
  final titleW = titleCols.fold<double>(0, (s, c) => s + _colPt(sheet, c));
  final titleH = titleRows.fold<double>(0, (s, r) => s + _rowPt(sheet, r));
  final totalW = columns.fold<double>(0, (s, c) => s + _colPt(sheet, c)) + headW;
  final totalH = rows.fold<double>(0, (s, r) => s + _rowPt(sheet, r)) + headH;

  // Scale: Fit to N pages wide (and tall), else the sheet's percent.
  var scale = settings.scale / 100;
  if (settings.fitWidth != null || settings.fitHeight != null) {
    scale = 1;
    final fw = settings.fitWidth ?? 0;
    final fh = settings.fitHeight ?? 0;
    if (fw > 0) scale = math.min(scale, availW * fw / totalW);
    if (fh > 0) scale = math.min(scale, availH * fh / totalH);
    scale = math.max(0.1, scale);
  }

  // Column bands across, row bands down. Title rows/columns repeat on each
  // band that does not already start with them.
  List<List<int>> bands(List<int> items, double Function(int) size, double room, List<int> titles, double titleSize) {
    final out = <List<int>>[];
    var current = <int>[];
    var used = 0.0;
    final titleSet = titles.toSet();
    double roomNow() => out.isEmpty || titles.isEmpty ? room : room - titleSize * scale;
    for (final i in items) {
      final s = size(i) * scale;
      if (current.isNotEmpty && used + s > roomNow() + 0.01) {
        out.add(current);
        current = <int>[];
        used = 0;
      }
      current.add(i);
      used += s;
    }
    if (current.isNotEmpty) out.add(current);
    return [
      for (final b in out)
        if (titles.isNotEmpty && !titleSet.contains(b.first) && b.first > titles.last) [...titles, ...b] else b,
    ];
  }

  final colBands = bands(columns, (c) => _colPt(sheet, c), availW - headW * scale, titleCols, titleW);
  final rowBands = bands(rows, (r) => _rowPt(sheet, r), availH - headH * scale, titleRows, titleH);
  final pageList = <_PageCells>[];
  // Excel's default order: down, then over.
  for (final cb in colBands) {
    for (final rb in rowBands) {
      pageList.add(_PageCells(rb, cb));
    }
  }
  var count = 0;
  for (final page in pageList) {
    if (count >= budget) break;
    count++;
    doc.addPage(pw.Page(
      pageFormat: format.copyWith(marginLeft: ml, marginRight: mr, marginTop: mt, marginBottom: mb),
      build: (context) => _pageWidget(sheet, page, settings, scale, headW, headH, availW, availH, fonts),
    ));
  }
  return count;
}

pw.Widget _pageWidget(
  SheetModel sheet,
  _PageCells page,
  SheetPrintSettings settings,
  double scale,
  double headW,
  double headH,
  double availW,
  double availH,
  PdfFonts? fonts,
) {
  final rtl = sheet.rtl;
  final colX = <int, double>{};
  final colW = <int, double>{};
  var x = headW * scale;
  for (final c in page.columns) {
    colX[c] = x;
    colW[c] = _colPt(sheet, c) * scale;
    x += colW[c]!;
  }
  final contentW = x;
  final rowY = <int, double>{};
  final rowH = <int, double>{};
  var y = headH * scale;
  for (final r in page.rows) {
    rowY[r] = y;
    rowH[r] = _rowPt(sheet, r) * scale;
    y += rowH[r]!;
  }
  final contentH = y;
  final offsetX = settings.centerHorizontally ? math.max(0.0, (availW - contentW) / 2) : 0.0;
  // A right-to-left sheet prints its first column on the right.
  double sx(double logicalX, double width) => rtl ? availW - offsetX - logicalX - width : offsetX + logicalX;

  final tableLook = sheet.tables.isEmpty ? const {} : computeTableFormats(sheet);
  final colSet = page.columns.toSet();
  final rowSet = page.rows.toSet();
  final colIndex = {for (var i = 0; i < page.columns.length; i++) page.columns[i]: i};

  // Rectangle of a cell or of the visible part of its merge.
  (double, double, double, double)? rectOf(int row, int column) {
    final merge = sheet.mergeAt(row, column);
    if (merge == null) {
      if (!colSet.contains(column) || !rowSet.contains(row)) return null;
      return (colX[column]!, rowY[row]!, colW[column]!, rowH[row]!);
    }
    double? left, top;
    var w = 0.0, h = 0.0;
    for (final c in page.columns) {
      if (c < merge.left || c > merge.right) continue;
      left ??= colX[c];
      w += colW[c]!;
    }
    for (final r in page.rows) {
      if (r < merge.top || r > merge.bottom) continue;
      top ??= rowY[r];
      h += rowH[r]!;
    }
    if (left == null || top == null) return null;
    return (left, top, w, h);
  }

  final children = <pw.Widget>[];

  // Fills, gridlines and borders in one painter.
  children.add(pw.Positioned(
    left: 0,
    top: 0,
    child: pw.CustomPaint(
      size: PdfPoint(availW, math.min(availH, contentH + 1)),
      painter: (canvas, size) {
        final h = size.y;
        double fy(double top) => h - top;
        // Fills.
        for (final r in page.rows) {
          for (final c in page.columns) {
            final merge = sheet.mergeAt(r, c);
            if (merge != null && (merge.top != r || merge.left != c)) {
              // Draw a merge once, from its first visible cell.
              final firstR = page.rows.firstWhere((x) => x >= merge.top && x <= merge.bottom, orElse: () => -1);
              final firstC = page.columns.firstWhere((x) => x >= merge.left && x <= merge.right, orElse: () => -1);
              if (firstR != r || firstC != c) continue;
            }
            final fill = _color(sheet.style(merge?.top ?? r, merge?.left ?? c)?['fill']) ?? _color(tableLook[cellName(r, c)]?.fill);
            if (fill == null) continue;
            final rect = rectOf(r, c);
            if (rect == null) continue;
            canvas
              ..setFillColor(fill)
              ..drawRect(sx(rect.$1, rect.$3), fy(rect.$2 + rect.$4), rect.$3, rect.$4)
              ..fillPath();
          }
        }
        // Gridlines (Print Gridlines).
        if (settings.gridLines) {
          canvas
            ..setStrokeColor(const PdfColor(0.75, 0.75, 0.75))
            ..setLineWidth(0.3);
          for (final r in page.rows) {
            for (final c in page.columns) {
              final merge = sheet.mergeAt(r, c);
              if (merge != null) continue;
              canvas.drawRect(sx(colX[c]!, colW[c]!), fy(rowY[r]! + rowH[r]!), colW[c]!, rowH[r]!);
            }
          }
          for (final m in sheet.merges) {
            final rect = rectOf(m.top, m.left) ?? _firstVisible(m, page, rectOf);
            if (rect == null) continue;
            canvas.drawRect(sx(rect.$1, rect.$3), fy(rect.$2 + rect.$4), rect.$3, rect.$4);
          }
          canvas.strokePath();
        }
        // Headings.
        if (settings.headings) {
          canvas
            ..setFillColor(const PdfColor(0.93, 0.93, 0.93))
            ..drawRect(sx(0, contentW), fy(headH * scale), contentW, headH * scale)
            ..fillPath()
            ..drawRect(sx(0, headW * scale), fy(contentH), headW * scale, contentH)
            ..fillPath();
        }
        // Cell borders.
        for (final r in page.rows) {
          for (final c in page.columns) {
            final sides = sheet.style(r, c)?['borders'];
            if (sides is! Map || sides.isEmpty) continue;
            final left = sx(colX[c]!, colW[c]!);
            final right = left + colW[c]!;
            final top = fy(rowY[r]!);
            final bottom = fy(rowY[r]! + rowH[r]!);
            sides.forEach((key, value) {
              if (value is! Map) return;
              final kind = value['style'] as String? ?? 'thin';
              final color = _color(value['color']) ?? PdfColors.black;
              final width = switch (kind) {
                'medium' || 'mediumDashed' || 'mediumDashDot' || 'mediumDashDotDot' => 1.0,
                'thick' => 1.6,
                'hair' => 0.25,
                _ => 0.5,
              };
              canvas
                ..saveContext()
                ..setStrokeColor(color)
                ..setLineWidth(width);
              if (kind.contains('dash') || kind.contains('Dash')) canvas.setLineDashPattern([3, 2]);
              if (kind == 'dotted' || kind == 'hair') canvas.setLineDashPattern([1, 1]);
              // Logical left/right swap on a right-to-left sheet.
              final isLeft = key == 'left';
              final isRight = key == 'right';
              void line(double x1, double y1, double x2, double y2) => canvas
                ..moveTo(x1, y1)
                ..lineTo(x2, y2);
              switch (key) {
                case 'top':
                  line(left, top, right, top);
                case 'bottom':
                  line(left, bottom, right, bottom);
                default:
                  if (isLeft || isRight) {
                    final atLeft = isLeft != rtl;
                    final xx = atLeft ? left : right;
                    line(xx, top, xx, bottom);
                  }
              }
              canvas.strokePath();
              if (kind == 'double') {
                const d = 1.2;
                switch (key) {
                  case 'top':
                    line(left, top - d, right, top - d);
                  case 'bottom':
                    line(left, bottom + d, right, bottom + d);
                  default:
                    final atLeft = isLeft != rtl;
                    final xx = atLeft ? left + d : right - d;
                    line(xx, top, xx, bottom);
                }
                canvas.strokePath();
              }
              canvas.restoreContext();
            });
          }
        }
      },
    ),
  ));

  // Headings text.
  if (settings.headings) {
    final style = pw.TextStyle(fontSize: 7 * math.max(0.6, scale), color: PdfColors.grey700);
    for (final c in page.columns) {
      children.add(pw.Positioned(
        left: sx(colX[c]!, colW[c]!),
        top: 0,
        child: pw.SizedBox(width: colW[c]!, height: headH * scale, child: pw.Center(child: pw.Text(columnName(c), style: style))),
      ));
    }
    for (final r in page.rows) {
      children.add(pw.Positioned(
        left: sx(0, headW * scale),
        top: rowY[r]!,
        child: pw.SizedBox(width: headW * scale, height: rowH[r]!, child: pw.Center(child: pw.Text('${r + 1}', style: style))),
      ));
    }
  }

  // Cell text.
  for (final r in page.rows) {
    for (final c in page.columns) {
      final merge = sheet.mergeAt(r, c);
      final ar = merge?.top ?? r;
      final ac = merge?.left ?? c;
      if (merge != null) {
        final firstR = page.rows.firstWhere((x) => x >= merge.top && x <= merge.bottom, orElse: () => -1);
        final firstC = page.columns.firstWhere((x) => x >= merge.left && x <= merge.right, orElse: () => -1);
        if (firstR != r || firstC != c) continue;
      }
      final text = cellDisplayText(sheet, ar, ac);
      if (text.isEmpty) continue;
      var rect = rectOf(r, c);
      if (rect == null) continue;
      final style = sheet.style(ar, ac);
      final raw = sheet.value(ar, ac);
      final isText = sheet.textCells.contains(cellName(ar, ac));
      final value = isText ? raw : parseCellValue(raw);
      final isNumber = value is double;
      final wrap = style?['wrap'] == true;
      var align = isNumber ? 1 : ((value is bool || value is FormulaError) ? 0 : -1);
      switch (style?['align']) {
        case 'left':
          align = -1;
        case 'center' || 'centerContinuous':
          align = 0;
        case 'right':
          align = 1;
      }
      final textRtl = _rtlText(text);
      final fontSize = ((style?['fontSize'] as num?)?.toDouble() ?? 11) * scale;
      final textStyle = pw.TextStyle(
        fontSize: fontSize,
        color: _color(style?['color']) ?? _color(tableLook[cellName(ar, ac)]?.color) ?? PdfColors.black,
        fontWeight: style?['bold'] == true || tableLook[cellName(ar, ac)]?.bold == true ? pw.FontWeight.bold : pw.FontWeight.normal,
        fontStyle: style?['italic'] == true ? pw.FontStyle.italic : pw.FontStyle.normal,
        font: fonts == null ? null : (style?['bold'] == true || tableLook[cellName(ar, ac)]?.bold == true ? fonts.bold : fonts.regular),
        decoration: style?['underline'] == true
            ? pw.TextDecoration.underline
            : (style?['strike'] == true ? pw.TextDecoration.lineThrough : null),
        lineSpacing: 0,
      );
      // Unwrapped text spills over empty neighbours like on screen.
      if (merge == null && !wrap && !isNumber) {
        final estimate = text.length * fontSize * 0.55 + 4;
        var w = rect.$3;
        final i = colIndex[c]!;
        if (align <= 0) {
          var k = i + 1;
          while (w < estimate && k < page.columns.length) {
            final nc = page.columns[k];
            if (sheet.value(r, nc).isNotEmpty || sheet.mergeAt(r, nc) != null) break;
            w += colW[nc]!;
            k++;
          }
        }
        rect = (rect.$1, rect.$2, w, rect.$4);
      }
      final pad = 2.0 * scale;
      // Logical start = screen left on a left-to-right sheet.
      final startLeft = !rtl;
      final pw.TextAlign textAlign = align == 0
          ? pw.TextAlign.center
          : ((align < 0) == startLeft ? pw.TextAlign.left : pw.TextAlign.right);
      final valign = switch (style?['valign']) {
        'top' => pw.Alignment.topCenter,
        'center' => pw.Alignment.center,
        _ => wrap ? pw.Alignment.topCenter : pw.Alignment.bottomCenter,
      };
      final indent = ((style?['indent'] as num?)?.toDouble() ?? 0) * 6 * scale;
      children.add(pw.Positioned(
        left: sx(rect.$1, rect.$3),
        top: rect.$2,
        child: pw.ClipRect(
          child: pw.Container(
            width: rect.$3,
            height: rect.$4,
            padding: pw.EdgeInsets.fromLTRB(pad + (textAlign == pw.TextAlign.left ? indent : 0), 0.5, pad + (textAlign == pw.TextAlign.right ? indent : 0), 0.5),
            alignment: valign,
            child: pw.SizedBox(
              width: math.max(1, rect.$3 - pad * 2),
              child: pw.Text(
                text,
                style: textStyle,
                textAlign: textAlign,
                textDirection: textRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                softWrap: wrap || text.contains('\n'),
                maxLines: wrap || text.contains('\n') ? null : 1,
                overflow: pw.TextOverflow.clip,
              ),
            ),
          ),
        ),
      ));
    }
  }
  return pw.SizedBox(width: availW, height: availH, child: pw.Stack(overflow: pw.Overflow.clip, children: children));
}

(double, double, double, double)? _firstVisible(
  CellRange m,
  _PageCells page,
  (double, double, double, double)? Function(int, int) rectOf,
) {
  for (final r in page.rows) {
    if (r < m.top || r > m.bottom) continue;
    for (final c in page.columns) {
      if (c < m.left || c > m.right) continue;
      return rectOf(r, c);
    }
  }
  return null;
}
