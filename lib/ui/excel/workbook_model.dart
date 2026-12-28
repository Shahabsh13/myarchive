import 'dart:typed_data';

import '../../services/formula_engine.dart';
import 'selection.dart';
import 'sheet_features.dart';
import 'styles_book.dart';

export 'sheet_features.dart';
export 'styles_book.dart' show StylesBook, CellBorderSide;

/// One cell change made through [WorkbookModel.setCells]. The workbook is
/// saved whole, so this only tells listeners what moved.
class CellChange {
  const CellChange({
    required this.sheet,
    required this.row,
    required this.column,
    required this.mode,
    this.value,
    this.cached,
  });

  final int sheet;
  final int row;
  final int column;

  /// `value` (typed input) or `cached` (a recalculated formula result).
  final String mode;
  final String? value;
  final String? cached;
}

/// In-memory copy of one worksheet: what the grid draws and edits, and
/// everything needed to write the sheet back to the file.
class SheetModel {
  SheetModel.empty(this.name);

  String name;

  /// Cell values by row and column: typed text, numbers as text, formula
  /// results.
  List<List<String>> rows = [];

  /// `A1` → `=SUM(B1:B3)`.
  Map<String, String> formulas = {};

  /// `A1` → index into the workbook's cell formats.
  Map<String, int> styleIds = {};

  /// `A1` → render map for the grid (bold, fill, borders, formatCode, ...),
  /// derived from [styleIds].
  Map<String, Map<String, dynamic>> styles = {};

  /// `A1` → hyperlink address (`#Sheet2!A1` for a place in the workbook).
  Map<String, String> links = {};

  /// `A1` → shared-string index of a cell not edited since it was read
  /// (keeps rich text).
  Map<String, int> sst = {};

  /// Cells that hold text even though it looks like a number.
  Set<String> textCells = {};

  /// `A1` → extra attributes of a special formula (`t="array" ref=...`).
  Map<String, String> fAttrs = {};

  /// `A1` → note.
  Map<String, NoteModel> notes = {};

  /// Excel character units by column.
  Map<int, double> colWidths = {};
  Set<int> hiddenCols = {};

  /// Column style index by column.
  Map<int, int> colStyles = {};

  /// `<col>` entries spanning very many columns, kept as attributes.
  List<String> wideCols = [];

  /// Points by row.
  Map<int, double> rowHeights = {};
  Set<int> hiddenRows = {};

  /// Other attributes of `<row>` (style, outline level, ...).
  Map<int, String> rowAttrs = {};

  double? defaultColWidth;
  double? defaultRowHeight;
  List<CellRange> merges = [];

  int freezeRows = 0;
  int freezeColumns = 0;
  bool rtl = false;
  bool showGridLines = true;
  bool showHeadings = true;
  int zoomScale = 100;
  String? tabColor;

  /// visible, hidden or veryHidden.
  String state = 'visible';

  AutoFilterModel? autoFilter;
  List<CfRule> cfRules = [];
  List<DvRule> validations = [];
  List<SheetObject> objects = [];

  /// Excel tables on this sheet.
  List<TableModel> tables = [];
  SheetProtectionModel protection = SheetProtectionModel();

  /// Worksheet elements the app does not model, by tag, written back as read.
  Map<String, String> raw = {};

  /// Attributes of the `<worksheet>` root (namespaces).
  String rootAttrs = '';

  /// Part path (`xl/worksheets/sheet1.xml`), workbook relationship id and
  /// sheet id; empty for a sheet added in the app.
  String path = '';
  String relId = '';
  int sheetId = 0;

  /// Relationships of the sheet part as read (tables, printer settings, ...).
  String relsXml = '';
  String drawingPath = '';
  String commentsPath = '';
  String vmlPath = '';

  /// Rows the file declares (for the status line).
  int total = 0;

  int? _usedColumns;

