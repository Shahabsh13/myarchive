import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/file_record.dart';
import '../../services/docx_reader.dart';
import '../../services/xlsx_reader.dart';
import '../../services/xlsx_writer.dart';
import 'file_actions.dart';

const Color _excelGreen = Color(0xFF217346);
const Color _gridLine = Color(0xFFD8DEE3);
const Color _headerBg = Color(0xFFE6F2EC);
const double _cellWidth = 118;
const double _cellHeight = 34;
const double _indexWidth = 40;
const double _headerHeight = 30;

/// نمایشگر سبک اکسل داخل برنامه، شبیه خود اکسل.
///
/// فقط‌خواندنی و بدون پکیج سنگین: همان خوانندهٔ XLSX که برای استخراج متن
/// استفاده می‌شود، اینجا سلول‌ها را با حروف ستون، شمارهٔ ردیف، خطوط شبکه،
/// خانهٔ انتخاب‌شده با کادر سبز و نوار برگه‌ها نشان می‌دهد.
class XlsxViewer extends StatefulWidget {
  const XlsxViewer({
    super.key,
    required this.record,
    this.maxRows = 500,
    this.maxColumns = 40,
    this.height = 300,
    this.highlight,
    this.editing = false,
    this.onEditCell,
    this.onSelect,
    this.showGrid = true,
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

  /// عبارتی که از جستجو آمده و باید در سلول‌ها هایلایت شود.
  final String? highlight;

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
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _bodyScroll.addListener(_syncFromBody);
    _headerScroll.addListener(_syncFromHeader);
    _load();
  }

  @override
  void dispose() {
    _headerScroll.dispose();
    _bodyScroll.dispose();
    _rowScroll.dispose();
    super.dispose();
  }

  void _syncFromBody() {
    if (_syncing || !_headerScroll.hasClients) return;
    _syncing = true;
    _headerScroll.jumpTo(_bodyScroll.offset);
    _syncing = false;
  }

  void _syncFromHeader() {
    if (_syncing || !_bodyScroll.hasClients) return;
    _syncing = true;
    _bodyScroll.jumpTo(_headerScroll.offset);
    _syncing = false;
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
      if (!mounted) return;
      setState(() => _sheets = sheets);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'خواندن فایل ممکن نشد');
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
      content = _placeholder(context, 'شیتی در این فایل نبود');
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
    if (columns == 0) columns = 1;
    var rowCount = rows.length;
    if (rowCount == 0) rowCount = 1;
    final selRow = _selectedRow.clamp(0, rowCount - 1);
    final selCol = _selectedColumn.clamp(0, columns - 1);
    final cellRef =
        '${_columnName(selCol)}${DualDate.persianDigits('${selRow + 1}')}';
    final cellValue = selRow < rows.length && selCol < rows[selRow].length
        ? rows[selRow][selCol]
        : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // نوار نام خانه.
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
                child: Text(
                  cellValue.trim().isEmpty ? '—' : cellValue.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.rtl,
                  style: const TextStyle(fontSize: 12.5),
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
            child: Column(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: _indexWidth,
                      height: _headerHeight,
                      decoration: const BoxDecoration(
                        color: _headerBg,
                        border: Border(
                          right: BorderSide(color: _gridLine),
                          bottom: BorderSide(color: _gridLine),
                        ),
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.table_chart_outlined,
                        size: 14,
                        color: _excelGreen,
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        controller: _headerScroll,
                        child: Row(
                          children: [
                            for (var c = 0; c < columns; c++)
                              _columnHeader(c, c == selCol),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: _rowScroll,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Column(
                          children: [
                            for (var r = 0; r < rowCount; r++)
                              _rowNumber(r, r == selRow),
                          ],
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            controller: _bodyScroll,
                            child: Column(
                              children: [
                                for (var r = 0; r < rowCount; r++)
                                  Row(
                                    children: [
                                      for (var c = 0; c < columns; c++)
                                        _cell(
                                          rows,
                                          r,
                                          c,
                                          sheet: safeSheet,
                                          selected: r == selRow && c == selCol,
                                        ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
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
                                      'شیت ${i + 1}',
                                  i == safeSheet,
                                  () {
                                    setState(() {
                                      _selectedSheet = i;
                                      _selectedRow = 0;
                                      _selectedColumn = 0;
                                    });
                                    widget.onSelect?.call(i, 0, 0);
                                    if (_bodyScroll.hasClients) {
                                      _bodyScroll.jumpTo(0);
                                    }
                                    if (_headerScroll.hasClients) {
                                      _headerScroll.jumpTo(0);
                                    }
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text(
                          total > rows.length
                              ? 'نمایش ${DualDate.persianDigits('${rows.length}')} ردیف از ${DualDate.persianDigits('$total')}'
                              : '${DualDate.persianDigits('${rows.length}')} ردیف',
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
        width: _cellWidth,
        height: _headerHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _excelGreen : _headerBg,
          border: const Border(
            left: BorderSide(color: _gridLine),
            bottom: BorderSide(color: _gridLine),
          ),
        ),
        child: Text(
          _columnName(column),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : _excelGreen,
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
        width: _indexWidth,
        height: _cellHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _excelGreen : _headerBg,
          border: const Border(
            right: BorderSide(color: _gridLine),
            bottom: BorderSide(color: _gridLine),
          ),
        ),
        child: Text(
          DualDate.persianDigits('${row + 1}'),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : _excelGreen,
          ),
        ),
      ),
    );
  }

  Widget _cell(
    List<List<String>> rows,
    int row,
    int column, {
    required int sheet,
    required bool selected,
  }) {
    final value =
        row < rows.length && column < rows[row].length ? rows[row][column] : '';
    final trimmed = value.trim();
    final matched = textMatchesQuery(trimmed, widget.highlight);
    final isNumber = double.tryParse(
          DualDate.persianDigits(trimmed).replaceAll(',', ''),
        ) !=
        null;
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedRow = row;
          _selectedColumn = column;
        });
        widget.onSelect?.call(sheet, row, column);
        if (widget.editing) {
          widget.onEditCell?.call(sheet, row, column, value);
        }
      },
      child: Container(
        width: _cellWidth,
        height: _cellHeight,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: isNumber
            ? AlignmentDirectional.centerStart
            : AlignmentDirectional.centerEnd,
        decoration: BoxDecoration(
          color: matched
              ? const Color(0xFFFFE58A)
              : (selected ? _excelGreen.withValues(alpha: 0.06) : Colors.white),
          border: Border(
            left: BorderSide(
              color: widget.showGrid ? _gridLine : Colors.transparent,
            ),
            bottom: BorderSide(
              color: widget.showGrid ? _gridLine : Colors.transparent,
            ),
            top: selected
                ? const BorderSide(color: _excelGreen, width: 2)
                : BorderSide.none,
            right: selected
                ? const BorderSide(color: _excelGreen, width: 2)
                : BorderSide.none,
          ),
        ),
        child: Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            color: selected ? _excelGreen : const Color(0xFF1E2B24),
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
  double _zoom = 1.0;
  bool _showGrid = true;
  bool _frozen = false;
  bool _rtl = false;
  bool _busy = false;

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
      ).showSnackBar(const SnackBar(content: Text('انجام نشد')));
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _failureText(Map<String, dynamic> result) {
    switch (result['reason']) {
      case 'complex':
        return 'این برگه فرمول، خانهٔ ادغام‌شده یا جدول دارد؛ '
            'این کار را در اکسل انجام دهید.';
      case 'name':
        return 'نام خالی است یا برگه‌ای با همین نام هست.';
      case 'overlap':
        return 'این محدوده با خانه‌های ادغام‌شدهٔ دیگر هم‌پوشانی دارد.';
      case 'range':
        return 'محدوده را درست وارد کنید (مثل A1:B2).';
      default:
        if (result['count'] == 0) return 'متنی پیدا نشد';
        return 'انجام نشد';
    }
  }

  Future<void> _openStyleDialog() async {
    Map<String, dynamic> current = const {
      'bold': false,
      'italic': false,
      'color': null,
      'fill': null,
      'align': null,
      'percent': false,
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
    var percent = current['percent'] == true;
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
                    color: active
                        ? AppTheme.primary
                        : const Color(0xFFF3F6F4),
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
                      color: active ? AppTheme.primary : const Color(0xFFDDE3DE),
                      width: active ? 2.5 : 1,
                    ),
                  ),
                ),
              ),
            );
          }

          return AlertDialog(
            title: Text('قالب خانه ${_cellName(_column, _row)}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    children: [
                      chip('بولد', bold, () {
                        setDialogState(() => bold = !bold);
                      }),
                      chip('ایتالیک', italic, () {
                        setDialogState(() => italic = !italic);
                      }),
                      chip('درصد', percent, () {
                        setDialogState(() => percent = !percent);
                      }),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    children: [
                      chip('راست', align == 'right', () {
                        setDialogState(() => align = align == 'right' ? '' : 'right');
                      }),
                      chip('وسط', align == 'center', () {
                        setDialogState(() => align = align == 'center' ? '' : 'center');
                      }),
                      chip('چپ', align == 'left', () {
                        setDialogState(() => align = align == 'left' ? '' : 'left');
                      }),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('رنگ متن', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (final hex in colors)
                        swatch(hex, color == hex, () {
                          setDialogState(() => color = color == hex ? null : hex);
                        }),
                    ],
                  ),
                  const Text('رنگ زمینه', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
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
                child: const Text('انصراف'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('ذخیره'),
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
      'percent': percent,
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
      await _applyPatched(patched, 'قالب خانه ذخیره شد');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ذخیره نشد')));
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
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('ذخیره'),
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
      title: 'پهنای ستون ${_columnLabel(_column)}',
      label: 'پهنا (عدد)',
      initial: '12',
      onConfirm: (text) {
        final width = double.tryParse(DualDate.persianDigits(text));
        if (width == null) return;
        _runSheetOp(
          (args) => compute(setXlsxColumnWidth, args),
          {'column': _column, 'width': width},
          'پهنای ستون ذخیره شد',
        );
      },
    );
  }

  void _changeRowHeight() {
    _openNumberDialog(
      title: 'ارتفاع ردیف ${DualDate.persianDigits('${_row + 1}')}',
      label: 'ارتفاع (نقطه)',
      initial: '20',
      onConfirm: (text) {
        final height = double.tryParse(DualDate.persianDigits(text));
        if (height == null) return;
        _runSheetOp(
          (args) => compute(setXlsxRowHeight, args),
          {'row': _row, 'height': height},
          'ارتفاع ردیف ذخیره شد',
        );
      },
    );
  }

  Future<void> _openAddSheetDialog() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('برگهٔ تازه'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'نام برگه'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('ساختن'),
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
      'برگه ساخته شد',
    );
  }

  Future<void> _openMergeDialog() async {
    final defaultRange =
        '${_columnLabel(_column)}${_row + 1}:${_columnLabel(_column + 1)}${_row + 1}';
    final controller = TextEditingController(text: defaultRange);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ادغام خانه‌ها'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'محدوده (مثل A1:B2)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('ادغام'),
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
      'خانه‌ها ادغام شدند',
    );
  }

  Future<void> _openAutoSumDialog() async {
    final columnName = _columnLabel(_column);
    final defaultRange = _row > 0
        ? '$columnName${DualDate.persianDigits('1')}:$columnName${DualDate.persianDigits('$_row')}'
        : '$columnName${DualDate.persianDigits('1')}:$columnName${DualDate.persianDigits('5')}';
    final controller = TextEditingController(text: defaultRange);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('جمع خودکار'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: 'محدوده برای SUM',
            helperText: 'مقدار در خانهٔ ${_cellName(_column, _row)} گذاشته می‌شود',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('بگذار'),
          ),
        ],
      ),
    );
    final range = DualDate.persianDigits(controller.text.trim()).toUpperCase();
    controller.dispose();
    if (confirmed != true || range.isEmpty) return;
    await _saveCell(_sheet, _row, _column, '=SUM($range)');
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
    await _runSheetOp(
      (args) => compute(replaceXlsxText, args),
      {'find': find, 'replace': replace},
      'جایگزینی انجام شد',
    );
  }

