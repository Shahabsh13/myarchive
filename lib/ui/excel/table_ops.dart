import 'dart:math' as math;

import '../../services/formula_engine.dart';
import 'selection.dart';
import 'sheet_ops.dart';
import 'workbook_model.dart';
import 'xlsx_io.dart' show syncTableHeaders;

// ===========================================================================
// Table styles (built-in Excel styles, drawn approximately)
// ===========================================================================

const List<String> _accents = ['4472C4', 'ED7D31', 'A5A5A5', 'FFC000', '5B9BD5', '70AD47'];

String _mix(String hex, String other, double t) {
  final a = int.parse(hex, radix: 16), b = int.parse(other, radix: 16);
  int ch(int v, int shift) => (v >> shift) & 0xFF;
  int lerp(int x, int y) => (x + (y - x) * t).round().clamp(0, 255);
  final r = lerp(ch(a, 16), ch(b, 16)), g = lerp(ch(a, 8), ch(b, 8)), bl = lerp(ch(a, 0), ch(b, 0));
  return ((r << 16) | (g << 8) | bl).toRadixString(16).padLeft(6, '0').toUpperCase();
}

String _tint(String hex, double t) => _mix(hex, 'FFFFFF', t);
String _shade(String hex, double t) => _mix(hex, '000000', t);

/// Colors of a built-in table style: header fill/font, body fill, the
/// stripe fill, totals fill/font and whether lines are bold.
class TableStylePalette {
  const TableStylePalette({
    this.headerFill,
    this.headerColor,
    this.bodyFill,
    this.bodyColor,
    this.stripeFill,
    this.totalsFill,
    this.totalsColor,
  });

  final String? headerFill;
  final String? headerColor;
  final String? bodyFill;
  final String? bodyColor;
  final String? stripeFill;
  final String? totalsFill;
  final String? totalsColor;
}

/// The built-in styles offered in the style picker, light to dark.
final List<String> kTableStyleNames = [
  for (var i = 1; i <= 21; i++) 'TableStyleLight$i',
  for (var i = 1; i <= 28; i++) 'TableStyleMedium$i',
  for (var i = 1; i <= 11; i++) 'TableStyleDark$i',
];

/// The style's base color: black/gray for the first of each group of
/// seven, then accent 1–6.
String _base(int n) => n % 7 == 1 ? '000000' : _accents[(n - 2) % 7 % 6];

TableStylePalette tableStylePalette(String name) {
  final m = RegExp(r'^TableStyle(Light|Medium|Dark)(\d+)$').firstMatch(name);
  if (m == null) return const TableStylePalette();
  final kind = m.group(1)!;
  final n = int.parse(m.group(2)!);
  final c = _base(n);
  final gray = c == '000000';
  final band = gray ? 'D9D9D9' : _tint(c, 0.8);
  switch (kind) {
    case 'Light':
      if (n >= 8 && n <= 14) {
        return TableStylePalette(headerFill: c, headerColor: 'FFFFFF');
      }
      return TableStylePalette(stripeFill: band, headerColor: gray ? '000000' : _shade(c, 0.25), bodyColor: gray ? '000000' : _shade(c, 0.25));
    case 'Medium':
      if (n >= 8 && n <= 14) {
        return TableStylePalette(
          headerFill: c,
          headerColor: 'FFFFFF',
          bodyFill: gray ? 'D9D9D9' : _tint(c, 0.8),
          stripeFill: gray ? 'BFBFBF' : _tint(c, 0.6),
          totalsFill: c,
          totalsColor: 'FFFFFF',
        );
      }
      if (n >= 22) {
        return TableStylePalette(bodyFill: gray ? 'F2F2F2' : _tint(c, 0.8), stripeFill: gray ? 'D9D9D9' : _tint(c, 0.6));
      }
      return TableStylePalette(headerFill: c, headerColor: 'FFFFFF', stripeFill: band);
    default:
      if (n >= 8) {
        return TableStylePalette(headerFill: '000000', headerColor: 'FFFFFF', bodyFill: gray ? 'D9D9D9' : _tint(c, 0.6), stripeFill: gray ? 'A6A6A6' : _tint(c, 0.4));
      }
      return TableStylePalette(
        headerFill: '000000',
        headerColor: 'FFFFFF',
        bodyFill: gray ? '737373' : _shade(c, 0.25),
        bodyColor: 'FFFFFF',
        stripeFill: gray ? '404040' : _shade(c, 0.5),
        totalsFill: gray ? '262626' : _shade(c, 0.6),
        totalsColor: 'FFFFFF',
      );
  }
}

/// A short label for the style picker.
String tableStyleLabel(String name) => name.replaceFirst('TableStyle', '').replaceAllMapped(RegExp(r'(\D)(\d)'), (m) => '${m.group(1)} ${m.group(2)}');

