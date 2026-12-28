import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services.dart';
import '../../data/models/file_record.dart';
import '../../services/formula_engine.dart';
import 'grid_painter.dart';
import 'ooxml_crypto.dart';
import 'selection.dart';
import 'sheet_ops.dart';
import 'table_ops.dart' show computeTableFormats;
import 'workbook_model.dart';
import 'xlsx_io.dart';

export 'selection.dart' show CellRange;
export 'workbook_model.dart';

/// Smallest and largest grid zoom (pinch or the VIEW tab buttons).
/// One spell checker for the cell editor.
final SpellCheckService _editorSpellCheck = DefaultSpellCheckService();

const double kMinGridZoom = 0.5;
const double kMaxGridZoom = 2.0;

/// Lets the Excel page work with the grid's in-memory workbook: read the
/// selection, change cells (with live recalculation) and move the selection.
class XlsxGridController {
  _XlsxViewerState? _state;

  bool get isReady => _state?._book != null;

  WorkbookModel? get workbook => _state?._book;

  int get sheet => _state?._sheet ?? 0;

  SheetModel? get sheetModel => _state?._book == null ? null : _state!.sheet;

  CellRange get selection => _state?._range ?? const CellRange.cell(0, 0);

  int get activeRow => _state?._activeRow ?? 0;

  int get activeColumn => _state?._activeCol ?? 0;

  /// Sets cells from typed input on [sheet] (default: the shown sheet).
  void setCells(Map<(int, int), String> inputs, {int? sheet}) {
    final state = _state;
    if (state == null) return;
    state._applyInputs(sheet ?? state._sheet, inputs);
  }

  /// Selects a range on the shown sheet and scrolls it into view.
  void select(CellRange range) => _state?._selectRange(range, reveal: true);

  /// Selects the whole sheet, like a tap on the corner of the headings.
  void selectAll() => _state?._selectAllCells();

  /// Opens the inline editor on the active cell with [text].
  void beginEdit(String text) {
    final state = _state;
    if (state == null) return;
    state._beginEdit(state._activeRow, state._activeCol, text);
  }

  /// Shows another sheet (applied after the next load when it is new).
  void showSheet(int index) => _state?._requestSheet(index);

  /// Redraws after the workbook was changed directly (formats, structure).
  void refresh() => _state?._refreshAll();

  /// Puts another workbook in place (undo/redo) keeping the view.
  void replaceWorkbook(WorkbookModel book) => _state?._replaceBook(book);

  /// The selected floating object (chart, text box, picture) index, or null.
  int? get selectedObject => _state?._selectedObject;

  /// Selects a floating object (null clears).
  void selectObject(int? index) => _state?._selectObject(index);

  /// Zooms so the selection fills the view.
  void zoomToSelection() => _state?._zoomToSelection();

  /// Inserts a line break at the cursor of the cell being edited (Alt+Enter
  /// in Excel); starts editing the active cell when nothing is edited.
  void insertLineBreak() => _state?._insertLineBreak();

  /// Whether a cell is being edited.
  bool get isEditing => _state?._editingRow != null;

  /// Commits whatever is being typed in the cell or the formula bar.
  void commitEditing() {
    final state = _state;
    if (state == null) return;
    state._commitEdit();
    state._commitFormulaBar();
  }
}

enum _Drag { none, pan, pinch, handle, fill, resizeColumn, resizeRow, range, columns, rows, reference }

enum _HitKind { corner, columnHeader, rowHeader, cell }

class _Hit {
  const _Hit(this.kind, this.row, this.column, {this.resizeColumn, this.resizeRow});

  final _HitKind kind;
  final int row;
  final int column;
  final int? resizeColumn;
  final int? resizeRow;
}

/// The Excel sheet grid: one canvas painter for cells and headers,
/// virtualized in both directions, with Excel-like selection, editing,
/// live formulas, frozen panes and pinch zoom.
class XlsxViewer extends StatefulWidget {
  const XlsxViewer({
    super.key,
    required this.record,
    this.maxRows = 5000,
    this.maxColumns = 100,
    this.height = 300,
    this.highlight,
    this.editing = false,
    this.onEditCell,
    this.onCellsChanged,
    this.onSelect,
    this.onSelectRange,
    this.onResizeColumn,
    this.onResizeRow,
    this.showGrid = true,
    this.showHeadings = true,
    this.showFormulaBar = true,
    this.initialSheet = 0,
    this.onAddSheet,
    this.zoomNotifier,
    this.findNotifier,
    this.showFormulas = false,
    this.freezeRows = 0,
    this.freezeColumns = 0,
    this.controller,
    this.dataVersion,
    this.onBeforeChange,
    this.onFill,
    this.onFilterButton,
    this.onValidationList,
    this.onSheetTabLongPress,
    this.onObjectsChanged,
    this.objectBuilder,
    this.traceArrows = const [],
    this.validationCircles = const [],
    this.onObjectSelected,
    this.onPasswordNeeded,
  });

  /// Asks for the password of an encrypted workbook ([retry] after a wrong
  /// one); null cancels opening.
  final Future<String?> Function(bool retry)? onPasswordNeeded;

  /// A floating object was selected (index) or deselected (null).
  final ValueChanged<int?>? onObjectSelected;

  /// Called before an edit changes the workbook (for undo).
  final VoidCallback? onBeforeChange;

  /// The fill handle was dragged from [source] to [target].
  final void Function(int sheet, CellRange source, CellRange target)? onFill;

  /// A filter button in the AutoFilter header row was tapped.
  final void Function(int sheet, int column, Offset globalPosition)? onFilterButton;

  /// The list button of a validated cell was tapped.
  final void Function(int sheet, int row, int column)? onValidationList;

  /// A sheet tab was long-pressed.
  final void Function(int index, Offset globalPosition)? onSheetTabLongPress;

  /// A floating object was moved or resized.
  final VoidCallback? onObjectsChanged;

  /// Draws a floating object (chart, text box, picture) at its size.
  final Widget Function(BuildContext context, SheetObject object, int sheet)? objectBuilder;

  /// Trace Precedents/Dependents arrows on the shown sheet.
  final List<(int, int, int, int)> traceArrows;

  /// Circle Invalid Data marks on the shown sheet.
  final List<(int, int)> validationCircles;

  final FileRecord record;
  final int maxRows;
  final int maxColumns;

  /// In editing mode a second tap on the active cell types into it.
  final bool editing;

  /// Called per edited cell when [onCellsChanged] is not given.
  final void Function(int sheet, int row, int column, String value)? onEditCell;

  /// Every file change caused by an edit, recalculated formulas included.
  final void Function(List<CellChange> changes)? onCellsChanged;

  /// Called when the active cell changes.
  final void Function(int sheet, int row, int column)? onSelect;

  /// Called when the selected range changes.
  final void Function(int sheet, CellRange range)? onSelectRange;

  /// A column border was dragged: new width in Excel characters.
  final void Function(int sheet, int column, double width)? onResizeColumn;

  /// A row border was dragged: new height in points.
  final void Function(int sheet, int row, double height)? onResizeRow;

  final bool showGrid;
  final bool showHeadings;
  final bool showFormulaBar;
  final int initialSheet;

  /// Called by the "+" next to the sheet tabs; no "+" when null.
  final Future<void> Function()? onAddSheet;

  /// Grid zoom; pinch changes it too.
  final ValueNotifier<double>? zoomNotifier;


  /// Find requests: selects the next cell containing the text.
  final ValueNotifier<String?>? findNotifier;

  /// Search text highlighted in cells.
  final String? highlight;

  /// Show formula text instead of results (Show Formulas).
  final bool showFormulas;
  final int freezeRows;
  final int freezeColumns;

  final XlsxGridController? controller;

  /// When given, the file is re-read only when this changes (or the record
  /// changes identity); cell edits stay in memory without a reload.
  final int? dataVersion;

  /// Fixed height, or null to fill the available space.
  final double? height;

  @override
  State<XlsxViewer> createState() => _XlsxViewerState();
}