  SheetModel clone() {
    final s = SheetModel.empty(name)
      ..rows = [for (final r in rows) List<String>.of(r)]
      ..formulas = Map.of(formulas)
      ..styleIds = Map.of(styleIds)
      ..styles = Map.of(styles)
      ..links = Map.of(links)
      ..sst = Map.of(sst)
      ..textCells = Set.of(textCells)
      ..fAttrs = Map.of(fAttrs)
      ..notes = {for (final e in notes.entries) e.key: e.value.clone()}
      ..colWidths = Map.of(colWidths)
      ..hiddenCols = Set.of(hiddenCols)
      ..colStyles = Map.of(colStyles)
      ..wideCols = List.of(wideCols)
      ..rowHeights = Map.of(rowHeights)
      ..hiddenRows = Set.of(hiddenRows)
      ..rowAttrs = Map.of(rowAttrs)
      ..defaultColWidth = defaultColWidth
      ..defaultRowHeight = defaultRowHeight
      ..merges = List.of(merges)
      ..freezeRows = freezeRows
      ..freezeColumns = freezeColumns
      ..rtl = rtl
      ..showGridLines = showGridLines
      ..showHeadings = showHeadings
      ..zoomScale = zoomScale
      ..tabColor = tabColor
      ..state = state
      ..autoFilter = autoFilter?.clone()
      ..cfRules = [for (final r in cfRules) r.clone()]
      ..validations = [for (final r in validations) r.clone()]
      ..objects = [for (final o in objects) o.clone()]
      ..tables = [for (final t in tables) t.clone()]
      ..protection = protection.clone()
      ..raw = Map.of(raw)
      ..rootAttrs = rootAttrs
      ..path = path
      ..relId = relId
      ..sheetId = sheetId
      ..relsXml = relsXml
      ..drawingPath = drawingPath
      ..commentsPath = commentsPath
      ..vmlPath = vmlPath
      ..total = total;
    s._reindexMerges();
    return s;
  }

  final Map<int, int> _mergeIndex = {};

  static int _key(int row, int column) => row * 20000 + column;

  /// Rebuilds the merge lookup after [merges] changed.
  void reindexMerges() => _reindexMerges();

  void _reindexMerges() {
    _mergeIndex.clear();
    for (var i = 0; i < merges.length; i++) {
      final m = merges[i];
      if (m.cellCount > 200000) continue;
      for (var r = m.top; r <= m.bottom; r++) {
        for (var c = m.left; c <= m.right; c++) {
          _mergeIndex[_key(r, c)] = i;
        }
      }
    }
  }

  /// The merged range covering a cell, or `null`.
  CellRange? mergeAt(int row, int column) {
    if (merges.isEmpty) return null;
    final i = _mergeIndex[_key(row, column)];
    return i == null || i >= merges.length ? null : merges[i];
  }

  int get usedRows => rows.length;

  int get usedColumns => _usedColumns ??= rows.fold<int>(0, (max, row) => row.length > max ? row.length : max);

  /// Forget cached sizes after structural edits.
  void touch() {
    _usedColumns = null;
    while (rows.isNotEmpty && rows.last.every((v) => v.isEmpty)) {
      rows.removeLast();
    }
  }

  String value(int row, int column) {
    if (row < 0 || row >= rows.length) return '';
    final cells = rows[row];
    if (column < 0 || column >= cells.length) return '';
    return cells[column];
  }

  void setValue(int row, int column, String value) {
    if (value.isEmpty && (row >= rows.length || column >= rows[row].length)) return;
    while (rows.length <= row) {
      rows.add(<String>[]);
    }
    final cells = rows[row];
    while (cells.length <= column) {
      cells.add('');
    }
    cells[column] = value;
    final used = _usedColumns;
    if (used != null && cells.length > used) _usedColumns = cells.length;
  }

  String? formula(int row, int column) => formulas[cellName(row, column)];

  Map<String, dynamic>? style(int row, int column) => styles[cellName(row, column)];

  String? link(int row, int column) => links[cellName(row, column)];

  NoteModel? note(int row, int column) => notes[cellName(row, column)];

  /// What the cell holds for editing: the formula, else the value.
  String input(int row, int column) {
    final f = formula(row, column);
    if (f != null) return f;
    final v = value(row, column);
    return v;
  }

  bool isRowHidden(int row) => hiddenRows.contains(row);

  bool isColumnHidden(int column) => hiddenCols.contains(column);

  /// The table containing a cell, or null.
  TableModel? tableAt(int row, int column) {
    for (final t in tables) {
      if (t.ref.contains(row, column)) return t;
    }
    return null;
  }

  /// The data validation rule of a cell, or null.
  DvRule? validationAt(int row, int column) {
    for (final rule in validations) {
      if (rule.covers(row, column)) return rule;
    }
    return null;
  }
}

