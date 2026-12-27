import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/file_record.dart';
import '../../services/docx_reader.dart';
import '../../services/xlsx_reader.dart';
import '../../services/xlsx_writer.dart';
import 'file_actions.dart';
import 'office_ribbon.dart';

const Color _excelGreen = Color(0xFF217346);
const Color _gridLine = Color(0xFFE1E1E1);
const Color _headerBg = Color(0xFFF3F3F3);
const Color _headerSelectedBg = Color(0xFFD2E9DC);
const Color _headerLine = Color(0xFFD4D4D4);
const Color _headerText = Color(0xFF444444);
const double _cellWidth = 104;
const double _cellHeight = 32;
const double _indexWidth = 36;
const double _headerHeight = 28;

/// کمترین تعداد ستون و ردیف جدول، تا جدول مثل اکسل تمام صفحه را پر کند.
const int _minGridColumns = 12;
const int _minGridRows = 60;

/// کمینه و بیشینهٔ بزرگ‌نمایی جدول با دو انگشت یا دکمه‌های Zoom.
const double _minGridZoom = 0.5;
const double _maxGridZoom = 2.0;

/// نمایشگر سبک اکسل داخل برنامه، شبیه خود اکسل.
///
/// فقط‌خواندنی و بدون پکیج سنگین: همان خوانندهٔ XLSX که برای استخراج متن
/// استفاده می‌شود، اینجا سلول‌ها را با حروف ستون، شمارهٔ ردیف، خطوط شبکه،
/// خانهٔ انتخاب‌شده با کادر سبز و نوار برگه‌ها نشان می‌دهد.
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
    this.onSelect,
    this.showGrid = true,
    this.showHeadings = true,
    this.showFormulaBar = true,
    this.initialSheet = 0,
    this.onAddSheet,
    this.zoomNotifier,
    this.filterColumn,
    this.filterText,
    this.findNotifier,
    this.showFormulas = false,
    this.freezeRows = 0,
    this.freezeColumns = 0,
  });

  final FileRecord record;
  final int maxRows;
  final int maxColumns;

  /// در حالت ویرایش، لمس هر خانه ویرایشگر آن را باز می‌کند.
  final bool editing;
  final void Function(int sheet, int row, int column, String value)? onEditCell;

  /// با انتخاب خانه، ردیف یا ستون صدا زده می‌شود (برای دکمه‌های ویرایش).
  final void Function(int sheet, int row, int column)? onSelect;

  /// نمایش یا پنهان کردن خطوط شبکهٔ جدول.
  final bool showGrid;

  /// نمایش یا پنهان کردن حروف ستون‌ها و شمارهٔ ردیف‌ها.
  final bool showHeadings;

  /// نمایش یا پنهان کردن نوار نام خانه و فرمول بالای جدول.
  final bool showFormulaBar;

  /// برگه‌ای که اول باز می‌شود.
  final int initialSheet;

  /// با زدن «+» پایین جدول صدا زده می‌شود؛ اگر null باشد دکمهٔ + نیست.
  final Future<void> Function()? onAddSheet;

  /// بزرگ‌نمایی جدول؛ با دو انگشت هم عوض می‌شود و نوار ابزار هم آن را می‌بیند.
  final ValueNotifier<double>? zoomNotifier;

  /// فیلتر نمایشی: فقط سطرهایی که خانهٔ این ستون شامل این متن باشد دیده می‌شوند.
  final int? filterColumn;
  final String? filterText;

  /// درخواست جستجو از نوار ابزار؛ متن را می‌گیرد و اولین خانهٔ منطبق را انتخاب می‌کند.
  final ValueNotifier<String?>? findNotifier;

  /// عبارتی که از جستجو آمده و باید در سلول‌ها هایلایت شود.
  final String? highlight;

  /// نمایش متن فرمول به‌جای نتیجهٔ خانه‌ها (مثل Show Formulas در اکسل).
  final bool showFormulas;

  /// تعداد ردیف‌های بالا که هنگام اسکرول عمودی ثابت می‌مانند (Freeze Panes).
  final int freezeRows;

  /// تعداد ستون‌های چپ که هنگام اسکرول افقی ثابت می‌مانند (Freeze Panes).
  final int freezeColumns;

  /// اگر null باشد، جدول بقیهٔ ارتفاع موجود را پر می‌کند (حالت تمام‌صفحه).
  final double? height;

  @override
  State<XlsxViewer> createState() => _XlsxViewerState();
}

class _XlsxViewerState extends State<XlsxViewer> {
  List<Map<String, dynamic>>? _sheets;
  String? _error;
  int _selectedSheet = 0;
  int _selectedRow = 0;
  int _selectedColumn = 0;

  final ScrollController _headerScroll = ScrollController();
  final ScrollController _bodyScroll = ScrollController();
  final ScrollController _rowScroll = ScrollController();
  final ScrollController _rowNumberScroll = ScrollController();
  final ScrollController _frozenTopScroll = ScrollController();
  final ScrollController _frozenColScroll = ScrollController();
  bool _syncing = false;

  /// تعداد ردیف‌ها و ستون‌های ثابت‌شده که از خود فایل خوانده می‌شود.
  int _freezeRows = 0;
  int _freezeColumns = 0;
  Uint8List? _bytes;

  /// بزرگ‌نمایی جدول؛ خانه‌ها و سرستون‌ها با هم بزرگ می‌شوند.
  double _zoom = 1.0;

  /// Sheet direction from the file (sheetView rightToLeft); Excel's default is LTR.
  bool _sheetRtl = false;
  final Map<int, Offset> _pointers = <int, Offset>{};
  double _pinchStartDistance = 0;
  double _pinchStartZoom = 1.0;

  /// خانه‌ای که مستقیم در حال تایپ در آن هستیم (ویرایش داخل خود خانه).
  int? _editingRow;
  int? _editingColumn;
  TextEditingController? _cellController;
  FocusNode? _cellFocus;
  String _editingOriginal = '';

  /// نوار فرمول: مقدار یا فرمول خانهٔ انتخاب‌شده را نشان می‌دهد و قابل ویرایش است.
  final TextEditingController _formulaController = TextEditingController();
  final FocusNode _formulaFocus = FocusNode();
  String _formulaCellRef = '';
  String _formulaSyncedValue = '';
  String _formulaStartText = '';
  int _formulaSheet = 0;

  @override
  void initState() {
    super.initState();
    _selectedSheet = widget.initialSheet;
    _freezeRows = widget.freezeRows;
    _freezeColumns = widget.freezeColumns;
    _zoom = (widget.zoomNotifier?.value ?? 1.0)
        .clamp(_minGridZoom, _maxGridZoom)
        .toDouble();
    widget.zoomNotifier?.addListener(_onExternalZoom);
    widget.findNotifier?.addListener(_onFindRequest);
    _formulaFocus.addListener(_onFormulaFocusChange);
    _bodyScroll.addListener(_syncFromBody);
    _headerScroll.addListener(_syncFromHeader);
    _frozenTopScroll.addListener(_syncFromFrozenTop);
    _rowScroll.addListener(_syncNumbers);
    _frozenColScroll.addListener(_syncFromFrozenColumn);
    _load();
  }

  @override
  void dispose() {
    widget.zoomNotifier?.removeListener(_onExternalZoom);
    widget.findNotifier?.removeListener(_onFindRequest);
    _formulaFocus.removeListener(_onFormulaFocusChange);
    _formulaFocus.dispose();
    _formulaController.dispose();
    _cellFocus?.removeListener(_onCellFocusChange);
    _cellFocus?.dispose();
    _cellController?.dispose();
    _headerScroll.dispose();
    _bodyScroll.dispose();
    _rowScroll.dispose();
    _rowNumberScroll.dispose();
    _frozenTopScroll.dispose();
    _frozenColScroll.dispose();
    super.dispose();
  }

