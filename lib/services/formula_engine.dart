import 'dart:math' as math;

/// A small, pure-Dart spreadsheet formula engine.
///
/// It parses Excel-style formulas (`=SUM(A1:B3)*2`, `=VLOOKUP(A2,Sheet2!A:B,2,FALSE)`)
/// into a tree and evaluates them against a [FormulaContext] that supplies
/// cell values. It has no Flutter dependency so it can run in isolates, in
/// the XLSX writer and in plain Dart unit tests.
///
/// Values flowing through the engine are `double`, `String`, `bool`,
/// [FormulaError], `null` (an empty cell) or [RangeValue] (a block of cells).

// ---------------------------------------------------------------------------
// Values
// ---------------------------------------------------------------------------

/// An Excel error value such as `#DIV/0!`.
class FormulaError {
  const FormulaError(this.code);

  final String code;

  static const div0 = FormulaError('#DIV/0!');
  static const value = FormulaError('#VALUE!');
  static const ref = FormulaError('#REF!');
  static const name = FormulaError('#NAME?');
  static const na = FormulaError('#N/A');
  static const num = FormulaError('#NUM!');
  static const nullError = FormulaError('#NULL!');

  static const codes = <String>[
    '#DIV/0!',
    '#VALUE!',
    '#REF!',
    '#NAME?',
    '#N/A',
    '#NUM!',
    '#NULL!',
  ];

  /// The error a cell text stands for, or `null` when it is not an error.
  static FormulaError? tryParse(String text) {
    final t = text.trim().toUpperCase();
    for (final code in codes) {
      if (t == code) return FormulaError(code);
    }
    return null;
  }

  @override
  bool operator ==(Object other) => other is FormulaError && other.code == code;

  @override
  int get hashCode => code.hashCode;

  @override
  String toString() => code;
}

/// A rectangular block of values (a range such as `A1:C3`).
class RangeValue {
  RangeValue(this.rows);

  final List<List<Object?>> rows;

  int get height => rows.length;
  int get width => rows.isEmpty ? 0 : rows.first.length;

  Iterable<Object?> get values sync* {
    for (final row in rows) {
      yield* row;
    }
  }

  Object? at(int row, int column) {
    if (row < 0 || row >= rows.length) return null;
    final r = rows[row];
    if (column < 0 || column >= r.length) return null;
    return r[column];
  }

  Object? get first => height == 0 || width == 0 ? null : rows[0][0];
}

/// Thrown when a formula uses something the engine does not implement
/// (an unknown function). Callers should keep the cached value then.
class UnsupportedFormulaException implements Exception {
  const UnsupportedFormulaException(this.reason);

  final String reason;

  @override
  String toString() => 'UnsupportedFormulaException: $reason';
}

/// A reference to a block of cells, 0-based and inclusive.
class CellRangeRef {
  const CellRangeRef(this.sheet, this.top, this.left, this.bottom, this.right);

  /// Sheet name, or `null` for the formula's own sheet.
  final String? sheet;
  final int top;
  final int left;
  final int bottom;
  final int right;

  bool contains(int row, int column) =>
      row >= top && row <= bottom && column >= left && column <= right;

  @override
  String toString() =>
      '${sheet == null ? '' : '$sheet!'}${cellName(top, left)}:${cellName(bottom, right)}';
}

/// Supplies cell values to the engine.
abstract class FormulaContext {
  /// The value of a cell: `double`, `String`, `bool`, [FormulaError] or `null`.
  /// [sheet] is `null` for the formula's own sheet. Return [FormulaError.ref]
  /// for an unknown sheet.
  Object? cellValue(String? sheet, int row, int column);

  /// Number of rows that hold data, used to bound whole-column ranges (A:A).
  int usedRowCount(String? sheet) => 1000;

  /// The range text a defined name stands for (e.g. `Sheet1!$A$1:$B$5`).
  String? definedName(String name) => null;

  /// The current time for TODAY() and NOW().
  DateTime get now => DateTime.now();

  /// Number of columns that hold data.
  int usedColumnCount(String? sheet) => 100;

  /// Whether a row is hidden (SUBTOTAL 101-111).
  bool isRowHidden(String? sheet, int row) => false;

  /// Whether a row is hidden by a filter (SUBTOTAL 1-11).
  bool isRowFiltered(String? sheet, int row) => false;

  /// Whether a cell holds a SUBTOTAL formula (skipped by SUBTOTAL).
  bool isFormulaCell(String? sheet, int row, int column) => false;

  /// Whether a cell holds any formula (ISFORMULA).
  bool isAnyFormula(String? sheet, int row, int column) => false;

  /// The cell being calculated (ROW()/COLUMN() without arguments).
  (int, int) get currentCell => (0, 0);
}

/// Turns a stored cell text into an engine value.
Object? parseCellValue(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  final upper = text.toUpperCase();
  if (upper == 'TRUE') return true;
  if (upper == 'FALSE') return false;
  final error = FormulaError.tryParse(text);
  if (error != null) return error;
  final number = parseNumber(text);
  if (number != null) return number;
  return raw;
}

/// Parses a plain number, accepting Persian/Arabic digits and thousands
/// separators. Returns `null` for anything else.
double? parseNumber(String input) {
  final buffer = StringBuffer();
  for (final rune in input.trim().runes) {
    if (rune >= 0x06F0 && rune <= 0x06F9) {
      buffer.writeCharCode(rune - 0x06F0 + 0x30);
    } else if (rune >= 0x0660 && rune <= 0x0669) {
      buffer.writeCharCode(rune - 0x0660 + 0x30);
    } else if (rune == 0x066B) {
      buffer.write('.');
    } else {
      buffer.writeCharCode(rune);
    }
  }
  var text = buffer.toString();
  if (text.isEmpty) return null;
  if (RegExp(r'^[+-]?\d{1,3}(,\d{3})+(\.\d+)?$').hasMatch(text)) {
    text = text.replaceAll(',', '');
  }
  if (!RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$').hasMatch(text)) {
    return null;
  }
  return double.tryParse(text);
}

/// Formats an engine value as the text a cell stores (`<v>` content).
String formatFormulaValue(Object? value) {
  final v = value is RangeValue ? value.first : value;
  if (v == null) return '0';
  if (v is double) return formatNumber(v);
  if (v is int) return '$v';
  if (v is bool) return v ? 'TRUE' : 'FALSE';
  if (v is FormulaError) return v.code;
  return v.toString();
}

/// Formats a number like Excel's General format (up to 15 significant digits).
String formatNumber(double value) {
  if (value.isNaN) return '#NUM!';
  if (value.isInfinite) return '#DIV/0!';
  if (value == value.roundToDouble() && value.abs() < 1e15) {
    return value.toInt().toString();
  }
  var text = value.toStringAsPrecision(15);
  if (text.contains('e')) {
    final parts = text.split('e');
    var mantissa = parts[0];
    if (mantissa.contains('.')) {
      mantissa = mantissa
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
    }
    final exp = int.parse(parts[1]);
    return '${mantissa}E${exp < 0 ? '-' : '+'}${exp.abs().toString().padLeft(2, '0')}';
  }
  if (text.contains('.')) {
    text = text
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }
  return text;
}

// ---------------------------------------------------------------------------
// Cell name helpers
// ---------------------------------------------------------------------------

/// Column letters for a 0-based index: 0 → A, 26 → AA.
String columnName(int index) {
  var name = '';
  var value = index;
  do {
    name = String.fromCharCode(65 + (value % 26)) + name;
    value = value ~/ 26 - 1;
  } while (value >= 0);
  return name;
}

/// 0-based column index for letters: A → 0. Returns -1 for invalid input.
int columnIndex(String letters) {
  var index = 0;
  if (letters.isEmpty) return -1;
  for (final code in letters.toUpperCase().codeUnits) {
    if (code < 65 || code > 90) return -1;
    index = index * 26 + (code - 64);
  }
  return index - 1;
}

/// `A1`-style name for 0-based row and column.
String cellName(int row, int column) => '${columnName(column)}${row + 1}';

/// Parses `A1` / `$B$7` into a 0-based (row, column), or `null`.
(int, int)? parseCellName(String text) {
  final m = RegExp(r'^\$?([A-Za-z]{1,3})\$?(\d+)$').firstMatch(text.trim());
  if (m == null) return null;
  final row = int.parse(m.group(2)!) - 1;
  final column = columnIndex(m.group(1)!);
  if (row < 0 || column < 0) return null;
  return (row, column);
}

/// Parses `A1:C5` (or a single `A1`) into a normalized range on no sheet.
CellRangeRef? parseRangeName(String text) {
  final parts = text.trim().split(':');
  if (parts.isEmpty || parts.length > 2) return null;
  final a = parseCellName(parts[0]);
  final b = parts.length == 2 ? parseCellName(parts[1]) : a;
  if (a == null || b == null) return null;
  return CellRangeRef(
    null,
    math.min(a.$1, b.$1),
    math.min(a.$2, b.$2),
    math.max(a.$1, b.$1),
    math.max(a.$2, b.$2),
  );
}

// ---------------------------------------------------------------------------
// Function catalogue (also used for autocomplete in the UI)
// ---------------------------------------------------------------------------

/// Every function the engine evaluates, with a one-line description.
const Map<String, String> formulaFunctions = {
  'SUM': 'Adds all the numbers in a range',
  'AVERAGE': 'Returns the average of its arguments',
  'COUNT': 'Counts cells that contain numbers',
  'COUNTA': 'Counts cells that are not empty',
  'COUNTBLANK': 'Counts empty cells in a range',
  'MIN': 'Returns the smallest value',
  'MAX': 'Returns the largest value',
  'MEDIAN': 'Returns the median',
  'PRODUCT': 'Multiplies all the numbers',
  'SUMPRODUCT': 'Multiplies ranges element by element and adds the results',
  'COUNTIF': 'Counts cells that meet a condition',
  'COUNTIFS': 'Counts cells that meet several conditions',
  'SUMIF': 'Adds cells that meet a condition',
  'SUMIFS': 'Adds cells that meet several conditions',
  'DSUM': 'Adds the numbers in a field of database records that match the criteria',
  'DAVERAGE': 'Averages a field of database records that match the criteria',
  'DCOUNT': 'Counts the cells with numbers in a field of matching database records',
  'DCOUNTA': 'Counts the nonblank cells in a field of matching database records',
  'DMAX': 'Largest number in a field of matching database records',
  'DMIN': 'Smallest number in a field of matching database records',
  'DGET': 'The single value of a field that matches the criteria',
  'DPRODUCT': 'Multiplies the numbers in a field of matching database records',
  'DSTDEV': 'Standard deviation of a sample from a field of matching records',
  'DSTDEVP': 'Standard deviation of the whole population of matching records',
  'DVAR': 'Variance of a sample from a field of matching records',
  'DVARP': 'Variance of the whole population of matching records',
  'AVERAGEIF': 'Averages cells that meet a condition',
  'IF': 'Returns one value if TRUE, another if FALSE',
  'IFS': 'Returns the value of the first TRUE condition',
  'IFERROR': 'Returns a value if the formula is an error',
  'AND': 'TRUE if all arguments are TRUE',
  'OR': 'TRUE if any argument is TRUE',
  'NOT': 'Reverses a logical value',
  'VLOOKUP': 'Looks up a value in the first column of a table',
  'HLOOKUP': 'Looks up a value in the first row of a table',
  'XLOOKUP': 'Looks up a value and returns the matching item',
  'INDEX': 'Returns the value at a row and column of a range',
  'MATCH': 'Returns the position of a value in a range',
  'ROUND': 'Rounds a number to given digits',
  'ROUNDUP': 'Rounds a number away from zero',
  'ROUNDDOWN': 'Rounds a number toward zero',
  'ABS': 'Returns the absolute value',
  'POWER': 'Raises a number to a power',
  'SQRT': 'Returns the square root',
  'INT': 'Rounds down to the nearest integer',
  'MOD': 'Returns the remainder after division',
  'PI': 'Returns the value of pi',
  'LEN': 'Returns the number of characters',
  'UPPER': 'Converts text to uppercase',
  'LOWER': 'Converts text to lowercase',
  'TRIM': 'Removes extra spaces',
  'LEFT': 'Returns the first characters of a text',
  'RIGHT': 'Returns the last characters of a text',
  'MID': 'Returns characters from the middle of a text',
  'CONCAT': 'Joins several text items',
  'CONCATENATE': 'Joins several text items',
  'SUBSTITUTE': 'Replaces text in a text',
  'TEXT': 'Formats a number as text',
  'VALUE': 'Converts text to a number',
  'TODAY': 'Returns today\'s date',
  'NOW': 'Returns the current date and time',
  'DATE': 'Returns a date from year, month and day',
  'YEAR': 'Returns the year of a date',
  'MONTH': 'Returns the month of a date',
  'DAY': 'Returns the day of a date',
  'ISBLANK': 'TRUE if the cell is empty',
  'ISNUMBER': 'TRUE if the value is a number',
  'ISTEXT': 'TRUE if the value is text',
  'ISERROR': 'TRUE if the value is an error',
  'NA': 'Returns the #N/A error',
  'PMT': 'Payment for a loan with constant payments and rate',
  'IPMT': 'Interest part of a loan payment',
  'PPMT': 'Principal part of a loan payment',
  'FV': 'Future value of an investment',
  'PV': 'Present value of an investment',
  'NPV': 'Net present value of cash flows',
  'XNPV': 'Net present value of dated cash flows',
  'IRR': 'Internal rate of return of cash flows',
  'XIRR': 'Internal rate of return of dated cash flows',
  'RATE': 'Interest rate per period of an annuity',
  'NPER': 'Number of periods of an investment',
  'SLN': 'Straight-line depreciation',
  'SYD': 'Sum-of-years digits depreciation',
  'DB': 'Fixed-declining balance depreciation',
  'DDB': 'Double-declining balance depreciation',
  'EFFECT': 'Effective annual interest rate',
  'NOMINAL': 'Nominal annual interest rate',
  'AVERAGEIFS': 'Averages cells that meet several conditions',
  'MAXIFS': 'Largest value among cells that meet conditions',
  'MINIFS': 'Smallest value among cells that meet conditions',
  'STDEV': 'Standard deviation of a sample',
  'STDEV.S': 'Standard deviation of a sample',
  'STDEV.P': 'Standard deviation of a population',
  'STDEVP': 'Standard deviation of a population',
  'VAR': 'Variance of a sample',
  'VAR.S': 'Variance of a sample',
  'VAR.P': 'Variance of a population',
  'VARP': 'Variance of a population',
  'RANK': 'Rank of a number in a list',
  'RANK.EQ': 'Rank of a number in a list',
  'RANK.AVG': 'Rank of a number, ties averaged',
  'LARGE': 'k-th largest value',
  'SMALL': 'k-th smallest value',
  'MODE': 'Most frequent value',
  'AVERAGEA': 'Average counting text as 0',
  'SUMSQ': 'Sum of squares',
  'SUBTOTAL': 'Subtotal that can skip hidden rows',
  'CEILING': 'Rounds up to a multiple',
  'CEILING.MATH': 'Rounds up to a multiple',
  'FLOOR': 'Rounds down to a multiple',
  'FLOOR.MATH': 'Rounds down to a multiple',
  'MROUND': 'Rounds to the nearest multiple',
  'TRUNC': 'Truncates a number',
  'EVEN': 'Rounds up to an even integer',
  'ODD': 'Rounds up to an odd integer',
  'SIGN': 'Sign of a number',
  'LN': 'Natural logarithm',
  'LOG': 'Logarithm to a base',
  'LOG10': 'Base-10 logarithm',
  'EXP': 'e raised to a power',
  'QUOTIENT': 'Integer part of a division',
  'FACT': 'Factorial',
  'RAND': 'Random number between 0 and 1',
  'RANDBETWEEN': 'Random integer between two numbers',
  'IFNA': 'Value if the formula returns #N/A',
  'CHOOSE': 'Picks a value from a list by index',
  'SWITCH': 'Matches a value against a list',
  'XOR': 'TRUE if an odd number of arguments are TRUE',
  'INDIRECT': 'Reference given by a text',
  'OFFSET': 'Reference offset from a starting cell',
  'ROW': 'Row number of a reference',
  'COLUMN': 'Column number of a reference',
  'ROWS': 'Number of rows in a reference',
  'COLUMNS': 'Number of columns in a reference',
  'UNIQUE': 'Unique values of a range',
  'FIND': 'Position of a text (case-sensitive)',
  'SEARCH': 'Position of a text (wildcards allowed)',
  'REPLACE': 'Replaces part of a text by position',
  'PROPER': 'Capitalizes each word',
  'REPT': 'Repeats a text',
  'TEXTJOIN': 'Joins texts with a delimiter',
  'EXACT': 'TRUE if two texts are identical',
  'CHAR': 'Character of a code',
  'CODE': 'Code of the first character',
  'CLEAN': 'Removes non-printable characters',
  'FIXED': 'Number as text with fixed decimals',
  'DOLLAR': 'Number as currency text',
  'T': 'Text of a value, else empty',
  'N': 'Number of a value',
  'ISNA': 'TRUE if the value is #N/A',
  'ISERR': 'TRUE if an error other than #N/A',
  'ISLOGICAL': 'TRUE if the value is logical',
  'ISNONTEXT': 'TRUE if the value is not text',
  'ISEVEN': 'TRUE if the number is even',
  'ISODD': 'TRUE if the number is odd',
  'ISFORMULA': 'TRUE if the cell has a formula',
  'EOMONTH': 'Last day of a month before or after a date',
  'EDATE': 'Date a number of months away',
  'DATEDIF': 'Days, months or years between two dates',
  'WEEKDAY': 'Day of the week of a date',
  'WEEKNUM': 'Week number of a date',
  'ISOWEEKNUM': 'ISO week number of a date',
  'NETWORKDAYS': 'Working days between two dates',
  'WORKDAY': 'Date a number of working days away',
  'DAYS': 'Days between two dates',
  'DAYS360': 'Days between dates on a 360-day year',
  'YEARFRAC': 'Fraction of a year between two dates',
  'HOUR': 'Hour of a time',
  'MINUTE': 'Minute of a time',
  'SECOND': 'Second of a time',
  'TIME': 'Time from hour, minute and second',
  'DATEVALUE': 'Date serial of a date text',
};