/// The whole workbook kept in memory, with live formula recalculation.
class WorkbookModel {
  WorkbookModel(this.sheets, {StylesBook? styles}) : styles = styles ?? StylesBook.parse(null);

  final List<SheetModel> sheets;
  StylesBook styles;
  List<DefinedNameModel> definedNames = [];

  /// Workbook structure protection.
  bool lockStructure = false;
  String workbookPasswordHash = '';

  /// Calculation Options: Manual stops live recalculation.
  bool manualCalc = false;

  /// Password to open: the file is saved encrypted when set (kept in
  /// memory only, never written in the package).
  String? openPassword;

  /// Original package parts (path → bytes) kept for writing back.
  Map<String, Uint8List> parts = {};

  /// Original workbook.xml text.
  String workbookXml = '';
  int activeTab = 0;

  /// Clock for TODAY()/NOW(); replaceable in tests. Kept null by default so
  /// the workbook can be sent between isolates.
  DateTime Function()? clockOverride;

  DateTime Function() get clock => clockOverride ?? DateTime.now;

  set clock(DateTime Function() value) => clockOverride = value;

  /// Deep copy for undo.
  WorkbookModel clone() {
    final book = WorkbookModel([for (final s in sheets) s.clone()], styles: styles.clone())
      ..definedNames = [for (final d in definedNames) d.clone()]
      ..lockStructure = lockStructure
      ..workbookPasswordHash = workbookPasswordHash
      ..manualCalc = manualCalc
      ..openPassword = openPassword
      ..parts = parts
      ..workbookXml = workbookXml
      ..activeTab = activeTab
      ..clockOverride = clockOverride;
    return book;
  }

  int sheetIndex(String name) {
    final lower = name.toLowerCase();
    for (var i = 0; i < sheets.length; i++) {
      if (sheets[i].name.toLowerCase() == lower) return i;
    }
    return -1;
  }

  /// Sets a cell's format index and refreshes its render map.
  void setStyleId(SheetModel sheet, int row, int column, int? xf) {
    final key = cellName(row, column);
    if (xf == null || xf == 0) {
      sheet.styleIds.remove(key);
      sheet.styles.remove(key);
      if (xf == 0 && styles.render(0).isNotEmpty) {
        sheet.styleIds[key] = 0;
        sheet.styles[key] = styles.render(0);
      }
      return;
    }
    sheet.styleIds[key] = xf;
    final map = styles.render(xf);
    if (map.isEmpty) {
      sheet.styles.remove(key);
    } else {
      sheet.styles[key] = map;
    }
  }

  /// Applies a format change ([StylesBook.derive] keys) to cells.
  void applyStyle(int sheet, Iterable<(int, int)> cells, Map<String, dynamic> patch) {
    final model = sheets[sheet];
    for (final (r, c) in cells) {
      final base = model.styleIds[cellName(r, c)];
      setStyleId(model, r, c, styles.derive(base, patch));
    }
  }

  /// Whether a cell may be edited under its sheet's protection.
  bool isCellLocked(int sheet, int row, int column) {
    final model = sheets[sheet];
    if (!model.protection.on) return false;
    return styles.isLocked(model.styleIds[cellName(row, column)]);
  }

