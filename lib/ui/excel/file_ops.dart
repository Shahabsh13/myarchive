import 'dart:convert';
import 'dart:typed_data';

import '../../services/formula_engine.dart';
import '../../services/xlsx_writer.dart' show createBlankXlsx;
import 'selection.dart';
import 'sheet_ops.dart' show cellDisplayText;
import 'workbook_model.dart';
import 'xlsx_io.dart';

// ===========================================================================
// CSV
// ===========================================================================

String _csvField(String text) {
  if (text.contains(RegExp('[",\r\n]')) || text.startsWith(' ') || text.endsWith(' ')) {
    return '"${text.replaceAll('"', '""')}"';
  }
  return text;
}

/// The sheet's used range as CSV text: each cell as it shows (number
/// formats applied), comma separated, CRLF line ends, like Excel's
/// "CSV UTF-8".
String sheetToCsv(SheetModel sheet) {
  final rows = sheet.usedRows;
  final columns = sheet.usedColumns;
  final b = StringBuffer();
  for (var r = 0; r < rows; r++) {
    final fields = <String>[];
    for (var c = 0; c < columns; c++) {
      fields.add(_csvField(cellDisplayText(sheet, r, c)));
    }
    // Trailing empty cells are kept so every line has the same columns.
    b.write(fields.join(','));
    b.write('\r\n');
  }
  return b.toString();
}

/// CSV bytes in UTF-8 with a byte order mark so Excel shows Persian text.
Uint8List csvBytes(SheetModel sheet) =>
    Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(sheetToCsv(sheet))]);

// ===========================================================================
// Templates
// ===========================================================================

/// Built-in templates: id → (title, description).
const List<(String, String, String)> kExcelTemplates = [
  ('budget', 'Monthly Budget', 'Income and expenses with budget, actual and difference'),
  ('invoice', 'Invoice', 'Items, quantity × price, subtotal, tax and total'),
  ('expense', 'Expense Report', 'Dated expenses with categories and totals by category'),
  ('cashbook', 'Daily Cash Book', 'Receipts, payments and running balance (ledger)'),
];

const String _money = '#,##0.00';
const String _headerFill = '217346';
const String _lightFill = 'E2EFDA';

Map<String, dynamic> _border() => {
      'top': {'style': 'thin', 'color': 'A6A6A6'},
      'bottom': {'style': 'thin', 'color': 'A6A6A6'},
      'left': {'style': 'thin', 'color': 'A6A6A6'},
      'right': {'style': 'thin', 'color': 'A6A6A6'},
    };

class _Builder {
  _Builder(String sheetName) : book = decodeXlsx(createBlankXlsx()) {
    book.sheets[0].name = sheetName;
  }

  final WorkbookModel book;
  final Map<(int, int), String> _cells = {};
  final List<(List<(int, int)>, Map<String, dynamic>)> _styles = [];

  SheetModel get sheet => book.sheets[0];

  void set(int row, int column, String value) => _cells[(row, column)] = value;

  void row(int row, int column, List<String> values) {
    for (var i = 0; i < values.length; i++) {
      if (values[i].isNotEmpty) set(row, column + i, values[i]);
    }
  }

  void style(CellRange range, Map<String, dynamic> patch) {
    _styles.add(([
      for (var r = range.top; r <= range.bottom; r++)
        for (var c = range.left; c <= range.right; c++) (r, c),
    ], patch));
  }

  void header(int row, int left, int right) =>
      style(CellRange(row, left, row, right), {'bold': true, 'color': 'FFFFFF', 'fill': _headerFill, 'borders': _border()});

  void grid(CellRange range) => style(range, {'borders': _border()});

  void widths(List<double> w) {
    for (var i = 0; i < w.length; i++) {
      sheet.colWidths[i] = w[i];
    }
  }

  void merge(CellRange range) {
    sheet.merges.add(range);
    sheet.reindexMerges();
  }

  Uint8List build() {
    // Formats first so typed values keep them.
    for (final (cells, patch) in _styles) {
      book.applyStyle(0, cells, patch);
    }
    book.setCells(0, _cells);
    book.recalculateAll();
    sheet.touch();
    return encodeXlsx(book);
  }
}

/// A template as a complete XLSX file.
Uint8List buildTemplate(String id) {
  switch (id) {
    case 'invoice':
      return _invoice();
    case 'expense':
      return _expenseReport();
    case 'cashbook':
      return _cashBook();
    default:
      return _budget();
  }
}