const Set<String> _volatileFunctions = {'TODAY', 'NOW', 'INDIRECT', 'OFFSET', 'RAND', 'RANDBETWEEN'};

// ---------------------------------------------------------------------------
// Tokenizer
// ---------------------------------------------------------------------------

enum _T { number, string, boolean, error, ref, colRange, ident, op, lparen, rparen, comma, end }

class _Token {
  _Token(this.type, this.text, this.start, this.end, {this.sheet});

  final _T type;
  final String text;
  final int start;
  final int end;

  /// Sheet prefix (without `!` and quotes) for ref tokens.
  final String? sheet;
}

final RegExp _errorLiteral = RegExp(r'#(DIV/0!|VALUE!|REF!|NAME\?|N/A|NUM!|NULL!)', caseSensitive: false);
final RegExp _sheetPrefix = RegExp(r"('(?:[^']|'')+'|[A-Za-z_\u0080-\uFFFF][\w.\u0080-\uFFFF]*)!");
final RegExp _cellRefRe = RegExp(r'\$?[A-Za-z]{1,3}\$?\d+');
final RegExp _colRangeRe = RegExp(r'\$?[A-Za-z]{1,3}:\$?[A-Za-z]{1,3}');
final RegExp _numberRe = RegExp(r'(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?');
final RegExp _identRe = RegExp(r'[A-Za-z_\\\u0080-\uFFFF][\w.\u0080-\uFFFF]*');

bool _isWordChar(String s, int i) {
  if (i >= s.length) return false;
  final c = s.codeUnitAt(i);
  return (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95 ||
      c == 46 ||
      c > 127;
}

List<_Token> _tokenize(String src) {
  final tokens = <_Token>[];
  var i = 0;
  while (i < src.length) {
    final ch = src[i];
    if (ch == ' ' || ch == '\n' || ch == '\t' || ch == '\r') {
      i++;
      continue;
    }
    if (ch == '"') {
      final buffer = StringBuffer();
      var j = i + 1;
      var closed = false;
      while (j < src.length) {
        if (src[j] == '"') {
          if (j + 1 < src.length && src[j + 1] == '"') {
            buffer.write('"');
            j += 2;
            continue;
          }
          closed = true;
          j++;
          break;
        }
        buffer.write(src[j]);
        j++;
      }
      if (!closed) throw const FormatException('unterminated string');
      tokens.add(_Token(_T.string, buffer.toString(), i, j));
      i = j;
      continue;
    }
    if (ch == '#') {
      final m = _errorLiteral.matchAsPrefix(src, i);
      if (m == null) throw const FormatException('bad error literal');
      tokens.add(_Token(_T.error, m.group(0)!.toUpperCase(), i, m.end));
      i = m.end;
      continue;
    }
    // Sheet-qualified reference: Sheet1!A1, 'My Sheet'!A:A
    final sheetMatch = _sheetPrefix.matchAsPrefix(src, i);
    if (sheetMatch != null) {
      var sheet = sheetMatch.group(1)!;
      if (sheet.startsWith("'")) {
        sheet = sheet.substring(1, sheet.length - 1).replaceAll("''", "'");
      }
      final at = sheetMatch.end;
      final col = _colRangeRe.matchAsPrefix(src, at);
      if (col != null && !_isWordChar(src, col.end)) {
        tokens.add(_Token(_T.colRange, col.group(0)!, i, col.end, sheet: sheet));
        i = col.end;
        continue;
      }
      final cell = _cellRefRe.matchAsPrefix(src, at);
      if (cell != null && !_isWordChar(src, cell.end)) {
        tokens.add(_Token(_T.ref, cell.group(0)!, i, cell.end, sheet: sheet));
        i = cell.end;
        continue;
      }
      // A sheet-qualified name; treat as #REF! to stay safe.
      throw const UnsupportedFormulaException('sheet-qualified name');
    }
    final col = _colRangeRe.matchAsPrefix(src, i);
    if (col != null && !_isWordChar(src, col.end)) {
      tokens.add(_Token(_T.colRange, col.group(0)!, i, col.end));
      i = col.end;
      continue;
    }
    final cell = _cellRefRe.matchAsPrefix(src, i);
    if (cell != null &&
        !_isWordChar(src, cell.end) &&
        !(cell.end < src.length && src[cell.end] == '(')) {
      tokens.add(_Token(_T.ref, cell.group(0)!, i, cell.end));
      i = cell.end;
      continue;
    }
    final number = _numberRe.matchAsPrefix(src, i);
    if (number != null && (ch == '.' || (ch.codeUnitAt(0) >= 48 && ch.codeUnitAt(0) <= 57))) {
      tokens.add(_Token(_T.number, number.group(0)!, i, number.end));
      i = number.end;
      continue;
    }
    final ident = _identRe.matchAsPrefix(src, i);
    if (ident != null) {
      var text = ident.group(0)!;
      final upper = text.toUpperCase();
      final isCall = ident.end < src.length && src[ident.end] == '(';
      if (!isCall && (upper == 'TRUE' || upper == 'FALSE')) {
        tokens.add(_Token(_T.boolean, upper, i, ident.end));
      } else {
        for (final prefix in const ['_XLFN.', '_XLWS.', '_XLUDF.']) {
          if (text.toUpperCase().startsWith(prefix)) {
            text = text.substring(prefix.length);
          }
        }
        tokens.add(_Token(_T.ident, text, i, ident.end));
      }
      i = ident.end;
      continue;
    }
    if (ch == '(') {
      tokens.add(_Token(_T.lparen, ch, i, i + 1));
      i++;
      continue;
    }
    if (ch == ')') {
      tokens.add(_Token(_T.rparen, ch, i, i + 1));
      i++;
      continue;
    }
    if (ch == ',' || ch == ';') {
      tokens.add(_Token(_T.comma, ch, i, i + 1));
      i++;
      continue;
    }
    if (i + 1 < src.length) {
      final two = src.substring(i, i + 2);
      if (two == '<=' || two == '>=' || two == '<>') {
        tokens.add(_Token(_T.op, two, i, i + 2));
        i += 2;
        continue;
      }
    }
    if ('+-*/^&=<>%:'.contains(ch)) {
      tokens.add(_Token(_T.op, ch, i, i + 1));
      i++;
      continue;
    }
    throw FormatException('unexpected character $ch');
  }
  tokens.add(_Token(_T.end, '', src.length, src.length));
  return tokens;
}

// ---------------------------------------------------------------------------
// Syntax tree
// ---------------------------------------------------------------------------

abstract class _Node {}

class _Literal extends _Node {
  _Literal(this.value);
  final Object? value;
}

class _Ref extends _Node {
  _Ref(this.range, {this.wholeColumn = false});
  final CellRangeRef range;
  final bool wholeColumn;
}

class _NameNode extends _Node {
  _NameNode(this.name);
  final String name;
}

class _Unary extends _Node {
  _Unary(this.op, this.operand);
  final String op;
  final _Node operand;
}

class _Binary extends _Node {
  _Binary(this.op, this.left, this.right);
  final String op;
  final _Node left;
  final _Node right;
}

class _Call extends _Node {
  _Call(this.name, this.args);
  final String name;
  final List<_Node> args;
}

class _Parser {
  _Parser(this.tokens);

  final List<_Token> tokens;
  int pos = 0;

  _Token get peek => tokens[pos];
  _Token next() => tokens[pos++];

  bool _isOp(String text) => peek.type == _T.op && peek.text == text;

  _Node parse() {
    final node = _comparison();
    if (peek.type != _T.end) throw const FormatException('unexpected token');
    return node;
  }

  _Node _comparison() {
    var left = _concat();
    while (peek.type == _T.op &&
        const ['=', '<>', '<', '>', '<=', '>='].contains(peek.text)) {
      final op = next().text;
      left = _Binary(op, left, _concat());
    }
    return left;
  }

  _Node _concat() {
    var left = _additive();
    while (_isOp('&')) {
      next();
      left = _Binary('&', left, _additive());
    }
    return left;
  }

  _Node _additive() {
    var left = _multiplicative();
    while (_isOp('+') || _isOp('-')) {
      final op = next().text;
      left = _Binary(op, left, _multiplicative());
    }
    return left;
  }

  _Node _multiplicative() {
    var left = _power();
    while (_isOp('*') || _isOp('/')) {
      final op = next().text;
      left = _Binary(op, left, _power());
    }
    return left;
  }

  _Node _power() {
    var left = _percent();
    while (_isOp('^')) {
      next();
      left = _Binary('^', left, _percent());
    }
    return left;
  }

  _Node _percent() {
    var node = _unary();
    while (_isOp('%')) {
      next();
      node = _Binary('/', node, _Literal(100.0));
    }
    return node;
  }

  _Node _unary() {
    if (_isOp('-')) {
      next();
      return _Unary('-', _unary());
    }
    if (_isOp('+')) {
      next();
      return _unary();
    }
    return _primary();
  }

  _Node _primary() {
    final token = next();
    switch (token.type) {
      case _T.number:
        return _Literal(double.parse(token.text));
      case _T.string:
        return _Literal(token.text);
      case _T.boolean:
        return _Literal(token.text == 'TRUE');
      case _T.error:
        return _Literal(FormulaError(token.text));
      case _T.colRange:
        final parts = token.text.replaceAll(r'$', '').split(':');
        final a = columnIndex(parts[0]);
        final b = columnIndex(parts[1]);
        return _Ref(
          CellRangeRef(token.sheet, 0, math.min(a, b), 1048575, math.max(a, b)),
          wholeColumn: true,
        );
      case _T.ref:
        final start = parseCellName(token.text)!;
        var range = CellRangeRef(token.sheet, start.$1, start.$2, start.$1, start.$2);
        if (_isOp(':') && tokens[pos + 1].type == _T.ref) {
          next();
          final endToken = next();
          final end = parseCellName(endToken.text)!;
          range = CellRangeRef(
            token.sheet ?? endToken.sheet,
            math.min(start.$1, end.$1),
            math.min(start.$2, end.$2),
            math.max(start.$1, end.$1),
            math.max(start.$2, end.$2),
          );
        }
        return _Ref(range);
      case _T.ident:
        if (peek.type == _T.lparen) {
          next();
          final args = <_Node>[];
          if (peek.type != _T.rparen) {
            while (true) {
              if (peek.type == _T.comma || peek.type == _T.rparen) {
                args.add(_Literal(null)); // empty argument
              } else {
                args.add(_comparison());
              }
              if (peek.type == _T.comma) {
                next();
                continue;
              }
              break;
            }
          }
          if (next().type != _T.rparen) throw const FormatException('missing )');
          return _Call(token.text.toUpperCase(), args);
        }
        return _NameNode(token.text);
      case _T.lparen:
        final inner = _comparison();
        if (next().type != _T.rparen) throw const FormatException('missing )');
        return inner;
      default:
        throw const FormatException('unexpected token');
    }
  }
}

final Map<String, _Node> _parseCache = <String, _Node>{};

_Node _parse(String formula) {
  var text = formula.trim();
  if (text.startsWith('=')) text = text.substring(1);
  final cached = _parseCache[text];
  if (cached != null) return cached;
  final node = _Parser(_tokenize(text)).parse();
  if (_parseCache.length > 4000) _parseCache.clear();
  _parseCache[text] = node;
  return node;
}

// ---------------------------------------------------------------------------
// Public analysis helpers
// ---------------------------------------------------------------------------

/// What a formula reads: its referenced ranges and whether it must always be
/// recalculated (TODAY/NOW, defined names).
class FormulaDependencies {
  const FormulaDependencies(this.ranges, this.volatile);

  final List<CellRangeRef> ranges;
  final bool volatile;
}

/// Collects the references a formula reads. Returns volatile with no ranges
/// when the formula cannot be parsed.
FormulaDependencies formulaDependencies(String formula) {
  try {
    final node = _parse(formula);
    final ranges = <CellRangeRef>[];
    var volatile = false;
    void walk(_Node n) {
      if (n is _Ref) {
        ranges.add(n.range);
      } else if (n is _NameNode) {
        volatile = true;
      } else if (n is _Unary) {
        walk(n.operand);
      } else if (n is _Binary) {
        walk(n.left);
        walk(n.right);
      } else if (n is _Call) {
        if (_volatileFunctions.contains(n.name)) volatile = true;
        n.args.forEach(walk);
      }
    }

    walk(node);
    return FormulaDependencies(ranges, volatile);
  } catch (_) {
    return const FormulaDependencies([], true);
  }
}

/// True when the formula text parses.
bool isValidFormula(String formula) {
  try {
    _parse(formula);
    return true;
  } catch (_) {
    return false;
  }
}

/// Moves the relative references of a formula by [rows] and [columns], as
/// Excel does when a formula is copied. References that fall off the sheet
/// become `#REF!`. The text outside references is kept as typed.
String shiftFormula(String formula, int rows, int columns) {
  final hasEq = formula.trimLeft().startsWith('=');
  final body = hasEq ? formula.trimLeft().substring(1) : formula;
  List<_Token> tokens;
  try {
    tokens = _tokenize(body);
  } catch (_) {
    return formula;
  }
  final out = StringBuffer();
  var cursor = 0;
  for (final token in tokens) {
    if (token.type != _T.ref && token.type != _T.colRange) continue;
    // Keep any sheet prefix; only rewrite the address after it.
    final addressStart = token.end - token.text.length;
    out.write(body.substring(cursor, addressStart));
    out.write(token.type == _T.ref
        ? _shiftCell(token.text, rows, columns)
        : _shiftColumns(token.text, columns));
    cursor = token.end;
  }
  out.write(body.substring(cursor));
  return '${hasEq ? '=' : ''}$out';
}

String _shiftCell(String ref, int rows, int columns) {
  final m = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)(\d+)$').firstMatch(ref)!;
  var column = columnIndex(m.group(2)!);
  var row = int.parse(m.group(4)!) - 1;
  if (m.group(1)!.isEmpty) column += columns;
  if (m.group(3)!.isEmpty) row += rows;
  if (row < 0 || column < 0) return '#REF!';
  return '${m.group(1)}${columnName(column)}${m.group(3)}${row + 1}';
}

