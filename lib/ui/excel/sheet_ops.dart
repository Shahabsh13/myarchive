import 'dart:math' as math;

import '../../services/formula_engine.dart';
import 'selection.dart';
import 'table_ops.dart' show shiftTables, uniqueTableName;
import 'workbook_model.dart';
import 'xlsx_io.dart' show resolveRefValues, sheetRangeRef;

// ===========================================================================
// Display text (pure Dart; the painter has its own Flutter-side copy)
// ===========================================================================

/// The text a cell shows under its number format.
String cellDisplayText(SheetModel sheet, int row, int column) {
  final value = sheet.value(row, column);
  if (value.isEmpty) return value;
  final key = cellName(row, column);
  if (sheet.textCells.contains(key)) return value;
  final number = parseNumber(value);
  if (number == null) return value;
  final code = sheet.styles[key]?['formatCode'] as String?;
  if (code != null && code != '@' && code.toLowerCase() != 'general') {
    try {
      return formatWithPattern(number, code);
    } catch (_) {}
  }
  return formatNumber(number);
}

// ===========================================================================
// Structural edits with reference adjustment
// ===========================================================================

Map<String, V> _remap<V>(Map<String, V> map, (int, int)? Function(int r, int c) move) {
  final out = <String, V>{};
  map.forEach((key, value) {
    final p = parseCellName(key);
    if (p == null) return;
    final to = move(p.$1, p.$2);
    if (to != null) out[cellName(to.$1, to.$2)] = value;
  });
  return out;
}

Map<int, V> _remapIndex<V>(Map<int, V> map, int? Function(int i) move) {
  final out = <int, V>{};
  map.forEach((i, v) {
    final to = move(i);
    if (to != null) out[to] = v;
  });
  return out;
}

/// Moves an inclusive span for an insert (count > 0) or delete (count < 0)
/// at [at]; null when the whole span was deleted.
(int, int)? _moveSpan(int a, int b, int at, int count) {
  if (count > 0) {
    if (a >= at) return (a + count, b + count);
    if (b >= at) return (a, b + count);
    return (a, b);
  }
  final end = at - count;
  if (a >= at && b < end) return null;
  final na = a < at ? a : (a < end ? at : a + count);
  final nb = b < at ? b : (b < end ? at - 1 : b + count);
  if (nb < na) return null;
  return (na, nb);
}

int? _moveIndex(int i, int at, int count) {
  if (count > 0) return i >= at ? i + count : i;
  final end = at - count;
  if (i < at) return i;
  if (i < end) return null;
  return i + count;
}

CellRange? _moveRange(CellRange r, bool rows, int at, int count) {
  if (rows) {
    final span = _moveSpan(r.top, r.bottom, at, count);
    return span == null ? null : CellRange(span.$1, r.left, span.$2, r.right);
  }
  final span = _moveSpan(r.left, r.right, at, count);
  return span == null ? null : CellRange(r.top, span.$1, r.bottom, span.$2);
}

/// Inserts ([count] > 0) or deletes ([count] < 0) whole rows or columns of
/// [sheetIndex] at [at], moving every cell, format, note, link, merge,
/// rule, filter, object and every reference to the sheet in the workbook.
///
/// With [band] (an inclusive span of columns when [rows] is true, of rows
/// otherwise) only the cells in that band shift: Insert Cells / Delete
/// Cells with "Shift cells down/up/right/left". Row heights and column
/// widths then stay, and references, merges and rules move only when they
/// lie inside the band.
void shiftCells(WorkbookModel book, int sheetIndex, {required bool rows, required int at, required int count, (int, int)? band}) {
  if (count == 0) return;
  final sheet = book.sheets[sheetIndex];
  bool inBand(int r, int c) {
    if (band == null) return true;
    final i = rows ? c : r;
    return i >= band.$1 && i <= band.$2;
  }

  // A range moves when it lies inside the band; others stay.
  CellRange? moveRange(CellRange r) {
    if (band != null) {
      final lo = rows ? r.left : r.top;
      final hi = rows ? r.right : r.bottom;
      if (lo < band.$1 || hi > band.$2) return r;
    }
    return _moveRange(r, rows, at, count);
  }

  (int, int)? move(int r, int c) {
    if (!inBand(r, c)) return (r, c);
    if (rows) {
      final nr = _moveIndex(r, at, count);
      return nr == null ? null : (nr, c);
    }
    final nc = _moveIndex(c, at, count);
    return nc == null ? null : (r, nc);
  }

  // Values.
  final newRows = <List<String>>[];
  for (var r = 0; r < sheet.rows.length; r++) {
    for (var c = 0; c < sheet.rows[r].length; c++) {
      final v = sheet.rows[r][c];
      if (v.isEmpty) continue;
      final to = move(r, c);
      if (to == null) continue;
      while (newRows.length <= to.$1) {
        newRows.add(<String>[]);
      }
      final row = newRows[to.$1];
      while (row.length <= to.$2) {
        row.add('');
      }
      row[to.$2] = v;
    }
  }
  sheet.rows = newRows;

  // New rows/columns take the format of the row above / column left.
  final inherited = <String, int>{};
  if (count > 0 && at > 0) {
    sheet.styleIds.forEach((key, xf) {
      final p = parseCellName(key)!;
      if ((rows ? p.$1 : p.$2) != at - 1 || !inBand(p.$1, p.$2)) return;
      for (var k = 0; k < count; k++) {
        inherited[rows ? cellName(at + k, p.$2) : cellName(p.$1, at + k)] = xf;
      }
    });
  }
  sheet.formulas = _remap(sheet.formulas, move);
  sheet.styleIds = _remap(sheet.styleIds, move)..addAll(inherited);
  sheet.styles = {
    for (final e in sheet.styleIds.entries)
      if (book.styles.render(e.value).isNotEmpty) e.key: book.styles.render(e.value),
  };
  sheet.links = _remap(sheet.links, move);
  sheet.sst = _remap(sheet.sst, move);
  sheet.notes = _remap(sheet.notes, move);
  sheet.fAttrs = _remap(sheet.fAttrs, move);
  sheet.textCells = {
    for (final key in sheet.textCells)
      if (parseCellName(key) != null && move(parseCellName(key)!.$1, parseCellName(key)!.$2) != null)
        cellName(move(parseCellName(key)!.$1, parseCellName(key)!.$2)!.$1, move(parseCellName(key)!.$1, parseCellName(key)!.$2)!.$2),
  };
  int? mi(int i) => _moveIndex(i, at, count);
  if (band != null) {
    // Sizes belong to whole rows/columns: unchanged by a cell shift.
  } else if (rows) {
    sheet.rowHeights = _remapIndex(sheet.rowHeights, mi);
    sheet.rowAttrs = _remapIndex(sheet.rowAttrs, mi);
    sheet.hiddenRows = {for (final r in sheet.hiddenRows) if (mi(r) != null) mi(r)!};
  } else {
    sheet.colWidths = _remapIndex(sheet.colWidths, mi);
    sheet.colStyles = _remapIndex(sheet.colStyles, mi);
    sheet.hiddenCols = {for (final c in sheet.hiddenCols) if (mi(c) != null) mi(c)!};
    sheet.wideCols = [
      for (final w in sheet.wideCols)
        () {
          final min = int.tryParse(RegExp(r'\bmin="(\d+)"').firstMatch(w)?.group(1) ?? '') ?? 1;
          final max = int.tryParse(RegExp(r'\bmax="(\d+)"').firstMatch(w)?.group(1) ?? '') ?? min;
          final span = _moveSpan(min - 1, math.min(max - 1, 16383), at, count);
          if (span == null) return '';
          return w
              .replaceFirst(RegExp(r'\bmin="\d+"'), 'min="${span.$1 + 1}"')
              .replaceFirst(RegExp(r'\bmax="\d+"'), 'max="${math.min(16384, span.$2 + 1)}"');
        }(),
    ]..removeWhere((w) => w.isEmpty);
  }
  // Array formula ranges.
  sheet.fAttrs = sheet.fAttrs.map((key, attrs) {
    final ref = RegExp(r'\bref="([^"]+)"').firstMatch(attrs)?.group(1);
    final range = ref == null ? null : CellRange.tryParse(ref);
    if (range == null) return MapEntry(key, attrs);
    final moved = moveRange(range);
    return MapEntry(key, moved == null ? attrs : attrs.replaceFirst(RegExp(r'\bref="[^"]+"'), 'ref="${moved.name}"'));
  });
  sheet.merges = [
    for (final m in sheet.merges)
      if (moveRange(m) case final moved? when moved.cellCount > 1) moved,
  ];
  sheet.reindexMerges();
  shiftTables(sheet, rows: rows, at: at, count: count, band: band);
  for (final rule in sheet.cfRules) {
    rule.ranges = [for (final r in rule.ranges) if (moveRange(r) case final m?) m];
  }
  sheet.cfRules.removeWhere((r) => r.ranges.isEmpty);
  for (final rule in sheet.validations) {
    rule.ranges = [for (final r in rule.ranges) if (moveRange(r) case final m?) m];
  }
  sheet.validations.removeWhere((r) => r.ranges.isEmpty);
  final filter = sheet.autoFilter;
  if (filter != null) {
    final moved = moveRange(filter.range);
    if (moved == null) {
      sheet.autoFilter = null;
    } else {
      if (!rows) {
        // Column conditions follow their columns.
        final columns = Map.of(filter.columns);
        filter.columns.clear();
        columns.forEach((offset, spec) {
          final c = _moveIndex(filter.range.left + offset, at, count);
          if (c != null && c >= moved.left && c <= moved.right) filter.columns[c - moved.left] = spec;
        });
      }
      filter.range = moved;
    }
  }
  for (final o in band == null ? sheet.objects : const <SheetObject>[]) {
    final a = o.anchor;
    if (rows) {
      final span = _moveSpan(a.fromRow, a.toRow, at, count);
      if (span != null) {
        a.fromRow = span.$1;
        a.toRow = span.$2;
      }
    } else {
      final span = _moveSpan(a.fromCol, a.toCol, at, count);
      if (span != null) {
        a.fromCol = span.$1;
        a.toCol = span.$2;
      }
    }
  }

  // References everywhere in the workbook.
  String adjust(String formula, bool onSheet) =>
      adjustReferences(formula, sheet: sheet.name, onSheet: onSheet, rows: rows, at: at, count: count, band: band);
  for (var s = 0; s < book.sheets.length; s++) {
    final other = book.sheets[s];
    final same = s == sheetIndex;
    other.formulas = other.formulas.map((k, f) => MapEntry(k, adjust(f, same)));
    for (final rule in other.cfRules) {
      rule.formulas = [for (final f in rule.formulas) adjust(f, same)];
    }
    for (final rule in other.validations) {
      if (rule.formula1.isNotEmpty && !rule.formula1.startsWith('"')) rule.formula1 = adjust(rule.formula1, same);
      if (rule.formula2.isNotEmpty) rule.formula2 = adjust(rule.formula2, same);
    }
    for (final o in other.objects) {
      o.seriesRefs = [
        for (final refs in o.seriesRefs) [for (final r in refs) r.isEmpty ? r : adjust(r, false)],
      ];
      if (o.kind == 'chart' && o.rawXml != null && !o.foreignChart) o.rawXml = null;
    }
    other.links = other.links.map((k, v) => MapEntry(k, v.startsWith('#') ? '#${adjust(v.substring(1), false)}' : v));
  }
  for (final d in book.definedNames) {
    d.value = adjust(d.value, false);
  }
  sheet.touch();
}