/// How each table cell looks under its table style (fill, font color,
/// bold), keyed by `A1`. Cell formats drawn on top win over these.
Map<String, CfOverlay> computeTableFormats(SheetModel sheet) {
  final out = <String, CfOverlay>{};
  for (final t in sheet.tables) {
    final p = tableStylePalette(t.styleName);
    final data = t.dataRange;
    for (var r = t.ref.top; r <= t.ref.bottom; r++) {
      final header = t.hasHeader && r == t.ref.top;
      final totals = t.hasTotals && r == t.ref.bottom;
      for (var c = t.ref.left; c <= t.ref.right; c++) {
        final o = CfOverlay();
        if (header) {
          o.fill = p.headerFill;
          o.color = p.headerColor;
          o.bold = true;
        } else if (totals) {
          o.fill = p.totalsFill;
          o.color = p.totalsColor ?? p.bodyColor;
          o.bold = true;
        } else {
          o.fill = p.bodyFill;
          o.color = p.bodyColor;
          final rowStripe = t.showRowStripes && (r - data.top) % 2 == 0;
          final colStripe = t.showColumnStripes && (c - t.ref.left) % 2 == 0;
          if ((rowStripe || colStripe) && p.stripeFill != null) o.fill = p.stripeFill;
          if ((t.showFirstColumn && c == t.ref.left) || (t.showLastColumn && c == t.ref.right)) o.bold = true;
        }
        if (o.fill == null && o.color == null && o.bold == null) continue;
        out[cellName(r, c)] = o;
      }
    }
  }
  return out;
}

// ===========================================================================
// Creating and changing tables
// ===========================================================================

bool _nameTaken(WorkbookModel book, String name, {TableModel? except}) {
  final lower = name.toLowerCase();
  for (final s in book.sheets) {
    for (final t in s.tables) {
      if (t != except && t.name.toLowerCase() == lower) return true;
    }
  }
  return book.definedNames.any((d) => d.name.toLowerCase() == lower);
}

/// Table1, Table2, ... not used in the workbook.
String uniqueTableName(WorkbookModel book, [String stem = 'Table']) {
  var n = 1;
  while (_nameTaken(book, '$stem$n')) {
    n++;
  }
  return '$stem$n';
}

/// Why a table name is not allowed, or null when it is fine.
String? tableNameError(WorkbookModel book, String name, {TableModel? except}) {
  if (name.isEmpty || name.length > 255) return 'Enter a name.';
  if (!RegExp(r'^[A-Za-z_\\\u0080-\uFFFF][\w.\u0080-\uFFFF]*$').hasMatch(name)) {
    return 'The name must start with a letter or underscore and can\'t contain spaces.';
  }
  if (parseCellName(name) != null || RegExp(r'^[RrCc]$').hasMatch(name) || RegExp(r'^[Rr]\d*[Cc]\d*$').hasMatch(name)) {
    return 'The name can\'t look like a cell reference.';
  }
  if (_nameTaken(book, name, except: except)) return 'This name is already used in the workbook.';
  return null;
}

/// Why a range can't become a table, or null.
String? tableRangeError(SheetModel sheet, CellRange range, {TableModel? except}) {
  if (range.rowCount < 1) return 'Select a range.';
  for (final t in sheet.tables) {
    if (t != except && t.ref.intersects(range)) return 'A table can\'t overlap another table.';
  }
  for (final m in sheet.merges) {
    if (m.intersects(range)) return 'A table can\'t contain merged cells. Unmerge them first.';
  }
  for (final o in sheet.fAttrs.entries) {
    if (o.value.contains('t="array"')) {
      final p = parseCellName(o.key);
      if (p != null && range.contains(p.$1, p.$2)) return 'Multi-cell array formulas aren\'t allowed in tables.';
    }
  }
  return null;
}

/// INSERT > Table / HOME > Format as Table. Without headers a header row
/// (Column1, Column2, ...) is inserted above the data, like Excel. Returns
/// the new table, or throws a [StateError] with the reason.
TableModel createTable(WorkbookModel book, int sheetIndex, CellRange range, {required bool hasHeaders, String style = 'TableStyleMedium2'}) {
  final sheet = book.sheets[sheetIndex];
  final error = tableRangeError(sheet, range);
  if (error != null) throw StateError(error);
  var ref = range;
  if (!hasHeaders) {
    shiftCells(book, sheetIndex, rows: true, at: range.top, count: 1, band: (range.left, range.right));
    ref = CellRange(range.top, range.left, range.bottom + 1, range.right);
  }
  if (ref.rowCount < 2) ref = CellRange(ref.top, ref.left, ref.top + 1, ref.right);
  // The sheet's own AutoFilter gives way to the table's.
  final filter = sheet.autoFilter;
  if (filter != null && filter.range.intersects(ref)) removeAutoFilter(sheet);
  final table = TableModel(
    name: uniqueTableName(book),
    ref: ref,
    columns: [for (var c = ref.left; c <= ref.right; c++) TableColumnModel(hasHeaders ? '' : 'Column${c - ref.left + 1}')],
    styleName: style,
  );
  if (!hasHeaders) {
    for (var c = ref.left; c <= ref.right; c++) {
      sheet.setValue(ref.top, c, 'Column${c - ref.left + 1}');
      sheet.textCells.add(cellName(ref.top, c));
    }
  }
  syncTableHeaders(sheet, table);
  sheet.tables.add(table);
  sheet.touch();
  return table;
}