  /// شروع تایپ در خود خانه (به‌جای کادر وسط صفحه).
  void _beginEdit(int row, int column, String value) {
    if (!widget.editing) return;
    if (_editingRow == row && _editingColumn == column) {
      _cellFocus?.requestFocus();
      return;
    }
    _commitEdit();
    final controller = TextEditingController(text: value);
    final focus = FocusNode();
    focus.addListener(_onCellFocusChange);
    setState(() {
      _editingRow = row;
      _editingColumn = column;
      _editingOriginal = value;
      _cellController = controller;
      _cellFocus = focus;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_cellFocus == focus) focus.requestFocus();
    });
  }

  void _onCellFocusChange() {
    final focus = _cellFocus;
    if (focus != null && !focus.hasFocus) _commitEdit();
  }

  /// پایان تایپ: اگر مقدار عوض شده باشد، در فایل ذخیره می‌شود.
  void _commitEdit() {
    final controller = _cellController;
    final row = _editingRow;
    final column = _editingColumn;
    final focus = _cellFocus;
    if (controller == null || row == null || column == null) return;
    final value = controller.text;
    final original = _editingOriginal;
    focus?.removeListener(_onCellFocusChange);
    _cellFocus = null;
    _cellController = null;
    _editingRow = null;
    _editingColumn = null;
    focus?.unfocus();
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.dispose();
      focus?.dispose();
    });
    if (value.trim() != original.trim()) {
      _setLocalCell(_selectedSheet, row, column, value);
      widget.onEditCell?.call(_selectedSheet, row, column, value);
    }
  }

  /// Shows the typed value at once, before the file is saved and re-read.
  void _setLocalCell(int sheet, int row, int column, String value) {
    final sheets = _sheets;
    if (sheets == null || sheet < 0 || sheet >= sheets.length) return;
    final rows = (sheets[sheet]['rows'] as List).cast<List<String>>();
    while (rows.length <= row) {
      rows.add(<String>[]);
    }
    final cells = rows[row];
    while (cells.length <= column) {
      cells.add('');
    }
    cells[column] = value.trim().startsWith('=') ? '' : value;
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant XlsxViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final a = oldWidget.record;
    final b = widget.record;
    if (a.storedPath != b.storedPath || a.size != b.size) {
      // The file changed on disk: re-read it but keep sheet, selection,
      // zoom, scroll position and any cell being edited.
      _load();
    }
  }

  /// Enter in a cell: commit it and continue typing in the cell below, like Excel.
  void _commitAndMoveDown() {
    final row = _editingRow;
    final column = _editingColumn;
    _commitEdit();
    if (row == null || column == null) return;
    final next = row + 1;
    setState(() {
      _selectedRow = next;
      _selectedColumn = column;
    });
    widget.onSelect?.call(_selectedSheet, next, column);
    final rows = (_sheets?[_selectedSheet.clamp(0, _sheets!.length - 1)]['rows']
            as List?)
        ?.cast<List<String>>();
    final value = rows != null && next < rows.length && column < rows[next].length
        ? rows[next][column]
        : '';
    _beginEdit(next, column, value);
  }

  void _onExternalZoom() {
    final value = widget.zoomNotifier?.value;
    if (value != null) _applyZoom(value);
  }

  Future<void> _openCellLink(String? link) async {
    if (link == null || link.isEmpty) return;
    final uri = Uri.tryParse(link);
    if (uri == null) return;
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Couldn\'t open link')));
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t open link')));
    }
  }

  void _syncFormulaBar(String ref, String value) {
    if (_formulaFocus.hasFocus) return;
    if (_formulaCellRef == ref && _formulaSyncedValue == value) return;
    _formulaCellRef = ref;
    _formulaSyncedValue = value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _formulaFocus.hasFocus) return;
      _formulaController.text = value;
    });
  }

  void _onFormulaFocusChange() {
    if (_formulaFocus.hasFocus) {
      _formulaStartText = _formulaController.text;
      _formulaSheet = _selectedSheet;
    } else {
      _commitFormulaBar();
    }
  }

  /// ذخیرهٔ متن نوار فرمول در خانهٔ انتخاب‌شده (اگر عوض شده باشد).
  void _commitFormulaBar() {
    if (!widget.editing) return;
    final text = _formulaController.text;
    if (text.trim() == _formulaStartText.trim()) return;
    _formulaStartText = text;
    final match = RegExp(
      r'^([A-Z]+)(\d+)$',
    ).firstMatch(_formulaCellRef);
    if (match == null) return;
    var column = 0;
    for (final code in match.group(1)!.codeUnits) {
      column = column * 26 + (code - 64);
    }
    column -= 1;
    final row = int.parse(match.group(2)!) - 1;
    if (column < 0 || row < 0) return;
    widget.onEditCell?.call(_formulaSheet, row, column, text);
  }

  void _onFindRequest() {
    final query = widget.findNotifier?.value?.trim().toLowerCase() ?? '';
    if (query.isEmpty) return;
    final sheets = _sheets;
    if (sheets == null || sheets.isEmpty) return;
    final sheet = sheets[_selectedSheet.clamp(0, sheets.length - 1)];
    final rows = (sheet['rows'] as List).cast<List<String>>();
    var foundRow = -1;
    var foundCol = -1;
    if (rows.isNotEmpty) {
      var maxCols = 1;
      for (final row in rows) {
        if (row.length > maxCols) maxCols = row.length;
      }
      final total = rows.length * maxCols;
      final start = _selectedRow * maxCols + _selectedColumn + 1;
      for (var step = 0; step < total; step++) {
        final index = (start + step) % total;
        final r = index ~/ maxCols;
        final c = index % maxCols;
        final cell = c < rows[r].length ? rows[r][c] : '';
        if (cell.toLowerCase().contains(query)) {
          foundRow = r;
          foundCol = c;
          break;
        }
      }
    }
    if (foundRow < 0 || foundCol < 0) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('No matches found')));
      }
      widget.findNotifier?.value = null;
      return;
    }
    _commitEdit();
    setState(() {
      _selectedRow = foundRow;
      _selectedColumn = foundCol;
    });
    widget.onSelect?.call(_selectedSheet, foundRow, foundCol);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_rowScroll.hasClients) {
        _rowScroll.jumpTo(
          (foundRow * _cellHeight * _zoom)
              .clamp(0.0, _rowScroll.position.maxScrollExtent),
        );
      }
      if (_bodyScroll.hasClients) {
        _bodyScroll.jumpTo(
          (foundCol * _cellWidth * _zoom)
              .clamp(0.0, _bodyScroll.position.maxScrollExtent),
        );
      }
    });
    widget.findNotifier?.value = null;
  }

  void _applyZoom(double value) {
    final next = value.clamp(_minGridZoom, _maxGridZoom).toDouble();
    if ((next - _zoom).abs() < 0.001) return;
    final ratio = next / _zoom;
    final h = _bodyScroll.hasClients ? _bodyScroll.offset : 0.0;
    final v = _rowScroll.hasClients ? _rowScroll.offset : 0.0;
    setState(() => _zoom = next);
    final notifier = widget.zoomNotifier;
    if (notifier != null && notifier.value != next) notifier.value = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_bodyScroll.hasClients) {
        _bodyScroll.jumpTo(
          (h * ratio).clamp(0.0, _bodyScroll.position.maxScrollExtent),
        );
      }
      if (_rowScroll.hasClients) {
        _rowScroll.jumpTo(
          (v * ratio).clamp(0.0, _rowScroll.position.maxScrollExtent),
        );
      }
    });
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      _pinchStartDistance = _pointerDistance();
      _pinchStartZoom = _zoom;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length != 2 || _pinchStartDistance <= 0) return;
    final distance = _pointerDistance();
    if (distance <= 0) return;
    _applyZoom(_pinchStartZoom * distance / _pinchStartDistance);
  }

  void _onPointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2) _pinchStartDistance = 0;
  }

  double _pointerDistance() {
    final points = _pointers.values.take(2).toList(growable: false);
    if (points.length < 2) return 0;
    return (points[0] - points[1]).distance;
  }

  /// اسکرول افقی: سرستون‌ها و ردیف ثابت‌شده با بدنه هم‌قدم می‌شوند.
  void _syncHorizontal(ScrollController source) {
    if (_syncing) return;
    final offset = source.offset;
    _syncing = true;
    for (final target in [_bodyScroll, _headerScroll, _frozenTopScroll]) {
      if (identical(target, source) || !target.hasClients) continue;
      final position = target.position;
      if (!position.hasContentDimensions) continue;
      final clamped = offset.clamp(0.0, position.maxScrollExtent).toDouble();
      if ((target.offset - clamped).abs() < 0.5) continue;
      target.jumpTo(clamped);
    }
    _syncing = false;
  }

  /// اسکرول عمودی: شمارهٔ ردیف‌ها و ستون ثابت‌شده با بدنه هم‌قدم می‌شوند.
  void _syncVertical(ScrollController source) {
    if (_syncing) return;
    final offset = source.offset;
    _syncing = true;
    for (final target in [_rowScroll, _rowNumberScroll, _frozenColScroll]) {
      if (identical(target, source) || !target.hasClients) continue;
      final position = target.position;
      if (!position.hasContentDimensions) continue;
      final clamped = offset.clamp(0.0, position.maxScrollExtent).toDouble();
      if ((target.offset - clamped).abs() < 0.5) continue;
      target.jumpTo(clamped);
    }
    _syncing = false;
  }

  void _syncNumbers() => _syncVertical(_rowScroll);

  void _syncFromBody() => _syncHorizontal(_bodyScroll);

  void _syncFromHeader() => _syncHorizontal(_headerScroll);

  void _syncFromFrozenTop() => _syncHorizontal(_frozenTopScroll);

  void _syncFromFrozenColumn() => _syncVertical(_frozenColScroll);

  int _viewFreezeRows(Map<String, dynamic> view) =>
      (view['freezeRows'] as int?) ?? (view['freezeTop'] == true ? 1 : 0);

  int _viewFreezeColumns(Map<String, dynamic> view) =>
      (view['freezeColumns'] as int?) ?? (view['freezeColumn'] == true ? 1 : 0);

  /// خواندن وضعیت ثابت‌کردن ردیف و ستون برگه از خود فایل.
  Future<void> _readSheetView(int sheet) async {
    final bytes = _bytes;
    if (bytes == null) return;
    try {
      final view = await compute(readXlsxSheetView, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': sheet,
      });
      if (!mounted || _selectedSheet != sheet) return;
      setState(() {
        _freezeRows = _viewFreezeRows(view);
        _freezeColumns = _viewFreezeColumns(view);
        _sheetRtl = view['rtl'] == true;
      });
    } catch (_) {}
  }

  Future<void> _load() async {
    try {
      final file = await Services.store.absolute(widget.record.storedPath);
      if (!await file.exists()) {
        throw StateError('file missing');
      }
      final bytes = await file.readAsBytes();
      final sheets = await compute(parseXlsxTables, <String, dynamic>{
        'bytes': bytes.toList(),
        'maxRows': widget.maxRows,
        'maxColumns': widget.maxColumns,
      });
      Map<String, dynamic> view = const <String, dynamic>{};
      try {
        view = await compute(readXlsxSheetView, <String, dynamic>{
          'bytes': bytes.toList(),
          'sheet': _selectedSheet,
        });
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _sheets = sheets;
        _bytes = bytes;
        if (view.isNotEmpty) {
          _freezeRows = _viewFreezeRows(view);
          _freezeColumns = _viewFreezeColumns(view);
          _sheetRtl = view['rtl'] == true;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Couldn\'t read this file');
    }
  }

  String _columnName(int index) {
    var name = '';
    var value = index;
    do {
      name = String.fromCharCode(65 + (value % 26)) + name;
      value = value ~/ 26 - 1;
    } while (value >= 0);
    return name;
  }

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (_error != null) {
      content = _placeholder(context, _error!);
    } else if (_sheets == null) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_sheets!.isEmpty) {
      content = _placeholder(context, 'This workbook has no sheets');
    } else {
      content = Directionality(
        textDirection: _sheetRtl ? TextDirection.rtl : TextDirection.ltr,
        child: _excel(context),
      );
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
      child: Center(
        child: Text(message, style: Theme.of(context).textTheme.bodySmall),
      ),
    );
  }

  Widget _excel(BuildContext context) {
    final sheets = _sheets!;
    final safeSheet = _selectedSheet.clamp(0, sheets.length - 1);
    final sheet = sheets[safeSheet];
    final rows = (sheet['rows'] as List).cast<List<String>>();
    final total = sheet['total'] as int;

    var columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    if (columns < _minGridColumns) columns = _minGridColumns;
    var rowCount = rows.length;
    if (rowCount < _minGridRows) rowCount = _minGridRows;
    final selRow = _selectedRow.clamp(0, rowCount - 1);
    final selCol = _selectedColumn.clamp(0, columns - 1);
    final cellRef = '${_columnName(selCol)}${selRow + 1}';
    final cellValue = selRow < rows.length && selCol < rows[selRow].length
        ? rows[selRow][selCol]
        : '';
    final formulas =
        ((sheet['formulas'] as Map?) ?? const {}).cast<String, String>();
    final links =
        ((sheet['links'] as Map?) ?? const {}).cast<String, String>();
    _syncFormulaBar(cellRef, formulas[cellRef] ?? cellValue);
    final cellStyles =
        ((sheet['styles'] as Map?) ?? const {}).cast<String, Map<String, dynamic>>();
    final filterColumn = widget.filterColumn;
    final filterText = widget.filterText?.trim().toLowerCase() ?? '';
    final filtering = filterColumn != null && filterText.isNotEmpty;
    final displayRows = <int>[];
    for (var r = 0; r < rowCount; r++) {
      if (filtering) {
        final row = r < rows.length ? rows[r] : const <String>[];
        final cell = filterColumn < row.length ? row[filterColumn] : '';
        if (!cell.toLowerCase().contains(filterText)) continue;
      }
      displayRows.add(r);
    }
    // ردیف و ستون ثابت‌شده (مثل Freeze Panes اکسل) جدا از بخش اسکرول‌شونده
    // کشیده می‌شوند تا موقع اسکرول سر جایشان بمانند.
    final frozenCols = _freezeColumns.clamp(0, columns).toInt();
    final frozenRowCount = _freezeRows.clamp(0, displayRows.length).toInt();
    final frozenRows = displayRows.sublist(0, frozenRowCount);
    final scrollRows = displayRows.sublist(frozenRows.length);
    final scrollColumns = columns - frozenCols;
    Widget buildCell(int r, int c) => _cell(
      rows,
      r,
      c,
      sheet: safeSheet,
      selected: r == selRow && c == selCol,
      style: cellStyles['${_columnName(c)}${r + 1}'],
      link: links['${_columnName(c)}${r + 1}'],
      formulaText: widget.showFormulas
          ? formulas['${_columnName(c)}${r + 1}']
          : null,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // نوار نام خانه.
        if (widget.showFormulaBar)
          Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE3E8E5)),
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                padding: const EdgeInsets.symmetric(vertical: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _excelGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  cellRef,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: _excelGreen,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Text(
                      'fx',
                      style: TextStyle(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        fontWeight: FontWeight.w700,
                        color: _excelGreen.withValues(alpha: 0.75),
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
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFF1E2B24),
                              ),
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
                              cellValue.trim().isEmpty
                                  ? '—'
                                  : cellValue.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textDirection: TextDirection.rtl,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _gridLine),
            ),
            clipBehavior: Clip.antiAlias,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerEnd,
              onPointerCancel: _onPointerEnd,
            child: Column(
              children: [
                if (widget.showHeadings)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                        width: _indexWidth * _zoom,
                        height: _headerHeight * _zoom,
                      decoration: const BoxDecoration(
                        color: _headerBg,
                        border: Border(
                          right: BorderSide(color: _gridLine),
                          bottom: BorderSide(color: _gridLine),
                        ),
                      ),
                      alignment: Alignment.center,
                        child: Icon(
                        Icons.table_chart_outlined,
                          size: 14 * _zoom,
                        color: _excelGreen,
                      ),
                    ),
                    if (frozenCols > 0)
                      Row(
                        children: [
                          for (var c = 0; c < frozenCols; c++)
                            _columnHeader(c, c == selCol),
                        ],
                      ),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        controller: _headerScroll,
                        child: Row(
                          children: [
                            for (var c = frozenCols; c < columns; c++)
                              _columnHeader(c, c == selCol),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.showHeadings)
                        SizedBox(
                          width: _indexWidth * _zoom,
                          child: Column(
                            children: [
                              for (final r in frozenRows)
                                _rowNumber(r, r == selRow),
                              Expanded(
                                child: ListView.builder(
                                  controller: _rowNumberScroll,
                                  physics:
                                      const NeverScrollableScrollPhysics(),
                                  itemExtent: _cellHeight * _zoom,
                                  itemCount: scrollRows.length,
                                  itemBuilder: (context, index) {
                                    final r = scrollRows[index];
                                    return _rowNumber(r, r == selRow);
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: Column(
                          children: [
                            // ردیف ثابت‌شده: بالا می‌ماند و فقط افقی حرکت می‌کند.
                            if (frozenRows.isNotEmpty)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (frozenCols > 0)
                                    Row(
                                      children: [
                                        for (final r in frozenRows)
                                          for (var c = 0;
                                              c < frozenCols;
                                              c++)
                                            buildCell(r, c),
                                      ],
                                    ),
                                  Expanded(
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      controller: _frozenTopScroll,
                                      child: Row(
                                        children: [
                                          for (final r in frozenRows)
                                            for (var c = frozenCols;
                                                c < columns;
                                                c++)
                                              buildCell(r, c),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            Expanded(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // ستون ثابت‌شده: کنار می‌ماند و فقط عمودی حرکت می‌کند.
                                  if (frozenCols > 0)
                                    SizedBox(
                                      width: frozenCols * _cellWidth * _zoom,
                                      child: ListView.builder(
                                        controller: _frozenColScroll,
                                        itemExtent: _cellHeight * _zoom,
                                        itemCount: scrollRows.length,
                                        itemBuilder: (context, index) {
                                          final r = scrollRows[index];
                                          return Row(
                                            children: [
                                              for (var c = 0;
                                                  c < frozenCols;
                                                  c++)
                                                buildCell(r, c),
                                            ],
                                          );
                                        },
                                      ),
                                    ),
                                  Expanded(
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      controller: _bodyScroll,
                                      child: SizedBox(
                                        width:
                                            scrollColumns * _cellWidth * _zoom,
                                        child: ListView.builder(
                                          controller: _rowScroll,
                                          itemExtent: _cellHeight * _zoom,
                                          itemCount: scrollRows.length,
                                          itemBuilder: (context, index) {
                                            final r = scrollRows[index];
                                            return Row(
                                              children: [
                                                for (var c = frozenCols;
                                                    c < columns;
                                                    c++)
                                                  buildCell(r, c),
                                              ],
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // نوار برگه‌ها، پایین مثل اکسل.
                Container(
                  height: 42,
                  decoration: const BoxDecoration(
                    color: Color(0xFFF3F6F4),
                    border: Border(top: BorderSide(color: _gridLine)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (var i = 0; i < sheets.length; i++)
                                _sheetTab(
                                  (sheets[i]['name'] as String?) ??
                                      'Sheet${i + 1}',
                                  i == safeSheet,
                                  () {
                                    _commitEdit();
                                    setState(() {
                                      _selectedSheet = i;
                                      _selectedRow = 0;
                                      _selectedColumn = 0;
                                    });
                                    widget.onSelect?.call(i, 0, 0);
                                    for (final scroll in [
                                      _bodyScroll,
                                      _headerScroll,
                                      _rowScroll,
                                      _rowNumberScroll,
                                      _frozenTopScroll,
                                      _frozenColScroll,
                                    ]) {
                                      if (scroll.hasClients) scroll.jumpTo(0);
                                    }
                                    _readSheetView(i);
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (widget.onAddSheet != null)
                        InkWell(
                          onTap: () => widget.onAddSheet!.call(),
                          child: Container(
                            width: 44,
                            alignment: Alignment.center,
                            decoration: const BoxDecoration(
                              color: Colors.white,
                                border:
                                    Border(left: BorderSide(color: _gridLine)),
                            ),
                            child: const Icon(
                              Icons.add,
                              size: 20,
                              color: _excelGreen,
                            ),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            total > rows.length
                                ? 'Showing ${rows.length} of $total rows'
                                : '${rows.length} rows',
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: Color(0xFF7B8A80),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  Widget _columnHeader(int column, bool selected) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedColumn = column;
          if (_selectedRow >= _rowCount()) _selectedRow = 0;
        });
        widget.onSelect?.call(_selectedSheet, _selectedRow, column);
      },
      child: Container(
        width: _cellWidth * _zoom,
        height: _headerHeight * _zoom,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _headerSelectedBg : _headerBg,
          border: Border(
            right: const BorderSide(color: _headerLine),
            bottom: selected
                ? const BorderSide(color: _excelGreen, width: 2)
                : const BorderSide(color: _headerLine),
          ),
        ),
        child: Text(
          _columnName(column),
          style: TextStyle(
            fontSize: 12 * _zoom,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? _excelGreen : _headerText,
          ),
        ),
      ),
    );
  }

  int _rowCount() {
    final sheets = _sheets;
    if (sheets == null || sheets.isEmpty) return 1;
    final safe = _selectedSheet.clamp(0, sheets.length - 1);
    final rows = (sheets[safe]['rows'] as List);
    return rows.isEmpty ? 1 : rows.length;
  }

  Widget _rowNumber(int row, bool selected) {
    return GestureDetector(
      onTap: () {
        setState(() => _selectedRow = row);
        widget.onSelect?.call(_selectedSheet, row, _selectedColumn);
      },
      child: Container(
        width: _indexWidth * _zoom,
        height: _cellHeight * _zoom,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _headerSelectedBg : _headerBg,
          border: BorderDirectional(
            end: selected
                ? const BorderSide(color: _excelGreen, width: 2)
                : const BorderSide(color: _headerLine),
            bottom: const BorderSide(color: _headerLine),
          ),
        ),
        child: Text(
          '${row + 1}',
          style: TextStyle(
            fontSize: 11.5 * _zoom,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? _excelGreen : _headerText,
          ),
        ),
      ),
    );
  }

  String _formatCellValue(String value, Map<String, dynamic>? style) {
    final format = style?['numberFormat'] as String?;
    if (format == null || format == 'general' || value.trim().isEmpty) {
      return value;
    }
    final number = double.tryParse(value.trim().replaceAll(',', ''));
    if (number == null) return value;
    switch (format) {
      case 'percent':
        return '${_trimNumber(number * 100)}%';
      case 'thousands':
        return _thousands(number);
      case 'decimal':
        return number.toStringAsFixed(2);
      case 'currency':
        return '\$${number.toStringAsFixed(2)}';
      case 'date':
        final date = DateTime.utc(
          1899,
          12,
          30,
        ).add(Duration(days: number.floor()));
        String two(int value) => value.toString().padLeft(2, '0');
        return '${date.year}/${two(date.month)}/${two(date.day)}';
    }
    return value;
  }

  String _trimNumber(double value) {
    final text = value.toStringAsFixed(2);
    if (text.contains('.')) {
      return text
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
    }
    return text;
  }

  String _thousands(double value) {
    final rounded = value.round();
    final sign = rounded < 0 ? '-' : '';
    final digits = rounded.abs().toString();
    final buffer = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
      buffer.write(digits[i]);
    }
    return '$sign$buffer';
  }

  Widget _cell(
    List<List<String>> rows,
    int row,
    int column, {
    required int sheet,
    required bool selected,
    Map<String, dynamic>? style,
    String? link,
    String? formulaText,
  }) {
    final value = formulaText ??
        (row < rows.length && column < rows[row].length
            ? rows[row][column]
            : '');
    final trimmed = value.trim();
    final matched = textMatchesQuery(trimmed, widget.highlight);
    final isNumber = double.tryParse(
          DualDate.persianDigits(trimmed).replaceAll(',', ''),
        ) !=
        null;
    final cellStyle = style ?? const <String, dynamic>{};
    final fontColor = cellStyle['color'] as String?;
    final fillColor = cellStyle['fill'] as String?;
    final fontSize = (cellStyle['fontSize'] as num?)?.toDouble();
    final align = cellStyle['align'] as String?;
    final bold = cellStyle['bold'] == true;
    final italic = cellStyle['italic'] == true;
    final underline = cellStyle['underline'] == true;
    final fontFamily = cellStyle['fontFamily'] as String?;
    final wrap = cellStyle['wrap'] == true;
    final border = cellStyle['border'] == true;
    final hasLink = link != null && link.isNotEmpty;
    final displayValue = hasLink && value.trim().isEmpty
        ? link
        : _formatCellValue(value, cellStyle);
    final isEditing = widget.editing &&
        _editingRow == row &&
        _editingColumn == column &&
        _cellController != null;
    final AlignmentGeometry? alignment;
    if (isEditing) {
      alignment = null;
    } else if (align == 'center') {
      alignment = Alignment.center;
    } else if (align == 'left') {
      alignment = Alignment.centerLeft;
    } else if (align == 'right') {
      alignment = Alignment.centerRight;
    } else {
      // Excel: numbers align to the end of the cell, text to the start.
      alignment = isNumber
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart;
    }
    return GestureDetector(
      onTap: () {
        final wasSelected =
            _selectedRow == row && _selectedColumn == column;
        setState(() {
          _selectedRow = row;
          _selectedColumn = column;
        });
        widget.onSelect?.call(sheet, row, column);
        // لمس اول فقط انتخاب می‌کند؛ لمس دوم ویرایش یا باز کردن پیوند را باز می‌کند.
        if (widget.editing && wasSelected) {
          if (hasLink) {
            _openCellLink(link);
          } else {
            _beginEdit(row, column, value);
          }
        }
      },
      child: Container(
        width: _cellWidth * _zoom,
        height: _cellHeight * _zoom,
        padding: EdgeInsets.symmetric(horizontal: 8 * _zoom),
        alignment: alignment,
        decoration: BoxDecoration(
          color: matched
              ? const Color(0xFFFFE58A)
              : (fillColor != null
                    ? (_hexColor(fillColor) ?? Colors.white)
                    : Colors.white),
          // Active cell: a full green box like Excel; otherwise gridlines.
          border: selected
              ? Border.all(color: _excelGreen, width: 2)
              : border
              ? Border.all(color: const Color(0xFF404040), width: 1)
              : Border(
                  right: BorderSide(
                    color: widget.showGrid ? _gridLine : Colors.transparent,
                  ),
                  bottom: BorderSide(
                    color: widget.showGrid ? _gridLine : Colors.transparent,
                  ),
                ),
        ),
        child: isEditing
            ? Align(
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  width: double.infinity,
                  child: TextField(
                    controller: _cellController,
                    focusNode: _cellFocus,
                    textAlign: TextAlign.start,
                    textInputAction: TextInputAction.next,
                    onSubmitted: (_) => _commitAndMoveDown(),
                    onTapOutside: (_) => _cellFocus?.unfocus(),
                    style: TextStyle(
                      fontSize: (fontSize ?? 11.5) * _zoom,
                      fontFamily: fontFamily,
                      color: _hexColor(fontColor) ?? Colors.black,
                      fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                      fontStyle:
                          italic ? FontStyle.italic : FontStyle.normal,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      filled: false,
                      contentPadding: EdgeInsets.zero,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
              )
            : Text(
                displayValue,
                maxLines: wrap ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: (fontSize ?? 11.5) * _zoom,
                  fontFamily: fontFamily,
                  color: hasLink
                      ? const Color(0xFF2F6FCC)
                      : (_hexColor(fontColor) ?? Colors.black),
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                  fontStyle: italic ? FontStyle.italic : FontStyle.normal,
                  decoration: (underline || hasLink)
                      ? TextDecoration.underline
                      : TextDecoration.none,
                ),
              ),
      ),
    );
  }

  Widget _sheetTab(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? Colors.white : Colors.transparent,
          border: Border(
            top: BorderSide(
              color: active ? _excelGreen : Colors.transparent,
              width: 2.5,
            ),
            left: const BorderSide(color: _gridLine),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? _excelGreen : const Color(0xFF5D6B63),
          ),
        ),
      ),
    );
  }
}

/// صفحهٔ تمام‌صفحهٔ نمایش فایل اکسل.
class XlsxPreviewPage extends StatefulWidget {
  const XlsxPreviewPage({
    super.key,
    required this.record,
    this.highlight,
    this.startEditing = false,
  });

  final FileRecord record;
  final String? highlight;

  /// اگر درست باشد، صفحه مستقیم در حالت ویرایش باز می‌شود.
  final bool startEditing;

  @override
  State<XlsxPreviewPage> createState() => _XlsxPreviewPageState();
}

class _XlsxPreviewPageState extends State<XlsxPreviewPage> {
  late FileRecord _record = widget.record;
  late bool _editing = widget.startEditing;
  int _sheet = 0;
  int _row = 0;
  int _column = 0;
  int _tab = 0;
  final ValueNotifier<double> _zoom = ValueNotifier<double>(1.0);
  bool _showGrid = true;
  int _freezeRows = 0;
  bool _rtl = false;
  bool _sheetProtected = false;
  bool _workbookProtected = false;
  int? _protectionSheet;
  int _freezeColumns = 0;
  int? _viewSheet;
  bool _showHeadings = true;
  bool _showFormulaBar = true;
  bool _busy = false;
  int? _filterColumn;
  String _filterText = '';
  final ValueNotifier<String?> _findRequest = ValueNotifier<String?>(null);
  bool _showFormulas = false;
  List<String> _watchRefs = [];
  String? _clipValue;
  Map<String, dynamic>? _clipStyle;
  bool _clipCut = false;
  bool _formatPainter = false;
  int? _clipRow;
  int? _clipColumn;
  String? _textBox;

  @override
  void dispose() {
    _zoom.dispose();
    _findRequest.dispose();
    super.dispose();
  }

  /// ساختن برگهٔ تازه با دکمهٔ «+» پایین جدول؛ نام خودکار مثل Sheet1.
  Future<void> _addSheet() async {
    if (_busy || !_canEdit) return;
    setState(() => _busy = true);
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(addXlsxSheet, <String, dynamic>{
        'bytes': bytes.toList(),
        'name': '',
      });
      if (!mounted) return;
      if (result['ok'] != true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_failureText(result))));
        return;
      }
      final index = (result['index'] as int?) ?? 0;
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        'Sheet added',
      );
      if (!mounted) return;
      setState(() {
        _sheet = index;
        _row = 0;
        _column = 0;
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t complete the operation')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _canEdit => _record.ext == 'xlsx' || _record.ext == 'xlsm';

  String _columnLabel(int index) {
    var name = '';
    var value = index;
    do {
      name = String.fromCharCode(65 + (value % 26)) + name;
      value = value ~/ 26 - 1;
    } while (value >= 0);
    return name;
  }

  /// یک عملیات ویرایشی روی بایت‌های فایل انجام می‌دهد و نتیجه را ذخیره می‌کند.
  Future<bool> _runSheetOp(
    Future<Map<String, dynamic>> Function(Map<String, dynamic>) operation,
    Map<String, dynamic> extra,
    String successMessage,
  ) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await operation(<String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        ...extra,
      });
      if (!mounted) return false;
      if (result['ok'] != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_failureText(result))),
        );
        return false;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        successMessage,
      );
      return true;
    } catch (_) {
      if (!mounted) return false;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t complete the operation')));
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _failureText(Map<String, dynamic> result) {
    switch (result['reason']) {
      case 'complex':
        return 'This sheet has formulas, merged cells or tables; '
            'this operation is not supported on it.';
      case 'name':
        return 'The name is empty or already used by another sheet.';
      case 'overlap':
        return 'This range overlaps other merged cells.';
      case 'range':
        return 'Enter a valid range (e.g. A1:B2).';
      default:
        if (result['count'] == 0) return 'No matches found';
        return 'Couldn\'t complete the operation';
    }
  }

  Future<void> _openStyleDialog() async {
    Map<String, dynamic> current = const {
      'bold': false,
      'italic': false,
      'underline': false,
      'color': null,
      'fill': null,
      'align': null,
      'percent': false,
      'fontSize': null,
      'fontFamily': null,
      'wrap': false,
      'border': false,
      'numberFormat': 'general',
    };
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      current = await compute(readXlsxCellStyle, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
        'column': _column,
      });
    } catch (_) {}
    if (!mounted) return;
    var bold = current['bold'] == true;
    var italic = current['italic'] == true;
    var underline = current['underline'] == true;
    var fontSize = (current['fontSize'] as num?)?.toDouble();
    var numberFormat = current['percent'] == true
        ? 'percent'
        : ((current['numberFormat'] as String?) ?? 'general');
    var fontFamily = current['fontFamily'] as String?;
    var wrap = current['wrap'] == true;
    var border = current['border'] == true;
    var align = (current['align'] as String?) ?? '';
    var color = current['color'] as String?;
    var fill = current['fill'] as String?;
    const colors = <String>[
      '1E2B24',
      'C0392B',
      'D4A017',
      '1F7A4D',
      '217346',
      '2F6FCC',
      '7030A0',
    ];
    const fills = <String>[
      'FFF2CC',
      'E6F2EC',
      'FDE2E1',
      'E8F0FE',
      'F3E8FD',
      'EDEDED',
    ];
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Widget chip(String label, bool active, VoidCallback onTap) {
            return Padding(
              padding: const EdgeInsetsDirectional.only(end: 4, bottom: 4),
              child: GestureDetector(
                onTap: onTap,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: active ? AppTheme.primary : const Color(0xFFF3F6F4),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: active ? Colors.white : const Color(0xFF44544B),
                    ),
                  ),
                ),
              ),
            );
          }

          Widget swatch(String hex, bool active, VoidCallback onTap) {
            return Padding(
              padding: const EdgeInsetsDirectional.only(end: 6, bottom: 6),
              child: GestureDetector(
                onTap: onTap,
                child: Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: _hexColor(hex),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color:
                          active ? AppTheme.primary : const Color(0xFFDDE3DE),
                      width: active ? 2.5 : 1,
                    ),
                  ),
                ),
              ),
            );
          }

          return AlertDialog(
            title: Text('Format Cells (${_cellName(_column, _row)})'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    children: [
                      chip('Bold', bold, () {
                        setDialogState(() => bold = !bold);
                      }),
                      chip('Italic', italic, () {
                        setDialogState(() => italic = !italic);
                      }),
                      chip('Underline', underline, () {
                        setDialogState(() => underline = !underline);
                      }),
                      chip('Wrap Text', wrap, () {
                        setDialogState(() => wrap = !wrap);
                      }),
                      chip('Borders', border, () {
                        setDialogState(() => border = !border);
                      }),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text('Font Size',
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (final size in const [10, 11, 12, 14, 16, 18])
                        chip('$size', fontSize == size, () {
                          setDialogState(() {
                            fontSize = fontSize == size ? null : size.toDouble();
                          });
                        }),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text('Font',
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      chip('Default', fontFamily == null, () {
                        setDialogState(() => fontFamily = null);
                      }),
                      for (final font in const [
                        'Arial',
                        'Calibri',
                        'Tahoma',
                        'Vazirmatn',
                      ])
                        chip(font, fontFamily == font, () {
                          setDialogState(() => fontFamily = font);
                        }),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text('Number Format',
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      chip('General', numberFormat == 'general', () {
                        setDialogState(() => numberFormat = 'general');
                      }),
                      chip('Percentage', numberFormat == 'percent', () {
                        setDialogState(() => numberFormat = 'percent');
                      }),
                      chip('Number (1,000)', numberFormat == 'thousands', () {
                        setDialogState(() => numberFormat = 'thousands');
                      }),
                      chip('Number (0.00)', numberFormat == 'decimal', () {
                        setDialogState(() => numberFormat = 'decimal');
                      }),
                      chip('Currency', numberFormat == 'currency', () {
                        setDialogState(() => numberFormat = 'currency');
                      }),
                      chip('Date', numberFormat == 'date', () {
                        setDialogState(() => numberFormat = 'date');
                      }),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    children: [
                      chip('Right', align == 'right', () {
                        setDialogState(
                            () => align = align == 'right' ? '' : 'right');
                      }),
                      chip('Center', align == 'center', () {
                        setDialogState(
                            () => align = align == 'center' ? '' : 'center');
                      }),
                      chip('Left', align == 'left', () {
                        setDialogState(
                            () => align = align == 'left' ? '' : 'left');
                      }),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Font Color',
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (final hex in colors)
                        swatch(hex, color == hex, () {
                          setDialogState(
                              () => color = color == hex ? null : hex);
                        }),
                    ],
                  ),
                  const Text('Fill Color',
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (final hex in fills)
                        swatch(hex, fill == hex, () {
                          setDialogState(() => fill = fill == hex ? null : hex);
                        }),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('OK'),
              ),
            ],
          );
        },
      ),
    );
    if (saved != true) return;
    await _saveCellStyle({
      'bold': bold,
      'italic': italic,
      'underline': underline,
      'fontSize': fontSize,
      'fontFamily': fontFamily,
      'wrap': wrap,
      'border': border,
      'numberFormat': numberFormat,
      'align': align.isEmpty ? null : align,
      'color': color,
      'fill': fill,
    });
  }

  Future<void> _saveCellStyle(Map<String, dynamic> style) async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchXlsxCell, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
        'column': _column,
        'styleOnly': true,
        'style': style,
      });
      await _applyPatched(patched, '');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  Future<void> _openNumberDialog({
    required String title,
    required String label,
    required String initial,
    required ValueChanged<String> onConfirm,
  }) async {
    final controller = TextEditingController(text: initial);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: label),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final text = controller.text.trim();
    controller.dispose();
    if (confirmed == true && text.isNotEmpty) onConfirm(text);
  }

  void _changeColumnWidth() {
    _openNumberDialog(
      title: 'Column Width (${_columnLabel(_column)})',
      label: 'Width (characters)',
      initial: '12',
      onConfirm: (text) {
        final width = double.tryParse(DualDate.persianDigits(text));
        if (width == null) return;
        _runSheetOp(
          (args) => compute(setXlsxColumnWidth, args),
          {'column': _column, 'width': width},
          '',
        );
      },
    );
  }

  void _changeRowHeight() {
    _openNumberDialog(
      title: 'Row Height (row ${_row + 1})',
      label: 'Height (points)',
      initial: '20',
      onConfirm: (text) {
        final height = double.tryParse(DualDate.persianDigits(text));
        if (height == null) return;
        _runSheetOp(
          (args) => compute(setXlsxRowHeight, args),
          {'row': _row, 'height': height},
          '',
        );
      },
    );
  }

  Future<void> _openAddSheetDialog() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Insert Sheet'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Sheet name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (confirmed != true || name.isEmpty) return;
    await _runSheetOp(
      (args) => compute(addXlsxSheet, args),
      {'name': name},
      'Sheet added',
    );
  }

  Future<void> _openMergeDialog() async {
    final defaultRange =
        '${_columnLabel(_column)}${_row + 1}:${_columnLabel(_column + 1)}${_row + 1}';
    final controller = TextEditingController(text: defaultRange);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Merge Cells'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'Range (e.g. A1:B2)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Merge'),
          ),
        ],
      ),
    );
    final range = controller.text.trim().toUpperCase();
    controller.dispose();
    if (confirmed != true || range.isEmpty) return;
    await _runSheetOp(
      (args) => compute(mergeXlsxCells, args),
      {'range': range},
      '',
    );
  }

  /// نام توابع پشتیبانی‌شده و توضیح کوتاه فارسی برای کادر Insert Function.
  static const _formulaHelp = <(String, String)>[
    ('SUM', 'Adds all the numbers in a range'),
    ('AVERAGE', 'Returns the average of its arguments'),
    ('COUNT', 'Counts cells that contain numbers'),
    ('COUNTA', 'Counts cells that are not empty'),
    ('MIN', 'Returns the smallest value'),
    ('MAX', 'Returns the largest value'),
    ('MEDIAN', 'Returns the median'),
    ('PRODUCT', 'Multiplies all the numbers'),
    ('COUNTIF', 'Counts cells that meet a condition'),
    ('SUMIF', 'Adds cells that meet a condition'),
    ('IF', 'Returns one value if TRUE, another if FALSE'),
    ('IFERROR', 'Returns a value if the formula is an error'),
    ('ROUND', 'Rounds a number to given digits'),
    ('ABS', 'Returns the absolute value'),
    ('POWER', 'Power'),
    ('SQRT', 'Returns the square root'),
    ('INT', 'Rounds down to the nearest integer'),
    ('MOD', 'Returns the remainder after division'),
    ('LEN', 'Returns the number of characters'),
    ('UPPER', 'Converts text to uppercase'),
    ('LOWER', 'Converts text to lowercase'),
    ('TRIM', 'Removes extra spaces'),
    ('CONCAT', 'Joins several text items'),
  ];

  /// کادر Insert Function مثل Excel: جست‌وجو بین توابع و باز کردن فرمول.
  Future<void> _openInsertFunctionDialog() async {
    var query = '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final q = query.trim().toUpperCase();
          final items = _formulaHelp
              .where((f) => q.isEmpty || f.$1.contains(q) || f.$2.contains(q))
              .toList();
          return AlertDialog(
            title: const Text('Insert Function'),
            content: SizedBox(
              width: double.maxFinite,
              height: 380,
              child: Column(
                children: [
                  TextField(
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Search for a function',
                    ),
                    onChanged: (v) => setDialogState(() => query = v),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: items.isEmpty
                        ? const Center(child: Text('No functions found'))
                        : ListView.builder(
                            itemCount: items.length,
                            itemBuilder: (context, i) {
                              final fn = items[i];
                              return ListTile(
                                dense: true,
                                leading: const Icon(Icons.functions, size: 20),
                                title: Text(
                                  fn.$1,
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(fn.$2),
                                onTap: () =>
                                    Navigator.pop(dialogContext, fn.$1),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
            ],
          );
        },
      ),
    );
    if (chosen == null || !mounted) return;
    await _openFormulaDialog(chosen);
  }

  /// کادر فرمول‌های آمادهٔ تب FORMULAS؛ نتیجه در خانهٔ انتخاب‌شده می‌نشیند.
  Future<void> _openFormulaDialog(String fn) async {
    final columnName = _columnLabel(_column);
    final range = _row > 0
        ? '$columnName' '1:$columnName$_row'
        : '$columnName' '1:${columnName}5';
    final List<String> labels;
    final List<String> defaults;
    switch (fn) {
      case 'IF':
        labels = ['Logical_test', 'Value_if_true', 'Value_if_false'];
        defaults = ['A1>0', 'TRUE', 'FALSE'];
      case 'ROUND':
        labels = ['Number', 'Num_digits'];
        defaults = ['A1', '0'];
      case 'ABS':
        labels = ['Number'];
        defaults = ['A1'];
      case 'COUNTIF' || 'SUMIF':
        labels = ['Range', 'Criteria'];
        defaults = [range, '>0'];
      case 'POWER':
        labels = ['Number', 'Power'];
        defaults = ['A1', '2'];
      case 'MOD':
        labels = ['Number', 'Divisor'];
        defaults = ['A1', '2'];
      case 'LEN' || 'UPPER' || 'LOWER' || 'TRIM':
        labels = ['Text'];
        defaults = ['A1'];
      case 'SQRT' || 'INT':
        labels = ['Number'];
        defaults = ['A1'];
      case 'CONCAT' || 'CONCATENATE':
        labels = ['Text1'];
        defaults = [range];
      case 'IFERROR':
        labels = ['Value', 'Value_if_error'];
        defaults = ['A1', '0'];
      default:
        labels = ['Number1'];
        defaults = [range];
    }
    final controllers = [
      for (final text in defaults) TextEditingController(text: text),
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Function Arguments: $fn'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < controllers.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: controllers[i],
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: labels[i],
                      helperText: i == 0
                          ? 'Result goes to ${_cellName(_column, _row)}'
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final values = [
      for (final controller in controllers) _latinDigits(controller.text.trim()),
    ];
    for (final controller in controllers) {
      controller.dispose();
    }
    if (confirmed != true) return;
    final String formula;
    switch (fn) {
      case 'IF':
        if (values[0].isEmpty) return;
        formula = '=IF(${values[0]},'
            '${_formulaOperand(values[1])},${_formulaOperand(values[2])})';
      case 'ROUND':
        if (values[0].isEmpty) return;
        final digits = int.tryParse(values.length > 1 ? values[1] : '') ?? 0;
        formula = '=ROUND(${values[0]},$digits)';
      case 'ABS':
        if (values[0].isEmpty) return;
        formula = '=ABS(${values[0]})';
      case 'COUNTIF' || 'SUMIF':
        if (values[0].isEmpty || values.length < 2) return;
        formula = '=$fn(${values[0]},${_formulaCriteria(values[1])})';
      case 'POWER' || 'MOD':
        if (values[0].isEmpty || values.length < 2 || values[1].isEmpty) {
          return;
        }
        formula = '=$fn(${values[0]},${values[1]})';
      case 'IFERROR':
        if (values[0].isEmpty || values.length < 2) return;
        formula = '=IFERROR(${values[0]},${_formulaOperand(values[1])})';
      case 'SQRT' || 'INT':
        if (values[0].isEmpty) return;
        formula = '=$fn(${values[0]})';
      case 'CONCAT' || 'CONCATENATE' || 'LEN' || 'UPPER' || 'LOWER' || 'TRIM':
        if (values[0].isEmpty) return;
        final raw = values[0];
        final isRefLike =
            RegExp(r'^[A-Za-z]+\d+(:[A-Za-z]+\d+)?$').hasMatch(raw) ||
            (raw.startsWith('"') && raw.endsWith('"'));
        formula = '=$fn(${isRefLike ? raw : '"${raw.replaceAll('"', '')}"'})';
      default:
        if (values[0].isEmpty) return;
        formula = '=$fn(${values[0]})';
    }
    await _saveCell(_sheet, _row, _column, formula);
  }

  /// رقم فارسی/عربی را به رقم لاتین برمی‌گرداند تا فرمول در اکسل درست باشد.
  String _latinDigits(String input) {
    const persian = '۰۱۲۳۴۵۶۷۸۹';
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    final buffer = StringBuffer();
    for (final ch in input.split('')) {
      final p = persian.indexOf(ch);
      final a = arabic.indexOf(ch);
      buffer.write(p >= 0 ? '$p' : (a >= 0 ? '$a' : ch));
    }
    return buffer.toString();
  }

  /// مقدار شاخه‌های IF: عدد یا ارجاع خانه را خام می‌گذارد، متن را در گیومه.
  String _formulaOperand(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '""';
    if (trimmed.startsWith('"') && trimmed.endsWith('"')) return trimmed;
    if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(trimmed) ||
        RegExp(r'^\$?[A-Za-z]+\$?\d+$').hasMatch(trimmed)) {
      return trimmed;
    }
    return '"${trimmed.replaceAll('"', '')}"';
  }

  /// شرط COUNTIF/SUMIF را در گیومه می‌گذارد (مثل `">5"`).
  String _formulaCriteria(String text) {
    final trimmed = text.trim();
    if (trimmed.length >= 2 &&
        trimmed.startsWith('"') &&
        trimmed.endsWith('"')) {
      return trimmed;
    }
    return '"${trimmed.replaceAll('"', '')}"';
  }

  Future<void> _copySelected({bool cut = false}) async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final style = await compute(readXlsxCellStyle, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
        'column': _column,
      });
      final tables = await compute(parseXlsxTables, <String, dynamic>{
        'bytes': bytes.toList(),
        'maxRows': _row + 1,
        'maxColumns': _column + 1,
      });
      if (!mounted) return;
      String value = '';
      if (_sheet < tables.length) {
        final rows = (tables[_sheet]['rows'] as List).cast<List<String>>();
        if (_row < rows.length && _column < rows[_row].length) {
          value = rows[_row][_column];
        }
      }
      setState(() {
        _clipValue = value;
        _clipStyle = style;
        _clipCut = cut;
        _clipRow = _row;
        _clipColumn = _column;
        _formatPainter = false;
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t copy')));
    }
  }

  Future<void> _pasteClipboard() async {
    if (_clipValue == null && _clipStyle == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Copy a cell first')),
      );
      return;
    }
    final cut = _clipCut;
    final sourceRow = _clipRow;
    final sourceColumn = _clipColumn;
    final value = _clipValue;
    final style = _clipStyle;
    if (cut &&
        sourceRow != null &&
        sourceColumn != null &&
        (sourceRow != _row || sourceColumn != _column)) {
      await _saveCell(_sheet, sourceRow, sourceColumn, '');
    }
    if (value != null) await _saveCell(_sheet, _row, _column, value);
    if (style != null) await _saveCellStyle(Map<String, dynamic>.from(style));
    if (!mounted) return;
    setState(() {
      if (cut) {
        _clipValue = null;
        _clipStyle = null;
      }
      _clipCut = false;
    });
  }

  Future<void> _startFormatPainter() async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final style = await compute(readXlsxCellStyle, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
        'column': _column,
      });
      if (!mounted) return;
      setState(() {
        _clipStyle = style;
        _clipValue = null;
        _clipCut = false;
        _formatPainter = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tap a cell to apply the format'),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t copy')));
    }
  }

  Future<void> _openFindDialog() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Find'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Find what',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Find'),
          ),
        ],
      ),
    );
    final text = controller.text.trim();
    controller.dispose();
    if (confirmed != true || text.isEmpty) return;
    _findRequest.value = text;
  }

  Future<void> _openSymbolDialog() async {
    const symbols = <String>[
      '\$', '€', '£', '¥', '©', '®', '™', '°', '±', '×', '÷', '•',
      '→', '←', '√', '∞', 'ریال', 'تومان', '﷼', '٪', '#', '&', '@',
    ];
    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Insert Symbol (${_cellName(_column, _row)})'),
        content: SingleChildScrollView(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final symbol in symbols)
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => Navigator.pop(dialogContext, symbol),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F6F4),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      symbol,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (picked == null) return;
    await _saveCell(_sheet, _row, _column, picked);
  }

  Future<void> _openLinkDialog() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Insert Hyperlink (${_cellName(_column, _row)})'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'Address',
            hintText: 'https://example.com',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final url = _latinDigits(controller.text.trim());
    controller.dispose();
    if (confirmed != true || url.isEmpty) return;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The address must start with http:// or https://')),
      );
      return;
    }
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(setXlsxHyperlink, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
        'column': _column,
        'url': url,
      });
      if (!mounted) return;
      if (result['ok'] != true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Couldn\'t save the hyperlink')));
        return;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        '',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save the hyperlink')));
    }
  }

  Future<void> _openTextBoxDialog() async {
    final controller = TextEditingController(text: _textBox ?? '');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Text Box'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: 'Text',
            helperText: 'Shown in the app only; not saved to the file',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Insert'),
          ),
        ],
      ),
    );
    final text = controller.text.trim();
    controller.dispose();
    if (confirmed != true) return;
    setState(() => _textBox = text.isEmpty ? null : text);
  }

  Future<void> _openChartDialog({String initialKind = 'bar'}) async {
    var kind = initialKind;
    final controller = TextEditingController(text: 'A1:B5');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Insert Chart'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  children: [
                    for (final item in const [
                      ('bar', 'Column'),
                      ('line', 'Line'),
                      ('pie', 'Pie'),
                    ])
                      ChoiceChip(
                        label: Text(item.$2),
                        selected: kind == item.$1,
                        onSelected: (_) =>
                            setDialogState(() => kind = item.$1),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: controller,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'Data range (e.g. A1:B5)',
                    helperText:
                        'First column = labels, second = values',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('OK'),
            ),
          ],
        ),
      ),
    );
    final rangeText = _latinDigits(controller.text.trim()).toUpperCase();
    controller.dispose();
    if (confirmed != true) return;
    final match = RegExp(
      r'^([A-Z]+)(\d+):([A-Z]+)(\d+)$',
    ).firstMatch(rangeText);
    if (match == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid range (e.g. A1:B5)')),
      );
      return;
    }
    int columnIndex(String letters) {
      var index = 0;
      for (final code in letters.codeUnits) {
        index = index * 26 + (code - 64);
      }
      return index - 1;
    }

    final c1 = columnIndex(match.group(1)!);
    final r1 = int.parse(match.group(2)!);
    final c2 = columnIndex(match.group(3)!);
    final r2 = int.parse(match.group(4)!);
    final left = math.min(c1, c2);
    final right = math.max(c1, c2);
    final top = math.min(r1, r2);
    final bottom = math.max(r1, r2);
    final labels = <String>[];
    final values = <double>[];
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final tables = await compute(parseXlsxTables, <String, dynamic>{
        'bytes': bytes.toList(),
        'maxRows': bottom,
        'maxColumns': right + 1,
      });
      if (_sheet < tables.length) {
        final rows = (tables[_sheet]['rows'] as List).cast<List<String>>();
        for (var r = top - 1; r <= bottom - 1 && r < rows.length; r++) {
          final row = rows[r];
          final labelIndex = left;
          final valueIndex = right > left ? right : left;
          final label =
              labelIndex < row.length && row[labelIndex].trim().isNotEmpty
              ? row[labelIndex].trim()
              : '${r + 1}';
          final rawValue = valueIndex < row.length ? row[valueIndex] : '';
          final value = double.tryParse(rawValue.trim().replaceAll(',', ''));
          if (value == null) continue;
          labels.add(label);
          values.add(value);
        }
      }
    } catch (_) {}
    if (!mounted) return;
    if (values.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('No numeric data in this range')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          kind == 'bar'
              ? 'Column Chart'
              : (kind == 'line' ? 'Line Chart' : 'Pie Chart'),
        ),
        content: SizedBox(
          width: double.maxFinite,
          height: 260,
          child: Column(
            children: [
              Expanded(
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _ChartPainter(kind, values),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                children: [
                  for (var i = 0; i < labels.length; i++)
                    Text(
                      '${labels[i]}: ${_plainNumber(values[i])}',
                      style: const TextStyle(fontSize: 11),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _openSortDialog({required bool ascending}) async {
    var hasHeader = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Sort (column ${_columnLabel(_column)})'),
          content: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: hasHeader,
            onChanged: (value) =>
                setDialogState(() => hasHeader = value ?? true),
            title: const Text('My data has headers'),
            subtitle: Text(
              ascending ? 'Sort A to Z' : 'Sort Z to A',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Sort'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _runSheetOp(
      (args) => compute(sortXlsxRows, args),
      {'column': _column, 'ascending': ascending, 'hasHeader': hasHeader},
      '',
    );
  }

  /// فیلتر نمایشی روی ستون انتخاب‌شده؛ فقط در نمایش اثر دارد و فایل را عوض نمی‌کند.
  Future<void> _openFilterDialog() async {
    final column = _columnLabel(_column);
    final controller = TextEditingController(
      text: _filterColumn == _column ? _filterText : '',
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Filter (column $column)'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Show rows that contain',
            helperText: 'Leave empty to clear the filter',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final text = controller.text.trim();
    controller.dispose();
    if (confirmed != true) return;
    setState(() {
      _filterColumn = text.isEmpty ? null : _column;
      _filterText = text;
    });
  }

  /// Text to Columns: شکستن متن ستون انتخاب‌شده با جداکننده به چند ستون.
  Future<void> _openTextToColumnsDialog() async {
    final label = _columnLabel(_column);
    var delimiter = ',';
    var hasHeader = true;
    const choices = <({String value, String label})>[
      (value: ',', label: 'Comma (,)'),
      (value: ';', label: 'Semicolon (;)'),
      (value: '|', label: 'Pipe (|)'),
      (value: ' ', label: 'Space'),
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Text to Columns (column $label)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Splits each cell into the columns to the right.',
              ),
              const SizedBox(height: 10),
              const Text(
                'Delimiter',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final choice in choices)
                    ChoiceChip(
                      label: Text(choice.label),
                      selected: delimiter == choice.value,
                      onSelected: (_) =>
                          setDialogState(() => delimiter = choice.value),
                    ),
                ],
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: hasHeader,
                onChanged: (value) =>
                    setDialogState(() => hasHeader = value ?? true),
                title: const Text('My data has headers'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Finish'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _runSheetOp(
      (args) => compute(splitXlsxColumnText, args),
      {'column': _column, 'delimiter': delimiter, 'hasHeader': hasHeader},
      '',
    );
  }

  /// Remove Duplicates: حذف ردیف‌های کاملاً تکراری همین برگه.
  Future<void> _openRemoveDuplicatesDialog() async {
    var hasHeader = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Remove Duplicates'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Rows that duplicate an earlier row are deleted; '
                'the first occurrence is kept.',
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: hasHeader,
                onChanged: (value) =>
                    setDialogState(() => hasHeader = value ?? true),
                title: const Text('My data has headers'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Remove Duplicates'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _runSheetOp(
      (args) => compute(removeXlsxDuplicateRows, args),
      {'hasHeader': hasHeader},
      'Duplicate rows removed',
    );
  }

  Future<void> _openReplaceDialog() async {
    final findController = TextEditingController();
    final replaceController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Find and Replace'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: findController,
              decoration: const InputDecoration(labelText: 'Find'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: replaceController,
              decoration: const InputDecoration(labelText: 'Replace with'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Replace All'),
          ),
        ],
      ),
    );
    final find = findController.text;
    final replace = replaceController.text;
    findController.dispose();
    replaceController.dispose();
    if (confirmed != true || find.isEmpty) return;
    await _runSheetOp(
      (args) => compute(replaceXlsxText, args),
      {'find': find, 'replace': replace},
      'Replacements made',
    );
  }

  Future<void> _openPageSetupDialog() async {
    var orientation = 'portrait';
    var paperSize = 9;
    var margins = 'normal';
    var printGridlines = false;
    var printHeadings = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Widget chip(String label, bool active, VoidCallback onTap) {
            return Padding(
              padding: const EdgeInsetsDirectional.only(end: 4, bottom: 4),
              child: GestureDetector(
                onTap: onTap,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: active ? AppTheme.primary : const Color(0xFFF3F6F4),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: active
                          ? Colors.white
                          : const Color(0xFF44544B),
                    ),
                  ),
                ),
              ),
            );
          }

          return AlertDialog(
            title: const Text('Page Setup'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Orientation',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      chip(
                        'Portrait',
                        orientation == 'portrait',
                        () => setDialogState(() => orientation = 'portrait'),
                      ),
                      chip(
                        'Landscape',
                        orientation == 'landscape',
                        () => setDialogState(
                          () => orientation = 'landscape',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Paper Size',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (final item in const [
                        (9, 'A4'),
                        (1, 'Letter'),
                        (8, 'A3'),
                      ])
                        chip(
                          item.$2,
                          paperSize == item.$1,
                          () => setDialogState(() => paperSize = item.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Margins',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (final item in const [
                        ('normal', 'Normal'),
                        ('narrow', 'Narrow'),
                        ('wide', 'Wide'),
                      ])
                        chip(
                          item.$2,
                          margins == item.$1,
                          () => setDialogState(() => margins = item.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: printGridlines,
                    onChanged: (value) => setDialogState(
                      () => printGridlines = value == true,
                    ),
                    title: const Text(
                      'Print Gridlines',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: printHeadings,
                    onChanged: (value) => setDialogState(
                      () => printHeadings = value == true,
                    ),
                    title: const Text(
                      'Print Headings',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('OK'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true) return;
    await _runSheetOp(
      (args) => compute(setXlsxPageSetup, args),
      {
        'orientation': orientation,
        'paperSize': paperSize,
        'margins': margins,
        'printGridlines': printGridlines,
        'printHeadings': printHeadings,
      },
      '',
    );
  }

  Future<void> _openPrintAreaDialog() async {
    final defaultRange =
        'A1:${_columnLabel(_column)}${_row + 1}';
    final controller = TextEditingController(text: defaultRange);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Set Print Area'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'Range (e.g. A1:D20)',
            helperText: 'Saved in the workbook',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final range = _latinDigits(controller.text.trim()).toUpperCase();
    controller.dispose();
    if (confirmed != true) return;
    if (!RegExp(
      r'^[A-Z]+[0-9]+(:[A-Z]+[0-9]+)?$',
    ).hasMatch(range)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid range (e.g. A1:D20)')),
      );
      return;
    }
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(setXlsxPrintArea, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'range': range,
      });
      if (!mounted) return;
      if (result['ok'] != true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
        return;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        '',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  Future<void> _openWatchDialog() async {
    final currentRef = '${_columnLabel(_column)}${_row + 1}';
    var refs = [..._watchRefs];
    var values = <String, String>{};
    var formulas = <String, String>{};

    Future<void> load() async {
      var maxRow = _row + 1;
      var maxCol = _column + 1;
      for (final ref in refs) {
        final m = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(ref);
        if (m == null) continue;
        var col = 0;
        for (final code in m.group(1)!.codeUnits) {
          col = col * 26 + (code - 64);
        }
        maxCol = math.max(maxCol, col);
        maxRow = math.max(maxRow, int.tryParse(m.group(2)!) ?? 1);
      }
      try {
        final file = await Services.store.absolute(_record.storedPath);
        final bytes = await file.readAsBytes();
        final tables = await compute(parseXlsxTables, <String, dynamic>{
          'bytes': bytes.toList(),
          'maxRows': maxRow,
          'maxColumns': maxCol,
        });
        if (_sheet >= tables.length) return;
        final rows = (tables[_sheet]['rows'] as List).cast<List<String>>();
        formulas =
            ((tables[_sheet]['formulas'] as Map?) ?? const {})
                .cast<String, String>();
        final nextValues = <String, String>{};
        for (final ref in refs) {
          final m = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(ref);
          if (m == null) continue;
          var col = 0;
          for (final code in m.group(1)!.codeUnits) {
            col = col * 26 + (code - 64);
          }
          final row = int.tryParse(m.group(2)!) ?? 1;
          final r = row - 1;
          final c = col - 1;
          nextValues[ref] =
              (r < rows.length && c < rows[r].length) ? rows[r][c] : '';
        }
        values = nextValues;
      } catch (_) {}
    }

    await load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Watch Window'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final ref in refs)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        ref,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        formulas[ref] == null
                            ? 'Value: ${values[ref] ?? ''}'
                            : '${formulas[ref]}\nValue: ${values[ref] ?? ''}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          setState(() => _watchRefs = [..._watchRefs]..remove(ref));
                          setDialogState(() => refs = [...refs]..remove(ref));
                        },
                      ),
                    ),
                  if (refs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'No cells added to the Watch Window',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                if (refs.contains(currentRef)) return;
                setState(() => _watchRefs = [..._watchRefs, currentRef]);
                setDialogState(() => refs = [...refs, currentRef]);
                await load();
                setDialogState(() {});
              },
              child: const Text('Add Watch'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openDefineNameDialog() async {
    final nameController = TextEditingController();
    final rangeController = TextEditingController(
      text: '${_columnLabel(_column)}${_row + 1}',
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Define Name'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'Letters, digits and underscore; not like A1',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: rangeController,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'Refers to',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final name = nameController.text.trim();
    final range =
        _latinDigits(rangeController.text.trim()).toUpperCase();
    nameController.dispose();
    rangeController.dispose();
    if (confirmed != true || name.isEmpty || range.isEmpty) return;
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(setXlsxDefinedName, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'name': name,
        'range': range,
      });
      if (!mounted) return;
      if (result['ok'] != true) {
        final message = result['reason'] == 'range'
            ? 'Enter a valid range (e.g. A1:B10)'
            : 'The name is not valid';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        '',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  Future<List<Map<String, dynamic>>> _readDefinedNames() async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(listXlsxDefinedNames, <String, dynamic>{
        'bytes': bytes.toList(),
      });
      return ((result['names'] as List?) ?? const [])
          .cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _openNameManagerDialog() async {
    var names = await _readDefinedNames();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> removeName(Map<String, dynamic> item) async {
            try {
              final file = await Services.store.absolute(_record.storedPath);
              final bytes = await file.readAsBytes();
              final result = await compute(
                deleteXlsxDefinedName,
                <String, dynamic>{
                  'bytes': bytes.toList(),
                  'sheet': item['sheet'] ?? -1,
                  'name': item['name'],
                },
              );
              if (!mounted) return;
              if (result['ok'] != true) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Couldn\'t delete')),
                );
                return;
              }
              await _applyPatched(
                (result['bytes'] as List).cast<int>(),
                '',
              );
              names = await _readDefinedNames();
              if (dialogContext.mounted) setDialogState(() {});
            } catch (_) {
              if (!mounted) return;
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('Couldn\'t delete')));
            }
          }

          return AlertDialog(
            title: const Text('Name Manager'),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in names)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${item['name']}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          '${item['range']}',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => removeName(item),
                        ),
                      ),
                    if (names.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'No names defined',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _calculateSheet() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(recalculateXlsxSheet, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
      });
      if (!mounted) return;
      if (result['ok'] != true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Couldn\'t complete the operation')));
        return;
      }
      final count = (result['count'] as int?) ?? 0;
      if (count == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No formulas to calculate')),
        );
        return;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        '$count formulas calculated',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t complete the operation')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setSheetView({
    int? freezeRows,
    bool? rtl,
    int? freezeColumns,
  }) async {
    final nextRows = freezeRows ?? _freezeRows;
    final nextRtl = rtl ?? _rtl;
    final nextColumns = freezeColumns ?? _freezeColumns;
    final ok = await _runSheetOp(
      (args) => compute(setXlsxSheetView, args),
      {
        'freezeRows': nextRows,
        'rtl': nextRtl,
        'freezeColumns': nextColumns,
      },
      '',
    );
    if (ok && mounted) {
      setState(() {
        _freezeRows = nextRows;
        _rtl = nextRtl;
        _freezeColumns = nextColumns;
      });
    }
  }

  /// حالت ثابت‌کردن ردیف/ستون و راست‌چین را در تب VIEW تازه می‌کند.
  Future<void> _refreshViewState() async {
    if (!_canEdit) return;
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(readXlsxSheetView, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
      });
      if (!mounted) return;
      setState(() {
        _freezeRows =
            (result['freezeRows'] as int?) ??
            (result['freezeTop'] == true ? 1 : 0);
        _freezeColumns =
            (result['freezeColumns'] as int?) ??
            (result['freezeColumn'] == true ? 1 : 0);
        _rtl = result['rtl'] == true;
        _viewSheet = _sheet;
      });
    } catch (_) {}
  }

  /// قفل برگه یا فایل کاری را در تب REVIEW تازه می‌کند.
  Future<void> _refreshProtection() async {
    if (!_canEdit) return;
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(readXlsxProtection, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
      });
      if (!mounted) return;
      setState(() {
        _sheetProtected = result['sheet'] == true;
        _workbookProtected = result['workbook'] == true;
        _protectionSheet = _sheet;
      });
    } catch (_) {}
  }

  /// قفل کردن برگهٔ جاری یا باز کردن قفل آن (برای Excel).
  Future<void> _toggleSheetProtection() async {
    final protect = !_sheetProtected;
    final ok = await _runSheetOp(
      (args) => compute(setXlsxSheetProtection, args),
      {'protect': protect},
      protect ? 'Sheet protected' : 'Sheet unprotected',
    );
    if (ok && mounted) setState(() => _sheetProtected = protect);
  }

  /// قفل کردن ساختار فایل کاری یا باز کردن قفل آن (برای Excel).
  Future<void> _toggleWorkbookProtection() async {
    final protect = !_workbookProtected;
    final ok = await _runSheetOp(
      (args) => compute(setXlsxWorkbookProtection, args),
      {'protect': protect},
      protect ? 'Workbook protected' : 'Workbook unprotected',
    );
    if (ok && mounted) setState(() => _workbookProtected = protect);
  }

  /// کادر آمار فایل مثل Workbook Statistics در Excel.
  Future<void> _openWorkbookStatsDialog() async {
    Map<String, dynamic> stats = const {};
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      stats = await compute(xlsxWorkbookStats, <String, dynamic>{
        'bytes': bytes.toList(),
      });
    } catch (_) {}
    if (!mounted) return;
    String num(String key) => DualDate.persianDigits('${(stats[key] as int?) ?? 0}');
    Widget statRow(String label, String value) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            Text(
              value,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      );
    }

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Workbook Statistics'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            statRow('Sheets', num('sheets')),
            statRow('Rows with data', num('rows')),
            statRow('Cells with data', num('cells')),
            statRow('Formulas', num('formulas')),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// نوار ابزار به سبک Microsoft Excel با سربرگ‌های انگلیسی.
  Widget _buildRibbon() {
    const tabs = [
      'HOME',
      'INSERT',
      'PAGE LAYOUT',
      'FORMULAS',
      'DATA',
      'REVIEW',
      'VIEW',
    ];
    return OfficeRibbon(
      accent: OfficeStyle.excel,
      tabs: tabs,
      selected: _tab,
      onSelect: (i) {
        setState(() => _tab = i);
        if (i == 5) _refreshProtection();
        if (i == 6) _refreshViewState();
      },
      groups: _ribbonTools(),
    );
  }

  List<OfficeGroup> _ribbonTools() {
    final off = _busy;
    switch (_tab) {
      case 0:
        return [
          OfficeGroup(
            caption: 'Clipboard',
            children: [
              OfficeBigButton(
                icon: Icons.copy_outlined,
                label: 'Copy',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _copySelected,
              ),
              OfficeBigButton(
                icon: Icons.cut_outlined,
                label: 'Cut',
                accent: OfficeStyle.excel,
                onPressed: off ? null : () => _copySelected(cut: true),
              ),
              OfficeBigButton(
                icon: Icons.paste_outlined,
                label: 'Paste',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _pasteClipboard,
              ),
              OfficeBigButton(
                icon: Icons.format_paint_outlined,
                label: 'Format Painter',
                accent: OfficeStyle.excel,
                active: _formatPainter,
                onPressed: off ? null : _startFormatPainter,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Styles',
            children: [
              OfficeBigButton(
                icon: Icons.palette_outlined,
                label: 'Cell Styles',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openStyleDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Alignment',
            children: [
              OfficeBigButton(
                icon: Icons.merge_type,
                label: 'Merge & Center',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openMergeDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Cells',
            children: [
              OfficeBigButton(
                icon: Icons.add,
                label: 'Insert Row',
                accent: OfficeStyle.excel,
                onPressed: off
                    ? null
                    : () => _runSheetOp(
                        (args) => compute(insertXlsxRow, args),
                        {'row': _row},
                        '',
                      ),
              ),
              OfficeBigButton(
                icon: Icons.delete_outline,
                label: 'Delete Row',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _deleteSelectedRow,
              ),
              OfficeBigButton(
                icon: Icons.add_box_outlined,
                label: 'Insert Column',
                accent: OfficeStyle.excel,
                onPressed: off
                    ? null
                    : () => _runSheetOp(
                        (args) => compute(insertXlsxColumn, args),
                        {'column': _column},
                        '',
                      ),
              ),
              OfficeBigButton(
                icon: Icons.delete_sweep_outlined,
                label: 'Delete Column',
                accent: OfficeStyle.excel,
                onPressed: off
                    ? null
                    : () => _runSheetOp(
                        (args) => compute(deleteXlsxColumn, args),
                        {'column': _column},
                        '',
                      ),
              ),
              OfficeBigButton(
                icon: Icons.swap_horiz,
                label: 'Column Width',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _changeColumnWidth,
              ),
              OfficeBigButton(
                icon: Icons.height,
                label: 'Row Height',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _changeRowHeight,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Sort & Filter',
            children: [
              OfficeBigButton(
                icon: Icons.sort_by_alpha,
                label: 'Sort A to Z',
                accent: OfficeStyle.excel,
                onPressed: off ? null : () => _openSortDialog(ascending: true),
              ),
              OfficeBigButton(
                icon: Icons.sort,
                label: 'Sort Z to A',
                accent: OfficeStyle.excel,
                onPressed: off ? null : () => _openSortDialog(ascending: false),
              ),
              OfficeBigButton(
                icon: Icons.filter_alt_outlined,
                label: 'Filter',
                accent: OfficeStyle.excel,
                active: _filterText.isNotEmpty,
                onPressed: off ? null : _openFilterDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Editing',
            children: [
              OfficeMenuButton<String>(
                tooltip: 'AutoSum',
                enabled: !off,
                face: OfficeButtonFace(
                  label: 'AutoSum',
                  icon: Icons.functions,
                  hasMenu: true,
                  accent: OfficeStyle.excel,
                  enabled: !off,
                ),
                onSelected: (fn) {
                  if (off) return;
                  if (fn == 'MORE') {
                    _openInsertFunctionDialog();
                  } else {
                    _openFormulaDialog(fn);
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'SUM', child: Text('Sum')),
                  PopupMenuItem(value: 'AVERAGE', child: Text('Average')),
                  PopupMenuItem(value: 'COUNT', child: Text('Count Numbers')),
                  PopupMenuItem(value: 'MAX', child: Text('Max')),
                  PopupMenuItem(value: 'MIN', child: Text('Min')),
                  PopupMenuDivider(),
                  PopupMenuItem(value: 'MORE', child: Text('More Functions…')),
                ],
              ),
              OfficeBigButton(
                icon: Icons.backspace_outlined,
                label: 'Clear',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _clearSelectedCell,
              ),
              OfficeBigButton(
                icon: Icons.find_replace,
                label: 'Replace',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openReplaceDialog,
              ),
              OfficeBigButton(
                icon: Icons.search,
                label: 'Find',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openFindDialog,
              ),
            ],
          ),
        ];
      case 1:
        return [
          OfficeGroup(
            caption: 'Sheets',
            children: [
              OfficeBigButton(
                icon: Icons.add_box_outlined,
                label: 'New Sheet',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openAddSheetDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Charts',
            children: [
              OfficeMenuButton<String>(
                tooltip: 'Chart',
                enabled: !off,
                face: OfficeButtonFace(
                  label: 'Chart',
                  icon: Icons.insert_chart_outlined,
                  hasMenu: true,
                  accent: OfficeStyle.excel,
                  enabled: !off,
                ),
                onSelected: (kind) {
                  if (off) return;
                  _openChartDialog(initialKind: kind);
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'bar', child: Text('Column')),
                  PopupMenuItem(value: 'line', child: Text('Line')),
                  PopupMenuItem(value: 'pie', child: Text('Pie')),
                ],
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Links',
            children: [
              OfficeBigButton(
                icon: Icons.link,
                label: 'Link',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openLinkDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Text',
            children: [
              OfficeBigButton(
                icon: Icons.text_fields,
                label: 'Text Box',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openTextBoxDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Symbols',
            children: [
              OfficeBigButton(
                icon: Icons.emoji_symbols,
                label: 'Symbol',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openSymbolDialog,
              ),
            ],
          ),
        ];
      case 2:
        return [
          OfficeGroup(
            caption: 'Page Setup',
            children: [
              OfficeBigButton(
                icon: Icons.print_outlined,
                label: 'Page Setup',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openPageSetupDialog,
              ),
              OfficeBigButton(
                icon: Icons.crop_free,
                label: 'Print Area',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openPrintAreaDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Right-to-Left',
            children: [
              OfficeBigButton(
                icon: Icons.format_textdirection_r_to_l,
                label: 'Sheet Right-to-Left',
                accent: OfficeStyle.excel,
                active: _rtl,
                onPressed: off ? null : () => _setSheetView(rtl: !_rtl),
              ),
            ],
          ),
        ];
      case 3:
        return [
          OfficeGroup(
            caption: 'Function Library',
            children: [
              OfficeBigButton(
                leading: const Text(
                  'fx',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    fontStyle: FontStyle.italic,
                    color: OfficeStyle.ink,
                  ),
                ),
                label: 'Insert Function',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openInsertFunctionDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Defined Names',
            children: [
              OfficeBigButton(
                icon: Icons.bookmark_add_outlined,
                label: 'Define Name',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openDefineNameDialog,
              ),
              OfficeBigButton(
                icon: Icons.bookmarks_outlined,
                label: 'Name Manager',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openNameManagerDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Formula Auditing',
            children: [
              OfficeBigButton(
                icon: Icons.visibility_outlined,
                label: 'Show Formulas',
                accent: OfficeStyle.excel,
                active: _showFormulas,
                onPressed: off
                    ? null
                    : () => setState(() => _showFormulas = !_showFormulas),
              ),
              OfficeBigButton(
                icon: Icons.remove_red_eye_outlined,
                label: 'Watch Window',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openWatchDialog,
              ),
              OfficeBigButton(
                icon: Icons.calculate_outlined,
                label: 'Calculate Sheet',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _calculateSheet,
              ),
            ],
          ),
        ];
      case 4:
        return [
          OfficeGroup(
            caption: 'Sort & Filter',
            children: [
              OfficeMenuButton<String>(
                tooltip: 'Sort',
                enabled: !off,
                face: OfficeButtonFace(
                  label: 'Sort',
                  icon: Icons.sort,
                  hasMenu: true,
                  accent: OfficeStyle.excel,
                  enabled: !off,
                ),
                onSelected: (value) {
                  if (off) return;
                  _openSortDialog(ascending: value != 'desc');
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'asc',
                    child: Text('Sort A to Z'),
                  ),
                  PopupMenuItem(
                    value: 'desc',
                    child: Text('Sort Z to A'),
                  ),
                ],
              ),
              OfficeBigButton(
                icon: Icons.filter_alt_outlined,
                label: 'Filter',
                accent: OfficeStyle.excel,
                active: _filterText.isNotEmpty,
                onPressed: off ? null : _openFilterDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Data Tools',
            children: [
              OfficeBigButton(
                icon: Icons.call_split,
                label: 'Text to Columns',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openTextToColumnsDialog,
              ),
              OfficeBigButton(
                icon: Icons.cleaning_services_outlined,
                label: 'Remove Duplicates',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openRemoveDuplicatesDialog,
              ),
            ],
          ),
        ];
      case 5:
        return [
          OfficeGroup(
            caption: 'Proofing',
            children: [
              OfficeBigButton(
                icon: Icons.query_stats,
                label: 'Workbook Statistics',
                accent: OfficeStyle.excel,
                onPressed: off ? null : _openWorkbookStatsDialog,
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Protect',
            children: [
              OfficeBigButton(
                icon: _sheetProtected ? Icons.lock : Icons.lock_open,
                label: _sheetProtected ? 'Unprotect Sheet' : 'Protect Sheet',
                accent: OfficeStyle.excel,
                active: _sheetProtected,
                onPressed: off || !_canEdit ? null : _toggleSheetProtection,
              ),
              OfficeBigButton(
                icon: _workbookProtected ? Icons.lock : Icons.lock_open,
                label: _workbookProtected
                    ? 'Unprotect Workbook'
                    : 'Protect Workbook',
                accent: OfficeStyle.excel,
                active: _workbookProtected,
                onPressed: off || !_canEdit
                    ? null
                    : _toggleWorkbookProtection,
              ),
            ],
          ),
        ];
      default:
        return [
          OfficeGroup(
            caption: 'Window',
            children: [
              OfficeMenuButton<String>(
                tooltip: 'Freeze Panes',
                enabled: !off,
                face: OfficeButtonFace(
                  label: 'Freeze Panes',
                  icon: Icons.push_pin_outlined,
                  hasMenu: true,
                  accent: OfficeStyle.excel,
                  enabled: !off,
                  active: _freezeRows > 0 || _freezeColumns > 0,
                ),
                onSelected: (value) {
                  if (off) return;
                  switch (value) {
                    case 'selection':
                      _setSheetView(freezeRows: _row, freezeColumns: _column);
                    case 'row':
                      _setSheetView(freezeRows: 1, freezeColumns: 0);
                    case 'column':
                      _setSheetView(freezeRows: 0, freezeColumns: 1);
                    case 'none':
                      _setSheetView(freezeRows: 0, freezeColumns: 0);
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'selection',
                    enabled: _row > 0 || _column > 0,
                    child: Text(
                      _row == 0 && _column == 0
                          ? 'Freeze Panes (select a cell below or right of A1 first)'
                          : 'Freeze Panes ($_row rows, $_column columns)',
                    ),
                  ),
                  CheckedPopupMenuItem(
                    value: 'row',
                    checked: _freezeRows == 1 && _freezeColumns == 0,
                    child: const Text('Freeze Top Row'),
                  ),
                  CheckedPopupMenuItem(
                    value: 'column',
                    checked: _freezeRows == 0 && _freezeColumns == 1,
                    child: const Text('Freeze First Column'),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'none',
                    enabled: _freezeRows > 0 || _freezeColumns > 0,
                    child: const Text('Unfreeze Panes'),
                  ),
                ],
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Show',
            children: [
              OfficeBigButton(
                icon: Icons.grid_on,
                label: 'Gridlines',
                accent: OfficeStyle.excel,
                active: _showGrid,
                onPressed:
                    off ? null : () => setState(() => _showGrid = !_showGrid),
              ),
              OfficeBigButton(
                icon: Icons.view_column_outlined,
                label: 'Headings',
                accent: OfficeStyle.excel,
                active: _showHeadings,
                onPressed: off
                    ? null
                    : () => setState(() => _showHeadings = !_showHeadings),
              ),
              OfficeBigButton(
                icon: Icons.text_snippet_outlined,
                label: 'Formula Bar',
                accent: OfficeStyle.excel,
                active: _showFormulaBar,
                onPressed: off
                    ? null
                    : () => setState(() => _showFormulaBar = !_showFormulaBar),
              ),
            ],
          ),
          OfficeGroup(
            caption: 'Zoom',
            children: [
              ValueListenableBuilder<double>(
                valueListenable: _zoom,
                builder: (context, zoom, _) => Row(
                  mainAxisSize: MainAxisSize.min,
            children: [
              OfficeBigButton(
                icon: Icons.fit_screen_outlined,
                label: '100%',
                accent: OfficeStyle.excel,
                onPressed: zoom == 1.0 ? null : () => _zoom.value = 1.0,
              ),
              OfficeBigButton(
                icon: Icons.zoom_out,
                label: 'Zoom Out',
                accent: OfficeStyle.excel,
                      onPressed: zoom <= _minGridZoom
                    ? null
                          : () => _zoom.value = (zoom - 0.1)
                              .clamp(_minGridZoom, _maxGridZoom)
                              .toDouble(),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                        '${(zoom * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: OfficeStyle.ink,
                  ),
                ),
              ),
              OfficeBigButton(
                icon: Icons.zoom_in,
                label: 'Zoom In',
                accent: OfficeStyle.excel,
                      onPressed: zoom >= _maxGridZoom
                    ? null
                          : () => _zoom.value = (zoom + 0.1)
                              .clamp(_minGridZoom, _maxGridZoom)
                              .toDouble(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ];
    }
  }

  Future<void> _openExternal() async {
    final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  /// ذخیرهٔ مقدار تازهٔ خانه که از تایپ مستقیم داخل جدول آمده است.
  Future<void> _editCell(
    int sheet,
    int row,
    int column,
    String value,
  ) {
    // Saves run one after another so fast typing never loses a cell.
    final next = _saveQueue.then(
      (_) => _saveCell(sheet, row, column, value),
    );
    _saveQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _saveQueue = Future<void>.value();

  String _cellName(int column, int row) {
    var name = '';
    var value = column;
    do {
      name = String.fromCharCode(65 + (value % 26)) + name;
      value = value ~/ 26 - 1;
    } while (value >= 0);
    return '$name${row + 1}';
  }

  Future<void> _saveCell(
    int sheet,
    int row,
    int column,
    String value,
  ) async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchXlsxCell, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': sheet,
        'row': row,
        'column': column,
        'value': value,
      });
      await _applyPatched(patched, '');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  /// بایت‌های تازه را در فایل موقت می‌نویسد و جای فایل اصلی می‌گذارد.
  Future<void> _applyPatched(List<int> patched, String message) async {
    final temp = File(
      '${Directory.systemTemp.path}/myarchive_edit_'
      '${DateTime.now().microsecondsSinceEpoch}.${_record.ext}',
    );
    await temp.writeAsBytes(patched, flush: true);
    final updated = await Services.files.replaceContent(
      fileId: _record.id,
      sourcePath: temp.path,
      originalName: _record.originalName,
    );
    try {
      await temp.delete();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _record = updated);
    // Like Excel, successful edits are silent; only real messages are shown.
    if (message.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// پاک کردن محتوای خانهٔ انتخاب‌شده.
  Future<void> _clearSelectedCell() async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchXlsxCell, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
        'column': _column,
        'value': '',
      });
      await _applyPatched(patched, '');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  /// حذف ردیف انتخاب‌شده و بالا آمدن ردیف‌های پایین‌تر.
  Future<void> _deleteSelectedRow() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete Row'),
        content: Text(
          'Delete row ${_row + 1}? Rows below will shift up.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final result = await compute(deleteXlsxRow, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'row': _row,
      });
      if (!mounted) return;
      if (result['ok'] != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'This sheet has formulas, merged cells or tables; '
              'deleting rows is not supported on it.',
            ),
          ),
        );
        return;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        '',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  Future<void> _replaceVersion() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final pickedFile = picked.first;
    if (pickedFile.path == null) return;
    final updated = await Services.files.replaceContent(
      fileId: _record.id,
      sourcePath: pickedFile.path!,
      originalName: pickedFile.name,
    );
    if (!mounted) return;
    setState(() => _record = updated);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('File replaced')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: _editing ? OfficeStyle.excel : null,
        foregroundColor: _editing ? Colors.white : null,
        title: Text(
          _record.originalName,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_canEdit && !_editing)
            IconButton(
              tooltip: 'Edit',
              onPressed: () => setState(() => _editing = true),
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
          if (_editing)
            IconButton(
              tooltip: 'Done',
              onPressed: () => setState(() => _editing = false),
              icon: const Icon(
                Icons.check_circle,
                size: 20,
                color: Colors.white,
              ),
            ),
          IconButton(
            tooltip: 'Replace File…',
            onPressed: _replaceVersion,
            icon: const Icon(Icons.sync, size: 20),
          ),
          IconButton(
            tooltip: 'Open in Another App',
            onPressed: _openExternal,
            icon: const Icon(Icons.open_in_new, size: 20),
          ),
          PopupMenuButton<String>(
            tooltip: 'More Options',
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (value) async {
              if (value == 'project') {
                await assignProjectToFile(context, _record);
              }
            },
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(
                value: 'project',
                child: Row(
                  children: [
                    Icon(Icons.drive_file_move_outline, size: 18),
                    SizedBox(width: 8),
                    Text('Move to Project…'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (_editing) _buildRibbon(),
            if (_filterText.isNotEmpty)
              Container(
                margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFE6F2EC),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFC7E0D2)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.filter_alt, size: 16, color: _excelGreen),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Filter: column ${_columnLabel(_filterColumn ?? _column)} contains "$_filterText"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() {
                        _filterColumn = null;
                        _filterText = '';
                      }),
                      child: const Text('Clear'),
                    ),
                  ],
                ),
              ),
            if (_textBox != null)
              Container(
                margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF8E1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE8D9A8)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.text_fields,
                      size: 16,
                      color: Color(0xFF8A6D1F),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _textBox!,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                    InkWell(
                      onTap: () => setState(() => _textBox = null),
                      child: const Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(Icons.close, size: 16),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                  child: XlsxViewer(
                    // Stable key: saving a cell must not rebuild the grid from
                    // scratch (that reset the selection, sheet and scroll).
                    key: ValueKey('xlsx-${_record.id}'),
                    record: _record,
                    height: null,
                  maxRows: 5000,
                  maxColumns: 100,
                  zoomNotifier: _zoom,
                  filterColumn: _filterColumn,
                  filterText: _filterText,
                                      findNotifier: _findRequest,
                    showFormulas: _showFormulas,
                    highlight: widget.highlight,
                    editing: _editing,
                    onEditCell: _editCell,
                    onSelect: (sheet, row, column) {
                      _sheet = sheet;
                      _row = row;
                      _column = column;
                      if (_tab == 5 && sheet != _protectionSheet) {
                        _refreshProtection();
                      }
                      if (_tab == 6 && sheet != _viewSheet) {
                        _refreshViewState();
                      }
                      if (_formatPainter && _clipStyle != null) {
                        final style = Map<String, dynamic>.from(_clipStyle!);
                        _formatPainter = false;
                        _saveCellStyle(style);
                      }
                    },
                    showGrid: _showGrid,
                    showHeadings: _showHeadings,
                    showFormulaBar: _showFormulaBar,
                    initialSheet: _sheet,
                    onAddSheet: _canEdit ? _addSheet : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// صفحهٔ تمام‌صفحهٔ Word، فقط‌خواندنی و مثل اکسل.
///
/// متن کامل سند را در یک صفحهٔ ساده نشان می‌دهد و دکمه‌های باز کردن در
/// برنامهٔ اصلی و جایگزینی نسخهٔ جدید را دارد.
class WordPreviewPage extends StatefulWidget {
  const WordPreviewPage({
    super.key,
    required this.record,
    this.highlight,
    this.startEditing = false,
  });

  final FileRecord record;
  final String? highlight;

  /// اگر درست باشد، سند مستقیم در حالت ویرایش باز می‌شود.
  final bool startEditing;

  @override
  State<WordPreviewPage> createState() => _WordPreviewPageState();
}

class _WordPreviewPageState extends State<WordPreviewPage> {
  late FileRecord _record = widget.record;
  List<Map<String, dynamic>>? _blocks;
  bool _editing = false;
  bool _saving = false;
  final Map<int, TextEditingController> _edits = {};
  final Map<int, Map<String, dynamic>> _styles = {};
  final Set<int> _deleted = {};
  final List<_NewParagraph> _newParagraphs = [];
  final List<_PendingInsert> _pendingInserts = [];
  int _nextNewId = 0;
  int? _activeIndex;
  int _tab = 0;
  double _zoom = 1.0;
  String _pageOrient = 'portrait';
  String _pageSize = 'A4';
  bool _pageDirty = false;

  bool get _canEdit => _record.ext == 'docx';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _disposeEdits();
    super.dispose();
  }

  void _disposeEdits() {
    for (final controller in _edits.values) {
      controller.dispose();
    }
    _edits.clear();
    for (final item in _newParagraphs) {
      item.controller.dispose();
    }
    _newParagraphs.clear();
    _pendingInserts.clear();
    _styles.clear();
    _deleted.clear();
    _activeIndex = null;
    _pageDirty = false;
  }

  /// خواندن بندها و جدول‌های سند از خود فایل.
  Future<void> _load() async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final blocks = await compute(
        parseDocxBlocks,
        <String, dynamic>{'bytes': bytes.toList()},
      );
      if (!mounted) return;
      setState(() => _blocks = blocks);
      if (widget.startEditing && !_editing) _startEditing();
    } catch (_) {
      if (!mounted) return;
      setState(() => _blocks = const []);
    }
  }

  Future<void> _openExternal() async {
    final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  Future<void> _replaceVersion() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final pickedFile = picked.first;
    if (pickedFile.path == null) return;
    final updated = await Services.files.replaceContent(
      fileId: _record.id,
      sourcePath: pickedFile.path!,
      originalName: pickedFile.name,
    );
    if (!mounted) return;
    setState(() => _record = updated);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
    );
  }

  void _startEditing() {
    _disposeEdits();
    for (final block in _blocks ?? const <Map<String, dynamic>>[]) {
      if (block['type'] == 'p') {
        _edits[block['index'] as int] = TextEditingController(
          text: block['text'] as String,
        );
      } else if (block['type'] == 'table') {
        _startTableCellEdits(block);
      }
    }
    final paragraph = _firstParagraph(_blocks ?? const []);
    _activeIndex = paragraph == null ? null : paragraph['index'] as int;
    setState(() => _editing = true);
  }

  Map<String, dynamic>? _firstParagraph(List<Map<String, dynamic>> blocks) {
    for (final block in blocks) {
      if (block['type'] == 'p') return block;
    }
    return null;
  }

  Map<String, dynamic>? _activeParagraph(List<Map<String, dynamic>> blocks) {
    for (final block in blocks) {
      if (block['type'] == 'p' && block['index'] == _activeIndex) return block;
    }
    return _firstParagraph(blocks);
  }

  /// برای هر خانهٔ جدول یک ویرایشگر متن می‌سازد (روی بند اول خانه).
  void _startTableCellEdits(Map<String, dynamic> block) {
    final rows = ((block['rows'] as List?) ?? const []).cast<List<String>>();
    final indexRows = ((block['indexes'] as List?) ?? const []);
    for (var r = 0; r < rows.length; r++) {
      if (r >= indexRows.length) continue;
      final indexRow = (indexRows[r] as List);
      for (var c = 0; c < rows[r].length; c++) {
        if (c >= indexRow.length) continue;
        final ids = (indexRow[c] as List).cast<int>();
        if (ids.isEmpty) continue;
        _edits[ids.first] = TextEditingController(
          text: c < rows[r].length ? rows[r][c] : '',
        );
      }
    }
  }

  Map<String, dynamic> _effectiveStyle(
    int index,
    Map<String, dynamic> block,
  ) {
    final saved = _styles[index];
    return <String, dynamic>{
      'level': saved?['level'] ?? (block['level'] as int? ?? 0),
      'bullet': saved?['bullet'] ?? (block['bullet'] as bool? ?? false),
      'align': saved?['align'] ?? (block['align'] as String? ?? 'start'),
      'bold': saved?['bold'] ?? (block['bold'] as bool? ?? false),
      'italic': saved?['italic'] ?? (block['italic'] as bool? ?? false),
      'underline':
          saved?['underline'] ?? (block['underline'] as bool? ?? false),
      'color': saved != null && saved.containsKey('color')
          ? saved['color']
          : block['color'],
      'size': saved != null && saved.containsKey('size')
          ? saved['size']
          : block['size'],
    };
  }

  void _updateStyle(
    int index,
    Map<String, dynamic> block, {
    int? level,
    bool? bullet,
    String? align,
    bool? bold,
    bool? italic,
    bool? underline,
    String? color,
    bool clearColor = false,
    num? size,
    bool clearSize = false,
  }) {
    final map = Map<String, dynamic>.from(_styles[index] ?? const {});
    if (level != null) map['level'] = level;
    if (bullet != null) map['bullet'] = bullet;
    if (align != null) map['align'] = align;
    if (bold != null) map['bold'] = bold;
    if (italic != null) map['italic'] = italic;
    if (underline != null) map['underline'] = underline;
    if (clearColor) {
      map['color'] = null;
    } else if (color != null) {
      map['color'] = color;
    }
    if (clearSize) {
      map['size'] = null;
    } else if (size != null) {
      map['size'] = size;
    }
    final original = <String, dynamic>{
      'level': block['level'] as int? ?? 0,
      'bullet': block['bullet'] as bool? ?? false,
      'align': block['align'] as String? ?? 'start',
      'bold': block['bold'] as bool? ?? false,
      'italic': block['italic'] as bool? ?? false,
      'underline': block['underline'] as bool? ?? false,
      'color': block['color'],
      'size': block['size'],
    };
    map.removeWhere((key, value) => original[key] == value);
    setState(() {
      if (map.isEmpty) {
        _styles.remove(index);
      } else {
        _styles[index] = map;
      }
    });
  }

  void _addNewParagraph(int after) {
    setState(() {
      _newParagraphs.add(_NewParagraph(after: after, id: _nextNewId++));
    });
  }

  void _removeNewParagraph(_NewParagraph item) {
    item.controller.dispose();
    setState(() => _newParagraphs.remove(item));
  }

  /// شمارهٔ آخرین بند سطح بالا؛ اگر سند با جدول تمام شود `-1`.
  int _lastParagraphIndex(List<Map<String, dynamic>> blocks) {
    if (blocks.isEmpty || blocks.last['type'] != 'p') return -1;
    return blocks.last['index'] as int;
  }

  TextAlign _textAlignOf(String align) {
    return switch (align) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'left' => TextAlign.left,
      'both' => TextAlign.justify,
      _ => TextAlign.start,
    };
  }

  void _cancelEditing() {
    _disposeEdits();
    setState(() => _editing = false);
  }

  Future<void> _saveEdits() async {
    final edits = <int, String>{};
    final styles = <int, Map<String, dynamic>>{};
    final deletes = <int>[];
    final inserts = <int, List<dynamic>>{};
    final append = <dynamic>[];
    final blocks = _blocks ?? const <Map<String, dynamic>>[];

    for (final block in blocks) {
      if (block['type'] == 'p') {
        final index = block['index'] as int;
        if (_deleted.contains(index)) {
          deletes.add(index);
          continue;
        }
        final controller = _edits[index];
        if (controller != null &&
            controller.text.trim() != (block['text'] as String).trim()) {
          edits[index] = controller.text.trim();
        }
        final style = _styles[index];
        if (style != null && style.isNotEmpty) styles[index] = style;
      } else if (block['type'] == 'table') {
        final rows =
            ((block['rows'] as List?) ?? const []).cast<List<String>>();
        final indexRows = ((block['indexes'] as List?) ?? const []);
        for (var r = 0; r < rows.length; r++) {
          if (r >= indexRows.length) continue;
          final indexRow = (indexRows[r] as List);
          for (var c = 0; c < rows[r].length; c++) {
            if (c >= indexRow.length) continue;
            final ids = (indexRow[c] as List).cast<int>();
            if (ids.isEmpty) continue;
            final controller = _edits[ids.first];
            if (controller == null) continue;
            if (controller.text.trim() != rows[r][c].trim()) {
              edits[ids.first] = controller.text.trim();
              for (final other in ids.skip(1)) {
                edits[other] = '';
              }
            }
          }
        }
      }
    }

    for (final item in _newParagraphs) {
      final text = item.controller.text.trim();
      if (text.isEmpty) continue;
      if (item.after < 0) {
        append.add(text);
      } else {
        inserts.putIfAbsent(item.after, () => <dynamic>[]).add(text);
      }
    }
    for (final item in _pendingInserts) {
      final Map<String, dynamic> value = item.type == 'table'
          ? <String, dynamic>{
              'type': 'table',
              'rows': item.rows,
              'columns': item.columns,
            }
          : <String, dynamic>{'type': 'break'};
      if (item.after < 0) {
        append.add(value);
      } else {
        inserts.putIfAbsent(item.after, () => <dynamic>[]).add(value);
      }
    }

    if (edits.isEmpty &&
        styles.isEmpty &&
        deletes.isEmpty &&
        inserts.isEmpty &&
        append.isEmpty &&
        !_pageDirty) {
      _cancelEditing();
      return;
    }
    setState(() => _saving = true);
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchDocx, <String, dynamic>{
        'bytes': bytes.toList(),
        'edits': edits,
        'styles': styles,
        'deletes': deletes,
        'inserts': inserts,
        'append': append,
        'page': _pageDirty
            ? <String, dynamic>{'orient': _pageOrient, 'size': _pageSize}
            : null,
      });
      final temp = File(
        '${Directory.systemTemp.path}/myarchive_edit_'
        '${DateTime.now().microsecondsSinceEpoch}.${_record.ext}',
      );
      await temp.writeAsBytes(patched, flush: true);
      final updated = await Services.files.replaceContent(
        fileId: _record.id,
        sourcePath: temp.path,
        originalName: _record.originalName,
      );
      try {
        await temp.delete();
      } catch (_) {}
      if (!mounted) return;
      _disposeEdits();
      setState(() {
        _record = updated;
        _editing = false;
        _saving = false;
      });
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تغییرات ذخیره شد')));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ذخیره نشد')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _blocks;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: _editing ? OfficeStyle.word : null,
        foregroundColor: _editing ? Colors.white : null,
        title: Text(
          _record.originalName,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_canEdit && !_editing && !_saving)
            IconButton(
              tooltip: 'حالت ویرایش',
              onPressed: _startEditing,
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
          if (_editing && !_saving) ...[
            IconButton(
              tooltip: 'ذخیره',
              onPressed: _saveEdits,
              icon: const Icon(
                Icons.check_circle,
                size: 20,
                color: Colors.white,
              ),
            ),
            IconButton(
              tooltip: 'انصراف',
              onPressed: _cancelEditing,
              icon: const Icon(Icons.close, size: 20),
            ),
          ],
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          if (!_editing) ...[
            IconButton(
              tooltip: 'جایگزینی با نسخهٔ جدید',
              onPressed: _replaceVersion,
              icon: const Icon(Icons.sync, size: 20),
            ),
            IconButton(
              tooltip: 'باز کردن در برنامهٔ اصلی',
              onPressed: _openExternal,
              icon: const Icon(Icons.open_in_new, size: 20),
            ),
          ],
          PopupMenuButton<String>(
            tooltip: 'گزینه‌های بیشتر',
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (value) async {
              if (value == 'project') {
                await assignProjectToFile(context, _record);
              }
            },
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(
                value: 'project',
                child: Row(
                  children: [
                    Icon(Icons.drive_file_move_outline, size: 18),
                    SizedBox(width: 8),
                    Text('انتقال به پروژه…'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(_zoom),
          ),
          child: _editing
              ? _buildEditor(context, blocks ?? const [])
              : _buildPaper(context, blocks),
        ),
      ),
    );
  }

  /// نمایش سند به شکل یک برگهٔ کاغذ: تیتر، بند، گلوله و جدول.
  Widget _buildPaper(
    BuildContext context,
    List<Map<String, dynamic>>? blocks,
  ) {
    if (blocks == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (blocks.isEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: WordTextView(
          record: _record,
          maxHeight: 100000,
          highlight: widget.highlight,
        ),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 24),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFEDEBE5)),
          boxShadow: AppTheme.cardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final block in blocks)
              if (block['type'] == 'table')
                _tableView(context, block)
              else
                _paragraphView(context, block),
          ],
        ),
      ),
    );
  }

  Widget _buildEditor(
    BuildContext context,
    List<Map<String, dynamic>> blocks,
  ) {
    return Column(
      children: [
        _buildRibbon(blocks),
        Expanded(child: _buildEditorList(blocks)),
      ],
    );
  }

  /// نوار ابزار به سبک Microsoft Word با سربرگ‌های انگلیسی.
  Widget _buildRibbon(List<Map<String, dynamic>> blocks) {
    const tabs = ['HOME', 'INSERT', 'LAYOUT', 'REVIEW', 'VIEW'];
    return OfficeRibbon(
      accent: OfficeStyle.word,
      tabs: tabs,
      selected: _tab,
      onSelect: (i) => setState(() => _tab = i),
      groups: _ribbonTools(blocks),
    );
  }

  List<OfficeGroup> _ribbonTools(List<Map<String, dynamic>> blocks) {
    final block = _activeParagraph(blocks);
    switch (_tab) {
      case 0:
        return _homeTools(block);
      case 1:
        return _insertTools(block);
      case 2:
        return _layoutTools();
      case 3:
        return _reviewTools();
      default:
        return _viewTools();
    }
  }

  List<OfficeGroup> _homeTools(Map<String, dynamic>? block) {
    if (block == null) {
      return [
        OfficeGroup(
          caption: 'Paragraph',
          children: [
            OfficeBigButton(
              icon: Icons.add,
              label: 'New Paragraph',
              accent: OfficeStyle.word,
              onPressed: () => _addNewParagraph(-1),
            ),
          ],
        ),
      ];
    }
    final index = block['index'] as int;
    final style = _effectiveStyle(index, block);
    final level = style['level'] as int;
    final bullet = style['bullet'] as bool;
    final align = style['align'] as String;
    const colors = <String>[
      '1E2B24',
      'C0392B',
      'D4A017',
      '1F7A4D',
      '217346',
      '2F6FCC',
      '7030A0',
      '7F8C8D',
    ];
    const sizes = <int>[10, 11, 12, 13, 14, 16, 18, 22, 26];
    final currentSize =
        style['size'] is num ? (style['size'] as num).round() : null;
    final alignIcon = switch (align) {
      'center' => Icons.format_align_center,
      'left' => Icons.format_align_left,
      'both' => Icons.format_align_justify,
      _ => Icons.format_align_right,
    };
    return [
      OfficeGroup(
        caption: 'Font',
        children: [
          OfficeLetterButton(
            letter: 'B',
            tooltip: 'Bold',
            accent: OfficeStyle.word,
            active: style['bold'] == true,
            onPressed: () =>
                _updateStyle(index, block, bold: style['bold'] != true),
          ),
          OfficeLetterButton(
            letter: 'I',
            tooltip: 'Italic',
            accent: OfficeStyle.word,
            italic: true,
            active: style['italic'] == true,
            onPressed: () =>
                _updateStyle(index, block, italic: style['italic'] != true),
          ),
          OfficeLetterButton(
            letter: 'U',
            tooltip: 'Underline',
            accent: OfficeStyle.word,
            underline: true,
            active: style['underline'] == true,
            onPressed: () => _updateStyle(index, block,
                underline: style['underline'] != true),
          ),
          OfficeMenuButton<String>(
            tooltip: 'Text Color',
            face: OfficeButtonFace(
              label: 'Text Color',
              hasMenu: true,
              active: style['color'] != null,
              accent: OfficeStyle.word,
              leading: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'A',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1,
                      color: OfficeStyle.ink,
                    ),
                  ),
                  Container(
                    width: 16,
                    height: 3,
                    color: _hexColor(style['color']) ?? OfficeStyle.ink,
                  ),
                ],
              ),
            ),
            onSelected: (value) {
              if (value.isEmpty) {
                _updateStyle(index, block, clearColor: true);
              } else {
                _updateStyle(index, block, color: value);
              }
            },
            itemBuilder: (menuContext) => [
              const PopupMenuItem<String>(value: '', child: Text('Default')),
              for (final hex in colors)
                PopupMenuItem<String>(
                  value: hex,
                  child: Row(
                    children: [
                      Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: _hexColor(hex),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(_colorName(hex)),
                    ],
                  ),
                ),
            ],
          ),
          OfficeMenuButton<int>(
            tooltip: 'Font Size',
            face: OfficeButtonFace(
              label: 'Font Size',
              hasMenu: true,
              active: currentSize != null,
              accent: OfficeStyle.word,
              leading: Text(
                currentSize == null ? '11' : '$currentSize',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  height: 1,
                  color: OfficeStyle.ink,
                ),
              ),
            ),
            onSelected: (value) {
              if (value == 0) {
                _updateStyle(index, block, clearSize: true);
              } else {
                _updateStyle(index, block, size: value);
              }
            },
            itemBuilder: (menuContext) => [
              const PopupMenuItem<int>(value: 0, child: Text('Default')),
              for (final size in sizes)
                PopupMenuItem<int>(value: size, child: Text('$size')),
            ],
          ),
        ],
      ),
      OfficeGroup(
        caption: 'Styles',
        children: [
          for (final item in const [
            (0, 'Normal'),
            (1, 'Heading 1'),
            (2, 'Heading 2'),
            (3, 'Heading 3'),
          ])
            OfficeBigButton(
              label: item.$2,
              accent: OfficeStyle.word,
              active: level == item.$1,
              leading: Text(
                'Aa',
                style: TextStyle(
                  fontSize: item.$1 == 0 ? 14 : 16,
                  fontWeight: item.$1 == 0 ? FontWeight.w400 : FontWeight.w800,
                  height: 1,
                  color: level == item.$1 ? OfficeStyle.word : OfficeStyle.ink,
                ),
              ),
              onPressed: () => _updateStyle(index, block, level: item.$1),
            ),
        ],
      ),
      OfficeGroup(
        caption: 'Paragraph',
        children: [
          OfficeBigButton(
            icon: Icons.format_list_bulleted,
            label: 'Bullets',
            accent: OfficeStyle.word,
            active: bullet,
            onPressed: () => _updateStyle(index, block, bullet: !bullet),
          ),
          OfficeMenuButton<String>(
            tooltip: 'Alignment',
            face: OfficeButtonFace(
              label: 'Alignment',
              icon: alignIcon,
              hasMenu: true,
              active: align != 'start',
              accent: OfficeStyle.word,
            ),
            onSelected: (value) => _updateStyle(index, block, align: value),
            itemBuilder: (menuContext) => [
              for (final item in const [
                ('start', 'Default', Icons.format_align_right),
                ('right', 'Align Right', Icons.format_align_right),
                ('center', 'Center', Icons.format_align_center),
                ('left', 'Align Left', Icons.format_align_left),
                ('both', 'Justify', Icons.format_align_justify),
              ])
                PopupMenuItem<String>(
                  value: item.$1,
                  child: Row(
                    children: [
                      Icon(item.$3, size: 17),
                      const SizedBox(width: 8),
                      Text(item.$2),
                    ],
                  ),
                ),
            ],
          ),
          OfficeBigButton(
            icon: Icons.add,
            label: 'New Paragraph',
            accent: OfficeStyle.word,
            onPressed: () => _addNewParagraph(index),
          ),
          OfficeBigButton(
            icon: Icons.delete_outline,
            label: 'Delete',
            accent: OfficeStyle.word,
            onPressed: () => setState(() => _deleted.add(index)),
          ),
        ],
      ),
      OfficeGroup(
        caption: 'Editing',
        children: [
          OfficeBigButton(
            icon: Icons.find_replace,
            label: 'Replace',
            accent: OfficeStyle.word,
            onPressed: _openReplaceDialog,
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _insertTools(Map<String, dynamic>? block) {
    final after = block == null ? -1 : block['index'] as int;
    return [
      OfficeGroup(
        caption: 'Table',
        children: [
          OfficeBigButton(
            icon: Icons.table_chart_outlined,
            label: 'Table',
            accent: OfficeStyle.word,
            onPressed: () => _addTableDialog(after),
          ),
        ],
      ),
      OfficeGroup(
        caption: 'Pages',
        children: [
          OfficeBigButton(
            icon: Icons.insert_page_break,
            label: 'Page Break',
            accent: OfficeStyle.word,
            onPressed: () => setState(() {
              _pendingInserts.add(
                _PendingInsert(after: after, id: _nextNewId++, type: 'break'),
              );
            }),
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _layoutTools() {
    return [
      OfficeGroup(
        caption: 'Page Setup',
        children: [
          OfficeMenuButton<String>(
            tooltip: 'Orientation',
            face: OfficeButtonFace(
              label: 'Orientation',
              icon: _pageOrient == 'portrait'
                  ? Icons.stay_current_portrait
                  : Icons.stay_current_landscape,
              hasMenu: true,
              accent: OfficeStyle.word,
            ),
            onSelected: (value) => setState(() {
              _pageOrient = value;
              _pageDirty = true;
            }),
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(value: 'portrait', child: Text('Portrait')),
              PopupMenuItem<String>(
                value: 'landscape',
                child: Text('Landscape'),
              ),
            ],
          ),
          OfficeMenuButton<String>(
            tooltip: 'Size',
            face: const OfficeButtonFace(
              label: 'Size',
              icon: Icons.crop_portrait,
              hasMenu: true,
              accent: OfficeStyle.word,
            ),
            onSelected: (value) => setState(() {
              _pageSize = value;
              _pageDirty = true;
            }),
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(value: 'A4', child: Text('A4')),
              PopupMenuItem<String>(value: 'A5', child: Text('A5')),
              PopupMenuItem<String>(value: 'Letter', child: Text('Letter')),
            ],
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _reviewTools() {
    return [
      OfficeGroup(
        caption: 'Proofing',
        children: [
          OfficeBigButton(
            icon: Icons.text_fields,
            label: 'Word Count',
            accent: OfficeStyle.word,
            onPressed: _showWordCount,
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _viewTools() {
    return [
      OfficeGroup(
        caption: 'Zoom',
        children: [
          OfficeBigButton(
            icon: Icons.zoom_out,
            label: 'Zoom Out',
            accent: OfficeStyle.word,
            onPressed: _zoom <= 0.7
                ? null
                : () => setState(
                    () => _zoom = (_zoom - 0.1).clamp(0.7, 1.6).toDouble(),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              '${(_zoom * 100).round()}%',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: OfficeStyle.ink,
              ),
            ),
          ),
          OfficeBigButton(
            icon: Icons.zoom_in,
            label: 'Zoom In',
            accent: OfficeStyle.word,
            onPressed: _zoom >= 1.6
                ? null
                : () => setState(
                    () => _zoom = (_zoom + 0.1).clamp(0.7, 1.6).toDouble(),
                  ),
          ),
        ],
      ),
    ];
  }

  Widget _buildEditorList(List<Map<String, dynamic>> blocks) {
    final children = <Widget>[const SizedBox(height: 8)];
    for (final block in blocks) {
      if (block['type'] == 'table') {
        children.add(_editableTableView(block));
        continue;
      }
      final index = block['index'] as int;
      if (!_deleted.contains(index)) {
        children.add(_editableParagraph(block, index));
      }
      for (final item in _newParagraphs.where((item) => item.after == index)) {
        children.add(_newParagraphEditor(item));
      }
      for (final item in _pendingInserts.where((item) => item.after == index)) {
        children.add(_pendingInsertCard(item));
      }
    }
    for (final item in _newParagraphs.where((item) => item.after < 0)) {
      children.add(_newParagraphEditor(item));
    }
    for (final item in _pendingInserts.where((item) => item.after < 0)) {
      children.add(_pendingInsertCard(item));
    }
    final lastIndex = _lastParagraphIndex(blocks);
    children.add(
      Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 12),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: () => _addNewParagraph(lastIndex),
            icon: const Icon(Icons.add, size: 17),
            label: const Text(
              'افزودن بند در پایان',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ),
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 28),
      children: children,
    );
  }

  Widget _pendingInsertCard(_PendingInsert item) {
    final label = item.type == 'table'
        ? 'جدول تازه ${DualDate.persianDigits('${item.rows}×${item.columns}')}'
        : 'شکست صفحه';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFDFBF4),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE6D3A8)),
      ),
      child: Row(
        children: [
          Icon(
            item.type == 'table'
                ? Icons.table_chart_outlined
                : Icons.horizontal_rule,
            size: 16,
            color: AppTheme.gold,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Color(0xFF4A3714),
              ),
            ),
          ),
          _toolButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف',
            onPressed: () => setState(() => _pendingInserts.remove(item)),
          ),
        ],
      ),
    );
  }

  Future<void> _addTableDialog(int after) async {
    final rowsController = TextEditingController(text: '3');
    final columnsController = TextEditingController(text: '3');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('جدول تازه'),
        content: Row(
          children: [
            Expanded(
              child: TextField(
                controller: rowsController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'ردیف'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: columnsController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'ستون'),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('افزودن'),
          ),
        ],
      ),
    );
    final rows =
        int.tryParse(DualDate.persianDigits(rowsController.text.trim())) ?? 0;
    final columns =
        int.tryParse(DualDate.persianDigits(columnsController.text.trim())) ??
            0;
    rowsController.dispose();
    columnsController.dispose();
    if (confirmed != true) return;
    if (rows < 1 || columns < 1) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعداد ردیف و ستون را درست وارد کنید')),
      );
      return;
    }
    setState(() {
      _pendingInserts.add(
        _PendingInsert(
          after: after,
          id: _nextNewId++,
          type: 'table',
          rows: rows.clamp(1, 50),
          columns: columns.clamp(1, 20),
        ),
      );
    });
  }

  Future<void> _openReplaceDialog() async {
    final findController = TextEditingController();
    final replaceController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('جستجو و جایگزینی'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: findController,
              decoration: const InputDecoration(labelText: 'پیدا کردن'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: replaceController,
              decoration: const InputDecoration(labelText: 'جایگزین با'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('جایگزینی همه'),
          ),
        ],
      ),
    );
    final find = findController.text;
    final replace = replaceController.text;
    findController.dispose();
    replaceController.dispose();
    if (confirmed != true || find.isEmpty) return;
    var count = 0;
    for (final controller in _edits.values) {
      count += find.allMatches(controller.text).length;
      controller.text = controller.text.replaceAll(find, replace);
    }
    for (final item in _newParagraphs) {
      count += find.allMatches(item.controller.text).length;
      item.controller.text = item.controller.text.replaceAll(find, replace);
    }
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count == 0
              ? 'متنی پیدا نشد'
              : '${DualDate.persianDigits('$count')} مورد جایگزین شد',
        ),
      ),
    );
  }

  void _showWordCount() {
    var count = 0;
    void add(String text) {
      count += text
          .trim()
          .split(RegExp(r'\s+'))
          .where((word) => word.isNotEmpty)
          .length;
    }

    for (final controller in _edits.values) {
      add(controller.text);
    }
    for (final item in _newParagraphs) {
      add(item.controller.text);
    }
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تعداد کلمات'),
        content: Text('${DualDate.persianDigits('$count')} کلمه'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('باشه'),
          ),
        ],
      ),
    );
  }

  Widget _editableParagraph(Map<String, dynamic> block, int index) {
    final controller = _edits[index];
    if (controller == null) return const SizedBox.shrink();
    final style = _effectiveStyle(index, block);
    final level = style['level'] as int;
    final align = style['align'] as String;
    final active = _activeIndex == index;
    final baseStyle = _paragraphStyle(<String, dynamic>{'level': level});
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: Color(0xFFE3E8E5)),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      decoration: BoxDecoration(
        color: active ? const Color(0xFFFDFBF4) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: active ? const Color(0xFFD9B96A) : const Color(0xFFE3E8E5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            minLines: 1,
            maxLines: null,
            textInputAction: TextInputAction.newline,
            textAlign: _textAlignOf(align),
            onTap: () {
              if (_activeIndex != index) setState(() => _activeIndex = index);
            },
            style: baseStyle.copyWith(
              fontWeight: style['bold'] == true
                  ? FontWeight.w800
                  : baseStyle.fontWeight,
              fontStyle:
                  style['italic'] == true ? FontStyle.italic : FontStyle.normal,
              decoration: style['underline'] == true
                  ? TextDecoration.underline
                  : TextDecoration.none,
              color: _hexColor(style['color']) ?? baseStyle.color,
              fontSize: style['size'] is num && (style['size'] as num) > 0
                  ? (style['size'] as num).toDouble()
                  : baseStyle.fontSize,
            ),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: const Color(0xFFFAFBF9),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: border,
              enabledBorder: border,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (active)
                const Padding(
                  padding: EdgeInsetsDirectional.only(end: 6),
                  child: Text(
                    'بند انتخاب‌شده',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.gold,
                    ),
                  ),
                ),
              const Spacer(),
              _toolButton(
                icon: Icons.add,
                tooltip: 'افزودن بند زیرین',
                onPressed: () => _addNewParagraph(index),
              ),
              const SizedBox(width: 4),
              _toolButton(
                icon: Icons.delete_outline,
                tooltip: 'حذف بند',
                onPressed: () => setState(() => _deleted.add(index)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _toolButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool active = false,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? AppTheme.goldSoft : const Color(0xFFF3F6F4),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              icon,
              size: 17,
              color: active ? AppTheme.gold : const Color(0xFF44544B),
            ),
          ),
        ),
      ),
    );
  }

  Widget _newParagraphEditor(_NewParagraph item) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: Color(0xFFE3E8E5)),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFDFBF4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE6D3A8)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: item.controller,
              autofocus: true,
              minLines: 1,
              maxLines: null,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(fontSize: 13.5, height: 1.8),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'متن بند تازه',
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: border,
                enabledBorder: border,
              ),
            ),
          ),
          const SizedBox(width: 6),
          _toolButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف بند تازه',
            onPressed: () => _removeNewParagraph(item),
          ),
        ],
      ),
    );
  }

  Widget _editableTableView(Map<String, dynamic> block) {
    final rows = ((block['rows'] as List?) ?? const []).cast<List<String>>();
    final indexRows = ((block['indexes'] as List?) ?? const []);
    if (rows.isEmpty) return const SizedBox.shrink();
    final columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    if (columns == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const FixedColumnWidth(170),
          border: TableBorder.all(color: const Color(0xFFD8DEE3)),
          children: [
            for (var r = 0; r < rows.length; r++)
              TableRow(
                decoration: BoxDecoration(
                  color: r == 0 ? const Color(0xFFE6F2EC) : Colors.white,
                ),
                children: [
                  for (var c = 0; c < columns; c++)
                    Padding(
                      padding: const EdgeInsets.all(4),
                      child: _editableCell(rows, indexRows, r, c),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _editableCell(
    List<List<String>> rows,
    List<dynamic> indexRows,
    int r,
    int c,
  ) {
    final text = c < rows[r].length ? rows[r][c] : '';
    final ids = r < indexRows.length && c < (indexRows[r] as List).length
        ? ((indexRows[r] as List)[c] as List).cast<int>()
        : const <int>[];
    final controller = ids.isEmpty ? null : _edits[ids.first];
    if (controller == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Text(text, style: const TextStyle(fontSize: 12.5)),
      );
    }
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: const BorderSide(color: Color(0xFFE3E8E5)),
    );
    return TextField(
      controller: controller,
      minLines: 1,
      maxLines: null,
      textInputAction: TextInputAction.newline,
      style: TextStyle(
        fontSize: 12.5,
        height: 1.6,
        fontWeight: r == 0 ? FontWeight.w700 : FontWeight.w400,
        color: r == 0 ? AppTheme.primary : AppTheme.ink,
      ),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 8,
          vertical: 8,
        ),
        border: border,
        enabledBorder: border,
      ),
    );
  }

  TextStyle _paragraphStyle(Map<String, dynamic> block) {
    final level = (block['level'] as int?) ?? 0;
    switch (level) {
      case 1:
        return const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w800,
          height: 1.5,
          color: AppTheme.primary,
        );
      case 2:
        return const TextStyle(
          fontSize: 16.5,
          fontWeight: FontWeight.w800,
          height: 1.5,
          color: AppTheme.ink,
        );
      case 3:
        return const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          height: 1.6,
          color: AppTheme.ink,
        );
      default:
        return const TextStyle(
            fontSize: 13.5, height: 1.95, color: AppTheme.ink);
    }
  }

  TextAlign _paragraphAlign(Map<String, dynamic> block) {
    return switch (block['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'left' => TextAlign.left,
      'both' => TextAlign.justify,
      _ => TextAlign.start,
    };
  }

  Widget _paragraphView(BuildContext context, Map<String, dynamic> block) {
    final text = block['text'] as String? ?? '';
    final level = (block['level'] as int?) ?? 0;
    final bullet = (block['bullet'] as bool?) ?? false;
    final style = _paragraphStyle(block);
    final align = _paragraphAlign(block);

    final content = widget.highlight == null || widget.highlight!.trim().isEmpty
        ? Text(text, textAlign: align, style: style)
        : Text.rich(
            highlightedTextSpan(
              text: text,
              query: widget.highlight,
              style: style,
            ),
          );

    if (bullet) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 7, left: 8),
              child: Text(
                '•',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.gold,
                  height: 1,
                ),
              ),
            ),
            Expanded(child: content),
          ],
        ),
      );
    }

    final top = level == 1
        ? 10.0
        : level == 2
            ? 8.0
            : level == 3
                ? 6.0
                : 2.0;
    final bottom = level == 1
        ? 4.0
        : level == 2
            ? 3.0
            : level == 3
                ? 2.0
                : 4.0;
    return Padding(
      padding: EdgeInsets.only(top: top, bottom: bottom),
      child: content,
    );
  }

  Widget _tableView(BuildContext context, Map<String, dynamic> block) {
    final rows = ((block['rows'] as List?) ?? const []).cast<List<String>>();
    if (rows.isEmpty) return const SizedBox.shrink();
    final columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    if (columns == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: const Color(0xFFD8DEE3)),
          children: [
            for (var r = 0; r < rows.length; r++)
              TableRow(
                decoration: BoxDecoration(
                  color: r == 0 ? const Color(0xFFE6F2EC) : Colors.white,
                ),
                children: [
                  for (var c = 0; c < columns; c++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(
                          c < rows[r].length ? rows[r][c] : '',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.6,
                            fontWeight:
                                r == 0 ? FontWeight.w700 : FontWeight.w400,
                            color: r == 0 ? AppTheme.primary : AppTheme.ink,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// نمایش سادهٔ متن سند Word (پاراگراف‌به‌پاراگراف) از متن استخراج‌شده.
class WordTextView extends StatelessWidget {
  const WordTextView({
    super.key,
    required this.record,
    this.maxHeight = 280,
    this.highlight,
  });

  final FileRecord record;
  final double maxHeight;
  final String? highlight;

  @override
  Widget build(BuildContext context) {
    final text = record.extractedText.trim();
    if (text.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 22),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFEDEBE5)),
        ),
        child: Text(
          'متن این سند استخراج نشد. برای مشاهده، در Word باز کنید.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }

    final paragraphs = text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .take(120)
        .toList();

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDEBE5)),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final paragraph in paragraphs)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text.rich(
                  highlightedTextSpan(
                    text: paragraph,
                    query: highlight,
                    style: const TextStyle(fontSize: 12.5, height: 1.9),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// یک درج تازه (جدول یا شکست صفحه) در ویرایشگر Word.
class _PendingInsert {
  _PendingInsert({
    required this.after,
    required this.id,
    this.type = 'table',
    this.rows = 2,
    this.columns = 2,
  });

  final int after;
  final int id;
  final String type;
  final int rows;
  final int columns;
}

String _plainNumber(double value) {
  return value
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'\.?0+$'), '');
}

/// نقاش نمودار ساده (ستونی، خطی یا دایره‌ای) برای تب INSERT.
class _ChartPainter extends CustomPainter {
  _ChartPainter(this.kind, this.values);

  final String kind;
  final List<double> values;
  static const _colors = [
    Color(0xFF217346),
    Color(0xFFD4A017),
    Color(0xFF2F6FCC),
    Color(0xFFC0392B),
    Color(0xFF7030A0),
    Color(0xFF128C7E),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    if (kind == 'pie') {
      final total = values.fold<double>(0, (a, b) => a + b);
      if (total <= 0) return;
      final radius = math.min(size.width, size.height) / 2 - 8;
      if (radius <= 0) return;
      final rect = Rect.fromCircle(
        center: Offset(size.width / 2, size.height / 2),
        radius: radius,
      );
      var start = -math.pi / 2;
      for (var i = 0; i < values.length; i++) {
        final sweep = values[i] / total * 2 * math.pi;
        canvas.drawArc(
          rect,
          start,
          sweep,
          true,
          Paint()..color = _colors[i % _colors.length],
        );
        start += sweep;
      }
      return;
    }
    const padding = 14.0;
    final maxValue = values.reduce(math.max);
    final chartHeight = size.height - padding * 2;
    final slot = (size.width - padding * 2) / values.length;
    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final ratio = maxValue == 0 ? 0.0 : values[i] / maxValue;
      final x = padding + slot * (i + 0.5);
      final y = padding + chartHeight * (1 - ratio);
      points.add(Offset(x, y));
      if (kind == 'line') continue;
      final barWidth = slot * 0.55;
      final rect = Rect.fromLTWH(
        x - barWidth / 2,
        y,
        barWidth,
        padding + chartHeight - y,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()..color = _colors[i % _colors.length],
      );
    }
    if (kind == 'line') {
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (final point in points.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = _excelGreen
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
      for (final point in points) {
        canvas.drawCircle(point, 4, Paint()..color = _excelGreen);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ChartPainter oldDelegate) =>
      oldDelegate.kind != kind ||
      oldDelegate.values.length != values.length ||
      oldDelegate.values != values;
}

Color? _hexColor(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(value)) {
    return null;
  }
  return Color(int.parse('FF$value', radix: 16));
}

String _colorName(String hex) {
  return switch (hex) {
    '1E2B24' => 'مشکی',
    'C0392B' => 'قرمز',
    'D4A017' => 'طلایی',
    '1F7A4D' => 'سبز',
    '217346' => 'سبز اکسل',
    '2F6FCC' => 'آبی',
    '7030A0' => 'بنفش',
    _ => 'خاکستری',
  };
}

/// یک بند تازه در ویرایشگر Word (پیش از ذخیره).
class _NewParagraph {
  _NewParagraph({required this.after, required this.id});

  /// شمارهٔ بندی که بند تازه بعدش می‌آید؛ `-1` یعنی پایان سند.
  final int after;
  final int id;
  final TextEditingController controller = TextEditingController();
}

/// خواندن مستقیم یک فایل اکسل از مسیر (برای استفادهٔ آینده در ویرایشگر).
Future<List<List<String>>> readSheetRows(
  String absolutePath, {
  int maxRows = 100,
}) async {
  final bytes = await File(absolutePath).readAsBytes();
  final parsed = await compute(parseXlsxTables, <String, dynamic>{
    'bytes': bytes.toList(),
    'maxRows': maxRows,
    'maxColumns': 25,
  });
  if (parsed.isEmpty) return const [];
  return (parsed.first['rows'] as List).cast<List<String>>();
}