  /// Turns typed text into a stored value like Excel does: `12%` → 0.12 with
  /// a percent format, `1,234` → 1234, `2026-12-27` → a date serial,
  /// `'00123` → the text `00123`. Returns the value, an optional format
  /// code to apply and whether the cell is text.
  static (String, String?, bool) interpretInput(String text, {String? currentFormat}) {
    if (text.startsWith("'")) return (text.substring(1), null, true);
    if (currentFormat == '@') return (text, null, true);
    final t = _latin(text.trim());
    if (t.isEmpty) return ('', null, false);
    if (RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$').hasMatch(t)) {
      final n = double.parse(t);
      // Leading zeros (an ID like 00123) stay a number like Excel.
      return (formatNumber(n), null, false);
    }
    if (RegExp(r'^[+-]?\d{1,3}(,\d{3})+(\.\d+)?$').hasMatch(t)) {
      final n = double.parse(t.replaceAll(',', ''));
      return (formatNumber(n), t.contains('.') ? '#,##0.00' : '#,##0', false);
    }
    final pct = RegExp(r'^([+-]?\d+(\.\d+)?)\s*%$').firstMatch(t);
    if (pct != null) {
      final n = double.parse(pct.group(1)!) / 100;
      return (formatNumber(n), pct.group(2) == null ? '0%' : '0.00%', false);
    }
    final money = RegExp(r'^([+-]?)\$\s?(\d{1,3}(,\d{3})*|\d+)(\.\d+)?$').firstMatch(t);
    if (money != null) {
      final n = double.parse('${money.group(1)}${money.group(2)!.replaceAll(',', '')}${money.group(4) ?? ''}');
      return (formatNumber(n), r'"$"#,##0.00', false);
    }
    final iso = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$').firstMatch(t);
    if (iso != null) {
      final y = int.parse(iso.group(1)!), m = int.parse(iso.group(2)!), d = int.parse(iso.group(3)!);
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return (formatNumber(dateToSerial(DateTime.utc(y, m, d))), 'yyyy-mm-dd', false);
      }
    }
    final us = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(t);
    if (us != null) {
      final m = int.parse(us.group(1)!), d = int.parse(us.group(2)!), y = int.parse(us.group(3)!);
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return (formatNumber(dateToSerial(DateTime.utc(y, m, d))), 'm/d/yyyy', false);
      }
    }
    final time = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(t);
    if (time != null) {
      final h = int.parse(time.group(1)!), mi = int.parse(time.group(2)!), s = int.tryParse(time.group(3) ?? '') ?? 0;
      if (h < 24 && mi < 60 && s < 60) {
        return (formatNumber((h * 3600 + mi * 60 + s) / 86400), time.group(3) == null ? 'h:mm' : 'h:mm:ss', false);
      }
    }
    final upper = t.toUpperCase();
    if (upper == 'TRUE' || upper == 'FALSE') return (upper, null, false);
    return (text, null, numberLike(text));
  }

  static String _latin(String input) {
    final b = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0x06F0 && rune <= 0x06F9) {
        b.writeCharCode(rune - 0x06F0 + 0x30);
      } else if (rune >= 0x0660 && rune <= 0x0669) {
        b.writeCharCode(rune - 0x0660 + 0x30);
      } else if (rune == 0x066B) {
        b.write('.');
      } else if (rune == 0x066C) {
        b.write(',');
      } else {
        b.writeCharCode(rune);
      }
    }
    return b.toString();
  }

  /// True when text would be read as a number.
  static bool numberLike(String text) => parseNumber(text) != null;

  /// Sets cells from typed input (text, number or `=formula`), recalculates
  /// every formula that depends on them and returns what changed.
  List<CellChange> setCells(int sheet, Map<(int, int), String> inputs, {bool interpret = true}) {
    if (sheet < 0 || sheet >= sheets.length || inputs.isEmpty) return const [];
    final model = sheets[sheet];
    final changes = <CellChange>[];
    final changed = <(int, int, int)>[];
    final newFormulas = <(int, int)>[];
    for (final entry in inputs.entries) {
      final (row, column) = entry.key;
      final key = cellName(row, column);
      model.sst.remove(key);
      model.fAttrs.remove(key);
      final text = entry.value;
      final trimmed = text.trim();
      if (trimmed.startsWith('=') && trimmed.length > 1) {
        model.formulas[key] = normalizeFormula(trimmed);
        model.textCells.remove(key);
        newFormulas.add((row, column));
      } else {
        model.formulas.remove(key);
        var value = text;
        var isText = false;
        if (interpret) {
          final code = model.styleIds[key] == null ? null : styles.formatCodeOf(model.styleIds[key]!);
          final (v, format, asText) = interpretInput(text, currentFormat: code);
          value = v;
          isText = asText;
          if (format != null && (code == null || code == 'General')) {
            setStyleId(model, row, column, styles.derive(model.styleIds[key], {'formatCode': format}));
          }
        } else {
          isText = numberLike(text) && !RegExp(r'^-?\d+(\.\d+)?$').hasMatch(text);
        }
        if (isText) {
          model.textCells.add(key);
        } else {
          model.textCells.remove(key);
        }
        model.setValue(row, column, value);
        changes.add(CellChange(sheet: sheet, row: row, column: column, mode: 'value', value: value));
      }
      changed.add((sheet, row, column));
    }
    if (manualCalc) {
      for (final (r, c) in newFormulas) {
        changes.add(CellChange(sheet: sheet, row: r, column: c, mode: 'value', value: model.formulas[cellName(r, c)]));
      }
      return changes;
    }
    final recalculated = _recalculate(
      changed,
      extraDirty: [for (final (r, c) in newFormulas) (sheet, r, c)],
    );
    for (final (r, c) in newFormulas) {
      final key = cellName(r, c);
      final result = recalculated[(sheet, r, c)];
      final formula = model.formulas[key]!;
      String? cached;
      if (result != null && result.$2) {
        cached = result.$1;
      } else {
        // Not supported here: show #NAME? until Excel computes it.
        model.setValue(r, c, '#NAME?');
      }
      changes.add(CellChange(sheet: sheet, row: r, column: c, mode: 'value', value: formula, cached: cached));
    }
    recalculated.forEach((cell, result) {
      final (s, r, c) = cell;
      if (s == sheet && newFormulas.contains((r, c))) return;
      if (!result.$2 || !result.$3) return;
      changes.add(CellChange(sheet: s, row: r, column: c, mode: 'cached', cached: result.$1));
    });
    return changes;
  }

  /// Recalculates every supported formula of every sheet.
  List<CellChange> recalculateAll({int? onlySheet}) {
    final all = <(int, int, int)>[];
    for (var s = 0; s < sheets.length; s++) {
      if (onlySheet != null && s != onlySheet) continue;
      for (final key in sheets[s].formulas.keys) {
        final pos = parseCellName(key);
        if (pos != null) all.add((s, pos.$1, pos.$2));
      }
    }
    final results = _recalculate(const [], extraDirty: all);
    return [
      for (final e in results.entries)
        if (e.value.$2 && e.value.$3)
          CellChange(sheet: e.key.$1, row: e.key.$2, column: e.key.$3, mode: 'cached', cached: e.value.$1),
    ];
  }

  /// Upper-cases function names and closes open parentheses, like Excel.
  static String normalizeFormula(String text) {
    // Upper-case function names and references; keep strings, sheet names
    // ('My Sheet'!, Data!) and their case.
    final buffer = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final ch = text[i];
      if (ch == '"' || ch == "'") {
        final end = text.indexOf(ch, i + 1);
        final stop = end < 0 ? text.length : end + 1;
        buffer.write(text.substring(i, stop));
        i = stop;
        continue;
      }
      final m = RegExp(r'[A-Za-z_\u0080-\uFFFF][\w.\u0080-\uFFFF]*').matchAsPrefix(text, i);
      if (m != null) {
        final word = m.group(0)!;
        final sheetName = m.end < text.length && text[m.end] == '!';
        buffer.write(sheetName ? word : word.toUpperCase());
        i = m.end;
        continue;
      }
      buffer.write(ch);
      i++;
    }
    var out = buffer.toString();
    final quoted = '"'.allMatches(out).length.isOdd;
    final open = '('.allMatches(out).length - ')'.allMatches(out).length;
    if (open > 0 && !quoted) out = out + ')' * open;
    return out;
  }

  /// The value text a defined name stands for, seen from [sheet].
  String? definedNameValue(String name, int sheet) {
    final upper = name.toUpperCase();
    DefinedNameModel? global;
    for (final d in definedNames) {
      if (d.name.toUpperCase() != upper) continue;
      if (d.localSheet == sheet) return d.value;
      if (d.localSheet == null) global = d;
    }
    return global?.value;
  }

  /// Recomputes formulas that depend on [changed] cells (transitively) plus
  /// [extraDirty]. Returns cell → (value text, supported, value changed).
  Map<(int, int, int), (String, bool, bool)> _recalculate(
    List<(int, int, int)> changed, {
    List<(int, int, int)> extraDirty = const [],
  }) {
    final formulaCells = <(int, int, int), FormulaDependencies>{};
    for (var s = 0; s < sheets.length; s++) {
      sheets[s].formulas.forEach((key, formula) {
        final pos = parseCellName(key);
        if (pos == null) return;
        formulaCells[(s, pos.$1, pos.$2)] = formulaDependencies(formula);
      });
    }
    final dirty = <(int, int, int)>{...extraDirty};
    final queue = <(int, int, int)>[...changed, ...extraDirty];
    formulaCells.forEach((cell, deps) {
      if (deps.volatile && dirty.add(cell)) queue.add(cell);
    });
    while (queue.isNotEmpty) {
      final (s, r, c) = queue.removeLast();
      formulaCells.forEach((cell, deps) {
        if (dirty.contains(cell)) return;
        for (final range in deps.ranges) {
          final target = range.sheet == null ? cell.$1 : sheetIndex(range.sheet!);
          if (target == s && range.contains(r, c)) {
            dirty.add(cell);
            queue.add(cell);
            return;
          }
        }
      });
    }
    if (dirty.isEmpty) return const {};
    final run = _RecalcRun(this, dirty);
    for (final cell in dirty) {
      run.compute(cell);
    }
    return run.results;
  }

  /// Evaluates a formula as if it were in a cell of [sheet] (conditional
  /// formatting, validation).
  Object? evaluateIn(int sheet, String formula) {
    final run = _RecalcRun(this, const {});
    try {
      return evaluateFormula(formula, _SheetContext(run, sheet));
    } catch (_) {
      return FormulaError.value;
    }
  }
}