/// The default totals function of a column: Sum for numbers, else Count.
String _defaultTotals(SheetModel sheet, TableModel t, int column) {
  final data = t.dataRange;
  for (var r = data.top; r <= data.bottom; r++) {
    final v = sheet.value(r, column);
    if (v.isEmpty) continue;
    return parseNumber(v) != null && !sheet.textCells.contains(cellName(r, column)) ? 'sum' : 'count';
  }
  return 'sum';
}

const Map<String, int> _subtotalCodes = {
  'average': 101, 'count': 103, 'countNums': 102, 'max': 104, 'min': 105, 'stdDev': 107, 'sum': 109, 'var': 110, //
};

/// The totals row formula of a column for a function.
String totalsFormula(TableModel t, int index, String function) {
  final code = _subtotalCodes[function] ?? 109;
  final data = t.dataRange;
  final col = t.ref.left + index;
  return '=SUBTOTAL($code,${cellName(data.top, col)}:${cellName(math.max(data.top, data.bottom), col)})';
}

/// Turns the Total Row on (a row is inserted below the table within its
/// columns) or off (that row is removed), like Excel.
void setTableTotals(WorkbookModel book, int sheetIndex, TableModel t, bool on) {
  final sheet = book.sheets[sheetIndex];
  if (on == t.hasTotals) return;
  if (on) {
    final row = t.ref.bottom + 1;
    shiftCells(book, sheetIndex, rows: true, at: row, count: 1, band: (t.ref.left, t.ref.right));
    t.ref = CellRange(t.ref.top, t.ref.left, row, t.ref.right);
    t.totalsRowCount = 1;
    final first = t.columns.first;
    first.totalsRowLabel = 'Total';
    first.totalsRowFunction = null;
    final last = t.columns.length - 1;
    final inputs = <(int, int), String>{(row, t.ref.left): 'Total'};
    if (last > 0) {
      final fn = _defaultTotals(sheet, t, t.ref.right);
      t.columns[last].totalsRowFunction = fn;
      inputs[(row, t.ref.right)] = totalsFormula(t, last, fn);
    }
    book.setCells(sheetIndex, inputs);
  } else {
    final row = t.ref.bottom;
    for (final c in t.columns) {
      c.totalsRowFunction = null;
      c.totalsRowLabel = null;
    }
    t.totalsRowCount = 0;
    t.ref = CellRange(t.ref.top, t.ref.left, row - 1, t.ref.right);
    shiftCells(book, sheetIndex, rows: true, at: row, count: -1, band: (t.ref.left, t.ref.right));
  }
}

/// Sets a totals row cell's function (sum, average, count, ..., or none).
void setTotalsFunction(WorkbookModel book, int sheetIndex, TableModel t, int index, String? function) {
  if (!t.hasTotals) return;
  final col = t.columns[index];
  col.totalsRowFunction = function;
  col.totalsRowLabel = null;
  book.setCells(sheetIndex, {(t.ref.bottom, t.ref.left + index): function == null ? '' : totalsFormula(t, index, function)});
}

/// Turns the Header Row on (a row with the column names is inserted
/// above) or off (the header row is removed).
void setTableHeader(WorkbookModel book, int sheetIndex, TableModel t, bool on) {
  final sheet = book.sheets[sheetIndex];
  if (on == t.hasHeader) return;
  if (on) {
    shiftCells(book, sheetIndex, rows: true, at: t.ref.top, count: 1, band: (t.ref.left, t.ref.right));
    // The table moved down with its cells; it grows back up one row.
    t.ref = CellRange(t.ref.top - 1, t.ref.left, t.ref.bottom, t.ref.right);
    t.headerRowCount = 1;
    for (var i = 0; i < t.columns.length; i++) {
      sheet.setValue(t.ref.top, t.ref.left + i, t.columns[i].name);
      sheet.textCells.add(cellName(t.ref.top, t.ref.left + i));
    }
  } else {
    final top = t.ref.top;
    t.headerRowCount = 0;
    t.ref = CellRange(top + 1, t.ref.left, t.ref.bottom, t.ref.right);
    shiftCells(book, sheetIndex, rows: true, at: top, count: -1, band: (t.ref.left, t.ref.right));
  }
}

