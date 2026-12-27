import '../../services/formula_engine.dart';
import 'selection.dart';

/// One change that must be written to the XLSX file.
///
/// [mode] is `value` (write [value], with [cached] as the formula result when
/// it is a formula) or `cached` (only refresh the stored result of an
/// existing formula cell). Maps 1:1 to `patchXlsxCells` entries.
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
  final String mode;
  final String? value;
  final String? cached;

  Map<String, dynamic> toPatch() => <String, dynamic>{
        'row': row,
        'column': column,
        'mode': mode,
        if (value != null) 'value': value,
        if (cached != null) 'cached': cached,
      };
}

/// In-memory copy of one worksheet: what the grid draws and edits.
class SheetModel {
  SheetModel.fromParsed(Map<String, dynamic> parsed, int index)
      : name = (parsed['name'] as String?) ?? 'Sheet${index + 1}',
        rows = [
          for (final row in ((parsed['rows'] as List?) ?? const []))
            List<String>.from(row as List),
        ],
        total = (parsed['total'] as int?) ?? 0,
        formulas = Map<String, String>.from(
          ((parsed['formulas'] as Map?) ?? const {}).cast<String, String>(),
        ),
        styles = ((parsed['styles'] as Map?) ?? const {})
            .map((k, v) => MapEntry(k as String, (v as Map).cast<String, dynamic>())),
        links = Map<String, String>.from(
          ((parsed['links'] as Map?) ?? const {}).cast<String, String>(),
        ),
        colWidths = Map<int, double>.from(
          ((parsed['colWidths'] as Map?) ?? const {}).cast<int, double>(),
        ),
        rowHeights = Map<int, double>.from(
          ((parsed['rowHeights'] as Map?) ?? const {}).cast<int, double>(),
        ),
        defaultColWidth = (parsed['defaultColWidth'] as num?)?.toDouble(),
        defaultRowHeight = (parsed['defaultRowHeight'] as num?)?.toDouble(),
        shared = Map<String, int>.from(
          ((parsed['shared'] as Map?) ?? const {}).cast<String, int>(),
        ),
        merges = ((parsed['merges'] as List?) ?? const [])
            .map((text) => CellRange.tryParse(text as String))
            .whereType<CellRange>()
            .toList() {
    _indexMerges();
  }

  SheetModel.empty(this.name)
      : rows = [],
        total = 0,
        formulas = {},
        styles = {},
        links = {},
        colWidths = {},
        rowHeights = {},
        defaultColWidth = null,
        defaultRowHeight = null,
        shared = {},
        merges = [];

  final String name;
  final List<List<String>> rows;
  final int total;

  /// `A1` → `=SUM(B1:B3)`.
  final Map<String, String> formulas;

  /// `A1` → style map from the reader (bold, fill, numberFormat, ...).
  final Map<String, Map<String, dynamic>> styles;

  /// `A1` → hyperlink address.
  final Map<String, String> links;

  /// Excel character units by column; 0 means hidden.
  final Map<int, double> colWidths;

  /// Points by row; 0 means hidden.
  final Map<int, double> rowHeights;
  final double? defaultColWidth;
  final double? defaultRowHeight;

  /// Cells of shared formulas (`A1` → group id); their `<f>` tags are kept.
  final Map<String, int> shared;
  final List<CellRange> merges;

  final Map<int, int> _mergeIndex = {};

  static int _key(int row, int column) => row * 20000 + column;

  void _indexMerges() {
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
    return i == null ? null : merges[i];
  }

  int get usedRows => rows.length;

  int? _usedColumns;

  int get usedColumns => _usedColumns ??=
      rows.fold<int>(0, (max, row) => row.length > max ? row.length : max);

  String value(int row, int column) {
    if (row < 0 || row >= rows.length) return '';
    final cells = rows[row];
    if (column < 0 || column >= cells.length) return '';
    return cells[column];
  }

  void setValue(int row, int column, String value) {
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

  Map<String, dynamic>? style(int row, int column) =>
      styles[cellName(row, column)];

  String? link(int row, int column) => links[cellName(row, column)];

  /// What the cell holds for editing: the formula, else the value.
  String input(int row, int column) =>
      formula(row, column) ?? value(row, column);
}

/// The whole workbook kept in memory, with live formula recalculation.
class WorkbookModel {
  WorkbookModel(this.sheets);

  factory WorkbookModel.fromParsed(List<Map<String, dynamic>> parsed) =>
      WorkbookModel([
        for (var i = 0; i < parsed.length; i++) SheetModel.fromParsed(parsed[i], i),
      ]);

  final List<SheetModel> sheets;

  /// Clock for TODAY()/NOW(); replaceable in tests.
  DateTime Function() clock = DateTime.now;