String _shiftColumns(String text, int columns) {
  final parts = text.split(':');
  final shifted = <String>[];
  for (final part in parts) {
    final abs = part.startsWith(r'$');
    var column = columnIndex(part.replaceAll(r'$', ''));
    if (!abs) column += columns;
    if (column < 0) return '#REF!';
    shifted.add('${abs ? r'$' : ''}${columnName(column)}');
  }
  return shifted.join(':');
}

/// Adjusts references after rows or columns were inserted or deleted, as
/// Excel does: references at or after [at] move by [count] (negative =
/// deleted), ranges grow or shrink, and references to deleted cells become
/// `#REF!`. Only references to [sheet] are changed; references without a
/// sheet prefix count as [sheet] when [onSheet] is true. Absolute and
/// relative references both move. Works with or without a leading `=`.
String adjustReferences(
  String formula, {
  required String sheet,
  required bool onSheet,
  required bool rows,
  required int at,
  required int count,
  (int, int)? band,
}) {
  if (count == 0) return formula;
  final hasEq = formula.trimLeft().startsWith('=');
  // With a band (Insert/Delete Cells), only references whose perpendicular
  // span lies inside it move.
  bool inBand(int lo, int hi) => band == null || (lo >= band.$1 && hi <= band.$2);
  final body = hasEq ? formula.trimLeft().substring(1) : formula;
  List<_Token> tokens;
  try {
    tokens = _tokenize(body);
  } catch (_) {
    return formula;
  }
  bool applies(String? tokenSheet) =>
      tokenSheet == null ? onSheet : tokenSheet.toLowerCase() == sheet.toLowerCase();

  // Moves one index; returns null when it was deleted.
  int? move(int index) {
    if (count > 0) return index >= at ? index + count : index;
    final end = at - count; // first index after the deleted block
    if (index < at) return index;
    if (index < end) return null;
    return index + count;
  }

  // Moves an inclusive span; returns null when fully deleted.
  (int, int)? moveSpan(int a, int b) {
    if (count > 0) {
      if (a >= at) return (a + count, b + count);
      if (b >= at) return (a, b + count);
      return (a, b);
    }
    final end = at - count;
    if (a >= at && b < end) return null;
    final na = a < at ? a : (a < end ? at : a + count);
    final nb = b < at ? b : (b < end ? at - 1 : b + count);
    return (na, nb);
  }

  String cellText(String dollarCol, int column, String dollarRow, int row) =>
      '$dollarCol${columnName(column)}$dollarRow${row + 1}';

  final out = StringBuffer();
  var cursor = 0;
  var i = 0;
  while (i < tokens.length) {
    final t = tokens[i];
    if (t.type == _T.ref && applies(t.sheet)) {
      final addressStart = t.end - t.text.length;
      // A range: ref ':' ref
      _Token? second;
      if (i + 2 < tokens.length &&
          tokens[i + 1].type == _T.op &&
          tokens[i + 1].text == ':' &&
          tokens[i + 2].type == _T.ref &&
          tokens[i + 2].sheet == null) {
        second = tokens[i + 2];
      }
      final m1 = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)(\d+)$').firstMatch(t.text)!;
      final c1 = columnIndex(m1.group(2)!), r1 = int.parse(m1.group(4)!) - 1;
      if (second == null && !inBand(rows ? c1 : r1, rows ? c1 : r1)) {
        i++;
        continue;
      }
      if (second == null) {
        final moved = move(rows ? r1 : c1);
        out.write(body.substring(cursor, moved == null ? t.start : addressStart));
        if (moved == null) {
          out.write('#REF!');
        } else {
          out.write(rows
              ? cellText(m1.group(1)!, c1, m1.group(3)!, moved)
              : cellText(m1.group(1)!, moved, m1.group(3)!, r1));
        }
        cursor = t.end;
        i++;
        continue;
      }
      final m2 = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)(\d+)$').firstMatch(second.text)!;
      final c2 = columnIndex(m2.group(2)!), r2 = int.parse(m2.group(4)!) - 1;
      if (!(rows ? inBand(math.min(c1, c2), math.max(c1, c2)) : inBand(math.min(r1, r2), math.max(r1, r2)))) {
        i += 3;
        continue;
      }
      final span = rows ? moveSpan(math.min(r1, r2), math.max(r1, r2)) : moveSpan(math.min(c1, c2), math.max(c1, c2));
      if (span == null) {
        out.write(body.substring(cursor, t.start));
        out.write('#REF!');
      } else {
        out.write(body.substring(cursor, addressStart));
        if (rows) {
          out.write('${cellText(m1.group(1)!, c1, m1.group(3)!, span.$1)}:${cellText(m2.group(1)!, c2, m2.group(3)!, span.$2)}');
        } else {
          out.write('${cellText(m1.group(1)!, span.$1, m1.group(3)!, r1)}:${cellText(m2.group(1)!, span.$2, m2.group(3)!, r2)}');
        }
      }
      cursor = second.end;
      i += 3;
      continue;
    }
    if (t.type == _T.colRange && !rows && band == null && applies(t.sheet)) {
      final addressStart = t.end - t.text.length;
      final parts = t.text.split(':');
      final a = columnIndex(parts[0].replaceAll(r'$', ''));
      final b = columnIndex(parts[1].replaceAll(r'$', ''));
      final span = moveSpan(math.min(a, b), math.max(a, b));
      if (span == null) {
        out.write(body.substring(cursor, t.start));
        out.write('#REF!');
      } else {
        out.write(body.substring(cursor, addressStart));
        final d1 = parts[0].startsWith(r'$') ? r'$' : '';
        final d2 = parts[1].startsWith(r'$') ? r'$' : '';
        out.write('$d1${columnName(span.$1)}:$d2${columnName(span.$2)}');
      }
      cursor = t.end;
      i++;
      continue;
    }
    i++;
  }
  out.write(body.substring(cursor));
  return '${hasEq ? '=' : ''}$out';
}

/// Rewrites sheet prefixes after a sheet was renamed ([newName]) or deleted
/// ([newName] null: references become `#REF!`).
String renameSheetReferences(String formula, String oldName, String? newName) {
  final hasEq = formula.trimLeft().startsWith('=');
  final body = hasEq ? formula.trimLeft().substring(1) : formula;
  List<_Token> tokens;
  try {
    tokens = _tokenize(body);
  } catch (_) {
    return formula;
  }
  final out = StringBuffer();
  var cursor = 0;
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if ((t.type != _T.ref && t.type != _T.colRange) || t.sheet == null) continue;
    if (t.sheet!.toLowerCase() != oldName.toLowerCase()) continue;
    out.write(body.substring(cursor, t.start));
    var end = t.end;
    if (newName == null) {
      // Swallow a following ':ref' of the same range.
      if (i + 2 < tokens.length && tokens[i + 1].text == ':' && tokens[i + 2].type == _T.ref && tokens[i + 2].sheet == null) {
        end = tokens[i + 2].end;
        i += 2;
      }
      out.write('#REF!');
    } else {
      out.write('${quoteSheetName(newName)}!${t.text}');
    }
    cursor = end;
  }
  out.write(body.substring(cursor));
  return '${hasEq ? '=' : ''}$out';
}

/// A sheet name as it must appear before `!` in a formula.
String quoteSheetName(String name) {
  if (RegExp(r'^[A-Za-z_][A-Za-z0-9_.]*$').hasMatch(name) && parseCellName(name) == null) return name;
  return "'${name.replaceAll("'", "''")}'";
}

/// The cells a formula reads, as (sheet or null, range) pairs; for Trace
/// Precedents.
List<CellRangeRef> formulaReferences(String formula) => formulaDependencies(formula).ranges;

/// The function-name fragment being typed at the end of [text] (after `=`),
/// for autocomplete; `null` when the cursor is not on a function name.
String? functionPrefixAt(String text, [int? cursor]) {
  final end = cursor ?? text.length;
  if (!text.trimLeft().startsWith('=') || end <= 0) return null;
  final before = text.substring(0, end);
  // Not inside a string literal.
  if ('"'.allMatches(before).length.isOdd) return null;
  final m = RegExp(r'([A-Za-z][A-Za-z0-9.]*)$').firstMatch(before);
  if (m == null) return null;
  final start = m.start;
  if (start > 0) {
    final prev = before[start - 1];
    if (!'=(,;+-*/^&<> '.contains(prev)) return null;
  }
  final word = m.group(1)!;
  // A complete cell reference such as A1 is not a function name.
  if (RegExp(r'^[A-Za-z]{1,3}\d+$').hasMatch(word)) return null;
  return word.toUpperCase();
}

/// Function names that start with [prefix], best matches first.
List<String> suggestFunctions(String prefix, {int limit = 8}) {
  final p = prefix.toUpperCase();
  if (p.isEmpty) return const [];
  final starts = formulaFunctions.keys.where((n) => n.startsWith(p)).toList()..sort();
  final contains = formulaFunctions.keys
      .where((n) => !n.startsWith(p) && n.contains(p))
      .toList()
    ..sort();
  return [...starts, ...contains].take(limit).toList();
}

// ---------------------------------------------------------------------------
// Evaluation
// ---------------------------------------------------------------------------

/// Evaluates [formula] (with or without the leading `=`). Returns the result
/// value (never a [RangeValue]: a block result is reduced to its first cell).
/// A syntax error gives `#NAME?`. Throws [UnsupportedFormulaException] for
/// functions the engine does not know.
Object? evaluateFormula(String formula, FormulaContext context) {
  _Node node;
  try {
    node = _parse(formula);
  } on UnsupportedFormulaException {
    rethrow;
  } catch (_) {
    return FormulaError.name;
  }
  final result = _Evaluator(context).eval(node);
  final value = result is RangeValue ? result.first : result;
  return value ?? 0.0;
}

class _Evaluator {
  _Evaluator(this.ctx);

  final FormulaContext ctx;
  int _nameDepth = 0;

  Object? eval(_Node node) {
    if (node is _Literal) return node.value;
    if (node is _Ref) return _refValue(node);
    if (node is _NameNode) return _name(node.name);
    if (node is _Unary) {
      final v = eval(node.operand);
      return _map1(v, (x) {
        final n = _num(x);
        return n is double ? -n : n;
      });
    }
    if (node is _Binary) return _binary(node.op, eval(node.left), eval(node.right));
    if (node is _Call) return _call(node);
    return FormulaError.value;
  }

  Object? _name(String name) {
    final target = ctx.definedName(name);
    // Unknown names may be defined names the caller does not know about.
    if (target == null) throw UnsupportedFormulaException('name $name');
    if (_nameDepth > 8) return FormulaError.name;
    _nameDepth++;
    try {
      return eval(_parse(target));
    } catch (_) {
      return FormulaError.ref;
    } finally {
      _nameDepth--;
    }
  }

  RangeValue _readRange(CellRangeRef range, {bool wholeColumn = false}) {
    var bottom = range.bottom;
    if (wholeColumn) {
      bottom = math.min(bottom, math.max(0, ctx.usedRowCount(range.sheet) - 1));
    }
    final rows = <List<Object?>>[];
    for (var r = range.top; r <= bottom; r++) {
      final row = <Object?>[];
      for (var c = range.left; c <= range.right; c++) {
        row.add(ctx.cellValue(range.sheet, r, c));
      }
      rows.add(row);
    }
    return RangeValue(rows);
  }

  Object? _refValue(_Ref node) {
    final r = node.range;
    if (!node.wholeColumn && r.top == r.bottom && r.left == r.right) {
      return ctx.cellValue(r.sheet, r.top, r.left);
    }
    return _readRange(r, wholeColumn: node.wholeColumn);
  }

  /// An argument that must be a range (lookups, COUNTIF): refs stay ranges,
  /// anything else becomes a 1x1 or computed block.
  RangeValue _rangeArg(_Node node) {
    if (node is _Ref) return _readRange(node.range, wholeColumn: node.wholeColumn);
    final v = eval(node);
    if (v is RangeValue) return v;
    return RangeValue([
      [v],
    ]);
  }

  // ---- coercion ----

