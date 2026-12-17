import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../data/models/file_record.dart';
import '../../services/xlsx_reader.dart';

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
  });

  final FileRecord record;
  final int maxRows;
  final int maxColumns;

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
    final cellRef = '${_columnName(selCol)}${DualDate.persianDigits('${selRow + 1}')}';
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
                            for (var c = 0; c < columns; c++) _columnHeader(c, c == selCol),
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
                                  (sheets[i]['name'] as String?) ?? 'شیت ${i + 1}',
                                  i == safeSheet,
                                  () {
                                    setState(() {
                                      _selectedSheet = i;
                                      _selectedRow = 0;
                                      _selectedColumn = 0;
                                    });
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
      onTap: () => setState(() {
        _selectedColumn = column;
        if (_selectedRow >= _rowCount()) _selectedRow = 0;
      }),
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
      onTap: () => setState(() => _selectedRow = row),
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

  Widget _cell(List<List<String>> rows, int row, int column, {required bool selected}) {
    final value = row < rows.length && column < rows[row].length
        ? rows[row][column]
        : '';
    final trimmed = value.trim();
    final matched = textMatchesQuery(trimmed, widget.highlight);
    final isNumber = double.tryParse(
          DualDate.persianDigits(trimmed).replaceAll(',', ''),
        ) !=
        null;
    return GestureDetector(
      onTap: () => setState(() {
        _selectedRow = row;
        _selectedColumn = column;
      }),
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
              : (selected
                    ? _excelGreen.withValues(alpha: 0.06)
                    : Colors.white),
          border: Border(
            left: const BorderSide(color: _gridLine),
            bottom: const BorderSide(color: _gridLine),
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
  const XlsxPreviewPage({super.key, required this.record, this.highlight});

  final FileRecord record;
  final String? highlight;

  @override
  State<XlsxPreviewPage> createState() => _XlsxPreviewPageState();
}

class _XlsxPreviewPageState extends State<XlsxPreviewPage> {
  late FileRecord _record = widget.record;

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
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
          child: XlsxViewer(
            key: ValueKey('${_record.id}-${_record.storedPath}-${_record.size}'),
            record: _record,
            height: null,
            maxRows: 1000,
            maxColumns: 60,
            highlight: widget.highlight,
          ),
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
  const WordPreviewPage({super.key, required this.record, this.highlight});

  final FileRecord record;
  final String? highlight;

  @override
  State<WordPreviewPage> createState() => _WordPreviewPageState();
}

class _WordPreviewPageState extends State<WordPreviewPage> {
  late FileRecord _record = widget.record;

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
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: WordTextView(
            record: _record,
            maxHeight: 100000,
            highlight: widget.highlight,
          ),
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
