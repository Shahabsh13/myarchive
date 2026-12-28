import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:image_picker/image_picker.dart';
import 'package:printing/printing.dart';

import '../../core/services.dart';
import '../../data/models/file_record.dart';
import '../../services/formula_engine.dart';
import '../widgets/file_actions.dart';
import '../widgets/office_ribbon.dart';
import 'excel_chart.dart';
import 'excel_dialogs.dart';
import 'excel_grid.dart';
import 'file_ops.dart';
import 'grid_painter.dart' show hexToColor, kExcelGreen;
import 'ooxml_crypto.dart' show encryptOoxmlJob;
import 'pdf_export.dart';
import 'sheet_ops.dart';
import 'spell_check.dart';
import 'table_ops.dart';
import 'drawing_xml.dart' show kChartPalettes, chartLegendPos;
import 'xlsx_io.dart';

const Color _green = OfficeStyle.excel;

/// Full-screen Excel page: the sheet grid with Excel's ribbon.
/// A workbook counts as empty when no sheet has a value, formula, note,
/// link, table or floating object (formatting alone doesn't count).
bool workbookIsEmpty(WorkbookModel book) {
  for (final sheet in book.sheets) {
    if (sheet.objects.isNotEmpty || sheet.tables.isNotEmpty || sheet.formulas.isNotEmpty || sheet.notes.isNotEmpty || sheet.links.isNotEmpty) return false;
    for (final row in sheet.rows) {
      for (final v in row) {
        if (v.isNotEmpty) return false;
      }
    }
  }
  return true;
}

class XlsxPreviewPage extends StatefulWidget {
  const XlsxPreviewPage({
    super.key,
    required this.record,
    this.highlight,
    this.startEditing = false,
    this.discardIfEmpty = false,
  });

  final FileRecord record;
  final String? highlight;

  /// Opens straight in editing mode.
  final bool startEditing;

  /// A new blank workbook: deleted from the archive when it is closed
  /// without any content.
  final bool discardIfEmpty;

  @override
  State<XlsxPreviewPage> createState() => _XlsxPreviewPageState();
}

class _XlsxPreviewPageState extends State<XlsxPreviewPage> implements FindReplaceHost {
  late FileRecord _record = widget.record;
  late bool _editing = widget.startEditing;
  int _tab = 0;
  int _sheet = 0;
  CellRange _range = const CellRange.cell(0, 0);
  int _row = 0;
  int _column = 0;
  final ValueNotifier<double> _zoom = ValueNotifier<double>(1.0);
  final XlsxGridController _grid = XlsxGridController();
  int _dataVersion = 0;
  bool _showFormulaBar = true;

  /// Full Screen: no app bar, ribbon or formula bar (Viewer and Editor).
  bool _fullScreen = false;
  bool _showHeadings = true;
  bool _showFormulas = false;
  List<(int, int, int, int)> _arrows = const [];

  // Circle Invalid Data marks and the sheet they belong to.
  List<(int, int)> _circles = const [];
  int _circleSheet = -1;
  int? _selectedObject;

  // Format Painter: 0 off, 1 once, 2 sticky.
  int _painterMode = 0;
  ClipBlock? _painterSource;

  ClipBlock? _clip;
  String _fontColor = 'FF0000';
  String _fillColor = 'FFFF00';
  String _borderStyle = 'thin';
  String? _borderColor;
  List<String> _watch = [];

  // Undo / redo snapshots of the whole workbook.
  final List<WorkbookModel> _undo = [];
  final List<WorkbookModel> _redo = [];

  // Saving.
  Timer? _saveTimer;
  bool _dirty = false;
  Future<void> _saveChain = Future<void>.value();
  bool _disposed = false;

  /// Set once a file action (Replace File, Encrypt, Move to Project) shows
  /// the user means to keep the new blank workbook even while it is empty.
  bool _keepFile = false;

  /// Set when the empty new blank workbook was discarded on close.
  bool _discarded = false;

  WorkbookModel? get _book => _grid.workbook;
  SheetModel? get _model => _grid.sheetModel;
  bool get _canEdit => _record.ext == 'xlsx' || _record.ext == 'xlsm';