/// Resize Table: the header must stay on the same row and the new range
/// must still overlap the table.
String? resizeTable(SheetModel sheet, TableModel t, CellRange range) {
  if (range.top != t.ref.top) return 'The headers must remain in the same row, and the resulting table range must overlap the original table range.';
  if (!range.intersects(t.ref)) return 'The resulting table range must overlap the original table range.';
  if (range.rowCount < t.headerRowCount + t.totalsRowCount + 1) return 'Select at least one data row.';
  final error = tableRangeError(sheet, range, except: t);
  if (error != null) return error;
  final old = {for (var i = 0; i < t.columns.length; i++) t.ref.left + i: t.columns[i]};
  t.columns = [for (var c = range.left; c <= range.right; c++) old[c] ?? TableColumnModel('')];
  t.ref = range;
  syncTableHeaders(sheet, t);
  return null;
}

/// Convert to Range: the table goes away and its look stays as cell
/// formatting, like Excel.
void convertTableToRange(WorkbookModel book, int sheetIndex, TableModel t) {
  final sheet = book.sheets[sheetIndex];
  final formats = computeTableFormats(SheetModel.empty('')..tables = [t]);
  formats.forEach((key, o) {
    final p = parseCellName(key);
    if (p == null) return;
    final style = sheet.style(p.$1, p.$2);
    final patch = <String, dynamic>{
      if (o.fill != null && style?['fill'] == null) 'fill': o.fill,
      if (o.color != null && style?['color'] == null) 'color': o.color,
      if (o.bold == true && style?['bold'] != true) 'bold': true,
    };
    if (patch.isNotEmpty) book.applyStyle(sheetIndex, [p], patch);
  });
  sheet.tables.remove(t);
}

/// Adjusts tables for a whole-row/column insert or delete: refs grow,
/// shrink or move; new columns inside get ColumnN names; tables whose
/// every row or column was deleted go away. Called by [shiftCells].
void shiftTables(SheetModel sheet, {required bool rows, required int at, required int count, (int, int)? band}) {
  for (final t in List.of(sheet.tables)) {
    final r = t.ref;
    if (band != null) {
      final lo = rows ? r.left : r.top;
      final hi = rows ? r.right : r.bottom;
      // Callers block band shifts that cut through a table.
      if (lo < band.$1 || hi > band.$2) continue;
    }
    final a = rows ? r.top : r.left;
    final b = rows ? r.bottom : r.right;
    int? na, nb;
    if (count > 0) {
      na = a >= at ? a + count : a;
      nb = b >= at ? b + count : b;
    } else {
      final end = at - count;
      if (a >= at && b < end) {
        sheet.tables.remove(t);
        continue;
      }
      na = a < at ? a : (a < end ? at : a + count);
      nb = b < at ? b : (b < end ? at - 1 : b + count);
    }
    if (!rows) {
      // Columns follow their cells; inserted ones are new columns.
      final old = <int, TableColumnModel>{};
      for (var i = 0; i < t.columns.length; i++) {
        final c = r.left + i;
        int? moved;
        if (count > 0) {
          moved = c >= at ? c + count : c;
        } else {
          final end = at - count;
          moved = c < at ? c : (c < end ? null : c + count);
        }
        if (moved != null) old[moved] = t.columns[i];
      }
      t.columns = [for (var c = na; c <= nb; c++) old[c] ?? TableColumnModel('')];
      t.ref = CellRange(r.top, na, r.bottom, nb);
      syncTableHeaders(sheet, t);
    } else {
      // A header row or totals row deleted with its rows.
      if (count < 0) {
        final end = at - count;
        if (t.hasHeader && r.top >= at && r.top < end) t.headerRowCount = 0;
        if (t.hasTotals && r.bottom >= at && r.bottom < end) t.totalsRowCount = 0;
      }
      t.ref = CellRange(na, r.left, nb, r.right);
      if (t.ref.rowCount < 1) sheet.tables.remove(t);
    }
  }
}

/// Whether a band shift (Insert/Delete Cells) would cut through a table.
bool shiftCutsTable(SheetModel sheet, {required bool rows, required int at, required (int, int) band}) {
  for (final t in sheet.tables) {
    final lo = rows ? t.ref.left : t.ref.top;
    final hi = rows ? t.ref.right : t.ref.bottom;
    final reaches = rows ? t.ref.bottom >= at : t.ref.right >= at;
    final overlaps = hi >= band.$1 && lo <= band.$2;
    if (reaches && overlaps && (lo < band.$1 || hi > band.$2)) return true;
  }
  return false;
}