/// Grows a row so wrapped and multi-line cells
/// show every line: lines × font size × 1.32 points, never shrinking below
/// its current height. Returns the new height or null when unchanged.
double? autoFitRowForLines(SheetModel sheet, int row) {
  if (row >= sheet.rows.length) return null;
  var tallest = 0.0;
  for (var c = 0; c < sheet.rows[row].length; c++) {
    final text = sheet.value(row, c);
    if (text.isEmpty) continue;
    final style = sheet.style(row, c);
    final pt = (style?['fontSize'] as num?)?.toDouble() ?? 11;
    var lines = 1;
    if (style?['wrap'] == true) {
      // Explicit lines, plus soft wraps estimated from the column width.
      final widthPx = (sheet.colWidths[c] ?? sheet.defaultColWidth ?? 8.43) * 7 + 5;
      final perLine = math.max(1, ((widthPx - 6) / (pt * 96 / 72 * 0.55)).floor());
      lines = 0;
      for (final part in text.split('\n')) {
        lines += math.max(1, (part.length / perLine).ceil());
      }
    }
    tallest = math.max(tallest, lines * pt * 1.32);
  }
  // Only grows: a height the user set stays when it is already enough.
  final current = sheet.rowHeights[row] ?? sheet.defaultRowHeight ?? 15;
  if (tallest <= current + 0.1) return null;
  final h = double.parse(tallest.toStringAsFixed(2));
  sheet.rowHeights[row] = h;
  return h;
}

// ===========================================================================
// Sorting
// ===========================================================================

/// The block of non-empty cells around a cell (Excel's current region).
CellRange currentRegion(SheetModel sheet, int row, int column) {
  bool filled(int r, int c) => r >= 0 && c >= 0 && sheet.value(r, c).isNotEmpty;
  var region = CellRange.cell(row, column);
  var grew = true;
  while (grew) {
    grew = false;
    // Expand while any cell on the border's outside neighbor line is filled.
    if (region.top > 0) {
      for (var c = region.left - 1; c <= region.right + 1; c++) {
        if (filled(region.top - 1, c)) {
          region = CellRange(region.top - 1, region.left, region.bottom, region.right);
          grew = true;
          break;
        }
      }
    }
    for (var c = region.left - 1; c <= region.right + 1; c++) {
      if (filled(region.bottom + 1, c)) {
        region = CellRange(region.top, region.left, region.bottom + 1, region.right);
        grew = true;
        break;
      }
    }
    if (region.left > 0) {
      for (var r = region.top - 1; r <= region.bottom + 1; r++) {
        if (filled(r, region.left - 1)) {
          region = CellRange(region.top, region.left - 1, region.bottom, region.right);
          grew = true;
          break;
        }
      }
    }
    for (var r = region.top - 1; r <= region.bottom + 1; r++) {
      if (filled(r, region.right + 1)) {
        region = CellRange(region.top, region.left, region.bottom, region.right + 1);
        grew = true;
        break;
      }
    }
    if (region.cellCount > 2000000) break;
  }
  return region;
}

/// Whether the first row of a range looks like headers (text over numbers),
/// like Excel's guess.
bool guessHeaders(SheetModel sheet, CellRange range) {
  if (range.rowCount < 2) return false;
  var textTop = 0, numberBelow = 0;
  for (var c = range.left; c <= range.right; c++) {
    final top = sheet.value(range.top, c);
    final below = sheet.value(range.top + 1, c);
    if (top.isNotEmpty && parseNumber(top) == null) textTop++;
    if (below.isEmpty || parseNumber(below) != null) numberBelow++;
    if (top.isNotEmpty && below.isNotEmpty && parseNumber(top) == null && parseNumber(below) == null) {
      // Both text: headers if the top cell is bold.
      if (sheet.style(range.top, c)?['bold'] == true) numberBelow++;
    }
  }
  return textTop == range.columnCount && numberBelow > 0;
}

int _compareCells(String a, String b, bool ascending) {
  // Blanks always last, numbers before text, text case-insensitive.
  if (a.isEmpty && b.isEmpty) return 0;
  if (a.isEmpty) return 1;
  if (b.isEmpty) return -1;
  final na = parseNumber(a), nb = parseNumber(b);
  int c;
  if (na != null && nb != null) {
    c = na.compareTo(nb);
  } else if (na != null) {
    c = -1;
  } else if (nb != null) {
    c = 1;
  } else {
    c = a.toLowerCase().compareTo(b.toLowerCase());
  }
  return ascending ? c : -c;
}

/// Sorts the rows of [range] by [keys] (column index, ascending). With
/// [hasHeader] the first row stays. Moves values, formulas (relative
/// references follow, like Excel), formats, notes and links in the range.
void sortRange(WorkbookModel book, int sheetIndex, CellRange range, List<(int, bool)> keys, {bool hasHeader = false}) {
  final sheet = book.sheets[sheetIndex];
  final top = hasHeader ? range.top + 1 : range.top;
  if (top >= range.bottom || keys.isEmpty) return;
  final order = [for (var r = top; r <= range.bottom; r++) r];
  order.sort((x, y) {
    for (final (col, asc) in keys) {
      final c = _compareCells(sheet.value(x, col), sheet.value(y, col), asc);
      if (c != 0) return c;
    }
    return x.compareTo(y);
  });
  _permuteRows(book, sheet, range, top, order);
}