class _XlsxViewerState extends State<XlsxViewer>
    with SingleTickerProviderStateMixin
    implements GridSource {
  WorkbookModel? _book;
  String? _error;
  int _sheet = 0;
  int _activeRow = 0;
  int _activeCol = 0;
  CellRange _range = const CellRange.cell(0, 0);
  double _scrollX = 0;
  double _scrollY = 0;
  double _zoom = 1.0;
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);
  int get _freezeRows => _book == null ? 0 : sheet.freezeRows;
  int get _freezeColumns => _book == null ? 0 : sheet.freezeColumns;
  bool get _sheetRtl => _book != null && sheet.rtl;
  Map<String, CfOverlay>? _cfCache;
  Map<String, CfOverlay>? _tableCache;
  CellRange? _fillPreview;
  int? _selectedObject;
  Offset? _objectDragStart;
  Anchor? _objectStartAnchor;
  bool _objectResizing = false;
  int _extraRows = 0;
  int _extraCols = 0;
  GridLayout? _layoutCache;
  Size _viewport = Size.zero;

  // One edit session at a time, like Excel: the in-cell editor and the
  // formula bar share [_formulaController], so typing in either one shows
  // live in the other and both edit the same value.
  int? _editingRow;
  int? _editingCol;
  int _editingSheet = 0;
  String _editingOriginal = '';
  final FocusNode _cellFocus = FocusNode();

  // Formula bar (also the text of the edit session).
  final TextEditingController _formulaController = TextEditingController();
  final FocusNode _formulaFocus = FocusNode();
  String _formulaSyncedRef = '';
  String _formulaSyncedValue = '';

  /// The controller of the edit session, or null when nothing is edited.
  TextEditingController? get _cellController => _editingRow == null ? null : _formulaController;

  // Formula typing helpers.
  int? _refStart;
  String? _refText;
  bool _insertingRef = false;
  List<String> _suggestions = const [];
  List<(CellRange, Color)> _refHighlights = const [];

  // Gestures.
  _Drag _drag = _Drag.none;
  (int, int)? _dragAnchor;
  int _resizeIndex = 0;
  double _resizeStartPx = 0;
  double _resizeStartPos = 0;
  double _pinchStartZoom = 1;
  Offset? _autoScrollPoint;
  Offset? _lastDown;
  Timer? _autoScrollTimer;
  late final Ticker _ticker;
  FrictionSimulation? _flingX;
  FrictionSimulation? _flingY;

  static const _refColors = [
    Color(0xFF4472C4),
    Color(0xFFC00000),
    Color(0xFF7030A0),
    Color(0xFF00B050),
    Color(0xFFED7D31),
  ];

  @override
  void initState() {
    super.initState();
    _sheet = widget.initialSheet;
    _zoom = (widget.zoomNotifier?.value ?? 1.0).clamp(kMinGridZoom, kMaxGridZoom).toDouble();
    widget.zoomNotifier?.addListener(_onExternalZoom);
    widget.findNotifier?.addListener(_onFindRequest);
    widget.controller?._state = this;
    _formulaFocus.addListener(_onFormulaFocusChange);
    _cellFocus.addListener(_onCellFocusChange);
    _formulaController.addListener(_onEditorTextChanged);
    _cellFocus.onKeyEvent = _onEditorKey;
    _formulaFocus.onKeyEvent = _onEditorKey;
    _ticker = createTicker(_onFlingTick);
    _load();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    widget.zoomNotifier?.removeListener(_onExternalZoom);
    widget.findNotifier?.removeListener(_onFindRequest);
    if (widget.controller?._state == this) widget.controller!._state = null;
    _commitEdit();
    _formulaFocus.removeListener(_onFormulaFocusChange);
    _formulaFocus.dispose();
    _formulaController.removeListener(_onEditorTextChanged);
    _formulaController.dispose();
    _cellFocus.removeListener(_onCellFocusChange);
    _cellFocus.dispose();
    _autoScrollTimer?.cancel();
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant XlsxViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller?._state == this) oldWidget.controller!._state = null;
      widget.controller?._state = this;
    }
    if (oldWidget.zoomNotifier != widget.zoomNotifier) {
      oldWidget.zoomNotifier?.removeListener(_onExternalZoom);
      widget.zoomNotifier?.addListener(_onExternalZoom);
    }
    if (oldWidget.findNotifier != widget.findNotifier) {
      oldWidget.findNotifier?.removeListener(_onFindRequest);
      widget.findNotifier?.addListener(_onFindRequest);
    }
    final a = oldWidget.record;
    final b = widget.record;
    bool reload;
    if (widget.dataVersion != null) {
      reload = widget.dataVersion != oldWidget.dataVersion || a.id != b.id;
    } else {
      reload = a.storedPath != b.storedPath || a.size != b.size;
    }
    if (reload) _load();
    if (oldWidget.showHeadings != widget.showHeadings ||
        oldWidget.showGrid != widget.showGrid ||
        oldWidget.traceArrows != widget.traceArrows ||
        oldWidget.validationCircles != widget.validationCircles) {
      _invalidate();
    }
    if (oldWidget.editing && !widget.editing) {
      _commitEdit();
      _commitFormulaBar();
    }
  }

  // ---------------------------------------------------------------------
  // Loading
  // ---------------------------------------------------------------------

  Future<void> _load() async {
    try {
      final file = await Services.store.absolute(widget.record.storedPath);
      if (!await file.exists()) throw StateError('file missing');
      var bytes = await file.readAsBytes();
      String? password;
      if (isEncryptedOoxml(bytes)) {
        // Password to open: ask, decrypt in the background, retry if wrong.
        final ask = widget.onPasswordNeeded;
        if (ask == null) throw const UnsupportedEncryptionException('This workbook is password-protected.');
        var retry = false;
        while (true) {
          final pw = await ask(retry);
          if (pw == null) {
            if (mounted) setState(() => _error = 'This workbook is password-protected.');
            return;
          }
          final result = await compute(decryptOoxmlJob, (bytes, pw));
          if (result is Uint8List) {
            bytes = result;
            password = pw;
            break;
          }
          if (result != 'wrong') throw UnsupportedEncryptionException(result as String);
          retry = true;
        }
      }
      final book = await compute(decodeXlsx, bytes);
      book.openPassword = password;
      final sheets = book.sheets;
      if (!mounted) return;
      var sheetIndex = sheets.isEmpty ? 0 : _sheet.clamp(0, sheets.length - 1);
      if (_book == null && widget.initialSheet == 0 && book.activeTab < sheets.length) sheetIndex = book.activeTab;
      setState(() {
        _book = book;
        _error = null;
        _sheet = sheetIndex;
        _selectedObject = null;
        _invalidate();
      });
      _notifySelection();
      final pending = _pendingSheet;
      _pendingSheet = null;
      if (pending != null && pending < sheets.length && pending != _sheet) {
        _switchSheet(pending);
      }
    } on UnsupportedEncryptionException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.reason);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Couldn\'t read this file');
    }
  }

  int? _pendingSheet;

  void _requestSheet(int index) {
    final book = _book;
    if (book != null && index >= 0 && index < book.sheets.length && index != _sheet) {
      _switchSheet(index);
    } else if (book == null || index >= book.sheets.length) {
      _pendingSheet = index;
    }
  }

  void _refreshAll() {
    if (_book == null) return;
    if (_sheet >= _book!.sheets.length) _sheet = _book!.sheets.length - 1;
    _syncFormulaBar();
    _invalidate();
    if (mounted) setState(() {});
  }

  void _replaceBook(WorkbookModel book) {
    _commitEdit();
    setState(() {
      _book = book;
      if (_sheet >= book.sheets.length) _sheet = book.sheets.length - 1;
      _selectedObject = null;
      _formulaSyncedRef = '';
      _invalidate();
    });
    _notifySelection();
  }

  void _selectObject(int? index) {
    setState(() => _selectedObject = index);
    widget.onObjectSelected?.call(index);
  }

  void _zoomToSelection() {
    final l = layout;
    if (_viewport == Size.zero) return;
    final rect = _rangeRectLogical(_range);
    if (rect == null) return;
    final scaleNow = l.scale;
    final width = rect.width / scaleNow, height = rect.height / scaleNow;
    final availW = _viewport.width - l.headerWidth - 8;
    final availH = _viewport.height - l.headerHeight - 8;
    if (width <= 0 || height <= 0) return;
    final target = math.min(availW / width, availH / height) / kBaseScale;
    _setZoom(target.clamp(kMinGridZoom, kMaxGridZoom).toDouble());
    _ensureVisible(_range.top, _range.left);
  }

  Rect? _rangeRectLogical(CellRange r) {
    final l = layout;
    final dTop = l.displayAtOrAfter(r.top);
    final dBottom = l.displayAtOrBefore(r.bottom);
    if (dBottom < dTop) return null;
    return Rect.fromLTRB(l.colStart(r.left), l.rowStart(dTop), l.colStart(r.right + 1), l.rowStart(dBottom + 1));
  }

  // ---------------------------------------------------------------------
  // GridSource
  // ---------------------------------------------------------------------

  @override
  SheetModel get sheet {
    final book = _book!;
    if (book.sheets.isEmpty) return SheetModel.empty('Sheet1');
    return book.sheets[_sheet.clamp(0, book.sheets.length - 1)];
  }

  @override
  double get scrollX => _scrollX;

  @override
  double get scrollY => _scrollY;

  @override
  CellRange get selection => _range;

  @override
  int get activeRow => _activeRow;

  @override
  int get activeColumn => _activeCol;

  @override
  bool get showGrid => widget.showGrid && (_book == null || sheet.showGridLines);

  @override
  CfOverlay? cfAt(String key) {
    final book = _book;
    if (book == null || sheet.cfRules.isEmpty) return null;
    _cfCache ??= computeConditionalFormats(book, _sheet.clamp(0, book.sheets.length - 1));
    return _cfCache![key];
  }

  @override
  CfOverlay? tableAt(String key) {
    if (_book == null || sheet.tables.isEmpty) return null;
    _tableCache ??= computeTableFormats(sheet);
    return _tableCache![key];
  }

  @override
  List<(int, int, int, int)> get traceArrows => widget.traceArrows;

  @override
  List<(int, int)> get validationCircles => widget.validationCircles;

  @override
  CellRange? get fillPreview => _fillPreview;

  @override
  bool get showFillHandle => widget.editing && widget.onFill != null && _editingRow == null && _selectedObject == null;

  @override
  (int, int)? get dropdownCell {
    if (!widget.editing || _book == null) return null;
    final rule = sheet.validationAt(_activeRow, _activeCol);
    if (rule == null || rule.type != 'list' || !rule.inCellDropdown) return null;
    return (_activeRow, _activeCol);
  }

  @override
  bool get showFormulas => widget.showFormulas;

  @override
  String? get highlight => widget.highlight;

  /// Round selection handles; hidden while a cell is being typed in.
  @override
  bool get showHandles => _editingRow == null;

  @override
  int? get editingRow => _editingRow;

  @override
  int? get editingColumn => _editingCol;

  @override
  List<(CellRange, Color)> get referenceHighlights => _refHighlights;

  int get _rowCount {
    final s = sheet;
    var count = math.max(s.usedRows + 50, 100) + _extraRows;
    for (final m in s.merges) {
      count = math.max(count, m.bottom + 20);
    }
    return count.clamp(1, widget.maxRows).toInt();
  }

  int get _colCount {
    final s = sheet;
    var count = math.max(s.usedColumns + 8, 26) + _extraCols;
    for (final m in s.merges) {
      count = math.max(count, m.right + 4);
    }
    return count.clamp(1, widget.maxColumns).toInt();
  }

  void _invalidate() {
    _layoutCache = null;
    _cfCache = null;
    _tableCache = null;
    if (mounted) _repaint.value++;
  }

  @override
  GridLayout get layout {
    final cached = _layoutCache;
    if (cached != null) return cached;
    final s = sheet;
    final rows = _rowCount;
    final columns = _colCount;
    List<int>? display;
    if (s.hiddenRows.isNotEmpty) {
      display = [
        for (var r = 0; r < rows; r++)
          if (!s.hiddenRows.contains(r)) r,
      ];
    }
    final defaultCol = s.defaultColWidth == null ? kDefaultColumnPx : excelWidthToPx(s.defaultColWidth!);
    final defaultRow = s.defaultRowHeight == null ? kDefaultRowPx : pointsToPx(s.defaultRowHeight!);
    final built = GridLayout(
      columnCount: columns,
      rowCount: rows,
      columnPx: (c) {
        if (s.hiddenCols.contains(c)) return 0;
        final w = s.colWidths[c];
        return w == null ? defaultCol : excelWidthToPx(w);
      },
      rowPx: (r) {
        final h = s.rowHeights[r];
        return h == null ? defaultRow : pointsToPx(h);
      },
      displayRows: display,
      scale: kBaseScale * _zoom,
      showHeadings: widget.showHeadings && s.showHeadings,
      frozenRows: math.min(_freezeRows, display?.length ?? rows),
      frozenColumns: math.min(_freezeColumns, columns),
      rtl: _sheetRtl,
    );
    _layoutCache = built;
    return built;
  }

  // ---------------------------------------------------------------------
  // Selection
  // ---------------------------------------------------------------------

  void _notifySelection() {
    widget.onSelect?.call(_sheet, _activeRow, _activeCol);
    widget.onSelectRange?.call(_sheet, _range);
  }

  /// Grows a range so it never cuts through merged cells.
  CellRange _expandForMerges(CellRange range) {
    final s = sheet;
    if (s.merges.isEmpty) return range;
    var result = range;
    var changed = true;
    while (changed) {
      changed = false;
      for (final m in s.merges) {
        if (m.intersects(result)) {
          final next = result.union(m);
          if (next != result) {
            result = next;
            changed = true;
          }
        }
      }
    }
    return result;
  }

  void _selectCell(int row, int column, {bool reveal = false}) {
    final merge = sheet.mergeAt(row, column);
    final anchorRow = merge?.top ?? row;
    final anchorCol = merge?.left ?? column;
    setState(() {
      _activeRow = anchorRow;
      _activeCol = anchorCol;
      _range = merge ?? CellRange.cell(row, column);
    });
    _repaint.value++;
    if (reveal) _ensureVisible(anchorRow, anchorCol);
    _notifySelection();
  }

  void _selectAllCells() {
    if (_editingRow != null) _commitEdit();
    final l = layout;
    _selectRange(CellRange(0, 0, l.rowOf(l.displayRowCount - 1), l.columnCount - 1));
  }

  void _selectRange(CellRange range, {int? activeRow, int? activeCol, bool reveal = false}) {
    final expanded = _expandForMerges(range);
    setState(() {
      _range = expanded;
      _activeRow = activeRow ?? expanded.top;
      _activeCol = activeCol ?? expanded.left;
      if (!_range.contains(_activeRow, _activeCol)) {
        _activeRow = expanded.top;
        _activeCol = expanded.left;
      }
    });
    _repaint.value++;
    if (reveal) _ensureVisible(_activeRow, _activeCol);
    _notifySelection();
  }

  // ---------------------------------------------------------------------
  // Editing
  // ---------------------------------------------------------------------

  TextEditingController? get _activeEditor {
    if (_editingRow != null || _formulaFocus.hasFocus) return _formulaController;
    return null;
  }

  bool get _formulaTyping {
    final editor = _activeEditor;
    if (editor == null) return false;
    return editor.text.trimLeft().startsWith('=');
  }

  /// Starts editing a cell with [value]. [focusCell] puts the cursor in the
  /// cell; the formula bar opens a session without it (and keeps its own
  /// cursor), so the cell still shows what is typed.
  void _beginEdit(int row, int column, String value, {bool focusCell = true}) {
    if (!widget.editing || _book == null) return;
    if (_editingRow == row && _editingCol == column && _editingSheet == _sheet) {
      if (focusCell) _cellFocus.requestFocus();
      return;
    }
    // Keep the keyboard up when moving straight to another cell.
    _commitEdit(keepFocus: focusCell);
    final keepSelection = _formulaController.text == value && _formulaController.selection.isValid;
    setState(() {
      _editingRow = row;
      _editingCol = column;
      _editingSheet = _sheet;
      _editingOriginal = sheet.input(row, column);
      _refStart = null;
      _refText = null;
    });
    if (!keepSelection) {
      _formulaController.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
    _repaint.value++;
    _onEditorTextChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _editingRow != row || _editingCol != column) return;
      if (focusCell) _cellFocus.requestFocus();
      _ensureVisible(row, column);
    });
  }

  void _onCellFocusChange() => _commitIfUnfocused();

  /// Moving the cursor between the cell and the formula bar keeps the edit;
  /// leaving both commits it.
  void _commitIfUnfocused() {
    if (_editingRow == null || _cellFocus.hasFocus || _formulaFocus.hasFocus) return;
    _commitEdit();
  }

  /// Ends the edit session and saves the cell when its text changed.
  void _commitEdit({bool keepFocus = false}) {
    final row = _editingRow;
    final column = _editingCol;
    if (row == null || column == null) return;
    final value = _formulaController.text;
    final original = _editingOriginal;
    final sheetIndex = _editingSheet;
    _editingRow = null;
    _editingCol = null;
    _suggestions = const [];
    _refHighlights = const [];
    if (!keepFocus) {
      if (_cellFocus.hasFocus) _cellFocus.unfocus();
      if (_formulaFocus.hasFocus) _formulaFocus.unfocus();
    }
    if (value != original && _book != null && sheetIndex < _book!.sheets.length) {
      _applyInputs(sheetIndex, {(row, column): value});
    }
    _formulaSyncedRef = '';
    if (_book != null && !_disposed) {
      final now = sheet.input(_activeRow, _activeCol);
      if (_formulaController.text != now) {
        _formulaController.value = TextEditingValue(text: now, selection: TextSelection.collapsed(offset: now.length));
      }
    }
    if (mounted && !_disposed) {
      setState(() {});
      _repaint.value++;
    }
  }

  /// Kept for the callers that commit "the formula bar": it is the same
  /// edit session as the cell.
  void _commitFormulaBar() => _commitEdit();

  /// Enter: commit and keep typing in the cell below, like Excel.
  void _commitAndMoveDown() {
    final row = _editingRow;
    final column = _editingCol;
    if (row == null || column == null) return;
    final merge = sheet.mergeAt(row, column);
    final next = (merge?.bottom ?? row) + 1;
    _commitEdit(keepFocus: true);
    _selectCell(next, column, reveal: true);
    _beginEdit(_activeRow, _activeCol, sheet.input(_activeRow, _activeCol));
  }

  /// Alt+Enter types a line break in the cell, like Excel.
  KeyEventResult _onEditorKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final enter = event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (enter && HardwareKeyboard.instance.isAltPressed) {
      _insertLineBreak();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _insertLineBreak() {
    if (!widget.editing || _book == null) return;
    if (_editingRow == null) {
      final text = sheet.input(_activeRow, _activeCol);
      _beginEdit(_activeRow, _activeCol, '$text\n');
      return;
    }
    final value = _formulaController.value;
    final sel = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(sel.start, sel.end, '\n');
    _formulaController.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: sel.start + 1));
    if (!_formulaFocus.hasFocus && !_cellFocus.hasFocus) _cellFocus.requestFocus();
    if (mounted) setState(() {});
  }

  /// Cells typed with line breaks turn on Wrap Text and their row grows to
  /// show every line, like Excel.
  void _wrapLineBreaks(int sheetIndex, Map<(int, int), String> inputs) {
    final book = _book;
    if (book == null) return;
    final model = book.sheets[sheetIndex];
    final rows = <int>{};
    inputs.forEach((cell, text) {
      if (!text.contains('\n') || text.trimLeft().startsWith('=')) return;
      final style = model.style(cell.$1, cell.$2);
      if (style?['wrap'] != true) book.applyStyle(sheetIndex, [cell], {'wrap': true});
      rows.add(cell.$1);
    });
    for (final row in rows) {
      autoFitRowForLines(model, row);
    }
  }

  void _applyInputs(int sheetIndex, Map<(int, int), String> inputs) {
    final book = _book;
    if (book == null || inputs.isEmpty) return;
    // Protected sheet: locked cells cannot change.
    if (book.sheets[sheetIndex].protection.on &&
        inputs.keys.any((cell) => book.isCellLocked(sheetIndex, cell.$1, cell.$2))) {
      _showProtectedMessage();
      _syncFormulaBarNow();
      return;
    }
    // Data validation on a typed single cell.
    if (inputs.length == 1) {
      final (row, column) = inputs.keys.first;
      final rule = validateInput(book, sheetIndex, row, column, inputs.values.first);
      if (rule != null) {
        _confirmInvalid(rule).then((accept) {
          if (accept && mounted) _commitInputs(sheetIndex, inputs);
          if (!accept) _syncFormulaBarNow();
        });
        return;
      }
    }
    _commitInputs(sheetIndex, inputs);
  }

  void _commitInputs(int sheetIndex, Map<(int, int), String> inputs) {
    final book = _book;
    if (book == null) return;
    widget.onBeforeChange?.call();
    final changes = book.setCells(sheetIndex, inputs);
    _wrapLineBreaks(sheetIndex, inputs);
    if (!_disposed) {
      _invalidate();
      if (mounted) setState(() {});
    }
    if (changes.isEmpty) return;
    if (widget.onCellsChanged != null) {
      widget.onCellsChanged!(changes);
    } else {
      inputs.forEach((cell, value) {
        widget.onEditCell?.call(sheetIndex, cell.$1, cell.$2, value);
      });
    }
  }

  void _syncFormulaBarNow() {
    _formulaSyncedRef = '';
    if (!_formulaFocus.hasFocus && _editingRow == null) _formulaController.text = sheet.input(_activeRow, _activeCol);
    if (mounted) setState(() {});
  }

  void _showProtectedMessage() {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Microsoft Excel'),
        content: const Text(
          'The cell or chart you\'re trying to change is on a protected sheet. '
          'To make a change, unprotect the sheet (REVIEW > Unprotect Sheet).',
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('OK'))],
      ),
    );
  }

  /// Excel's validation alert: Stop refuses, Warning asks, Information informs.
  Future<bool> _confirmInvalid(DvRule rule) async {
    if (!mounted) return false;
    final title = rule.errorTitle.isEmpty ? 'Microsoft Excel' : rule.errorTitle;
    final message = rule.error.isEmpty
        ? 'This value doesn\'t match the data validation restrictions defined for this cell.'
        : rule.error;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          rule.errorStyle == 'stop' ? Icons.cancel : (rule.errorStyle == 'warning' ? Icons.warning_amber : Icons.info_outline),
          color: rule.errorStyle == 'stop' ? Colors.red : (rule.errorStyle == 'warning' ? Colors.orange : Colors.blue),
        ),
        title: Text(title),
        content: Text(rule.errorStyle == 'warning' ? '$message\n\nContinue?' : message),
        actions: switch (rule.errorStyle) {
          'warning' => [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('No')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Yes')),
            ],
          'information' => [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('OK')),
            ],
          _ => [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Retry')),
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            ],
        },
      ),
    );
    return result == true;
  }

  void _syncFormulaBar() {
    if (_formulaFocus.hasFocus || _editingRow != null || _book == null) return;
    final ref = cellName(_activeRow, _activeCol);
    final value = sheet.input(_activeRow, _activeCol);
    if (_formulaSyncedRef == ref && _formulaSyncedValue == value && _formulaController.text == value) {
      return;
    }
    _formulaSyncedRef = ref;
    _formulaSyncedValue = value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _formulaFocus.hasFocus || _editingRow != null) return;
      if (_formulaController.text != value) _formulaController.text = value;
    });
  }

  void _onFormulaFocusChange() {
    if (_formulaFocus.hasFocus) {
      if (_editingRow == null && _book != null) {
        // The formula bar edits the active cell; the cell shows the text too.
        _beginEdit(_activeRow, _activeCol, _formulaController.text, focusCell: false);
      }
      _onEditorTextChanged();
    } else {
      _commitIfUnfocused();
    }
  }

  void _onEditorTextChanged() {
    if (!mounted) return;
    if (!_insertingRef) {
      // The user typed: the next tapped cell is a new reference.
      final editor = _activeEditor;
      if (editor != null && _refStart != null) {
        final end = _refStart! + (_refText?.length ?? 0);
        final cursor = editor.selection.baseOffset;
        if (cursor != end ||
            end > editor.text.length ||
            editor.text.substring(_refStart!, end) != _refText) {
          _refStart = null;
          _refText = null;
        }
      }
    }
    final editor = _activeEditor;
    var suggestions = const <String>[];
    var highlights = const <(CellRange, Color)>[];
    if (editor != null && editor.text.trimLeft().startsWith('=')) {
      final cursor = editor.selection.isValid ? editor.selection.baseOffset : editor.text.length;
      final prefix = functionPrefixAt(editor.text, cursor.clamp(0, editor.text.length));
      if (prefix != null) suggestions = suggestFunctions(prefix);
      final deps = formulaDependencies(editor.text);
      final list = <(CellRange, Color)>[];
      var i = 0;
      for (final r in deps.ranges) {
        if (r.sheet != null && r.sheet!.toLowerCase() != sheet.name.toLowerCase()) continue;
        final bottom = math.min(r.bottom, _rowCount - 1);
        list.add((CellRange(r.top, r.left, bottom, r.right), _refColors[i % _refColors.length]));
        i++;
      }
      highlights = list;
    }
    final changed = !listEquals(suggestions, _suggestions) || highlights.length != _refHighlights.length || highlights.isNotEmpty;
    _suggestions = suggestions;
    _refHighlights = highlights;
    if (changed) {
      setState(() {});
      _repaint.value++;
    }
  }

  /// Puts a cell or range reference into the formula being typed. Returns
  /// false when the cursor is not at a place a reference can go.
  bool _insertReference(CellRange range) {
    final editor = _activeEditor;
    if (editor == null) return false;
    final text = editor.text;
    final selection = editor.selection;
    var start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final ref = range.name;
    final last = _refText;
    if (_refStart != null && last != null && _refStart! + last.length == start && start <= text.length && text.substring(_refStart!, start) == last) {
      start = _refStart!;
    } else {
      if (start <= 0) return false;
      final previous = text.substring(0, start).trimRight();
      if (previous.isEmpty) return false;
      if (!'=(,;+-*/^&<>:'.contains(previous[previous.length - 1])) return false;
    }
    final next = text.replaceRange(start, end, ref);
    _insertingRef = true;
    _refStart = start;
    _refText = ref;
    editor.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + ref.length),
    );
    _insertingRef = false;
    _onEditorTextChanged();
    return true;
  }

  void _applySuggestion(String name) {
    final editor = _activeEditor;
    if (editor == null) return;
    final text = editor.text;
    final cursor = editor.selection.isValid ? editor.selection.baseOffset : text.length;
    final before = text.substring(0, cursor);
    final m = RegExp(r'([A-Za-z][A-Za-z0-9.]*)$').firstMatch(before);
    final start = m?.start ?? cursor;
    final insert = '$name(';
    final next = text.replaceRange(start, cursor, insert);
    editor.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
    if (_formulaFocus.hasFocus) {
      _formulaFocus.requestFocus();
    } else {
      _cellFocus.requestFocus();
    }
  }

  // ---------------------------------------------------------------------
  // Scrolling and zoom
  // ---------------------------------------------------------------------

  void _scrollTo(double x, double y) {
    if (_book == null) return;
    var l = layout;
    var maxX = l.maxScrollX(_viewport);
    var maxY = l.maxScrollY(_viewport);
    // Grow the sheet as the user scrolls toward its end, like Excel.
    if (y > maxY - 300 && _rowCount < widget.maxRows) {
      _extraRows += 200;
      _layoutCache = null;
      l = layout;
      maxY = l.maxScrollY(_viewport);
    }
    if (x > maxX - 300 && _colCount < widget.maxColumns) {
      _extraCols += 10;
      _layoutCache = null;
      l = layout;
      maxX = l.maxScrollX(_viewport);
    }
    _scrollX = x.clamp(0.0, maxX).toDouble();
    _scrollY = y.clamp(0.0, maxY).toDouble();
    _repaint.value++;
  }

  void _onExternalZoom() {
    final value = widget.zoomNotifier?.value;
    if (value != null && (value - _zoom).abs() > 0.001) _setZoom(value);
  }

  void _setZoom(double value, {Offset? focal}) {
    if (_book == null) return;
    final next = value.clamp(kMinGridZoom, kMaxGridZoom).toDouble();
    if ((next - _zoom).abs() < 0.0005) return;
    final old = layout;
    final f = focal ?? Offset(_viewport.width / 2, _viewport.height / 2);
    final fx = _logicalX(f.dx);
    final baseX = (fx - old.headerWidth - old.frozenWidth + _scrollX) / old.scale;
    final baseY = (f.dy - old.headerHeight - old.frozenHeight + _scrollY) / old.scale;
    _zoom = next;
    _layoutCache = null;
    final l = layout;
    _scrollTo(
      baseX * l.scale - (fx - l.headerWidth - l.frozenWidth),
      baseY * l.scale - (f.dy - l.headerHeight - l.frozenHeight),
    );
    final notifier = widget.zoomNotifier;
    if (notifier != null && (notifier.value - next).abs() > 0.0005) notifier.value = next;
    if (_editingRow != null) setState(() {});
  }

  double _logicalX(double x) => _sheetRtl ? _viewport.width - x : x;

  void _ensureVisible(int row, int column) {
    if (_book == null || _viewport == Size.zero) return;
    final l = layout;
    final d = l.displayAtOrAfter(row);
    var x = _scrollX;
    var y = _scrollY;
    if (column >= l.frozenColumns) {
      final left = l.colStart(column) - l.frozenWidth;
      final right = l.colStart(column + 1) - l.frozenWidth;
      final visible = _viewport.width - l.headerWidth - l.frozenWidth;
      if (left < x) x = left;
      if (right > x + visible) x = right - visible;
    }
    if (d >= l.frozenRows) {
      final top = l.rowStart(d) - l.frozenHeight;
      final bottom = l.rowStart(d + 1) - l.frozenHeight;
      final visible = _viewport.height - l.headerHeight - l.frozenHeight;
      if (top < y) y = top;
      if (bottom > y + visible) y = bottom - visible;
    }
    if (x != _scrollX || y != _scrollY) _scrollTo(x, y);
  }

  void _startFling(Offset velocity) {
    final vx = _sheetRtl ? velocity.dx : -velocity.dx;
    final vy = -velocity.dy;
    if (vx.abs() < 50 && vy.abs() < 50) return;
    _flingX = FrictionSimulation(0.135, _scrollX, vx);
    _flingY = FrictionSimulation(0.135, _scrollY, vy);
    _ticker.stop();
    _ticker.start();
  }

  void _stopFling() {
    if (_ticker.isActive) _ticker.stop();
    _flingX = null;
    _flingY = null;
  }

  void _onFlingTick(Duration elapsed) {
    final fx = _flingX;
    final fy = _flingY;
    if (fx == null || fy == null) {
      _ticker.stop();
      return;
    }
    final t = elapsed.inMicroseconds / 1e6;
    final beforeX = _scrollX;
    final beforeY = _scrollY;
    _scrollTo(fx.x(t), fy.x(t));
    final stuck = (_scrollX == beforeX && _scrollY == beforeY && t > 0.05);
    if ((fx.isDone(t) && fy.isDone(t)) || stuck) _stopFling();
  }

  // ---------------------------------------------------------------------
  // Hit testing and gestures
  // ---------------------------------------------------------------------

  _Hit _hitTest(Offset position) {
    final l = layout;
    final x = _logicalX(position.dx);
    final y = position.dy;
    final inHeaderRow = y < l.headerHeight;
    final inHeaderCol = x < l.headerWidth;
    if (inHeaderRow && inHeaderCol) return const _Hit(_HitKind.corner, 0, 0);
    if (inHeaderRow) {
      final c = l.columnAtScreen(x, _scrollX);
      final right = l.xOf(c + 1, _scrollX);
      final left = l.xOf(c, _scrollX);
      int? resize;
      if ((right - x).abs() <= 10) {
        resize = c;
      } else if ((x - left).abs() <= 10 && c > 0) {
        resize = c - 1;
      }
      return _Hit(_HitKind.columnHeader, 0, c, resizeColumn: resize);
    }
    final d = l.displayRowAtScreen(y, _scrollY);
    final row = l.rowOf(d);
    if (inHeaderCol) {
      final bottom = l.yOf(d + 1, _scrollY);
      final top = l.yOf(d, _scrollY);
      int? resize;
      if ((bottom - y).abs() <= 8) {
        resize = row;
      } else if ((y - top).abs() <= 8 && d > 0) {
        resize = l.rowOf(d - 1);
      }
      return _Hit(_HitKind.rowHeader, math.max(0, row), 0, resizeRow: resize);
    }
    final c = l.columnAtScreen(x, _scrollX);
    return _Hit(_HitKind.cell, math.max(0, row), c);
  }

  /// Which selection handle (0 = top-left, 1 = bottom-right) is under the
  /// finger, or null.
  int? _handleAt(Offset position) {
    final l = layout;
    final dTop = l.displayAtOrAfter(_range.top);
    final dBottom = l.displayAtOrBefore(_range.bottom);
    final topLeft = Offset(_screenX(l.xOf(_range.left, _scrollX)), l.yOf(dTop, _scrollY));
    final bottomRight = Offset(_screenX(l.xOf(_range.right + 1, _scrollX)), l.yOf(dBottom + 1, _scrollY));
    if (!showFillHandle && (position - bottomRight).distance <= 24) return 1;
    if ((position - topLeft).distance <= 24) return 0;
    return null;
  }

  double _screenX(double logicalX) => _sheetRtl ? _viewport.width - logicalX : logicalX;

  bool _fillHandleHit(Offset position) {
    final l = layout;
    final dBottom = l.displayAtOrBefore(_range.bottom);
    final corner = Offset(_screenX(l.xOf(_range.right + 1, _scrollX)), l.yOf(dBottom + 1, _scrollY));
    // The square is small; its touch target is a 22 px radius around it.
    return (position - corner).distance <= 22;
  }

  /// The AutoFilter header button under [position]: column, or null.
  int? _filterButtonAt(Offset position) {
    final filter = sheet.autoFilter;
    if (filter == null) return null;
    final hit = _hitTest(position);
    if (hit.kind != _HitKind.cell || hit.row != filter.range.top) return null;
    if (hit.column < filter.range.left || hit.column > filter.range.right) return null;
    final l = layout;
    final d = l.displayOf(hit.row);
    if (d < 0) return null;
    final size = math.min(l.rowHeight(d) - 2, 18.0 * l.scale);
    final right = _screenX(l.xOf(hit.column + 1, _scrollX));
    final dx = _sheetRtl ? position.dx - right : right - position.dx;
    return dx >= -4 && dx <= size + 8 ? hit.column : null;
  }

  bool _onDropdownButton(Offset position) {
    final cell = dropdownCell;
    if (cell == null) return false;
    final l = layout;
    final d = l.displayOf(cell.$1);
    if (d < 0) return false;
    final x = _logicalX(position.dx);
    final x1 = l.xOf(cell.$2 + 1, _scrollX);
    final y0 = l.yOf(d, _scrollY), y1 = l.yOf(d + 1, _scrollY);
    final size = (y1 - y0).clamp(14.0, 26.0);
    return x >= x1 - 2 && x <= x1 + size + 6 && position.dy >= y0 - 4 && position.dy <= y1 + 4;
  }

  void _onTapUp(TapUpDetails details) {
    if (_book == null) return;
    _stopFling();
    if (_selectedObject != null) _selectObject(null);
    if (widget.onValidationList != null && _onDropdownButton(details.localPosition)) {
      widget.onValidationList!(_sheet, _activeRow, _activeCol);
      return;
    }
    final filterColumn = widget.onFilterButton == null ? null : _filterButtonAt(details.localPosition);
    if (filterColumn != null) {
      _commitEdit();
      widget.onFilterButton!(_sheet, filterColumn, details.globalPosition);
      return;
    }
    final hit = _hitTest(details.localPosition);
    if (hit.kind == _HitKind.cell && _formulaTyping) {
      final merge = sheet.mergeAt(hit.row, hit.column);
      if (_insertReference(merge ?? CellRange.cell(hit.row, hit.column))) return;
    }
    final wasEditing = _editingRow != null;
    if (_editingRow != null) _commitEdit();
    if (_formulaFocus.hasFocus) {
      _commitFormulaBar();
      _formulaFocus.unfocus();
    }
    final l = layout;
    final lastRow = l.rowOf(l.displayRowCount - 1);
    switch (hit.kind) {
      case _HitKind.corner:
        _selectRange(CellRange(0, 0, lastRow, l.columnCount - 1));
      case _HitKind.columnHeader:
        _selectRange(CellRange(0, hit.column, lastRow, hit.column), activeRow: l.rowOf(0), activeCol: hit.column);
      case _HitKind.rowHeader:
        _selectRange(CellRange(hit.row, 0, hit.row, l.columnCount - 1), activeRow: hit.row, activeCol: 0);
      case _HitKind.cell:
        final merge = sheet.mergeAt(hit.row, hit.column);
        final row = merge?.top ?? hit.row;
        final column = merge?.left ?? hit.column;
        final wasActive = !wasEditing &&
            _activeRow == row &&
            _activeCol == column &&
            (_range.isSingle || _range == merge);
        _selectCell(row, column);
        if (wasActive) {
          final link = sheet.link(row, column);
          if (link != null && link.isNotEmpty && sheet.value(row, column).isEmpty) {
            _openCellLink(link);
          } else if (widget.editing) {
            _beginEdit(row, column, sheet.input(row, column));
          } else if (link != null && link.isNotEmpty) {
            _openCellLink(link);
          }
        }
    }
  }

  void _onLongPressStart(LongPressStartDetails details) {
    if (_book == null) return;
    _stopFling();
    final hit = _hitTest(details.localPosition);
    HapticFeedback.selectionClick();
    final l = layout;
    final lastRow = l.rowOf(l.displayRowCount - 1);
    switch (hit.kind) {
      case _HitKind.cell:
        if (_formulaTyping) {
          _dragAnchor = (hit.row, hit.column);
          if (_insertReference(CellRange.cell(hit.row, hit.column))) {
            _drag = _Drag.reference;
            break;
          }
        }
        if (_editingRow != null) _commitEdit();
        _dragAnchor = (hit.row, hit.column);
        _drag = _Drag.range;
        _selectCell(hit.row, hit.column);
      case _HitKind.columnHeader:
        _dragAnchor = (0, hit.column);
        _drag = _Drag.columns;
        _selectRange(CellRange(0, hit.column, lastRow, hit.column), activeRow: l.rowOf(0), activeCol: hit.column);
      case _HitKind.rowHeader:
        _dragAnchor = (hit.row, 0);
        _drag = _Drag.rows;
        _selectRange(CellRange(hit.row, 0, hit.row, l.columnCount - 1), activeRow: hit.row, activeCol: 0);
      case _HitKind.corner:
        break;
    }
    _startAutoScroll(details.localPosition);
  }

  void _onLongPressMove(LongPressMoveUpdateDetails details) {
    _autoScrollPoint = details.localPosition;
    _dragTo(details.localPosition);
  }

  void _onLongPressEnd(LongPressEndDetails details) => _endDrag();

  void _endDrag() {
    _stopAutoScroll();
    if (_drag == _Drag.range ||
        _drag == _Drag.handle ||
        _drag == _Drag.columns ||
        _drag == _Drag.rows) {
      _notifySelection();
    }
    _drag = _Drag.none;
  }

  /// Extends the drag selection (or reference) to the cell under [position].
  void _dragTo(Offset position) {
    final anchor = _dragAnchor;
    if (anchor == null || _book == null) return;
    final l = layout;
    final clamped = Offset(
      position.dx.clamp(0.0, _viewport.width - 1),
      position.dy.clamp(l.headerHeight + 1, _viewport.height - 1),
    );
    final hit = _hitTest(Offset(
      _sheetRtl
          ? math.min(clamped.dx, _viewport.width - l.headerWidth - 1)
          : math.max(clamped.dx, l.headerWidth + 1),
      clamped.dy,
    ));
    final lastRow = l.rowOf(l.displayRowCount - 1);
    switch (_drag) {
      case _Drag.range || _Drag.handle:
        final next = _expandForMerges(CellRange.between(anchor.$1, anchor.$2, hit.row, hit.column));
        if (next != _range) {
          setState(() {
            _range = next;
            if (!_range.contains(_activeRow, _activeCol)) {
              _activeRow = anchor.$1;
              _activeCol = anchor.$2;
            }
          });
          _repaint.value++;
          widget.onSelectRange?.call(_sheet, _range);
        }
      case _Drag.fill:
        final r = _range;
        CellRange next;
        final below = hit.row > r.bottom ? hit.row - r.bottom : 0;
        final above = hit.row < r.top ? r.top - hit.row : 0;
        final right = hit.column > r.right ? hit.column - r.right : 0;
        final left = hit.column < r.left ? r.left - hit.column : 0;
        final vertical = math.max(below, above);
        final horizontal = math.max(right, left);
        if (vertical == 0 && horizontal == 0) {
          next = r;
        } else if (vertical >= horizontal) {
          next = below > 0 ? CellRange(r.top, r.left, hit.row, r.right) : CellRange(hit.row, r.left, r.bottom, r.right);
        } else {
          next = right > 0 ? CellRange(r.top, r.left, r.bottom, hit.column) : CellRange(r.top, hit.column, r.bottom, r.right);
        }
        if (next != _fillPreview) {
          setState(() => _fillPreview = next);
          _repaint.value++;
        }
      case _Drag.reference:
        _insertReference(CellRange.between(anchor.$1, anchor.$2, hit.row, hit.column));
      case _Drag.columns:
        final next = CellRange(0, math.min(anchor.$2, hit.column), lastRow, math.max(anchor.$2, hit.column));
        if (next != _range) {
          setState(() => _range = next);
          _repaint.value++;
        }
      case _Drag.rows:
        final next = CellRange(math.min(anchor.$1, hit.row), 0, math.max(anchor.$1, hit.row), l.columnCount - 1);
        if (next != _range) {
          setState(() => _range = next);
          _repaint.value++;
        }
      default:
        break;
    }
  }

  void _startAutoScroll(Offset position) {
    _autoScrollPoint = position;
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 30), (_) {
      final p = _autoScrollPoint;
      if (p == null || _drag == _Drag.none || _drag == _Drag.pan || _drag == _Drag.pinch) return;
      if (_drag == _Drag.resizeColumn || _drag == _Drag.resizeRow) return;
      final l = layout;
      const edge = 32.0;
      var dx = 0.0;
      var dy = 0.0;
      final x = _logicalX(p.dx);
      if (x > _viewport.width - edge) dx = 14;
      if (x < l.headerWidth + l.frozenWidth + edge && x >= l.headerWidth) dx = -14;
      if (p.dy > _viewport.height - edge) dy = 14;
      if (p.dy < l.headerHeight + l.frozenHeight + edge && p.dy >= l.headerHeight) dy = -14;
      if (dx == 0 && dy == 0) return;
      _scrollTo(_scrollX + dx, _scrollY + dy);
      _dragTo(p);
    });
  }

  void _stopAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _autoScrollPoint = null;
  }

  void _onScaleStart(ScaleStartDetails details) {
    if (_book == null) return;
    _stopFling();
    if (details.pointerCount >= 2) {
      _drag = _Drag.pinch;
      _pinchStartZoom = _zoom;
      return;
    }
    // Hit-test where the finger went down, not where the drag was
    // recognized (that is past the touch slop).
    final p = _lastDown ?? details.localFocalPoint;
    if (showFillHandle && _drag == _Drag.none && _fillHandleHit(p)) {
      _drag = _Drag.fill;
      _dragAnchor = (_range.top, _range.left);
      _startAutoScroll(p);
      return;
    }
    final handle = _handleAt(p);
    if (handle != null && _drag == _Drag.none) {
      // The fixed corner is the one opposite the handle being dragged.
      _dragAnchor = handle == 1 ? (_range.top, _range.left) : (_range.bottom, _range.right);
      _drag = _Drag.handle;
      _startAutoScroll(p);
      return;
    }
    final hit = _hitTest(p);
    final l = layout;
    if (hit.kind == _HitKind.columnHeader && hit.resizeColumn != null && widget.editing) {
      _drag = _Drag.resizeColumn;
      widget.onBeforeChange?.call();
      _resizeIndex = hit.resizeColumn!;
      _resizeStartPx = l.colWidth(_resizeIndex) / l.scale;
      _resizeStartPos = _logicalX(p.dx);
      return;
    }
    if (hit.kind == _HitKind.rowHeader && hit.resizeRow != null && widget.editing) {
      _drag = _Drag.resizeRow;
      widget.onBeforeChange?.call();
      _resizeIndex = hit.resizeRow!;
      final d = l.displayOf(_resizeIndex);
      _resizeStartPx = (d < 0 ? kDefaultRowPx * l.scale : l.rowHeight(d)) / l.scale;
      _resizeStartPos = p.dy;
      return;
    }
    _drag = _Drag.pan;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    switch (_drag) {
      case _Drag.pinch:
        if (details.pointerCount < 2) return;
        _setZoom(_pinchStartZoom * details.scale, focal: details.localFocalPoint);
      case _Drag.pan:
        if (details.pointerCount >= 2) {
          _drag = _Drag.pinch;
          _pinchStartZoom = _zoom / (details.scale == 0 ? 1 : details.scale);
          return;
        }
        final delta = details.focalPointDelta;
        _scrollTo(_scrollX + (_sheetRtl ? delta.dx : -delta.dx), _scrollY - delta.dy);
      case _Drag.handle:
        _autoScrollPoint = details.localFocalPoint;
        _dragTo(details.localFocalPoint);
      case _Drag.fill:
        _autoScrollPoint = details.localFocalPoint;
        _dragTo(details.localFocalPoint);
      case _Drag.resizeColumn:
        final l = layout;
        final delta = (_logicalX(details.localFocalPoint.dx) - _resizeStartPos) / l.scale;
        final px = math.max(6.0, _resizeStartPx + delta);
        sheet.colWidths[_resizeIndex] = double.parse(pxToExcelWidth(px).toStringAsFixed(2));
        _invalidate();
      case _Drag.resizeRow:
        final l = layout;
        final delta = (details.localFocalPoint.dy - _resizeStartPos) / l.scale;
        final px = math.max(6.0, _resizeStartPx + delta);
        sheet.rowHeights[_resizeIndex] = double.parse(pxToPoints(px).toStringAsFixed(2));
        _invalidate();
      default:
        break;
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    switch (_drag) {
      case _Drag.pan:
        _startFling(details.velocity.pixelsPerSecond);
      case _Drag.handle:
        _endDrag();
        return;
      case _Drag.fill:
        _stopAutoScroll();
        final preview = _fillPreview;
        final source = _range;
        _drag = _Drag.none;
        setState(() => _fillPreview = null);
        _repaint.value++;
        if (preview != null && preview != source) {
          widget.onFill?.call(_sheet, source, preview);
          _selectRange(preview);
        }
        return;
      case _Drag.resizeColumn || _Drag.resizeRow:
        if (_drag == _Drag.resizeColumn) {
          final width = sheet.colWidths[_resizeIndex];
          if (width != null) widget.onResizeColumn?.call(_sheet, _resizeIndex, width);
        } else {
          final height = sheet.rowHeights[_resizeIndex];
          if (height != null) widget.onResizeRow?.call(_sheet, _resizeIndex, height);
        }
        _drag = _Drag.none;
        return;
      default:
        break;
    }
    if (_drag != _Drag.range && _drag != _Drag.reference && _drag != _Drag.columns && _drag != _Drag.rows) {
      _drag = _Drag.none;
    }
  }

  // ---------------------------------------------------------------------
  // Misc actions
  // ---------------------------------------------------------------------

  Future<void> _openCellLink(String? link) async {
    if (link == null || link.isEmpty) return;
    final uri = Uri.tryParse(link);
    if (uri == null) return;
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn\'t open link')));
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn\'t open link')));
    }
  }

  void _onFindRequest() {
    final query = widget.findNotifier?.value?.trim().toLowerCase() ?? '';
    if (query.isEmpty || _book == null) return;
    final s = sheet;
    final rows = s.usedRows;
    final columns = math.max(1, s.usedColumns);
    final total = rows * columns;
    var found = -1;
    if (total > 0) {
      final start = _activeRow * columns + _activeCol + 1;
      for (var step = 0; step < total; step++) {
        final index = (start + step) % total;
        final r = index ~/ columns;
        final c = index % columns;
        if (s.value(r, c).toLowerCase().contains(query)) {
          found = index;
          break;
        }
      }
    }
    widget.findNotifier?.value = null;
    if (found < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No matches found')));
      return;
    }
    _commitEdit();
    _selectCell(found ~/ columns, found % columns, reveal: true);
  }

  Future<void> _openGoTo() async {
    final controller = TextEditingController(text: _range.name);
    final target = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Go To'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(labelText: 'Reference (e.g. B7 or A1:C5)'),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text), child: const Text('OK')),
        ],
      ),
    );
    controller.dispose();
    if (target == null || !mounted) return;
    final range = CellRange.tryParse(target.trim().toUpperCase());
    if (range == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a valid reference (e.g. B7)')));
      return;
    }
    final limited = CellRange(
      math.min(range.top, widget.maxRows - 1),
      math.min(range.left, widget.maxColumns - 1),
      math.min(range.bottom, widget.maxRows - 1),
      math.min(range.right, widget.maxColumns - 1),
    );
    if (limited.bottom >= _rowCount) {
      _extraRows += limited.bottom - _rowCount + 50;
      _invalidate();
    }
    if (limited.right >= _colCount) {
      _extraCols += limited.right - _colCount + 5;
      _invalidate();
    }
    _selectRange(limited, reveal: true);
  }

  void _switchSheet(int index) {
    _commitEdit();
    if (_formulaFocus.hasFocus) {
      _commitFormulaBar();
      _formulaFocus.unfocus();
    }
    setState(() {
      _sheet = index;
      _activeRow = 0;
      _activeCol = 0;
      _range = const CellRange.cell(0, 0);
      _scrollX = 0;
      _scrollY = 0;
      _extraRows = 0;
      _extraCols = 0;
      _selectedObject = null;
      _invalidate();
    });
    _notifySelection();
  }

  /// Sum / Average / Count of the selection, like Excel's status bar.
  /// Excel's status bar figures for the selection: Count of non-empty
  /// cells, and Average/Sum when some are numbers. Null for one cell.
  ({int count, String? average, String? sum})? _selectionSummary() {
    final range = _range;
    if (range.cellCount < 2) return null;
    final s = sheet;
    final bottom = math.min(range.bottom, s.usedRows - 1);
    var count = 0;
    var numbers = 0;
    var sum = 0.0;
    var visited = 0;
    for (var r = range.top; r <= bottom; r++) {
      final cells = s.rows[r];
      final right = math.min(range.right, cells.length - 1);
      for (var c = range.left; c <= right; c++) {
        if (++visited > 500000) break;
        final v = cells[c];
        if (v.isEmpty) continue;
        count++;
        final n = parseNumber(v);
        if (n != null) {
          numbers++;
          sum += n;
        }
      }
    }
    if (count == 0) return null;
    String fmt(double v) => formatCellDisplay(formatNumber(v), null);
    if (numbers == 0) return (count: count, average: null, sum: null);
    return (count: count, average: fmt(sum / numbers), sum: fmt(sum));
  }

  // ---------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (_error != null) {
      content = _placeholder(context, _error!);
    } else if (_book == null) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_book!.sheets.isEmpty) {
      content = _placeholder(context, 'This workbook has no sheets');
    } else {
      content = _excel(context);
    }
    final height = widget.height;
    if (height == null) return content;
    return SizedBox(height: height, child: content);
  }

  Widget _placeholder(BuildContext context, String message) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDEBE5)),
      ),
      child: Center(child: Text(message, style: Theme.of(context).textTheme.bodySmall)),
    );
  }

  Widget _excel(BuildContext context) {
    _syncFormulaBar();
    final book = _book!;
    final summary = _selectionSummary();
    return TextFieldTapRegion(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showFormulaBar) _formulaBar(),
          if (_suggestions.isNotEmpty) _suggestionBar(),
          const SizedBox(height: 6),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: kGridLine),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final size = constraints.biggest;
                        if (size != _viewport) {
                          final first = _viewport == Size.zero;
                          _viewport = size;
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (!mounted) return;
                            _scrollTo(_scrollX, _scrollY);
                            if (_editingRow != null) _ensureVisible(_editingRow!, _editingCol!);
                            if (first) setState(() {});
                          });
                        }
                        return Stack(
                          clipBehavior: Clip.hardEdge,
                          children: [
                            Positioned.fill(
                              child: Listener(
                                onPointerDown: (event) {
                                  _stopFling();
                                  _lastDown = event.localPosition;
                                },
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  dragStartBehavior: DragStartBehavior.down,
                                  onTapUp: _onTapUp,
                                  onLongPressStart: _onLongPressStart,
                                  onLongPressMoveUpdate: _onLongPressMove,
                                  onLongPressEnd: _onLongPressEnd,
                                  onScaleStart: _onScaleStart,
                                  onScaleUpdate: _onScaleUpdate,
                                  onScaleEnd: _onScaleEnd,
                                  child: RepaintBoundary(
                                    child: CustomPaint(
                                      painter: GridPainter(this, repaint: _repaint),
                                      size: Size.infinite,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (widget.objectBuilder != null && sheet.objects.isNotEmpty)
                              Positioned.fill(
                                child: ValueListenableBuilder<int>(
                                  valueListenable: _repaint,
                                  builder: (context, _, __) => Stack(clipBehavior: Clip.none, children: [_objectsLayer(context)]),
                                ),
                              ),
                            Positioned.fill(
                              child: ValueListenableBuilder<int>(
                                valueListenable: _repaint,
                                builder: (context, _, __) => Stack(clipBehavior: Clip.none, children: [_cellPopup()]),
                              ),
                            ),
                            if (_editingRow != null)
                              Positioned.fill(
                                child: ListenableBuilder(
                                  listenable: Listenable.merge([_repaint, _formulaController]),
                                  builder: (context, _) => Stack(clipBehavior: Clip.none, children: [_cellEditor()]),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          _sheetBar(book),
          _statusBar(summary),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Floating objects (charts, text boxes, pictures)
  // ---------------------------------------------------------------------

  Rect _objectContentRect(Anchor a) {
    final l = layout;
    double emu(int v) => v / 9525 * l.scale;
    final left = l.colStart(a.fromCol) + emu(a.fromColOff);
    final top = l.rowStart(l.displayAtOrAfter(a.fromRow)) + emu(a.fromRowOff);
    final right = l.colStart(a.toCol) + emu(a.toColOff);
    final bottom = l.rowStart(l.displayAtOrAfter(a.toRow)) + emu(a.toRowOff);
    return Rect.fromLTRB(left, top, math.max(right, left + 24), math.max(bottom, top + 24));
  }

  Anchor _anchorFor(Rect content) {
    final l = layout;
    int toEmu(double px) => (px / l.scale * 9525).round();
    final c0 = l.colAt(math.max(0, content.left));
    final d0 = l.rowAt(math.max(0, content.top));
    final c1 = l.colAt(math.max(0, content.right));
    final d1 = l.rowAt(math.max(0, content.bottom));
    return Anchor(
      c0,
      l.rowOf(d0),
      c1,
      l.rowOf(d1),
      fromColOff: toEmu(content.left - l.colStart(c0)),
      fromRowOff: toEmu(content.top - l.rowStart(d0)),
      toColOff: toEmu(content.right - l.colStart(c1)),
      toRowOff: toEmu(content.bottom - l.rowStart(d1)),
    );
  }

  Widget _objectsLayer(BuildContext context) {
    final l = layout;
    final objects = sheet.objects;
    final children = <Widget>[];
    for (var i = 0; i < objects.length; i++) {
      final o = objects[i];
      final content = _objectContentRect(o.anchor);
      final left = content.left - _scrollX;
      final top = content.top - _scrollY;
      final screenLeft = _sheetRtl ? _viewport.width - l.headerWidth - left - content.width : left;
      final selected = _selectedObject == i;
      children.add(Positioned(
        left: screenLeft,
        top: top,
        width: content.width,
        height: content.height,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _selectObject(selected ? null : i),
          onPanStart: widget.editing
              ? (d) {
                  if (_selectedObject != i) _selectObject(i);
                  _objectDragStart = d.globalPosition;
                  _objectStartAnchor = o.anchor.clone();
                  _objectResizing = false;
                  widget.onBeforeChange?.call();
                  setState(() {});
                }
              : null,
          onPanUpdate: widget.editing ? (d) => _moveObject(i, d.globalPosition) : null,
          onPanEnd: widget.editing ? (_) => widget.onObjectsChanged?.call() : null,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: selected ? kExcelGreen : Colors.transparent, width: selected ? 2 : 0),
            ),
            child: widget.objectBuilder!(context, o, _sheet),
          ),
        ),
      ));
      if (selected && widget.editing) {
        children.add(Positioned(
          left: _sheetRtl ? screenLeft - 12 : screenLeft + content.width - 12,
          top: top + content.height - 12,
          width: 24,
          height: 24,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) {
              _objectDragStart = d.globalPosition;
              _objectStartAnchor = o.anchor.clone();
              _objectResizing = true;
              widget.onBeforeChange?.call();
            },
            onPanUpdate: (d) => _moveObject(i, d.globalPosition),
            onPanEnd: (_) => widget.onObjectsChanged?.call(),
            child: Center(
              child: Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: kExcelGreen, width: 2),
                ),
              ),
            ),
          ),
        ));
      }
    }
    return Positioned(
      left: _sheetRtl ? 0 : l.headerWidth,
      right: _sheetRtl ? l.headerWidth : 0,
      top: l.headerHeight,
      bottom: 0,
      child: ClipRect(child: Stack(clipBehavior: Clip.none, children: children)),
    );
  }

  void _moveObject(int index, Offset global) {
    final start = _objectDragStart;
    final anchor = _objectStartAnchor;
    if (start == null || anchor == null || index >= sheet.objects.length) return;
    var delta = global - start;
    if (_sheetRtl) delta = Offset(-delta.dx, delta.dy);
    final rect = _objectContentRect(anchor);
    final next = _objectResizing
        ? Rect.fromLTWH(rect.left, rect.top, math.max(30, rect.width + delta.dx), math.max(24, rect.height + delta.dy))
        : rect.shift(delta);
    if (next.left < 0 || next.top < 0) return;
    sheet.objects[index].anchor = _anchorFor(next);
    final o = sheet.objects[index];
    if (o.rawXml != null && o.kind == 'textbox') {
      // Kept text boxes are written back from the model once moved.
    }
    _repaint.value++;
  }

  // ---------------------------------------------------------------------
  // Note / input message popup next to the active cell
  // ---------------------------------------------------------------------

  Widget _cellPopup() {
    if (_book == null || _editingRow != null || _drag != _Drag.none) return const SizedBox.shrink();
    final s = sheet;
    final note = s.note(_activeRow, _activeCol);
    final rule = s.validationAt(_activeRow, _activeCol);
    final prompt = widget.editing && rule != null && rule.showInput && (rule.prompt.isNotEmpty || rule.promptTitle.isNotEmpty);
    if (note == null && !prompt) return const SizedBox.shrink();
    final l = layout;
    final d = l.displayOf(_activeRow);
    if (d < 0) return const SizedBox.shrink();
    final x = l.xOf(_activeCol + 1, _scrollX) + 6;
    final y = l.yOf(d, _scrollY);
    if (y < l.headerHeight - 4 || y > _viewport.height - 20) return const SizedBox.shrink();
    const width = 190.0;
    var left = _sheetRtl ? _viewport.width - x - width : x;
    left = left.clamp(4.0, math.max(4.0, _viewport.width - width - 4));
    return Positioned(
      left: left,
      top: y,
      width: width,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: note != null ? const Color(0xFFFFFFE1) : Colors.white,
            border: Border.all(color: const Color(0xFF8A8A8A)),
            boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(1, 2))],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (note != null && note.author.isNotEmpty)
                Text('${note.author}:', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
              if (note != null) Text(note.text, style: const TextStyle(fontSize: 11.5)),
              if (note == null && rule!.promptTitle.isNotEmpty)
                Text(rule.promptTitle, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
              if (note == null && rule!.prompt.isNotEmpty) Text(rule.prompt, style: const TextStyle(fontSize: 11.5)),
            ],
          ),
        ),
      ),
    );
  }

  /// The in-cell editor: drawn exactly like the cell (font, size, colour,
  /// alignment and padding at the current zoom), over the cell, with only
  /// the green active-cell border. Long text grows it over empty neighbours
  /// (to the right, or to the left in a right-to-left sheet), like Excel.
  Widget _cellEditor() {
    final row = _editingRow;
    final column = _editingCol;
    final controller = _cellController;
    if (row == null || column == null || controller == null || _book == null || _editingSheet != _sheet) {
      return const SizedBox.shrink();
    }
    final l = layout;
    final s = sheet;
    final merge = s.mergeAt(row, column);
    final range = merge ?? CellRange.cell(row, column);
    final dTop = l.displayAtOrAfter(range.top);
    final dBottom = l.displayAtOrBefore(range.bottom);
    if (dBottom < dTop) return const SizedBox.shrink();
    final top = l.yOf(dTop, _scrollY);
    final bottom = l.yOf(dBottom + 1, _scrollY);
    var left = l.xOf(range.left, _scrollX);
    var right = l.xOf(range.right + 1, _scrollX);
    final style = s.style(row, column);
    final scale = l.scale;
    final text = controller.text;
    final textStyle = editorTextStyle(style, scale);
    final pad = 2.5 * scale;
    final indent = ((style?['indent'] as num?)?.toDouble() ?? 0) * 9 * scale;
    final wrap = style?['wrap'] == true || text.contains('\n');
    final align = editorAlignment(text, style, isText: s.textCells.contains(cellName(row, column)));
    final direction = isRtlText(text) ? TextDirection.rtl : TextDirection.ltr;
    final measure = TextPainter(
      text: TextSpan(text: text.isEmpty ? ' ' : text, style: textStyle),
      textDirection: direction,
      maxLines: wrap ? null : 1,
    )..layout(maxWidth: wrap ? math.max(1.0, right - left - pad * 2 - indent) : double.infinity);
    if (!wrap && merge == null) {
      // Grow over empty neighbours while the text does not fit.
      final need = measure.width + pad * 2 + indent + 2;
      bool empty(int c) => s.input(row, c).isEmpty && s.mergeAt(row, c) == null;
      var after = column + 1;
      var before = column - 1;
      var grew = true;
      while (right - left < need && grew) {
        grew = false;
        if (align <= 0 && after < l.columnCount && empty(after)) {
          right = l.xOf(after + 1, _scrollX);
          after++;
          grew = true;
        }
        if (align >= 0 && right - left < need && before >= 0 && empty(before)) {
          left = l.xOf(before, _scrollX);
          before--;
          grew = true;
        }
      }
    }
    final cellHeight = bottom - top;
    final height = wrap ? math.max(cellHeight, measure.height + pad * 1.2) : cellHeight;
    final width = right - left;
    final screenLeft = _sheetRtl ? _viewport.width - right : left;
    // Logical start is the screen left in a left-to-right sheet.
    final startIsLeft = !_sheetRtl;
    final TextAlign textAlign;
    if (align == 0) {
      textAlign = TextAlign.center;
    } else if ((align < 0) == startIsLeft) {
      textAlign = TextAlign.left;
    } else {
      textAlign = TextAlign.right;
    }
    final padLeft = pad + (textAlign == TextAlign.left ? indent : 0);
    final padRight = pad + (textAlign == TextAlign.right ? indent : 0);
    final Alignment vertical;
    final EdgeInsets vPad;
    if (!wrap && measure.height > cellHeight) {
      vertical = Alignment.center;
      vPad = EdgeInsets.zero;
    } else {
      switch (style?['valign']) {
        case 'top':
          vertical = Alignment.topCenter;
          vPad = EdgeInsets.only(top: pad * 0.6);
        case 'center':
          vertical = Alignment.center;
          vPad = EdgeInsets.zero;
        default:
          vertical = wrap ? Alignment.topCenter : Alignment.bottomCenter;
          vPad = wrap ? EdgeInsets.only(top: pad * 0.6) : EdgeInsets.only(bottom: pad * 0.6);
      }
    }
    final fill = hexToColor(style?['fill']) ?? Colors.white;
    // The 2 px border straddles the cell edge exactly like the painted
    // active-cell border, so the box is the cell grown by 1 px each side.
    final editor = Positioned(
      left: screenLeft - 1 - (_sheetRtl ? 0 : l.headerWidth),
      top: top - 1 - l.headerHeight,
      width: width + 2,
      height: height + 2,
      child: Material(
        type: MaterialType.transparency,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(border: Border.all(color: kExcelGreen, width: 2)),
          child: ColoredBox(
            color: fill,
            child: Padding(
              padding: EdgeInsets.fromLTRB(1 + padLeft, 1, 1 + padRight, 1),
              child: Align(
                alignment: vertical,
                child: Padding(
                  padding: vPad,
                  child: TextField(
                    key: const ValueKey('xlsx-cell-editor'),
                    controller: controller,
                    focusNode: _cellFocus,
                    textInputAction: TextInputAction.next,
                    // Underlines misspelled words with the device's spell
                    // checker (not in formulas).
                    spellCheckConfiguration: !text.trimLeft().startsWith('=') && WidgetsBinding.instance.platformDispatcher.nativeSpellCheckServiceDefined
                        ? SpellCheckConfiguration(
                            spellCheckService: _editorSpellCheck,
                            misspelledTextStyle: TextField.materialMisspelledTextStyle,
                          )
                        : null,
                    onEditingComplete: () {},
                    onSubmitted: (_) => _commitAndMoveDown(),
                    textAlign: textAlign,
                    textDirection: direction,
                    maxLines: wrap ? null : 1,
                    cursorWidth: 1.5,
                    cursorColor: Colors.black,
                    style: textStyle,
                    decoration: const InputDecoration(
                      isDense: true,
                      isCollapsed: true,
                      filled: false,
                      contentPadding: EdgeInsets.zero,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // Clipped to the cell area so it never covers the headings.
    return Positioned(
      left: _sheetRtl ? 0 : l.headerWidth,
      right: _sheetRtl ? l.headerWidth : 0,
      top: l.headerHeight,
      bottom: 0,
      child: ClipRect(child: Stack(clipBehavior: Clip.none, children: [editor])),
    );
  }

  Widget _formulaBar() {
    final nameText = _range.isSingle || _range == sheet.mergeAt(_activeRow, _activeCol)
        ? cellName(_activeRow, _activeCol)
        : _range.name;
    final value = sheet.input(_activeRow, _activeCol);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE3E8E5)),
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: _openGoTo,
            child: Container(
              constraints: const BoxConstraints(minWidth: 52),
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: kExcelGreen.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(7),
              ),
              child: Text(
                nameText,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: kExcelGreen),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'fx',
            style: TextStyle(
              fontSize: 12,
              fontStyle: FontStyle.italic,
              fontWeight: FontWeight.w700,
              color: kExcelGreen.withValues(alpha: 0.75),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: widget.editing
                ? TextField(
                    controller: _formulaController,
                    focusNode: _formulaFocus,
                    textDirection: TextDirection.ltr,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) {
                      _commitFormulaBar();
                      _formulaFocus.unfocus();
                    },
                    onTapOutside: (_) => _formulaFocus.unfocus(),
                    style: const TextStyle(fontSize: 13, color: Color(0xFF1E2B24)),
                    decoration: const InputDecoration(
                      isDense: true,
                      filled: false,
                      hintText: '',
                      contentPadding: EdgeInsets.zero,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  )
                : Text(
                    value.isEmpty ? '' : value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _suggestionBar() {
    return Container(
      height: 38,
      margin: const EdgeInsets.only(top: 4),
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final name in _suggestions)
            GestureDetector(
              onTap: () => _applySuggestion(name),
              child: Tooltip(
                message: formulaFunctions[name] ?? '',
                child: Container(
                  margin: const EdgeInsetsDirectional.only(end: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFC7E0D2)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.functions, size: 14, color: kExcelGreen),
                      const SizedBox(width: 4),
                      Text(
                        name,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The sheet direction for the bars under the grid: they follow the
  /// sheet (Sheet Right-to-Left), not the app language, like Excel.
  TextDirection get _barDirection => _sheetRtl ? TextDirection.rtl : TextDirection.ltr;

  /// Sheet tabs: the "+" first, then the tabs from the start side (left in
  /// a left-to-right sheet, right in a right-to-left one).
  Widget _sheetBar(WorkbookModel book) {
    return Directionality(
      textDirection: _barDirection,
      child: Container(
        key: const ValueKey('xlsx-sheet-tabs'),
        height: 34,
        margin: const EdgeInsets.only(top: 4),
        decoration: const BoxDecoration(
          color: Color(0xFFF3F6F4),
          border: Border(top: BorderSide(color: kGridLine), bottom: BorderSide(color: kGridLine)),
        ),
        child: Row(
          children: [
            if (widget.onAddSheet != null)
              InkWell(
                key: const ValueKey('xlsx-add-sheet'),
                onTap: () => widget.onAddSheet!.call(),
                child: Container(
                  width: 40,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    border: BorderDirectional(end: BorderSide(color: kGridLine)),
                  ),
                  child: const Icon(Icons.add_circle_outline, size: 20, color: kExcelGreen),
                ),
              ),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < book.sheets.length; i++)
                      if (book.sheets[i].state == 'visible' || i == _sheet)
                        _sheetTab(book.sheets[i].name, i == _sheet, () => _switchSheet(i),
                            key: ValueKey('xlsx-tab-$i'),
                            color: hexToColor(book.sheets[i].tabColor),
                            onLongPress: widget.onSheetTabLongPress == null
                                ? null
                                : (pos) {
                                    if (i != _sheet) _switchSheet(i);
                                    widget.onSheetTabLongPress!(i, pos);
                                  }),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Excel's status bar: Average, Count and Sum of the selection, and the
  /// zoom control (-, percentage, +) at the end. It sits above the system
  /// navigation bar.
  Widget _statusBar(({int count, String? average, String? sum})? summary) {
    final safeBottom = widget.height == null ? MediaQuery.paddingOf(context).bottom : 0.0;
    const style = TextStyle(fontSize: 11, color: Color(0xFF3B4A42));
    final items = <String>[
      if (summary?.average != null) 'Average: ${summary!.average}',
      if (summary != null) 'Count: ${summary.count}',
      if (summary?.sum != null) 'Sum: ${summary!.sum}',
    ];
    return Directionality(
      textDirection: _barDirection,
      child: Container(
        key: const ValueKey('xlsx-status-bar'),
        padding: EdgeInsets.only(bottom: safeBottom),
        color: const Color(0xFFE9ECEA),
        child: SizedBox(
          height: 26,
          child: Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final item in items)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 14),
                          child: Text(item, textDirection: TextDirection.ltr, maxLines: 1, style: style),
                        ),
                    ],
                  ),
                ),
              ),
              ValueListenableBuilder<int>(
                valueListenable: _repaint,
                builder: (context, _, __) => _zoomControl(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _zoomControl() {
    final percent = (_zoom * 100).round();
    Widget button(IconData icon, String tip, double delta, Key key) => InkWell(
          key: key,
          onTap: () => _setZoom(((_zoom + delta) * 10).round() / 10),
          child: Tooltip(
            message: tip,
            child: SizedBox(width: 30, height: 26, child: Icon(icon, size: 16, color: const Color(0xFF3B4A42))),
          ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        button(Icons.remove, 'Zoom Out', -0.1, const ValueKey('xlsx-zoom-out')),
        PopupMenuButton<double>(
          key: const ValueKey('xlsx-zoom-menu'),
          tooltip: 'Zoom',
          onSelected: (v) => v < 0 ? _zoomToSelection() : _setZoom(v),
          itemBuilder: (context) => [
            for (final z in const [200, 150, 125, 100, 75, 50])
              CheckedPopupMenuItem<double>(value: z / 100, checked: percent == z, child: Text('$z%')),
            const PopupMenuDivider(),
            const PopupMenuItem<double>(value: -1, child: Text('Zoom to Selection')),
          ],
          child: Container(
            constraints: const BoxConstraints(minWidth: 44),
            height: 26,
            alignment: Alignment.center,
            child: Text('$percent%', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11, color: Color(0xFF3B4A42))),
          ),
        ),
        button(Icons.add, 'Zoom In', 0.1, const ValueKey('xlsx-zoom-in')),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _sheetTab(String label, bool active, VoidCallback onTap, {Color? color, void Function(Offset)? onLongPress, Key? key}) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      onLongPressStart: onLongPress == null ? null : (d) => onLongPress(d.globalPosition),
      onSecondaryTapDown: onLongPress == null ? null : (d) => onLongPress(d.globalPosition),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? Colors.white : (color?.withValues(alpha: 0.35) ?? Colors.transparent),
          border: Border(
            bottom: BorderSide(color: active ? (color ?? kExcelGreen) : (color ?? Colors.transparent), width: 2.5),
          ),
        ),
        foregroundDecoration: const BoxDecoration(
          border: BorderDirectional(end: BorderSide(color: kGridLine)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? kExcelGreen : const Color(0xFF5D6B63),
          ),
        ),
      ),
    );
  }
}