  Future<void> _setSheetView({bool? freezeTop, bool? rtl}) async {
    final nextFreeze = freezeTop ?? _frozen;
    final nextRtl = rtl ?? _rtl;
    final ok = await _runSheetOp(
      (args) => compute(setXlsxSheetView, args),
      {'freezeTop': nextFreeze, 'rtl': nextRtl},
      'تنظیم نمایش ذخیره شد',
    );
    if (ok && mounted) {
      setState(() {
        _frozen = nextFreeze;
        _rtl = nextRtl;
      });
    }
  }

  Widget _xTool({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool active = false,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: OutlinedButton.icon(
        onPressed: _busy ? null : onPressed,
        icon: Icon(icon, size: 15),
        label: Text(label, style: const TextStyle(fontSize: 11.5)),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(0, 32),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          side: BorderSide(
            color: active ? AppTheme.primary : const Color(0xFFDDE3DE),
          ),
          backgroundColor: active ? const Color(0xFFE6F2EC) : null,
          foregroundColor: const Color(0xFF31453B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
          ),
        ),
      ),
    );
  }

  Widget _xIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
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
              color: const Color(0xFFF3F6F4),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, size: 17, color: const Color(0xFF44544B)),
          ),
        ),
      ),
    );
  }

  Widget _buildRibbon() {
    const tabs = [
      'خانه',
      'درج',
      'چیدمان صفحه',
      'فرمول‌ها',
      'بازبینی',
      'نمایش',
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE8E6DF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++)
                  GestureDetector(
                    onTap: () => setState(() => _tab = i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        color:
                            _tab == i ? AppTheme.goldSoft : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(
                        tabs[i],
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _tab == i
                              ? const Color(0xFF4A3714)
                              : const Color(0xFF5D6B63),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            color: const Color(0xFFF7F8F6),
            alignment: AlignmentDirectional.centerStart,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(children: _ribbonTools()),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _ribbonTools() {
    switch (_tab) {
      case 0:
        return [
          _xTool(
            icon: Icons.palette_outlined,
            label: 'قالب خانه',
            onPressed: _openStyleDialog,
          ),
          _xTool(
            icon: Icons.backspace_outlined,
            label: 'پاک کردن خانه',
            onPressed: _clearSelectedCell,
          ),
          _xTool(
            icon: Icons.add,
            label: 'درج ردیف',
            onPressed: () => _runSheetOp(
              (args) => compute(insertXlsxRow, args),
              {'row': _row},
              'ردیف درج شد',
            ),
          ),
          _xTool(
            icon: Icons.delete_outline,
            label: 'حذف ردیف',
            onPressed: _deleteSelectedRow,
          ),
          _xTool(
            icon: Icons.view_column_outlined,
            label: 'درج ستون',
            onPressed: () => _runSheetOp(
              (args) => compute(insertXlsxColumn, args),
              {'column': _column},
              'ستون درج شد',
            ),
          ),
          _xTool(
            icon: Icons.delete_sweep_outlined,
            label: 'حذف ستون',
            onPressed: () => _runSheetOp(
              (args) => compute(deleteXlsxColumn, args),
              {'column': _column},
              'ستون حذف شد',
            ),
          ),
          _xTool(
            icon: Icons.swap_horiz,
            label: 'پهنای ستون',
            onPressed: _changeColumnWidth,
          ),
          _xTool(
            icon: Icons.height,
            label: 'ارتفاع ردیف',
            onPressed: _changeRowHeight,
          ),
        ];
      case 1:
        return [
          _xTool(
            icon: Icons.add_box_outlined,
            label: 'برگهٔ تازه',
            onPressed: _openAddSheetDialog,
          ),
          _xTool(
            icon: Icons.functions,
            label: 'جمع خودکار',
            onPressed: _openAutoSumDialog,
          ),
        ];
      case 2:
        return [
          _xTool(
            icon: Icons.merge_type,
            label: 'ادغام خانه‌ها',
            onPressed: _openMergeDialog,
          ),
          _xTool(
            icon: Icons.push_pin_outlined,
            label: 'ثابت کردن سرستون',
            active: _frozen,
            onPressed: () => _setSheetView(freezeTop: !_frozen),
          ),
          _xTool(
            icon: Icons.format_textdirection_r_to_l,
            label: 'راست‌چین برگه',
            active: _rtl,
            onPressed: () => _setSheetView(rtl: !_rtl),
          ),
        ];
      case 3:
        return [
          _xTool(
            icon: Icons.functions,
            label: 'جمع خودکار (SUM)',
            onPressed: _openAutoSumDialog,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'فرمول را می‌توانید در ویرایش خانه هم بنویسید، مثل =SUM(A1:A5)',
              style: TextStyle(fontSize: 11, color: Color(0xFF5D6B63)),
            ),
          ),
        ];
      case 4:
        return [
          _xTool(
            icon: Icons.find_replace,
            label: 'جستجو و جایگزینی',
            onPressed: _openReplaceDialog,
          ),
        ];
      default:
        return [
          _xIcon(
            icon: Icons.zoom_out,
            tooltip: 'کوچک‌تر',
            onPressed: _zoom <= 0.7
                ? null
                : () => setState(() => _zoom =
                    (_zoom - 0.1).clamp(0.7, 1.6).toDouble()),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '${(_zoom * 100).round()}٪',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF44544B),
              ),
            ),
          ),
          _xIcon(
            icon: Icons.zoom_in,
            tooltip: 'بزرگ‌تر',
            onPressed: _zoom >= 1.6
                ? null
                : () => setState(() => _zoom =
                    (_zoom + 0.1).clamp(0.7, 1.6).toDouble()),
          ),
          const SizedBox(width: 8),
          _xTool(
            icon: Icons.grid_on,
            label: _showGrid ? 'خطوط شبکه: روشن' : 'خطوط شبکه: خاموش',
            active: _showGrid,
            onPressed: () => setState(() => _showGrid = !_showGrid),
          ),
        ];
    }
  }

  Future<void> _openExternal() async {
    final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  /// ویرایش یک خانه: مقدار تازه گرفته می‌شود و در همان فایل ذخیره می‌شود.
  Future<void> _editCell(
    int sheet,
    int row,
    int column,
    String value,
  ) async {
    final controller = TextEditingController(text: value);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('ویرایش خانه ${_cellName(column, row)}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          decoration: const InputDecoration(hintText: 'مقدار خانه'),
          onSubmitted: (text) => Navigator.pop(dialogContext, text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('ذخیره'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null || result.trim() == value.trim()) return;
    await _saveCell(sheet, row, column, result);
  }

  String _cellName(int column, int row) {
    var name = '';
    var value = column;
    do {
      name = String.fromCharCode(65 + (value % 26)) + name;
      value = value ~/ 26 - 1;
    } while (value >= 0);
    return '$name${DualDate.persianDigits('${row + 1}')}';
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
      await _applyPatched(patched, 'خانه ذخیره شد');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ذخیره نشد')));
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
      await _applyPatched(patched, 'خانه پاک شد');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ذخیره نشد')));
    }
  }

  /// حذف ردیف انتخاب‌شده و بالا آمدن ردیف‌های پایین‌تر.
  Future<void> _deleteSelectedRow() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف ردیف'),
        content: Text(
          'ردیف ${DualDate.persianDigits('${_row + 1}')} حذف شود؟ '
          'ردیف‌های پایین‌تر یک شماره بالا می‌آیند.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف'),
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
              'این برگه فرمول، خانهٔ ادغام‌شده یا جدول دارد؛ '
              'حذف ردیف را در اکسل انجام دهید.',
            ),
          ),
        );
        return;
      }
      await _applyPatched(
        (result['bytes'] as List).cast<int>(),
        'ردیف حذف شد',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ذخیره نشد')));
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
      const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _record.originalName,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_canEdit && !_editing)
            IconButton(
              tooltip: 'حالت ویرایش',
              onPressed: () => setState(() => _editing = true),
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
          if (_editing)
            IconButton(
              tooltip: 'پایان ویرایش',
              onPressed: () => setState(() => _editing = false),
              icon: const Icon(
                Icons.check_circle,
                size: 20,
                color: AppTheme.primary,
              ),
            ),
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
        child: Column(
          children: [
            if (_editing) _buildRibbon(),
            Expanded(
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(_zoom),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                  child: XlsxViewer(
                    key: ValueKey(
                      '${_record.id}-${_record.storedPath}-${_record.size}',
                    ),
                    record: _record,
                    height: null,
                    maxRows: 1000,
                    maxColumns: 60,
                    highlight: widget.highlight,
                    editing: _editing,
                    onEditCell: _editCell,
                    onSelect: (sheet, row, column) {
                      _sheet = sheet;
                      _row = row;
                      _column = column;
                    },
                    showGrid: _showGrid,
                  ),
                ),
              ),
            ),
            if (_editing)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _clearSelectedCell,
                        icon: const Icon(Icons.backspace_outlined, size: 16),
                        label: const Text(
                          'پاک کردن خانه',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _deleteSelectedRow,
                        icon: const Icon(Icons.delete_outline, size: 16),
                        label: const Text(
                          'حذف ردیف',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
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
      'underline': saved?['underline'] ?? (block['underline'] as bool? ?? false),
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
                color: AppTheme.primary,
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

  /// نوار سربرگ‌ها مثل Word: خانه، درج، چیدمان، بازبینی، نمایش.
  Widget _buildRibbon(List<Map<String, dynamic>> blocks) {
    const tabs = ['خانه', 'درج', 'چیدمان', 'بازبینی', 'نمایش'];
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: Color(0xFFE8E6DF))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++)
                  GestureDetector(
                    onTap: () => setState(() => _tab = i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        color: _tab == i
                            ? AppTheme.goldSoft
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        tabs[i],
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: _tab == i
                              ? const Color(0xFF4A3714)
                              : const Color(0xFF5D6B63),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            color: const Color(0xFFF7F8F6),
            alignment: AlignmentDirectional.centerStart,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(children: _ribbonTools(blocks)),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _ribbonTools(List<Map<String, dynamic>> blocks) {
    final block = _activeParagraph(blocks);
    switch (_tab) {
      case 0:
        return _homeTools(block);
      case 1:
        return _insertTools(block);
      case 2:
        return _layoutTools();
      case 3:
        return _reviewTools(blocks);
      default:
        return _viewTools();
    }
  }

  List<Widget> _homeTools(Map<String, dynamic>? block) {
    if (block == null) {
      return [
        _textTool(
          icon: Icons.add,
          label: 'افزودن بند',
          onPressed: () => _addNewParagraph(-1),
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
    return [
      _toolButton(
        icon: Icons.format_bold,
        tooltip: 'بولد',
        active: style['bold'] == true,
        onPressed: () =>
            _updateStyle(index, block, bold: style['bold'] != true),
      ),
      _toolButton(
        icon: Icons.format_italic,
        tooltip: 'ایتالیک',
        active: style['italic'] == true,
        onPressed: () =>
            _updateStyle(index, block, italic: style['italic'] != true),
      ),
      _toolButton(
        icon: Icons.format_underlined,
        tooltip: 'زیرخط',
        active: style['underline'] == true,
        onPressed: () =>
            _updateStyle(index, block, underline: style['underline'] != true),
      ),
      PopupMenuButton<String>(
        tooltip: 'رنگ متن',
        onSelected: (value) {
          if (value.isEmpty) {
            _updateStyle(index, block, clearColor: true);
          } else {
            _updateStyle(index, block, color: value);
          }
        },
        itemBuilder: (menuContext) => [
          const PopupMenuItem<String>(value: '', child: Text('رنگ پیش‌فرض')),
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
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(_colorName(hex)),
                ],
              ),
            ),
        ],
        child: Container(
          width: 32,
          height: 32,
          margin: const EdgeInsetsDirectional.only(end: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: style['color'] != null
                ? AppTheme.goldSoft
                : const Color(0xFFF3F6F4),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(
            Icons.border_color_outlined,
            size: 17,
            color: _hexColor(style['color']) ?? const Color(0xFF44544B),
          ),
        ),
      ),
      PopupMenuButton<int>(
        tooltip: 'اندازهٔ فونت',
        onSelected: (value) {
          if (value == 0) {
            _updateStyle(index, block, clearSize: true);
          } else {
            _updateStyle(index, block, size: value);
          }
        },
        itemBuilder: (menuContext) => [
          const PopupMenuItem<int>(value: 0, child: Text('اندازهٔ پیش‌فرض')),
          for (final size in sizes) PopupMenuItem<int>(value: size, child: Text('$size')),
        ],
        child: Container(
          constraints: const BoxConstraints(minWidth: 40),
          height: 32,
          margin: const EdgeInsetsDirectional.only(end: 4),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: currentSize != null
                ? AppTheme.goldSoft
                : const Color(0xFFF3F6F4),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(
            currentSize == null ? 'اندازه' : '$currentSize',
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF44544B),
            ),
          ),
        ),
      ),
      const SizedBox(width: 6),
      _styleChip('متن', level == 0, () => _updateStyle(index, block, level: 0)),
      _styleChip(
        'تیتر ۱',
        level == 1,
        () => _updateStyle(index, block, level: 1),
      ),
      _styleChip(
        'تیتر ۲',
        level == 2,
        () => _updateStyle(index, block, level: 2),
      ),
      _styleChip(
        'تیتر ۳',
        level == 3,
        () => _updateStyle(index, block, level: 3),
      ),
      _toolButton(
        icon: Icons.format_list_bulleted,
        tooltip: bullet ? 'حذف گلوله' : 'گلوله',
        active: bullet,
        onPressed: () => _updateStyle(index, block, bullet: !bullet),
      ),
      _alignMenu(index, block, align),
      _toolButton(
        icon: Icons.add,
        tooltip: 'افزودن بند زیرین',
        onPressed: () => _addNewParagraph(index),
      ),
      _toolButton(
        icon: Icons.delete_outline,
        tooltip: 'حذف بند',
        onPressed: () => setState(() => _deleted.add(index)),
      ),
    ];
  }

  List<Widget> _insertTools(Map<String, dynamic>? block) {
    final after = block == null ? -1 : block['index'] as int;
    return [
      _textTool(
        icon: Icons.notes,
        label: 'بند تازه در پایان',
        onPressed: () => _addNewParagraph(_lastParagraphIndex(_blocks ?? const [])),
      ),
      _textTool(
        icon: Icons.table_chart_outlined,
        label: 'جدول تازه',
        onPressed: () => _addTableDialog(after),
      ),
      _textTool(
        icon: Icons.horizontal_rule,
        label: 'شکست صفحه',
        onPressed: () => setState(() {
          _pendingInserts.add(
            _PendingInsert(after: after, id: _nextNewId++, type: 'break'),
          );
        }),
      ),
    ];
  }

  List<Widget> _layoutTools() {
    return [
      const Padding(
        padding: EdgeInsetsDirectional.only(end: 4),
        child: Text(
          'جهت صفحه:',
          style: TextStyle(fontSize: 11, color: Color(0xFF5D6B63)),
        ),
      ),
      _styleChip(
        'عمودی',
        _pageOrient == 'portrait',
        () => setState(() {
          _pageOrient = 'portrait';
          _pageDirty = true;
        }),
      ),
      _styleChip(
        'افقی',
        _pageOrient == 'landscape',
        () => setState(() {
          _pageOrient = 'landscape';
          _pageDirty = true;
        }),
      ),
      const SizedBox(width: 10),
      const Padding(
        padding: EdgeInsetsDirectional.only(end: 4),
        child: Text(
          'اندازهٔ کاغذ:',
          style: TextStyle(fontSize: 11, color: Color(0xFF5D6B63)),
        ),
      ),
      for (final size in const ['A4', 'A5', 'Letter'])
        _styleChip(
          size,
          _pageSize == size,
          () => setState(() {
            _pageSize = size;
            _pageDirty = true;
          }),
        ),
    ];
  }

  List<Widget> _reviewTools(List<Map<String, dynamic>> blocks) {
    return [
      _textTool(
        icon: Icons.find_replace,
        label: 'جستجو و جایگزینی',
        onPressed: _openReplaceDialog,
      ),
      _textTool(
        icon: Icons.text_fields,
        label: 'تعداد کلمات',
        onPressed: _showWordCount,
      ),
    ];
  }

  List<Widget> _viewTools() {
    return [
      _toolButton(
        icon: Icons.zoom_out,
        tooltip: 'کوچک‌تر',
        onPressed:
            _zoom <= 0.7 ? null : () => setState(() => _zoom = (_zoom - 0.1).clamp(0.7, 1.6).toDouble()),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text(
          '${(_zoom * 100).round()}٪',
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: Color(0xFF44544B),
          ),
        ),
      ),
      _toolButton(
        icon: Icons.zoom_in,
        tooltip: 'بزرگ‌تر',
        onPressed:
            _zoom >= 1.6 ? null : () => setState(() => _zoom = (_zoom + 0.1).clamp(0.7, 1.6).toDouble()),
      ),
    ];
  }

  Widget _textTool({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 15),
        label: Text(label, style: const TextStyle(fontSize: 11.5)),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(0, 32),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          side: const BorderSide(color: Color(0xFFDDE3DE)),
          foregroundColor: const Color(0xFF31453B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
          ),
        ),
      ),
    );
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
      for (final item
          in _pendingInserts.where((item) => item.after == index)) {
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
              fontWeight:
                  style['bold'] == true ? FontWeight.w800 : baseStyle.fontWeight,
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

  Widget _styleChip(String label, bool active, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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

  Widget _alignMenu(int index, Map<String, dynamic> block, String align) {
    final options = <String, ({String label, IconData icon})>{
      'start': (label: 'پیش‌فرض', icon: Icons.format_align_right),
      'right': (label: 'راست', icon: Icons.format_align_right),
      'center': (label: 'وسط', icon: Icons.format_align_center),
      'left': (label: 'چپ', icon: Icons.format_align_left),
      'both': (label: 'دو طرفه', icon: Icons.format_align_justify),
    };
    final current = options[align] ?? options['start']!;
    return PopupMenuButton<String>(
      tooltip: 'تراز بند',
      initialValue: align,
      onSelected: (value) => _updateStyle(index, block, align: value),
      itemBuilder: (menuContext) => [
        for (final entry in options.entries)
          PopupMenuItem<String>(
            value: entry.key,
            child: Row(
              children: [
                Icon(entry.value.icon, size: 17),
                const SizedBox(width: 8),
                Text(entry.value.label),
              ],
            ),
          ),
      ],
      child: Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: align == 'start'
              ? const Color(0xFFF3F6F4)
              : AppTheme.goldSoft,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(
          current.icon,
          size: 17,
          color: align == 'start' ? const Color(0xFF44544B) : AppTheme.gold,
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