/// Places row order[i] at row top + i inside the columns of [range].
void _permuteRows(WorkbookModel book, SheetModel sheet, CellRange range, int top, List<int> order) {
  final snapshot = <int, Map<String, Object?>>{};
  for (final r in order) {
    for (var c = range.left; c <= range.right; c++) {
      final key = cellName(r, c);
      snapshot[r * 20000 + c] = {
        'v': sheet.value(r, c),
        'f': sheet.formulas[key],
        's': sheet.styleIds[key],
        'l': sheet.links[key],
        'n': sheet.notes[key],
        'sst': sheet.sst[key],
        't': sheet.textCells.contains(key),
      };
    }
  }
  for (var i = 0; i < order.length; i++) {
    final from = order[i];
    final to = top + i;
    for (var c = range.left; c <= range.right; c++) {
      final data = snapshot[from * 20000 + c]!;
      final key = cellName(to, c);
      sheet.setValue(to, c, data['v'] as String);
      final f = data['f'] as String?;
      if (f == null) {
        sheet.formulas.remove(key);
      } else {
        sheet.formulas[key] = from == to ? f : shiftFormula(f, to - from, 0);
      }
      book.setStyleId(sheet, to, c, data['s'] as int?);
      final l = data['l'] as String?;
      l == null ? sheet.links.remove(key) : sheet.links[key] = l;
      final n = data['n'] as NoteModel?;
      n == null ? sheet.notes.remove(key) : sheet.notes[key] = n;
      final sst = data['sst'] as int?;
      sst == null ? sheet.sst.remove(key) : sheet.sst[key] = sst;
      data['t'] == true ? sheet.textCells.add(key) : sheet.textCells.remove(key);
    }
  }
  sheet.touch();
}

// ===========================================================================
// AutoFilter
// ===========================================================================

/// Distinct display values of a filter column (and whether blanks exist).
(List<String>, bool) filterValues(SheetModel sheet, AutoFilterModel filter, int offset) {
  final c = filter.range.left + offset;
  final seen = <String>{};
  var blanks = false;
  for (var r = filter.range.top + 1; r <= filter.range.bottom; r++) {
    final text = cellDisplayText(sheet, r, c);
    if (text.isEmpty) {
      blanks = true;
    } else {
      seen.add(text);
    }
  }
  final list = seen.toList()..sort((a, b) => _compareCells(a, b, true));
  return (list, blanks);
}

bool _wildMatch(String pattern, String text) {
  final p = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final ch = pattern[i];
    if (ch == '~' && i + 1 < pattern.length) {
      p.write(RegExp.escape(pattern[++i]));
    } else if (ch == '*') {
      p.write('.*');
    } else if (ch == '?') {
      p.write('.');
    } else {
      p.write(RegExp.escape(ch));
    }
  }
  p.write(r'$');
  return RegExp(p.toString(), caseSensitive: false, dotAll: true).hasMatch(text);
}

bool _customTest(String op, String target, String text, double? number) {
  final tn = parseNumber(target);
  if (op == 'equal' || op == 'notEqual') {
    bool eq;
    if (target.isEmpty) {
      eq = text.isEmpty;
    } else if (tn != null && number != null) {
      eq = tn == number;
    } else {
      eq = _wildMatch(target, text);
    }
    return op == 'equal' ? eq : !eq;
  }
  int cmp;
  if (tn != null && number != null) {
    cmp = number.compareTo(tn);
  } else {
    if (text.isEmpty) return false;
    cmp = text.toLowerCase().compareTo(target.toLowerCase());
  }
  switch (op) {
    case 'greaterThan':
      return cmp > 0;
    case 'greaterThanOrEqual':
      return cmp >= 0;
    case 'lessThan':
      return cmp < 0;
    case 'lessThanOrEqual':
      return cmp <= 0;
  }
  return true;
}

/// Hides the rows of the filter range that fail its conditions (and shows
/// the others). Returns how many rows are shown.
int applyAutoFilter(SheetModel sheet) {
  final filter = sheet.autoFilter;
  if (filter == null) return 0;
  final range = filter.range;
  for (var r = range.top + 1; r <= range.bottom; r++) {
    sheet.hiddenRows.remove(r);
  }
  // Top 10 thresholds per column.
  final thresholds = <int, double>{};
  filter.columns.forEach((offset, spec) {
    final top = spec.top;
    if (top == null) return;
    final c = range.left + offset;
    final nums = <double>[
      for (var r = range.top + 1; r <= range.bottom; r++)
        if (parseNumber(sheet.value(r, c)) case final n?) n,
    ]..sort();
    if (nums.isEmpty) return;
    final (isTop, percent, val) = top;
    var k = percent ? (nums.length * val / 100).ceil() : val.round();
    k = k.clamp(1, nums.length);
    thresholds[offset] = isTop ? nums[nums.length - k] : nums[k - 1];
  });
  var shown = 0;
  for (var r = range.top + 1; r <= range.bottom; r++) {
    var visible = true;
    for (final e in filter.columns.entries) {
      final spec = e.value;
      if (!spec.isActive) continue;
      final c = range.left + e.key;
      final text = cellDisplayText(sheet, r, c);
      final number = parseNumber(sheet.value(r, c));
      bool ok;
      if (spec.top != null) {
        final t = thresholds[e.key];
        ok = number != null && t != null && (spec.top!.$1 ? number >= t : number <= t);
      } else if (spec.custom.isNotEmpty) {
        final results = [for (final (op, val) in spec.custom) _customTest(op, val, text, number)];
        ok = spec.and ? results.every((x) => x) : results.any((x) => x);
      } else {
        ok = text.isEmpty ? spec.blanks : spec.values!.contains(text);
      }
      if (!ok) {
        visible = false;
        break;
      }
    }
    if (visible) {
      shown++;
    } else {
      sheet.hiddenRows.add(r);
    }
  }
  return shown;
}

/// Turns AutoFilter off: removes it and shows its hidden rows.
void removeAutoFilter(SheetModel sheet) {
  final filter = sheet.autoFilter;
  if (filter == null) return;
  for (var r = filter.range.top + 1; r <= filter.range.bottom; r++) {
    sheet.hiddenRows.remove(r);
  }
  sheet.autoFilter = null;
}

// ===========================================================================
// Fill (fill handle, Fill Down/Right/Series)
// ===========================================================================

const _monthsShort = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const _monthsLong = [
  'january', 'february', 'march', 'april', 'may', 'june', //
  'july', 'august', 'september', 'october', 'november', 'december',
];
const _daysShort = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
const _daysLong = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

String _matchCase(String model, String word) {
  if (model.toUpperCase() == model) return word.toUpperCase();
  if (model[0].toUpperCase() == model[0]) return word[0].toUpperCase() + word.substring(1);
  return word;
}

(List<String>, int)? _listItem(String text) {
  final lower = text.trim().toLowerCase();
  for (final list in [_monthsLong, _monthsShort, _daysLong, _daysShort]) {
    final i = list.indexOf(lower);
    if (i >= 0) return (list, i);
  }
  return null;
}

bool _isDateFormat(String? code) {
  if (code == null) return false;
  final c = code.toLowerCase().replaceAll(RegExp(r'"[^"]*"|\[[^\]]*\]'), '');
  return RegExp(r'[yd]').hasMatch(c) || (c.contains('m') && !c.contains('0') && !c.contains('#'));
}