/// One recalculation pass: computes dirty formulas on demand so precedents
/// are always evaluated before the formulas that read them.
class _RecalcRun {
  _RecalcRun(this.book, this.dirty);

  final WorkbookModel book;
  final Set<(int, int, int)> dirty;
  final Map<(int, int, int), (String, bool, bool)> results = {};
  final Set<(int, int, int)> _active = {};

  void compute((int, int, int) cell) {
    if (results.containsKey(cell)) return;
    final (s, r, c) = cell;
    final sheet = book.sheets[s];
    final formula = sheet.formulas[cellName(r, c)];
    if (formula == null) return;
    if (_active.contains(cell)) return;
    _active.add(cell);
    try {
      final value = evaluateFormula(formula, _SheetContext(this, s, r, c));
      final text = formatFormulaValue(value);
      final old = sheet.value(r, c);
      sheet.setValue(r, c, text);
      results[cell] = (text, true, old != text);
    } on UnsupportedFormulaException {
      results[cell] = (sheet.value(r, c), false, false);
    } catch (_) {
      results[cell] = (sheet.value(r, c), false, false);
    } finally {
      _active.remove(cell);
    }
  }
}

class _SheetContext extends FormulaContext {
  _SheetContext(this.run, this.sheet, [this.row = 0, this.column = 0]);