  int sheetIndex(String name) {
    final lower = name.toLowerCase();
    for (var i = 0; i < sheets.length; i++) {
      if (sheets[i].name.toLowerCase() == lower) return i;
    }
    return -1;
  }

  /// Sets cells from typed input (text, number or `=formula`), recalculates
  /// every formula that depends on them and returns the file changes.
  List<CellChange> setCells(int sheet, Map<(int, int), String> inputs) {
    if (sheet < 0 || sheet >= sheets.length || inputs.isEmpty) return const [];
    final model = sheets[sheet];
    final changes = <CellChange>[];
    final changed = <(int, int, int)>[];
    final newFormulas = <(int, int)>[];
    for (final entry in inputs.entries) {
      final (row, column) = entry.key;
      final key = cellName(row, column);
      // Editing a shared-formula cell: write the other cells of its group
      // as plain formulas first, so the file never loses its master.
      final group = model.shared[key];
      if (group != null) {
        for (final other in model.shared.entries.toList()) {
          if (other.value != group || other.key == key) continue;
          final pos = parseCellName(other.key);
          final f = model.formulas[other.key];
          if (pos == null || f == null) continue;
          if (inputs.containsKey(pos)) continue;
          changes.add(CellChange(
            sheet: sheet,
            row: pos.$1,
            column: pos.$2,
            mode: 'value',
            value: f,
            cached: model.value(pos.$1, pos.$2),
          ));
        }
        model.shared.removeWhere((_, v) => v == group);
      }
      final text = entry.value;
      final trimmed = text.trim();
      if (trimmed.startsWith('=') && trimmed.length > 1) {
        model.formulas[key] = _normalizeFormula(trimmed);
        newFormulas.add((row, column));
      } else {
        model.formulas.remove(key);
        model.setValue(row, column, text);
        changes.add(CellChange(
          sheet: sheet,
          row: row,
          column: column,
          mode: 'value',
          value: text,
        ));
      }
      changed.add((sheet, row, column));
    }
    // New formulas are evaluated (with their precedents) during recalc.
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
        // Unsupported here: show #NAME? but let Excel compute the file value.
        model.setValue(r, c, '#NAME?');
      }
      changes.add(CellChange(
        sheet: sheet,
        row: r,
        column: c,
        mode: 'value',
        value: formula,
        cached: cached,
      ));
    }
    recalculated.forEach((cell, result) {
      final (s, r, c) = cell;
      if (s == sheet && newFormulas.contains((r, c))) return;
      if (!result.$2 || !result.$3) return;
      changes.add(CellChange(sheet: s, row: r, column: c, mode: 'cached', cached: result.$1));
    });
    return changes;
  }

  /// Recalculates every supported formula of every sheet. Returns the file
  /// changes for results that moved.
  List<CellChange> recalculateAll() {
    final all = <(int, int, int)>[];
    for (var s = 0; s < sheets.length; s++) {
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

  static String _normalizeFormula(String text) {
    // Excel stores function names in upper case; keep strings untouched.
    final buffer = StringBuffer();
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == '"') quoted = !quoted;
      buffer.write(quoted ? ch : ch.toUpperCase());
    }
    var out = buffer.toString();
    // Close parentheses the user left open, like Excel.
    final open = '('.allMatches(out).length - ')'.allMatches(out).length;
    if (open > 0 && !quoted) out = out + ')' * open;
    return out;
  }

  /// Recomputes formulas that depend on [changed] cells (transitively) plus
  /// [extraDirty]. Returns cell → (value text, supported, value changed).
  Map<(int, int, int), (String, bool, bool)> _recalculate(
    List<(int, int, int)> changed, {
    List<(int, int, int)> extraDirty = const [],
  }) {
    // Every formula cell with its dependencies.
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
    if (_active.contains(cell)) return; // circular reference
    _active.add(cell);
    try {
      final value = evaluateFormula(formula, _SheetContext(this, s));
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
  _SheetContext(this.run, this.sheet);

  final _RecalcRun run;
  final int sheet;

  @override
  Object? cellValue(String? sheetName, int row, int column) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return FormulaError.ref;
    final cell = (s, row, column);
    if (run.dirty.contains(cell) && !run.results.containsKey(cell)) {
      if (run._active.contains(cell)) return 0.0; // circular: Excel shows 0
      run.compute(cell);
    }
    return parseCellValue(run.book.sheets[s].value(row, column));
  }

  @override
  int usedRowCount(String? sheetName) {
    final s = sheetName == null ? sheet : run.book.sheetIndex(sheetName);
    if (s < 0) return 0;
    return run.book.sheets[s].usedRows;
  }

  @override
  String? definedName(String name) => null;

  @override
  DateTime get now => run.book.clock();
}