/// The series values for one line of cells: [seeds] are the source inputs
/// (formulas included), [count] how many to produce after them (or before
/// when [backward]). [seedOffsets] places each seed; formulas shift by the
/// distance to the target.
List<String> _extend(List<String> seeds, int count, bool backward, {String? formatCode}) {
  final out = <String>[];
  if (seeds.isEmpty) return out;
  final allNumbers = seeds.every((s) => !s.startsWith('=') && parseNumber(s) != null);
  if (allNumbers && (seeds.length > 1 || _isDateFormat(formatCode))) {
    final nums = [for (final s in seeds) parseNumber(s)!];
    double step;
    double base;
    if (nums.length == 1) {
      step = 1;
    } else {
      // Least-squares line like Excel's linear trend.
      final n = nums.length;
      final mx = (n - 1) / 2;
      final my = nums.reduce((a, b) => a + b) / n;
      var sxy = 0.0, sxx = 0.0;
      for (var i = 0; i < n; i++) {
        sxy += (i - mx) * (nums[i] - my);
        sxx += (i - mx) * (i - mx);
      }
      step = sxx == 0 ? 0 : sxy / sxx;
    }
    // Monthly date steps (same day of month) stay monthly.
    if (nums.length >= 2 && _isDateFormat(formatCode)) {
      final d0 = serialToDate(nums[0]), d1 = serialToDate(nums[1]);
      final months = (d1.year - d0.year) * 12 + d1.month - d0.month;
      if (d0.day == d1.day && months != 0) {
        for (var k = 1; k <= count; k++) {
          final from = backward ? d0 : serialToDate(nums.last);
          final m = backward ? -months * k : months * k;
          final d = DateTime.utc(from.year, from.month + m, 1);
          final last = DateTime.utc(d.year, d.month + 1, 0).day;
          out.add(formatNumber(dateToSerial(DateTime.utc(d.year, d.month, math.min(from.day, last)))));
        }
        return out;
      }
    }
    if (nums.length == 1) {
      base = nums[0];
    } else {
      final n = nums.length;
      final my = nums.reduce((a, b) => a + b) / n;
      base = my - step * (n - 1) / 2; // value at index 0 on the fitted line
    }
    for (var k = 1; k <= count; k++) {
      final index = backward ? -k : seeds.length - 1 + k;
      final v = nums.length == 1 ? nums[0] + step * (backward ? -k : k) : base + step * index;
      out.add(formatNumber(double.parse(v.toStringAsPrecision(15))));
    }
    return out;
  }
  // Text with a trailing number: "Item 1" → "Item 2".
  final numbered = [for (final s in seeds) RegExp(r'^(.*?)(\d+)(\D*)$').firstMatch(s)];
  if (!seeds.any((s) => s.startsWith('=')) && numbered.every((m) => m != null) && !allNumbers) {
    final prefix = numbered.first!.group(1)!;
    final suffix = numbered.first!.group(3)!;
    if (numbered.every((m) => m!.group(1) == prefix && m.group(3) == suffix)) {
      final values = [for (final m in numbered) int.parse(m!.group(2)!)];
      final step = values.length > 1 ? values[1] - values[0] : 1;
      final width = numbered.first!.group(2)!.length;
      for (var k = 1; k <= count; k++) {
        var v = backward ? values.first - step * k : values.last + step * k;
        if (v < 0) v = -v;
        final digits = numbered.first!.group(2)!.startsWith('0') ? v.toString().padLeft(width, '0') : '$v';
        out.add('$prefix$digits$suffix');
      }
      return out;
    }
  }
  // Month / day names.
  final items = [for (final s in seeds) _listItem(s)];
  if (items.every((i) => i != null) && items.every((i) => identical(i!.$1, items.first!.$1))) {
    final list = items.first!.$1;
    final step = items.length > 1 ? items[1]!.$2 - items[0]!.$2 : 1;
    for (var k = 1; k <= count; k++) {
      final i = backward ? items.first!.$2 - step * k : items.last!.$2 + step * k;
      final word = list[((i % list.length) + list.length) % list.length];
      out.add(_matchCase(seeds.first.trim(), word));
    }
    return out;
  }
  // Copy cyclically (formulas are shifted by the caller).
  for (var k = 1; k <= count; k++) {
    final i = backward ? (seeds.length - (k % seeds.length)) % seeds.length : (k - 1) % seeds.length;
    out.add(seeds[i]);
  }
  return out;
}

/// Fills from [source] into [target] (target contains source and extends it
/// in one direction), like dragging Excel's fill handle. With [copyOnly]
/// values are copied instead of extended (Fill Down/Right, Ctrl+D).
void fillRange(WorkbookModel book, int sheetIndex, CellRange source, CellRange target, {bool copyOnly = false, bool formatsOnly = false, bool valuesOnly = false}) {
  final sheet = book.sheets[sheetIndex];
  final down = target.bottom > source.bottom;
  final up = target.top < source.top;
  final right = target.right > source.right;
  final vertical = down || up;
  final backward = up || (!vertical && target.left < source.left);
  if (!vertical && !right && !backward) return;
  final inputs = <(int, int), String>{};
  final styleTargets = <(int, int, int?)>[];
  final lines = vertical ? [for (var c = source.left; c <= source.right; c++) c] : [for (var r = source.top; r <= source.bottom; r++) r];
  for (final line in lines) {
    final seedCells = vertical
        ? [for (var r = source.top; r <= source.bottom; r++) (r, line)]
        : [for (var c = source.left; c <= source.right; c++) (line, c)];
    final seeds = [for (final (r, c) in seedCells) sheet.input(r, c)];
    final count = vertical
        ? (down ? target.bottom - source.bottom : source.top - target.top)
        : (right ? target.right - source.right : source.left - target.left);
    final code = sheet.styles[cellName(seedCells.first.$1, seedCells.first.$2)]?['formatCode'] as String?;
    final values = copyOnly
        ? [for (var k = 1; k <= count; k++) seeds[backward ? (seeds.length - (k % seeds.length)) % seeds.length : (k - 1) % seeds.length]]
        : _extend(seeds, count, backward, formatCode: code);
    for (var k = 1; k <= count; k++) {
      final seedIndex = backward ? (seeds.length - (k % seeds.length)) % seeds.length : (k - 1) % seeds.length;
      final (sr, sc) = seedCells[seedIndex];
      final (tr, tc) = vertical
          ? (down ? source.bottom + k : source.top - k, line)
          : (line, right ? source.right + k : source.left - k);
      if (!formatsOnly) {
        var value = values[k - 1];
        if (value.startsWith('=')) value = shiftFormula(sheet.input(sr, sc), tr - sr, tc - sc);
        inputs[(tr, tc)] = value;
      }
      if (!valuesOnly) styleTargets.add((tr, tc, sheet.styleIds[cellName(sr, sc)]));
    }
  }
  for (final (r, c, xf) in styleTargets) {
    book.setStyleId(sheet, r, c, xf);
  }
  if (inputs.isNotEmpty) book.setCells(sheetIndex, inputs, interpret: false);
}

/// Fill > Series: linear or growth series with a step and optional stop.
void fillSeries(WorkbookModel book, int sheetIndex, CellRange range, {required bool columns, required double step, double? stop, bool growth = false, String dateUnit = ''}) {
  final sheet = book.sheets[sheetIndex];
  final inputs = <(int, int), String>{};
  final lines = columns ? [for (var c = range.left; c <= range.right; c++) c] : [for (var r = range.top; r <= range.bottom; r++) r];
  for (final line in lines) {
    final (r0, c0) = columns ? (range.top, line) : (line, range.left);
    final start = parseNumber(sheet.value(r0, c0));
    if (start == null) continue;
    final length = columns ? range.rowCount : range.columnCount;
    var v = start;
    for (var k = 1; k < length; k++) {
      if (dateUnit.isNotEmpty) {
        final d = serialToDate(start);
        final n = (step * k).round();
        DateTime next;
        switch (dateUnit) {
          case 'month':
            next = DateTime.utc(d.year, d.month + n, d.day);
          case 'year':
            next = DateTime.utc(d.year + n, d.month, d.day);
          case 'weekday':
            var x = d;
            var left = n;
            while (left > 0) {
              x = x.add(const Duration(days: 1));
              if (x.weekday <= 5) left--;
            }
            next = x;
          default:
            next = d.add(Duration(days: n));
        }
        v = dateToSerial(next);
      } else {
        v = growth ? v * step : v + step;
      }
      if (stop != null && (step >= 0 ? v > stop : v < stop)) break;
      final (r, c) = columns ? (range.top + k, line) : (line, range.left + k);
      inputs[(r, c)] = formatNumber(double.parse(v.toStringAsPrecision(15)));
    }
  }
  if (inputs.isNotEmpty) book.setCells(sheetIndex, inputs, interpret: false);
}

// ===========================================================================
// Clipboard
// ===========================================================================

/// A copied block of cells.
class ClipBlock {
  ClipBlock(this.sheet, this.range, this.inputs, this.styles, this.notes, this.links, this.cut);

  final int sheet;
  final CellRange range;
  final List<List<String>> inputs;
  final List<List<int?>> styles;
  final Map<(int, int), NoteModel> notes;
  final Map<(int, int), String> links;
  final bool cut;