  Object _num(Object? v) {
    if (v is RangeValue) return _num(v.first);
    if (v == null) return 0.0;
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is bool) return v ? 1.0 : 0.0;
    if (v is FormulaError) return v;
    final parsed = parseNumber(v.toString());
    if (parsed != null) return parsed;
    final pct = RegExp(r'^\s*([+-]?\d+(\.\d+)?)\s*%\s*$').firstMatch(v.toString());
    if (pct != null) return double.parse(pct.group(1)!) / 100;
    return FormulaError.value;
  }

  String _text(Object? v) {
    if (v is RangeValue) return _text(v.first);
    if (v == null) return '';
    if (v is double) return formatNumber(v);
    if (v is bool) return v ? 'TRUE' : 'FALSE';
    return v.toString();
  }

  Object _bool(Object? v) {
    if (v is RangeValue) return _bool(v.first);
    if (v == null) return false;
    if (v is bool) return v;
    if (v is double) return v != 0;
    if (v is FormulaError) return v;
    final t = v.toString().trim().toUpperCase();
    if (t == 'TRUE') return true;
    if (t == 'FALSE') return false;
    return FormulaError.value;
  }

  static FormulaError? _firstError(Iterable<Object?> values) {
    for (final v in values) {
      if (v is FormulaError) return v;
    }
    return null;
  }

  Object? _map1(Object? v, Object? Function(Object? x) f) {
    if (v is RangeValue) {
      return RangeValue([
        for (final row in v.rows) [for (final x in row) f(x)],
      ]);
    }
    return f(v);
  }

  Object? _binary(String op, Object? a, Object? b) {
    if (a is RangeValue || b is RangeValue) {
      final ra = a is RangeValue ? a : null;
      final rb = b is RangeValue ? b : null;
      final h = math.max(ra?.height ?? 1, rb?.height ?? 1);
      final w = math.max(ra?.width ?? 1, rb?.width ?? 1);
      Object? pick(Object? v, RangeValue? r, int i, int j) {
        if (r == null) return v;
        final ii = r.height == 1 ? 0 : i;
        final jj = r.width == 1 ? 0 : j;
        if (ii >= r.height || jj >= r.width) return FormulaError.na;
        return r.rows[ii][jj];
      }

      return RangeValue([
        for (var i = 0; i < h; i++)
          [for (var j = 0; j < w; j++) _scalarBinary(op, pick(a, ra, i, j), pick(b, rb, i, j))],
      ]);
    }
    return _scalarBinary(op, a, b);
  }

  Object? _scalarBinary(String op, Object? a, Object? b) {
    if (a is FormulaError) return a;
    if (b is FormulaError) return b;
    switch (op) {
      case '&':
        return _text(a) + _text(b);
      case '=':
        return _compare(a, b) == 0;
      case '<>':
        return _compare(a, b) != 0;
      case '<':
        return _compare(a, b) < 0;
      case '>':
        return _compare(a, b) > 0;
      case '<=':
        return _compare(a, b) <= 0;
      case '>=':
        return _compare(a, b) >= 0;
    }
    final x = _num(a);
    if (x is FormulaError) return x;
    final y = _num(b);
    if (y is FormulaError) return y;
    final p = x as double;
    final q = y as double;
    switch (op) {
      case '+':
        return p + q;
      case '-':
        return p - q;
      case '*':
        return p * q;
      case '/':
        if (q == 0) return FormulaError.div0;
        return p / q;
      case '^':
        if (p == 0 && q < 0) return FormulaError.div0;
        final r = math.pow(p, q).toDouble();
        if (r.isNaN || r.isInfinite) return FormulaError.num;
        return r;
    }
    return FormulaError.value;
  }

  /// Excel ordering: numbers < text < logicals; text compares case-insensitively.
  /// An empty cell takes the type of the other side.
  int _compare(Object? a, Object? b) {
    if (a is RangeValue) a = a.first;
    if (b is RangeValue) b = b.first;
    int rank(Object? v) => v is double ? 0 : (v is bool ? 2 : 1);
    if (a == null && b == null) return 0;
    if (a == null) a = b is double ? 0.0 : (b is bool ? false : '');
    if (b == null) b = a is double ? 0.0 : (a is bool ? false : '');
    final ra = rank(a);
    final rb = rank(b);
    if (ra != rb) return ra.compareTo(rb);
    if (a is double && b is double) return a.compareTo(b);
    if (a is bool && b is bool) return (a ? 1 : 0).compareTo(b ? 1 : 0);
    return a.toString().toLowerCase().compareTo(b.toString().toLowerCase());
  }

  // ---- criteria (COUNTIF etc.) ----

  bool Function(Object? v) _criteria(Object? criteria) {
    if (criteria is RangeValue) criteria = criteria.first;
    if (criteria is double) {
      return (v) {
        if (v is double) return v == criteria;
        if (v is String) return parseNumber(v) == criteria;
        return false;
      };
    }
    if (criteria is bool) return (v) => v == criteria;
    var text = criteria?.toString() ?? '';
    var op = '=';
    for (final candidate in const ['<=', '>=', '<>', '<', '>', '=']) {
      if (text.startsWith(candidate)) {
        op = candidate;
        text = text.substring(candidate.length);
        break;
      }
    }
    final number = parseNumber(text);
    if (text.isEmpty) {
      if (op == '=') return (v) => v == null || (v is String && v.isEmpty);
      if (op == '<>') return (v) => !(v == null || (v is String && v.isEmpty));
    }
    if (number != null) {
      return (v) {
        final n = v is double ? v : (v is String ? parseNumber(v) : null);
        if (n == null) return op == '<>';
        switch (op) {
          case '<':
            return n < number;
          case '>':
            return n > number;
          case '<=':
            return n <= number;
          case '>=':
            return n >= number;
          case '<>':
            return n != number;
          default:
            return n == number;
        }
      };
    }
    final lower = text.toLowerCase();
    RegExp? wildcard;
    if (lower.contains('*') || lower.contains('?')) {
      final pattern = StringBuffer('^');
      for (var i = 0; i < lower.length; i++) {
        final c = lower[i];
        if (c == '~' && i + 1 < lower.length) {
          pattern.write(RegExp.escape(lower[i + 1]));
          i++;
        } else if (c == '*') {
          pattern.write('.*');
        } else if (c == '?') {
          pattern.write('.');
        } else {
          pattern.write(RegExp.escape(c));
        }
      }
      pattern.write(r'$');
      wildcard = RegExp(pattern.toString(), dotAll: true);
    }
    return (v) {
      final s = v == null ? '' : (v is bool ? (v ? 'true' : 'false') : (v is double ? formatNumber(v) : v.toString().toLowerCase()));
      final equal = wildcard != null ? wildcard.hasMatch(s) : s == lower;
      switch (op) {
        case '<>':
          return !equal;
        case '=':
          return equal;
        case '<':
          return v is String && s.compareTo(lower) < 0;
        case '>':
          return v is String && s.compareTo(lower) > 0;
        case '<=':
          return v is String && s.compareTo(lower) <= 0;
        case '>=':
          return v is String && s.compareTo(lower) >= 0;
      }
      return equal;
    };
  }

  // ---- database functions (DSUM, DCOUNT, ...) ----

  /// A database criteria cell: numbers and booleans match exactly, text
  /// without an operator matches values that begin with it (like Excel's
  /// Advanced Filter), `=text` matches exactly, and `>5`, `<>x`, wildcards
  /// work as in COUNTIF.
  bool Function(Object? v) _dbCriterion(Object? c) {
    if (c is String) {
      final t = c;
      final hasOp = RegExp(r'^(<=|>=|<>|<|>|=)').hasMatch(t);
      if (!hasOp && parseNumber(t) == null && !t.endsWith('*')) return _criteria('$t*');
    }
    return _criteria(c);
  }

  Object _database(String name, List<_Node> args) {
    final db = _rangeArg(args[0]);
    if (db.height < 1 || db.width < 1) return FormulaError.value;
    final headers = [for (final h in db.rows.first) h == null ? '' : (h is double ? formatNumber(h) : h.toString().trim().toLowerCase())];
    // Field: a column label or a 1-based column number; DCOUNT/DCOUNTA may
    // leave it out to count matching records.
    int? field;
    var criteriaArg = args.length == 3 ? args[2] : args[1];
    if (args.length == 3) {
      final f = eval(args[1]);
      final fv = f is RangeValue ? f.first : f;
      if (fv is FormulaError) return fv;
      if (fv == null || (fv is String && fv.isEmpty)) {
        if (name != 'DCOUNT' && name != 'DCOUNTA') return FormulaError.value;
      } else if (fv is double) {
        field = fv.truncate() - 1;
        if (field < 0 || field >= db.width) return FormulaError.value;
      } else {
        field = headers.indexOf(fv.toString().trim().toLowerCase());
        if (field < 0) return FormulaError.value;
      }
    }
    final criteria = _rangeArg(criteriaArg);
    if (criteria.height < 1) return FormulaError.value;
    // Each criteria row is an AND of its cells; rows are ORed.
    final rows = <List<(int, bool Function(Object?))>>[];
    for (var r = 1; r < criteria.height; r++) {
      final conds = <(int, bool Function(Object?))>[];
      for (var c = 0; c < criteria.width; c++) {
        final value = criteria.at(r, c);
        if (value == null || (value is String && value.isEmpty)) continue;
        final label = criteria.at(0, c);
        final key = label == null ? '' : (label is double ? formatNumber(label) : label.toString().trim().toLowerCase());
        final col = headers.indexOf(key);
        if (col < 0) {
          // A label that is not a database column (computed criteria) is
          // not supported: it matches nothing, like a bad label in Excel.
          conds.add((-1, (_) => false));
          continue;
        }
        conds.add((col, _dbCriterion(value)));
      }
      rows.add(conds);
    }
    bool matches(int r) {
      if (rows.isEmpty) return true;
      for (final conds in rows) {
        if (conds.every((c) => c.$1 >= 0 && c.$2(db.at(r, c.$1)))) return true;
      }
      return false;
    }

    final numbers = <double>[];
    final found = <Object?>[];
    var records = 0;
    var nonBlank = 0;
    for (var r = 1; r < db.height; r++) {
      if (!matches(r)) continue;
      records++;
      if (field == null) continue;
      final v = db.at(r, field);
      found.add(v);
      if (v != null && !(v is String && v.isEmpty)) nonBlank++;
      if (v is FormulaError && name != 'DCOUNT' && name != 'DCOUNTA' && name != 'DGET') return v;
      if (v is double) numbers.add(v);
    }
    double variance(bool sample) {
      final mean = numbers.reduce((a, b) => a + b) / numbers.length;
      final ss = numbers.fold<double>(0, (a, x) => a + (x - mean) * (x - mean));
      return ss / (sample ? numbers.length - 1 : numbers.length);
    }

    switch (name) {
      case 'DSUM':
        return numbers.fold<double>(0, (a, b) => a + b);
      case 'DAVERAGE':
        return numbers.isEmpty ? FormulaError.div0 : numbers.reduce((a, b) => a + b) / numbers.length;
      case 'DCOUNT':
        return field == null ? records.toDouble() : numbers.length.toDouble();
      case 'DCOUNTA':
        return field == null ? records.toDouble() : nonBlank.toDouble();
      case 'DMAX':
        return numbers.isEmpty ? 0.0 : numbers.reduce(math.max);
      case 'DMIN':
        return numbers.isEmpty ? 0.0 : numbers.reduce(math.min);
      case 'DPRODUCT':
        return numbers.isEmpty ? 0.0 : numbers.fold<double>(1, (a, b) => a * b);
      case 'DGET':
        if (found.isEmpty) return FormulaError.value;
        if (found.length > 1) return FormulaError.num;
        return found.first ?? 0.0;
      case 'DSTDEV':
        return numbers.length < 2 ? FormulaError.div0 : math.sqrt(variance(true));
      case 'DSTDEVP':
        return numbers.isEmpty ? FormulaError.div0 : math.sqrt(variance(false));
      case 'DVAR':
        return numbers.length < 2 ? FormulaError.div0 : variance(true);
      default:
        return numbers.isEmpty ? FormulaError.div0 : variance(false);
    }
  }

  // ---- helpers for aggregate functions ----

  /// Numbers of all arguments: numbers inside ranges only, scalars coerced.
  Object _numbers(List<_Node> args, List<double> out) {
    for (final arg in args) {
      final v = eval(arg);
      if (v is RangeValue) {
        for (final x in v.values) {
          if (x is FormulaError) return x;
          if (x is double) out.add(x);
        }
      } else {
        if (v == null && arg is _Ref) continue;
        if (v is String && arg is _Ref) continue;
        if (v is bool && arg is _Ref) continue;
        final n = _num(v);
        if (n is FormulaError) return n;
        out.add(n as double);
      }
    }
    return true;
  }

  Object? _call(_Call call) {
    final name = call.name;
    final args = call.args;
    void need(int min, [int? max]) {
      if (args.length < min || (max != null && args.length > max)) {
        throw const _ArgCount();
      }
    }

    try {
      switch (name) {
        case 'SUM':
          final nums = <double>[];
          final r = _numbers(args, nums);
          if (r is FormulaError) return r;
          return nums.fold<double>(0, (a, b) => a + b);
        case 'AVERAGE' || 'AVG':
          final nums = <double>[];
          final r = _numbers(args, nums);
          if (r is FormulaError) return r;
          if (nums.isEmpty) return FormulaError.div0;
          return nums.fold<double>(0, (a, b) => a + b) / nums.length;
        case 'COUNT':
          var count = 0;
          for (final arg in args) {
            final v = eval(arg);
            if (v is RangeValue) {
              count += v.values.whereType<double>().length;
            } else if (v is double || (v is String && arg is! _Ref && parseNumber(v) != null) || (v is bool && arg is! _Ref)) {
              count++;
            }
          }
          return count.toDouble();
        case 'COUNTA':
          var count = 0;
          for (final arg in args) {
            final v = eval(arg);
            if (v is RangeValue) {
              count += v.values.where((x) => x != null && x != '').length;
            } else if (v != null) {
              count++;
            }
          }
          return count.toDouble();
        case 'COUNTBLANK':
          need(1, 1);
          return _rangeArg(args[0]).values.where((x) => x == null || x == '').length.toDouble();
        case 'MIN' || 'MAX':
          final nums = <double>[];
          final r = _numbers(args, nums);
          if (r is FormulaError) return r;
          if (nums.isEmpty) return 0.0;
          return name == 'MIN' ? nums.reduce(math.min) : nums.reduce(math.max);
        case 'MEDIAN':
          final nums = <double>[];
          final r = _numbers(args, nums);
          if (r is FormulaError) return r;
          if (nums.isEmpty) return FormulaError.num;
          nums.sort();
          final mid = nums.length ~/ 2;
          return nums.length.isOdd ? nums[mid] : (nums[mid - 1] + nums[mid]) / 2;
        case 'PRODUCT':
          final nums = <double>[];
          final r = _numbers(args, nums);
          if (r is FormulaError) return r;
          if (nums.isEmpty) return 0.0;
          return nums.fold<double>(1, (a, b) => a * b);
        case 'SUMPRODUCT':
          need(1);
          final arrays = [for (final a in args) _rangeArg(a)];
          final h = arrays.first.height;
          final w = arrays.first.width;
          for (final a in arrays) {
            if (a.height != h || a.width != w) return FormulaError.value;
          }
          var total = 0.0;
          for (var i = 0; i < h; i++) {
            for (var j = 0; j < w; j++) {
              var product = 1.0;
              for (final a in arrays) {
                final x = a.rows[i][j];
                if (x is FormulaError) return x;
                product *= x is double ? x : (x is bool ? (x ? 1 : 0) : 0);
              }
              total += product;
            }
          }
          return total;
        case 'DSUM' || 'DAVERAGE' || 'DCOUNT' || 'DCOUNTA' || 'DMAX' || 'DMIN' || 'DGET' || 'DPRODUCT' || 'DSTDEV' || 'DSTDEVP' || 'DVAR' || 'DVARP':
          need(name == 'DCOUNT' || name == 'DCOUNTA' ? 2 : 3, 3);
          return _database(name, args);
        case 'COUNTIF':
          need(2, 2);
          final test = _criteria(eval(args[1]));
          return _rangeArg(args[0]).values.where(test).length.toDouble();
        case 'SUMIF' || 'AVERAGEIF':
          need(2, 3);
          final range = _rangeArg(args[0]);
          final test = _criteria(eval(args[1]));
          final sumRange = args.length == 3 ? _rangeArg(args[2]) : range;
          var total = 0.0;
          var count = 0;
          for (var i = 0; i < range.height; i++) {
            for (var j = 0; j < range.width; j++) {
              if (!test(range.rows[i][j])) continue;
              final x = sumRange.at(i, j);
              if (x is FormulaError) return x;
              if (x is double) {
                total += x;
                count++;
              }
            }
          }
          if (name == 'AVERAGEIF') {
            return count == 0 ? FormulaError.div0 : total / count;
          }
          return total;
        case 'COUNTIFS' || 'SUMIFS':
          final isSum = name == 'SUMIFS';
          final offset = isSum ? 1 : 0;
          if (args.length < 2 + offset || (args.length - offset).isOdd) {
            throw const _ArgCount();
          }
          final target = isSum ? _rangeArg(args[0]) : null;
          final pairs = <(RangeValue, bool Function(Object?))>[];
          for (var k = offset; k < args.length; k += 2) {
            pairs.add((_rangeArg(args[k]), _criteria(eval(args[k + 1]))));
          }
          final h = pairs.first.$1.height;
          final w = pairs.first.$1.width;
          for (final p in pairs) {
            if (p.$1.height != h || p.$1.width != w) return FormulaError.value;
          }
          var total = 0.0;
          var count = 0;
          for (var i = 0; i < h; i++) {
            for (var j = 0; j < w; j++) {
              if (!pairs.every((p) => p.$2(p.$1.rows[i][j]))) continue;
              count++;
              if (target != null) {
                final x = target.at(i, j);
                if (x is FormulaError) return x;
                if (x is double) total += x;
              }
            }
          }
          return isSum ? total : count.toDouble();
        case 'IF':
          need(1, 3);
          final cond = _bool(eval(args[0]));
          if (cond is FormulaError) return cond;
          if (cond == true) return args.length > 1 ? (eval(args[1]) ?? 0.0) : true;
          return args.length > 2 ? (eval(args[2]) ?? 0.0) : false;
        case 'IFS':
          if (args.isEmpty || args.length.isOdd) throw const _ArgCount();
          for (var k = 0; k < args.length; k += 2) {
            final cond = _bool(eval(args[k]));
            if (cond is FormulaError) return cond;
            if (cond == true) return eval(args[k + 1]) ?? 0.0;
          }
          return FormulaError.na;
        case 'IFERROR':
          need(2, 2);
          final v = eval(args[0]);
          final first = v is RangeValue ? v.first : v;
          if (first is FormulaError) return eval(args[1]) ?? 0.0;
          return v;
        case 'AND' || 'OR':
          need(1);
          bool? result;
          for (final arg in args) {
            final v = eval(arg);
            final items = v is RangeValue ? v.values.where((x) => x is bool || x is double) : [v];
            for (final x in items) {
              final b = _bool(x);
              if (b is FormulaError) return b;
              final value = b as bool;
              result = result == null ? value : (name == 'AND' ? result && value : result || value);
            }
          }
          return result ?? FormulaError.value;
        case 'NOT':
          need(1, 1);
          final b = _bool(eval(args[0]));
          return b is bool ? !b : b;
        case 'VLOOKUP' || 'HLOOKUP':
          need(3, 4);
          final key = _scalar(eval(args[0]));
          if (key is FormulaError) return key;
          var table = _rangeArg(args[1]);
          if (name == 'HLOOKUP') table = _transpose(table);
          final index = _num(eval(args[2]));
          if (index is FormulaError) return index;
          final col = (index as double).toInt() - 1;
          if (col < 0) return FormulaError.value;
          if (col >= table.width) return FormulaError.ref;
          var approx = true;
          if (args.length == 4) {
            final b = _bool(eval(args[3]));
            if (b is FormulaError) return b;
            approx = b as bool;
          }
          final firstColumn = [for (final row in table.rows) row.isEmpty ? null : row[0]];
          final hit = approx ? _approxMatch(firstColumn, key) : _exactMatch(firstColumn, key);
          if (hit < 0) return FormulaError.na;
          return table.rows[hit][col];
        case 'MATCH':
          need(2, 3);
          final key = _scalar(eval(args[0]));
          if (key is FormulaError) return key;
          final range = _rangeArg(args[1]);
          final list = range.height == 1 ? range.rows.first : [for (final row in range.rows) row.isEmpty ? null : row[0]];
          var type = 1;
          if (args.length == 3) {
            final t = _num(eval(args[2]));
            if (t is FormulaError) return t;
            type = (t as double).toInt();
          }
          final int hit;
          if (type == 0) {
            hit = _exactMatch(list, key);
          } else if (type > 0) {
            hit = _approxMatch(list, key);
          } else {
            hit = _approxMatchDescending(list, key);
          }
          return hit < 0 ? FormulaError.na : (hit + 1).toDouble();
        case 'INDEX':
          need(2, 3);
          final range = _rangeArg(args[0]);
          final rn = _num(eval(args[1]));
          if (rn is FormulaError) return rn;
          var row = (rn as double).toInt();
          var col = 1;
          if (args.length == 3) {
            final cn = _num(eval(args[2]));
            if (cn is FormulaError) return cn;
            col = (cn as double).toInt();
          } else if (range.height == 1) {
            col = row;
            row = 1;
          }
          if (row < 0 || col < 0) return FormulaError.value;
          if (row == 0 && col == 0) return range;
          if (row == 0) {
            if (col > range.width) return FormulaError.ref;
            return RangeValue([for (final r in range.rows) [r[col - 1]]]);
          }
          if (col == 0) {
            if (row > range.height) return FormulaError.ref;
            return RangeValue([range.rows[row - 1]]);
          }
          if (row > range.height || col > range.width) return FormulaError.ref;
          return range.rows[row - 1][col - 1];
        case 'XLOOKUP':
          need(3, 6);
          final key = _scalar(eval(args[0]));
          if (key is FormulaError) return key;
          final lookup = _rangeArg(args[1]);
          final result = _rangeArg(args[2]);
          final vertical = lookup.width == 1;
          final list = vertical ? [for (final row in lookup.rows) row[0]] : lookup.rows.first;
          final hit = _exactMatch(list, key);
          if (hit < 0) {
            if (args.length >= 4 && !(args[3] is _Literal && (args[3] as _Literal).value == null)) {
              return eval(args[3]);
            }
            return FormulaError.na;
          }
          if (vertical) {
            if (hit >= result.height) return FormulaError.value;
            return result.width == 1 ? result.rows[hit][0] : RangeValue([result.rows[hit]]);
          }
          if (hit >= result.width) return FormulaError.value;
          return result.height == 1 ? result.rows[0][hit] : RangeValue([for (final r in result.rows) [r[hit]]]);
        case 'ROUND' || 'ROUNDUP' || 'ROUNDDOWN':
          need(1, 2);
          final n = _num(eval(args[0]));
          if (n is FormulaError) return n;
          var digits = 0;
          if (args.length == 2) {
            final d = _num(eval(args[1]));
            if (d is FormulaError) return d;
            digits = (d as double).toInt();
          }
          return _round(n as double, digits, name);
        case 'ABS' || 'SQRT' || 'INT':
          need(1, 1);
          return _map1(eval(args[0]), (x) {
            final n = _num(x);
            if (n is FormulaError) return n;
            final v = n as double;
            if (name == 'ABS') return v.abs();
            if (name == 'INT') return v.floorToDouble();
            if (v < 0) return FormulaError.num;
            return math.sqrt(v);
          });
        case 'POWER':
          need(2, 2);
          return _scalarBinary('^', _scalar(eval(args[0])), _scalar(eval(args[1])));
        case 'MOD':
          need(2, 2);
          final a = _num(eval(args[0]));
          if (a is FormulaError) return a;
          final b = _num(eval(args[1]));
          if (b is FormulaError) return b;
          final p = a as double;
          final q = b as double;
          if (q == 0) return FormulaError.div0;
          return p - q * (p / q).floorToDouble();
        case 'PI':
          need(0, 0);
          return math.pi;
        case 'LEN':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          if (v is FormulaError) return v;
          return _text(v).length.toDouble();
        case 'UPPER' || 'LOWER' || 'TRIM':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          if (v is FormulaError) return v;
          final t = _text(v);
          if (name == 'UPPER') return t.toUpperCase();
          if (name == 'LOWER') return t.toLowerCase();
          return t.trim().replaceAll(RegExp(r' {2,}'), ' ');
        case 'LEFT' || 'RIGHT':
          need(1, 2);
          final v = _scalar(eval(args[0]));
          if (v is FormulaError) return v;
          var count = 1;
          if (args.length == 2) {
            final n = _num(eval(args[1]));
            if (n is FormulaError) return n;
            count = (n as double).toInt();
          }
          if (count < 0) return FormulaError.value;
          final t = _text(v);
          if (count >= t.length) return t;
          return name == 'LEFT' ? t.substring(0, count) : t.substring(t.length - count);
        case 'MID':
          need(3, 3);
          final v = _scalar(eval(args[0]));
          if (v is FormulaError) return v;
          final s = _num(eval(args[1]));
          if (s is FormulaError) return s;
          final l = _num(eval(args[2]));
          if (l is FormulaError) return l;
          final start = (s as double).toInt();
          final length = (l as double).toInt();
          if (start < 1 || length < 0) return FormulaError.value;
          final t = _text(v);
          if (start > t.length) return '';
          return t.substring(start - 1, math.min(t.length, start - 1 + length));
        case 'CONCAT' || 'CONCATENATE':
          final buffer = StringBuffer();
          for (final arg in args) {
            final v = eval(arg);
            if (v is RangeValue) {
              for (final x in v.values) {
                if (x is FormulaError) return x;
                buffer.write(_text(x));
              }
            } else {
              if (v is FormulaError) return v;
              buffer.write(_text(v));
            }
          }
          return buffer.toString();
        case 'SUBSTITUTE':
          need(3, 4);
          final t = _scalar(eval(args[0]));
          final o = _scalar(eval(args[1]));
          final n = _scalar(eval(args[2]));
          final err = _firstError([t, o, n]);
          if (err != null) return err;
          final text = _text(t);
          final old = _text(o);
          if (old.isEmpty) return text;
          if (args.length == 4) {
            final k = _num(eval(args[3]));
            if (k is FormulaError) return k;
            var which = (k as double).toInt();
            var index = -1;
            var from = 0;
            while (which > 0) {
              index = text.indexOf(old, from);
              if (index < 0) return text;
              from = index + old.length;
              which--;
            }
            return text.replaceRange(index, index + old.length, _text(n));
          }
          return text.replaceAll(old, _text(n));
        case 'TEXT':
          need(2, 2);
          final v = _scalar(eval(args[0]));
          if (v is FormulaError) return v;
          final f = _scalar(eval(args[1]));
          if (f is FormulaError) return f;
          return formatWithPattern(v, _text(f));
        case 'VALUE':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          if (v is FormulaError) return v;
          if (v is double) return v;
          final n = _num(_text(v));
          return n;
        case 'TODAY':
          need(0, 0);
          final now = ctx.now;
          return dateToSerial(DateTime(now.year, now.month, now.day));
        case 'NOW':
          need(0, 0);
          return dateToSerial(ctx.now);
        case 'DATE':
          need(3, 3);
          final y = _num(eval(args[0]));
          final m = _num(eval(args[1]));
          final d = _num(eval(args[2]));
          final err = _firstError([y, m, d]);
          if (err != null) return err;
          return dateToSerial(DateTime((y as double).toInt(), (m as double).toInt(), (d as double).toInt()));
        case 'YEAR' || 'MONTH' || 'DAY':
          need(1, 1);
          final n = _num(eval(args[0]));
          if (n is FormulaError) return n;
          final date = serialToDate(n as double);
          if (name == 'YEAR') return date.year.toDouble();
          if (name == 'MONTH') return date.month.toDouble();
          return date.day.toDouble();
        case 'ISBLANK':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          return v == null;
        case 'ISNUMBER':
          need(1, 1);
          return _scalar(eval(args[0])) is double;
        case 'ISTEXT':
          need(1, 1);
          return _scalar(eval(args[0])) is String;
        case 'ISERROR':
          need(1, 1);
          return _scalar(eval(args[0])) is FormulaError;
        case 'NA':
          need(0, 0);
          return FormulaError.na;
      }
    } on _ArgCount {
      return FormulaError.value;
    }
    return _callMore(call);
  }

  // ---- more functions (financial, statistics, dates, text, lookup) ----

  List<double> _numList(_Node arg) {
    final v = eval(arg);
    if (v is RangeValue) return v.values.whereType<double>().toList();
    final n = _num(v);
    return n is double ? [n] : const [];
  }

  double? _optNum(List<_Node> args, int i, double fallback) {
    if (i >= args.length) return fallback;
    final node = args[i];
    if (node is _Literal && node.value == null) return fallback;
    final n = _num(eval(node));
    return n is double ? n : null;
  }

  /// Every argument as numbers (ranges: numbers only), or the first error.
  Object _allNumbers(List<_Node> args) {
    final out = <double>[];
    final r = _numbers(args, out);
    if (r is FormulaError) return r;
    return out;
  }

  static double _fvOf(double r, double n, double pmt, double pv, double type) {
    if (r == 0) return -(pv + pmt * n);
    final f = math.pow(1 + r, n).toDouble();
    return -(pv * f + pmt * (1 + r * type) * (f - 1) / r);
  }

  static double _pmtOf(double r, double n, double pv, double fv, double type) {
    if (r == 0) return -(pv + fv) / n;
    final f = math.pow(1 + r, n).toDouble();
    return -(r * (fv + pv * f)) / ((1 + r * type) * (f - 1));
  }

  static double? _solve(double Function(double) f, double guess) {
    var x = guess;
    for (var i = 0; i < 100; i++) {
      final y = f(x);
      if (!y.isFinite) return null;
      if (y.abs() < 1e-10) return x;
      const h = 1e-7;
      final d = (f(x + h) - y) / h;
      if (d == 0 || !d.isFinite) return null;
      final next = x - y / d;
      if ((next - x).abs() < 1e-12) return next;
      x = next;
    }
    return f(x).abs() < 1e-6 ? x : null;
  }

  int _weekdayIndex(DateTime d) => d.weekday; // 1 = Monday .. 7 = Sunday

  Object? _ifsAggregate(String name, List<_Node> args) {
    // MAXIFS / MINIFS / AVERAGEIFS(target, range1, crit1, ...)
    if (args.length < 3 || (args.length - 1).isOdd) throw const _ArgCount();
    final target = _rangeArg(args[0]);
    final pairs = <(RangeValue, bool Function(Object?))>[];
    for (var k = 1; k < args.length; k += 2) {
      pairs.add((_rangeArg(args[k]), _criteria(eval(args[k + 1]))));
    }
    for (final p in pairs) {
      if (p.$1.height != target.height || p.$1.width != target.width) return FormulaError.value;
    }
    final hits = <double>[];
    for (var i = 0; i < target.height; i++) {
      for (var j = 0; j < target.width; j++) {
        if (!pairs.every((p) => p.$2(p.$1.rows[i][j]))) continue;
        final x = target.at(i, j);
        if (x is FormulaError) return x;
        if (x is double) hits.add(x);
      }
    }
    if (name == 'AVERAGEIFS') return hits.isEmpty ? FormulaError.div0 : hits.reduce((a, b) => a + b) / hits.length;
    if (hits.isEmpty) return 0.0;
    return name == 'MAXIFS' ? hits.reduce(math.max) : hits.reduce(math.min);
  }

  /// A reference node evaluated as a range reference (OFFSET/INDIRECT/ROW).
  CellRangeRef? _refOf(_Node node) {
    if (node is _Ref) return node.range;
    if (node is _Call && (node.name == 'INDIRECT' || node.name == 'OFFSET')) {
      final v = _refCall(node);
      return v is CellRangeRef ? v : null;
    }
    return null;
  }

  Object _refCall(_Call call) {
    final args = call.args;
    if (call.name == 'INDIRECT') {
      if (args.isEmpty) return FormulaError.value;
      final text = _text(_scalar(eval(args[0]))).trim();
      try {
        final tokens = _tokenize(text);
        if (tokens.isNotEmpty && tokens.first.type == _T.ref) {
          final node = _Parser(tokens).parse();
          if (node is _Ref) return node.range;
        }
      } catch (_) {}
      final named = ctx.definedName(text);
      if (named != null) {
        try {
          final node = _parse(named);
          if (node is _Ref) return node.range;
        } catch (_) {}
      }
      return FormulaError.ref;
    }
    // OFFSET(reference, rows, cols, [height], [width])
    if (args.length < 3) return FormulaError.value;
    final base = _refOf(args[0]);
    if (base == null) return FormulaError.value;
    final rows = _num(eval(args[1]));
    final cols = _num(eval(args[2]));
    if (rows is! double || cols is! double) return FormulaError.value;
    final height = _optNum(args, 3, (base.bottom - base.top + 1).toDouble());
    final width = _optNum(args, 4, (base.right - base.left + 1).toDouble());
    if (height == null || width == null || height < 1 || width < 1) return FormulaError.ref;
    final top = base.top + rows.toInt();
    final left = base.left + cols.toInt();
    if (top < 0 || left < 0) return FormulaError.ref;
    return CellRangeRef(base.sheet, top, left, top + height.toInt() - 1, left + width.toInt() - 1);
  }

  Object? _readRef(CellRangeRef r) {
    if (r.top == r.bottom && r.left == r.right) return ctx.cellValue(r.sheet, r.top, r.left);
    return _readRange(r);
  }

  Object? _subtotal(int fn, List<_Node> refs) {
    final ignoreHidden = fn > 100;
    final code = fn > 100 ? fn - 100 : fn;
    final values = <Object?>[];
    for (final node in refs) {
      final range = _refOf(node);
      if (range == null) {
        values.add(eval(node));
        continue;
      }
      var bottom = range.bottom;
      if (bottom - range.top > 100000) bottom = range.top + ctx.usedRowCount(range.sheet);
      for (var r = range.top; r <= bottom; r++) {
        if (ignoreHidden ? ctx.isRowHidden(range.sheet, r) : ctx.isRowFiltered(range.sheet, r)) continue;
        for (var c = range.left; c <= range.right; c++) {
          if (ctx.isFormulaCell(range.sheet, r, c)) continue;
          values.add(ctx.cellValue(range.sheet, r, c));
        }
      }
    }
    final nums = values.whereType<double>().toList();
    final err = _firstError(values);
    if (err != null) return err;
    switch (code) {
      case 1:
        return nums.isEmpty ? FormulaError.div0 : nums.reduce((a, b) => a + b) / nums.length;
      case 2:
        return nums.length.toDouble();
      case 3:
        return values.where((x) => x != null && x != '').length.toDouble();
      case 4:
        return nums.isEmpty ? 0.0 : nums.reduce(math.max);
      case 5:
        return nums.isEmpty ? 0.0 : nums.reduce(math.min);
      case 6:
        return nums.isEmpty ? 0.0 : nums.reduce((a, b) => a * b);
      case 7:
      case 8:
      case 10:
      case 11:
        return _variance(nums, sample: code == 7 || code == 10, sqrt: code == 7 || code == 8);
      case 9:
        return nums.fold<double>(0, (a, b) => a + b);
    }
    return FormulaError.value;
  }

  static Object _variance(List<double> nums, {required bool sample, required bool sqrt}) {
    final n = nums.length;
    if (n == 0 || (sample && n < 2)) return FormulaError.div0;
    final mean = nums.reduce((a, b) => a + b) / n;
    var ss = 0.0;
    for (final x in nums) {
      ss += (x - mean) * (x - mean);
    }
    final v = ss / (sample ? n - 1 : n);
    return sqrt ? math.sqrt(v) : v;
  }

  static double _days360(DateTime a, DateTime b, bool european) {
    var d1 = a.day, d2 = b.day;
    if (european) {
      if (d1 == 31) d1 = 30;
      if (d2 == 31) d2 = 30;
    } else {
      final lastFebA = a.month == 2 && DateTime.utc(a.year, 3, 0).day == a.day;
      final lastFebB = b.month == 2 && DateTime.utc(b.year, 3, 0).day == b.day;
      if (lastFebA && lastFebB) d2 = 30;
      if (lastFebA) d1 = 30;
      if (d2 == 31 && d1 >= 30) d2 = 30;
      if (d1 == 31) d1 = 30;
    }
    return ((b.year - a.year) * 360 + (b.month - a.month) * 30 + (d2 - d1)).toDouble();
  }

  Object? _callMore(_Call call) {
    final name = call.name;
    final args = call.args;
    void need(int min, [int? max]) {
      if (args.length < min || (max != null && args.length > max)) throw const _ArgCount();
    }

    Object n(int i) => _num(eval(args[i]));
    try {
      switch (name) {
        // ---- financial ----
        case 'PMT':
          need(3, 5);
          final r = n(0), np = n(1), pv = n(2);
          final fv = _optNum(args, 3, 0), type = _optNum(args, 4, 0);
          final e = _firstError([r, np, pv]);
          if (e != null) return e;
          if (fv == null || type == null) return FormulaError.value;
          if (np == 0.0) return FormulaError.num;
          return _pmtOf(r as double, np as double, pv as double, fv, type != 0 ? 1 : 0);
        case 'FV':
          need(3, 5);
          final r = n(0), np = n(1), pmt = n(2);
          final pv = _optNum(args, 3, 0), type = _optNum(args, 4, 0);
          final e = _firstError([r, np, pmt]);
          if (e != null) return e;
          if (pv == null || type == null) return FormulaError.value;
          return _fvOf(r as double, np as double, pmt as double, pv, type != 0 ? 1 : 0);
        case 'PV':
          need(3, 5);
          final r = n(0), np = n(1), pmt = n(2);
          final fv = _optNum(args, 3, 0), type = _optNum(args, 4, 0);
          final e = _firstError([r, np, pmt]);
          if (e != null) return e;
          if (fv == null || type == null) return FormulaError.value;
          final rate = r as double, nper = np as double, p = pmt as double, t = type != 0 ? 1.0 : 0.0;
          if (rate == 0) return -(fv + p * nper);
          final f = math.pow(1 + rate, nper).toDouble();
          return -(fv + p * (1 + rate * t) * (f - 1) / rate) / f;
        case 'NPER':
          need(3, 5);
          final r = n(0), pmt = n(1), pv = n(2);
          final fv = _optNum(args, 3, 0), type = _optNum(args, 4, 0);
          final e = _firstError([r, pmt, pv]);
          if (e != null) return e;
          if (fv == null || type == null) return FormulaError.value;
          final rate = r as double, p = pmt as double, v = pv as double, t = type != 0 ? 1.0 : 0.0;
          if (rate == 0) return p == 0 ? FormulaError.num : -(v + fv) / p;
          final num = p * (1 + rate * t) - fv * rate;
          final den = p * (1 + rate * t) + v * rate;
          if (num / den <= 0) return FormulaError.num;
          return math.log(num / den) / math.log(1 + rate);
        case 'RATE':
          need(3, 6);
          final np = n(0), pmt = n(1), pv = n(2);
          final fv = _optNum(args, 3, 0), type = _optNum(args, 4, 0), guess = _optNum(args, 5, 0.1);
          final e = _firstError([np, pmt, pv]);
          if (e != null) return e;
          if (fv == null || type == null || guess == null) return FormulaError.value;
          final nper = np as double, p = pmt as double, v = pv as double, t = type != 0 ? 1.0 : 0.0;
          final rate = _solve((r) {
            if (r.abs() < 1e-12) return v + p * nper + fv;
            final f = math.pow(1 + r, nper).toDouble();
            return v * f + p * (1 + r * t) * (f - 1) / r + fv;
          }, guess);
          return rate ?? FormulaError.num;
        case 'IPMT' || 'PPMT':
          need(4, 6);
          final r = n(0), per = n(1), np = n(2), pv = n(3);
          final fv = _optNum(args, 4, 0), type = _optNum(args, 5, 0);
          final e = _firstError([r, per, np, pv]);
          if (e != null) return e;
          if (fv == null || type == null) return FormulaError.value;
          final rate = r as double, p = per as double, nper = np as double, v = pv as double, t = type != 0 ? 1.0 : 0.0;
          if (p < 1 || p > nper) return FormulaError.num;
          final pmt = _pmtOf(rate, nper, v, fv, t);
          double ipmt;
          if (t == 1 && p == 1) {
            ipmt = 0;
          } else if (t == 1) {
            ipmt = (_fvOf(rate, p - 2, pmt, v, 1) - pmt) * rate;
          } else {
            ipmt = _fvOf(rate, p - 1, pmt, v, 0) * rate;
          }
          return name == 'IPMT' ? ipmt : pmt - ipmt;
        case 'NPV':
          need(2);
          final r = n(0);
          if (r is FormulaError) return r;
          final values = _allNumbers(args.sublist(1));
          if (values is FormulaError) return values;
          var total = 0.0;
          var i = 1;
          for (final v in values as List<double>) {
            total += v / math.pow(1 + (r as double), i++);
          }
          return total;
        case 'IRR':
          need(1, 2);
          final values = _numList(args[0]);
          final guess = _optNum(args, 1, 0.1);
          if (guess == null) return FormulaError.value;
          if (!values.any((v) => v > 0) || !values.any((v) => v < 0)) return FormulaError.num;
          final irr = _solve((r) {
            var total = 0.0;
            for (var i = 0; i < values.length; i++) {
              total += values[i] / math.pow(1 + r, i);
            }
            return total;
          }, guess);
          return irr ?? FormulaError.num;
        case 'XNPV':
          need(3, 3);
          final r = n(0);
          if (r is FormulaError) return r;
          final values = _numList(args[1]);
          final dates = _numList(args[2]);
          if (values.length != dates.length || values.isEmpty) return FormulaError.num;
          var total = 0.0;
          for (var i = 0; i < values.length; i++) {
            total += values[i] / math.pow(1 + (r as double), (dates[i] - dates[0]) / 365);
          }
          return total;
        case 'XIRR':
          need(2, 3);
          final values = _numList(args[0]);
          final dates = _numList(args[1]);
          final guess = _optNum(args, 2, 0.1);
          if (values.length != dates.length || values.isEmpty || guess == null) return FormulaError.num;
          final x = _solve((r) {
            var total = 0.0;
            for (var i = 0; i < values.length; i++) {
              total += values[i] / math.pow(1 + r, (dates[i] - dates[0]) / 365);
            }
            return total;
          }, guess);
          return x ?? FormulaError.num;
        case 'SLN':
          need(3, 3);
          final c = n(0), s = n(1), l = n(2);
          final e = _firstError([c, s, l]);
          if (e != null) return e;
          if (l == 0.0) return FormulaError.div0;
          return ((c as double) - (s as double)) / (l as double);
        case 'SYD':
          need(4, 4);
          final c = n(0), s = n(1), l = n(2), p = n(3);
          final e = _firstError([c, s, l, p]);
          if (e != null) return e;
          final life = l as double, per = p as double;
          if (life <= 0 || per <= 0 || per > life) return FormulaError.num;
          return ((c as double) - (s as double)) * (life - per + 1) * 2 / (life * (life + 1));
        case 'DDB':
          need(4, 5);
          final c = n(0), s = n(1), l = n(2), p = n(3);
          final factor = _optNum(args, 4, 2);
          final e = _firstError([c, s, l, p]);
          if (e != null) return e;
          if (factor == null) return FormulaError.value;
          final cost = c as double, salvage = s as double, life = l as double, per = p as double;
          if (life <= 0 || per <= 0 || per > life || cost < 0 || salvage < 0) return FormulaError.num;
          var total = 0.0;
          var dep = 0.0;
          for (var i = 1; i <= per.ceil(); i++) {
            dep = math.min((cost - total) * factor / life, math.max(0.0, cost - salvage - total));
            total += dep;
          }
          return dep;
        case 'DB':
          need(4, 5);
          final c = n(0), s = n(1), l = n(2), p = n(3);
          final month = _optNum(args, 4, 12);
          final e = _firstError([c, s, l, p]);
          if (e != null) return e;
          if (month == null) return FormulaError.value;
          final cost = c as double, salvage = s as double, life = l as double, per = (p as double).toInt();
          if (cost <= 0 || life <= 0 || per < 1 || per > life + 1) return FormulaError.num;
          final rate = ((1 - math.pow(salvage / cost, 1 / life)) * 1000).round() / 1000;
          var total = cost * rate * month / 12;
          if (per == 1) return total;
          double dep = total;
          for (var i = 2; i <= per; i++) {
            dep = i == life + 1 ? (cost - total) * rate * (12 - month) / 12 : (cost - total) * rate;
            total += dep;
          }
          return dep;
        case 'EFFECT':
          need(2, 2);
          final r = n(0), p = n(1);
          final e = _firstError([r, p]);
          if (e != null) return e;
          final np = (p as double).truncateToDouble();
          if ((r as double) <= 0 || np < 1) return FormulaError.num;
          return math.pow(1 + r / np, np) - 1;
        case 'NOMINAL':
          need(2, 2);
          final r = n(0), p = n(1);
          final e = _firstError([r, p]);
          if (e != null) return e;
          final np = (p as double).truncateToDouble();
          if ((r as double) <= 0 || np < 1) return FormulaError.num;
          return np * (math.pow(1 + r, 1 / np) - 1);

        // ---- statistics ----
        case 'STDEV' || 'STDEV.S' || 'STDEVP' || 'STDEV.P' || 'VAR' || 'VAR.S' || 'VARP' || 'VAR.P':
          final nums = _allNumbers(args);
          if (nums is FormulaError) return nums;
          final sample = !name.contains('P');
          return _variance(nums as List<double>, sample: sample, sqrt: name.startsWith('STDEV'));
        case 'RANK' || 'RANK.EQ' || 'RANK.AVG':
          need(2, 3);
          final x = n(0);
          if (x is FormulaError) return x;
          final list = _rangeArg(args[1]).values.whereType<double>().toList();
          final order = _optNum(args, 2, 0) ?? 0;
          if (!list.contains(x)) return FormulaError.na;
          final better = list.where((v) => order == 0 ? v > (x as double) : v < (x as double)).length;
          if (name == 'RANK.AVG') {
            final ties = list.where((v) => v == x).length;
            return better + (ties + 1) / 2;
          }
          return (better + 1).toDouble();
        case 'LARGE' || 'SMALL':
          need(2, 2);
          final list = _rangeArg(args[0]).values.whereType<double>().toList()..sort();
          final k = n(1);
          if (k is FormulaError) return k;
          final i = (k as double).ceil();
          if (i < 1 || i > list.length) return FormulaError.num;
          return name == 'LARGE' ? list[list.length - i] : list[i - 1];
        case 'MODE' || 'MODE.SNGL':
          final nums = _allNumbers(args);
          if (nums is FormulaError) return nums;
          final counts = <double, int>{};
          for (final v in nums as List<double>) {
            counts[v] = (counts[v] ?? 0) + 1;
          }
          double? best;
          var bestCount = 1;
          for (final v in nums) {
            if (counts[v]! > bestCount) {
              best = v;
              bestCount = counts[v]!;
            }
          }
          return best ?? FormulaError.na;
        case 'AVERAGEA':
          var total = 0.0;
          var count = 0;
          for (final a in args) {
            final v = eval(a);
            for (final x in v is RangeValue ? v.values : [v]) {
              if (x == null) continue;
              count++;
              if (x is double) total += x;
              if (x == true) total += 1;
            }
          }
          return count == 0 ? FormulaError.div0 : total / count;
        case 'SUMSQ':
          final nums = _allNumbers(args);
          if (nums is FormulaError) return nums;
          return (nums as List<double>).fold<double>(0, (a, b) => a + b * b);
        case 'MAXIFS' || 'MINIFS' || 'AVERAGEIFS':
          return _ifsAggregate(name, args);
        case 'SUBTOTAL':
          need(2);
          final fn = n(0);
          if (fn is FormulaError) return fn;
          return _subtotal((fn as double).toInt(), args.sublist(1));

        // ---- math ----
        case 'CEILING' || 'FLOOR':
          need(1, 2);
          final x = n(0);
          if (x is FormulaError) return x;
          final sig = _optNum(args, 1, (x as double) < 0 ? -1 : 1);
          if (sig == null) return FormulaError.value;
          if (sig == 0) return name == 'FLOOR' ? FormulaError.div0 : 0.0;
          if (x > 0 && sig < 0) return FormulaError.num;
          final q = x / sig;
          final nudged = double.parse(q.toStringAsPrecision(14));
          return (name == 'CEILING' ? nudged.ceilToDouble() : nudged.floorToDouble()) * sig;
        case 'CEILING.MATH' || 'FLOOR.MATH':
          need(1, 3);
          final x = n(0);
          if (x is FormulaError) return x;
          final sig = (_optNum(args, 1, 1) ?? 1).abs();
          final mode = _optNum(args, 2, 0) ?? 0;
          if (sig == 0) return 0.0;
          final q = double.parse(((x as double) / sig).toStringAsPrecision(14));
          final up = name == 'CEILING.MATH';
          double r;
          if (x < 0 && mode != 0) {
            r = up ? q.floorToDouble() : q.ceilToDouble();
          } else {
            r = up ? q.ceilToDouble() : q.floorToDouble();
          }
          return r * sig;
        case 'MROUND':
          need(2, 2);
          final x = n(0), m = n(1);
          final e = _firstError([x, m]);
          if (e != null) return e;
          if (m == 0.0) return 0.0;
          if ((x as double) * (m as double) < 0) return FormulaError.num;
          return _round(x / m, 0, 'ROUND') * m;
        case 'TRUNC':
          need(1, 2);
          final x = n(0);
          if (x is FormulaError) return x;
          final d = (_optNum(args, 1, 0) ?? 0).toInt();
          return _round(x as double, d, 'ROUNDDOWN');
        case 'EVEN' || 'ODD':
          need(1, 1);
          final x = n(0);
          if (x is FormulaError) return x;
          final v = x as double;
          final sign = v < 0 ? -1.0 : 1.0;
          var m = v.abs().ceilToDouble();
          if (name == 'EVEN' && m % 2 != 0) m += 1;
          if (name == 'ODD' && m % 2 == 0) m += 1;
          return sign * m;
        case 'SIGN':
          need(1, 1);
          final x = n(0);
          if (x is FormulaError) return x;
          return (x as double) > 0 ? 1.0 : (x < 0 ? -1.0 : 0.0);
        case 'LN' || 'LOG10' || 'EXP':
          need(1, 1);
          final x = n(0);
          if (x is FormulaError) return x;
          final v = x as double;
          if (name == 'EXP') return math.exp(v);
          if (v <= 0) return FormulaError.num;
          return name == 'LN' ? math.log(v) : math.log(v) / math.ln10;
        case 'LOG':
          need(1, 2);
          final x = n(0);
          if (x is FormulaError) return x;
          final base = _optNum(args, 1, 10) ?? 10;
          if ((x as double) <= 0 || base <= 0 || base == 1) return FormulaError.num;
          return math.log(x) / math.log(base);
        case 'QUOTIENT':
          need(2, 2);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          if (b == 0.0) return FormulaError.div0;
          return ((a as double) / (b as double)).truncateToDouble();
        case 'FACT':
          need(1, 1);
          final x = n(0);
          if (x is FormulaError) return x;
          if ((x as double) < 0) return FormulaError.num;
          var f = 1.0;
          for (var i = 2; i <= x.toInt(); i++) {
            f *= i;
          }
          return f;
        case 'RAND':
          return math.Random().nextDouble();
        case 'RANDBETWEEN':
          need(2, 2);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          final lo = (a as double).ceil(), hi = (b as double).floor();
          if (hi < lo) return FormulaError.num;
          return (lo + math.Random().nextInt(hi - lo + 1)).toDouble();

        // ---- logical / lookup ----
        case 'IFNA':
          need(2, 2);
          final v = eval(args[0]);
          if (_scalar(v) == FormulaError.na) return eval(args[1]) ?? 0.0;
          return v;
        case 'CHOOSE':
          need(2);
          final i = n(0);
          if (i is FormulaError) return i;
          final k = (i as double).toInt();
          if (k < 1 || k >= args.length) return FormulaError.value;
          return eval(args[k]);
        case 'SWITCH':
          need(3);
          final v = _scalar(eval(args[0]));
          var k = 1;
          for (; k + 1 < args.length; k += 2) {
            if (_compare(_scalar(eval(args[k])), v) == 0) return eval(args[k + 1]);
          }
          return k < args.length ? eval(args[k]) : FormulaError.na;
        case 'XOR':
          var count = 0;
          for (final a in args) {
            final v = eval(a);
            for (final x in v is RangeValue ? v.values.where((x) => x is bool || x is double) : [v]) {
              final b = _bool(x);
              if (b is FormulaError) return b;
              if (b == true) count++;
            }
          }
          return count.isOdd;
        case 'TRUE':
          return true;
        case 'FALSE':
          return false;
        case 'INDIRECT' || 'OFFSET':
          final ref = _refCall(call);
          if (ref is FormulaError) return ref;
          return _readRef(ref as CellRangeRef);
        case 'ROW' || 'COLUMN':
          if (args.isEmpty) {
            final (r, c) = ctx.currentCell;
            return (name == 'ROW' ? r + 1 : c + 1).toDouble();
          }
          final ref = _refOf(args[0]);
          if (ref == null) return FormulaError.value;
          return (name == 'ROW' ? ref.top + 1 : ref.left + 1).toDouble();
        case 'ROWS' || 'COLUMNS':
          need(1, 1);
          final ref = _refOf(args[0]);
          if (ref != null) {
            return (name == 'ROWS' ? ref.bottom - ref.top + 1 : ref.right - ref.left + 1).toDouble();
          }
          final v = _rangeArg(args[0]);
          return (name == 'ROWS' ? v.height : v.width).toDouble();
        case 'UNIQUE':
          need(1, 3);
          final range = _rangeArg(args[0]);
          final seen = <String>{};
          final rows = <List<Object?>>[];
          for (final row in range.rows) {
            final key = row.map((x) => _text(x).toLowerCase()).join('\u0001');
            if (seen.add(key)) rows.add(row);
          }
          return RangeValue(rows);

        // ---- text ----
        case 'FIND' || 'SEARCH':
          need(2, 3);
          final what = _text(_scalar(eval(args[0])));
          final within = _text(_scalar(eval(args[1])));
          final start = (_optNum(args, 2, 1) ?? 1).toInt();
          if (start < 1 || start > within.length + 1) return FormulaError.value;
          int index;
          if (name == 'FIND') {
            index = within.indexOf(what, start - 1);
          } else {
            final hasWild = what.contains('*') || what.contains('?');
            if (hasWild) {
              final pattern = StringBuffer();
              for (var i = 0; i < what.length; i++) {
                final ch = what[i];
                if (ch == '~' && i + 1 < what.length) {
                  pattern.write(RegExp.escape(what[++i]));
                } else if (ch == '*') {
                  pattern.write('.*?');
                } else if (ch == '?') {
                  pattern.write('.');
                } else {
                  pattern.write(RegExp.escape(ch));
                }
              }
              final m = RegExp(pattern.toString(), caseSensitive: false).firstMatch(within.substring(start - 1));
              index = m == null ? -1 : m.start + start - 1;
            } else {
              index = within.toLowerCase().indexOf(what.toLowerCase(), start - 1);
            }
          }
          return index < 0 ? FormulaError.value : (index + 1).toDouble();
        case 'REPLACE':
          need(4, 4);
          final text = _text(_scalar(eval(args[0])));
          final s = n(1), len = n(2);
          final e = _firstError([s, len]);
          if (e != null) return e;
          final start = (s as double).toInt() - 1;
          final count = (len as double).toInt();
          if (start < 0 || count < 0) return FormulaError.value;
          final a = math.min(start, text.length);
          final b = math.min(start + count, text.length);
          return text.replaceRange(a, b, _text(_scalar(eval(args[3]))));
        case 'PROPER':
          need(1, 1);
          final text = _text(_scalar(eval(args[0])));
          final b = StringBuffer();
          var prevLetter = false;
          for (final ch in text.split('')) {
            final isLetter = ch.toUpperCase() != ch.toLowerCase();
            b.write(isLetter ? (prevLetter ? ch.toLowerCase() : ch.toUpperCase()) : ch);
            prevLetter = isLetter;
          }
          return b.toString();
        case 'REPT':
          need(2, 2);
          final text = _text(_scalar(eval(args[0])));
          final k = n(1);
          if (k is FormulaError) return k;
          if ((k as double) < 0) return FormulaError.value;
          return text * k.toInt();
        case 'TEXTJOIN':
          need(3);
          final delim = _text(_scalar(eval(args[0])));
          final ignore = _bool(eval(args[1]));
          if (ignore is FormulaError) return ignore;
          final parts = <String>[];
          for (final a in args.sublist(2)) {
            final v = eval(a);
            for (final x in v is RangeValue ? v.values : [v]) {
              if (x is FormulaError) return x;
              final t = _text(x);
              if (t.isEmpty && ignore == true) continue;
              parts.add(t);
            }
          }
          return parts.join(delim);
        case 'EXACT':
          need(2, 2);
          return _text(_scalar(eval(args[0]))) == _text(_scalar(eval(args[1])));
        case 'CHAR':
          need(1, 1);
          final x = n(0);
          if (x is FormulaError) return x;
          return String.fromCharCode((x as double).toInt());
        case 'CODE' || 'UNICODE':
          need(1, 1);
          final t = _text(_scalar(eval(args[0])));
          return t.isEmpty ? FormulaError.value : t.runes.first.toDouble();
        case 'CLEAN':
          need(1, 1);
          return _text(_scalar(eval(args[0]))).replaceAll(RegExp(r'[\x00-\x1F]'), '');
        case 'T':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          return v is String ? v : '';
        case 'N':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          return v is double ? v : (v == true ? 1.0 : 0.0);
        case 'FIXED' || 'DOLLAR':
          need(1, 3);
          final x = n(0);
          if (x is FormulaError) return x;
          final d = (_optNum(args, 1, 2) ?? 2).toInt();
          final noCommas = name == 'FIXED' && args.length > 2 && _bool(eval(args[2])) == true;
          final rounded = _round(x as double, d, 'ROUND');
          final pattern = '${noCommas ? '0' : '#,##0'}${d > 0 ? '.${'0' * d}' : ''}';
          final body = formatWithPattern(rounded.abs(), pattern);
          if (name == 'DOLLAR') return rounded < 0 ? '(\$$body)' : '\$$body';
          return rounded < 0 ? '-$body' : body;

        // ---- information ----
        case 'ISNA':
          need(1, 1);
          return _scalar(eval(args[0])) == FormulaError.na;
        case 'ISERR':
          need(1, 1);
          final v = _scalar(eval(args[0]));
          return v is FormulaError && v != FormulaError.na;
        case 'ISLOGICAL':
          need(1, 1);
          return _scalar(eval(args[0])) is bool;
        case 'ISNONTEXT':
          need(1, 1);
          return _scalar(eval(args[0])) is! String;
        case 'ISEVEN' || 'ISODD':
          need(1, 1);
          final x = n(0);
          if (x is FormulaError) return x;
          final even = (x as double).truncate().isEven;
          return name == 'ISEVEN' ? even : !even;
        case 'ISFORMULA':
          need(1, 1);
          final ref = _refOf(args[0]);
          return ref != null && ctx.isAnyFormula(ref.sheet, ref.top, ref.left);

        // ---- dates ----
        case 'EOMONTH' || 'EDATE':
          need(2, 2);
          final s = n(0), m = n(1);
          final e = _firstError([s, m]);
          if (e != null) return e;
          final d = serialToDate(s as double);
          final months = (m as double).truncate();
          final target = DateTime.utc(d.year, d.month + months, 1);
          final last = DateTime.utc(target.year, target.month + 1, 0).day;
          if (name == 'EOMONTH') return dateToSerial(DateTime.utc(target.year, target.month, last));
          return dateToSerial(DateTime.utc(target.year, target.month, math.min(d.day, last)));
        case 'DATEDIF':
          need(3, 3);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          if ((a as double) > (b as double)) return FormulaError.num;
          final d1 = serialToDate(a), d2 = serialToDate(b);
          final unit = _text(_scalar(eval(args[2]))).toUpperCase();
          var months = (d2.year - d1.year) * 12 + d2.month - d1.month;
          if (d2.day < d1.day) months--;
          switch (unit) {
            case 'Y':
              return (months ~/ 12).toDouble();
            case 'M':
              return months.toDouble();
            case 'D':
              return (b - a).floorToDouble();
            case 'YM':
              return (months % 12).toDouble();
            case 'MD':
              var days = d2.day - d1.day;
              if (days < 0) days += DateTime.utc(d2.year, d2.month, 0).day;
              return days.toDouble();
            case 'YD':
              var start = DateTime.utc(d2.year, d1.month, d1.day);
              if (start.isAfter(d2)) start = DateTime.utc(d2.year - 1, d1.month, d1.day);
              return d2.difference(start).inDays.toDouble();
          }
          return FormulaError.num;
        case 'WEEKDAY':
          need(1, 2);
          final s = n(0);
          if (s is FormulaError) return s;
          final type = (_optNum(args, 1, 1) ?? 1).toInt();
          final wd = _weekdayIndex(serialToDate(s as double)); // Mon=1..Sun=7
          switch (type) {
            case 1 || 17:
              return (wd % 7 + 1).toDouble();
            case 2 || 11:
              return wd.toDouble();
            case 3:
              return (wd - 1).toDouble();
            case >= 12 && <= 16:
              final startDay = type - 10; // 12 = Tuesday
              return (((wd - startDay) % 7 + 7) % 7 + 1).toDouble();
          }
          return FormulaError.num;
        case 'WEEKNUM' || 'ISOWEEKNUM':
          need(1, 2);
          final s = n(0);
          if (s is FormulaError) return s;
          final d = serialToDate(s as double);
          final type = name == 'ISOWEEKNUM' ? 21 : (_optNum(args, 1, 1) ?? 1).toInt();
          if (type == 21) {
            final thursday = d.add(Duration(days: 4 - d.weekday));
            final jan1 = DateTime.utc(thursday.year, 1, 1);
            return (thursday.difference(jan1).inDays ~/ 7 + 1).toDouble();
          }
          final startMonday = type == 2 || type == 11;
          final jan1 = DateTime.utc(d.year, 1, 1);
          final offset = startMonday ? (jan1.weekday - 1) : (jan1.weekday % 7);
          return ((d.difference(jan1).inDays + offset) ~/ 7 + 1).toDouble();
        case 'NETWORKDAYS' || 'WORKDAY':
          need(2, 3);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          final holidays = args.length > 2 ? _numList(args[2]).map((h) => h.floor()).toSet() : <int>{};
          bool workday(int serial) {
            final wd = serialToDate(serial.toDouble()).weekday;
            return wd <= 5 && !holidays.contains(serial);
          }

          if (name == 'NETWORKDAYS') {
            var start = (a as double).floor(), end = (b as double).floor();
            var sign = 1;
            if (end < start) {
              final t = start;
              start = end;
              end = t;
              sign = -1;
            }
            var count = 0;
            for (var d = start; d <= end; d++) {
              if (workday(d)) count++;
            }
            return (sign * count).toDouble();
          }
          var day = (a as double).floor();
          var left = (b as double).truncate();
          final step = left < 0 ? -1 : 1;
          while (left != 0) {
            day += step;
            if (workday(day)) left -= step;
          }
          return day.toDouble();
        case 'DAYS':
          need(2, 2);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          return ((a as double).floor() - (b as double).floor()).toDouble();
        case 'DAYS360':
          need(2, 3);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          final european = args.length > 2 && _bool(eval(args[2])) == true;
          return _days360(serialToDate(a as double), serialToDate(b as double), european);
        case 'YEARFRAC':
          need(2, 3);
          final a = n(0), b = n(1);
          final e = _firstError([a, b]);
          if (e != null) return e;
          var s1 = a as double, s2 = b as double;
          if (s1 > s2) {
            final t = s1;
            s1 = s2;
            s2 = t;
          }
          final basis = (_optNum(args, 2, 0) ?? 0).toInt();
          final d1 = serialToDate(s1), d2 = serialToDate(s2);
          switch (basis) {
            case 0:
              return _days360(d1, d2, false) / 360;
            case 1:
              final years = d2.year - d1.year + 1;
              var days = 0;
              for (var y = d1.year; y <= d2.year; y++) {
                days += DateTime.utc(y + 1, 1, 1).difference(DateTime.utc(y, 1, 1)).inDays;
              }
              final avg = days / years;
              return (s2 - s1) / (d1.year == d2.year ? DateTime.utc(d1.year + 1, 1, 1).difference(DateTime.utc(d1.year, 1, 1)).inDays : avg);
            case 2:
              return (s2 - s1) / 360;
            case 3:
              return (s2 - s1) / 365;
            case 4:
              return _days360(d1, d2, true) / 360;
          }
          return FormulaError.num;
        case 'HOUR' || 'MINUTE' || 'SECOND':
          need(1, 1);
          final s = n(0);
          if (s is FormulaError) return s;
          final seconds = (((s as double) - s.floorToDouble()) * 86400).round();
          if (name == 'HOUR') return (seconds ~/ 3600 % 24).toDouble();
          if (name == 'MINUTE') return (seconds ~/ 60 % 60).toDouble();
          return (seconds % 60).toDouble();
        case 'TIME':
          need(3, 3);
          final h = n(0), m = n(1), s = n(2);
          final e = _firstError([h, m, s]);
          if (e != null) return e;
          final total = (h as double) * 3600 + (m as double) * 60 + (s as double);
          return (total % 86400) / 86400;
        case 'DATEVALUE':
          need(1, 1);
          final t = _text(_scalar(eval(args[0]))).trim();
          final d = DateTime.tryParse(t.replaceAll('/', '-'));
          if (d == null) return FormulaError.value;
          return dateToSerial(DateTime.utc(d.year, d.month, d.day));
      }
    } on _ArgCount {
      return FormulaError.value;
    }
    throw UnsupportedFormulaException('function $name');
  }

  Object? _scalar(Object? v) => v is RangeValue ? v.first : v;

  RangeValue _transpose(RangeValue r) {
    return RangeValue([
      for (var j = 0; j < r.width; j++) [for (var i = 0; i < r.height; i++) r.rows[i][j]],
    ]);
  }

  int _exactMatch(List<Object?> list, Object? key) {
    final test = key is String && (key.contains('*') || key.contains('?')) ? _criteria(key) : null;
    for (var i = 0; i < list.length; i++) {
      if (test != null) {
        if (test(list[i])) return i;
      } else if (list[i] != null && _compare(list[i], key) == 0) {
        return i;
      }
    }
    return -1;
  }

  /// Largest value <= key in an ascending list (binary-search semantics
  /// simplified to a linear scan that stops at the first larger value).
  int _approxMatch(List<Object?> list, Object? key) {
    var best = -1;
    for (var i = 0; i < list.length; i++) {
      final v = list[i];
      if (v == null) continue;
      if ((v is double) != (key is double)) continue;
      final c = _compare(v, key);
      if (c <= 0) {
        best = i;
      } else {
        break;
      }
    }
    return best;
  }

  int _approxMatchDescending(List<Object?> list, Object? key) {
    var best = -1;
    for (var i = 0; i < list.length; i++) {
      final v = list[i];
      if (v == null) continue;
      final c = _compare(v, key);
      if (c >= 0) {
        best = i;
      } else {
        break;
      }
    }
    return best;
  }

  double _round(double value, int digits, String mode) {
    final factor = math.pow(10, digits).toDouble();
    final scaled = value * factor;
    // Nudge to fight binary representation (2.675 → 2.68 like Excel).
    final nudged = double.parse(scaled.toStringAsPrecision(15));
    double r;
    if (mode == 'ROUNDUP') {
      r = nudged < 0 ? nudged.floorToDouble() : nudged.ceilToDouble();
    } else if (mode == 'ROUNDDOWN') {
      r = nudged < 0 ? nudged.ceilToDouble() : nudged.floorToDouble();
    } else {
      r = nudged < 0 ? -((-nudged) + 0.5).floorToDouble() : (nudged + 0.5).floorToDouble();
    }
    return r / factor;
  }
}