  /// VIEW > Sheets: every sheet in one list; tap one to go there.
  Future<void> _sheetList() async {
    final book = _book;
    if (book == null) return;
    final i = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Sheets'),
        children: [
          for (var i = 0; i < book.sheets.length; i++)
            ListTile(
              dense: true,
              enabled: book.sheets[i].state == 'visible',
              leading: Icon(i == _sheet ? Icons.radio_button_checked : Icons.radio_button_off, size: 18, color: i == _sheet ? _green : null),
              title: Text(book.sheets[i].name + (book.sheets[i].state == 'visible' ? '' : '  (hidden)'), textDirection: TextDirection.ltr),
              trailing: book.sheets[i].tabColor == null
                  ? null
                  : Container(width: 14, height: 14, decoration: BoxDecoration(color: hexToColor(book.sheets[i].tabColor), borderRadius: BorderRadius.circular(3))),
              onTap: () => Navigator.pop(ctx, i),
            ),
        ],
      ),
    );
    if (i == null || i == _sheet) return;
    _grid.commitEditing();
    _grid.showSheet(i);
  }

  /// VIEW > Cell Content: the active cell's full content (value as shown,
  /// formula, note, link) in a popup with Copy.
  Future<void> _cellContent() async {
    final m = _model;
    if (m == null) return;
    _grid.commitEditing();
    final ref = cellName(_row, _column);
    final shown = cellDisplayText(m, _row, _column);
    final formula = m.formula(_row, _column);
    final note = m.note(_row, _column);
    final link = m.link(_row, _column);
    Widget block(String label, String text, {bool ltr = false}) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: kExcelGreen)),
            const SizedBox(height: 2),
            SelectableText(text, textDirection: ltr ? TextDirection.ltr : null, style: const TextStyle(fontSize: 14)),
          ]),
        );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${m.name}!$ref', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              block('Value', shown.isEmpty ? '(empty)' : shown),
              if (formula != null) block('Formula', formula, ltr: true),
              if (note != null) block('Note', note.text),
              if (link != null && link.isNotEmpty) block('Link', link, ltr: true),
            ]),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: formula ?? shown));
              Navigator.pop(ctx);
              _snack('Copied');
            },
            child: const Text('Copy'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  /// Top-bar buttons on the green editing bar: a dark green icon on a light
  /// circle when active; a translucent white circle with a faded white icon
  /// when disabled or [muted].
  ButtonStyle _barButtonStyle({bool muted = false}) {
    const activeBg = Color(0xFFE6F2EA);
    const mutedBg = Color(0x33FFFFFF);
    const mutedFg = Color(0x99FFFFFF);
    return IconButton.styleFrom(
      backgroundColor: muted ? mutedBg : activeBg,
      foregroundColor: muted ? mutedFg : _green,
      disabledBackgroundColor: mutedBg,
      disabledForegroundColor: mutedFg,
    );
  }

  /// A new blank workbook (from the + button) that is closed while still
  /// empty is not kept: its file and archive record are deleted, like an
  /// empty new note. Runs while the page is popping, before the grid goes.
  void _discardIfEmptyOnClose() {
    if (!widget.discardIfEmpty || _keepFile || _discarded) return;
    _grid.commitEditing();
    final book = _book;
    if (book == null || !workbookIsEmpty(book)) return;
    _discarded = true;
    _saveTimer?.cancel();
    _dirty = false;
    final id = _record.id;
    _saveChain = _saveChain.then((_) async {
      try {
        await Services.files.delete(id);
      } catch (_) {}
    });
  }

  void _setFullScreen(bool on) {
    if (_fullScreen == on) return;
    _grid.commitEditing();
    setState(() => _fullScreen = on);
    try {
      SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    } catch (_) {}
  }

  void _enterEditor() {
    if (!_canEdit) return;
    setState(() => _editing = true);
  }

  @override
  void dispose() {
    if (_fullScreen) {
      try {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      } catch (_) {}
    }
    _disposed = true;
    _grid.commitEditing();
    if (_dirty) _save();
    _saveTimer?.cancel();
    _zoom.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Saving and undo
  // -------------------------------------------------------------------------

  void _markDirty() {
    _dirty = true;
    final book = _book;
    if (_circles.isNotEmpty && book != null && _circleSheet < book.sheets.length) {
      _circles = invalidCells(book, _circleSheet);
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 900), _save);
    if (mounted && !_disposed) setState(() {});
  }

  Future<void> _save() {
    _saveTimer?.cancel();
    final book = _book;
    if (book == null || !_dirty) return _saveChain;
    _dirty = false;
    _saveChain = _saveChain.then((_) async {
      try {
        final bytes = await _encodeForSave(book);
        final temp = File('${Directory.systemTemp.path}/myarchive_edit_${DateTime.now().microsecondsSinceEpoch}.${_record.ext}');
        await temp.writeAsBytes(bytes, flush: true);
        final updated = await Services.files.replaceContent(
          fileId: _record.id,
          sourcePath: temp.path,
          originalName: _record.originalName,
        );
        try {
          await temp.delete();
        } catch (_) {}
        if (mounted && !_disposed) setState(() => _record = updated);
      } catch (_) {
        _dirty = true;
        if (mounted && !_disposed) _snack('Couldn\'t save changes');
      }
    });
    return _saveChain;
  }

  /// Keeps a copy of the workbook for Undo before a change.
  void _snapshot() {
    final book = _book;
    if (book == null) return;
    final cells = book.sheets.fold<int>(0, (n, s) => n + s.usedRows * math.max(1, s.usedColumns));
    final limit = cells > 300000 ? 10 : 50;
    _undo.add(book.clone());
    while (_undo.length > limit) {
      _undo.removeAt(0);
    }
    _redo.clear();
  }

  void _undoStep() {
    final book = _book;
    if (book == null || _undo.isEmpty) return;
    _grid.commitEditing();
    _redo.add(book.clone());
    _grid.replaceWorkbook(_undo.removeLast());
    _arrows = const [];
    _markDirty();
  }

  void _redoStep() {
    final book = _book;
    if (book == null || _redo.isEmpty) return;
    _grid.commitEditing();
    _undo.add(book.clone());
    _grid.replaceWorkbook(_redo.removeLast());
    _markDirty();
  }

  /// Runs a change on the workbook with Undo, redraw and save.
  bool _change(void Function(WorkbookModel book, SheetModel sheet) action, {bool structure = false, bool format = false}) {
    final book = _book;
    final sheet = _model;
    if (book == null || sheet == null || !_editing) return false;
    _grid.commitEditing();
    if (!_allowed(sheet, structure: structure, format: format)) return false;
    if (sheet.protection.on && !structure && !format && _cells(_sel).any((c) => book.isCellLocked(_sheet, c.$1, c.$2))) {
      inform(context, 'Microsoft Excel',
          'The cell or chart you\'re trying to change is on a protected sheet. To make a change, unprotect the sheet (REVIEW > Unprotect Sheet).');
      return false;
    }
    _snapshot();
    action(book, sheet);
    sheet.touch();
    _grid.refresh();
    _markDirty();
    return true;
  }

  /// Sheet protection blocks formatting and structure changes like Excel.
  bool _allowed(SheetModel sheet, {bool structure = false, bool format = false}) {
    if (!sheet.protection.on) return true;
    final opts = sheet.protection.options;
    if (format && opts['formatCells'] == '0') return true;
    if (structure && (opts['insertRows'] == '0' || opts['deleteRows'] == '0')) return true;
    if (format || structure) {
      inform(context, 'Microsoft Excel',
          'The cell or chart you\'re trying to change is on a protected sheet. To make a change, unprotect the sheet (REVIEW > Unprotect Sheet).');
      return false;
    }
    return true;
  }

  bool _workbookAllowed() {
    if (_book?.lockStructure != true) return true;
    inform(context, 'Microsoft Excel', 'The workbook is protected. To change its sheets, unprotect it (REVIEW > Protect Workbook).');
    return false;
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // -------------------------------------------------------------------------
  // Selection helpers
  // -------------------------------------------------------------------------

  /// The selection trimmed to the used area when it covers whole rows or
  /// columns.
  CellRange get _sel {
    final r = _range;
    final m = _model;
    if (m == null || r.cellCount <= 20000) return r;
    final bottom = math.min(r.bottom, math.max(r.top, m.usedRows - 1));
    final right = math.min(r.right, math.max(r.left, m.usedColumns - 1));
    return CellRange(r.top, r.left, bottom, right);
  }

  Iterable<(int, int)> _cells(CellRange r) sync* {
    for (var row = r.top; row <= r.bottom; row++) {
      for (var c = r.left; c <= r.right; c++) {
        yield (row, c);
      }
    }
  }

  Map<String, dynamic> get _activeStyle => _model?.style(_row, _column) ?? const {};

  void _style(Map<String, dynamic> patch) {
    _change((book, sheet) => book.applyStyle(_sheet, _cells(_sel), patch), format: true);
  }

  bool get _wholeColumns => _range.top == 0 && _range.bottom >= 500;

  // -------------------------------------------------------------------------
  // Clipboard
  // -------------------------------------------------------------------------

  Future<void> _copy({bool cut = false}) async {
    final m = _model;
    if (m == null) return;
    _grid.commitEditing();
    _clip = copyBlock(m, _sheet, _sel, cut: cut);
    await Clipboard.setData(ClipboardData(text: _clip!.inputs.map((r) => r.join('\t')).join('\n')));
    _snack(cut ? 'Cut ${_sel.name}' : 'Copied ${_sel.name}');
  }

  Future<void> _paste({String what = 'all', bool transpose = false, bool skipBlanks = false}) async {
    final book = _book;
    if (book == null) return;
    final clip = _clip;
    if (clip != null) {
      CellRange? pasted;
      final ok = _change((book, sheet) {
        pasted = pasteBlock(book, _sheet, clip, _range.top, _range.left, what: what, transpose: transpose, skipBlanks: skipBlanks);
      });
      if (ok && pasted != null) {
        if (clip.cut) _clip = null;
        _grid.select(pasted!);
      }
      return;
    }
    // Text from other apps: tabs and new lines split cells.
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
    final inputs = <(int, int), String>{};
    for (var i = 0; i < lines.length; i++) {
      final parts = lines[i].split('\t');
      for (var j = 0; j < parts.length; j++) {
        inputs[transpose ? (_range.top + j, _range.left + i) : (_range.top + i, _range.left + j)] = parts[j];
      }
    }
    _change((book, sheet) => book.setCells(_sheet, inputs));
  }

  void _formatPainterTap() {
    final m = _model;
    if (m == null) return;
    if (_painterMode != 0) {
      setState(() {
        _painterMode = 0;
        _painterSource = null;
      });
      return;
    }
    setState(() {
      _painterMode = 1;
      _painterSource = copyBlock(m, _sheet, _sel);
    });
  }

  void _formatPainterDouble() {
    final m = _model;
    if (m == null) return;
    setState(() {
      _painterMode = 2;
      _painterSource = copyBlock(m, _sheet, _sel);
    });
  }

  void _applyPainter(CellRange target) {
    final src = _painterSource;
    if (src == null) return;
    final rows = src.styles.length, cols = src.styles.first.length;
    final area = target.isSingle ? CellRange(target.top, target.left, target.top + rows - 1, target.left + cols - 1) : target;
    _change((book, sheet) {
      for (final (r, c) in _cells(area)) {
        book.setStyleId(sheet, r, c, src.styles[(r - area.top) % rows][(c - area.left) % cols]);
      }
    }, format: true);
    if (_painterMode == 1) setState(() => _painterMode = 0);
  }

  // -------------------------------------------------------------------------
  // Font, alignment, number
  // -------------------------------------------------------------------------

  void _toggle(String key) => _style({key: _activeStyle[key] != true});

  void _fontSizeStep(int direction) {
    final current = (_activeStyle['fontSize'] as num?)?.toDouble() ?? 11;
    double next;
    if (direction > 0) {
      next = kFontSizes.firstWhere((s) => s > current, orElse: () => current + 2);
    } else {
      next = kFontSizes.lastWhere((s) => s < current, orElse: () => math.max(1, current - 1));
    }
    _style({'fontSize': next});
  }

  String get _activeFormat => (_activeStyle['formatCode'] as String?) ?? 'General';

  void _decimals(int delta) {
    final value = _model?.value(_row, _column) ?? '';
    _style({'formatCode': changeDecimals(_activeFormat, delta, value)});
  }

  void _borders(String preset) {
    final r = _sel;
    final side = {'style': _borderStyle, if (_borderColor != null) 'color': _borderColor};
    Map<String, dynamic> thick = {'style': 'thick', if (_borderColor != null) 'color': _borderColor};
    final groups = <String, List<(int, int)>>{};
    final patches = <String, Map<String, dynamic>>{};
    void add((int, int) cell, Map<String, dynamic> sides) {
      if (sides.isEmpty) return;
      final key = sides.toString();
      patches[key] = {'borders': sides};
      groups.putIfAbsent(key, () => []).add(cell);
    }

    for (final (row, c) in _cells(r)) {
      final sides = <String, dynamic>{};
      final top = row == r.top, bottom = row == r.bottom, left = c == r.left, right = c == r.right;
      switch (preset) {
        case 'bottom':
          if (bottom) sides['bottom'] = side;
        case 'top':
          if (top) sides['top'] = side;
        case 'left':
          if (left) sides['left'] = side;
        case 'right':
          if (right) sides['right'] = side;
        case 'none':
          sides['all'] = null;
        case 'all':
          sides.addAll({'top': side, 'bottom': side, 'left': side, 'right': side});
        case 'outside' || 'thickBox':
          final s = preset == 'thickBox' ? thick : side;
          if (top) sides['top'] = s;
          if (bottom) sides['bottom'] = s;
          if (left) sides['left'] = s;
          if (right) sides['right'] = s;
        case 'bottomDouble':
          if (bottom) sides['bottom'] = {'style': 'double', if (_borderColor != null) 'color': _borderColor};
        case 'thickBottom':
          if (bottom) sides['bottom'] = thick;
        case 'topBottom':
          if (top) sides['top'] = side;
          if (bottom) sides['bottom'] = side;
        case 'topDoubleBottom':
          if (top) sides['top'] = side;
          if (bottom) sides['bottom'] = {'style': 'double', if (_borderColor != null) 'color': _borderColor};
      }
      add((row, c), sides);
    }
    _change((book, sheet) {
      groups.forEach((key, cells) => book.applyStyle(_sheet, cells, patches[key]!));
    }, format: true);
  }

  Future<void> _merge(String kind) async {
    final m = _model;
    if (m == null) return;
    final r = _sel;
    if (kind != 'unmerge' && m.tables.any((t) => t.ref.intersects(r))) {
      inform(context, 'Microsoft Excel', 'This operation isn\'t allowed in a table. To merge cells, convert the table to a range first (TABLE DESIGN > Convert to Range).');
      return;
    }
    if (kind == 'unmerge') {
      _change((book, sheet) {
        sheet.merges.removeWhere((x) => x.intersects(r));
        sheet.reindexMerges();
      }, format: true);
      return;
    }
    if (r.isSingle) return;
    final pieces = kind == 'across' ? [for (var row = r.top; row <= r.bottom; row++) CellRange(row, r.left, row, r.right)] : [r];
    var values = 0;
    for (final p in pieces) {
      var count = 0;
      for (final (row, c) in _cells(p)) {
        if (m.input(row, c).isNotEmpty) count++;
      }
      if (count > 1) values++;
    }
    if (values > 0 &&
        !await confirm(context, 'Merge Cells', 'Merging cells only keeps the upper-left value and discards other values.')) {
      return;
    }
    _change((book, sheet) {
      sheet.merges.removeWhere((x) => x.intersects(r));
      final clear = <(int, int), String>{};
      for (final p in pieces) {
        if (p.isSingle) continue;
        sheet.merges.add(p);
        for (final (row, c) in _cells(p)) {
          if ((row != p.top || c != p.left) && sheet.input(row, c).isNotEmpty) clear[(row, c)] = '';
        }
      }
      sheet.reindexMerges();
      if (clear.isNotEmpty) book.setCells(_sheet, clear);
      if (kind == 'center') book.applyStyle(_sheet, [(r.top, r.left)], {'align': 'center'});
    }, format: true);
  }

  Future<void> _formatCells({int tab = 0}) async {
    final m = _model;
    if (m == null) return;
    final patch = await showFormatCellsDialog(context, _activeStyle, sample: m.value(_row, _column).isEmpty ? '1234.5' : m.value(_row, _column), initialTab: tab);
    if (patch == null || patch.isEmpty) return;
    if (patch.containsKey('fontName')) patch.remove('fontFamily');
    _style(patch);
  }

  void _cellStyle(String name) {
    const presets = <String, Map<String, dynamic>>{
      'Good': {'fill': 'C6EFCE', 'color': '006100'},
      'Bad': {'fill': 'FFC7CE', 'color': '9C0006'},
      'Neutral': {'fill': 'FFEB9C', 'color': '9C5700'},
      'Title': {'fontSize': 18, 'color': '44546A', 'bold': false},
      'Heading 1': {'fontSize': 15, 'bold': true, 'color': '44546A', 'borders': {'bottom': {'style': 'thick', 'color': '4472C4'}}},
      'Heading 2': {'fontSize': 13, 'bold': true, 'color': '44546A', 'borders': {'bottom': {'style': 'thick', 'color': 'A2B8E1'}}},
      'Total': {'bold': true, 'borders': {'top': {'style': 'thin', 'color': '4472C4'}, 'bottom': {'style': 'double', 'color': '4472C4'}}},
      'Input': {'fill': 'FFCC99', 'color': '3F3F76', 'borders': {'top': {'style': 'thin', 'color': '7F7F7F'}, 'bottom': {'style': 'thin', 'color': '7F7F7F'}, 'left': {'style': 'thin', 'color': '7F7F7F'}, 'right': {'style': 'thin', 'color': '7F7F7F'}}},
      'Output': {'fill': 'F2F2F2', 'color': '3F3F3F', 'bold': true, 'borders': {'top': {'style': 'thin', 'color': '3F3F3F'}, 'bottom': {'style': 'thin', 'color': '3F3F3F'}, 'left': {'style': 'thin', 'color': '3F3F3F'}, 'right': {'style': 'thin', 'color': '3F3F3F'}}},
      'Calculation': {'fill': 'F2F2F2', 'color': 'FA7D00', 'bold': true, 'borders': {'top': {'style': 'thin', 'color': '7F7F7F'}, 'bottom': {'style': 'thin', 'color': '7F7F7F'}, 'left': {'style': 'thin', 'color': '7F7F7F'}, 'right': {'style': 'thin', 'color': '7F7F7F'}}},
      'Note': {'fill': 'FFFFCC', 'borders': {'top': {'style': 'thin', 'color': 'B2B2B2'}, 'bottom': {'style': 'thin', 'color': 'B2B2B2'}, 'left': {'style': 'thin', 'color': 'B2B2B2'}, 'right': {'style': 'thin', 'color': 'B2B2B2'}}},
      'Warning Text': {'color': 'FF0000'},
      'Comma': {'formatCode': '_(* #,##0.00_);_(* \\(#,##0.00\\);_(* "-"??_);_(@_)'},
      'Currency': {'formatCode': '_("\$"* #,##0.00_);_("\$"* \\(#,##0.00\\);_("\$"* "-"??_);_(@_)'},
      'Percent': {'formatCode': '0%'},
    };
    if (name == 'Normal') {
      _change((book, sheet) {
        for (final (r, c) in _cells(_sel)) {
          book.setStyleId(sheet, r, c, null);
        }
      }, format: true);
      return;
    }
    final patch = presets[name];
    if (patch != null) _style(Map<String, dynamic>.from(patch));
  }

  // -------------------------------------------------------------------------
  // Cells: insert, delete, size, hide
  // -------------------------------------------------------------------------

  void _insertRows() {
    final r = _sel;
    _change((book, sheet) => shiftCells(book, _sheet, rows: true, at: r.top, count: r.rowCount), structure: true);
  }

  void _insertColumns() {
    final r = _sel;
    _change((book, sheet) => shiftCells(book, _sheet, rows: false, at: r.left, count: r.columnCount), structure: true);
  }

  void _deleteRows() {
    final r = _sel;
    _change((book, sheet) => shiftCells(book, _sheet, rows: true, at: r.top, count: -r.rowCount), structure: true);
  }

  void _deleteColumns() {
    final r = _sel;
    _change((book, sheet) => shiftCells(book, _sheet, rows: false, at: r.left, count: -r.columnCount), structure: true);
  }

  Future<void> _insertCellsDialog({required bool delete}) async {
    final options = delete
        ? ['Shift cells left', 'Shift cells up', 'Entire row', 'Entire column']
        : ['Shift cells right', 'Shift cells down', 'Entire row', 'Entire column'];
    final initial = _wholeColumns ? 3 : (_range.columnCount == 16384 ? 2 : 1);
    final choice = await pickOne(context, delete ? 'Delete' : 'Insert', options, selected: initial);
    if (choice == null) return;
    switch (choice) {
      case 0:
        _shiftCellsBand(rows: false, delete: delete);
      case 1:
        _shiftCellsBand(rows: true, delete: delete);
      case 2:
        delete ? _deleteRows() : _insertRows();
      default:
        delete ? _deleteColumns() : _insertColumns();
    }
  }

  /// Insert Cells / Delete Cells: only the selected columns (shift down/up)
  /// or rows (shift right/left) move; formulas, merges, rules, links and
  /// notes follow like Excel.
  void _shiftCellsBand({required bool rows, required bool delete}) {
    final m = _model;
    if (m == null) return;
    final r = _sel;
    final band = rows ? (r.left, r.right) : (r.top, r.bottom);
    final at = rows ? r.top : r.left;
    final count = rows ? r.rowCount : r.columnCount;
    for (final mg in m.merges) {
      final lo = rows ? mg.left : mg.top;
      final hi = rows ? mg.right : mg.bottom;
      final reaches = rows ? mg.bottom >= at : mg.right >= at;
      final crosses = (lo < band.$1 && hi >= band.$1) || (hi > band.$2 && lo <= band.$2);
      if (reaches && crosses) {
        inform(context, 'Microsoft Excel', 'We can\'t do that to a merged cell.');
        return;
      }
    }
    if (_tableBlockedForCells(r, rows: rows)) return;
    _change((book, sheet) => shiftCells(book, _sheet, rows: rows, at: at, count: delete ? -count : count, band: band), structure: true);
  }

  bool _tableBlockedForCells(CellRange r, {required bool rows}) {
    final m = _model;
    if (m == null) return false;
    final band = rows ? (r.left, r.right) : (r.top, r.bottom);
    if (!shiftCutsTable(m, rows: rows, at: rows ? r.top : r.left, band: band)) return false;
    inform(context, 'Microsoft Excel', 'This operation is not allowed. The operation is attempting to shift cells in a table on your worksheet.');
    return true;
  }

  Future<void> _columnWidth() async {
    final m = _model;
    if (m == null) return;
    final width = await askNumber(context, 'Column Width', 'Column width', m.colWidths[_column] ?? m.defaultColWidth ?? 8.43, max: 255);
    if (width == null) return;
    final r = _sel;
    _change((book, sheet) {
      for (var c = r.left; c <= r.right; c++) {
        sheet.colWidths[c] = width;
        if (width == 0) {
          sheet.hiddenCols.add(c);
        } else {
          sheet.hiddenCols.remove(c);
        }
      }
    }, format: true);
  }

  Future<void> _rowHeight() async {
    final m = _model;
    if (m == null) return;
    final height = await askNumber(context, 'Row Height', 'Row height', m.rowHeights[_row] ?? m.defaultRowHeight ?? 15, max: 409);
    if (height == null) return;
    final r = _sel;
    _change((book, sheet) {
      for (var row = r.top; row <= r.bottom; row++) {
        sheet.rowHeights[row] = height;
        if (height == 0) {
          sheet.hiddenRows.add(row);
        } else {
          sheet.hiddenRows.remove(row);
        }
      }
    }, format: true);
  }

  double _textWidthPx(String text, Map<String, dynamic>? style) {
    final pt = (style?['fontSize'] as num?)?.toDouble() ?? 11;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: pt * 96 / 72, fontWeight: style?['bold'] == true ? FontWeight.w700 : FontWeight.w400, fontFamily: style?['fontFamily'] as String?),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final w = painter.width;
    painter.dispose();
    return w;
  }

  void _autoFitColumns() {
    final m = _model;
    if (m == null) return;
    final r = _range;
    final bottom = math.min(m.usedRows - 1, 3000);
    _change((book, sheet) {
      for (var c = r.left; c <= math.min(r.right, math.max(r.left, m.usedColumns - 1)); c++) {
        var widest = 0.0;
        for (var row = 0; row <= bottom; row++) {
          if (!_wholeColumns && (row < r.top || row > r.bottom)) continue;
          if (sheet.mergeAt(row, c) != null) continue;
          final text = cellDisplayText(sheet, row, c);
          if (text.isEmpty) continue;
          widest = math.max(widest, _textWidthPx(text, sheet.style(row, c)));
        }
        if (widest > 0) sheet.colWidths[c] = double.parse(((widest + 12) / 7).clamp(1, 255).toStringAsFixed(2));
      }
    }, format: true);
  }

  void _autoFitRows() {
    final m = _model;
    if (m == null) return;
    final r = _sel;
    _change((book, sheet) {
      for (var row = r.top; row <= math.min(r.bottom, sheet.usedRows - 1); row++) {
        var tallest = 0.0;
        for (var c = 0; c < (row < sheet.rows.length ? sheet.rows[row].length : 0); c++) {
          final text = cellDisplayText(sheet, row, c);
          if (text.isEmpty) continue;
          final style = sheet.style(row, c);
          final pt = (style?['fontSize'] as num?)?.toDouble() ?? 11;
          var lines = text.split('\n').length;
          if (style?['wrap'] == true) {
            final colPx = excelWidthPx(sheet.colWidths[c] ?? sheet.defaultColWidth ?? 8.43);
            lines = math.max(lines, (_textWidthPx(text, style) / math.max(10, colPx - 6)).ceil());
          }
          tallest = math.max(tallest, lines * pt * 1.32);
        }
        final base = sheet.defaultRowHeight ?? 15;
        if (tallest <= base + 0.1) {
          sheet.rowHeights.remove(row);
        } else {
          sheet.rowHeights[row] = double.parse(tallest.toStringAsFixed(2));
        }
      }
    }, format: true);
  }

  static double excelWidthPx(double width) => width * 7 + 5;

  void _hide({required bool rows, required bool hide}) {
    final r = _sel;
    _change((book, sheet) {
      if (rows) {
        for (var row = r.top; row <= r.bottom; row++) {
          hide ? sheet.hiddenRows.add(row) : sheet.hiddenRows.remove(row);
        }
        if (!hide) {
          // Unhide also the rows between the selection's ends.
          sheet.hiddenRows.removeWhere((x) => x >= r.top - 1 && x <= r.bottom + 1 && r.rowCount > 1);
        }
      } else {
        for (var c = r.left; c <= r.right; c++) {
          hide ? sheet.hiddenCols.add(c) : sheet.hiddenCols.remove(c);
          if (!hide && (sheet.colWidths[c] ?? 1) == 0) sheet.colWidths.remove(c);
        }
      }
    }, format: true);
  }

  // -------------------------------------------------------------------------
  // Editing group: AutoSum, Fill, Clear, Sort & Filter, Find
  // -------------------------------------------------------------------------

  void _autoSum(String fn) {
    final m = _model;
    if (m == null) return;
    final r = _range;
    if (!r.isSingle && r.rowCount > 1) {
      _change((book, sheet) => book.setCells(_sheet, {
            for (var c = r.left; c <= r.right; c++) (r.bottom + 1, c): '=$fn(${CellRange(r.top, c, r.bottom, c).name})',
          }));
      _grid.select(CellRange(r.bottom + 1, r.left, r.bottom + 1, r.right));
      return;
    }
    if (!r.isSingle) {
      _change((book, sheet) => book.setCells(_sheet, {(r.top, r.right + 1): '=$fn(${r.name})'}));
      _grid.select(CellRange.cell(r.top, r.right + 1));
      return;
    }
    bool numeric(int row, int column) => parseNumber(m.value(row, column)) != null;
    CellRange? guess;
    var top = _row - 1;
    while (top >= 0 && numeric(top, _column)) {
      top--;
    }
    if (top < _row - 1) {
      guess = CellRange(top + 1, _column, _row - 1, _column);
    } else {
      var left = _column - 1;
      while (left >= 0 && numeric(_row, left)) {
        left--;
      }
      if (left < _column - 1) guess = CellRange(_row, left + 1, _row, _column - 1);
    }
    _grid.beginEdit(guess == null ? '=$fn(' : '=$fn(${guess.name})');
  }

  void _fill(String direction) {
    final r = _sel;
    switch (direction) {
      case 'down':
        if (r.rowCount < 2) return;
        _change((book, sheet) => fillRange(book, _sheet, CellRange(r.top, r.left, r.top, r.right), r, copyOnly: true));
      case 'right':
        if (r.columnCount < 2) return;
        _change((book, sheet) => fillRange(book, _sheet, CellRange(r.top, r.left, r.bottom, r.left), r, copyOnly: true));
      case 'up':
        if (r.rowCount < 2) return;
        _change((book, sheet) => fillRange(book, _sheet, CellRange(r.bottom, r.left, r.bottom, r.right), r, copyOnly: true));
      case 'left':
        if (r.columnCount < 2) return;
        _change((book, sheet) => fillRange(book, _sheet, CellRange(r.top, r.right, r.bottom, r.right), r, copyOnly: true));
    }
  }

  Future<void> _fillSeriesDialog() async {
    final r = _sel;
    final result = await showSeriesDialog(context, columns: r.rowCount >= r.columnCount);
    if (result == null) return;
    final (columns, type, step, stop, unit) = result;
    _change((book, sheet) => fillSeries(book, _sheet, r, columns: columns, step: step, stop: stop, growth: type == 'growth', dateUnit: unit));
  }

  void _clear(String what) {
    final r = _sel;
    _change((book, sheet) {
      final keys = [for (final (row, c) in _cells(r)) cellName(row, c)];
      if (what == 'all' || what == 'contents') {
        final inputs = <(int, int), String>{};
        for (final (row, c) in _cells(r)) {
          if (sheet.input(row, c).isNotEmpty) inputs[(row, c)] = '';
        }
        if (inputs.isNotEmpty) book.setCells(_sheet, inputs, interpret: false);
      }
      if (what == 'all' || what == 'formats') {
        for (final (row, c) in _cells(r)) {
          book.setStyleId(sheet, row, c, null);
        }
        sheet.merges.removeWhere((m) => m.intersects(r) && what == 'formats');
        sheet.reindexMerges();
      }
      if (what == 'all' || what == 'notes') keys.forEach(sheet.notes.remove);
      if (what == 'all' || what == 'links') keys.forEach(sheet.links.remove);
    }, format: what == 'formats');
  }

  CellRange _sortRegion() {
    final m = _model!;
    if (!_range.isSingle) return _sel;
    final f = m.autoFilter;
    if (f != null && f.range.contains(_row, _column)) return f.range;
    return currentRegion(m, _row, _column);
  }

  void _quickSort(bool ascending) {
    final m = _model;
    if (m == null) return;
    final region = _sortRegion();
    final headers = m.autoFilter?.range == region || guessHeaders(m, region);
    final col = _column.clamp(region.left, region.right);
    _change((book, sheet) {
      sortRange(book, _sheet, region, [(col, ascending)], hasHeader: headers);
      if (sheet.autoFilter != null) applyAutoFilter(sheet);
    }, structure: true);
  }

  Future<void> _customSort() async {
    final m = _model;
    if (m == null) return;
    final region = _sortRegion();
    final headers = guessHeaders(m, region);
    final columns = [
      for (var c = region.left; c <= region.right; c++)
        (c, headers && m.value(region.top, c).isNotEmpty ? m.value(region.top, c) : 'Column ${columnName(c)}'),
    ];
    final result = await showSortDialog(context, columns, headers);
    if (result == null) return;
    _change((book, sheet) {
      sortRange(book, _sheet, region, result.$1, hasHeader: result.$2);
      if (sheet.autoFilter != null) applyAutoFilter(sheet);
    }, structure: true);
    _grid.select(region);
  }

  void _toggleFilter() {
    final m = _model;
    if (m == null) return;
    if (m.autoFilter != null) {
      _change((book, sheet) => removeAutoFilter(sheet));
      return;
    }
    final region = _range.isSingle ? currentRegion(m, _row, _column) : _sel;
    if (m.tables.any((t) => t.ref.intersects(region))) {
      inform(context, 'Microsoft Excel', 'Tables have their own filter buttons on the header row. Select cells outside the table to filter a range.');
      return;
    }
    _change((book, sheet) => sheet.autoFilter = AutoFilterModel(region));
  }

  void _clearFilter() {
    _change((book, sheet) {
      sheet.autoFilter?.columns.clear();
      applyAutoFilter(sheet);
    });
  }

  void _reapplyFilter() => _change((book, sheet) => applyAutoFilter(sheet));

  Future<void> _onFilterButton(int sheetIndex, int column, Offset position) async {
    final m = _model;
    final f = m?.autoFilter;
    if (m == null || f == null) return;
    final offset = column - f.range.left;
    final (values, blanks) = filterValues(m, f, offset);
    var numbers = 0, texts = 0;
    for (var r = f.range.top + 1; r <= f.range.bottom; r++) {
      final v = m.value(r, column);
      if (v.isEmpty) continue;
      parseNumber(v) != null ? numbers++ : texts++;
    }
    final numeric = numbers > texts;
    final label = m.value(f.range.top, column).isEmpty ? 'Column ${columnName(column)}' : m.value(f.range.top, column);
    final choice = await showFilterMenu(context, label, values, blanks, f.columns[offset], numeric: numeric);
    if (choice == null || !mounted) return;
    FilterSpec? spec = choice.spec;
    switch (choice.action) {
      case 'sortAsc' || 'sortDesc':
        _change((book, sheet) {
          sortRange(book, _sheet, f.range, [(column, choice.action == 'sortAsc')], hasHeader: true);
          applyAutoFilter(sheet);
        }, structure: true);
        return;
      case 'clear':
        _change((book, sheet) {
          f.columns.remove(offset);
          applyAutoFilter(sheet);
        });
        return;
      case 'custom':
        spec = await showCustomFilterDialog(context, numeric: numeric);
      case 'top10':
        spec = await showTop10Dialog(context);
    }
    if (spec == null) return;
    final chosen = spec;
    _change((book, sheet) {
      f.columns[offset] = chosen;
      applyAutoFilter(sheet);
    });
  }

  // FindReplaceHost --------------------------------------------------------

  @override
  String findNext(String query, FindOptions options) {
    final book = _book;
    if (book == null || query.isEmpty) return '';
    final all = findAll(query, options);
    if (all.isEmpty) return 'Microsoft Excel cannot find the data you\'re searching for.';
    final next = all.firstWhere(
      (h) => h.$1 > _sheet || (h.$1 == _sheet && (h.$2 > _row || (h.$2 == _row && h.$3 > _column))),
      orElse: () => all.first,
    );
    goTo(next);
    return cellLabel(next);
  }

  @override
  List<(int, int, int)> findAll(String query, FindOptions options) {
    final book = _book;
    if (book == null) return const [];
    return findAllCells(book, _sheet, query, options);
  }

  @override
  String cellLabel((int, int, int) cell) {
    final book = _book!;
    final (s, r, c) = cell;
    return '${book.sheets[s].name}!${cellName(r, c)}   ${book.sheets[s].input(r, c)}';
  }

  @override
  void goTo((int, int, int) cell) {
    final (s, r, c) = cell;
    if (s != _sheet) _grid.showSheet(s);
    Future<void>.delayed(const Duration(milliseconds: 30), () => _grid.select(CellRange.cell(r, c)));
  }

  @override
  String replaceCurrent(String query, String replacement, FindOptions options) {
    final m = _model;
    if (m == null) return '';
    final next = replaceInCell(m.input(_row, _column), query, replacement, options);
    if (next != null) {
      _change((book, sheet) => book.setCells(_sheet, {(_row, _column): next}));
    }
    return findNext(query, options);
  }

  @override
  int replaceAll(String query, String replacement, FindOptions options) {
    final book = _book;
    if (book == null || query.isEmpty) return 0;
    final hits = findAllCells(book, _sheet, query, options);
    if (hits.isEmpty) return 0;
    var count = 0;
    _change((book, sheet) {
      final bySheet = <int, Map<(int, int), String>>{};
      for (final (s, r, c) in hits) {
        if (book.sheets[s].protection.on && book.isCellLocked(s, r, c)) continue;
        final next = replaceInCell(book.sheets[s].input(r, c), query, replacement, options);
        if (next == null) continue;
        bySheet.putIfAbsent(s, () => {})[(r, c)] = next;
        count++;
      }
      bySheet.forEach((s, inputs) => book.setCells(s, inputs));
    });
    return count;
  }

  Future<void> _goToDialog() async {
    final text = await askText(context, 'Go To', 'Reference (e.g. B7, A1:C5 or a name)', initial: _range.name);
    if (text == null) return;
    var t = text.trim();
    final named = _book?.definedNameValue(t, _sheet);
    if (named != null) t = named;
    var sheet = _sheet;
    final bang = t.lastIndexOf('!');
    if (bang > 0) {
      var name = t.substring(0, bang);
      if (name.startsWith("'")) name = name.substring(1, name.length - 1).replaceAll("''", "'");
      sheet = _book?.sheetIndex(name) ?? -1;
      t = t.substring(bang + 1);
    }
    final range = CellRange.tryParse(t.toUpperCase());
    if (range == null || sheet < 0) {
      _snack('Reference isn\'t valid.');
      return;
    }
    if (sheet != _sheet) _grid.showSheet(sheet);
    Future<void>.delayed(const Duration(milliseconds: 30), () => _grid.select(range));
  }

  // -------------------------------------------------------------------------
  // Conditional formatting & validation
  // -------------------------------------------------------------------------

  Future<void> _cf(String kind) async {
    final book = _book;
    if (book == null) return;
    final ranges = [_sel];
    CfRule? rule;
    int dxf(int preset) {
      final p = kCfPresets[preset];
      return book.styles.addDxf(fontColor: p.$2, fill: p.$3, borderColor: p.$4);
    }

    String formulaValue(String v) {
      final n = parseNumber(v);
      if (n != null) return formatNumber(n);
      if (v.startsWith('=')) return v.substring(1);
      return '"${v.replaceAll('"', '""')}"';
    }

    final topLeft = cellName(_sel.top, _sel.left);
    switch (kind) {
      case 'greaterThan' || 'lessThan' || 'equal':
        final label = {'greaterThan': 'Greater Than', 'lessThan': 'Less Than', 'equal': 'Equal To'}[kind]!;
        final r = await showCfValueDialog(context, label, 'Format cells that are ${label.toUpperCase()}:', 1);
        if (r == null) return;
        rule = CfRule(ranges: ranges, type: 'cellIs', operator: kind, formulas: [formulaValue(r.$1[0])], dxfId: dxf(r.$2));
      case 'between':
        final r = await showCfValueDialog(context, 'Between', 'Format cells that are BETWEEN:', 2);
        if (r == null) return;
        rule = CfRule(ranges: ranges, type: 'cellIs', operator: 'between', formulas: [formulaValue(r.$1[0]), formulaValue(r.$1[1])], dxfId: dxf(r.$2));
      case 'text':
        final r = await showCfValueDialog(context, 'Text That Contains', 'Format cells that contain the text:', 1);
        if (r == null) return;
        final t = r.$1[0].replaceAll('"', '""');
        rule = CfRule(ranges: ranges, type: 'containsText', operator: 'containsText', text: r.$1[0], formulas: ['NOT(ISERROR(SEARCH("$t",$topLeft)))'], dxfId: dxf(r.$2));
      case 'duplicate' || 'unique':
        final r = await showCfValueDialog(context, kind == 'duplicate' ? 'Duplicate Values' : 'Unique Values', 'Format cells that contain ${kind == 'duplicate' ? 'duplicate' : 'unique'} values', 0);
        if (r == null) return;
        rule = CfRule(ranges: ranges, type: kind == 'duplicate' ? 'duplicateValues' : 'uniqueValues', dxfId: dxf(r.$2));
      case 'top10' || 'bottom10' || 'top10p' || 'bottom10p':
        final top = kind.startsWith('top');
        final percent = kind.endsWith('p');
        final r = await showCfValueDialog(context, '${top ? 'Top' : 'Bottom'} 10${percent ? '%' : ' Items'}', 'Format cells that rank in the ${top ? 'TOP' : 'BOTTOM'}:', 1, hint: '10');
        if (r == null) return;
        rule = CfRule(ranges: ranges, type: 'top10', rank: int.tryParse(r.$1[0]) ?? 10, percent: percent, bottom: !top, dxfId: dxf(r.$2));
      case 'above' || 'below':
        final r = await showCfValueDialog(context, kind == 'above' ? 'Above Average' : 'Below Average', 'Format cells that are ${kind.toUpperCase()} AVERAGE', 0);
        if (r == null) return;
        rule = CfRule(ranges: ranges, type: 'aboveAverage', aboveAverage: kind == 'above' ? null : false, dxfId: dxf(r.$2));
      case 'clearSelection':
        _change((book, sheet) {
          for (final rule in sheet.cfRules) {
            rule.ranges = [for (final r in rule.ranges) if (!_sel.contains(r.top, r.left) || !_sel.contains(r.bottom, r.right)) r];
          }
          sheet.cfRules.removeWhere((r) => r.ranges.isEmpty);
        }, format: true);
        return;
      case 'clearSheet':
        _change((book, sheet) => sheet.cfRules.clear(), format: true);
        return;
      default:
        if (kind.startsWith('bar:')) {
          rule = CfRule(ranges: ranges, type: 'dataBar', colors: [kind.substring(4)], cfvos: [('min', null), ('max', null)]);
        } else if (kind.startsWith('scale:')) {
          final colors = kind.substring(6).split('-');
          rule = CfRule(
            ranges: ranges,
            type: 'colorScale',
            colors: colors,
            cfvos: colors.length == 3 ? [('min', null), ('percentile', '50'), ('max', null)] : [('min', null), ('max', null)],
          );
        }
    }
    final add = rule;
    if (add == null) return;
    _change((book, sheet) {
      for (final r in sheet.cfRules) {
        r.priority++;
      }
      add.priority = 1;
      sheet.cfRules.insert(0, add);
    }, format: true);
  }

  /// Circle Invalid Data (DATA > Data Validation).
  void _circleInvalid() {
    final book = _book;
    if (book == null) return;
    final cells = invalidCells(book, _sheet);
    setState(() {
      _circles = cells;
      _circleSheet = _sheet;
    });
    if (cells.isEmpty) {
      _snack(_model!.validations.isEmpty ? 'This sheet has no data validation.' : 'No invalid data found.');
    } else if (cells.length >= 255) {
      _snack('Only the first 255 invalid cells are circled.');
    }
  }

  /// Conditional Formatting Rules Manager.
  Future<void> _manageCfRules() async {
    final book = _book;
    if (book == null) return;
    _grid.commitEditing();
    final rules = await showCfRulesManager(context, book, _sheet, _sel);
    if (rules == null) return;
    _change((book, sheet) => sheet.cfRules = rules, format: true);
  }

  /// REVIEW > Spelling: walks the sheet's text cells with the device's
  /// spell checker (system language), like Excel's Spelling dialog.
  Future<void> _checkSpelling() async {
    final m = _model;
    final book = _book;
    if (m == null || book == null) return;
    _grid.commitEditing();
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    final cells = spellCheckCells(m, _row, _column);
    if (cells.isEmpty) {
      inform(context, 'Microsoft Excel', 'There are no words to check on this sheet.');
      return;
    }
    final ignored = <String>{};
    final changeAll = <String, String>{};
    final updates = <(int, int), String>{};
    var anyResult = false;
    var cancelled = false;
    for (final (r, c) in cells) {
      if (cancelled || !mounted) break;
      var text = updates[(r, c)] ?? m.value(r, c);
      // Words already chosen with Change All.
      changeAll.forEach((from, to) => text = replaceWholeWord(text, from, to));
      List<SuggestionSpan>? spans;
      try {
        spans = await excelSpellCheckService.fetchSpellCheckSuggestions(locale, text);
      } catch (_) {
        spans = null;
      }
      if (spans == null) continue;
      anyResult = true;
      var delta = 0;
      for (final span in spans) {
        final start = span.range.start + delta, end = span.range.end + delta;
        if (start < 0 || end > text.length || start >= end) continue;
        final word = text.substring(start, end);
        if (ignored.contains(word.toLowerCase())) continue;
        if (changeAll.containsKey(word)) continue;
        _grid.select(CellRange.cell(r, c));
        final choice = await showSpellingDialog(context, SpellIssue(r, c, start, end, word, span.suggestions), text, cellName(r, c));
        if (choice == null || choice.$1 == SpellAction.cancel) {
          cancelled = true;
          break;
        }
        switch (choice.$1) {
          case SpellAction.ignoreOnce:
            break;
          case SpellAction.ignoreAll:
            ignored.add(word.toLowerCase());
          case SpellAction.change:
            text = text.replaceRange(start, end, choice.$2);
            delta += choice.$2.length - word.length;
          case SpellAction.changeAll:
            changeAll[word] = choice.$2;
            text = text.replaceRange(start, end, choice.$2);
            delta += choice.$2.length - word.length;
          case SpellAction.cancel:
            break;
        }
      }
      if (text != m.value(r, c)) updates[(r, c)] = text;
    }
    // Change All also reaches cells checked before the word was chosen.
    if (changeAll.isNotEmpty) {
      for (final (r, c) in cells) {
        var text = updates[(r, c)] ?? m.value(r, c);
        changeAll.forEach((from, to) => text = replaceWholeWord(text, from, to));
        if (text != m.value(r, c)) updates[(r, c)] = text;
      }
    }
    if (updates.isNotEmpty) {
      _change((book, sheet) {
        for (final e in updates.entries) {
          // Keep the cell text as text (no number guessing).
          book.setCells(_sheet, {e.key: e.value}, interpret: false);
        }
      });
    }
    if (!mounted) return;
    if (!anyResult) {
      inform(context, 'Spelling', 'Spell check isn\'t available on this device for the system language (${locale.toLanguageTag()}). Turn on a spell checker in Android Settings > System > Languages & input.');
    } else if (!cancelled) {
      inform(context, 'Microsoft Excel', 'The spelling check is complete for the entire sheet.');
    }
  }

  Future<void> _validation() async {
    final m = _model;
    if (m == null) return;
    final rule = await showValidationDialog(context, m.validationAt(_row, _column), [_sel]);
    if (rule == null) return;
    final target = _sel;
    _change((book, sheet) {
      // Remove the selection from rules that cover it (simple: drop rules
      // fully inside, keep the others).
      for (final r in sheet.validations) {
        r.ranges = [for (final x in r.ranges) if (!(target.contains(x.top, x.left) && target.contains(x.bottom, x.right))) x];
      }
      sheet.validations.removeWhere((r) => r.ranges.isEmpty || r.ranges.any((x) => x == target));
      if (rule.type != 'clear') sheet.validations.add(rule);
    });
  }

  Future<void> _onValidationList(int sheet, int row, int column) async {
    final book = _book;
    final rule = _model?.validationAt(row, column);
    if (book == null || rule == null) return;
    final items = validationList(book, sheet, rule);
    if (items.isEmpty) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          for (final i in items) ListTile(title: Text(i), onTap: () => Navigator.pop(ctx, i)),
        ]),
      ),
    );
    if (picked != null) _grid.setCells({(row, column): picked});
  }

  // -------------------------------------------------------------------------
  // Notes, protection
  // -------------------------------------------------------------------------

  Future<void> _editNote() async {
    final m = _model;
    if (m == null) return;
    final current = m.note(_row, _column);
    final text = await askText(context, current == null ? 'New Note' : 'Edit Note', cellName(_row, _column), initial: current?.text ?? '', multiline: true);
    if (text == null) return;
    _change((book, sheet) {
      if (text.trim().isEmpty) {
        sheet.notes.remove(cellName(_row, _column));
      } else {
        sheet.notes[cellName(_row, _column)] = NoteModel(current?.author ?? '', text);
      }
    });
  }

  void _deleteNote() {
    final r = _sel;
    _change((book, sheet) {
      for (final (row, c) in _cells(r)) {
        sheet.notes.remove(cellName(row, c));
      }
    });
  }

  void _nextNote(int direction) {
    final m = _model;
    if (m == null || m.notes.isEmpty) return;
    final cells = [for (final k in m.notes.keys) parseCellName(k)!]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    final index = cells.indexWhere((c) => c.$1 > _row || (c.$1 == _row && c.$2 > _column));
    (int, int) target;
    if (direction > 0) {
      target = index < 0 ? cells.first : cells[index];
    } else {
      final before = cells.lastIndexWhere((c) => c.$1 < _row || (c.$1 == _row && c.$2 < _column));
      target = before < 0 ? cells.last : cells[before];
    }
    _grid.select(CellRange.cell(target.$1, target.$2));
  }

  Future<void> _toggleSheetProtection() async {
    final m = _model;
    final book = _book;
    if (m == null || book == null) return;
    if (m.protection.on) {
      if (m.protection.hash.isNotEmpty) {
        final pw = await askText(context, 'Unprotect Sheet', 'Password', obscure: true);
        if (pw == null) return;
        if (legacyPasswordHash(pw) != m.protection.hash.toUpperCase()) {
          if (mounted) inform(context, 'Microsoft Excel', 'The password you supplied is not correct.');
          return;
        }
      }
      _snapshot();
      m.protection.on = false;
      m.protection.hash = '';
      _grid.refresh();
      _markDirty();
      return;
    }
    final pw = await askNewPassword(context, 'Protect Sheet', note: 'Protect worksheet and contents of locked cells.');
    if (pw == null) return;
    _snapshot();
    m.protection = SheetProtectionModel(on: true, hash: legacyPasswordHash(pw));
    _grid.refresh();
    _markDirty();
  }

  Future<void> _toggleWorkbookProtection() async {
    final book = _book;
    if (book == null) return;
    if (book.lockStructure) {
      if (book.workbookPasswordHash.isNotEmpty) {
        final pw = await askText(context, 'Unprotect Workbook', 'Password', obscure: true);
        if (pw == null) return;
        if (legacyPasswordHash(pw) != book.workbookPasswordHash.toUpperCase()) {
          if (mounted) inform(context, 'Microsoft Excel', 'The password you supplied is not correct.');
          return;
        }
      }
      _snapshot();
      book.lockStructure = false;
      book.workbookPasswordHash = '';
      _markDirty();
      return;
    }
    final pw = await askNewPassword(context, 'Protect Structure and Windows', note: 'Protect workbook for structure.');
    if (pw == null) return;
    _snapshot();
    book.lockStructure = true;
    book.workbookPasswordHash = legacyPasswordHash(pw);
    _markDirty();
  }

  // -------------------------------------------------------------------------
  // Sheets
  // -------------------------------------------------------------------------

  Future<void> _addSheet() async {
    if (!_workbookAllowed()) return;
    final book = _book;
    if (book == null) return;
    _snapshot();
    final index = addSheet(book, index: _sheet + 1);
    _grid.refresh();
    _grid.showSheet(index);
    _markDirty();
  }

  Future<void> _sheetMenu(int index, Offset position) async {
    final book = _book;
    if (book == null || !_editing) return;
    final hidden = book.sheets.where((s) => s.state != 'visible').isNotEmpty;
    final value = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx, position.dy),
      items: [
        const PopupMenuItem(value: 'insert', child: Text('Insert')),
        const PopupMenuItem(value: 'delete', child: Text('Delete')),
        const PopupMenuItem(value: 'rename', child: Text('Rename')),
        const PopupMenuItem(value: 'move', child: Text('Move or Copy…')),
        const PopupMenuItem(value: 'color', child: Text('Tab Color')),
        const PopupMenuItem(value: 'hide', child: Text('Hide')),
        PopupMenuItem(value: 'unhide', enabled: hidden, child: const Text('Unhide…')),
        PopupMenuItem(value: 'protect', child: Text(book.sheets[index].protection.on ? 'Unprotect Sheet…' : 'Protect Sheet…')),
      ],
    );
    if (value == null || !mounted) return;
    await _sheetAction(value, index);
  }

  Future<void> _sheetAction(String action, int index) async {
    final book = _book;
    if (book == null) return;
    if (action == 'protect') {
      await _toggleSheetProtection();
      return;
    }
    if (!_workbookAllowed()) return;
    switch (action) {
      case 'insert':
        await _addSheet();
      case 'delete':
        if (book.sheets.length <= 1) {
          inform(context, 'Microsoft Excel', 'A workbook must contain at least one visible worksheet.');
          return;
        }
        if (!await confirm(context, 'Delete', 'Microsoft Excel will permanently delete this sheet. Do you want to continue?', ok: 'Delete')) return;
        _snapshot();
        deleteSheet(book, index);
        _grid.refresh();
        _grid.showSheet(math.min(index, book.sheets.length - 1));
        _markDirty();
      case 'rename':
        final name = await askText(context, 'Rename Sheet', 'Sheet name', initial: book.sheets[index].name);
        if (name == null) return;
        if (!validSheetName(book, name, except: index)) {
          if (mounted) inform(context, 'Microsoft Excel', 'That sheet name is not valid or is already taken. Names can\'t be blank, exceed 31 characters, or contain \\ / ? * [ ] :');
          return;
        }
        _snapshot();
        renameSheet(book, index, name.trim());
        _grid.refresh();
        _markDirty();
      case 'move':
        await _moveOrCopy(index);
      case 'color':
        final c = await pickColor(context, 'Tab Color', noneLabel: 'No Color');
        if (c == null) return;
        _snapshot();
        book.sheets[index].tabColor = c.isEmpty ? null : c;
        _grid.refresh();
        _markDirty();
      case 'hide':
        if (book.sheets.where((s) => s.state == 'visible').length <= 1) {
          inform(context, 'Microsoft Excel', 'A workbook must contain at least one visible worksheet.');
          return;
        }
        _snapshot();
        book.sheets[index].state = 'hidden';
        final next = book.sheets.indexWhere((s) => s.state == 'visible');
        _grid.refresh();
        _grid.showSheet(next);
        _markDirty();
      case 'unhide':
        final hidden = [for (var i = 0; i < book.sheets.length; i++) if (book.sheets[i].state != 'visible') i];
        final pick = await pickOne(context, 'Unhide', [for (final i in hidden) book.sheets[i].name]);
        if (pick == null) return;
        _snapshot();
        book.sheets[hidden[pick]].state = 'visible';
        _grid.refresh();
        _grid.showSheet(hidden[pick]);
        _markDirty();
    }
  }

  Future<void> _moveOrCopy(int index) async {
    final book = _book;
    if (book == null) return;
    var before = index;
    var copy = false;
    final result = await showDialog<(int, bool)>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
            title: const Text('Move or Copy'),
            content: SizedBox(
              width: 320,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Align(alignment: Alignment.centerLeft, child: Text('Before sheet:')),
                SizedBox(
                  height: 220,
                  child: ListView(children: [
                    for (var i = 0; i <= book.sheets.length; i++)
                      RadioListTile<int>(
                        dense: true,
                        value: i,
                        groupValue: before,
                        title: Text(i == book.sheets.length ? '(move to end)' : book.sheets[i].name),
                        onChanged: (v) => setState(() => before = v ?? before),
                      ),
                  ]),
                ),
                CheckboxListTile(contentPadding: EdgeInsets.zero, value: copy, title: const Text('Create a copy'), onChanged: (v) => setState(() => copy = v == true)),
              ]),
            ),
            actions: okCancel(ctx, () => Navigator.pop(ctx, (before, copy))),
          )),
    );
    if (result == null) return;
    _snapshot();
    int shown;
    if (result.$2) {
      shown = copySheet(book, index, result.$1);
    } else {
      final to = result.$1 > index ? result.$1 - 1 : result.$1;
      moveSheet(book, index, to.clamp(0, book.sheets.length - 1));
      shown = to.clamp(0, book.sheets.length - 1);
    }
    _grid.refresh();
    _grid.showSheet(shown);
    _markDirty();
  }

  // -------------------------------------------------------------------------
  // Insert tab
  // -------------------------------------------------------------------------

  Anchor _anchorBesideSelection(int width, int height) {
    final r = _sel;
    final col = r.right + 2;
    return Anchor(col, r.top, col + width, r.top + height);
  }

  /// INSERT > Chart; with [newSheet] (INSERT > Chart in New Sheet) the chart
  /// is placed on a new worksheet of its own, like CHART > Chart in New Sheet.
  Future<void> _insertChart(String type, {bool newSheet = false}) async {
    final book = _book;
    final m = _model;
    if (book == null || m == null) return;
    if (newSheet && !_workbookAllowed()) return;
    final range = _range.isSingle ? currentRegion(m, _row, _column) : _sel;
    final result = await showChartDialog(context, book, _sheet, range, type);
    if (result == null) return;
    final (chartType, title, data, byRows) = result;
    if (!newSheet) {
      _change((book, sheet) {
        sheet.objects.add(SheetObject(
          kind: 'chart',
          anchor: _anchorBesideSelection(7, 15),
          chartType: chartType,
          title: title,
          dataSheet: sheet.name,
          seriesInRows: byRows,
          seriesRefs: seriesRefsForRange(book, _sheet, data.top, data.left, data.bottom, data.right, byRows: byRows),
        ));
      });
      return;
    }
    var target = 0;
    _change((book, sheet) {
      var n = 1;
      while (book.sheetIndex('Chart$n') >= 0) {
        n++;
      }
      final chart = SheetObject(
        kind: 'chart',
        anchor: Anchor(0, 0, 11, 24),
        chartType: chartType,
        title: title,
        dataSheet: sheet.name,
        seriesInRows: byRows,
        seriesRefs: seriesRefsForRange(book, _sheet, data.top, data.left, data.bottom, data.right, byRows: byRows),
      );
      target = addSheet(book, name: 'Chart$n', index: _sheet + 1);
      book.sheets[target]
        ..showGridLines = false
        ..objects.add(chart);
    }, structure: true);
    _grid.showSheet(target);
  }

  Future<void> _insertTextBox() async {
    final text = await askText(context, 'Text Box', 'Text', multiline: true);
    if (text == null || text.trim().isEmpty) return;
    _change((book, sheet) => sheet.objects.add(SheetObject(kind: 'textbox', anchor: _anchorBesideSelection(3, 4), text: text)));
  }

  Future<void> _insertPicture({bool camera = false}) async {
    Uint8List bytes;
    String ext;
    if (camera) {
      // The system camera app takes the photo; no extra permission needed.
      XFile? shot;
      try {
        shot = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 2048, maxHeight: 2048, imageQuality: 85);
      } catch (_) {
        _snack('The camera isn\'t available.');
        return;
      }
      if (shot == null) return;
      bytes = await shot.readAsBytes();
      ext = shot.name.split('.').last.toLowerCase();
      if (ext == 'jpg' || !const ['png', 'jpeg', 'gif', 'bmp'].contains(ext)) ext = 'jpeg';
    } else {
      final picked = await FilePicker.pickFiles(type: FileType.image);
      if (picked.isEmpty) return;
      final file = picked.first;
      final path = file.path;
      if (path == null) return;
      bytes = await File(path).readAsBytes();
      ext = file.name.split('.').last.toLowerCase();
      if (ext == 'jpg') ext = 'jpeg';
      if (!const ['png', 'jpeg', 'gif', 'bmp'].contains(ext)) {
        _snack('This picture format isn\'t supported (use PNG or JPEG).');
        return;
      }
    }
    if (!mounted) return;
    // Size from the image header when possible (default 4 x 12 cells).
    var cols = 4, rows = 12;
    try {
      final codec = await instantiateImageCodecFromBytes(bytes);
      if (codec != null) {
        cols = math.max(1, (codec.$1 / 64).round());
        rows = math.max(1, (codec.$2 / 20).round());
        if (cols > 10) {
          rows = (rows * 10 / cols).round();
          cols = 10;
        }
      }
    } catch (_) {}
    _change((book, sheet) => sheet.objects.add(SheetObject(kind: 'picture', anchor: _anchorBesideSelection(cols, rows), image: Uint8List.fromList(bytes), imageExt: ext)));
  }

  Future<(int, int)?> instantiateImageCodecFromBytes(Uint8List bytes) async {
    final image = await decodeImageFromList(bytes);
    final size = (image.width, image.height);
    image.dispose();
    return size;
  }

  Future<void> _insertLink() async {
    final m = _model;
    if (m == null) return;
    final address = TextEditingController(text: m.link(_row, _column) ?? '');
    final display = TextEditingController(text: m.value(_row, _column));
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Insert Hyperlink'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: display, decoration: const InputDecoration(labelText: 'Text to display')),
          TextField(controller: address, decoration: const InputDecoration(labelText: 'Address', helperText: 'https://… or #Sheet2!A1 for a place in this document')),
        ]),
        actions: [
          if (m.link(_row, _column) != null) TextButton(onPressed: () => Navigator.pop(ctx, ('', '')), child: const Text('Remove Link')),
          ...okCancel(ctx, () => Navigator.pop(ctx, (address.text.trim(), display.text))),
        ],
      ),
    );
    if (result == null) return;
    _change((book, sheet) {
      final key = cellName(_row, _column);
      if (result.$1.isEmpty) {
        sheet.links.remove(key);
        return;
      }
      var target = result.$1;
      if (!target.startsWith('#') && !target.contains(':')) target = 'https://$target';
      sheet.links[key] = target;
      if (result.$2.isNotEmpty || sheet.value(_row, _column).isEmpty) {
        book.setCells(_sheet, {(_row, _column): result.$2.isEmpty ? result.$1 : result.$2});
      }
      if (sheet.style(_row, _column)?['underline'] != true) {
        book.applyStyle(_sheet, [(_row, _column)], {'underline': true, 'color': '0563C1'});
      }
    });
  }

  Future<void> _insertSymbol() async {
    const symbols = ['©', '®', '™', '€', '£', '¥', '\$', '¢', '°', '±', '×', '÷', '≠', '≤', '≥', '∞', '√', '∑', 'π', 'µ', '§', '¶', '•', '…', '←', '→', '↑', '↓', '✓', '✗', '★', '☆', '♦', '½', '¼', '¾', 'ریال', '٪', '٫', '،'];
    final pick = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Symbol'),
        content: SizedBox(
          width: 300,
          child: Wrap(children: [
            for (final s in symbols)
              InkWell(
                onTap: () => Navigator.pop(ctx, s),
                child: Container(width: 44, height: 40, alignment: Alignment.center, child: Text(s, style: const TextStyle(fontSize: 18))),
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
    if (pick == null) return;
    final m = _model;
    if (m == null) return;
    _grid.beginEdit('${m.input(_row, _column)}$pick');
  }

  Future<void> _editObject() async {
    final m = _model;
    final i = _selectedObject;
    if (m == null || i == null || i >= m.objects.length) return;
    final o = m.objects[i];
    if (o.kind == 'textbox') {
      final text = await askText(context, 'Text Box', 'Text', initial: o.text, multiline: true);
      if (text == null) return;
      _change((book, sheet) {
        o.text = text;
        o.rawXml = null;
        o.rawRels.clear();
      });
    } else if (o.kind == 'chart') {
      final type = await pickOne(context, 'Change Chart Type', [for (final t in kChartTypes) t.$2], selected: kChartTypes.indexWhere((t) => t.$1 == o.chartType));
      if (type == null || !mounted) return;
      final title = await askText(context, 'Chart Title', 'Title', initial: o.title);
      _change((book, sheet) {
        o.chartType = kChartTypes[type].$1;
        if (title != null) o.title = title;
        o.rawXml = null;
        o.rawRels.clear();
        o.foreignChart = false;
      });
    }
  }

  void _deleteObject() {
    final i = _selectedObject;
    if (i == null) return;
    _change((book, sheet) {
      if (i < sheet.objects.length) sheet.objects.removeAt(i);
    });
    _grid.selectObject(null);
  }

  Widget _buildObject(BuildContext context, SheetObject o, int sheet) {
    final book = _book;
    switch (o.kind) {
      case 'chart':
        if (book == null) return const SizedBox.shrink();
        return IgnorePointer(child: ExcelChartView(type: o.chartType, title: o.title, data: ChartData.of(book, o, sheet), options: o));
      case 'picture':
        final image = o.image;
        return image == null ? const ColoredBox(color: Color(0xFFEFEFEF)) : Image.memory(image, fit: BoxFit.fill, gaplessPlayback: true);
      case 'textbox':
        return Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: Colors.white, border: Border.all(color: const Color(0xFFBFBFBF))),
          child: Text(o.text, style: const TextStyle(fontSize: 12)),
        );
    }
    return Container(
      decoration: BoxDecoration(border: Border.all(color: const Color(0xFFBFBFBF)), color: const Color(0x11000000)),
      alignment: Alignment.center,
      child: Text(o.name.startsWith('\u0000') ? 'Object' : (o.name.isEmpty ? 'Object' : o.name), style: const TextStyle(fontSize: 11)),
    );
  }

  // -------------------------------------------------------------------------
  // Page Layout
  // -------------------------------------------------------------------------

  void _pageSetup({String? orientation, int? paper, String? margins, bool? fitWidth, bool? printGrid, bool? printHeadings}) {
    _change((book, sheet) {
      var setup = sheet.raw['pageSetup'] ?? '<pageSetup/>';
      String setAttr(String xml, String name, String? value) {
        final m = RegExp(r'^<pageSetup\b([^>]*?)/?>').firstMatch(xml);
        var attrs = (m?.group(1) ?? '').replaceAll(RegExp('\\s*\\b$name="[^"]*"'), '');
        if (value != null) attrs = '$attrs $name="$value"';
        return '<pageSetup$attrs/>';
      }

      if (orientation != null) setup = setAttr(setup, 'orientation', orientation);
      if (paper != null) setup = setAttr(setup, 'paperSize', '$paper');
      if (fitWidth != null) {
        setup = setAttr(setup, 'fitToWidth', fitWidth ? '1' : null);
        setup = setAttr(setup, 'fitToHeight', fitWidth ? '0' : null);
        var pr = sheet.raw['sheetPr'] ?? '';
        pr = pr.replaceAll(RegExp(r'<pageSetUpPr\b[^>]*/>'), '');
        if (fitWidth) {
          if (pr.isEmpty || pr == '<sheetPr/>') {
            pr = '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>';
          } else if (pr.endsWith('/>')) {
            pr = '${pr.substring(0, pr.length - 2)}><pageSetUpPr fitToPage="1"/></sheetPr>';
          } else {
            pr = pr.replaceFirst('</sheetPr>', '<pageSetUpPr fitToPage="1"/></sheetPr>');
          }
        }
        sheet.raw['sheetPr'] = pr;
      }
      // pageSetup must keep its relationship id when it has one.
      sheet.raw['pageSetup'] = setup;
      if (margins != null) {
        const presets = {
          'Normal': (0.7, 0.7, 0.75, 0.75, 0.3, 0.3),
          'Wide': (1.0, 1.0, 1.0, 1.0, 0.5, 0.5),
          'Narrow': (0.25, 0.25, 0.75, 0.75, 0.3, 0.3),
        };
        final p = presets[margins]!;
        sheet.raw['pageMargins'] = '<pageMargins left="${p.$1}" right="${p.$2}" top="${p.$3}" bottom="${p.$4}" header="${p.$5}" footer="${p.$6}"/>';
      }
      if (printGrid != null || printHeadings != null) {
        final old = sheet.raw['printOptions'] ?? '';
        var grid = old.contains('gridLines="1"');
        var heads = old.contains('headings="1"');
        if (printGrid != null) grid = printGrid;
        if (printHeadings != null) heads = printHeadings;
        sheet.raw['printOptions'] = grid || heads ? '<printOptions${heads ? ' headings="1"' : ''}${grid ? ' gridLines="1"' : ''}/>' : '';
      }
    });
  }

  void _setPrintArea({bool clear = false}) {
    final book = _book;
    if (book == null) return;
    _change((book, sheet) {
      book.definedNames.removeWhere((d) => d.name == '_xlnm.Print_Area' && d.localSheet == _sheet);
      if (!clear) book.definedNames.add(DefinedNameModel('_xlnm.Print_Area', absoluteRef(book, _sheet, _sel), localSheet: _sheet));
    });
  }

  Future<void> _printTitles() async {
    final text = await askText(context, 'Print Titles', 'Rows to repeat at top (e.g. 1:1)', initial: '${_range.top + 1}:${_range.top + 1}');
    if (text == null) return;
    final m = RegExp(r'^\$?(\d+):\$?(\d+)$').firstMatch(text.trim());
    _change((book, sheet) {
      book.definedNames.removeWhere((d) => d.name == '_xlnm.Print_Titles' && d.localSheet == _sheet);
      if (m != null) {
        book.definedNames.add(DefinedNameModel('_xlnm.Print_Titles', '${quoteSheetName(sheet.name)}!\$${m.group(1)}:\$${m.group(2)}', localSheet: _sheet));
      }
    });
  }

  // -------------------------------------------------------------------------
  // Formulas tab
  // -------------------------------------------------------------------------

  Future<void> _insertFunction({String? category}) async {
    final fn = await showInsertFunctionDialog(context, category: category);
    if (fn == null) return;
    final m = _model;
    final current = m?.input(_row, _column) ?? '';
    _grid.beginEdit(current.startsWith('=') && !current.endsWith(')') ? '$current$fn(' : '=$fn(');
  }

  Future<void> _defineName({DefinedNameModel? editing}) async {
    final book = _book;
    if (book == null) return;
    final name = TextEditingController(text: editing?.name ?? '');
    final refers = TextEditingController(text: editing == null ? absoluteRef(book, _sheet, _sel) : editing.value);
    final comment = TextEditingController(text: editing?.comment ?? '');
    int? scope = editing?.localSheet;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
            title: Text(editing == null ? 'New Name' : 'Edit Name'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
              DropdownButtonFormField<int?>(
                initialValue: scope,
                decoration: const InputDecoration(labelText: 'Scope'),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('Workbook')),
                  for (var i = 0; i < book.sheets.length; i++) DropdownMenuItem<int?>(value: i, child: Text(book.sheets[i].name)),
                ],
                onChanged: (v) => setState(() => scope = v),
              ),
              TextField(controller: comment, decoration: const InputDecoration(labelText: 'Comment')),
              TextField(controller: refers, decoration: const InputDecoration(labelText: 'Refers to')),
            ]),
            actions: okCancel(ctx, () => Navigator.pop(ctx, true)),
          )),
    );
    if (result != true) return;
    final n = name.text.trim();
    final valid = RegExp(r'^[A-Za-z_\\][A-Za-z0-9_.]*$').hasMatch(n) && parseCellName(n) == null && n.length <= 255;
    final taken = book.definedNames.any((d) => d != editing && d.name.toLowerCase() == n.toLowerCase() && d.localSheet == scope);
    if (!valid || taken) {
      if (mounted) inform(context, 'Microsoft Excel', taken ? 'The name already exists. Enter a unique name.' : 'The name that you entered is not valid.');
      return;
    }
    var value = refers.text.trim();
    if (value.startsWith('=')) value = value.substring(1);
    _change((book, sheet) {
      if (editing != null) book.definedNames.remove(editing);
      book.definedNames.add(DefinedNameModel(n, value, localSheet: scope, comment: comment.text));
      book.recalculateAll();
    });
  }

  Future<void> _nameManager() async {
    final book = _book;
    if (book == null) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
        final names = book.definedNames.where((d) => !d.hidden && !d.name.startsWith('_xlnm.')).toList();
        return AlertDialog(
          title: const Text('Name Manager'),
          content: SizedBox(
            width: 380,
            height: 360,
            child: names.isEmpty
                ? const Center(child: Text('No names defined.'))
                : ListView(children: [
                    for (final d in names)
                      ListTile(
                        dense: true,
                        title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('=${d.value}   ${d.localSheet == null ? 'Workbook' : book.sheets[d.localSheet!].name}'),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            onPressed: () async {
                              Navigator.pop(ctx);
                              await _defineName(editing: d);
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18),
                            onPressed: () {
                              _change((book, sheet) => book.definedNames.remove(d));
                              setState(() {});
                            },
                          ),
                        ]),
                      ),
                  ]),
          ),
          actions: [
            TextButton(onPressed: () { Navigator.pop(ctx); _defineName(); }, child: const Text('New…')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ],
        );
      }),
    );
  }

  void _trace({required bool precedents}) {
    final m = _model;
    if (m == null) return;
    final arrows = List<(int, int, int, int)>.of(_arrows);
    if (precedents) {
      final f = m.formula(_row, _column);
      if (f == null) {
        _snack('The active cell doesn\'t contain a formula.');
        return;
      }
      for (final r in formulaReferences(f)) {
        if (r.sheet != null && r.sheet!.toLowerCase() != m.name.toLowerCase()) continue;
        arrows.add((r.top, r.left, _row, _column));
      }
    } else {
      m.formulas.forEach((key, f) {
        for (final r in formulaReferences(f)) {
          if (r.sheet != null && r.sheet!.toLowerCase() != m.name.toLowerCase()) continue;
          if (r.contains(_row, _column)) {
            final p = parseCellName(key)!;
            arrows.add((_row, _column, p.$1, p.$2));
            break;
          }
        }
      });
      if (arrows.length == _arrows.length) _snack('No formulas refer to the active cell.');
    }
    setState(() => _arrows = arrows);
  }

  Future<void> _errorChecking() async {
    final m = _model;
    if (m == null) return;
    final errors = <(int, int)>[];
    m.formulas.forEach((key, _) {
      final p = parseCellName(key)!;
      if (FormulaError.tryParse(m.value(p.$1, p.$2)) != null) errors.add(p);
    });
    errors.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    if (errors.isEmpty) {
      inform(context, 'Error Checking', 'The error check is complete for the entire sheet.');
      return;
    }
    final pick = await pickOne(context, 'Error Checking', [for (final (r, c) in errors) '${cellName(r, c)}   ${m.value(r, c)}   ${m.formula(r, c)}']);
    if (pick != null) _grid.select(CellRange.cell(errors[pick].$1, errors[pick].$2));
  }

  Future<void> _watchWindow() async {
    final book = _book;
    if (book == null) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
            title: const Text('Watch Window'),
            content: SizedBox(
              width: 360,
              height: 300,
              child: ListView(children: [
                for (final w in _watch)
                  ListTile(
                    dense: true,
                    title: Text(w),
                    subtitle: Text(resolveRefValues(book, w, _sheet).firstOrNull ?? ''),
                    trailing: IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => _watch.remove(w))),
                  ),
              ]),
            ),
            actions: [
              TextButton(
                onPressed: () => setState(() => _watch = [..._watch, '${quoteSheetName(book.sheets[_sheet].name)}!${cellName(_row, _column)}']),
                child: const Text('Add Watch'),
              ),
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            ],
          )),
    );
  }

  void _calculate({bool sheetOnly = false}) {
    _change((book, sheet) => book.recalculateAll(onlySheet: sheetOnly ? _sheet : null));
  }

  // -------------------------------------------------------------------------
  // Data tools
  // -------------------------------------------------------------------------

  Future<void> _textToColumns() async {
    const options = [(',', 'Comma'), (';', 'Semicolon'), ('\t', 'Tab'), (' ', 'Space'), ('|', 'Pipe (|)'), ('-', 'Dash (-)')];
    final pick = await pickOne(context, 'Convert Text to Columns', [for (final o in options) o.$2]);
    if (pick == null) return;
    final r = _sel;
    _change((book, sheet) => textToColumns(book, _sheet, r, options[pick].$1, treatConsecutive: options[pick].$1 == ' '));
  }

  Future<void> _removeDuplicates() async {
    final m = _model;
    if (m == null) return;
    final region = _range.isSingle ? currentRegion(m, _row, _column) : _sel;
    final headers = guessHeaders(m, region);
    final selected = {for (var c = region.left; c <= region.right; c++) c};
    var hasHeader = headers;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
            title: const Text('Remove Duplicates'),
            content: SizedBox(
              width: 320,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CheckboxListTile(contentPadding: EdgeInsets.zero, value: hasHeader, title: const Text('My data has headers'), onChanged: (v) => setState(() => hasHeader = v == true)),
                SizedBox(
                  height: 220,
                  child: ListView(children: [
                    for (var c = region.left; c <= region.right; c++)
                      CheckboxListTile(
                        dense: true,
                        value: selected.contains(c),
                        title: Text(hasHeader && m.value(region.top, c).isNotEmpty ? m.value(region.top, c) : 'Column ${columnName(c)}'),
                        onChanged: (v) => setState(() => v == true ? selected.add(c) : selected.remove(c)),
                      ),
                  ]),
                ),
              ]),
            ),
            actions: okCancel(ctx, () => Navigator.pop(ctx, true)),
          )),
    );
    if (ok != true || selected.isEmpty) return;
    var removed = 0;
    _change((book, sheet) => removed = removeDuplicates(book, _sheet, region, selected.toList()..sort(), hasHeader: hasHeader), structure: true);
    if (mounted) inform(context, 'Microsoft Excel', removed == 0 ? 'No duplicate values found.' : '$removed duplicate values found and removed.');
  }

  Future<void> _workbookStatistics() async {
    final book = _book;
    final m = _model;
    if (book == null || m == null) return;
    var cells = 0, formulas = 0;
    for (final s in book.sheets) {
      for (final row in s.rows) {
        cells += row.where((v) => v.isNotEmpty).length;
      }
      formulas += s.formulas.length;
    }
    final sheetCells = m.rows.fold<int>(0, (n, r) => n + r.where((v) => v.isNotEmpty).length);
    inform(
      context,
      'Workbook Statistics',
      'Current sheet: ${m.name}\n'
          '  End of sheet: ${m.usedRows == 0 ? 'A1' : cellName(m.usedRows - 1, math.max(0, m.usedColumns - 1))}\n'
          '  Cells with data: $sheetCells\n'
          '  Formulas: ${m.formulas.length}\n'
          '  Notes: ${m.notes.length}\n\n'
          'Workbook\n'
          '  Sheets: ${book.sheets.length}\n'
          '  Cells with data: $cells\n'
          '  Formulas: $formulas\n'
          '  Charts and objects: ${book.sheets.fold<int>(0, (n, s) => n + s.objects.length)}',
    );
  }

  // -------------------------------------------------------------------------
  // View
  // -------------------------------------------------------------------------

  void _freeze(String kind) {
    final m = _model;
    if (m == null) return;
    _snapshot();
    switch (kind) {
      case 'panes':
        m.freezeRows = _row;
        m.freezeColumns = _column;
      case 'top':
        m.freezeRows = 1;
        m.freezeColumns = 0;
      case 'first':
        m.freezeRows = 0;
        m.freezeColumns = 1;
      default:
        m.freezeRows = 0;
        m.freezeColumns = 0;
    }
    _grid.refresh();
    _markDirty();
  }

  void _toggleSheetView(void Function(SheetModel sheet) change) {
    final m = _model;
    if (m == null) return;
    change(m);
    _grid.refresh();
    if (_editing) _markDirty();
    setState(() {});
  }

  void _setZoom(double z) {
    _zoom.value = z.clamp(kMinGridZoom, kMaxGridZoom).toDouble();
    final m = _model;
    if (m != null) m.zoomScale = (_zoom.value * 100).round();
  }

  // -------------------------------------------------------------------------
  // Ribbon
  // -------------------------------------------------------------------------

  Widget _big(IconData icon, String label, VoidCallback? onPressed, {bool active = false}) => OfficeBigButton(
        icon: icon,
        label: label,
        accent: _green,
        active: active,
        onPressed: onPressed,
      );

  Widget _menu<T>(IconData icon, String label, List<PopupMenuEntry<T>> Function() items, ValueChanged<T> onSelected, {bool active = false}) =>
      OfficeMenuButton<T>(
        face: OfficeButtonFace(label: label, icon: icon, hasMenu: true, accent: _green, active: active),
        itemBuilder: (_) => items(),
        onSelected: onSelected,
      );

  PopupMenuItem<String> _item(String value, String label, [IconData? icon]) => PopupMenuItem<String>(
        value: value,
        height: 38,
        child: Row(children: [
          if (icon != null) ...[Icon(icon, size: 18, color: OfficeStyle.soft), const SizedBox(width: 10)],
          Flexible(child: Text(label, style: const TextStyle(fontSize: 13.5))),
        ]),
      );

  PopupMenuItem<String> _header(String label) => PopupMenuItem<String>(
        enabled: false,
        height: 28,
        child: Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: kExcelGreen)),
      );

  Widget _letter(String letter, String tooltip, bool active, VoidCallback onPressed, {bool bold = false, bool italic = false, bool underline = false}) =>
      OfficeLetterButton(letter: letter, tooltip: tooltip, active: active, onPressed: onPressed, accent: _green, bold: bold, italic: italic, underline: underline);

  Widget _colorButton(IconData icon, String label, String color, VoidCallback onApply, VoidCallback onPick) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OfficeBigButton(
            leading: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 20, color: OfficeStyle.ink),
              Container(width: 18, height: 4, color: hexToColor(color) ?? Colors.black),
            ]),
            label: label,
            accent: _green,
            onPressed: onApply,
          ),
          InkWell(onTap: onPick, child: const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: Icon(Icons.arrow_drop_down, size: 18))),
        ],
      );

  /// Ribbon tabs, laid out like OfficeSuite Sheets: the standard tabs and the
  /// contextual tab of the selected object. File commands (Save As, CSV,
  /// templates, password, PDF, print) and Undo/Redo live only in the top bar
  /// and its ⋮ menu, never in a tab. Excel-only extras that OfficeSuite lacks
  /// sit at the end of the closest tab in a "More" group.
  List<String> get _tabNames => [
        'HOME', 'INSERT', 'FORMAT', 'FORMULAS', 'DATA', 'VIEW', 'REVIEW', //
        ..._contextualTabs,
      ];

  TableModel? get _activeTable => _editing ? _model?.tableAt(_row, _column) : null;

  SheetObject? get _selectedChart {
    final i = _selectedObject;
    final m = _model;
    if (!_editing || i == null || m == null || i >= m.objects.length) return null;
    final o = m.objects[i];
    return o.kind == 'chart' ? o : null;
  }

  List<String> get _contextualTabs => [
        if (_activeTable != null && _selectedChart == null) 'TABLE DESIGN',
        if (_selectedChart != null) 'CHART',
      ];

  String get _tabName {
    final names = _tabNames;
    if (_tab >= names.length) _tab = 0;
    return names[_tab];
  }

  List<OfficeGroup> _groups() {
    final m = _model;
    switch (_tabName) {
      case 'HOME':
        return _homeGroups(m);
      case 'INSERT':
        return _insertGroups();
      case 'FORMAT':
        return _formatGroups(m);
      case 'FORMULAS':
        return _formulaGroups(m);
      case 'DATA':
        return _dataGroups(m);
      case 'VIEW':
        return _viewGroups(m);
      case 'REVIEW':
        return _reviewGroups(m);
      default:
        return _contextGroups();
    }
  }

  List<OfficeGroup> _homeGroups(SheetModel? m) {
    final s = _activeStyle;
    return [
      OfficeGroup(caption: 'Clipboard', children: [
        _menu<String>(Icons.content_paste, 'Paste', () => [
              _item('all', 'Paste', Icons.content_paste),
              _item('formulas', 'Formulas', Icons.functions),
              _item('values', 'Values', Icons.looks_one_outlined),
              _item('formats', 'Formatting', Icons.format_paint_outlined),
              _item('transpose', 'Transpose', Icons.swap_horiz),
              _item('special', 'Paste Special…', Icons.more_horiz),
            ], (v) async {
          if (v == 'special') {
            final r = await showPasteSpecialDialog(context);
            if (r != null) _paste(what: r.$1, transpose: r.$2, skipBlanks: r.$3);
          } else if (v == 'transpose') {
            _paste(transpose: true);
          } else {
            _paste(what: v);
          }
        }),
        _big(Icons.content_cut, 'Cut', () => _copy(cut: true)),
        _big(Icons.content_copy, 'Copy', _copy),
        _PainterButton(mode: _painterMode, onTap: _formatPainterTap, onDoubleTap: _formatPainterDouble),
      ]),
      OfficeGroup(caption: 'Font', children: [
        _menu<String>(Icons.font_download_outlined, (s['fontFamily'] as String?) ?? 'Calibri',
            () => [for (final f in kFontNames) _item(f, f)], (v) => _style({'fontName': v})),
        _menu<String>(Icons.format_size, formatNumber((s['fontSize'] as num?)?.toDouble() ?? 11),
            () => [for (final z in kFontSizes) _item(formatNumber(z), formatNumber(z))], (v) => _style({'fontSize': double.parse(v)})),
        _colorButton(Icons.format_color_text, 'Font Color', _fontColor, () => _style({'color': _fontColor}), () async {
          final c = await pickColor(context, 'Font Color', noneLabel: 'Automatic');
          if (c == null) return;
          if (c.isNotEmpty) setState(() => _fontColor = c);
          _style({'color': c});
        }),
        _letter('B', 'Bold', s['bold'] == true, () => _toggle('bold'), bold: true),
        _letter('I', 'Italic', s['italic'] == true, () => _toggle('italic'), italic: true),
        _letter('U', 'Underline', s['underline'] == true, () => _toggle('underline'), underline: true),
        _big(Icons.strikethrough_s, 'Strikethrough', () => _toggle('strike'), active: s['strike'] == true),
        _menu<String>(Icons.border_all, 'Borders', () => [
              _item('bottom', 'Bottom Border', Icons.border_bottom),
              _item('top', 'Top Border', Icons.border_top),
              _item('left', 'Left Border', Icons.border_left),
              _item('right', 'Right Border', Icons.border_right),
              const PopupMenuDivider(),
              _item('none', 'No Border', Icons.border_clear),
              _item('all', 'All Borders', Icons.border_all),
              _item('outside', 'Outside Borders', Icons.border_outer),
              _item('thickBox', 'Thick Outside Borders', Icons.check_box_outline_blank),
              const PopupMenuDivider(),
              _item('bottomDouble', 'Bottom Double Border', Icons.border_bottom),
              _item('thickBottom', 'Thick Bottom Border', Icons.border_bottom),
              _item('topBottom', 'Top and Bottom Border', Icons.border_horizontal),
              _item('topDoubleBottom', 'Top and Double Bottom Border', Icons.border_horizontal),
              const PopupMenuDivider(),
              _item('color', 'Line Color…', Icons.color_lens_outlined),
              _item('style', 'Line Style…', Icons.line_style),
              _item('more', 'More Borders…', Icons.more_horiz),
            ], (v) async {
          if (v == 'color') {
            final c = await pickColor(context, 'Line Color', noneLabel: 'Automatic');
            if (c != null) setState(() => _borderColor = c.isEmpty ? null : c);
          } else if (v == 'style') {
            const styles = ['thin', 'medium', 'thick', 'double', 'dashed', 'dotted', 'hair', 'mediumDashed', 'dashDot'];
            final i = await pickOne(context, 'Line Style', styles, selected: styles.indexOf(_borderStyle));
            if (i != null) setState(() => _borderStyle = styles[i]);
          } else if (v == 'more') {
            _formatCells();
          } else {
            _borders(v);
          }
        }),
        _colorButton(Icons.format_color_fill, 'Fill Color', _fillColor, () => _style({'fill': _fillColor}), () async {
          final c = await pickColor(context, 'Fill Color');
          if (c == null) return;
          if (c.isNotEmpty) setState(() => _fillColor = c);
          _style({'fill': c});
        }),
      ]),
      OfficeGroup(caption: 'Alignment', children: [
        _big(Icons.vertical_align_top, 'Top Align', () => _style({'valign': 'top'}), active: s['valign'] == 'top'),
        _big(Icons.vertical_align_center, 'Middle Align', () => _style({'valign': 'center'}), active: s['valign'] == 'center'),
        _big(Icons.vertical_align_bottom, 'Bottom Align', () => _style({'valign': 'bottom'}), active: s['valign'] == null),
        _big(Icons.format_align_left, 'Align Left', () => _style({'align': 'left'}), active: s['align'] == 'left'),
        _big(Icons.format_align_center, 'Center', () => _style({'align': 'center'}), active: s['align'] == 'center'),
        _big(Icons.format_align_right, 'Align Right', () => _style({'align': 'right'}), active: s['align'] == 'right'),
        _big(Icons.wrap_text, 'Wrap Text', () => _toggle('wrap'), active: s['wrap'] == true),
        _menu<String>(Icons.merge_type, 'Merge & Center', () => [
              _item('center', 'Merge & Center', Icons.merge_type),
              _item('across', 'Merge Across', Icons.table_rows_outlined),
              _item('cells', 'Merge Cells', Icons.crop_square),
              _item('unmerge', 'Unmerge Cells', Icons.call_split),
            ], _merge),
      ]),
      OfficeGroup(caption: 'Number', children: [
        _menu<String>(Icons.attach_money, 'Accounting', () => [
              _header('Accounting'),
              for (final c in kCurrencies) _item('acc:${c.$1}', '${c.$1}  Accounting'),
              _header('Currency'),
              for (final c in kCurrencies) _item('cur:${c.$1}', '${c.$1}  Currency'),
            ], (v) {
          final symbol = v.substring(4);
          _style({'formatCode': v.startsWith('acc') ? accountingFormat(symbol) : currencyFormat(symbol)});
        }),
        _big(Icons.percent, 'Percent Style', () => _style({'formatCode': '0%'})),
      ]),
      OfficeGroup(caption: 'Editing', children: [
        _autoSumMenu(),
      ]),
      OfficeGroup(caption: 'Cells', children: [
        _menu<String>(Icons.add_box_outlined, 'Insert', () => [
              _item('rows', 'Insert Sheet Rows'),
              _item('columns', 'Insert Sheet Columns'),
              _item('sheet', 'Insert Sheet'),
            ], (v) => switch (v) {
              'rows' => _insertRows(),
              'columns' => _insertColumns(),
              _ => _addSheet(),
            }),
        _menu<String>(Icons.indeterminate_check_box_outlined, 'Delete', () => [
              _item('rows', 'Delete Sheet Rows'),
              _item('columns', 'Delete Sheet Columns'),
              _item('sheet', 'Delete Sheet'),
            ], (v) => switch (v) {
              'rows' => _deleteRows(),
              'columns' => _deleteColumns(),
              _ => _sheetAction('delete', _sheet),
            }),
        _menu<String>(Icons.grid_view, 'Cells', () => [
              _item('insert', 'Insert Cells…', Icons.add_box_outlined),
              _item('delete', 'Delete Cells…', Icons.indeterminate_check_box_outlined),
            ], (v) => _insertCellsDialog(delete: v == 'delete')),
        _menu<String>(Icons.search, 'Find & Replace', () => [
              _item('find', 'Find…', Icons.search),
              _item('replace', 'Replace…', Icons.find_replace),
            ], (v) => showFindReplaceDialog(context, this, replace: v == 'replace')),
      ]),
      OfficeGroup(caption: 'More', children: [
        _big(Icons.text_increase, 'Increase Font Size', () => _fontSizeStep(1)),
        _big(Icons.text_decrease, 'Decrease Font Size', () => _fontSizeStep(-1)),
        _menu<String>(Icons.text_rotate_up, 'Orientation', () => [
              _item('45', 'Angle Counterclockwise', Icons.text_rotation_angleup),
              _item('135', 'Angle Clockwise', Icons.text_rotation_angledown),
              _item('255', 'Vertical Text', Icons.text_rotate_vertical),
              _item('90', 'Rotate Text Up', Icons.text_rotate_up),
              _item('180', 'Rotate Text Down', Icons.text_rotation_down),
              _item('0', 'No Rotation', Icons.text_rotation_none),
              _item('format', 'Format Cell Alignment…', Icons.more_horiz),
            ], (v) => v == 'format' ? _formatCells(tab: 1) : _style({'rotation': int.parse(v)})),
        _big(Icons.keyboard_return, 'Line Break', _lineBreak),
        _big(Icons.format_indent_decrease, 'Decrease Indent', () => _style({'indent': math.max(0, ((s['indent'] as num?)?.toInt() ?? 0) - 1), if (s['align'] == null) 'align': 'left'})),
        _big(Icons.format_indent_increase, 'Increase Indent', () => _style({'indent': ((s['indent'] as num?)?.toInt() ?? 0) + 1, if (s['align'] == null) 'align': 'left'})),
        _menu<String>(Icons.tag, _numberCategoryOf(_activeFormat), () => [
              for (final c in kNumberCategories.where((c) => c != 'Custom')) _item(c, '$c   ${_preview(c)}'),
              _item('more', 'More Number Formats…'),
            ], (v) => v == 'more' ? _formatCells() : _style({'formatCode': formatForCategory(v)})),
        _big(Icons.more_horiz, 'Comma Style', () => _style({'formatCode': '_(* #,##0.00_);_(* \\(#,##0.00\\);_(* "-"??_);_(@_)'})),
        _big(Icons.exposure_plus_1, 'Increase Decimal', () => _decimals(1)),
        _big(Icons.exposure_neg_1, 'Decrease Decimal', () => _decimals(-1)),
        _menu<String>(Icons.south, 'Fill', () => [
              _item('down', 'Down', Icons.south),
              _item('right', 'Right', Icons.east),
              _item('up', 'Up', Icons.north),
              _item('left', 'Left', Icons.west),
              _item('series', 'Series…', Icons.linear_scale),
            ], (v) => v == 'series' ? _fillSeriesDialog() : _fill(v)),
      ]),
    ];
  }

  List<OfficeGroup> _insertGroups() => [
        OfficeGroup(caption: 'Tables', children: [_big(Icons.table_chart_outlined, 'Table', () => _insertTable(style: 'TableStyleMedium2'))]),
        OfficeGroup(caption: 'Illustrations', children: [
          _big(Icons.image_outlined, 'Pictures', _insertPicture),
          _big(Icons.photo_camera_outlined, 'Camera', () => _insertPicture(camera: true)),
        ]),
        OfficeGroup(caption: 'Charts', children: [
          _menu<String>(Icons.insert_chart_outlined, 'Chart', () => [for (final t in kChartTypes) _item(t.$1, t.$2, t.$3)], (v) => _insertChart(v)),
          _menu<String>(Icons.drive_file_move_outline, 'Chart in New Sheet', () => [for (final t in kChartTypes) _item(t.$1, t.$2, t.$3)],
              (v) => _insertChart(v, newSheet: true)),
        ]),
        OfficeGroup(caption: 'Links', children: [_big(Icons.link, 'Link', _insertLink)]),
        OfficeGroup(caption: 'Notes', children: [_big(Icons.sticky_note_2_outlined, 'Note', _editNote)]),
        OfficeGroup(caption: 'Text', children: [_big(Icons.text_fields, 'Text Box', _insertTextBox)]),
        OfficeGroup(caption: 'More', children: [_big(Icons.emoji_symbols, 'Symbol', _insertSymbol)]),
      ];

  List<OfficeGroup> _formatGroups(SheetModel? m) {
    final s = _activeStyle;
    final setup = m?.raw['pageSetup'] ?? '';
    final printOpts = m?.raw['printOptions'] ?? '';
    return [
      OfficeGroup(caption: 'Format Cells', children: [
        _big(Icons.tag, 'Number Format', () => _formatCells()),
        _big(Icons.format_align_center, 'Alignment', () => _formatCells(tab: 1)),
        _big(Icons.font_download_outlined, 'Cell Font', () => _formatCells(tab: 2)),
      ]),
      OfficeGroup(caption: 'Rows & Columns', children: [
        _big(Icons.visibility_off_outlined, 'Hide Rows', () => _hide(rows: true, hide: true)),
        _big(Icons.visibility_outlined, 'Unhide Rows', () => _hide(rows: true, hide: false)),
        _big(Icons.visibility_off, 'Hide Columns', () => _hide(rows: false, hide: true)),
        _big(Icons.visibility, 'Unhide Columns', () => _hide(rows: false, hide: false)),
        _menu<String>(Icons.fit_screen_outlined, 'AutoFit', () => [
              _item('col', 'AutoFit Column Width'),
              _item('row', 'AutoFit Row Height'),
            ], (v) => v == 'col' ? _autoFitColumns() : _autoFitRows()),
        _menu<String>(Icons.height, 'Row Height / Column Width', () => [
              _item('row', 'Row Height…'),
              _item('col', 'Column Width…'),
            ], (v) => v == 'row' ? _rowHeight() : _columnWidth()),
      ]),
      OfficeGroup(caption: 'Sheet', children: [
        _big(Icons.drive_file_rename_outline, 'Rename Sheet', () => _sheetAction('rename', _sheet)),
      ]),
      OfficeGroup(caption: 'Styles', children: [
        _cfMenu(),
        _big(Icons.edit_note, 'Edit Link', m?.link(_row, _column) == null ? null : _insertLink),
        _menu<String>(Icons.cleaning_services_outlined, 'Clear', () => [
              _item('all', 'Clear All'),
              _item('formats', 'Clear Formats'),
              _item('contents', 'Clear Contents'),
              _item('notes', 'Clear Comments and Notes'),
              _item('links', 'Clear Hyperlinks'),
            ], _clear),
      ]),
      OfficeGroup(caption: 'More', children: [
        _menu<String>(Icons.palette_outlined, 'Cell Styles', () => [
              _header('Good, Bad and Neutral'),
              for (final n in ['Normal', 'Bad', 'Good', 'Neutral']) _item(n, n),
              _header('Data and Model'),
              for (final n in ['Calculation', 'Input', 'Output', 'Note', 'Warning Text']) _item(n, n),
              _header('Titles and Headings'),
              for (final n in ['Title', 'Heading 1', 'Heading 2', 'Total']) _item(n, n),
              _header('Number Format'),
              for (final n in ['Comma', 'Currency', 'Percent']) _item(n, n),
            ], _cellStyle),
        _big(Icons.table_view_outlined, 'Format as Table', () => _insertTable(pickStyle: true)),
        _big(Icons.color_lens_outlined, 'Tab Color', () => _sheetAction('color', _sheet)),
        _big(Icons.tab_unselected, 'Hide Sheet', () => _sheetAction('hide', _sheet)),
        _big(Icons.tab, 'Unhide Sheet', () => _sheetAction('unhide', _sheet)),
        _big(Icons.drive_file_move_outline, 'Move or Copy Sheet', () => _sheetAction('move', _sheet)),
        _big(s['locked'] == false ? Icons.lock_outline : Icons.lock_open, s['locked'] == false ? 'Lock Cell' : 'Unlock Cell', () => _lockCells(s['locked'] == false)),
      ]),
      OfficeGroup(caption: 'Page Setup', children: [
        _menu<String>(Icons.margin, 'Margins', () => [_item('Normal', 'Normal'), _item('Wide', 'Wide'), _item('Narrow', 'Narrow')], (v) => _pageSetup(margins: v)),
        _menu<String>(Icons.crop_portrait, 'Page Orientation', () => [_item('portrait', 'Portrait', Icons.crop_portrait), _item('landscape', 'Landscape', Icons.crop_landscape)],
            (v) => _pageSetup(orientation: v), active: setup.contains('landscape')),
        _menu<String>(Icons.description_outlined, 'Size', () => [_item('1', 'Letter'), _item('5', 'Legal'), _item('9', 'A4'), _item('8', 'A3'), _item('11', 'A5')],
            (v) => _pageSetup(paper: int.parse(v))),
        _menu<String>(Icons.print_outlined, 'Print Area', () => [_item('set', 'Set Print Area'), _item('clear', 'Clear Print Area')],
            (v) => _setPrintArea(clear: v == 'clear')),
        _big(Icons.title, 'Print Titles', _printTitles),
        _big(Icons.fit_screen_outlined, 'Fit to 1 Page Wide', () => _pageSetup(fitWidth: !setup.contains('fitToWidth')), active: setup.contains('fitToWidth')),
        _big(Icons.grid_4x4, 'Gridlines Print', () => _pageSetup(printGrid: !printOpts.contains('gridLines="1"')), active: printOpts.contains('gridLines="1"')),
        _big(Icons.view_headline, 'Headings View', () => _toggleSheetView((s) => s.showHeadings = !s.showHeadings), active: m?.showHeadings ?? true),
        _big(Icons.print, 'Headings Print', () => _pageSetup(printHeadings: !printOpts.contains('headings="1"')), active: printOpts.contains('headings="1"')),
        _big(Icons.format_textdirection_r_to_l, 'Sheet Right-to-Left', () => _toggleSheetView((s) => s.rtl = !s.rtl), active: m?.rtl ?? false),
      ]),
    ];
  }

  List<OfficeGroup> _formulaGroups(SheetModel? m) => [
        OfficeGroup(caption: 'Function Library', children: [
          _autoSumMenu(),
          for (final c in const [('Financial', Icons.account_balance_outlined), ('Logical', Icons.rule), ('Text', Icons.text_snippet_outlined), ('Date & Time', Icons.event_outlined), ('Lookup & Reference', Icons.manage_search), ('Math & Trig', Icons.calculate_outlined)])
            _big(c.$2, c.$1, () => _insertFunction(category: c.$1)),
          _menu<String>(Icons.more_horiz, 'More Functions', () => [_item('Statistical', 'Statistical'), _item('Information', 'Information'), _item('Database', 'Database')], (v) => _insertFunction(category: v)),
        ]),
        OfficeGroup(caption: 'Defined Names', children: [
          _big(Icons.label_outline, 'Define Name', () => _defineName()),
          _big(Icons.list_alt, 'Name Manager', _nameManager),
        ]),
        OfficeGroup(caption: 'Calculation', children: [
          _big(Icons.calculate, 'Calculate Now', () => _calculate()),
          _big(Icons.functions, 'Insert Function', () => _insertFunction()),
        ]),
        OfficeGroup(caption: 'More', children: [
          _menu<String>(Icons.input, 'Use in Formula', () => [
                for (final d in (_book?.definedNames ?? const <DefinedNameModel>[]).where((d) => !d.hidden && !d.name.startsWith('_xlnm.'))) _item(d.name, d.name),
              ], (v) {
            final current = m?.input(_row, _column) ?? '';
            _grid.beginEdit(current.startsWith('=') ? '$current$v' : '=$v');
          }),
          _big(Icons.table_view, 'Calculate Sheet', () => _calculate(sheetOnly: true)),
          _menu<String>(Icons.settings_outlined, 'Calculation Options', () => [
                CheckedPopupMenuItem(value: 'auto', checked: !(_book?.manualCalc ?? false), child: const Text('Automatic')),
                CheckedPopupMenuItem(value: 'manual', checked: _book?.manualCalc ?? false, child: const Text('Manual')),
              ], (v) {
            _change((book, sheet) {
              book.manualCalc = v == 'manual';
              if (!book.manualCalc) book.recalculateAll();
            });
          }),
          _big(Icons.call_received, 'Trace Precedents', () => _trace(precedents: true)),
          _big(Icons.call_made, 'Trace Dependents', () => _trace(precedents: false)),
          _big(Icons.highlight_off, 'Remove Arrows', _arrows.isEmpty ? null : () => setState(() => _arrows = const [])),
          _big(Icons.code, 'Show Formulas', () => setState(() => _showFormulas = !_showFormulas), active: _showFormulas),
          _big(Icons.error_outline, 'Error Checking', _errorChecking),
          _big(Icons.visibility_outlined, 'Watch Window', _watchWindow),
        ]),
      ];

  List<OfficeGroup> _dataGroups(SheetModel? m) => [
        OfficeGroup(caption: 'Sort & Filter', children: [
          _big(Icons.arrow_upward, 'Sort A to Z', () => _quickSort(true)),
          _big(Icons.arrow_downward, 'Sort Z to A', () => _quickSort(false)),
          _big(Icons.sort, 'Sort', _customSort),
          _big(Icons.filter_alt_outlined, 'Filter', _toggleFilter, active: m?.autoFilter != null),
          _big(Icons.filter_alt_off_outlined, 'Clear', m?.autoFilter?.hasConditions == true ? _clearFilter : null),
          _big(Icons.refresh, 'Reapply', m?.autoFilter == null ? null : _reapplyFilter),
        ]),
        OfficeGroup(caption: 'Data Tools', children: [
          _big(Icons.fact_check_outlined, 'Data Validation', _validation),
          _big(Icons.radio_button_unchecked, 'Circle Invalid Data', _circleInvalid),
          _big(Icons.layers_clear_outlined, 'Clear Validation Circles', () => setState(() => _circles = const [])),
        ]),
        OfficeGroup(caption: 'More', children: [
          _big(Icons.playlist_remove, 'Remove Duplicates', _removeDuplicates),
          _big(Icons.view_week_outlined, 'Text to Columns', _textToColumns),
          _big(Icons.rule_folder_outlined, 'Clear Validation', () {
            final target = _sel;
            _change((book, sheet) => sheet.validations.removeWhere((r) => r.ranges.any((x) => x.intersects(target))));
          }),
        ]),
      ];

  List<OfficeGroup> _viewGroups(SheetModel? m) => [
        OfficeGroup(caption: 'Navigate', children: [
          _big(Icons.near_me_outlined, 'Go to Cell', _goToDialog),
        ]),
        OfficeGroup(caption: 'Zoom', children: [
          _menu<String>(Icons.zoom_in, 'Zoom', () => [for (final z in const [50, 75, 100, 125, 150, 200]) _item('$z', '$z%')], (v) => _setZoom(int.parse(v) / 100)),
          _big(Icons.crop_free, 'Zoom to 100%', () => _setZoom(1)),
        ]),
        OfficeGroup(caption: 'Window', children: [
          _big(Icons.fullscreen, 'Full Screen', () => _setFullScreen(true)),
          _menu<String>(Icons.ac_unit, 'Freeze Panes', () => [
                _item('panes', 'Freeze Panes'),
                _item('top', 'Freeze Top Row'),
                _item('first', 'Freeze First Column'),
                _item('none', 'Unfreeze Panes'),
              ], _freeze, active: (m?.freezeRows ?? 0) > 0 || (m?.freezeColumns ?? 0) > 0),
        ]),
        OfficeGroup(caption: 'Show', children: [
          _big(Icons.grid_on, 'Gridlines', () => _toggleSheetView((s) => s.showGridLines = !s.showGridLines), active: m?.showGridLines ?? true),
          _big(Icons.insert_chart_outlined, 'Charts', _chartList),
          _big(Icons.select_all, 'Select All', _grid.selectAll),
        ]),
        OfficeGroup(caption: 'More', children: [
          _big(Icons.short_text, 'Formula Bar', () => setState(() => _showFormulaBar = !_showFormulaBar), active: _showFormulaBar),
          _big(Icons.view_headline, 'Headings', () => setState(() => _showHeadings = !_showHeadings), active: _showHeadings),
          _big(Icons.center_focus_strong_outlined, 'Zoom to Selection', _grid.zoomToSelection),
          _big(Icons.zoom_in, 'Zoom In', () => _setZoom(_zoom.value + 0.1)),
          _big(Icons.zoom_out, 'Zoom Out', () => _setZoom(_zoom.value - 0.1)),
        ]),
      ];

  List<OfficeGroup> _reviewGroups(SheetModel? m) {
    final protected = m?.protection.on ?? false;
    return [
      OfficeGroup(caption: 'Proofing', children: [
        _big(Icons.spellcheck, 'Spelling', _checkSpelling),
      ]),
      OfficeGroup(caption: 'Notes', children: [
        _big(Icons.sticky_note_2_outlined, m?.note(_row, _column) == null ? 'New Note' : 'Edit Note', _editNote),
        _big(Icons.delete_outline, 'Delete Note', m?.note(_row, _column) == null ? null : _deleteNote),
        _big(Icons.skip_previous_outlined, 'Previous Note', () => _nextNote(-1)),
        _big(Icons.skip_next_outlined, 'Next Note', () => _nextNote(1)),
      ]),
      OfficeGroup(caption: 'Protect', children: [
        _big(protected ? Icons.lock_open : Icons.lock_outline, protected ? 'Unprotect Sheet' : 'Protect Sheet', _toggleSheetProtection, active: protected),
        _big(Icons.shield_outlined, 'Protect Workbook', _toggleWorkbookProtection, active: _book?.lockStructure ?? false),
      ]),
      OfficeGroup(caption: 'More', children: [
        _big(Icons.analytics_outlined, 'Workbook Statistics', _workbookStatistics),
      ]),
    ];
  }

  /// VIEW > Charts: lists every chart in the workbook and opens the picked
  /// one full screen.
  Future<void> _chartList() async {
    final book = _book;
    if (book == null) return;
    final charts = <(int, SheetObject)>[];
    for (var i = 0; i < book.sheets.length; i++) {
      for (final o in book.sheets[i].objects) {
        if (o.kind == 'chart') charts.add((i, o));
      }
    }
    if (charts.isEmpty) {
      _snack('This workbook has no charts.');
      return;
    }
    final labels = [
      for (var k = 0; k < charts.length; k++)
        '${book.sheets[charts[k].$1].name}: ${charts[k].$2.title.isEmpty ? 'Chart ${k + 1}' : charts[k].$2.title}',
    ];
    final pick = await pickOne(context, 'Charts', labels);
    if (pick == null || !mounted) return;
    _chartFullScreen(charts[pick].$2, charts[pick].$1);
  }

  List<OfficeGroup> _contextGroups() {
    switch (_tabName) {
      case 'TABLE DESIGN':
        return _tableGroups();
      case 'CHART':
        return _chartGroups();
    }
    return const [];
  }

  // -------------------------------------------------------------------------
  // CHART tab
  // -------------------------------------------------------------------------

  /// Changes the selected chart; charts read from a file are written anew
  /// from the chart's settings after an edit.
  void _chartChange(void Function(SheetObject o) action) {
    final i = _selectedObject;
    if (_selectedChart == null || i == null) return;
    _change((book, sheet) {
      final o = sheet.objects[i];
      action(o);
      o.rawXml = null;
      o.rawRels.clear();
      o.foreignChart = false;
    });
  }

  Future<void> _chartSelectData() async {
    final o = _selectedChart;
    final book = _book;
    if (o == null || book == null) return;
    final r = await showSelectDataDialog(context, book, _sheet, o);
    if (r == null) return;
    _chartChange((o) {
      o.seriesRefs = r.$1;
      o.seriesInRows = r.$2;
    });
  }

  void _chartSwitchRowColumn() {
    final o = _selectedChart;
    final book = _book;
    if (o == null || book == null) return;
    final range = chartDataRange(o);
    if (range == null) return;
    final sheet = math.max(0, book.sheetIndex(range.$1));
    final r = range.$2;
    _chartChange((o) {
      o.seriesInRows = !o.seriesInRows;
      o.seriesRefs = seriesRefsForRange(book, sheet, r.top, r.left, r.bottom, r.right, byRows: o.seriesInRows);
    });
  }

  Future<void> _chartTitles() async {
    final o = _selectedChart;
    if (o == null) return;
    final title = await askText(context, 'Chart Title', 'Title (empty = none)', initial: o.title);
    if (title == null) return;
    _chartChange((o) => o.title = title.trim());
  }

  Future<void> _chartAxisTitles() async {
    final o = _selectedChart;
    if (o == null) return;
    if (o.chartType == 'pie' || o.chartType == 'doughnut') {
      _snack('Pie charts have no axes.');
      return;
    }
    final x = await askText(context, 'Axis Titles', 'Category (horizontal) axis title', initial: o.xTitle);
    if (x == null || !mounted) return;
    final y = await askText(context, 'Axis Titles', 'Value (vertical) axis title', initial: o.yTitle);
    if (y == null) return;
    _chartChange((o) {
      o.xTitle = x.trim();
      o.yTitle = y.trim();
    });
  }

  /// Chart in New Sheet: the chart moves to a new worksheet of its own
  /// (a worksheet, not a chart sheet, so the file stays editable here and
  /// valid in Excel).
  void _chartToNewSheet() {
    final i = _selectedObject;
    final o = _selectedChart;
    final book = _book;
    if (o == null || i == null || book == null || !_workbookAllowed()) return;
    var target = 0;
    _change((book, sheet) {
      var n = 1;
      while (book.sheetIndex('Chart$n') >= 0) {
        n++;
      }
      final moved = sheet.objects.removeAt(i);
      if (moved.dataSheet.isEmpty) moved.dataSheet = sheet.name;
      moved.anchor = Anchor(0, 0, 11, 24);
      target = addSheet(book, name: 'Chart$n', index: _sheet + 1);
      book.sheets[target]
        ..showGridLines = false
        ..objects.add(moved);
    }, structure: true);
    setState(() => _selectedObject = null);
    _grid.showSheet(target);
  }

  void _chartFullScreen([SheetObject? chart, int? sheetIndex]) {
    final o = chart ?? _selectedChart;
    final book = _book;
    if (o == null || book == null) return;
    final sheet = sheetIndex ?? _sheet;
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(title: Text(o.title.isEmpty ? 'Chart' : o.title, style: const TextStyle(fontSize: 15))),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: ExcelChartView(type: o.chartType, title: '', data: ChartData.of(book, o, sheet), options: o, scale: 1.35),
          ),
        ),
      ),
    ));
  }

  List<OfficeGroup> _chartGroups() {
    final o = _selectedChart;
    if (o == null) return const [];
    final current = kChartSubtypes.indexWhere((t) => t.$2 == o.chartType && t.$3 == o.grouping && t.$4 == o.markers);
    return [
      OfficeGroup(caption: 'Type', children: [
        _menu<String>(Icons.insert_chart_outlined, 'Change Chart Type', () => [
              for (var i = 0; i < kChartSubtypes.length; i++)
                CheckedPopupMenuItem<String>(value: '$i', checked: i == current, child: Text(kChartSubtypes[i].$1, style: const TextStyle(fontSize: 13.5))),
            ], (v) {
          final t = kChartSubtypes[int.parse(v)];
          _chartChange((o) {
            o.chartType = t.$2;
            o.grouping = t.$3;
            o.markers = t.$4;
          });
        }),
      ]),
      OfficeGroup(caption: 'Data', children: [
        _big(Icons.dataset_outlined, 'Select Data', _chartSelectData),
        _big(Icons.swap_horiz, 'Switch Row/Column', _chartSwitchRowColumn),
      ]),
      OfficeGroup(caption: 'Chart Elements', children: [
        _big(Icons.title, 'Chart Title', _chartTitles),
        _big(Icons.straighten, 'Axis Titles', _chartAxisTitles),
        _menu<String>(Icons.legend_toggle, 'Legend', () => [
              for (final e in const [('none', 'None'), ('r', 'Right'), ('t', 'Top'), ('l', 'Left'), ('b', 'Bottom')])
                CheckedPopupMenuItem<String>(value: e.$1, checked: chartLegendPos(o, o.seriesRefs.length) == e.$1, child: Text(e.$2)),
            ], (v) => _chartChange((o) => o.legendPos = v)),
        _big(Icons.label_outline, 'Data Labels', () => _chartChange((o) => o.dataLabels = !o.dataLabels), active: o.dataLabels),
      ]),
      OfficeGroup(caption: 'Chart Styles', children: [
        _menu<String>(Icons.palette_outlined, 'Change Colors', () => [
              for (var i = 0; i < kChartPalettes.length; i++)
                PopupMenuItem<String>(
                  value: '$i',
                  child: Row(children: [
                    for (final c in kChartPalettes[i].$2.take(5)) Container(width: 12, height: 12, margin: const EdgeInsets.only(right: 2), color: hexToColor(c)),
                    const SizedBox(width: 8),
                    Text(kChartPalettes[i].$1, style: TextStyle(fontSize: 13, fontWeight: i == o.colorStyle ? FontWeight.w700 : FontWeight.w400)),
                  ]),
                ),
            ], (v) => _chartChange((o) => o.colorStyle = int.parse(v))),
      ]),
      OfficeGroup(caption: 'Location', children: [
        _big(Icons.drive_file_move_outline, 'Chart in New Sheet', _chartToNewSheet),
        _big(Icons.fullscreen, 'Full Screen', () => _chartFullScreen()),
      ]),
    ];
  }

  // -------------------------------------------------------------------------
  // Tables
  // -------------------------------------------------------------------------

  /// INSERT > Table and FORMAT > Format as Table ([pickStyle] shows the
  /// table style gallery first).
  Future<void> _insertTable({String? style, bool pickStyle = false}) async {
    final m = _model;
    final book = _book;
    if (m == null || book == null) return;
    _grid.commitEditing();
    if (_activeTable != null && style != null) {
      // Format as Table inside a table changes its style.
      _tableChange((t) => t.styleName = style);
      return;
    }
    var chosen = style;
    if (chosen == null && pickStyle) {
      chosen = await showTableStylePicker(context);
      if (chosen == null) return;
    }
    if (!mounted) return;
    final region = _range.isSingle ? currentRegion(m, _row, _column) : _sel;
    final r = await showCreateTableDialog(context, region, guessHeaders(m, region) || region.rowCount > 1);
    if (r == null || !mounted) return;
    final error = tableRangeError(m, r.$1);
    if (error != null) {
      inform(context, 'Microsoft Excel', error);
      return;
    }
    _change((book, sheet) {
      final t = createTable(book, _sheet, r.$1, hasHeaders: r.$2, style: chosen ?? 'TableStyleMedium2');
      _range = t.ref;
    }, structure: true);
    _grid.select(_range);
    final i = _tabNames.indexOf('TABLE DESIGN');
    if (i >= 0) setState(() => _tab = i);
  }

  void _tableChange(void Function(TableModel t) action) {
    final t = _activeTable;
    if (t == null) return;
    final index = _model!.tables.indexOf(t);
    _change((book, sheet) => action(sheet.tables[index]), format: true);
  }

  void _tableStructure(void Function(WorkbookModel book, TableModel t) action) {
    final t = _activeTable;
    if (t == null) return;
    final index = _model!.tables.indexOf(t);
    _change((book, sheet) => action(book, sheet.tables[index]), structure: true);
  }

  Future<void> _renameTable() async {
    final t = _activeTable;
    final book = _book;
    if (t == null || book == null) return;
    final name = await askText(context, 'Table Name', 'Name', initial: t.name);
    if (name == null || name.trim() == t.name || !mounted) return;
    final error = tableNameError(book, name.trim(), except: t);
    if (error != null) {
      inform(context, 'Microsoft Excel', error);
      return;
    }
    _tableChange((t) => t
      ..name = name.trim()
      ..displayName = name.trim());
  }

  Future<void> _resizeTable() async {
    final t = _activeTable;
    if (t == null) return;
    final text = await askText(context, 'Resize Table', 'Select the new data range for your table', initial: '=${absoluteA1(t.ref)}');
    if (text == null || !mounted) return;
    var body = text.trim();
    if (body.startsWith('=')) body = body.substring(1);
    if (body.contains('!')) body = body.substring(body.lastIndexOf('!') + 1);
    final range = CellRange.tryParse(body);
    if (range == null) {
      inform(context, 'Microsoft Excel', 'The reference isn\'t valid.');
      return;
    }
    final probe = t.clone();
    final error = resizeTable(_model!.clone(), probe, range);
    if (error != null) {
      inform(context, 'Microsoft Excel', error);
      return;
    }
    _tableStructure((book, t) => resizeTable(book.sheets[_sheet], t, range));
  }

  Future<void> _convertToRange() async {
    final t = _activeTable;
    if (t == null) return;
    final ok = await confirm(context, 'Microsoft Excel', 'Do you want to convert the table to a normal range?', ok: 'Yes');
    if (!ok) return;
    _tableStructure((book, t) => convertTableToRange(book, _sheet, t));
    setState(() => _tab = 0);
  }

  Future<void> _totalsFunction() async {
    final t = _activeTable;
    if (t == null || !t.hasTotals || _row != t.ref.bottom) {
      _snack('Select a cell in the Total Row first.');
      return;
    }
    const names = ['None', 'Average', 'Count', 'Count Numbers', 'Max', 'Min', 'Sum', 'StdDev', 'Var'];
    const codes = [null, 'average', 'count', 'countNums', 'max', 'min', 'sum', 'stdDev', 'var'];
    final i = await pickOne(context, 'Total Row', names);
    if (i == null) return;
    final index = _column - t.ref.left;
    _tableStructure((book, t) => setTotalsFunction(book, _sheet, t, index, codes[i]));
  }

  List<OfficeGroup> _tableGroups() {
    final t = _activeTable;
    if (t == null) return const [];
    return [
      OfficeGroup(caption: 'Properties', children: [
        _big(Icons.badge_outlined, 'Table Name: ${t.name}', _renameTable),
        _big(Icons.open_in_full, 'Resize Table', _resizeTable),
      ]),
      OfficeGroup(caption: 'Tools', children: [
        _big(Icons.grid_off, 'Convert to Range', _convertToRange),
        _big(Icons.functions, 'Total Row Function', t.hasTotals ? _totalsFunction : null),
      ]),
      OfficeGroup(caption: 'Table Style Options', children: [
        _big(Icons.table_rows, 'Header Row', () => _tableStructure((book, t) => setTableHeader(book, _sheet, t, !t.hasHeader)), active: t.hasHeader),
        _big(Icons.functions, 'Total Row', () => _tableStructure((book, t) => setTableTotals(book, _sheet, t, !t.hasTotals)), active: t.hasTotals),
        _big(Icons.reorder, 'Banded Rows', () => _tableChange((t) => t.showRowStripes = !t.showRowStripes), active: t.showRowStripes),
        _big(Icons.view_week_outlined, 'Banded Columns', () => _tableChange((t) => t.showColumnStripes = !t.showColumnStripes), active: t.showColumnStripes),
        _big(Icons.border_left, 'First Column', () => _tableChange((t) => t.showFirstColumn = !t.showFirstColumn), active: t.showFirstColumn),
        _big(Icons.border_right, 'Last Column', () => _tableChange((t) => t.showLastColumn = !t.showLastColumn), active: t.showLastColumn),
      ]),
      OfficeGroup(caption: 'Table Styles', children: [
        OfficeBigButton(
          leading: tableStyleSwatch(t.styleName, width: 28, rowHeight: 3.6),
          label: 'Table Styles',
          accent: _green,
          onPressed: () async {
            final name = await showTableStylePicker(context, current: t.styleName);
            if (name != null) _tableChange((t) => t.styleName = name);
          },
        ),
      ]),
    ];
  }

  String get _baseName {
    final name = _record.originalName;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  static PdfFonts? _fontsCache;

  Future<PdfFonts?> _pdfFonts() async {
    if (_fontsCache != null) return _fontsCache;
    try {
      final regular = await rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf');
      final bold = await rootBundle.load('assets/fonts/Vazirmatn-Bold.ttf');
      return _fontsCache = PdfFonts.fromBytes(regular, bold);
    } catch (_) {
      return null;
    }
  }

  /// Asks what to print (sheet, workbook, selection) and builds the PDF.
  Future<Uint8List?> _buildPdf(String title) async {
    final book = _book;
    if (book == null) return null;
    _grid.commitEditing();
    final choice = await pickOne(context, title, ['Print Active Sheet', 'Print Entire Workbook', 'Print Selection'], selected: 0);
    if (choice == null || !mounted) return null;
    final fonts = await _pdfFonts();
    try {
      final bytes = await buildWorkbookPdf(
        book,
        sheets: choice == 1 ? null : [_sheet],
        selection: choice == 2 ? _sel : null,
        fonts: fonts,
      );
      return bytes;
    } catch (_) {
      _snack('Couldn\'t create the PDF');
      return null;
    }
  }

  /// Adds a new file (PDF, CSV, copy) to the app's files.
  Future<FileRecord?> _addToFiles(Uint8List bytes, String name) async {
    final temp = File('${Directory.systemTemp.path}/myarchive_export_${DateTime.now().microsecondsSinceEpoch}_${name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      final added = await Services.files.addFile(sourcePath: temp.path, originalName: name);
      return added.file;
    } catch (_) {
      _snack('Couldn\'t save $name');
      return null;
    } finally {
      try {
        await temp.delete();
      } catch (_) {}
    }
  }

  Future<void> _exportPdf() async {
    final bytes = await _buildPdf('Export to PDF');
    if (bytes == null || !mounted) return;
    final name = '$_baseName.pdf';
    final action = await pickOne(context, 'Export to PDF', ['Save to Files', 'Share…', 'Preview and Print…'], selected: 0);
    if (action == null) return;
    switch (action) {
      case 0:
        final saved = await _addToFiles(bytes, name);
        if (saved != null) _snack('Saved "${saved.originalName}" to Files');
      case 1:
        try {
          await Printing.sharePdf(bytes: bytes, filename: name);
        } catch (_) {
          _snack('Couldn\'t share the PDF');
        }
      default:
        await _printBytes(bytes);
    }
  }

  /// Saves a copy under a new name and continues in the copy, like Excel.
  Future<void> _saveAs() async {
    final book = _book;
    if (book == null) return;
    _grid.commitEditing();
    final name = await askText(context, 'Save As', 'File name', initial: '$_baseName (copy)');
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _save();
    final ext = _record.ext == 'xlsm' ? 'xlsm' : 'xlsx';
    final bytes = await _encodeForSave(book);
    final saved = await _addToFiles(bytes, '${safeFileStem(name)}.$ext');
    if (saved == null || !mounted) return;
    _snack('Saved as "${saved.originalName}"');
    await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => XlsxPreviewPage(record: saved, startEditing: _editing),
    ));
  }

  /// The bytes written for the workbook (encrypted when it has a password).
  Future<Uint8List> _encodeForSave(WorkbookModel book) async {
    final parts = encodeXlsxParts(book);
    final zipped = await compute(zipParts, parts);
    final password = book.openPassword;
    if (password == null || password.isEmpty) return zipped;
    return compute(encryptOoxmlJob, (zipped, password));
  }

  /// FILE > Protect Workbook > Encrypt with Password (password to open).
  Future<void> _encryptWithPassword() async {
    final book = _book;
    if (book == null) return;
    _grid.commitEditing();
    if (book.openPassword != null) {
      final choice = await pickOne(context, 'Encrypt with Password', ['Change Password', 'Remove Password']);
      if (choice == null || !mounted) return;
      if (choice == 1) {
        _setOpenPassword(null);
        _snack('Password removed. The workbook opens without a password.');
        return;
      }
    }
    final pw = await askNewPassword(context, 'Encrypt Document',
        note: 'Encrypt the contents of this file. Caution: if you lose or forget the password, it can\'t be recovered. Passwords are case-sensitive.');
    if (pw == null || pw.isEmpty) return;
    _setOpenPassword(pw);
    _snack('A password is now required to open this workbook.');
  }

  /// Works in Viewer mode too: only the saved file changes.
  void _setOpenPassword(String? pw) {
    final book = _book;
    if (book == null) return;
    _snapshot();
    book.openPassword = pw;
    _markDirty();
  }

  Future<String?> _askOpenPassword(bool retry) async {
    if (!mounted) return null;
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Password'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('"${_record.originalName}" is protected.', style: const TextStyle(fontSize: 13)),
          if (retry) const Padding(padding: EdgeInsets.only(top: 6), child: Text('The password you supplied is not correct.', style: TextStyle(color: Colors.red, fontSize: 12))),
          TextField(
            key: const ValueKey('open-password'),
            controller: controller,
            autofocus: true,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Password'),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
        ]),
        actions: okCancel(ctx, () => Navigator.pop(ctx, controller.text)),
      ),
    );
  }

  Future<void> _saveCsv() async {
    final m = _model;
    if (m == null) return;
    _grid.commitEditing();
    if (_book!.sheets.length > 1) {
      final ok = await confirm(context, 'Save as CSV',
          'CSV keeps only the active sheet ("${m.name}") and its values, without formatting or formulas. Continue?');
      if (!ok) return;
    }
    final name = await askText(context, 'Save as CSV', 'File name', initial: m.name == 'Sheet1' ? _baseName : '$_baseName - ${m.name}');
    if (name == null || name.trim().isEmpty) return;
    final saved = await _addToFiles(csvBytes(m), '${safeFileStem(name)}.csv');
    if (saved != null) _snack('Saved "${saved.originalName}" (CSV UTF-8) to Files');
  }

  Future<void> _newFromTemplate() async {
    final i = await pickOne(context, 'New from Template', [for (final t in kExcelTemplates) '${t.$2} — ${t.$3}']);
    if (i == null || !mounted) return;
    final t = kExcelTemplates[i];
    final name = await askText(context, t.$2, 'File name', initial: t.$2);
    if (name == null || name.trim().isEmpty) return;
    await _save();
    final saved = await _addToFiles(buildTemplate(t.$1), '${safeFileStem(name)}.xlsx');
    if (saved == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => XlsxPreviewPage(record: saved, startEditing: true),
    ));
  }

  Future<void> _print() async {
    final bytes = await _buildPdf('Print');
    if (bytes == null) return;
    await _printBytes(bytes);
  }

  Future<void> _printBytes(Uint8List bytes) async {
    try {
      // Android's print dialog shows the page preview and printer choice.
      await Printing.layoutPdf(name: _baseName, onLayout: (_) async => bytes);
    } catch (_) {
      _snack('Printing isn\'t available on this device');
    }
  }

  /// A line break in the cell (Alt+Enter in Excel).
  void _lineBreak() {
    if (!_editing || _model == null) return;
    if (_model!.protection.on && (_book?.isCellLocked(_sheet, _row, _column) ?? false)) {
      inform(context, 'Microsoft Excel', 'The cell you\'re trying to change is on a protected sheet.');
      return;
    }
    _grid.insertLineBreak();
  }

  void _lockCells(bool lock) => _change((book, sheet) => book.applyStyle(_sheet, _cells(_sel), {'locked': lock}));

  Widget _autoSumMenu() => _menu<String>(Icons.functions, 'AutoSum', () => [
        _item('SUM', 'Sum'),
        _item('AVERAGE', 'Average'),
        _item('COUNT', 'Count Numbers'),
        _item('MAX', 'Max'),
        _item('MIN', 'Min'),
        _item('more', 'More Functions…'),
      ], (v) => v == 'more' ? _insertFunction() : _autoSum(v));

  Widget _cfMenu() => _menu<String>(Icons.format_color_fill_outlined, 'Conditional Formatting', () => [
        _header('Highlight Cells Rules'),
        _item('greaterThan', 'Greater Than…'),
        _item('lessThan', 'Less Than…'),
        _item('between', 'Between…'),
        _item('equal', 'Equal To…'),
        _item('text', 'Text that Contains…'),
        _item('duplicate', 'Duplicate Values…'),
        _item('unique', 'Unique Values…'),
        _header('Top/Bottom Rules'),
        _item('top10', 'Top 10 Items…'),
        _item('top10p', 'Top 10%…'),
        _item('bottom10', 'Bottom 10 Items…'),
        _item('bottom10p', 'Bottom 10%…'),
        _item('above', 'Above Average…'),
        _item('below', 'Below Average…'),
        _header('Data Bars'),
        _item('bar:638EC6', 'Blue Data Bar'),
        _item('bar:63BE7B', 'Green Data Bar'),
        _item('bar:FF555A', 'Red Data Bar'),
        _item('bar:FFB628', 'Orange Data Bar'),
        _item('bar:008AEF', 'Light Blue Data Bar'),
        _item('bar:D6007B', 'Purple Data Bar'),
        _header('Color Scales'),
        _item('scale:63BE7B-FFEB84-F8696B', 'Green - Yellow - Red'),
        _item('scale:F8696B-FFEB84-63BE7B', 'Red - Yellow - Green'),
        _item('scale:5A8AC6-FCFCFF-F8696B', 'Blue - White - Red'),
        _item('scale:FCFCFF-63BE7B', 'White - Green'),
        _item('scale:F8696B-FCFCFF', 'Red - White'),
        _header('Clear Rules'),
        _item('clearSelection', 'Clear Rules from Selected Cells'),
        _item('clearSheet', 'Clear Rules from Entire Sheet'),
        const PopupMenuDivider(),
        _item('manage', 'Manage Rules…', Icons.list_alt),
      ], (v) => v == 'manage' ? _manageCfRules() : _cf(v));

  String _numberCategoryOf(String code) {
    if (code == 'General') return 'General';
    if (code == '@') return 'Text';
    if (code.contains('%')) return 'Percentage';
    if (code.contains('E+')) return 'Scientific';
    if (code.contains('?/?')) return 'Fraction';
    if (code.startsWith('_(') || code.startsWith('_-')) return 'Accounting';
    if (RegExp(r'[\$€£¥]|ریال|تومان').hasMatch(code)) return 'Currency';
    final plain = code.replaceAll(RegExp(r'"[^"]*"|\[[^\]]*\]'), '').toLowerCase();
    if (plain.contains('h') || plain.contains('s')) return 'Time';
    if (plain.contains('d') || plain.contains('y')) return plain.contains('dddd') || plain.contains('mmmm') ? 'Long Date' : 'Short Date';
    return 'Number';
  }

  String _preview(String category) {
    final raw = _model?.value(_row, _column) ?? '';
    final n = parseNumber(raw);
    if (n == null) return raw.length > 12 ? '${raw.substring(0, 12)}…' : raw;
    try {
      return formatWithPattern(n, formatForCategory(category));
    } catch (_) {
      return raw;
    }
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  Future<void> _openExternal() async {
    await _save();
    final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  Future<void> _replaceVersion() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final pickedFile = picked.first;
    if (pickedFile.path == null) return;
    await _save();
    final updated = await Services.files.replaceContent(fileId: _record.id, sourcePath: pickedFile.path!, originalName: pickedFile.name);
    if (!mounted) return;
    setState(() {
      _record = updated;
      _dataVersion++;
      _undo.clear();
      _redo.clear();
    });
    _snack('File replaced');
  }

  @override
  Widget build(BuildContext context) {
    final objectSelected = _editing && _selectedObject != null;
    return PopScope(
      canPop: !_fullScreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullScreen) _setFullScreen(false);
        if (didPop) _discardIfEmptyOnClose();
      },
      child: Scaffold(
      floatingActionButton: !_editing && _canEdit && !_fullScreen
          ? Padding(
              padding: const EdgeInsets.only(bottom: 64),
              child: FloatingActionButton(
                heroTag: null,
                tooltip: 'Edit',
                backgroundColor: _green,
                foregroundColor: Colors.white,
                onPressed: _enterEditor,
                child: const Icon(Icons.edit),
              ),
            )
          : null,
      appBar: _fullScreen ? null : AppBar(
        backgroundColor: _editing ? _green : null,
        foregroundColor: _editing ? Colors.white : null,
        title: Text(_record.originalName, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        actions: [
          if (_editing) ...[
            IconButton(tooltip: 'Undo', style: _barButtonStyle(), onPressed: _undo.isEmpty ? null : _undoStep, icon: const Icon(Icons.undo, size: 20)),
            IconButton(tooltip: 'Redo', style: _barButtonStyle(), onPressed: _redo.isEmpty ? null : _redoStep, icon: const Icon(Icons.redo, size: 20)),
          ],
          if (!_editing) IconButton(tooltip: 'Full Screen', onPressed: () => _setFullScreen(true), icon: const Icon(Icons.fullscreen, size: 22)),
          if (_editing)
            IconButton(
              tooltip: 'Done',
              // Active (green on light) while there are unsaved changes,
              // greyed once everything is saved; it always stays tappable
              // because it also leaves editing mode.
              style: _barButtonStyle(muted: !_dirty),
              onPressed: () {
                _grid.commitEditing();
                _save();
                setState(() {
                  _editing = false;
                  _painterMode = 0;
                });
              },
              icon: const Icon(Icons.check, size: 22),
            ),
          PopupMenuButton<String>(
            tooltip: 'More Options',
            style: _editing ? _barButtonStyle() : null,
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (value) async {
              switch (value) {
                case 'replace':
                  _keepFile = true;
                  await _replaceVersion();
                case 'open':
                  await _openExternal();
                case 'project':
                  _keepFile = true;
                  await assignProjectToFile(context, _record);
                case 'pdf':
                  await _exportPdf();
                case 'saveAs':
                  await _saveAs();
                case 'csv':
                  await _saveCsv();
                case 'template':
                  await _newFromTemplate();
                case 'encrypt':
                  _keepFile = true;
                  await _encryptWithPassword();
                case 'sheets':
                  await _sheetList();
                case 'content':
                  await _cellContent();
                case 'print':
                  await _print();
              }
            },
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(value: 'sheets', child: Text('Sheets…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'content', child: Text('Cell Content…', textDirection: TextDirection.ltr)),
              PopupMenuDivider(),
              PopupMenuItem<String>(value: 'saveAs', child: Text('Save As…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'csv', child: Text('Save as CSV…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'template', child: Text('New from Template…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'encrypt', child: Text('Encrypt with Password…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'pdf', child: Text('Export to PDF…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'print', child: Text('Print…', textDirection: TextDirection.ltr)),
              PopupMenuDivider(),
              PopupMenuItem<String>(value: 'replace', child: Text('Replace File…', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'open', child: Text('Open in Another App', textDirection: TextDirection.ltr)),
              PopupMenuItem<String>(value: 'project', child: Text('Move to Project…', textDirection: TextDirection.ltr)),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      // The grid's status bar pads itself above the system navigation bar.
      body: SafeArea(
        top: _fullScreen,
        bottom: false,
        child: Stack(children: [
        Positioned.fill(child: Column(
          children: [
            if (_editing && !_fullScreen)
              OfficeRibbon(
                accent: _green,
                tabs: _tabNames,
                selected: _tabNames.indexOf(_tabName),
                onSelect: (i) => setState(() => _tab = i),
                groups: _groups(),
              ),
            if (_painterMode != 0)
              _banner(Icons.format_paint, _painterMode == 2 ? 'Format Painter is on: tap cells to paste formats. Tap the button to stop.' : 'Select the cells to paste the formats to.',
                  () => setState(() => _painterMode = 0)),
            if (objectSelected)
              Container(
                margin: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                child: Row(children: [
                  const Icon(Icons.open_with, size: 16, color: _green),
                  const SizedBox(width: 6),
                  const Expanded(child: Text('Drag to move, drag the corner to resize', style: TextStyle(fontSize: 12))),
                  TextButton(onPressed: _editObject, child: const Text('Edit')),
                  TextButton(onPressed: _deleteObject, child: const Text('Delete')),
                ]),
              ),
            if ((_model?.protection.on ?? false) && _editing)
              _banner(Icons.lock_outline, 'This sheet is protected. Locked cells can\'t be changed.', null),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
                child: XlsxViewer(
                  key: ValueKey('xlsx-${_record.id}'),
                  record: _record,
                  height: null,
                  maxRows: 20000,
                  maxColumns: 300,
                  zoomNotifier: _zoom,
                  showFormulas: _showFormulas,
                  highlight: widget.highlight,
                  editing: _editing,
                  controller: _grid,
                  dataVersion: _dataVersion,
                  onCellsChanged: (_) => _markDirty(),
                  onBeforeChange: _snapshot,
                  onResizeColumn: (sheet, column, width) => _markDirty(),
                  onResizeRow: (sheet, row, height) => _markDirty(),
                  onFill: (sheet, source, target) => _change((book, s) => fillRange(book, sheet, source, target)),
                  onFilterButton: _editing ? _onFilterButton : null,
                  onValidationList: _onValidationList,
                  onSheetTabLongPress: _editing ? _sheetMenu : null,
                  onObjectsChanged: _markDirty,
                  onObjectSelected: (i) => setState(() {
                    _selectedObject = i;
                    // A selected chart opens its CHART tab, like Excel.
                    if (_selectedChart != null) _tab = _tabNames.indexOf('CHART');
                  }),
                  objectBuilder: _buildObject,
                  traceArrows: _arrows,
                  validationCircles: _circleSheet == _sheet ? _circles : const [],
                  onSelect: (sheet, row, column) {
                    final changedSheet = sheet != _sheet;
                    _sheet = sheet;
                    _row = row;
                    _column = column;
                    if (changedSheet) _arrows = const [];
                    if (mounted) setState(() {});
                  },
                  onSelectRange: (sheet, range) {
                    _range = range;
                    _sheet = sheet;
                    _row = _grid.activeRow;
                    _column = _grid.activeColumn;
                    if (_painterMode != 0 && _painterSource != null) _applyPainter(range);
                  },
                  showGrid: true,
                  showHeadings: _showHeadings,
                  // A clean Viewer: the formula bar shows only in the Editor.
                  showFormulaBar: _showFormulaBar && _editing && !_fullScreen,
                  initialSheet: 0,
                  onAddSheet: _canEdit && _editing ? _addSheet : null,
                  onPasswordNeeded: _askOpenPassword,
                ),
              ),
            ),
          ],
        )),
        if (_fullScreen)
          Positioned(
            top: 6,
            right: 6,
            child: Material(
              color: Colors.black.withValues(alpha: 0.45),
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: 'Exit Full Screen',
                color: Colors.white,
                onPressed: () => _setFullScreen(false),
                icon: const Icon(Icons.fullscreen_exit),
              ),
            ),
          ),
        ]),
      ),
    ),
    );
  }

  Widget _banner(IconData icon, String text, VoidCallback? onClose) => Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFE6F2EC),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFC7E0D2)),
        ),
        child: Row(children: [
          Icon(icon, size: 16, color: _green),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12))),
          if (onClose != null) InkWell(onTap: onClose, child: const Icon(Icons.close, size: 16)),
        ]),
      );
}

/// Format Painter: tap = once, double-tap = stays on (like Excel).
class _PainterButton extends StatelessWidget {
  const _PainterButton({required this.mode, required this.onTap, required this.onDoubleTap});

  final int mode;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Format Painter (double-tap to keep it on)',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
        child: Material(
          color: mode != 0 ? _green.withValues(alpha: mode == 2 ? 0.22 : 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onTap,
            onDoubleTap: onDoubleTap,
            child: OfficeButtonFace(label: 'Format Painter', icon: Icons.format_paint_outlined, active: mode != 0, accent: _green),
          ),
        ),
      ),
    );
  }
}