  String get plainText => inputs.map((row) => row.join('\t')).join('\n');
}

ClipBlock copyBlock(SheetModel sheet, int sheetIndex, CellRange range, {bool cut = false}) {
  final inputs = <List<String>>[];
  final styles = <List<int?>>[];
  final notes = <(int, int), NoteModel>{};
  final links = <(int, int), String>{};
  for (var r = range.top; r <= range.bottom; r++) {
    inputs.add([for (var c = range.left; c <= range.right; c++) sheet.input(r, c)]);
    styles.add([for (var c = range.left; c <= range.right; c++) sheet.styleIds[cellName(r, c)]]);
    for (var c = range.left; c <= range.right; c++) {
      final n = sheet.note(r, c);
      if (n != null) notes[(r - range.top, c - range.left)] = n.clone();
      final l = sheet.link(r, c);
      if (l != null) links[(r - range.top, c - range.left)] = l;
    }
  }
  return ClipBlock(sheetIndex, range, inputs, styles, notes, links, cut);
}

/// Pastes a block at [row]/[column]. [what]: all, values, formulas,
/// formats, noborders (all except borders is treated as all), comments.
/// Returns the pasted range.
CellRange pasteBlock(WorkbookModel book, int sheetIndex, ClipBlock clip, int row, int column,
    {String what = 'all', bool transpose = false, bool skipBlanks = false}) {
  final sheet = book.sheets[sheetIndex];
  final h = clip.inputs.length, w = clip.inputs.isEmpty ? 0 : clip.inputs.first.length;
  final rows = transpose ? w : h, cols = transpose ? h : w;
  final inputs = <(int, int), String>{};
  final source = clip.sheet < book.sheets.length ? book.sheets[clip.sheet] : null;
  for (var i = 0; i < h; i++) {
    for (var j = 0; j < w; j++) {
      final tr = row + (transpose ? j : i);
      final tc = column + (transpose ? i : j);
      final input = clip.inputs[i][j];
      if (skipBlanks && input.isEmpty) continue;
      if (what == 'all' || what == 'formulas' || what == 'values') {
        var value = input;
        if (value.startsWith('=')) {
          if (what == 'values') {
            value = source?.value(clip.range.top + i, clip.range.left + j) ?? '';
          } else if (!clip.cut) {
            value = shiftFormula(value, tr - (clip.range.top + i), tc - (clip.range.left + j));
          }
        }
        inputs[(tr, tc)] = value;
      }
      if (what == 'all' || what == 'formats') book.setStyleId(sheet, tr, tc, clip.styles[i][j]);
      final key = cellName(tr, tc);
      if (what == 'all' || what == 'comments') {
        final n = clip.notes[(i, j)];
        if (n != null) sheet.notes[key] = n.clone();
      }
      if (what == 'all') {
        final l = clip.links[(i, j)];
        if (l != null) sheet.links[key] = l;
      }
    }
  }
  if (clip.cut && source != null) {
    // Clear what was cut (cells not overwritten by the paste).
    final cleared = <(int, int), String>{};
    for (var i = 0; i < h; i++) {
      for (var j = 0; j < w; j++) {
        final r = clip.range.top + i, c = clip.range.left + j;
        if (clip.sheet == sheetIndex && inputs.containsKey((r, c))) continue;
        cleared[(r, c)] = '';
        final key = cellName(r, c);
        source.notes.remove(key);
        source.links.remove(key);
        if (!(clip.sheet == sheetIndex && r >= row && r < row + rows && c >= column && c < column + cols)) {
          book.setStyleId(source, r, c, null);
        }
      }
    }
    if (cleared.isNotEmpty) book.setCells(clip.sheet, cleared, interpret: false);
  }
  if (inputs.isNotEmpty) book.setCells(sheetIndex, inputs, interpret: false);
  return CellRange(row, column, row + rows - 1, column + cols - 1);
}

// ===========================================================================
// Find & Replace
// ===========================================================================

class FindOptions {
  const FindOptions({this.workbook = false, this.formulas = true, this.matchCase = false, this.entireCell = false, this.byRows = true});
  final bool workbook;
  final bool formulas;
  final bool matchCase;
  final bool entireCell;
  final bool byRows;
}

bool _matches(String text, String query, FindOptions o) {
  if (query.isEmpty) return false;
  final hasWild = query.contains('*') || query.contains('?');
  if (o.entireCell) {
    return hasWild ? _wildMatchCase(query, text, o.matchCase) : (o.matchCase ? text == query : text.toLowerCase() == query.toLowerCase());
  }
  if (hasWild) return _wildMatchCase('*$query*', text, o.matchCase);
  return o.matchCase ? text.contains(query) : text.toLowerCase().contains(query.toLowerCase());
}

bool _wildMatchCase(String pattern, String text, bool matchCase) {
  final p = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final ch = pattern[i];
    if (ch == '~' && i + 1 < pattern.length) {
      p.write(RegExp.escape(pattern[++i]));
    } else if (ch == '*') {
      p.write('.*');
    } else if (ch == '?') {
      p.write('.');
    } else {
      p.write(RegExp.escape(ch));
    }
  }
  p.write(r'$');
  return RegExp(p.toString(), caseSensitive: matchCase, dotAll: true).hasMatch(text);
}

/// Every cell matching [query]: (sheet, row, column), in search order.
List<(int, int, int)> findAllCells(WorkbookModel book, int currentSheet, String query, FindOptions o) {
  final out = <(int, int, int)>[];
  final sheets = o.workbook ? [for (var i = 0; i < book.sheets.length; i++) i] : [currentSheet];
  for (final s in sheets) {
    final sheet = book.sheets[s];
    final cells = <(int, int)>[];
    for (var r = 0; r < sheet.rows.length; r++) {
      for (var c = 0; c < sheet.rows[r].length; c++) {
        cells.add((r, c));
      }
    }
    for (final key in sheet.formulas.keys) {
      final p = parseCellName(key);
      if (p != null && !(p.$1 < sheet.rows.length && p.$2 < sheet.rows[p.$1].length)) cells.add(p);
    }
    cells.sort((a, b) => o.byRows ? (a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2) : (a.$2 != b.$2 ? a.$2 - b.$2 : a.$1 - b.$1));
    for (final (r, c) in cells) {
      final text = o.formulas ? sheet.input(r, c) : cellDisplayText(sheet, r, c);
      if (_matches(text, query, o)) out.add((s, r, c));
    }
  }
  return out;
}

/// The new input of a cell after replacing, or null when it does not match.
String? replaceInCell(String input, String query, String replacement, FindOptions o) {
  if (!_matches(input, query, o)) return null;
  if (o.entireCell) return replacement;
  final hasWild = query.contains('*') || query.contains('?');
  if (hasWild) {
    final p = StringBuffer();
    for (var i = 0; i < query.length; i++) {
      final ch = query[i];
      if (ch == '~' && i + 1 < query.length) {
        p.write(RegExp.escape(query[++i]));
      } else if (ch == '*') {
        p.write('.*?');
      } else if (ch == '?') {
        p.write('.');
      } else {
        p.write(RegExp.escape(ch));
      }
    }
    return input.replaceAll(RegExp(p.toString(), caseSensitive: o.matchCase), replacement);
  }
  return input.replaceAll(RegExp(RegExp.escape(query), caseSensitive: o.matchCase), replacement);
}

// ===========================================================================
// Data tools
// ===========================================================================

/// Removes rows of [range] that repeat earlier rows in [columns]; cells
/// below move up inside the range. Returns how many rows were removed.
int removeDuplicates(WorkbookModel book, int sheetIndex, CellRange range, List<int> columns, {bool hasHeader = true}) {
  final sheet = book.sheets[sheetIndex];
  final top = hasHeader ? range.top + 1 : range.top;
  final seen = <String>{};
  final keep = <int>[];
  for (var r = top; r <= range.bottom; r++) {
    final key = columns.map((c) => sheet.value(r, c).toLowerCase()).join('\u0001');
    if (seen.add(key)) keep.add(r);
  }
  final removed = range.bottom - top + 1 - keep.length;
  if (removed == 0) return 0;
  final order = [...keep, for (var r = top; r <= range.bottom; r++) if (!keep.contains(r)) r];
  _permuteRows(book, sheet, range, top, order);
  final clear = <(int, int), String>{};
  for (var r = top + keep.length; r <= range.bottom; r++) {
    for (var c = range.left; c <= range.right; c++) {
      clear[(r, c)] = '';
      book.setStyleId(sheet, r, c, null);
    }
  }
  book.setCells(sheetIndex, clear, interpret: false);
  return removed;
}