class _ArgCount implements Exception {
  const _ArgCount();
}

// ---------------------------------------------------------------------------
// Dates and TEXT()
// ---------------------------------------------------------------------------

final DateTime _excelEpoch = DateTime.utc(1899, 12, 30);

/// Excel serial number for a date (days since 1899-12-30, time as fraction).
double dateToSerial(DateTime date) {
  final utc = DateTime.utc(date.year, date.month, date.day, date.hour, date.minute, date.second);
  return utc.difference(_excelEpoch).inSeconds / 86400.0;
}

/// Date for an Excel serial number.
DateTime serialToDate(double serial) {
  return _excelEpoch.add(Duration(seconds: (serial * 86400).round()));
}

/// Formats a value with an Excel number format code, as TEXT() and cell
/// number formats do. Supports sections (`pos;neg;zero;text`), `0 # ?`
/// digits, thousands separators, decimals, `%`, scientific `E+`, quoted and
/// escaped literals, currency brackets like `[$€-x]`, and date/time codes
/// (`yyyy yy mmmm mmm mm m dddd ddd dd d hh h mm ss AM/PM`).
String formatWithPattern(Object? value, String pattern) {
  final number = value is double ? value : (value is String ? parseNumber(value) : null);
  final sections = _splitSections(pattern);
  if (number == null) {
    final text = value == null ? '' : (value is bool ? (value ? 'TRUE' : 'FALSE') : value.toString());
    if (sections.length > 3 && sections[3].contains('@')) {
      return _literalText(sections[3]).replaceAll('@', text);
    }
    return text;
  }
  var section = sections.first;
  var n = number;
  var signHandled = false;
  if (number < 0 && sections.length > 1 && sections[1].trim().isNotEmpty) {
    section = sections[1];
    n = -number;
    signHandled = true;
  } else if (number == 0 && sections.length > 2 && sections[2].trim().isNotEmpty) {
    section = sections[2];
  }
  // Currency brackets keep their symbol; colors and locales are dropped.
  section = section.replaceAllMapped(RegExp(r'\[\$([^\]\-]*)[^\]]*\]'), (m) => '"${m.group(1)}"');
  section = section.replaceAll(RegExp(r'\[(?![hms]+\])[^\]]*\]', caseSensitive: false), '');
  section = section.replaceAll(RegExp(r'\[([hms]+)\]', caseSensitive: false), r'$1');
  if (section.trim().isEmpty || section.trim().toLowerCase() == 'general') {
    return (number < 0 && signHandled ? '-' : '') + formatNumber(n);
  }
  final unquoted = section.replaceAll(RegExp(r'"[^"]*"|\\.|_.|\*.'), '');
  final lower = unquoted.toLowerCase();
  final isDate = RegExp(r'[ydhs]').hasMatch(lower.replaceAll('e+', '').replaceAll('e-', '')) ||
      (lower.contains('m') && !RegExp(r'[0#?]').hasMatch(lower));
  if (isDate) return _formatDate(serialToDate(number), section);
  return _formatNumberPattern(n.abs(), section, signHandled || n >= 0 ? '' : '-');
}

