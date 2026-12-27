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
};

const Set<String> _volatileFunctions = {'TODAY', 'NOW'};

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