/// Splits the text of one column into the columns to its right.
int textToColumns(WorkbookModel book, int sheetIndex, CellRange range, String delimiter, {bool treatConsecutive = false}) {
  final sheet = book.sheets[sheetIndex];
  final inputs = <(int, int), String>{};
  var maxParts = 0;
  for (var r = range.top; r <= range.bottom; r++) {
    final text = sheet.value(r, range.left);
    if (text.isEmpty) continue;
    var parts = text.split(delimiter);
    if (treatConsecutive) parts = parts.where((p) => p.isNotEmpty).toList();
    maxParts = math.max(maxParts, parts.length);
    for (var k = 0; k < parts.length; k++) {
      inputs[(r, range.left + k)] = parts[k].trim();
    }
  }
  if (inputs.isNotEmpty) book.setCells(sheetIndex, inputs);
  return maxParts;
}

// ===========================================================================
// Sheets
// ===========================================================================

bool validSheetName(WorkbookModel book, String name, {int? except}) {
  final t = name.trim();
  if (t.isEmpty || t.length > 31 || RegExp(r"[\\/?*\[\]:]").hasMatch(t) || t.startsWith("'") || t.endsWith("'")) return false;
  for (var i = 0; i < book.sheets.length; i++) {
    if (i != except && book.sheets[i].name.toLowerCase() == t.toLowerCase()) return false;
  }
  return true;
}

String nextSheetName(WorkbookModel book, [String stem = 'Sheet']) {
  var n = book.sheets.length + 1;
  while (book.sheetIndex('$stem$n') >= 0) {
    n++;
  }
  return '$stem$n';
}

/// Adds an empty sheet at [index] (default: after the last). Returns it.
int addSheet(WorkbookModel book, {String? name, int? index}) {
  final sheet = SheetModel.empty(name ?? nextSheetName(book));
  final at = (index ?? book.sheets.length).clamp(0, book.sheets.length);
  _remapLocalNames(book, (i) => i >= at ? i + 1 : i);
  book.sheets.insert(at, sheet);
  return at;
}

void _remapLocalNames(WorkbookModel book, int? Function(int) map) {
  book.definedNames.removeWhere((d) => d.localSheet != null && map(d.localSheet!) == null);
  for (final d in book.definedNames) {
    if (d.localSheet != null) d.localSheet = map(d.localSheet!);
  }
}

void _rewriteAllFormulas(WorkbookModel book, String Function(String) f) {
  for (final s in book.sheets) {
    s.formulas = s.formulas.map((k, v) => MapEntry(k, f(v)));
    for (final rule in s.cfRules) {
      rule.formulas = [for (final x in rule.formulas) f(x)];
    }
    for (final rule in s.validations) {
      if (rule.formula1.isNotEmpty && !rule.formula1.startsWith('"')) rule.formula1 = f(rule.formula1);
      if (rule.formula2.isNotEmpty) rule.formula2 = f(rule.formula2);
    }
    for (final o in s.objects) {
      o.seriesRefs = [for (final refs in o.seriesRefs) [for (final r in refs) r.isEmpty ? r : f(r)]];
    }
    s.links = s.links.map((k, v) => MapEntry(k, v.startsWith('#') ? '#${f(v.substring(1))}' : v));
  }
  for (final d in book.definedNames) {
    d.value = f(d.value);
  }
}

void deleteSheet(WorkbookModel book, int index) {
  if (book.sheets.length <= 1) return;
  final name = book.sheets[index].name;
  book.sheets.removeAt(index);
  _remapLocalNames(book, (i) => i == index ? null : (i > index ? i - 1 : i));
  _rewriteAllFormulas(book, (f) => renameSheetReferences(f, name, null));
  if (book.activeTab >= book.sheets.length) book.activeTab = book.sheets.length - 1;
}

void renameSheet(WorkbookModel book, int index, String newName) {
  final old = book.sheets[index].name;
  if (old == newName) return;
  book.sheets[index].name = newName;
  for (final s in book.sheets) {
    for (final o in s.objects) {
      if (o.dataSheet == old) o.dataSheet = newName;
    }
  }
  _rewriteAllFormulas(book, (f) => renameSheetReferences(f, old, newName));
}

void moveSheet(WorkbookModel book, int from, int to) {
  if (from == to) return;
  final sheet = book.sheets.removeAt(from);
  book.sheets.insert(to, sheet);
  _remapLocalNames(book, (i) {
    if (i == from) return to;
    if (from < to && i > from && i <= to) return i - 1;
    if (from > to && i >= to && i < from) return i + 1;
    return i;
  });
}

/// Copies a sheet to [to]; returns its index.
int copySheet(WorkbookModel book, int index, int to) {
  final copy = book.sheets[index].clone();
  var n = 2;
  final base = book.sheets[index].name;
  while (book.sheetIndex('$base ($n)') >= 0) {
    n++;
  }
  copy
    ..name = '${base.length > 25 ? base.substring(0, 25) : base} ($n)'
    ..path = ''
    ..relId = ''
    ..sheetId = 0
    ..drawingPath = ''
    ..commentsPath = ''
    ..vmlPath = ''
    ..relsXml = ''
    ..raw.remove('tableParts')
    ..raw.remove('legacyDrawingHF')
    ..objects.removeWhere((o) => o.rawXml != null && o.kind != 'picture' && o.kind != 'textbox' && o.kind != 'chart');
  for (final o in copy.objects) {
    o.rawXml = null; // written as new parts
    o.rawRels.clear();
  }
  // Copied tables get their own part, id and name (Table1 → Table1_2).
  for (final t in copy.tables) {
    t
      ..path = ''
      ..id = 0
      ..extraAttrs = t.extraAttrs.replaceAll(RegExp(r'\s*\bxr:uid="[^"]*"'), '');
    var n = 2;
    while (book.sheets.any((s) => s.tables.any((o) => o.name.toLowerCase() == '${t.name}_$n'.toLowerCase())) ||
        copy.tables.any((o) => o != t && o.name.toLowerCase() == '${t.name}_$n'.toLowerCase())) {
      n++;
    }
    t.name = '${t.name}_$n';
    t.displayName = t.name;
    if (book.definedNames.any((d) => d.name.toLowerCase() == t.name.toLowerCase())) t.name = t.displayName = uniqueTableName(book);
  }
  final locals = [for (final d in book.definedNames) if (d.localSheet == index) d.clone()];
  final at = to.clamp(0, book.sheets.length);
  _remapLocalNames(book, (i) => i >= at ? i + 1 : i);
  book.sheets.insert(at, copy);
  for (final d in locals) {
    d.localSheet = at;
    book.definedNames.add(d);
  }
  return at;
}

// ===========================================================================
// Conditional formatting evaluation
// ===========================================================================

/// What conditional formatting changes on one cell.
class CfOverlay {
  String? fill;
  String? color;
  bool? bold;
  bool? italic;
  bool? strike;
  String? borderColor;

  /// Data bar: fraction 0..1 of the cell width and its color.
  double? bar;
  String? barColor;
}

String _mix(String a, String b, double t) {
  final x = int.parse(a, radix: 16), y = int.parse(b, radix: 16);
  int ch(int v, int shift) => (v >> shift) & 255;
  String two(double v) => v.round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  final r = ch(x, 16) + (ch(y, 16) - ch(x, 16)) * t;
  final g = ch(x, 8) + (ch(y, 8) - ch(x, 8)) * t;
  final bl = ch(x, 0) + (ch(y, 0) - ch(x, 0)) * t;
  return '${two(r)}${two(g)}${two(bl)}'.toUpperCase();
}