List<String> _splitSections(String pattern) {
  final out = <String>[];
  final buffer = StringBuffer();
  var quoted = false;
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == '"') quoted = !quoted;
    if (c == '\\' && i + 1 < pattern.length) {
      buffer.write(c);
      buffer.write(pattern[++i]);
      continue;
    }
    if (c == ';' && !quoted) {
      out.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.write(c);
  }
  out.add(buffer.toString());
  return out;
}

/// Literal text of a format piece: quotes removed, escapes resolved,
/// padding (`_x`) as a space and fill (`*x`) dropped.
String _literalText(String piece) {
  final out = StringBuffer();
  for (var i = 0; i < piece.length; i++) {
    final c = piece[i];
    if (c == '"') {
      final end = piece.indexOf('"', i + 1);
      if (end < 0) {
        out.write(piece.substring(i + 1));
        break;
      }
      out.write(piece.substring(i + 1, end));
      i = end;
    } else if (c == '\\' && i + 1 < piece.length) {
      out.write(piece[++i]);
    } else if (c == '_' && i + 1 < piece.length) {
      out.write(' ');
      i++;
    } else if (c == '*' && i + 1 < piece.length) {
      i++;
    } else {
      out.write(c);
    }
  }
  return out.toString();
}

String _formatNumberPattern(double value, String section, String sign) {
  // Locate the digit placeholders outside literals.
  var first = -1;
  var last = -1;
  var quoted = false;
  for (var i = 0; i < section.length; i++) {
    final c = section[i];
    if (c == '"') {
      quoted = !quoted;
      continue;
    }
    if (quoted) continue;
    if (c == '\\' || c == '_' || c == '*') {
      i++;
      continue;
    }
    if ('0#?'.contains(c)) {
      if (first < 0) first = i;
      last = i;
    } else if (first >= 0 && (c == ',' || c == '.') && i + 1 < section.length && '0#?'.contains(section[i + 1])) {
      last = i + 1;
    } else if (first >= 0 && (c == 'E' || c == 'e') && i + 1 < section.length && (section[i + 1] == '+' || section[i + 1] == '-')) {
      var j = i + 2;
      while (j < section.length && '0#'.contains(section[j])) {
        j++;
      }
      last = j - 1;
      i = j - 1;
    }
  }
  if (first < 0) return '$sign${_literalText(section)}';
  final fraction = RegExp(r'([#0?]+)?\s*([?#0]+)/([?#0]+|\d+)').firstMatch(section);
  if (fraction != null && !section.contains('.')) {
    return '$sign${_formatFraction(value, fraction.group(1) != null, fraction.group(3)!)}';
  }
  // Commas right after the last digit scale by thousands.
  var scale = 0;
  while (last + 1 + scale < section.length && section[last + 1 + scale] == ',') {
    scale++;
  }
  final prefix = _literalText(section.substring(0, first));
  final suffix = _literalText(section.substring(last + 1 + scale));
  final core = section.substring(first, last + 1);
  var n = value;
  if (section.contains('%')) n *= 100;
  while (scale-- > 0) {
    n /= 1000;
  }
  final eIndex = core.toUpperCase().indexOf('E');
  if (eIndex >= 0) {
    final mantissa = core.substring(0, eIndex);
    final dot = mantissa.indexOf('.');
    final decimals = dot < 0 ? 0 : mantissa.length - dot - 1;
    final text = n.toStringAsExponential(decimals).toUpperCase();
    final parts = text.split('E');
    final exp = int.parse(parts[1]);
    final digits = core.substring(eIndex + 2).length;
    return '$sign$prefix${parts[0]}E${exp < 0 ? '-' : '+'}${exp.abs().toString().padLeft(digits, '0')}$suffix';
  }
  final dot = core.indexOf('.');
  final intPart = dot < 0 ? core : core.substring(0, dot);
  final fracPart = dot < 0 ? '' : core.substring(dot + 1).replaceAll(',', '');
  final minDecimals = fracPart.replaceAll(RegExp(r'[#?]'), '').length;
  final maxDecimals = fracPart.length;
  var text = n.toStringAsFixed(maxDecimals);
  if (maxDecimals > minDecimals && text.contains('.')) {
    var trimmed = text;
    while (trimmed.endsWith('0') && trimmed.length - trimmed.indexOf('.') - 1 > minDecimals) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.endsWith('.')) trimmed = trimmed.substring(0, trimmed.length - 1);
    text = trimmed;
  }
  var whole = text.split('.')[0];
  final frac = text.contains('.') ? text.split('.')[1] : '';
  final minInt = intPart.replaceAll(RegExp(r'[#?,]'), '').length;
  if (whole == '0' && minInt == 0) whole = '';
  whole = whole.padLeft(minInt, '0');
  if (intPart.contains(',')) {
    final buffer = StringBuffer();
    for (var i = 0; i < whole.length; i++) {
      if (i > 0 && (whole.length - i) % 3 == 0) buffer.write(',');
      buffer.write(whole[i]);
    }
    whole = buffer.toString();
  }
  final body = frac.isEmpty ? (dot >= 0 && maxDecimals == 0 ? '$whole.' : whole) : '$whole.$frac';
  return '$sign$prefix$body$suffix';
}

