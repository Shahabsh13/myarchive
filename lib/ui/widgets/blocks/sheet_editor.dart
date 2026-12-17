import 'package:flutter/material.dart';

import '../../../core/dates.dart';
import '../../../core/theme.dart';

/// رنگ سبز اکسل برای کادر خانهٔ انتخاب‌شده و سرستون‌ها.
const Color _excelGreen = Color(0xFF217346);
const Color _gridLine = Color(0xFFD8DEE3);
const Color _headerBg = Color(0xFFE6F2EC);

/// باز کردن ویرایشگر تمام‌صفحهٔ جدول، روی همان صفحه (بدون تغییر مسیر).
///
/// نتیجه: دادهٔ نهایی جدول؛ `null` یعنی کاربر بدون ذخیره بست.
Future<Map<String, dynamic>?> showSheetEditor(
  BuildContext context,
  Map<String, dynamic> data,
) {
  return showGeneralDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    barrierColor: const Color(0xCC0E1F17),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (dialogContext, _, __) => _SheetEditorOverlay(data: data),
    transitionBuilder: (_, animation, __, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _SheetEditorOverlay extends StatefulWidget {
  const _SheetEditorOverlay({required this.data});

  final Map<String, dynamic> data;

  @override
  State<_SheetEditorOverlay> createState() => _SheetEditorOverlayState();
}

class _SheetEditorOverlayState extends State<_SheetEditorOverlay> {
  late Map<String, dynamic> _data = Map<String, dynamic>.from(widget.data);

  @override
  Widget build(BuildContext context) {
    return PopScope<Map<String, dynamic>>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_data);
      },
      child: Material(
        color: const Color(0xFFFBF7EE),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            title: const Text(
              'جدول',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(_data),
                child: const Text('تمام'),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
            child: SheetEditor(
              data: _data,
              onChanged: (value) => _data = value,
            ),
          ),
        ),
      ),
    );
  }
}

/// شیت سبک داخلی: جدول شبیه اکسل با حروف ستون، شمارهٔ ردیف، خانهٔ
/// انتخاب‌شده با کادر سبز و نوار جمع/میانگین/کمینه/بیشینه.
///
/// برای بودجه‌بندی و لیست قیمت کافی است و به موتور فرمول کامل نیاز ندارد؛
/// محاسبات روی ستون خانهٔ انتخاب‌شده انجام می‌شود.
class SheetEditor extends StatefulWidget {
  const SheetEditor({
    super.key,
    required this.data,
    required this.onChanged,
    this.readOnly = false,
  });

  final Map<String, dynamic> data;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool readOnly;

  @override
  State<SheetEditor> createState() => _SheetEditorState();
}

class _SheetEditorState extends State<SheetEditor> {
  static const double _cellWidth = 108;
  static const double _rowHeight = 36;
  static const double _rowNumberWidth = 36;
  static const double _columnHeaderHeight = 30;

  late List<List<String>> _rows;
  int _selectedRow = 0;
  int _selectedColumn = 0;

  @override
  void initState() {
    super.initState();
    _rows = _readRows(widget.data);
    _selectedColumn = (widget.data['selectedColumn'] as int?) ?? 0;
    if (_rows.isEmpty) {
      _rows = [
        ['', '', ''],
        ['', '', ''],
        ['', '', ''],
      ];
    }
    if (_rows.map((r) => r.length).fold<int>(0, (a, b) => a > b ? a : b) ==
        0) {
      for (final row in _rows) {
        row.addAll(['', '', '']);
      }
    }
    _ensureColumns();
    if (_selectedColumn >= _columnCount) _selectedColumn = 0;
    _bodyScroll.addListener(_syncFromBody);
    _headerScroll.addListener(_syncFromHeader);
  }

  bool _syncing = false;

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

  List<List<String>> _readRows(Map<String, dynamic> data) {
    final raw = data['rows'];
    if (raw is! List) return <List<String>>[];
    return raw
        .map(
          (row) => row is List
              ? row.map((cell) => '${cell ?? ''}').toList()
              : <String>[],
        )
        .toList();
  }

  int get _columnCount {
    var max = 0;
    for (final row in _rows) {
      if (row.length > max) max = row.length;
    }
    return max;
  }

  /// همهٔ ردیف‌ها هم‌اندازه شوند تا خطوط شبکه یکدست بمانند.
  void _ensureColumns() {
    final count = _columnCount;
    for (final row in _rows) {
      while (row.length < count) {
        row.add('');
      }
    }
  }

  void _commit() {
    widget.onChanged({
      ...widget.data,
      'rows': _rows,
      'selectedColumn': _selectedColumn,
    });
  }

  void _select(int row, int column) {
    if (row >= _rows.length || column >= _columnCount) return;
    setState(() {
      _selectedRow = row;
      _selectedColumn = column;
    });
    widget.onChanged({
      ...widget.data,
      'rows': _rows,
      'selectedColumn': _selectedColumn,
    });
  }

  void _setCell(int row, int column, String value) {
    if (row >= _rows.length) return;
    while (_rows[row].length <= column) {
      _rows[row].add('');
    }
    _rows[row][column] = value;
    _commit();
  }

  void _addRow() {
    setState(() {
      _rows.add(List.filled(_columnCount, ''));
      _selectedRow = _rows.length - 1;
    });
    _commit();
  }

  void _addColumn() {
    setState(() {
      for (final row in _rows) {
        row.add('');
      }
      _selectedColumn = _columnCount - 1;
    });
    _commit();
  }

  void _removeRow(int index) {
    if (_rows.length <= 1) return;
    setState(() {
      _rows.removeAt(index);
      if (_selectedRow >= _rows.length) _selectedRow = _rows.length - 1;
    });
    _commit();
  }