  final _RecalcRun run;
  final int sheet;
  final int row;
  final int column;

  @override
  Object? cellValue(String? sheetName, int row, int column) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return FormulaError.ref;
    final cell = (s, row, column);
    if (run.dirty.contains(cell) && !run.results.containsKey(cell)) {
      if (run._active.contains(cell)) return 0.0;
      run.compute(cell);
    }
    final model = run.book.sheets[s];
    final key = cellName(row, column);
    final raw = model.value(row, column);
    if (model.textCells.contains(key)) return raw;
    return parseCellValue(raw);
  }

  @override
  int usedRowCount(String? sheetName) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return 0;
    return run.book.sheets[s].usedRows;
  }

  @override
  int usedColumnCount(String? sheetName) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return 0;
    return run.book.sheets[s].usedColumns;
  }

  @override
  String? definedName(String name) => run.book.definedNameValue(name, sheet);

  @override
  bool isRowHidden(String? sheetName, int row) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return false;
    return run.book.sheets[s].hiddenRows.contains(row);
  }

  @override
  bool isRowFiltered(String? sheetName, int row) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return false;
    final model = run.book.sheets[s];
    final f = model.autoFilter;
    return model.hiddenRows.contains(row) && f != null && row > f.range.top && row <= f.range.bottom;
  }

  @override
  bool isAnyFormula(String? sheetName, int row, int column) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return false;
    return run.book.sheets[s].formulas.containsKey(cellName(row, column));
  }

  @override
  bool isFormulaCell(String? sheetName, int row, int column) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return false;
    final f = run.book.sheets[s].formulas[cellName(row, column)];
    return f != null && f.toUpperCase().contains('SUBTOTAL(');
  }

  @override
  (int, int) get currentCell => (row, column);

  @override
  DateTime get now => run.book.clock();
}