Uint8List _budget() {
  final b = _Builder('Budget');
  b.widths([28, 14, 14, 14]);
  b.set(0, 0, 'Monthly Budget');
  b.style(const CellRange(0, 0, 0, 3), {'bold': true, 'fontSize': 18.0, 'color': _headerFill});
  b.merge(const CellRange(0, 0, 0, 3));
  b.row(1, 0, ['Month', '']);
  b.style(const CellRange(1, 0, 1, 0), {'bold': true});

  b.row(3, 0, ['Income', 'Budget', 'Actual', 'Difference']);
  b.header(3, 0, 3);
  const income = ['Salary', 'Business income', 'Other income'];
  for (var i = 0; i < income.length; i++) {
    final r = 4 + i;
    b.row(r, 0, [income[i], '0', '0', '=C${r + 1}-B${r + 1}']);
  }
  final incomeTotal = 4 + income.length;
  b.row(incomeTotal, 0, ['Total Income', '=SUM(B5:B${incomeTotal})', '=SUM(C5:C${incomeTotal})', '=C${incomeTotal + 1}-B${incomeTotal + 1}']);
  b.grid(CellRange(4, 0, incomeTotal, 3));
  b.style(CellRange(incomeTotal, 0, incomeTotal, 3), {'bold': true, 'fill': _lightFill});

  final expHead = incomeTotal + 2;
  b.row(expHead, 0, ['Expenses', 'Budget', 'Actual', 'Difference']);
  b.header(expHead, 0, 3);
  const expenses = ['Rent / Mortgage', 'Utilities', 'Groceries', 'Transport', 'Insurance', 'Phone & Internet', 'Health', 'Education', 'Entertainment', 'Savings', 'Other'];
  for (var i = 0; i < expenses.length; i++) {
    final r = expHead + 1 + i;
    b.row(r, 0, [expenses[i], '0', '0', '=B${r + 1}-C${r + 1}']);
  }
  final expTotal = expHead + 1 + expenses.length;
  b.row(expTotal, 0, ['Total Expenses', '=SUM(B${expHead + 2}:B$expTotal)', '=SUM(C${expHead + 2}:C$expTotal)', '=B${expTotal + 1}-C${expTotal + 1}']);
  b.grid(CellRange(expHead + 1, 0, expTotal, 3));
  b.style(CellRange(expTotal, 0, expTotal, 3), {'bold': true, 'fill': _lightFill});

  final net = expTotal + 2;
  b.row(net, 0, ['Net (Income − Expenses)', '=B${incomeTotal + 1}-B${expTotal + 1}', '=C${incomeTotal + 1}-C${expTotal + 1}', '=C${net + 1}-B${net + 1}']);
  b.style(CellRange(net, 0, net, 3), {'bold': true, 'borders': {'top': {'style': 'thin', 'color': '000000'}, 'bottom': {'style': 'double', 'color': '000000'}}});
  b.style(CellRange(4, 1, net, 3), {'formatCode': _money});
  b.sheet.freezeRows = 0;
  return b.build();
}

Uint8List _invoice() {
  final b = _Builder('Invoice');
  b.widths([12, 36, 10, 14, 16]);
  b.set(0, 0, 'INVOICE');
  b.style(const CellRange(0, 0, 0, 0), {'bold': true, 'fontSize': 22.0, 'color': _headerFill});
  b.row(1, 0, ['Your Company Name']);
  b.row(2, 0, ['Address, City']);
  b.row(3, 0, ['Phone / Email']);
  b.row(1, 3, ['Invoice No.', 'INV-0001']);
  b.row(2, 3, ['Date', '=TODAY()']);
  b.row(3, 3, ['Due Date', '=E3+30']);
  b.style(const CellRange(1, 3, 3, 3), {'bold': true});
  b.style(const CellRange(2, 4, 3, 4), {'formatCode': 'yyyy-mm-dd'});
  b.row(5, 0, ['Bill To:']);
  b.style(const CellRange(5, 0, 5, 0), {'bold': true});
  b.row(6, 0, ['Customer Name']);
  b.row(7, 0, ['Customer Address']);

  b.row(9, 0, ['Item', 'Description', 'Qty', 'Unit Price', 'Amount']);
  b.header(9, 0, 4);
  const first = 10, count = 12;
  for (var i = 0; i < count; i++) {
    final r = first + i;
    b.set(r, 4, '=IF(C${r + 1}="","",C${r + 1}*D${r + 1})');
  }
  final last = first + count - 1;
  b.grid(CellRange(first, 0, last, 4));
  b.style(CellRange(first, 3, last + 4, 4), {'formatCode': _money});
  final sub = last + 1;
  b.row(sub, 3, ['Subtotal', '=SUM(E${first + 1}:E${last + 1})']);
  b.row(sub + 1, 2, ['Tax', '0.09', '=E${sub + 1}*D${sub + 2}']);
  b.style(CellRange(sub + 1, 3, sub + 1, 3), {'formatCode': '0%'});
  b.row(sub + 2, 3, ['Total', '=E${sub + 1}+E${sub + 2}']);
  b.style(CellRange(sub, 2, sub + 2, 3), {'bold': true});
  b.style(CellRange(sub + 2, 3, sub + 2, 4), {'bold': true, 'fill': _lightFill, 'borders': {'top': {'style': 'thin', 'color': '000000'}, 'bottom': {'style': 'double', 'color': '000000'}}});
  b.row(sub + 4, 0, ['Thank you for your business!']);
  b.style(CellRange(sub + 4, 0, sub + 4, 0), {'italic': true});
  return b.build();
}