/// Computes the conditional formatting of a sheet: cell key → overlay.
Map<String, CfOverlay> computeConditionalFormats(WorkbookModel book, int sheetIndex) {
  final sheet = book.sheets[sheetIndex];
  final out = <String, CfOverlay>{};
  final stopped = <String>{};
  final usedRows = sheet.usedRows, usedCols = sheet.usedColumns;
  final rules = List.of(sheet.cfRules)..sort((a, b) => a.priority.compareTo(b.priority));
  for (final rule in rules) {
    if (rule.raw != null && rule.type != 'iconSet') {
      // Unknown types are kept in the file but not drawn.
    }
    final cells = <(int, int)>[];
    for (final r in rule.ranges) {
      for (var row = r.top; row <= math.min(r.bottom, usedRows + 1); row++) {
        for (var col = r.left; col <= math.min(r.right, usedCols + 1); col++) {
          cells.add((row, col));
        }
      }
    }
    if (cells.isEmpty) continue;
    final numbers = <double>[for (final (r, c) in cells) if (parseNumber(sheet.value(r, c)) case final n?) n];
    final dxf = book.styles.renderDxf(rule.dxfId);
    double cfvoValue((String, String?) cfvo, double min, double max) {
      final (type, val) = cfvo;
      final v = double.tryParse(val ?? '') ?? 0;
      switch (type) {
        case 'min':
          return min;
        case 'max':
          return max;
        case 'percent':
          return min + (max - min) * v / 100;
        case 'percentile':
          if (numbers.isEmpty) return min;
          final sorted = List.of(numbers)..sort();
          final idx = ((sorted.length - 1) * v / 100);
          final lo = sorted[idx.floor()], hi = sorted[idx.ceil()];
          return lo + (hi - lo) * (idx - idx.floor());
        case 'formula':
          final res = book.evaluateIn(sheetIndex, val ?? '0');
          return res is double ? res : 0;
        default:
          return v;
      }
    }

    final min = numbers.isEmpty ? 0.0 : numbers.reduce(math.min);
    final max = numbers.isEmpty ? 0.0 : numbers.reduce(math.max);
    final first = rule.ranges.first;
    Set<String>? dupes;
    if (rule.type == 'duplicateValues' || rule.type == 'uniqueValues') {
      final counts = <String, int>{};
      for (final (r, c) in cells) {
        final v = sheet.value(r, c).toLowerCase();
        if (v.isEmpty) continue;
        counts[v] = (counts[v] ?? 0) + 1;
      }
      dupes = {for (final e in counts.entries) if (e.value > 1) e.key};
    }
    double? threshold;
    if (rule.type == 'top10' && numbers.isNotEmpty) {
      final sorted = List.of(numbers)..sort();
      var k = rule.percent ? (sorted.length * (rule.rank ?? 10) / 100).floor() : (rule.rank ?? 10);
      k = k.clamp(1, sorted.length);
      threshold = rule.bottom ? sorted[k - 1] : sorted[sorted.length - k];
    }
    final average = numbers.isEmpty ? 0.0 : numbers.reduce((a, b) => a + b) / numbers.length;

    for (final (r, c) in cells) {
      final key = cellName(r, c);
      if (stopped.contains(key)) continue;
      final value = sheet.value(r, c);
      final n = parseNumber(value);
      var hit = false;
      switch (rule.type) {
        case 'colorScale':
          if (n == null || rule.colors.length < 2 || rule.cfvos.length < 2) continue;
          final stops = [for (final v in rule.cfvos) cfvoValue(v, min, max)];
          String color;
          if (rule.colors.length >= 3 && stops.length >= 3) {
            if (n <= stops[1]) {
              final span = stops[1] - stops[0];
              color = _mix(rule.colors[0], rule.colors[1], span == 0 ? 0 : ((n - stops[0]) / span).clamp(0, 1).toDouble());
            } else {
              final span = stops[2] - stops[1];
              color = _mix(rule.colors[1], rule.colors[2], span == 0 ? 1 : ((n - stops[1]) / span).clamp(0, 1).toDouble());
            }
          } else {
            final span = stops[1] - stops[0];
            color = _mix(rule.colors[0], rule.colors[1], span == 0 ? 0 : ((n - stops[0]) / span).clamp(0, 1).toDouble());
          }
          (out[key] ??= CfOverlay()).fill ??= color;
          continue;
        case 'dataBar':
          if (n == null) continue;
          final lo = rule.cfvos.isNotEmpty ? cfvoValue(rule.cfvos[0], min, max) : min;
          final hi = rule.cfvos.length > 1 ? cfvoValue(rule.cfvos[1], min, max) : max;
          final span = hi - lo;
          final o = out[key] ??= CfOverlay();
          o.bar ??= span == 0 ? 1.0 : (0.1 + 0.9 * ((n - lo) / span).clamp(0, 1)).toDouble();
          o.barColor ??= rule.colors.isEmpty ? '638EC6' : rule.colors.first;
          continue;
        case 'cellIs':
          final f1 = rule.formulas.isEmpty ? null : _cfValue(book, sheetIndex, rule.formulas[0], r - first.top, c - first.left);
          final f2 = rule.formulas.length < 2 ? null : _cfValue(book, sheetIndex, rule.formulas[1], r - first.top, c - first.left);
          hit = _compareOp(rule.operator ?? 'equal', value, n, f1, f2);
        case 'containsText' || 'notContainsText' || 'beginsWith' || 'endsWith':
          final t = (rule.text ?? '').toLowerCase();
          final v = value.toLowerCase();
          hit = switch (rule.type) {
            'containsText' => v.contains(t),
            'notContainsText' => !v.contains(t),
            'beginsWith' => v.startsWith(t),
            _ => v.endsWith(t),
          };
        case 'containsBlanks':
          hit = value.trim().isEmpty;
        case 'notContainsBlanks':
          hit = value.trim().isNotEmpty;
        case 'containsErrors':
          hit = FormulaError.tryParse(value) != null;
        case 'notContainsErrors':
          hit = FormulaError.tryParse(value) == null;
        case 'duplicateValues':
          hit = value.isNotEmpty && dupes!.contains(value.toLowerCase());
        case 'uniqueValues':
          hit = value.isNotEmpty && !dupes!.contains(value.toLowerCase());
        case 'top10':
          hit = n != null && threshold != null && (rule.bottom ? n <= threshold : n >= threshold);
        case 'aboveAverage':
          hit = n != null && (rule.aboveAverage == false ? n < average : n > average);
        case 'expression':
          if (rule.formulas.isEmpty) continue;
          final f = shiftFormula('=${rule.formulas.first}', r - first.top, c - first.left);
          final res = book.evaluateIn(sheetIndex, f);
          hit = res == true || (res is double && res != 0);
        default:
          continue;
      }
      if (!hit) continue;
      final o = out[key] ??= CfOverlay();
      o.fill ??= dxf['fill'] as String?;
      o.color ??= dxf['color'] as String?;
      o.bold ??= dxf['bold'] as bool?;
      o.italic ??= dxf['italic'] as bool?;
      o.strike ??= dxf['strike'] as bool?;
      o.borderColor ??= dxf['borderColor'] as String?;
      if (rule.stopIfTrue) stopped.add(key);
    }
  }
  return out;
}

Object? _cfValue(WorkbookModel book, int sheet, String formula, int dr, int dc) {
  final n = parseNumber(formula);
  if (n != null) return n;
  if (formula.startsWith('"') && formula.endsWith('"') && formula.length >= 2) {
    return formula.substring(1, formula.length - 1).replaceAll('""', '"');
  }
  return book.evaluateIn(sheet, shiftFormula('=$formula', dr, dc));
}

bool _compareOp(String op, String text, double? n, Object? a, Object? b) {
  int cmp(Object? x) {
    if (x is double && n != null) return n.compareTo(x);
    final xs = x is double ? formatNumber(x) : (x?.toString() ?? '');
    if (x is double && n == null) return 1; // text sorts after numbers
    return text.toLowerCase().compareTo(xs.toLowerCase());
  }

  if (text.isEmpty && op != 'equal' && op != 'notEqual') {
    // Excel treats blanks as 0 for numeric comparisons.
    if (a is double) {
      final v = 0.0;
      switch (op) {
        case 'greaterThan':
          return v > a;
        case 'lessThan':
          return v < a;
        case 'greaterThanOrEqual':
          return v >= a;
        case 'lessThanOrEqual':
          return v <= a;
        case 'between':
          return b is double && v >= math.min(a, b) && v <= math.max(a, b);
        case 'notBetween':
          return b is double && (v < math.min(a, b) || v > math.max(a, b));
      }
    }
    return false;
  }
  switch (op) {
    case 'equal':
      return cmp(a) == 0;
    case 'notEqual':
      return cmp(a) != 0;
    case 'greaterThan':
      return cmp(a) > 0;
    case 'lessThan':
      return cmp(a) < 0;
    case 'greaterThanOrEqual':
      return cmp(a) >= 0;
    case 'lessThanOrEqual':
      return cmp(a) <= 0;
    case 'between' || 'notBetween':
      final lo = cmp(a), hi = cmp(b);
      // a may be larger than b like in Excel.
      final inside = (lo >= 0 && hi <= 0) || (lo <= 0 && hi >= 0);
      return op == 'between' ? inside : !inside;
  }
  return false;
}