String _formatFraction(double value, bool whole, String denominator) {
  var intPart = whole ? value.floor() : 0;
  var frac = value - intPart;
  int num, den;
  final fixed = int.tryParse(denominator);
  if (fixed != null) {
    den = fixed;
    num = (frac * den).round();
  } else {
    final maxDen = math.pow(10, denominator.length).toInt() - 1;
    var bestNum = 0, bestDen = 1;
    var bestErr = frac.abs();
    for (var d = 1; d <= maxDen; d++) {
      final n = (frac * d).round();
      final err = (frac - n / d).abs();
      if (err < bestErr - 1e-12) {
        bestErr = err;
        bestNum = n;
        bestDen = d;
      }
    }
    num = bestNum;
    den = bestDen;
  }
  if (num == den) {
    intPart += 1;
    num = 0;
  }
  if (num == 0) return whole ? '$intPart' : '0';
  return whole && intPart != 0 ? '$intPart $num/$den' : '${whole ? '' : ''}${whole ? num : num + intPart * den}/$den';
}

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _dayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String _formatDate(DateTime date, String section) {
  final tokens = RegExp(
    r'"[^"]*"|\\.|_.|\*.|yyyy|yy|mmmm|mmm|mm|m|dddd|ddd|dd|d|hh|h|ss|s|AM/PM|A/P|.',
    caseSensitive: false,
  ).allMatches(section).map((m) => m.group(0)!).toList();
  final ampm = tokens.any((t) => t.toUpperCase() == 'AM/PM' || t.toUpperCase() == 'A/P');
  String two(int v) => v.toString().padLeft(2, '0');
  final out = StringBuffer();
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    final l = t.toLowerCase();
    bool minuteContext() {
      for (var j = i - 1; j >= 0; j--) {
        final p = tokens[j].toLowerCase();
        if (p.startsWith('h')) return true;
        if (RegExp(r'^[ydm]').hasMatch(p) && !p.startsWith('"')) return false;
      }
      for (var j = i + 1; j < tokens.length; j++) {
        final p = tokens[j].toLowerCase();
        if (p.startsWith('s')) return true;
        if (RegExp(r'^[ydhm]').hasMatch(p) && !p.startsWith('"')) return false;
      }
      return false;
    }

    final hour12 = date.hour % 12 == 0 ? 12 : date.hour % 12;
    switch (l) {
      case 'yyyy':
        out.write(date.year);
      case 'yy':
        out.write(two(date.year % 100));
      case 'mmmm':
        out.write(_monthNames[date.month - 1]);
      case 'mmm':
        out.write(_monthNames[date.month - 1].substring(0, 3));
      case 'mm':
        out.write(minuteContext() ? two(date.minute) : two(date.month));
      case 'm':
        out.write(minuteContext() ? '${date.minute}' : '${date.month}');
      case 'dddd':
        out.write(_dayNames[date.weekday - 1]);
      case 'ddd':
        out.write(_dayNames[date.weekday - 1].substring(0, 3));
      case 'dd':
        out.write(two(date.day));
      case 'd':
        out.write(date.day);
      case 'hh':
        out.write(two(ampm ? hour12 : date.hour));
      case 'h':
        out.write(ampm ? hour12 : date.hour);
      case 'ss':
        out.write(two(date.second));
      case 's':
        out.write(date.second);
      case 'am/pm':
        out.write(date.hour < 12 ? 'AM' : 'PM');
      case 'a/p':
        out.write(date.hour < 12 ? 'A' : 'P');
      default:
        out.write(_literalText(t));
    }
  }
  return out.toString();
}