  double? get _columnSum {
    var sum = 0.0;
    var found = false;
    for (final row in _rows) {
      if (_selectedColumn >= row.length) continue;
      final value = _parse(row[_selectedColumn]);
      if (value != null) {
        sum += value;
        found = true;
      }
    }
    return found ? sum : null;
  }

  double? _parse(String text) {
    final normalized = DualDate.persianDigits(text)
        .replaceAll(',', '')
        .replaceAll('٬', '')
        .replaceAll('٫', '.')
        .trim();
    if (normalized.isEmpty) return null;
    return double.tryParse(normalized);
  }

  String _formatNumber(double value) {
    final text = value == value.roundToDouble()
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(2);
    return DualDate.persianDigits(text);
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
    final numbers = _rows
        .where((row) => _selectedColumn < row.length)
        .map((row) => _parse(row[_selectedColumn]))
        .whereType<double>()
        .toList();
    final sum = _columnSum;
    final average = numbers.isEmpty
        ? null
        : numbers.reduce((a, b) => a + b) / numbers.length;
    final minimum = numbers.isEmpty
        ? null
        : numbers.reduce((a, b) => a < b ? a : b);
    final maximum = numbers.isEmpty
        ? null
        : numbers.reduce((a, b) => a > b ? a : b);
    final columns = _columnCount;
    final cellRef = '${_columnName(_selectedColumn)}'
        '${DualDate.persianDigits('${_selectedRow + 1}')}';
    final selectedValue = _selectedRow < _rows.length &&
            _selectedColumn < _rows[_selectedRow].length
        ? _rows[_selectedRow][_selectedColumn]
        : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // نوار نام خانه؛ مثل کادر نام در اکسل.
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
                width: 46,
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
                  selectedValue.trim().isEmpty ? '—' : selectedValue.trim(),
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
                // سرستون حروف: ثابت در سمت راست هنگام اسکرول افقی.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: _rowNumberWidth,
                      height: _columnHeaderHeight,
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
                              _columnHeader(c),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                // ردیف‌های جدول؛ شماره‌ها ثابت می‌مانند.
                Expanded(
                  child: SingleChildScrollView(
                    controller: _rowScroll,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Column(
                          children: [
                            for (var r = 0; r < _rows.length; r++)
                              _rowNumber(r),
                          ],
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            controller: _bodyScroll,
                            child: Column(
                              children: [
                                for (var r = 0; r < _rows.length; r++)
                                  Row(
                                    children: [
                                      for (var c = 0; c < columns; c++)
                                        _cell(r, c),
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
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    _statChip(
                      'جمع',
                      sum == null ? '—' : _formatNumber(sum),
                    ),
                    _statChip(
                      'میانگین',
                      average == null ? '—' : _formatNumber(average),
                    ),
                    _statChip(
                      'کمینه',
                      minimum == null ? '—' : _formatNumber(minimum),
                    ),
                    _statChip(
                      'بیشینه',
                      maximum == null ? '—' : _formatNumber(maximum),
                    ),
                  ],
                ),
                if (!widget.readOnly)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton.icon(
                        onPressed: _addRow,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('ردیف'),
                      ),
                      TextButton.icon(
                        onPressed: _addColumn,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('ستون'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  final ScrollController _headerScroll = ScrollController();
  final ScrollController _rowScroll = ScrollController();
  final ScrollController _bodyScroll = ScrollController();

  @override
  void dispose() {
    _headerScroll.dispose();
    _rowScroll.dispose();
    _bodyScroll.dispose();
    super.dispose();
  }

  Widget _statChip(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE3E8E5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppTheme.subtle,
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: _excelGreen,
            ),
          ),
        ],
      ),
    );
  }

  Widget _columnHeader(int column) {
    final selected = column == _selectedColumn;
    return GestureDetector(
      onTap: () => _select(
        _selectedRow.clamp(0, _rows.length - 1),
        column,
      ),
      child: Container(
        width: _cellWidth,
        height: _columnHeaderHeight,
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

  Widget _rowNumber(int row) {
    final selected = row == _selectedRow;
    return GestureDetector(
      onTap: () => _select(
        row,
        _selectedColumn.clamp(0, (_columnCount - 1).clamp(0, 999)),
      ),
      onLongPress: widget.readOnly ? null : () => _removeRow(row),
      child: Container(
        width: _rowNumberWidth,
        height: _rowHeight,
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

  Widget _cell(int row, int column) {
    final value = column < _rows[row].length ? _rows[row][column] : '';
    final selected = row == _selectedRow && column == _selectedColumn;
    final isNumber = _parse(value) != null;

    return GestureDetector(
      onTap: () => _select(row, column),
      child: Container(
        width: _cellWidth,
        height: _rowHeight,
        decoration: BoxDecoration(
          color: selected
              ? _excelGreen.withValues(alpha: 0.06)
              : Colors.white,
          border: Border(
            left: const BorderSide(color: _gridLine),
            bottom: const BorderSide(color: _gridLine),
            top: selected ? const BorderSide(color: _excelGreen, width: 2) : BorderSide.none,
            right: selected
                ? const BorderSide(color: _excelGreen, width: 2)
                : BorderSide.none,
          ),
        ),
        alignment: AlignmentDirectional.centerStart,
        child: TextFormField(
          key: ValueKey('sheet-$row-$column'),
          initialValue: value,
          readOnly: widget.readOnly,
          onTap: () => _select(row, column),
          onChanged: (text) => _setCell(row, column, text),
          keyboardType: TextInputType.text,
          textAlign: isNumber ? TextAlign.start : TextAlign.right,
          style: const TextStyle(fontSize: 12.5, color: AppTheme.ink),
          decoration: const InputDecoration(
            isDense: true,
            filled: false,
            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
          ),
        ),
      ),
    );
  }
}