// ===========================================================================
// Data validation
// ===========================================================================

/// The items of a list validation rule.
List<String> validationList(WorkbookModel book, int sheetIndex, DvRule rule) {
  final f = rule.formula1.trim();
  if (f.startsWith('"')) {
    final inner = f.substring(1, f.endsWith('"') && f.length > 1 ? f.length - 1 : f.length);
    return inner.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  }
  var ref = f.startsWith('=') ? f.substring(1) : f;
  final named = book.definedNameValue(ref, sheetIndex);
  if (named != null) ref = named;
  return resolveRefValues(book, ref, sheetIndex).where((s) => s.isNotEmpty).toList();
}

/// Checks typed input against the cell's validation rule; null when valid,
/// else the rule that failed.
DvRule? validateInput(WorkbookModel book, int sheetIndex, int row, int column, String input, {bool ignoreShowError = false}) {
  final sheet = book.sheets[sheetIndex];
  final rule = sheet.validationAt(row, column);
  if (rule == null || rule.type == 'any' || (!rule.showError && !ignoreShowError)) return null;
  final text = input.trim();
  if (text.isEmpty) return rule.allowBlank ? null : rule;
  if (text.startsWith('=')) return null;
  double? num(String f) {
    if (f.isEmpty) return null;
    final n = parseNumber(f);
    if (n != null) return n;
    final first = rule.ranges.first;
    final res = book.evaluateIn(sheetIndex, shiftFormula('=$f', row - first.top, column - first.left));
    return res is double ? res : null;
  }

  bool inRange(double v) {
    final a = num(rule.formula1), b = num(rule.formula2);
    if (a == null) return true;
    switch (rule.operator ?? 'between') {
      case 'between':
        return b == null || (v >= math.min(a, b) && v <= math.max(a, b));
      case 'notBetween':
        return b == null || v < math.min(a, b) || v > math.max(a, b);
      case 'equal':
        return v == a;
      case 'notEqual':
        return v != a;
      case 'greaterThan':
        return v > a;
      case 'lessThan':
        return v < a;
      case 'greaterThanOrEqual':
        return v >= a;
      case 'lessThanOrEqual':
        return v <= a;
    }
    return true;
  }

  final (stored, _, _) = WorkbookModel.interpretInput(text);
  final n = parseNumber(stored);
  switch (rule.type) {
    case 'list':
      final items = validationList(book, sheetIndex, rule);
      return items.any((i) => i.toLowerCase() == text.toLowerCase()) ? null : rule;
    case 'whole':
      return n != null && n == n.roundToDouble() && inRange(n) ? null : rule;
    case 'decimal' || 'date' || 'time':
      return n != null && inRange(n) ? null : rule;
    case 'textLength':
      return inRange(text.length.toDouble()) ? null : rule;
    case 'custom':
      final first = rule.ranges.first;
      final res = book.evaluateIn(sheetIndex, shiftFormula('=${rule.formula1}', row - first.top, column - first.left));
      return res == true ? null : rule;
  }
  return null;
}

/// `Sheet1!$A$1:$B$2` for [range] on [sheet].
String absoluteRef(WorkbookModel book, int sheet, CellRange range) => sheetRangeRef(book.sheets[sheet].name, range);


// ===========================================================================
// Circle Invalid Data
// ===========================================================================

/// Cells whose current value breaks their data validation rule (Excel's
/// Circle Invalid Data), within the used range. At most [limit] cells.
List<(int, int)> invalidCells(WorkbookModel book, int sheetIndex, {int limit = 255}) {
  final sheet = book.sheets[sheetIndex];
  final out = <(int, int)>[];
  final seen = <int>{};
  for (final rule in sheet.validations) {
    for (final r in rule.ranges) {
      final bottom = math.min(r.bottom, sheet.usedRows - 1);
      final right = math.min(r.right, sheet.usedColumns - 1);
      for (var row = r.top; row <= bottom; row++) {
        for (var c = r.left; c <= right; c++) {
          if (!seen.add(row * 20000 + c)) continue;
          final value = sheet.value(row, c);
          // Blank cells are only invalid when blanks are not allowed and
          // Excel would check them; it does not circle empty cells.
          if (value.isEmpty) continue;
          if (sheet.validationAt(row, c) != rule) continue;
          if (validateInput(book, sheetIndex, row, c, value, ignoreShowError: true) != null) {
            out.add((row, c));
            if (out.length >= limit) return out;
          }
        }
      }
    }
  }
  return out;
}

// ===========================================================================
// Conditional Formatting Rules Manager
// ===========================================================================

/// Renumbers rule priorities 1..n in list order (the manager's order).
void renumberCfPriorities(List<CfRule> rules) {
  for (var i = 0; i < rules.length; i++) {
    rules[i].priority = i + 1;
  }
}

/// The rules sorted by priority (stable).
List<CfRule> cfRulesByPriority(SheetModel sheet) {
  final indexed = [for (var i = 0; i < sheet.cfRules.length; i++) (i, sheet.cfRules[i])];
  indexed.sort((a, b) {
    final c = a.$2.priority.compareTo(b.$2.priority);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

String _cfOperatorText(String? op) => switch (op) {
      'greaterThan' => '>',
      'lessThan' => '<',
      'greaterThanOrEqual' => '>=',
      'lessThanOrEqual' => '<=',
      'equal' => '=',
      'notEqual' => '<>',
      'notBetween' => 'not between',
      _ => 'between',
    };

/// How the Rules Manager names a rule, like Excel.
String cfRuleDescription(CfRule rule) {
  String f(int i) => i < rule.formulas.length ? rule.formulas[i] : '';
  switch (rule.type) {
    case 'cellIs':
      final op = rule.operator ?? 'between';
      if (op == 'between' || op == 'notBetween') return 'Cell Value ${_cfOperatorText(op)} ${f(0)} and ${f(1)}';
      return 'Cell Value ${_cfOperatorText(op)} ${f(0)}';
    case 'containsText':
      return 'Cell Value contains "${rule.text ?? ''}"';
    case 'notContainsText':
      return 'Cell Value does not contain "${rule.text ?? ''}"';
    case 'beginsWith':
      return 'Cell Value begins with "${rule.text ?? ''}"';
    case 'endsWith':
      return 'Cell Value ends with "${rule.text ?? ''}"';
    case 'duplicateValues':
      return 'Duplicate Values';
    case 'uniqueValues':
      return 'Unique Values';
    case 'top10':
      return '${rule.bottom ? 'Bottom' : 'Top'} ${rule.rank ?? 10}${rule.percent ? '%' : ''}';
    case 'aboveAverage':
      return rule.aboveAverage == false ? 'Below Average' : 'Above Average';
    case 'expression':
      return 'Formula: =${f(0)}';
    case 'colorScale':
      return 'Graded Color Scale';
    case 'dataBar':
      return 'Data Bar';
    case 'iconSet':
      return 'Icon Set';
    case 'containsBlanks':
      return 'Blanks';
    case 'notContainsBlanks':
      return 'No Blanks';
    case 'containsErrors':
      return 'Errors';
    case 'notContainsErrors':
      return 'No Errors';
    case 'timePeriod':
      return 'Dates Occurring';
  }
  return rule.type;
}

/// Sets Stop If True on a rule, also in the kept XML of rules the app does
/// not model.
void setCfStopIfTrue(CfRule rule, bool on) {
  rule.stopIfTrue = on;
  final raw = rule.raw;
  if (raw == null) return;
  final open = RegExp(r'^<cfRule\b([^>]*?)(/?)>').firstMatch(raw);
  if (open == null) return;
  var attrs = open.group(1)!.replaceAll(RegExp(r'\s*\bstopIfTrue="[^"]*"'), '');
  if (on) attrs = '$attrs stopIfTrue="1"';
  rule.raw = raw.replaceRange(open.start, open.end, '<cfRule$attrs${open.group(2)}>');
}
