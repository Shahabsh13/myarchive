import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../data/models/file_record.dart';
import '../../services/xlsx_reader.dart';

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
const int _minGridColumns = 12;
const int _minGridRows = 60;

/// Smallest and largest grid zoom (pinch or the VIEW tab buttons).
const double kMinGridZoom = 0.5;
const double kMaxGridZoom = 2.0;
const double _minGridZoom = kMinGridZoom;
const double _maxGridZoom = kMaxGridZoom;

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

Color? _hexColor(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(value)) {
    return null;
  }
  return Color(int.parse('FF$value', radix: 16));
}
