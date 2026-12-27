import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/file_record.dart';
import '../../services/formula_engine.dart';
import '../../services/xlsx_reader.dart';
import '../../services/xlsx_writer.dart';
import '../widgets/file_actions.dart';
import '../widgets/office_ribbon.dart';
import 'excel_grid.dart';

const Color _excelGreen = Color(0xFF217346);
const double _minGridZoom = kMinGridZoom;
const double _maxGridZoom = kMaxGridZoom;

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
  Map<String, dynamic>? _clipStyle;
  bool _clipCut = false;
  bool _formatPainter = false;
  String? _textBox;

  /// Copied block: its range, sheet, cell inputs and styles.
  CellRange? _clipRange;
  int _clipSheet = 0;
  List<List<String>>? _clipInputs;
  List<List<Map<String, dynamic>?>>? _clipStyles;

  /// The grid's in-memory workbook and selection.
  final XlsxGridController _grid = XlsxGridController();
  CellRange _range = const CellRange.cell(0, 0);

  /// Bumped when the file changed in a way the grid must re-read (formats,
  /// structure); cell edits stay in memory and do not bump it.
  int _dataVersion = 0;

  /// Cell changes waiting for the debounced save.
  final List<CellChange> _pendingChanges = [];
  Timer? _saveTimer;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _saveTimer?.cancel();
    _grid.commitEditing();
    _flushEdits();
    _zoom.dispose();
    _findRequest.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Saving: edits change the in-memory workbook at once; the file is written
  // shortly after, in one batch, through a serial queue so nothing is lost.
  // -------------------------------------------------------------------------

  void _queueChanges(List<CellChange> changes) {
    _pendingChanges.addAll(changes);
    _saveTimer?.cancel();
    if (_disposed) {
      _flushEdits();
      return;
    }
    _saveTimer = Timer(const Duration(milliseconds: 700), _flushEdits);
  }

  /// Starts writing every pending cell change now.
  void _flushEdits() {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (_pendingChanges.isEmpty) return;
    final bySheet = <int, List<CellChange>>{};
    for (final change in _pendingChanges) {
      bySheet.putIfAbsent(change.sheet, () => []).add(change);
    }
    _pendingChanges.clear();
    bySheet.forEach((sheet, changes) {
      _enqueue(() => _writeBatch(sheet, changes));
    });
  }

  /// Runs file jobs one after another.
  Future<void> _enqueue(Future<void> Function() job) {
    final next = _saveQueue.then((_) => job());
    _saveQueue = next.catchError((Object _) {});
    return next;
  }

  /// Waits until every edit is on disk (before reading the file).
  Future<void> _settle() async {
    _grid.commitEditing();
    _flushEdits();
    await _saveQueue;
  }

  Future<void> _writeBatch(int sheet, List<CellChange> changes) async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchXlsxCells, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': sheet,
        'cells': [for (final change in changes) change.toPatch()],
      });
      await _applyPatched(patched, '', reload: false);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  /// A quiet file operation (column width, row height) that the grid has
  /// already shown; queued so it never races cell saves.
  void _patchQuiet(
    ComputeCallback<Map<String, dynamic>, Map<String, dynamic>> operation,
    Map<String, dynamic> extra,
  ) {
    _enqueue(() async {
      try {
        final file = await Services.store.absolute(_record.storedPath);
        final bytes = await file.readAsBytes();
        final result = await compute(operation, <String, dynamic>{'bytes': bytes.toList(), ...extra});
        if (result['ok'] != true) return;
        await _applyPatched((result['bytes'] as List).cast<int>(), '', reload: false);
      } catch (_) {}
    });
  }

  /// The selection, trimmed to the used area when it is huge (whole
  /// columns or rows), so operations stay fast.
  CellRange _limitedRange([CellRange? range]) {
    final r = range ?? _range;
    if (r.cellCount <= 5000) return r;
    final model = _grid.sheetModel;
    final usedRows = model?.usedRows ?? 1;
    final usedColumns = model?.usedColumns ?? 1;
    var bottom = math.min(r.bottom, math.max(r.top, usedRows - 1));
    final right = math.min(r.right, math.max(r.left, usedColumns - 1));
    while ((bottom - r.top + 1) * (right - r.left + 1) > 20000 && bottom > r.top) {
      bottom = r.top + ((bottom - r.top) ~/ 2);
    }
    return CellRange(r.top, r.left, bottom, right);
  }

  /// Applies formats to many cells in one pass, then re-reads the file.
  Future<void> _applyStyles(List<(int, int, Map<String, dynamic>)> cells) async {
    if (cells.isEmpty) return;
    try {
      await _settle();
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchXlsxCells, <String, dynamic>{
        'bytes': bytes.toList(),
        'sheet': _sheet,
        'cells': [
          for (final (row, column, style) in cells)
            {'row': row, 'column': column, 'mode': 'style', 'style': style},
        ],
      });
      await _applyPatched(patched, '');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn\'t save changes')));
    }
  }

  /// AutoSum like Excel: under a selected block, after a selected row, or
  /// a guessed range above/left of the active cell for you to confirm.
  void _autoSum(String fn) {
    final model = _grid.sheetModel;
    if (model == null) {
      _openFormulaDialog(fn);
      return;
    }
    final r = _range;
    if (!r.isSingle && r.rowCount > 1) {
      _grid.setCells({
        for (var c = r.left; c <= r.right; c++)
          (r.bottom + 1, c): '=$fn(${CellRange(r.top, c, r.bottom, c).name})',
      });
      _grid.select(CellRange(r.bottom + 1, r.left, r.bottom + 1, r.right));
      return;
    }
    if (!r.isSingle) {
      _grid.setCells({(r.top, r.right + 1): '=$fn(${r.name})'});
      _grid.select(CellRange.cell(r.top, r.right + 1));
      return;
    }
    bool numeric(int row, int column) => parseNumber(model.value(row, column)) != null;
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
    if (guess == null) {
      _openFormulaDialog(fn);
      return;
    }
    _grid.beginEdit('=$fn(${guess.name})');
  }

  /// ساختن برگهٔ تازه با دکمهٔ «+» پایین جدول؛ نام خودکار مثل Sheet1.
  Future<void> _addSheet() async {
    if (_busy || !_canEdit) return;
    setState(() => _busy = true);
    try {
      await _settle();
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
      _grid.showSheet(index);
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
      await _settle();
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
      await _settle();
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
            title: Text('Format Cells (${_range.isSingle ? _cellName(_column, _row) : _range.name})'),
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

  /// Applies a format to every selected cell.
  Future<void> _saveCellStyle(Map<String, dynamic> style) async {
    final r = _limitedRange();
    await _applyStyles([
      for (var row = r.top; row <= r.bottom; row++)
        for (var column = r.left; column <= r.right; column++) (row, column, style),
    ]);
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
      initial: formatNumber(
        _grid.sheetModel?.colWidths[_column] ??
            _grid.sheetModel?.defaultColWidth ??
            8.43,
      ),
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
      initial: formatNumber(
        _grid.sheetModel?.rowHeights[_row] ??
            _grid.sheetModel?.defaultRowHeight ??
            15,
      ),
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
    if (!_range.isSingle) {
      await _runSheetOp(
        (args) => compute(mergeXlsxCells, args),
        {'range': _range.name},
        '',
      );
      return;
    }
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
  static List<(String, String)> get _formulaHelp => [
        for (final entry in formulaFunctions.entries) (entry.key, entry.value),
      ];

  /// Argument names for functions the dialog builds generically.
  static const Map<String, List<String>> _genericArgs = {
    'VLOOKUP': ['Lookup_value', 'Table_array', 'Col_index_num', 'Range_lookup (FALSE = exact)'],
    'HLOOKUP': ['Lookup_value', 'Table_array', 'Row_index_num', 'Range_lookup (FALSE = exact)'],
    'XLOOKUP': ['Lookup_value', 'Lookup_array', 'Return_array', 'If_not_found'],
    'INDEX': ['Array', 'Row_num', 'Column_num'],
    'MATCH': ['Lookup_value', 'Lookup_array', 'Match_type (0 = exact)'],
    'LEFT': ['Text', 'Num_chars'],
    'RIGHT': ['Text', 'Num_chars'],
    'MID': ['Text', 'Start_num', 'Num_chars'],
    'TEXT': ['Value', 'Format_text (e.g. "#,##0.00")'],
    'SUBSTITUTE': ['Text', 'Old_text', 'New_text'],
    'AND': ['Logical1', 'Logical2'],
    'OR': ['Logical1', 'Logical2'],
    'NOT': ['Logical'],
    'IFS': ['Logical_test1', 'Value_if_true1', 'Logical_test2', 'Value_if_true2'],
    'ROUNDUP': ['Number', 'Num_digits'],
    'ROUNDDOWN': ['Number', 'Num_digits'],
    'AVERAGEIF': ['Range', 'Criteria (e.g. ">5")', 'Average_range'],
    'COUNTIFS': ['Criteria_range1', 'Criteria1', 'Criteria_range2', 'Criteria2'],
    'SUMIFS': ['Sum_range', 'Criteria_range1', 'Criteria1', 'Criteria_range2', 'Criteria2'],
    'SUMPRODUCT': ['Array1', 'Array2'],
    'COUNTBLANK': ['Range'],
    'DATE': ['Year', 'Month', 'Day'],
    'YEAR': ['Serial_number'],
    'MONTH': ['Serial_number'],
    'DAY': ['Serial_number'],
    'VALUE': ['Text'],
    'ISBLANK': ['Value'],
    'ISNUMBER': ['Value'],
    'ISTEXT': ['Value'],
    'ISERROR': ['Value'],
  };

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
    if (const {'TODAY', 'NOW', 'PI', 'NA'}.contains(fn)) {
      await _saveCell(_sheet, _row, _column, '=$fn()');
      return;
    }
    final columnName = _columnLabel(_column);
    final range = !_range.isSingle
        ? _range.name
        : (_row > 0
            ? '$columnName' '1:$columnName$_row'
            : '$columnName' '1:${columnName}5');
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
        final generic = _genericArgs[fn];
        if (generic != null) {
          labels = generic;
          defaults = [
            for (var i = 0; i < generic.length; i++)
              i == 0 ? (generic.first.contains('range') || generic.first.contains('Array') ? range : 'A1') : '',
          ];
        } else {
          labels = ['Number1'];
          defaults = [range];
        }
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
        if (_genericArgs.containsKey(fn)) {
          // Arguments are typed as Excel expects them; drop empty trailing ones.
          final args = [...values];
          while (args.isNotEmpty && args.last.isEmpty) {
            args.removeLast();
          }
          formula = '=$fn(${args.join(',')})';
        } else {
          formula = '=$fn(${values[0]})';
        }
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

  /// Copies (or cuts) the selected block: values, formulas and formats.
  Future<void> _copySelected({bool cut = false}) async {
    final model = _grid.sheetModel;
    if (model == null) return;
    final r = _limitedRange();
    final inputs = [
      for (var row = r.top; row <= r.bottom; row++)
        [for (var column = r.left; column <= r.right; column++) model.input(row, column)],
    ];
    final styles = [
      for (var row = r.top; row <= r.bottom; row++)
        [for (var column = r.left; column <= r.right; column++) model.style(row, column)],
    ];
    // Plain text on the system clipboard too (tab-separated, like Excel).
    final text = [
      for (var row = r.top; row <= r.bottom; row++)
        [for (var column = r.left; column <= r.right; column++) model.value(row, column)].join('\t'),
    ].join('\n');
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    setState(() {
      _clipRange = r;
      _clipSheet = _sheet;
      _clipInputs = inputs;
      _clipStyles = styles;
      _clipStyle = model.style(_row, _column);
      _clipCut = cut;
      _formatPainter = false;
    });
  }

  /// Pastes the copied block at the active cell; relative references in
  /// formulas move with it, like Excel.
  Future<void> _pasteClipboard() async {
    final source = _clipRange;
    final inputs = _clipInputs;
    if (source == null || inputs == null || !_grid.isReady) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Copy a cell first')),
      );
      return;
    }
    final dr = _row - source.top;
    final dc = _column - source.left;
    final target = CellRange(_row, _column, _row + source.rowCount - 1, _column + source.columnCount - 1);
    final cut = _clipCut;
    if (cut) {
      final clear = <(int, int), String>{};
      for (var row = source.top; row <= source.bottom; row++) {
        for (var column = source.left; column <= source.right; column++) {
          if (_clipSheet == _sheet && target.contains(row, column)) continue;
          clear[(row, column)] = '';
        }
      }
      if (clear.isNotEmpty) _grid.setCells(clear, sheet: _clipSheet);
    }
    final values = <(int, int), String>{};
    for (var i = 0; i < inputs.length; i++) {
      for (var j = 0; j < inputs[i].length; j++) {
        var value = inputs[i][j];
        if (!cut && value.trimLeft().startsWith('=')) value = shiftFormula(value, dr, dc);
        values[(_row + i, _column + j)] = value;
      }
    }
    _grid.setCells(values);
    _grid.select(target);
    final styles = _clipStyles;
    if (styles != null) {
      await _applyStyles([
        for (var i = 0; i < styles.length; i++)
          for (var j = 0; j < styles[i].length; j++)
            if (styles[i][j] != null && styles[i][j]!.isNotEmpty)
              (_row + i, _column + j, Map<String, dynamic>.from(styles[i][j]!)),
      ]);
    }
    if (!mounted) return;
    setState(() {
      if (cut) {
        _clipRange = null;
        _clipInputs = null;
        _clipStyles = null;
        _clipStyle = null;
      }
      _clipCut = false;
    });
  }

  Future<void> _startFormatPainter() async {
    try {
      await _settle();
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
      await _settle();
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
    final controller = TextEditingController(
      text: _range.isSingle ? 'A1:B5' : _range.name,
    );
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
      await _settle();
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
    final defaultRange = _range.isSingle
        ? 'A1:${_columnLabel(_column)}${_row + 1}'
        : _range.name;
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
      await _settle();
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
        await _settle();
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
    final rangeController = TextEditingController(text: _range.name);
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
      await _settle();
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
      await _settle();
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
              await _settle();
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
    final book = _grid.workbook;
    if (book != null) {
      // Recalculate in memory, then store the new cached results.
      final changes = book.recalculateAll();
      _queueChanges(changes);
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(changes.isEmpty
            ? 'All formulas are up to date'
            : '${changes.length} formulas recalculated'),
      ));
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _settle();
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
      await _settle();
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
      await _settle();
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
      await _settle();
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
                    _autoSum(fn);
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
    await _settle();
      final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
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
    if (_grid.isReady) {
      // Through the in-memory workbook: shows at once and recalculates.
      _grid.setCells({(row, column): value}, sheet: sheet);
      return;
    }
    try {
      await _settle();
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
  Future<void> _applyPatched(
    List<int> patched,
    String message, {
    bool reload = true,
  }) async {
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
    setState(() {
      _record = updated;
      if (reload) _dataVersion++;
    });
    // Like Excel, successful edits are silent; only real messages are shown.
    if (message.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Clears the contents of the selected cells (formats stay, like Excel).
  Future<void> _clearSelectedCell() async {
    final model = _grid.sheetModel;
    if (model == null) return;
    final r = _limitedRange();
    final inputs = <(int, int), String>{};
    for (var row = r.top; row <= r.bottom; row++) {
      for (var column = r.left; column <= r.right; column++) {
        if (model.input(row, column).isNotEmpty) inputs[(row, column)] = '';
      }
    }
    if (inputs.isNotEmpty) _grid.setCells(inputs);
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
      await _settle();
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
    setState(() {
      _record = updated;
      _dataVersion++;
    });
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
              onPressed: () {
                _grid.commitEditing();
                _flushEdits();
                setState(() => _editing = false);
              },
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
                    controller: _grid,
                    dataVersion: _dataVersion,
                    onCellsChanged: _queueChanges,
                    onResizeColumn: (sheet, column, width) => _patchQuiet(
                      setXlsxColumnWidth,
                      {'sheet': sheet, 'column': column, 'width': width},
                    ),
                    onResizeRow: (sheet, row, height) => _patchQuiet(
                      setXlsxRowHeight,
                      {'sheet': sheet, 'row': row, 'height': height},
                    ),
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
                    },
                    onSelectRange: (sheet, range) {
                      _range = range;
                      _sheet = sheet;
                      _row = _grid.activeRow;
                      _column = _grid.activeColumn;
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