Uint8List _expenseReport() {
  final b = _Builder('Expense Report');
  b.widths([12, 34, 18, 14, 4, 18, 14]);
  b.set(0, 0, 'Expense Report');
  b.style(const CellRange(0, 0, 0, 0), {'bold': true, 'fontSize': 18.0, 'color': _headerFill});
  b.row(1, 0, ['Employee', '']);
  b.row(2, 0, ['Period', '']);
  b.style(const CellRange(1, 0, 2, 0), {'bold': true});

  b.row(4, 0, ['Date', 'Description', 'Category', 'Amount']);
  b.header(4, 0, 3);
  const first = 5, count = 20;
  final last = first + count - 1;
  b.grid(CellRange(first, 0, last, 3));
  b.style(CellRange(first, 0, last, 0), {'formatCode': 'yyyy-mm-dd'});
  b.style(CellRange(first, 3, last + 1, 3), {'formatCode': _money});
  b.row(last + 1, 2, ['Total', '=SUM(D${first + 1}:D${last + 1})']);
  b.style(CellRange(last + 1, 2, last + 1, 3), {'bold': true, 'fill': _lightFill});

  b.row(4, 5, ['Category', 'Total']);
  b.header(4, 5, 6);
  const categories = ['Travel', 'Meals', 'Lodging', 'Office supplies', 'Transport', 'Other'];
  for (var i = 0; i < categories.length; i++) {
    final r = first + i;
    b.row(r, 5, [categories[i], '=SUMIF(\$C\$${first + 1}:\$C\$${last + 1},F${r + 1},\$D\$${first + 1}:\$D\$${last + 1})']);
  }
  final catLast = first + categories.length - 1;
  b.grid(CellRange(first, 5, catLast, 6));
  b.style(CellRange(first, 6, catLast, 6), {'formatCode': _money});
  b.sheet.freezeRows = 5;
  // Category list for the Category column.
  b.sheet.validations.add(DvRule(
    ranges: [CellRange(first, 2, last, 2)],
    type: 'list',
    formula1: '\$F\$${first + 1}:\$F\$${catLast + 1}',
  ));
  return b.build();
}

Uint8List _cashBook() {
  final b = _Builder('Cash Book');
  b.widths([12, 36, 12, 15, 15, 16]);
  b.set(0, 0, 'Daily Cash Book');
  b.style(const CellRange(0, 0, 0, 0), {'bold': true, 'fontSize': 18.0, 'color': _headerFill});
  b.row(1, 0, ['Opening balance', '', '', '', '', '0']);
  b.style(const CellRange(1, 0, 1, 5), {'bold': true});
  b.style(const CellRange(1, 5, 1, 5), {'formatCode': _money, 'fill': _lightFill});

  b.row(3, 0, ['Date', 'Description', 'Ref.', 'Receipts (Dr)', 'Payments (Cr)', 'Balance']);
  b.header(3, 0, 5);
  const first = 4, count = 40;
  final last = first + count - 1;
  for (var i = 0; i < count; i++) {
    final r = first + i;
    final previous = i == 0 ? '\$F\$2' : 'F$r';
    b.set(r, 5, '=$previous+D${r + 1}-E${r + 1}');
  }
  b.grid(CellRange(first, 0, last, 5));
  b.style(CellRange(first, 0, last, 0), {'formatCode': 'yyyy-mm-dd'});
  b.style(CellRange(first, 3, last + 1, 5), {'formatCode': _money});
  b.row(last + 1, 2, ['Totals', '=SUM(D${first + 1}:D${last + 1})', '=SUM(E${first + 1}:E${last + 1})', '=F2+D${last + 2}-E${last + 2}']);
  b.style(CellRange(last + 1, 2, last + 1, 5), {'bold': true, 'fill': _lightFill, 'borders': {'top': {'style': 'thin', 'color': '000000'}, 'bottom': {'style': 'double', 'color': '000000'}}});
  b.sheet.freezeRows = 4;
  return b.build();
}

/// A safe file name stem.
String safeFileStem(String name) => name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

/// Used in tests: the formula of a cell as Excel writes it.
String? formulaAt(SheetModel sheet, String ref) {
  final p = parseCellName(ref);
  return p == null ? null : sheet.formula(p.$1, p.$2);
}
