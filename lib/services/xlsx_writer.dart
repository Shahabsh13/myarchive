import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';

/// نوشتن یک خانهٔ XLSX بدون پکیج `excel` و بدون خراب کردن بقیهٔ فایل.
///
/// فقط همان خانهٔ انتخاب‌شده عوض می‌شود؛ بقیهٔ شیت‌ها، برگه‌ها، استایل‌ها و
/// محتوا دست‌نخورده می‌مانند. متن‌ها به‌صورت `inlineStr` نوشته می‌شوند و
/// عددها به‌صورت عدد.
///
/// این تابع برای `compute` نوشته شده است: ورودی و خروجی فقط Map و List است.
List<int> patchXlsxCell(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final rowIndex = (args['row'] as int?) ?? 0;
  final columnIndex = (args['column'] as int?) ?? 0;
  final value = (args['value'] as String?) ?? '';
  final style = ((args['style'] as Map?) ?? const {}).cast<String, dynamic>();
  final styleOnly = args['styleOnly'] == true;

  final archive = ZipDecoder().decodeBytes(bytes);
  final paths = archive.files
      .where(
        (file) => file.isFile && file.name.startsWith('xl/worksheets/sheet'),
      )
      .map((file) => file.name)
      .toList()
    ..sort(_bySheetNumber);
  if (sheetIndex < 0 || sheetIndex >= paths.length) return bytes;

  final target = paths[sheetIndex];
  final xml = utf8.decode(
    archive.files.firstWhere((file) => file.name == target).content,
    allowMalformed: true,
  );

  String? patchedStyles;
  var forcedStyle = '';
  if (style.isNotEmpty) {
    final stylesEntry = archive.files
        .where((file) => file.isFile && file.name == 'xl/styles.xml')
        .toList();
    if (stylesEntry.isNotEmpty) {
      final base = _cellStyleIndex(xml, rowIndex + 1, columnIndex);
      final updated = _applyCellStyle(
        utf8.decode(stylesEntry.first.content, allowMalformed: true),
        base,
        style,
      );
      patchedStyles = updated.stylesXml;
      forcedStyle = 's="${updated.index}"';
    }
  }

  final forced = forcedStyle.isEmpty ? null : forcedStyle;
  final names = styleOnly
      ? const <String, String>{}
      : _namesForSheet(archive, sheetIndex);
  final patchedXml = styleOnly
      ? _patchCellStyleOnly(xml, rowIndex + 1, columnIndex, forcedStyle)
      : _patchSheetXml(xml, rowIndex + 1, columnIndex, value, forced, names);

  final replacements = <String, String>{target: patchedXml};
  if (patchedStyles != null) replacements['xl/styles.xml'] = patchedStyles;
  return _zipReplace(archive, replacements);
}

String _patchSheetXml(
  String xml,
  int rowNumber,
  int column,
  String value, [
  String? forcedStyle,
  Map<String, String>? names,
]) {
  if (xml.contains('<sheetData/>')) {
    xml = xml.replaceFirst('<sheetData/>', '<sheetData></sheetData>');
  }
  final ref = '${_columnName(column)}$rowNumber';
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  for (final row in rowPattern.allMatches(xml)) {
    final attrs = (row.group(1) ?? '').replaceFirst(RegExp(r'/\s*$'), '');
    final numberMatch = RegExp(r'\br="(\d+)"').firstMatch(attrs);
    if (numberMatch == null ||
        int.tryParse(numberMatch.group(1)!) != rowNumber) {
      continue;
    }
    final inner = row.group(2) ?? '';
    final nextInner = _patchRowInner(
      inner,
      ref,
      column,
      value,
      forcedStyle,
      xml,
      names,
    );
    final replacement = '<row$attrs>$nextInner</row>';
    return xml.replaceRange(row.start, row.end, replacement);
  }

  // ردیف وجود ندارد؛ یک ردیف تازه در جای درست (به ترتیب شماره) می‌سازیم.
  final newRow =
      '<row r="$rowNumber">${_cellXml(ref, forcedStyle, value, xml, names)}</row>';
  final dataEnd = xml.lastIndexOf('</sheetData>');
  if (dataEnd == -1) return xml;
  var insertAt = dataEnd;
  for (final row in rowPattern.allMatches(xml)) {
    final attrs = row.group(1) ?? '';
    final numberMatch = RegExp(r'\br="(\d+)"').firstMatch(attrs);
    final number = int.tryParse(numberMatch?.group(1) ?? '');
    if (number != null && number > rowNumber) {
      insertAt = row.start;
      break;
    }
  }
  return xml.replaceRange(insertAt, insertAt, newRow);
}

String _patchRowInner(
  String inner,
  String ref,
  int column,
  String value,
  String? forcedStyle,
  String sheetXml, [
  Map<String, String>? names,
]) {
  final cellPattern = RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)');
  for (final cell in cellPattern.allMatches(inner)) {
    final attrs = cell.group(1) ?? '';
    final refMatch = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs);
    if (refMatch == null || refMatch.group(1) != _columnName(column)) continue;
    final style = forcedStyle ?? _styleAttr(attrs);
    return inner.replaceRange(
      cell.start,
      cell.end,
      _cellXml(ref, style, value, sheetXml, names),
    );
  }

  // خانه در این ردیف نیست؛ به ترتیب ستون اضافه می‌شود.
  var insertAt = inner.length;
  for (final cell in cellPattern.allMatches(inner)) {
    final attrs = cell.group(1) ?? '';
    final refMatch = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs);
    if (refMatch == null) continue;
    if (_columnIndex(refMatch.group(1)!) > column) {
      insertAt = cell.start;
      break;
    }
  }
  return inner.replaceRange(
    insertAt,
    insertAt,
    _cellXml(ref, forcedStyle, value, sheetXml, names),
  );
}

String? _styleAttr(String attrs) {
  final match = RegExp(r'\bs="[^"]*"').firstMatch(attrs);
  return match?.group(0);
}

String _cellXml(
  String ref,
  String? style,
  String value, [
  String? sheetXml,
  Map<String, String>? names,
]) {
  final stylePart = style == null ? '' : ' $style';
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '<c r="$ref"$stylePart/>';
  if (trimmed.startsWith('=')) {
    final formula = trimmed.substring(1).trim();
    if (formula.isEmpty) return '<c r="$ref"$stylePart/>';
    final cached = sheetXml == null
        ? null
        : _evaluateFormula(formula, sheetXml, names ?? const {});
    final f = '<f>${_escapeXml(formula)}</f>';
    if (cached != null) {
      final type = double.tryParse(cached) == null ? ' t="str"' : '';
      return '<c r="$ref"$stylePart$type>$f'
          '<v>${_escapeXml(cached)}</v></c>';
    }
    return '<c r="$ref"$stylePart>$f</c>';
  }
  final number = _asNumber(trimmed);
  if (number != null) {
    return '<c r="$ref"$stylePart><v>$number</v></c>';
  }
  return '<c r="$ref"$stylePart t="inlineStr"><is>'
      '<t xml:space="preserve">${_escapeXml(value)}</t></is></c>';
}

/// فرمول‌های سادهٔ اکسل را حساب می‌کند: `=SUM(A1:A5)` و مانند آن.
///
/// پشتیبانی: SUM، AVERAGE/AVG، COUNT، COUNTA، MIN، MAX، MEDIAN، PRODUCT،
/// COUNTIF، SUMIF، IF، IFERROR، ROUND، ABS، POWER، SQRT، INT، MOD،
/// LEN، UPPER، LOWER، TRIM، CONCAT/CONCATENATE. اگر فرمول پشتیبانی نشود
/// `null` برمی‌گردد تا فقط `<f>` نوشته شود و خود اکسل بعداً حسابش کند.
String? _evaluateFormula(
  String formula,
  String sheetXml, [
  Map<String, String> names = const {},
]) {
  var expression = formula.trim();
  if (names.isNotEmpty) {
    for (final entry in names.entries) {
      try {
        expression = expression.replaceAll(
          RegExp(
            '(?<![A-Za-z0-9_])${RegExp.escape(entry.key)}(?![A-Za-z0-9_(])',
            caseSensitive: false,
          ),
          entry.value,
        );
      } catch (_) {}
    }
  }
  final call = RegExp(
    r'^([A-Za-z]+)\s*\((.*)\)$',
    dotAll: true,
  ).firstMatch(expression);
  if (call == null) return null;
  final fn = call.group(1)!.toUpperCase();
  final args = _splitFormulaArgs(call.group(2)!);
  final cells = _cellTexts(sheetXml);

  switch (fn) {
    case 'IF':
      if (args.length != 3) return null;
      final condition = _evalCondition(args[0], cells);
      if (condition == null) return null;
      return _evalScalar(condition ? args[1] : args[2], cells);
    case 'ROUND':
      if (args.isEmpty || args.length > 2) return null;
      final value = _evalNumber(args[0], cells);
      if (value == null) return null;
      final digits = args.length == 2
          ? (_evalNumber(args[1], cells) ?? 0).round()
          : 0;
      var factor = 1.0;
      for (var i = 0; i < digits.abs(); i++) {
        factor *= 10;
      }
      final result = digits >= 0
          ? (value * factor).round() / factor
          : (value / factor).round() * factor;
      return _formatNumber(result.toDouble());
    case 'ABS':
      if (args.length != 1) return null;
      final value = _evalNumber(args[0], cells);
      if (value == null) return null;
      return _formatNumber(value.abs());
    case 'SQRT':
      if (args.length != 1) return null;
      final value = _evalNumber(args[0], cells);
      if (value == null || value < 0) return null;
      return _formatNumber(math.sqrt(value));
    case 'INT':
      if (args.length != 1) return null;
      final value = _evalNumber(args[0], cells);
      if (value == null) return null;
      return _formatNumber(value.floorToDouble());
    case 'POWER':
      if (args.length != 2) return null;
      final base = _evalNumber(args[0], cells);
      final exponent = _evalNumber(args[1], cells);
      if (base == null || exponent == null) return null;
      return _formatNumber(math.pow(base, exponent).toDouble());
    case 'MOD':
      if (args.length != 2) return null;
      final number = _evalNumber(args[0], cells);
      final divisor = _evalNumber(args[1], cells);
      if (number == null || divisor == null || divisor == 0) return null;
      return _formatNumber(number - divisor * (number / divisor).floor());
    case 'LEN':
      if (args.length != 1) return null;
      return '${_evalScalar(args[0], cells).length}';
    case 'UPPER':
      if (args.length != 1) return null;
      return _evalScalar(args[0], cells).toUpperCase();
    case 'LOWER':
      if (args.length != 1) return null;
      return _evalScalar(args[0], cells).toLowerCase();
    case 'TRIM':
      if (args.length != 1) return null;
      return _evalScalar(
        args[0],
        cells,
      ).trim().replaceAll(RegExp(r'\s+'), ' ');
    case 'CONCAT' || 'CONCATENATE':
      if (args.isEmpty) return null;
      final buffer = StringBuffer();
      for (final arg in args) {
        final refs = _rangeRefs(arg);
        if (refs != null) {
          for (final ref in refs) {
            buffer.write(cells[ref] ?? '');
          }
        } else {
          buffer.write(_evalScalar(arg, cells));
        }
      }
      return buffer.toString();
    case 'IFERROR':
      if (args.length != 2) return null;
      final value = _evalScalar(args[0], cells);
      if (value.startsWith('#')) return _evalScalar(args[1], cells);
      return value;
    case 'COUNTIF':
      if (args.length != 2) return null;
      final range = _rangeRefs(args[0]);
      final test = _criteriaTest(args[1]);
      if (range == null || test == null) return null;
      var count = 0;
      for (final ref in range) {
        final raw = cells[ref] ?? '';
        if (raw.trim().isEmpty) continue;
        if (test(raw)) count++;
      }
      return '$count';
    case 'SUMIF':
      if (args.length < 2 || args.length > 3) return null;
      final range = _rangeRefs(args[0]);
      final test = _criteriaTest(args[1]);
      final sumRange = args.length == 3 ? _rangeRefs(args[2]) : range;
      if (range == null || test == null || sumRange == null) return null;
      var total = 0.0;
      for (var i = 0; i < range.length && i < sumRange.length; i++) {
        final raw = cells[range[i]] ?? '';
        if (raw.trim().isEmpty || !test(raw)) continue;
        final n = double.tryParse((cells[sumRange[i]] ?? '').trim());
        if (n != null) total += n;
      }
      return _formatNumber(total);
  }

  const aggregates = {
    'SUM',
    'AVERAGE',
    'AVG',
    'COUNT',
    'MIN',
    'MAX',
    'MEDIAN',
    'PRODUCT',
    'COUNTA',
  };
  if (!aggregates.contains(fn)) return null;
  final values = <double>[];
  var nonEmpty = 0;
  for (final arg in args) {
    if (arg.trim().isEmpty) continue;
    final refs = _rangeRefs(arg);
    if (refs != null) {
      for (final ref in refs) {
        final raw = cells[ref];
        if (raw == null || raw.trim().isEmpty) continue;
        if (fn == 'COUNTA') {
          nonEmpty++;
          continue;
        }
        final n = double.tryParse(raw.trim());
        if (n != null) values.add(n);
      }
      continue;
    }
    final n = double.tryParse(arg.trim());
    if (n != null) {
      nonEmpty++;
      values.add(n);
    }
  }
  if (fn == 'COUNTA') return '$nonEmpty';
  if (fn == 'COUNT') return '${values.length}';
  if (values.isEmpty) return '0';
  final double result;
  switch (fn) {
    case 'SUM':
      result = values.fold<double>(0, (a, b) => a + b);
    case 'AVERAGE' || 'AVG':
      result = values.fold<double>(0, (a, b) => a + b) / values.length;
    case 'MIN':
      result = values.reduce((a, b) => a < b ? a : b);
    case 'MEDIAN':
      final sorted = [...values]..sort();
      final middle = sorted.length ~/ 2;
      result = sorted.length.isOdd
          ? sorted[middle]
          : (sorted[middle - 1] + sorted[middle]) / 2;
    case 'PRODUCT':
      result = values.fold<double>(1, (a, b) => a * b);
    default:
      result = values.reduce((a, b) => a > b ? a : b);
  }
  return _formatNumber(result);
}

/// آرگومان‌های فرمول را از هم جدا می‌کند؛ ویرگول داخل گیومه یا پرانتز را نشکن.
List<String> _splitFormulaArgs(String input) {
  final args = <String>[];
  final buffer = StringBuffer();
  var depth = 0;
  var quoted = false;
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    if (ch == '"') {
      quoted = !quoted;
      buffer.write(ch);
      continue;
    }
    if (!quoted) {
      if (ch == '(') depth++;
      if (ch == ')') depth--;
      if (ch == ',' && depth == 0) {
        args.add(buffer.toString().trim());
        buffer.clear();
        continue;
      }
    }
    buffer.write(ch);
  }
  final last = buffer.toString().trim();
  if (last.isNotEmpty || args.isNotEmpty) args.add(last);
  return args;
}

bool? _evalCondition(String expr, Map<String, String> cells) {
  final match = RegExp(r'^(.*?)(>=|<=|<>|=|>|<)(.*)$').firstMatch(expr.trim());
  if (match == null) return null;
  final leftRaw = match.group(1)!.trim();
  final op = match.group(2)!;
  final rightRaw = match.group(3)!.trim();
  final leftNumber = _evalNumber(leftRaw, cells);
  final rightNumber = _evalNumber(rightRaw, cells);
  if (leftNumber != null && rightNumber != null) {
    switch (op) {
      case '>':
        return leftNumber > rightNumber;
      case '>=':
        return leftNumber >= rightNumber;
      case '<':
        return leftNumber < rightNumber;
      case '<=':
        return leftNumber <= rightNumber;
      case '<>':
        return leftNumber != rightNumber;
      default:
        return leftNumber == rightNumber;
    }
  }
  final left = _evalScalar(leftRaw, cells);
  final right = _evalScalar(rightRaw, cells);
  final compare = left.compareTo(right);
  switch (op) {
    case '>':
      return compare > 0;
    case '>=':
      return compare >= 0;
    case '<':
      return compare < 0;
    case '<=':
      return compare <= 0;
    case '<>':
      return compare != 0;
    default:
      return compare == 0;
  }
}

String _evalScalar(String expr, Map<String, String> cells) {
  final text = expr.trim();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    return text.substring(1, text.length - 1).replaceAll('""', '"');
  }
  final ref = _cellRef(text);
  if (ref != null) {
    final raw = cells[ref];
    if (raw == null) return '';
    final number = double.tryParse(raw.trim());
    return number == null ? raw : _formatNumber(number);
  }
  final number = double.tryParse(text);
  return number == null ? text : _formatNumber(number);
}

double? _evalNumber(String expr, Map<String, String> cells) {
  final text = expr.trim();
  final direct = double.tryParse(text);
  if (direct != null) return direct;
  final ref = _cellRef(text);
  if (ref == null) return null;
  final raw = cells[ref];
  return raw == null ? null : double.tryParse(raw.trim());
}

String? _cellRef(String expr) {
  final match = RegExp(r'^\$?([A-Za-z]+)\$?(\d+)$').firstMatch(expr.trim());
  if (match == null) return null;
  final column = _columnIndex(match.group(1)!.toUpperCase());
  if (column < 0) return null;
  return '${_columnName(column)}${int.parse(match.group(2)!)}';
}

List<String>? _rangeRefs(String expr) {
  final text = expr.trim();
  final single = _cellRef(text);
  if (single != null) return [single];
  final range = RegExp(
    r'^\$?([A-Za-z]+)\$?(\d+):\$?([A-Za-z]+)\$?(\d+)$',
  ).firstMatch(text);
  if (range == null) return null;
  final c1 = _columnIndex(range.group(1)!.toUpperCase());
  final r1 = int.parse(range.group(2)!);
  final c2 = _columnIndex(range.group(3)!.toUpperCase());
  final r2 = int.parse(range.group(4)!);
  if (c1 < 0 || c2 < 0) return null;
  final left = c1 <= c2 ? c1 : c2;
  final right = c1 <= c2 ? c2 : c1;
  final top = r1 <= r2 ? r1 : r2;
  final bottom = r1 <= r2 ? r2 : r1;
  final refs = <String>[];
  for (var r = top; r <= bottom && refs.length < 100000; r++) {
    for (var c = left; c <= right; c++) {
      refs.add('${_columnName(c)}$r');
    }
  }
  return refs;
}

/// شرط COUNTIF/SUMIF را به یک تابع آزمون تبدیل می‌کند (مثل `>5` یا `تهران`).
bool Function(String raw)? _criteriaTest(String criteria) {
  var text = criteria.trim();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    text = text.substring(1, text.length - 1).replaceAll('""', '"');
  }
  var op = '=';
  for (final candidate in ['>=', '<=', '<>', '>', '<', '=']) {
    if (text.startsWith(candidate)) {
      op = candidate;
      text = text.substring(candidate.length).trim();
      break;
    }
  }
  final expected = double.tryParse(text);
  if (expected == null) {
    final right = text.toLowerCase();
    return (raw) {
      final left = raw.trim().toLowerCase();
      return op == '<>' ? left != right : left == right;
    };
  }
  return (raw) {
    final value = double.tryParse(raw.trim());
    if (value == null) return false;
    switch (op) {
      case '>':
        return value > expected;
      case '>=':
        return value >= expected;
      case '<':
        return value < expected;
      case '<=':
        return value <= expected;
      case '<>':
        return value != expected;
      default:
        return value == expected;
    }
  };
}

/// متن همهٔ خانه‌های یک شیت را برمی‌گرداند (عدد، متن درون‌خطی و غیره).
Map<String, String> _cellTexts(String xml) {
  final map = <String, String>{};
  for (final cell in RegExp(
    r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)',
  ).allMatches(xml)) {
    final attrs = cell.group(1) ?? '';
    final ref = RegExp(r'\br="([A-Z]+\d+)"').firstMatch(attrs)?.group(1);
    if (ref == null) continue;
    final inner = cell.group(2) ?? '';
    final type = RegExp(r'\bt="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';
    String? text;
    if (type == 'inlineStr') {
      final match = RegExp(r'<t[^>]*>([\s\S]*?)</t>').firstMatch(inner);
      text = match?.group(1) ?? '';
    } else {
      text = RegExp(r'<v>([^<]*)</v>').firstMatch(inner)?.group(1);
    }
    if (text != null) map[ref] = _unescapeXml(text);
  }
  return map;
}

String _formatNumber(double value) {
  if (!value.isFinite) return '0';
  if (value == value.roundToDouble() && value.abs() < 1e15) {
    return value.toInt().toString();
  }
  return value
      .toStringAsFixed(6)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// رقم فارسی/عربی را به عدد انگلیسی تبدیل می‌کند؛ اگر عدد نبود `null`.
String? _asNumber(String input) {
  final converted = StringBuffer();
  for (final rune in input.runes) {
    if (rune >= 0x06F0 && rune <= 0x06F9) {
      converted.writeCharCode(rune - 0x06F0 + 0x30);
    } else if (rune >= 0x0660 && rune <= 0x0669) {
      converted.writeCharCode(rune - 0x0660 + 0x30);
    } else {
      converted.writeCharCode(rune);
    }
  }
  final text = converted.toString().trim();
  if (!RegExp(r'^-?\d+(\.\d+)?$').hasMatch(text)) return null;
  return text;
}

String _escapeXml(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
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

int _columnIndex(String letters) {
  var index = 0;
  for (final code in letters.codeUnits) {
    index = index * 26 + (code - 64);
  }
  return index - 1;
}

/// حذف یک ردیف و بالا آوردن ردیف‌های پایین‌ترش.
///
/// اگر برگه فرمول، خانهٔ ادغام‌شده، فیلتر، جدول یا پیوند داشته باشد، دست
/// نمی‌خورد و `ok: false` برمی‌گردد تا فایل خراب نشود.
/// خروجی: `{ok: bool, reason: String?, bytes: List<int>}`.
Map<String, dynamic> deleteXlsxRow(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final rowNumber = ((args['row'] as int?) ?? 0) + 1;

  final archive = ZipDecoder().decodeBytes(bytes);
  final paths = archive.files
      .where(
        (file) => file.isFile && file.name.startsWith('xl/worksheets/sheet'),
      )
      .map((file) => file.name)
      .toList()
    ..sort(_bySheetNumber);
  if (sheetIndex < 0 || sheetIndex >= paths.length) {
    return <String, dynamic>{
      'ok': false,
      'reason': 'sheet',
      'bytes': bytes,
    };
  }
  final target = paths[sheetIndex];
  final xml = utf8.decode(
    archive.files.firstWhere((file) => file.name == target).content,
    allowMalformed: true,
  );
  final blocked = RegExp(
    r'<f\b|<mergeCell|<autoFilter|<tablePart|<dataValidation'
    r'|<conditionalFormatting|<hyperlink',
  );
  if (blocked.hasMatch(xml)) {
    return <String, dynamic>{
      'ok': false,
      'reason': 'complex',
      'bytes': bytes,
    };
  }

  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  final buffer = StringBuffer();
  var cursor = 0;
  var found = false;
  for (final row in rowPattern.allMatches(xml)) {
    final attrs = row.group(1) ?? '';
    final numberMatch = RegExp(r'\br="(\d+)"').firstMatch(attrs);
    final number = int.tryParse(numberMatch?.group(1) ?? '');
    if (number == null) continue;
    buffer.write(xml.substring(cursor, row.start));
    if (number == rowNumber) {
      found = true;
    } else if (number > rowNumber) {
      final newAttrs = attrs.replaceFirst(
        RegExp(r'\br="\d+"'),
        'r="${number - 1}"',
      );
      final inner = row.group(2);
      if (inner == null) {
        buffer.write('<row$newAttrs/>');
      } else {
        final nextInner = inner.replaceAllMapped(
          RegExp(r'(<c\b[^>]*?\br="[A-Z]+)(\d+)(")'),
          (match) =>
              '${match.group(1)}${int.parse(match.group(2)!) - 1}${match.group(3)}',
        );
        buffer.write('<row$newAttrs>$nextInner</row>');
      }
    } else {
      buffer.write(row.group(0)!);
    }
    cursor = row.end;
  }
  buffer.write(xml.substring(cursor));
  if (!found) return <String, dynamic>{'ok': true, 'bytes': bytes};
  final patched = buffer.toString().replaceAll(
    RegExp(r'<dimension\b[^>]*/>'),
    '',
  );

  final out = Archive();
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final content =
        file.name == target ? utf8.encode(patched) : file.content;
    out.addFile(ArchiveFile(file.name, content.length, content));
  }
  return <String, dynamic>{'ok': true, 'bytes': ZipEncoder().encode(out)};
}

/// ساختن یک فایل Excel خالی و معتبر با یک برگه (برای «فایل تازه»).
List<int> createBlankXlsx([DateTime? now]) {
  const head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();
  final entries = <String, String>{
    '[Content_Types].xml': '$head<Types '
        'xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" '
        'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '<Override PartName="/xl/styles.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/docProps/core.xml" '
        'ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '</Types>',
    '_rels/.rels': '$head<Relationships '
        'xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
        'Target="xl/workbook.xml"/>'
        '<Relationship Id="rId2" '
        'Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" '
        'Target="docProps/core.xml"/>'
        '</Relationships>',
    'docProps/core.xml': '$head<cp:coreProperties '
        'xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:title>MyArchive</dc:title>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">$stamp</dcterms:created>'
        '</cp:coreProperties>',
    'xl/workbook.xml': '$head<workbook '
        'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="برگهٔ ۱" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>',
    'xl/_rels/workbook.xml.rels': '$head<Relationships '
        'xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
        'Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" '
        'Target="styles.xml"/>'
        '</Relationships>',
    'xl/styles.xml': '$head<styleSheet '
        'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<fonts count="1"><font><sz val="11"/><name val="Calibri"/>'
        '<family val="2"/></font></fonts>'
        '<fills count="2"><fill><patternFill patternType="none"/></fill>'
        '<fill><patternFill patternType="gray125"/></fill></fills>'
        '<borders count="1"><border><left/><right/><top/><bottom/>'
        '<diagonal/></border></borders>'
        '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" '
        'borderId="0"/></cellStyleXfs>'
        '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" '
        'borderId="0" xfId="0"/></cellXfs>'
        '<cellStyles count="1"><cellStyle name="Normal" xfId="0" '
        'builtinId="0"/></cellStyles>'
        '</styleSheet>',
    'xl/worksheets/sheet1.xml': '$head<worksheet '
        'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetViews><sheetView rightToLeft="1" workbookViewId="0"/>'
        '</sheetViews><sheetData/></worksheet>',
  };
  final archive = Archive();
  entries.forEach((name, text) {
    final data = utf8.encode(text);
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  return ZipEncoder().encode(archive);
}

int _bySheetNumber(String a, String b) {
  int number(String path) {
    final match = RegExp(r'sheet(\d+)').firstMatch(path);
    return int.tryParse(match?.group(1) ?? '') ?? 0;
  }

  return number(a).compareTo(number(b));
}

// ---------------------------------------------------------------------------
// ابزارهای ویرایش بیشتر: قالب‌بندی خانه، درج/حذف ردیف و ستون، برگهٔ تازه،
// ادغام خانه، پهنای ستون، ارتفاع ردیف، نمایش برگه و جستجو/جایگزینی.
// ---------------------------------------------------------------------------

class _SheetFile {
  _SheetFile(this.archive, this.target, this.xml);

  final Archive archive;
  final String target;
  final String xml;
}

_SheetFile? _openSheetFile(List<int> bytes, int sheetIndex) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final paths = archive.files
      .where(
        (file) => file.isFile && file.name.startsWith('xl/worksheets/sheet'),
      )
      .map((file) => file.name)
      .toList()
    ..sort(_bySheetNumber);
  if (sheetIndex < 0 || sheetIndex >= paths.length) return null;
  final target = paths[sheetIndex];
  final xml = utf8.decode(
    archive.files.firstWhere((file) => file.name == target).content,
    allowMalformed: true,
  );
  return _SheetFile(archive, target, xml);
}

List<int> _zipReplace(Archive archive, Map<String, String> texts) {
  final out = Archive();
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final text = texts[file.name];
    final content = text == null ? file.content : utf8.encode(text);
    out.addFile(ArchiveFile(file.name, content.length, content));
  }
  return ZipEncoder().encode(out);
}

/// برگه‌هایی که تغییر ساختار (ردیف/ستون) در آن‌ها خطرناک است.
bool _complexSheet(String xml) {
  return RegExp(
    r'<f\b|<mergeCell|<autoFilter|<tablePart|<dataValidation'
    r'|<conditionalFormatting|<hyperlink',
  ).hasMatch(xml);
}

String _attr(String attrs, String name) {
  return RegExp('\\b$name="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';
}

String _setAttr(String attrs, String name, String value) {
  final pattern = RegExp('\\s*\\b$name="[^"]*"');
  if (pattern.hasMatch(attrs)) {
    return attrs.replaceFirst(pattern, ' $name="$value"');
  }
  return '$attrs $name="$value"';
}

String _removeAttr(String attrs, String name) {
  return attrs.replaceAll(RegExp('\\s*\\b$name="[^"]*"'), '');
}

int? _cellStyleIndex(String xml, int rowNumber, int column) {
  final ref = '${_columnName(column)}$rowNumber';
  final match = RegExp(
    '<c\\b[^>]*\\br="$ref"[^>]*>',
  ).firstMatch(xml);
  if (match == null) return null;
  final s = RegExp(r'\bs="(\d+)"').firstMatch(match.group(0)!)?.group(1);
  return s == null ? null : int.tryParse(s);
}

/// فقط ویژگی استایل خانه را عوض می‌کند و مقدار خانه دست‌نخورده می‌ماند.
String _patchCellStyleOnly(
  String xml,
  int rowNumber,
  int column,
  String styleAttr,
) {
  if (styleAttr.isEmpty) return xml;
  final ref = '${_columnName(column)}$rowNumber';
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  for (final row in rowPattern.allMatches(xml)) {
    final attrs = (row.group(1) ?? '').replaceFirst(RegExp(r'/\s*$'), '');
    final number = int.tryParse(
      RegExp(r'\br="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    if (number != rowNumber) continue;
    final inner = row.group(2) ?? '';
    final cellPattern = RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)');
    for (final cell in cellPattern.allMatches(inner)) {
      final cAttrs = cell.group(1) ?? '';
      if (!cAttrs.contains('r="$ref"')) continue;
      final cleaned = cAttrs
          .replaceAll(RegExp(r'\s*\bs="[^"]*"'), '')
          .trim();
      final newAttrs = '$styleAttr $cleaned';
      final replacement = cell.group(2) == null
          ? '<c $newAttrs/>'
          : '<c $newAttrs>${cell.group(2)}</c>';
      final nextInner = inner.replaceRange(cell.start, cell.end, replacement);
      return xml.replaceRange(
        row.start,
        row.end,
        '<row$attrs>$nextInner</row>',
      );
    }
    final nextInner = _patchRowInner(inner, ref, column, '', styleAttr, xml);
    return xml.replaceRange(
      row.start,
      row.end,
      '<row$attrs>$nextInner</row>',
    );
  }
  return _patchSheetXml(xml, rowNumber, column, '', styleAttr);
}

/// یک `xf` تازه در `styles.xml` می‌سازد و شماره‌اش را برمی‌گرداند.
({String stylesXml, int index}) _applyCellStyle(
  String xml,
  int? baseIndex,
  Map<String, dynamic> style,
) {
  var result = xml;

  if (style.containsKey('bold') ||
      style.containsKey('italic') ||
      style.containsKey('underline') ||
      style.containsKey('fontSize') ||
      style.containsKey('fontName') ||
      style.containsKey('color')) {
    final fontsMatch = RegExp(
      r'<fonts\b([^>]*)>([\s\S]*?)</fonts>',
    ).firstMatch(result);
    if (fontsMatch != null) {
      final fonts = RegExp(r'<font\b[^>]*>[\s\S]*?</font>|<font\b[^>]*/>')
          .allMatches(fontsMatch.group(2) ?? '')
          .map((m) => m.group(0)!)
          .toList();
      // از فونت پایهٔ خانه تقلید می‌شود؛ اگر نبود، پیش‌فرض.
      var baseFont = '<font></font>';
      final baseXf = _xfByIndex(result, baseIndex);
      final fid = int.tryParse(_attr(_xfAttrs(baseXf), 'fontId'));
      if (fid != null && fid >= 0 && fid < fonts.length) {
        baseFont = fonts[fid];
      }
      var inner = RegExp(
        r'<font\b[^>]*>([\s\S]*?)</font>',
      ).firstMatch(baseFont)?.group(1) ??
          '';
      inner = inner.replaceAll(
        RegExp(
          r'<b\b[^>]*/>|<i\b[^>]*/>|<u\b[^>]*/>|<sz\b[^>]*/>'
          r'|<name\b[^>]*/>|<color\b[^>]*/>',
        ),
        '',
      );
      final props = StringBuffer();
      if (style['bold'] == true) props.write('<b/>');
      if (style['italic'] == true) props.write('<i/>');
      if (style['underline'] == true) props.write('<u/>');
      final fontSize = style['fontSize'];
      if (fontSize is num && fontSize >= 6 && fontSize <= 72) {
        props.write('<sz val="${_formatNumber(fontSize.toDouble())}"/>');
      }
      final color = style['color'];
      if (color is String && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color)) {
        props.write('<color rgb="FF${color.toUpperCase()}"/>');
      }
      final fontName = style['fontName'];
      if (fontName is String && fontName.trim().isNotEmpty) {
        final safeName = fontName.trim().replaceAll('"', '');
        props.write('<name val="$safeName"/>');
      }
      fonts.add('<font>$props$inner</font>');
      final attrs = _setAttr(fontsMatch.group(1) ?? '', 'count', '${fonts.length}');
      result = result.replaceRange(
        fontsMatch.start,
        fontsMatch.end,
        '<fonts$attrs>${fonts.join()}</fonts>',
      );
    }
  }

  if (style.containsKey('fill')) {
    final fillsMatch = RegExp(
      r'<fills\b([^>]*)>([\s\S]*?)</fills>',
    ).firstMatch(result);
    if (fillsMatch != null) {
      final fills = RegExp(r'<fill\b[^>]*>[\s\S]*?</fill>|<fill\b[^>]*/>')
          .allMatches(fillsMatch.group(2) ?? '')
          .map((m) => m.group(0)!)
          .toList();
      final hex = style['fill'];
      final fill = hex is String && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(hex)
          ? '<fill><patternFill patternType="solid"><fgColor rgb="FF${hex.toUpperCase()}"/><bgColor indexed="64"/></patternFill></fill>'
          : '<fill><patternFill patternType="none"/></fill>';
      fills.add(fill);
      final attrs = _setAttr(fillsMatch.group(1) ?? '', 'count', '${fills.length}');
      result = result.replaceRange(
        fillsMatch.start,
        fillsMatch.end,
        '<fills$attrs>${fills.join()}</fills>',
      );
    }
  }

  if (style.containsKey('border')) {
    final bordersMatch = RegExp(
      r'<borders\b([^>]*)>([\s\S]*?)</borders>',
    ).firstMatch(result);
    if (bordersMatch != null) {
      final borders = RegExp(r'<border\b[^>]*>[\s\S]*?</border>|<border\b[^>]*/>')
          .allMatches(bordersMatch.group(2) ?? '')
          .map((m) => m.group(0)!)
          .toList();
      final on = style['border'] == true;
      final border = on
          ? '<border><left style="thin"><color indexed="64"/></left>'
                '<right style="thin"><color indexed="64"/></right>'
                '<top style="thin"><color indexed="64"/></top>'
                '<bottom style="thin"><color indexed="64"/></bottom>'
                '<diagonal/></border>'
          : '<border><left/><right/><top/><bottom/><diagonal/></border>';
      borders.add(border);
      final attrsB = _setAttr(
        bordersMatch.group(1) ?? '',
        'count',
        '${borders.length}',
      );
      result = result.replaceRange(
        bordersMatch.start,
        bordersMatch.end,
        '<borders$attrsB>${borders.join()}</borders>',
      );
    }
  }

  final xfsMatch = RegExp(
    r'<cellXfs\b([^>]*)>([\s\S]*?)</cellXfs>',
  ).firstMatch(result);
  if (xfsMatch == null) return (stylesXml: result, index: baseIndex ?? 0);
  final xfs = RegExp(r'<xf\b[^>]*?(?:/>|>[\s\S]*?</xf>)')
      .allMatches(xfsMatch.group(2) ?? '')
      .map((m) => m.group(0)!)
      .toList();
  final base = (baseIndex != null && baseIndex >= 0 && baseIndex < xfs.length)
      ? xfs[baseIndex]
      : '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>';
  var attrs = _xfAttrs(base);
  var inner = RegExp(
    r'<xf\b[^>]*>([\s\S]*?)</xf>',
  ).firstMatch(base)?.group(1) ??
      '';

  // فونت و رنگ زمینهٔ تازه، آخرین عضو فهرست‌اند.
  final fontsAfter = RegExp(
    r'<fonts\b[^>]*>([\s\S]*?)</fonts>',
  ).allMatches(result).expand((m) => RegExp(r'<font\b').allMatches(m.group(1) ?? '')).length;
  final fillsAfter = RegExp(
    r'<fills\b[^>]*>([\s\S]*?)</fills>',
  ).allMatches(result).expand((m) => RegExp(r'<fill\b').allMatches(m.group(1) ?? '')).length;
  final bordersAfter = RegExp(
    r'<borders\b[^>]*>([\s\S]*?)</borders>',
  ).allMatches(result).expand((m) => RegExp(r'<border\b').allMatches(m.group(1) ?? '')).length;
  if (style.containsKey('bold') ||
      style.containsKey('italic') ||
      style.containsKey('underline') ||
      style.containsKey('fontSize') ||
      style.containsKey('fontName') ||
      style.containsKey('color')) {
    if (fontsAfter > 0) {
      attrs = _setAttr(attrs, 'fontId', '${fontsAfter - 1}');
      attrs = _setAttr(attrs, 'applyFont', '1');
    }
  }
  if (style.containsKey('fill') && fillsAfter > 0) {
    attrs = _setAttr(attrs, 'fillId', '${fillsAfter - 1}');
    attrs = _setAttr(attrs, 'applyFill', '1');
  }
  if (style.containsKey('border') && bordersAfter > 0) {
    attrs = _setAttr(attrs, 'borderId', '${bordersAfter - 1}');
    attrs = _setAttr(attrs, 'applyBorder', '1');
  }
  if (style.containsKey('numberFormat')) {
    final format = style['numberFormat'] as String? ?? 'general';
    final id = const {
          'percent': '10',
          'thousands': '3',
          'decimal': '2',
          'currency': '7',
          'date': '14',
        }[format] ??
        '0';
    attrs = _setAttr(attrs, 'numFmtId', id);
    attrs = _setAttr(attrs, 'applyNumberFormat', '1');
  } else if (style.containsKey('percent')) {
    attrs = _setAttr(attrs, 'numFmtId', style['percent'] == true ? '10' : '0');
    attrs = _setAttr(attrs, 'applyNumberFormat', '1');
  }
  if (style.containsKey('align') || style.containsKey('wrap')) {
    final align = style['align'] as String? ?? '';
    final wrap = style['wrap'] == true;
    inner = inner.replaceAll(RegExp(r'<alignment\b[^>]*/>'), '');
    final parts = StringBuffer();
    if (align.isNotEmpty) parts.write(' horizontal="$align"');
    if (wrap) parts.write(' wrapText="1"');
    if (parts.isNotEmpty) {
      inner = '<alignment$parts/>$inner';
      attrs = _setAttr(attrs, 'applyAlignment', '1');
    } else {
      attrs = _setAttr(attrs, 'applyAlignment', '0');
    }
  }
  final newXf = inner.isEmpty ? '<xf$attrs/>' : '<xf$attrs>$inner</xf>';
  xfs.add(newXf);
  final newIndex = xfs.length - 1;
  final attrsOut = _setAttr(xfsMatch.group(1) ?? '', 'count', '${xfs.length}');
  result = result.replaceRange(
    xfsMatch.start,
    xfsMatch.end,
    '<cellXfs$attrsOut>${xfs.join()}</cellXfs>',
  );
  return (stylesXml: result, index: newIndex);
}

String _xfAttrs(String? xf) {
  if (xf == null) return '';
  return RegExp(r'^<xf\b([^>]*?)(/?)>').firstMatch(xf)?.group(1) ?? '';
}

String? _xfByIndex(String stylesXml, int? index) {
  if (index == null || index < 0) return null;
  final inner = RegExp(
    r'<cellXfs\b[^>]*>([\s\S]*?)</cellXfs>',
  ).firstMatch(stylesXml)?.group(1) ??
      '';
  final xfs = RegExp(
    r'<xf\b[^>]*?(?:/>|>[\s\S]*?</xf>)',
  ).allMatches(inner).map((m) => m.group(0)!).toList();
  return index < xfs.length ? xfs[index] : null;
}

/// مرتب‌سازی سطرهای یک برگه بر اساس یک ستون (صعودی یا نزولی).
///
/// سطر اول در صورت `hasHeader` سر جایش می‌ماند. اگر برگه فرمول، ادغام،
/// فیلتر یا جدول داشته باشد دست نمی‌خورد.
Map<String, dynamic> sortXlsxRows(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final column = (args['column'] as int?) ?? 0;
  final ascending = args['ascending'] != false;
  final hasHeader = args['hasHeader'] != false;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  if (_complexSheet(sheet.xml)) {
    return {'ok': false, 'reason': 'complex', 'bytes': bytes};
  }
  final xml = sheet.xml;
  final dataMatch = RegExp(
    r'(<sheetData\b[^>]*>)([\s\S]*?)(</sheetData>)',
  ).firstMatch(xml);
  if (dataMatch == null) return {'ok': true, 'bytes': bytes};
  final shared = _sharedStringsOf(sheet.archive);
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  final rows = <({int number, String xml, List<String> cells})>[];
  for (final row in rowPattern.allMatches(dataMatch.group(2)!)) {
    final attrs = row.group(1) ?? '';
    final number = int.tryParse(
      RegExp(r'\br="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    if (number == null) continue;
    rows.add((
      number: number,
      xml: row.group(0)!,
      cells: _rowCellValues(row.group(2) ?? '', shared),
    ));
  }
  if (rows.length <= 1) return {'ok': true, 'bytes': bytes};
  rows.sort((a, b) => a.number.compareTo(b.number));
  final header = hasHeader ? rows.first : null;
  final data = hasHeader ? rows.sublist(1) : rows.toList();
  String sortText(List<String> cells) =>
      column < cells.length ? cells[column].trim() : '';
  data.sort((a, b) {
    final av = sortText(a.cells);
    final bv = sortText(b.cells);
    if (av.isEmpty && bv.isEmpty) return a.number.compareTo(b.number);
    if (av.isEmpty) return 1;
    if (bv.isEmpty) return -1;
    final an = double.tryParse(av);
    final bn = double.tryParse(bv);
    final cmp = an != null && bn != null
        ? an.compareTo(bn)
        : av.toLowerCase().compareTo(bv.toLowerCase());
    return ascending ? cmp : -cmp;
  });
  final ordered = <({int number, String xml, List<String> cells})>[
    if (header != null) header,
    ...data,
  ];
  final buffer = StringBuffer();
  for (var i = 0; i < ordered.length; i++) {
    final targetNumber = i + 1;
    final rowXml = ordered[i].xml;
    final tag = RegExp(r'<row\b([^>]*?)(/?)>').firstMatch(rowXml);
    if (tag == null) {
      buffer.write(rowXml);
      continue;
    }
    final attrs = _setAttr(tag.group(1) ?? '', 'r', '$targetNumber');
    if (tag.group(2) == '/') {
      buffer.write('<row$attrs/>');
      continue;
    }
    final rest = rowXml.substring(tag.end).replaceAllMapped(
      RegExp(r'(<c\b[^>]*?\br="[A-Z]+)(\d+)(")'),
      (m) => '${m.group(1)}$targetNumber${m.group(3)}',
    );
    buffer.write('<row$attrs>$rest');
  }
  final patched = xml.replaceRange(
    dataMatch.start,
    dataMatch.end,
    '${dataMatch.group(1)}${buffer.toString()}${dataMatch.group(3)}',
  );
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: patched}),
  };
}

List<String> _sharedStringsOf(Archive archive) {
  final files = archive.files
      .where((f) => f.isFile && f.name == 'xl/sharedStrings.xml')
      .toList();
  if (files.isEmpty) return const [];
  final xml = utf8.decode(files.first.content, allowMalformed: true);
  return RegExp(r'<si\b[^>]*>([\s\S]*?)</si>').allMatches(xml).map((m) {
    final buffer = StringBuffer();
    for (final t
        in RegExp(r'<t\b[^>]*>([\s\S]*?)</t>').allMatches(m.group(1) ?? '')) {
      buffer.write(_unescapeXml(t.group(1) ?? ''));
    }
    return buffer.toString();
  }).toList();
}

List<String> _rowCellValues(String inner, List<String> shared) {
  final values = <String>[];
  for (final cell
      in RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)').allMatches(inner)) {
    final attrs = cell.group(1) ?? '';
    final body = cell.group(2) ?? '';
    final ref = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs)?.group(1);
    var col = ref == null ? values.length : _columnIndex(ref.toUpperCase());
    if (col < 0) col = values.length;
    while (values.length < col) {
      values.add('');
    }
    final type = RegExp(r'\bt="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';
    String text;
    if (type == 'inlineStr') {
      final buffer = StringBuffer();
      for (final t
          in RegExp(r'<t\b[^>]*>([\s\S]*?)</t>').allMatches(body)) {
        buffer.write(t.group(1) ?? '');
      }
      text = _unescapeXml(buffer.toString());
    } else {
      final raw = RegExp(r'<v>([^<]*)</v>').firstMatch(body)?.group(1) ?? '';
      if (type == 's') {
        final index = int.tryParse(raw);
        text = index != null && index >= 0 && index < shared.length
            ? shared[index]
            : '';
      } else {
        text = _unescapeXml(raw);
      }
    }
    values.add(text);
  }
  return values;
}

/// گذاشتن پیوند روی یک خانه (Hyperlink) با رابطهٔ خارجی در فایل.
Map<String, dynamic> setXlsxHyperlink(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final rowNumber = ((args['row'] as int?) ?? 0) + 1;
  final columnIndex = (args['column'] as int?) ?? 0;
  final url = ((args['url'] as String?) ?? '').trim();
  if (url.isEmpty) return {'ok': false, 'reason': 'url', 'bytes': bytes};
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final ref = '${_columnName(columnIndex)}$rowNumber';
  var xml = sheet.xml;
  final baseName = sheet.target.split('/').last;
  final relsTarget = 'xl/worksheets/_rels/$baseName.rels';
  String relsXml;
  final relsFile = sheet.archive.files
      .where((f) => f.isFile && f.name == relsTarget)
      .toList();
  if (relsFile.isNotEmpty) {
    relsXml = utf8.decode(relsFile.first.content, allowMalformed: true);
  } else {
    relsXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"></Relationships>';
  }
  var maxId = 0;
  for (final m in RegExp(r'Id="rId(\d+)"').allMatches(relsXml)) {
    final n = int.tryParse(m.group(1)!) ?? 0;
    if (n > maxId) maxId = n;
  }
  final rId = 'rId${maxId + 1}';
  final escapedUrl = _escapeXml(url).replaceAll('"', '&quot;');
  final rel =
      '<Relationship Id="$rId" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" '
      'Target="$escapedUrl" TargetMode="External"/>';
  if (relsXml.contains('</Relationships>')) {
    relsXml = relsXml.replaceFirst('</Relationships>', '$rel</Relationships>');
  } else {
    relsXml = relsXml.replaceFirstMapped(
      RegExp(r'<Relationships\b([^>]*)/>'),
      (m) => '<Relationships${m.group(1)}>$rel</Relationships>',
    );
  }
  final link = '<hyperlink ref="$ref" r:id="$rId"/>';
  xml = xml.replaceAll(
    RegExp('<hyperlink\\b[^>]*\\bref="$ref"[^>]*/>'),
    '',
  );
  final linksMatch = RegExp(
    r'<hyperlinks\b[^>]*>([\s\S]*?)</hyperlinks>',
  ).firstMatch(xml);
  if (linksMatch != null) {
    final inner = '${linksMatch.group(1) ?? ''}$link';
    xml = xml.replaceRange(
      linksMatch.start,
      linksMatch.end,
      '<hyperlinks>$inner</hyperlinks>',
    );
  } else {
    const afterTags = [
      'printOptions',
      'pageMargins',
      'pageSetup',
      'headerFooter',
      'drawing',
      'legacyDrawing',
      'tableParts',
      'extLst',
    ];
    var insertAt = xml.lastIndexOf('</worksheet>');
    for (final tag in afterTags) {
      final idx = xml.indexOf('<$tag');
      if (idx != -1 && (insertAt == -1 || idx < insertAt)) insertAt = idx;
    }
    if (insertAt == -1) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
    xml = xml.replaceRange(insertAt, insertAt, '<hyperlinks>$link</hyperlinks>');
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {
      sheet.target: xml,
      relsTarget: relsXml,
    }),
  };
}

/// خواندن قالب فعلی یک خانه: بولد، ایتالیک، رنگ، زمینه، تراز و درصد.
Map<String, dynamic> readXlsxCellStyle(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final result = <String, dynamic>{
    'bold': false,
    'italic': false,
    'underline': false,
    'color': null,
    'fill': null,
    'align': null,
    'percent': false,
    'fontSize': null,
    'fontFamily': null,
    'border': false,
    'wrap': false,
    'numberFormat': 'general',
  };
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final rowNumber = ((args['row'] as int?) ?? 0) + 1;
  final column = (args['column'] as int?) ?? 0;
  final archive = ZipDecoder().decodeBytes(bytes);
  final stylesEntry = archive.files
      .where((file) => file.isFile && file.name == 'xl/styles.xml')
      .toList();
  if (stylesEntry.isEmpty) return result;
  final styles = utf8.decode(stylesEntry.first.content, allowMalformed: true);
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return result;
  final styleIndex = _cellStyleIndex(sheet.xml, rowNumber, column) ?? 0;
  final xf = _xfByIndex(styles, styleIndex);
  if (xf == null) return result;
  final attrs = _xfAttrs(xf);
  final fontId = int.tryParse(_attr(attrs, 'fontId')) ?? 0;
  final fillId = int.tryParse(_attr(attrs, 'fillId')) ?? 0;
  final numFmt = int.tryParse(_attr(attrs, 'numFmtId')) ?? 0;
  final borderId = int.tryParse(_attr(attrs, 'borderId')) ?? 0;
  final align = RegExp(
    r'<alignment\b[^>]*\bhorizontal="([^"]*)"',
  ).firstMatch(xf)?.group(1);
  result['wrap'] = RegExp(
    r'<alignment\b[^>]*\bwrapText="(1|true)"',
  ).hasMatch(xf);

  final fonts = RegExp(r'<font\b[^>]*>[\s\S]*?</font>|<font\b[^>]*/>')
      .allMatches(
        RegExp(r'<fonts\b[^>]*>([\s\S]*?)</fonts>').firstMatch(styles)?.group(1) ?? '',
      )
      .map((m) => m.group(0)!)
      .toList();
  if (fontId >= 0 && fontId < fonts.length) {
    final font = fonts[fontId];
    bool flag(String tag) {
      final match = RegExp('<$tag\\b([^>]*)/?>').firstMatch(font);
      if (match == null) return false;
      return !RegExp(r'val="(0|false)"').hasMatch(match.group(1) ?? '');
    }

    result['bold'] = flag('b');
    result['italic'] = flag('i');
    result['underline'] = flag('u');
    final color = RegExp(
      r'<color\b[^>]*\brgb="([0-9A-Fa-f]{8})"',
    ).firstMatch(font)?.group(1);
    if (color != null) result['color'] = color.substring(2).toUpperCase();
    final size = double.tryParse(
      RegExp(r'<sz\b[^>]*\bval="([^"]*)"').firstMatch(font)?.group(1) ?? '',
    );
    if (size != null) result['fontSize'] = size;
    final name = RegExp(
      r'<name\b[^>]*\bval="([^"]*)"',
    ).firstMatch(font)?.group(1);
    if (name != null && name.isNotEmpty) result['fontFamily'] = name;
  }
  final borders = RegExp(r'<border\b[^>]*>[\s\S]*?</border>|<border\b[^>]*/>')
      .allMatches(
        RegExp(r'<borders\b[^>]*>([\s\S]*?)</borders>').firstMatch(styles)?.group(1) ?? '',
      )
      .map((m) => m.group(0)!)
      .toList();
  if (borderId >= 0 &&
      borderId < borders.length &&
      RegExp(r'<(left|right|top|bottom)\b[^>]*\bstyle="(?!none)').hasMatch(borders[borderId])) {
    result['border'] = true;
  }
  final fills = RegExp(r'<fill\b[^>]*>[\s\S]*?</fill>')
      .allMatches(
        RegExp(r'<fills\b[^>]*>([\s\S]*?)</fills>').firstMatch(styles)?.group(1) ?? '',
      )
      .map((m) => m.group(0)!)
      .toList();
  if (fillId >= 0 &&
      fillId < fills.length &&
      fills[fillId].contains('patternType="solid"')) {
    final color = RegExp(
      r'<fgColor\b[^>]*\brgb="([0-9A-Fa-f]{8})"',
    ).firstMatch(fills[fillId])?.group(1);
    if (color != null) result['fill'] = color.substring(2).toUpperCase();
  }
  result['percent'] = numFmt == 9 || numFmt == 10;
  if (numFmt == 9 || numFmt == 10) {
    result['numberFormat'] = 'percent';
  } else if (numFmt == 3 || numFmt == 4) {
    result['numberFormat'] = 'thousands';
  } else if (numFmt == 2) {
    result['numberFormat'] = 'decimal';
  } else if (numFmt == 7) {
    result['numberFormat'] = 'currency';
  } else if (numFmt == 14) {
    result['numberFormat'] = 'date';
  }
  if (align == 'center' || align == 'left' || align == 'right') {
    result['align'] = align;
  }
  return result;
}

/// درج یک ردیف خالی بالای ردیف انتخاب‌شده (ردیف‌های پایین یک شماره پایین می‌روند).
Map<String, dynamic> insertXlsxRow(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final rowNumber = ((args['row'] as int?) ?? 0) + 1;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  if (_complexSheet(sheet.xml)) {
    return {'ok': false, 'reason': 'complex', 'bytes': bytes};
  }
  final xml = sheet.xml;
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  final buffer = StringBuffer();
  var cursor = 0;
  var inserted = false;
  for (final row in rowPattern.allMatches(xml)) {
    final attrs = row.group(1) ?? '';
    final number = int.tryParse(
      RegExp(r'\br="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    if (number == null) continue;
    buffer.write(xml.substring(cursor, row.start));
    if (number >= rowNumber) {
      if (!inserted) {
        buffer.write('<row r="$rowNumber"></row>');
        inserted = true;
      }
      final newAttrs = attrs.replaceFirst(
        RegExp(r'\br="\d+"'),
        'r="${number + 1}"',
      );
      final inner = row.group(2);
      if (inner == null) {
        buffer.write('<row$newAttrs/>');
      } else {
        final nextInner = inner.replaceAllMapped(
          RegExp(r'(<c\b[^>]*?\br="[A-Z]+)(\d+)(")'),
          (m) => '${m.group(1)}${int.parse(m.group(2)!) + 1}${m.group(3)}',
        );
        buffer.write('<row$newAttrs>$nextInner</row>');
      }
    } else {
      buffer.write(row.group(0)!);
    }
    cursor = row.end;
  }
  buffer.write(xml.substring(cursor));
  var patched = buffer.toString();
  if (!inserted) {
    final end = patched.lastIndexOf('</sheetData>');
    if (end != -1) {
      patched = patched.replaceRange(
        end,
        end,
        '<row r="$rowNumber"></row>',
      );
    }
  } else {
    patched = patched.replaceAll(RegExp(r'<dimension\b[^>]*/>'), '');
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: patched}),
  };
}

String _shiftColumns(
  String xml,
  int columnIndex,
  int delta, {
  bool removeTarget = false,
}) {
  final cellPattern = RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)');
  final buffer = StringBuffer();
  var cursor = 0;
  for (final cell in cellPattern.allMatches(xml)) {
    final attrs = cell.group(1) ?? '';
    final refMatch = RegExp(r'\br="([A-Z]+)(\d+)"').firstMatch(attrs);
    if (refMatch == null) continue;
    final index = _columnIndex(refMatch.group(1)!);
    if (removeTarget && index == columnIndex) {
      buffer.write(xml.substring(cursor, cell.start));
      cursor = cell.end;
      continue;
    }
    final shift = index >= columnIndex ? delta : 0;
    if (shift == 0) continue;
    final newRef = 'r="${_columnName(index + shift)}${refMatch.group(2)}"';
    final newAttrs = attrs.replaceFirst(refMatch.group(0)!, newRef);
    buffer.write(xml.substring(cursor, cell.start));
    if (cell.group(2) == null) {
      buffer.write('<c$newAttrs/>');
    } else {
      buffer.write('<c$newAttrs>${cell.group(2)}</c>');
    }
    cursor = cell.end;
  }
  buffer.write(xml.substring(cursor));
  return buffer.toString();
}

/// درج یک ستون خالی در سمت چپ ستون انتخاب‌شده.
Map<String, dynamic> insertXlsxColumn(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final column = (args['column'] as int?) ?? 0;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  if (_complexSheet(sheet.xml)) {
    return {'ok': false, 'reason': 'complex', 'bytes': bytes};
  }
  final patched = _shiftColumns(sheet.xml, column, 1).replaceAll(
    RegExp(r'<dimension\b[^>]*/>'),
    '',
  );
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: patched}),
  };
}

/// حذف ستون انتخاب‌شده و جابه‌جا شدن ستون‌های سمت راستش.
Map<String, dynamic> deleteXlsxColumn(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final column = (args['column'] as int?) ?? 0;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  if (_complexSheet(sheet.xml)) {
    return {'ok': false, 'reason': 'complex', 'bytes': bytes};
  }
  final patched = _shiftColumns(
    sheet.xml,
    column,
    -1,
    removeTarget: true,
  ).replaceAll(RegExp(r'<dimension\b[^>]*/>'), '');
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: patched}),
  };
}

/// تغییر پهنای ستون (به حرف/کاراکتر).
Map<String, dynamic> setXlsxColumnWidth(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final column = (args['column'] as int?) ?? 0;
  final width = ((args['width'] as num?) ?? 12).toDouble().clamp(1, 255).toDouble();
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final number = column + 1;
  final widthText = _formatNumber(width);
  final col = '<col min="$number" max="$number" width="$widthText" '
      'customWidth="1"/>';
  var xml = sheet.xml;
  final colsMatch = RegExp(
    r'<cols\b([^>]*?)(?:/>|>([\s\S]*?)</cols>)',
  ).firstMatch(xml);
  if (colsMatch != null) {
    final attrs = (colsMatch.group(1) ?? '').replaceFirst(
      RegExp(r'/\s*$'),
      '',
    );
    final existing = (colsMatch.group(2) ?? '').replaceAll(
      RegExp('<col\\b[^>]*\\bmin="$number"\\b[^>]*/>'),
      '',
    );
    xml = xml.replaceRange(
      colsMatch.start,
      colsMatch.end,
      '<cols$attrs>$existing$col</cols>',
    );
  } else {
    final at = xml.indexOf(RegExp(r'<sheetData\b'));
    if (at == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    xml = xml.replaceRange(at, at, '<cols>$col</cols>');
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
  };
}

/// تغییر ارتفاع ردیف (به نقطه).
Map<String, dynamic> setXlsxRowHeight(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final rowNumber = ((args['row'] as int?) ?? 0) + 1;
  final height = ((args['height'] as num?) ?? 20).toDouble().clamp(1, 400).toDouble();
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final heightText = _formatNumber(height);
  final xml = sheet.xml;
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  final buffer = StringBuffer();
  var cursor = 0;
  var changed = false;
  var inserted = false;
  for (final row in rowPattern.allMatches(xml)) {
    final attrs = row.group(1) ?? '';
    final number = int.tryParse(
      RegExp(r'\br="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    if (number == null) continue;
    if (!inserted && number > rowNumber) {
      buffer.write(xml.substring(cursor, row.start));
      buffer.write(
        '<row r="$rowNumber" ht="$heightText" customHeight="1"></row>',
      );
      cursor = row.start;
      inserted = true;
    }
    if (number == rowNumber) {
      buffer.write(xml.substring(cursor, row.start));
      var newAttrs = attrs
          .replaceAll(RegExp(r'\s*\bht="[^"]*"|\s*\bcustomHeight="[^"]*"'), '');
      newAttrs = '$newAttrs ht="$heightText" customHeight="1"';
      final inner = row.group(2);
      if (inner == null) {
        buffer.write('<row$newAttrs/>');
      } else {
        buffer.write('<row$newAttrs>$inner</row>');
      }
      cursor = row.end;
      changed = true;
      inserted = true;
    }
  }
  buffer.write(xml.substring(cursor));
  if (!changed && !inserted) {
    var patched = buffer.toString();
    final end = patched.lastIndexOf('</sheetData>');
    if (end == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    patched = patched.replaceRange(
      end,
      end,
      '<row r="$rowNumber" ht="$heightText" customHeight="1"></row>',
    );
    return {
      'ok': true,
      'bytes': _zipReplace(sheet.archive, {sheet.target: patched}),
    };
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: buffer.toString()}),
  };
}

/// افزودن یک برگهٔ خالی تازه به فایل.
///
/// اگر نام خالی باشد، نام بعدی مثل Sheet1 یا Sheet2 انتخاب می‌شود.
Map<String, dynamic> addXlsxSheet(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  var name = ((args['name'] as String?) ?? '').trim();
  final archive = ZipDecoder().decodeBytes(bytes);
  final workbook = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  final rels = archive.files
      .where((f) => f.isFile && f.name == 'xl/_rels/workbook.xml.rels')
      .toList();
  final contentTypes = archive.files
      .where((f) => f.isFile && f.name == '[Content_Types].xml')
      .toList();
  if (workbook.isEmpty || rels.isEmpty || contentTypes.isEmpty) {
    return {'ok': false, 'reason': 'format', 'bytes': bytes};
  }
  var wb = utf8.decode(workbook.first.content, allowMalformed: true);
  var wbRels = utf8.decode(rels.first.content, allowMalformed: true);
  var ct = utf8.decode(contentTypes.first.content, allowMalformed: true);
  final existingNames = RegExp(r'<sheet\b[^>]*\bname="([^"]*)"')
      .allMatches(wb)
      .map((m) => m.group(1)!)
      .toList();
  // نام خالی یعنی نام خودکار مثل Sheet1، Sheet2، ...
  if (name.isEmpty) {
    for (var n = 1; n < 10000; n++) {
      final candidate = 'Sheet$n';
      if (!existingNames.any((existing) => existing == candidate)) {
        name = candidate;
        break;
      }
    }
  }
  if (name.isEmpty) return {'ok': false, 'reason': 'name', 'bytes': bytes};
  if (existingNames.any((n) => n == name)) {
    return {'ok': false, 'reason': 'name', 'bytes': bytes};
  }
  if (!wb.contains('</sheets>')) {
    return {'ok': false, 'reason': 'format', 'bytes': bytes};
  }
  final sheetNumbers = archive.files
      .where((f) => f.isFile && f.name.startsWith('xl/worksheets/sheet'))
      .map((f) => int.tryParse(RegExp(r'sheet(\d+)\.xml$').firstMatch(f.name)?.group(1) ?? '') ?? 0)
      .toList();
  final next = (sheetNumbers.isEmpty
          ? 0
          : sheetNumbers.reduce((a, b) => a > b ? a : b)) +
      1;
  final sheetPath = 'xl/worksheets/sheet$next.xml';
  final sheetIds = RegExp(r'\bsheetId="(\d+)"')
      .allMatches(wb)
      .map((m) => int.parse(m.group(1)!))
      .fold<int>(0, (max, v) => v > max ? v : max);
  final relIds = RegExp(r'\bId="rId(\d+)"')
      .allMatches(wbRels)
      .map((m) => int.parse(m.group(1)!))
      .fold<int>(0, (max, v) => v > max ? v : max);
  final relId = 'rId${relIds + 1}';
  final safeName = _escapeXml(name).replaceAll('"', '&quot;');
  wb = wb.replaceFirst(
    '</sheets>',
    '<sheet name="$safeName" sheetId="${sheetIds + 1}" r:id="$relId"/></sheets>',
  );
  wbRels = wbRels.replaceFirst(
    '</Relationships>',
    '<Relationship Id="$relId" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
        'Target="worksheets/sheet$next.xml"/></Relationships>',
  );
  ct = ct.replaceFirst(
    '</Types>',
    '<Override PartName="/$sheetPath" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>',
  );
  final out = Archive();
  for (final file in archive.files) {
    if (!file.isFile) continue;
    List<int> content = file.content;
    if (file.name == 'xl/workbook.xml') {
      content = utf8.encode(wb);
    } else if (file.name == 'xl/_rels/workbook.xml.rels') {
      content = utf8.encode(wbRels);
    } else if (file.name == '[Content_Types].xml') {
      content = utf8.encode(ct);
    }
    out.addFile(ArchiveFile(file.name, content.length, content));
  }
  const sheetXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<sheetData/></worksheet>';
  final data = utf8.encode(sheetXml);
  out.addFile(ArchiveFile(sheetPath, data.length, data));
  return {
    'ok': true,
    'bytes': ZipEncoder().encode(out),
    'index': existingNames.length,
  };
}

/// تنظیم چاپ برگه: جهت، اندازهٔ کاغذ، حاشیه، چاپ خطوط جدول و سرستون‌ها.
Map<String, dynamic> setXlsxPageSetup(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final orientation = (args['orientation'] as String?) ?? 'portrait';
  final paperSize = (args['paperSize'] as int?) ?? 9;
  final margins = (args['margins'] as String?) ?? 'normal';
  final gridLines = args['printGridlines'] == true;
  final headings = args['printHeadings'] == true;
  const marginValues = {
    'normal': ['0.7', '0.75', '0.3'],
    'narrow': ['0.25', '0.75', '0.3'],
    'wide': ['1', '1', '0.5'],
  };
  final m = marginValues[margins] ?? marginValues['normal']!;
  var xml = sheet.xml;
  xml = _upsertSheetTag(
    xml,
    'printOptions',
    '<printOptions gridLines="${gridLines ? '1' : '0'}" '
        'headings="${headings ? '1' : '0'}"/>',
    const [
      'pageMargins',
      'pageSetup',
      'headerFooter',
      'rowBreaks',
      'colBreaks',
      'drawing',
      'legacyDrawing',
      'tableParts',
      'extLst',
    ],
    mergeExisting: (attrs) {
      var next = _setAttr(attrs, 'gridLines', gridLines ? '1' : '0');
      next = _setAttr(next, 'headings', headings ? '1' : '0');
      return next;
    },
  );
  xml = _upsertSheetTag(
    xml,
    'pageMargins',
    '<pageMargins left="${m[0]}" right="${m[0]}" top="${m[1]}" '
        'bottom="${m[1]}" header="${m[2]}" footer="${m[2]}"/>',
    const [
      'pageSetup',
      'headerFooter',
      'rowBreaks',
      'colBreaks',
      'drawing',
      'legacyDrawing',
      'tableParts',
      'extLst',
    ],
  );
  xml = _upsertSheetTag(
    xml,
    'pageSetup',
    '<pageSetup orientation="$orientation" paperSize="$paperSize"/>',
    const [
      'headerFooter',
      'rowBreaks',
      'colBreaks',
      'drawing',
      'legacyDrawing',
      'tableParts',
      'extLst',
    ],
    mergeExisting: (attrs) {
      var next = _setAttr(attrs, 'orientation', orientation);
      next = _setAttr(next, 'paperSize', '$paperSize');
      return next;
    },
  );
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
  };
}

String _upsertSheetTag(
  String xml,
  String name,
  String fresh,
  List<String> beforeTags, {
  String Function(String attrs)? mergeExisting,
}) {
  final existing = RegExp(
    '<$name\\b([^>]*?)(?:/>|>[\\s\\S]*?</$name>)',
  ).firstMatch(xml);
  if (existing != null) {
    final replacement = mergeExisting == null
        ? fresh
        : '<$name${mergeExisting(existing.group(1) ?? '')}/>';
    return xml.replaceRange(existing.start, existing.end, replacement);
  }
  var insertAt = xml.lastIndexOf('</worksheet>');
  for (final tag in beforeTags) {
    final idx = xml.indexOf('<$tag');
    if (idx != -1 && (insertAt == -1 || idx < insertAt)) insertAt = idx;
  }
  if (insertAt == -1) return xml;
  return xml.replaceRange(insertAt, insertAt, fresh);
}

/// تعیین محدودهٔ چاپ برگه با Defined Name در فایل کاری.
Map<String, dynamic> setXlsxPrintArea(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  const sheetName = '';
  final range = ((args['range'] as String?) ?? '').trim().toUpperCase();
  final match = RegExp(
    r'^([A-Z]+[0-9]+)(?::([A-Z]+[0-9]+))?$',
  ).firstMatch(range);
  if (match == null) {
    return {'ok': false, 'reason': 'range', 'bytes': bytes};
  }
  final archive = ZipDecoder().decodeBytes(bytes);
  final wbFiles = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  if (wbFiles.isEmpty) return {'ok': false, 'reason': 'format', 'bytes': bytes};
  var xml = utf8.decode(wbFiles.first.content, allowMalformed: true);
  var name = sheetName;
  if (name.isEmpty) {
    final sheetTags = RegExp(r'<sheet\b[^>]*>').allMatches(xml).toList();
    if (sheetIndex >= 0 && sheetIndex < sheetTags.length) {
      final tag = sheetTags[sheetIndex].group(0)!;
      name = _unescapeXml(
        RegExp(r'\bname="([^"]*)"').firstMatch(tag)?.group(1) ?? '',
      );
    }
  }
  if (name.isEmpty) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  String absolute(String ref) {
    final m = RegExp(r'^([A-Z]+)([0-9]+)$').firstMatch(ref)!;
    return '\$${m.group(1)}\$${m.group(2)}';
  }

  final end = match.group(2) ?? match.group(1)!;
  final rawArea =
      "'${name.replaceAll("'", "''")}'!${absolute(match.group(1)!)}:${absolute(end)}";
  final definedName =
      '<definedName name="_xlnm.Print_Area" localSheetId="$sheetIndex">'
      '${_escapeXml(rawArea)}</definedName>';
  final namesMatch = RegExp(
    r'<definedNames>([\s\S]*?)</definedNames>',
  ).firstMatch(xml);
  if (namesMatch != null) {
    final inner = namesMatch.group(1) ?? '';
    String? newInner;
    for (final m in RegExp(
      r'<definedName\b[^>]*>[\s\S]*?</definedName>',
    ).allMatches(inner)) {
      final tag = m.group(0)!;
      if (tag.contains('name="_xlnm.Print_Area"') &&
          tag.contains('localSheetId="$sheetIndex"')) {
        newInner = inner.replaceRange(m.start, m.end, definedName);
        break;
      }
    }
    newInner ??= '$inner$definedName';
    xml = xml.replaceRange(
      namesMatch.start,
      namesMatch.end,
      '<definedNames>$newInner</definedNames>',
    );
  } else {
    final names = '<definedNames>$definedName</definedNames>';
    final calc = xml.indexOf('<calcPr');
    final at = calc != -1 ? calc : xml.lastIndexOf('</workbook>');
    if (at == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    xml = xml.replaceRange(at, at, names);
  }
  return {
    'ok': true,
    'bytes': _zipReplace(archive, {'xl/workbook.xml': xml}),
  };
}

/// نام برگه را از فایل کاری می‌خواند (با ایندکس صفرپایه).
String _workbookSheetName(String workbookXml, int sheetIndex) {
  final sheetTags = RegExp(r'<sheet\b[^>]*>').allMatches(workbookXml).toList();
  if (sheetIndex < 0 || sheetIndex >= sheetTags.length) return '';
  final tag = sheetTags[sheetIndex].group(0)!;
  return _unescapeXml(
    RegExp(r'\bname="([^"]*)"').firstMatch(tag)?.group(1) ?? '',
  );
}

/// نام‌های محدودهٔ همین برگه (نام‌های سراسری و محلی) از `xl/workbook.xml`.
Map<String, String> _namesForSheet(Archive archive, int sheetIndex) {
  final wbFiles = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  if (wbFiles.isEmpty) return const {};
  final xml = utf8.decode(wbFiles.first.content, allowMalformed: true);
  final sheetName = _workbookSheetName(xml, sheetIndex);
  final names = <String, String>{};
  for (final m in RegExp(
    r'<definedName\b([^>]*)>([\s\S]*?)</definedName>',
  ).allMatches(xml)) {
    final attrs = m.group(1) ?? '';
    final name = _unescapeXml(_attr(attrs, 'name'));
    if (name.isEmpty || name.toLowerCase().startsWith('_xlnm.')) continue;
    final local = _attr(attrs, 'localSheetId');
    if (local.isNotEmpty && local != '$sheetIndex') continue;
    var ref = _unescapeXml(m.group(2) ?? '').trim();
    final bang = ref.lastIndexOf('!');
    if (bang != -1) {
      var prefix = ref.substring(0, bang);
      if (prefix.startsWith("'") &&
          prefix.endsWith("'") &&
          prefix.length >= 2) {
        prefix = prefix
            .substring(1, prefix.length - 1)
            .replaceAll("''", "'");
      }
      if (prefix != sheetName) continue;
      ref = ref.substring(bang + 1);
    }
    if (RegExp(r'^[$A-Za-z0-9:]+$').hasMatch(ref)) names[name] = ref;
  }
  return names;
}

bool _validDefinedName(String name) {
  if (!RegExp(
    r'^[A-Za-z_\u0600-\u06FF][A-Za-z0-9_.\u0600-\u06FF]*$',
  ).hasMatch(name)) {
    return false;
  }
  // شبیه ارجاع خانه نباشد (مثل A1 یا R1C1).
  if (RegExp(r'^[A-Za-z]{1,3}[0-9]+$').hasMatch(name)) return false;
  return true;
}

String? _absoluteRange(String range) {
  final match = RegExp(
    r'^([A-Z]+[0-9]+)(?::([A-Z]+[0-9]+))?$',
  ).firstMatch(range.trim().toUpperCase());
  if (match == null) return null;
  String absolute(String ref) {
    final m = RegExp(r'^([A-Z]+)([0-9]+)$').firstMatch(ref)!;
    return '\$${m.group(1)}\$${m.group(2)}';
  }

  final end = match.group(2) ?? match.group(1)!;
  return '${absolute(match.group(1)!)}:${absolute(end)}';
}

/// تعریف یک نام برای محدوده (مثل `Sales` برای `A1:B10`) در فایل.
Map<String, dynamic> setXlsxDefinedName(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final name = ((args['name'] as String?) ?? '').trim();
  final range = ((args['range'] as String?) ?? '').trim().toUpperCase();
  if (!_validDefinedName(name)) {
    return {'ok': false, 'reason': 'name', 'bytes': bytes};
  }
  final absoluteRange = _absoluteRange(range);
  if (absoluteRange == null) {
    return {'ok': false, 'reason': 'range', 'bytes': bytes};
  }
  final archive = ZipDecoder().decodeBytes(bytes);
  final wbFiles = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  if (wbFiles.isEmpty) return {'ok': false, 'reason': 'format', 'bytes': bytes};
  var xml = utf8.decode(wbFiles.first.content, allowMalformed: true);
  final sheetName = _workbookSheetName(xml, sheetIndex);
  if (sheetName.isEmpty) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final rawArea =
      "'${sheetName.replaceAll("'", "''")}'!$absoluteRange";
  final defined =
      '<definedName name="$name" localSheetId="$sheetIndex">'
      '${_escapeXml(rawArea)}</definedName>';
  final namesMatch = RegExp(
    r'<definedNames>([\s\S]*?)</definedNames>',
  ).firstMatch(xml);
  if (namesMatch != null) {
    final inner = namesMatch.group(1) ?? '';
    String? newInner;
    for (final m in RegExp(
      r'<definedName\b[^>]*>[\s\S]*?</definedName>',
    ).allMatches(inner)) {
      final tag = m.group(0)!;
      if (tag.contains('name="$name"') &&
          tag.contains('localSheetId="$sheetIndex"')) {
        newInner = inner.replaceRange(m.start, m.end, defined);
        break;
      }
    }
    newInner ??= '$inner$defined';
    xml = xml.replaceRange(
      namesMatch.start,
      namesMatch.end,
      '<definedNames>$newInner</definedNames>',
    );
  } else {
    final names = '<definedNames>$defined</definedNames>';
    final calc = xml.indexOf('<calcPr');
    final at = calc != -1 ? calc : xml.lastIndexOf('</workbook>');
    if (at == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    xml = xml.replaceRange(at, at, names);
  }
  return {
    'ok': true,
    'bytes': _zipReplace(archive, {'xl/workbook.xml': xml}),
  };
}

/// حذف یک نام تعریف‌شده از فایل.
Map<String, dynamic> deleteXlsxDefinedName(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final name = ((args['name'] as String?) ?? '').trim();
  final archive = ZipDecoder().decodeBytes(bytes);
  final wbFiles = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  if (wbFiles.isEmpty) return {'ok': false, 'reason': 'format', 'bytes': bytes};
  var xml = utf8.decode(wbFiles.first.content, allowMalformed: true);
  final namesMatch = RegExp(
    r'<definedNames>([\s\S]*?)</definedNames>',
  ).firstMatch(xml);
  if (namesMatch == null) return {'ok': true, 'bytes': bytes};
  var inner = namesMatch.group(1) ?? '';
  for (final m in RegExp(
    r'<definedName\b[^>]*>[\s\S]*?</definedName>',
  ).allMatches(namesMatch.group(1) ?? '').toList().reversed) {
    final tag = m.group(0)!;
    if (tag.contains('name="$name"') &&
        tag.contains('localSheetId="$sheetIndex"')) {
      inner = inner.replaceRange(m.start, m.end, '');
    }
  }
  xml = xml.replaceRange(
    namesMatch.start,
    namesMatch.end,
    inner.trim().isEmpty ? '' : '<definedNames>$inner</definedNames>',
  );
  return {
    'ok': true,
    'bytes': _zipReplace(archive, {'xl/workbook.xml': xml}),
  };
}

/// فهرست نام‌های تعریف‌شدهٔ کاربر (بدون نام‌های داخلی اکسل).
Map<String, dynamic> listXlsxDefinedNames(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final archive = ZipDecoder().decodeBytes(bytes);
  final wbFiles = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  if (wbFiles.isEmpty) return {'ok': true, 'names': const []};
  final xml = utf8.decode(wbFiles.first.content, allowMalformed: true);
  final names = <Map<String, dynamic>>[];
  for (final m in RegExp(
    r'<definedName\b([^>]*)>([\s\S]*?)</definedName>',
  ).allMatches(xml)) {
    final attrs = m.group(1) ?? '';
    final name = _unescapeXml(_attr(attrs, 'name'));
    if (name.isEmpty || name.toLowerCase().startsWith('_xlnm.')) continue;
    final local = int.tryParse(_attr(attrs, 'localSheetId')) ?? -1;
    names.add({
      'name': name,
      'range': _unescapeXml(m.group(2) ?? '').trim(),
      'sheet': local,
    });
  }
  return {'ok': true, 'names': names};
}

/// همهٔ فرمول‌های پشتیبانی‌شدهٔ برگه را دوباره حساب می‌کند.
Map<String, dynamic> recalculateXlsxSheet(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final names = _namesForSheet(sheet.archive, sheetIndex);
  final xml = sheet.xml;
  var count = 0;
  final updated = xml.replaceAllMapped(
    RegExp(r'<c\b([^>]*)>([\s\S]*?)</c>'),
    (cell) {
      final attrs = cell.group(1) ?? '';
      final inner = cell.group(2) ?? '';
      final fMatch = RegExp(
        r'<f\b[^>]*>([\s\S]*?)</f>',
      ).firstMatch(inner);
      if (fMatch == null) return cell.group(0)!;
      final formula = _unescapeXml(fMatch.group(1) ?? '').trim();
      if (formula.isEmpty) return cell.group(0)!;
      final cached = _evaluateFormula(formula, xml, names);
      if (cached == null) return cell.group(0)!;
      var newAttrs = _removeAttr(attrs, 't');
      if (double.tryParse(cached) == null) {
        newAttrs = _setAttr(newAttrs, 't', 'str');
      }
      final before = inner.substring(0, fMatch.start);
      final after = inner
          .substring(fMatch.end)
          .replaceFirst(RegExp(r'<v>[\s\S]*?</v>'), '');
      count++;
      return '<c$newAttrs>$before${fMatch.group(0)}'
          '<v>${_escapeXml(cached)}</v>$after</c>';
    },
  );
  if (count == 0) return {'ok': true, 'count': 0, 'bytes': bytes};
  return {
    'ok': true,
    'count': count,
    'bytes': _zipReplace(sheet.archive, {sheet.target: updated}),
  };
}

/// ثابت کردن ردیف‌ها و ستون‌های بالا/چپ (`freezeRows`/`freezeColumns`)،
/// ثابت کردن ردیف اول یا ستون اول با `freezeTop`/`freezeColumn`، و راست‌چین
/// کردن برگه (`rtl`).
Map<String, dynamic> setXlsxSheetView(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final freeze = args['freezeTop'] as bool?;
  final freezeColumn = args['freezeColumn'] as bool?;
  final freezeRows = args['freezeRows'] as int?;
  final freezeColumns = args['freezeColumns'] as int?;
  final rtl = args['rtl'] as bool?;
  final newRows = freezeRows != null
      ? math.max(0, freezeRows)
      : (freeze == true ? 1 : 0);
  final newColumns = freezeColumns != null
      ? math.max(0, freezeColumns)
      : (freezeColumn == true ? 1 : 0);
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  var xml = sheet.xml;
  final viewsMatch = RegExp(
    r'<sheetViews\b[^>]*>([\s\S]*?)</sheetViews>',
  ).firstMatch(xml);
  if (viewsMatch != null) {
    final inner = viewsMatch.group(1) ?? '';
    final sv = RegExp(
      r'<sheetView\b([^>]*?)(?:/>|>([\s\S]*?)</sheetView>)',
    ).firstMatch(inner);
    if (sv != null) {
      var attrs = sv.group(1) ?? '';
      var svInner = sv.group(2) ?? '';
      if (rtl != null) {
        attrs = _removeAttr(attrs, 'rightToLeft');
        if (rtl) attrs = _setAttr(attrs, 'rightToLeft', '1');
      }
      if (freeze != null ||
          freezeColumn != null ||
          freezeRows != null ||
          freezeColumns != null) {
        final oldPane =
            RegExp(r'<pane\b[^>]*/>').firstMatch(svInner)?.group(0) ?? '';
        final rowsCount = freezeRows != null
            ? math.max(0, freezeRows)
            : ((freeze ?? _paneSplit(oldPane, 'ySplit') > 0) ? 1 : 0);
        final columnsCount = freezeColumns != null
            ? math.max(0, freezeColumns)
            : ((freezeColumn ?? _paneSplit(oldPane, 'xSplit') > 0) ? 1 : 0);
        svInner = svInner.replaceAll(RegExp(r'<pane\b[^>]*/>'), '');
        final pane = _freezePane(rowsCount, columnsCount);
        if (pane.isNotEmpty) svInner = '$pane$svInner';
      }
      final newView = inner.replaceRange(
        sv.start,
        sv.end,
        '<sheetView$attrs>$svInner</sheetView>',
      );
      xml = xml.replaceRange(
        viewsMatch.start,
        viewsMatch.end,
        '<sheetViews>$newView</sheetViews>',
      );
      return {
        'ok': true,
        'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
      };
    }
    final newViews =
        '<sheetViews>${_newSheetView(rtl, newRows, newColumns)}</sheetViews>';
    xml = xml.replaceRange(viewsMatch.start, viewsMatch.end, newViews);
  } else {
    final newViews =
        '<sheetViews>${_newSheetView(rtl, newRows, newColumns)}</sheetViews>';
    final at = xml.indexOf(RegExp(r'<sheetData\b'));
    if (at == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    xml = xml.replaceRange(at, at, newViews);
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
  };
}

String _newSheetView(bool? rtl, int rows, int columns) {
  final attrs = rtl == true ? ' rightToLeft="1"' : '';
  final pane = _freezePane(rows, columns);
  return '<sheetView workbookViewId="0"$attrs>$pane</sheetView>';
}

int _paneSplit(String pane, String name) {
  final value = RegExp('\\b$name="(\\d+)"').firstMatch(pane)?.group(1);
  return int.tryParse(value ?? '') ?? 0;
}

/// تگ `pane` برای ثابت‌کردن `rows` ردیف بالا و `columns` ستون چپ.
String _freezePane(int rows, int columns) {
  if (rows <= 0 && columns <= 0) return '';
  final topLeft = '${_columnName(columns)}${rows + 1}';
  final attrs = StringBuffer();
  if (columns > 0) attrs.write(' xSplit="$columns"');
  if (rows > 0) attrs.write(' ySplit="$rows"');
  final active = rows > 0 && columns > 0
      ? 'bottomRight'
      : (rows > 0 ? 'bottomLeft' : 'topRight');
  return '<pane$attrs topLeftCell="$topLeft" '
      'activePane="$active" state="frozen"/>';
}

/// ادغام خانه‌های یک محدوده (مثل `A1:B2`).
Map<String, dynamic> mergeXlsxCells(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final raw = ((args['range'] as String?) ?? '').trim().toUpperCase();
  final match = RegExp(r'^([A-Z]+)(\d+):([A-Z]+)(\d+)$').firstMatch(raw);
  if (match == null) return {'ok': false, 'reason': 'range', 'bytes': bytes};
  var c1 = _columnIndex(match.group(1)!);
  var r1 = int.parse(match.group(2)!);
  var c2 = _columnIndex(match.group(3)!);
  var r2 = int.parse(match.group(4)!);
  if (c1 > c2) {
    final t = c1;
    c1 = c2;
    c2 = t;
  }
  if (r1 > r2) {
    final t = r1;
    r1 = r2;
    r2 = t;
  }
  if (c1 == c2 && r1 == r2) {
    return {'ok': false, 'reason': 'range', 'bytes': bytes};
  }
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  var xml = sheet.xml;

  final mergePattern = RegExp(r'<mergeCells\b([^>]*?)>([\s\S]*?)</mergeCells>');
  final existing = mergePattern.firstMatch(xml);
  for (final m in RegExp(
    r'<mergeCell\b[^>]*\bref="([A-Z]+\d+(?::[A-Z]+\d+)?)"',
  ).allMatches(xml)) {
    final ref = m.group(1)!;
    final parts = ref.split(':');
    final a = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(parts[0])!;
    final b = parts.length > 1 ? RegExp(r'^([A-Z]+)(\d+)$').firstMatch(parts[1])! : a;
    final oc1 = _columnIndex(a.group(1)!);
    final or1 = int.parse(a.group(2)!);
    final oc2 = _columnIndex(b.group(1)!);
    final or2 = int.parse(b.group(2)!);
    final overlap = !(c2 < oc1 || c1 > oc2 || r2 < or1 || r1 > or2);
    if (overlap) return {'ok': false, 'reason': 'overlap', 'bytes': bytes};
  }

  final ref = '${_columnName(c1)}$r1:${_columnName(c2)}$r2';
  if (existing != null) {
    final count =
        RegExp(r'<mergeCell\b').allMatches(existing.group(2) ?? '').length + 1;
    final attrs = _setAttr(existing.group(1) ?? '', 'count', '$count');
    xml = xml.replaceRange(
      existing.start,
      existing.end,
      '<mergeCells$attrs>${existing.group(2)}'
          '<mergeCell ref="$ref"/></mergeCells>',
    );
  } else {
    final pos = xml.indexOf('</sheetData>');
    if (pos == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    final end = pos + '</sheetData>'.length;
    xml = xml.replaceRange(
      end,
      end,
      '<mergeCells count="1"><mergeCell ref="$ref"/></mergeCells>',
    );
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
  };
}

/// جستجو و جایگزینی متن در همهٔ برگه‌ها و متن‌های مشترک.
Map<String, dynamic> replaceXlsxText(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final find = (args['find'] as String?) ?? '';
  final replace = (args['replace'] as String?) ?? '';
  if (find.isEmpty) return {'ok': false, 'count': 0, 'bytes': bytes};
  final archive = ZipDecoder().decodeBytes(bytes);
  var count = 0;
  final texts = <String, String>{};
  for (final file in archive.files) {
    if (!file.isFile) continue;
    if (file.name != 'xl/sharedStrings.xml' &&
        !file.name.startsWith('xl/worksheets/sheet')) {
      continue;
    }
    final xml = utf8.decode(file.content, allowMalformed: true);
    final updated = xml.replaceAllMapped(
      RegExp(r'(<t\b[^>]*>)([\s\S]*?)(</t>)'),
      (m) {
        final text = _unescapeXml(m.group(2) ?? '');
        if (!text.contains(find)) return m.group(0)!;
        count += find.allMatches(text).length;
        final next = text.replaceAll(find, replace);
        return '${m.group(1)}${_escapeXml(next)}${m.group(3)}';
      },
    );
    if (updated != xml) texts[file.name] = updated;
  }
  if (count == 0) return {'ok': false, 'count': 0, 'bytes': bytes};
  return {
    'ok': true,
    'count': count,
    'bytes': _zipReplace(archive, texts),
  };
}

/// تگ‌هایی که در ترتیب استاندارد XLSX بعد از `sheetProtection` می‌آیند.
const List<String> _afterSheetProtection = [
  'sheetCalcPr',
  'protectedRanges',
  'scenarios',
  'autoFilter',
  'sortState',
  'dataConsolidate',
  'customSheetViews',
  'mergeCells',
  'phoneticPr',
  'conditionalFormatting',
  'dataValidations',
  'hyperlinks',
  'printOptions',
  'pageMargins',
  'pageSetup',
  'headerFooter',
  'rowBreaks',
  'colBreaks',
  'customProperties',
  'cellWatches',
  'ignoredErrors',
  'smartTags',
  'drawing',
  'legacyDrawing',
  'tableParts',
  'extLst',
];

/// تگ‌هایی که در ترتیب استاندارد XLSX بعد از `workbookProtection` می‌آیند.
const List<String> _afterWorkbookProtection = [
  'bookViews',
  'sheets',
  'functionGroups',
  'externalReferences',
  'definedNames',
  'calcPr',
  'oleSize',
  'customWorkbookViews',
  'pivotCaches',
  'smartTagPr',
  'smartTagTypes',
  'webPublishing',
  'fileRecoveryPr',
  'webPublishObjects',
  'extLst',
];

/// قفل برگه (`protect: true`) یا باز کردن قفل آن.
Map<String, dynamic> setXlsxSheetProtection(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final protect = args['protect'] != false;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  var xml = sheet.xml;
  if (protect) {
    xml = _upsertSheetTag(
      xml,
      'sheetProtection',
      '<sheetProtection sheet="1" objects="1" scenarios="1"/>',
      _afterSheetProtection,
    );
  } else {
    xml = xml.replaceFirst(
      RegExp(
        r'<sheetProtection\b[^>]*/>|<sheetProtection\b[^>]*>[\s\S]*?</sheetProtection>',
      ),
      '',
    );
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
  };
}

/// قفل ساختار فایل کاری (جابه‌جایی و تغییر نام برگه‌ها) یا باز کردن آن.
Map<String, dynamic> setXlsxWorkbookProtection(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final protect = args['protect'] != false;
  final archive = ZipDecoder().decodeBytes(bytes);
  final wbFiles = archive.files
      .where((f) => f.isFile && f.name == 'xl/workbook.xml')
      .toList();
  if (wbFiles.isEmpty) return {'ok': false, 'reason': 'format', 'bytes': bytes};
  var xml = utf8.decode(wbFiles.first.content, allowMalformed: true);
  if (protect) {
    xml = _upsertSheetTag(
      xml,
      'workbookProtection',
      '<workbookProtection lockStructure="1"/>',
      _afterWorkbookProtection,
    );
  } else {
    xml = xml.replaceFirst(
      RegExp(
        r'<workbookProtection\b[^>]*/>|<workbookProtection\b[^>]*>[\s\S]*?</workbookProtection>',
      ),
      '',
    );
  }
  return {
    'ok': true,
    'bytes': _zipReplace(archive, {'xl/workbook.xml': xml}),
  };
}

String _unescapeXml(String input) {
  return input
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}

/// حذف ردیف‌های کاملاً تکراری یک برگه (Remove Duplicates در اکسل).
///
/// اولین ردیف هر مقدار می‌ماند و ردیف‌های تکراری بعدی پاک می‌شوند؛ ردیف‌های
/// باقی‌مانده مثل Sort از یک دوباره شماره‌گذاری می‌شوند.
Map<String, dynamic> removeXlsxDuplicateRows(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final hasHeader = args['hasHeader'] != false;
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  if (_complexSheet(sheet.xml)) {
    return {'ok': false, 'reason': 'complex', 'bytes': bytes};
  }
  final xml = sheet.xml;
  final dataMatch = RegExp(
    r'(<sheetData\b[^>]*>)([\s\S]*?)(</sheetData>)',
  ).firstMatch(xml);
  if (dataMatch == null) return {'ok': true, 'removed': 0, 'bytes': bytes};
  final shared = _sharedStringsOf(sheet.archive);
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  final rows = <({int number, String xml, List<String> cells})>[];
  for (final row in rowPattern.allMatches(dataMatch.group(2)!)) {
    final attrs = row.group(1) ?? '';
    final number = int.tryParse(
      RegExp(r'\br="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    if (number == null) continue;
    rows.add((
      number: number,
      xml: row.group(0)!,
      cells: _rowCellValues(row.group(2) ?? '', shared),
    ));
  }
  if (rows.length <= 1) return {'ok': true, 'removed': 0, 'bytes': bytes};
  rows.sort((a, b) => a.number.compareTo(b.number));
  final kept = <({int number, String xml, List<String> cells})>[];
  final seen = <String>{};
  var removed = 0;
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (hasHeader && i == 0) {
      kept.add(row);
      continue;
    }
    final empty = row.cells.every((v) => v.trim().isEmpty);
    final key = row.cells.map((v) => v.trim()).join('\u0001');
    if (!empty && !seen.add(key)) {
      removed++;
      continue;
    }
    kept.add(row);
  }
  if (removed == 0) return {'ok': true, 'removed': 0, 'bytes': bytes};
  final buffer = StringBuffer();
  for (var i = 0; i < kept.length; i++) {
    final targetNumber = i + 1;
    final rowXml = kept[i].xml;
    final tag = RegExp(r'<row\b([^>]*?)(/?)>').firstMatch(rowXml);
    if (tag == null) {
      buffer.write(rowXml);
      continue;
    }
    final attrs = _setAttr(tag.group(1) ?? '', 'r', '$targetNumber');
    if (tag.group(2) == '/') {
      buffer.write('<row$attrs/>');
      continue;
    }
    final rest = rowXml.substring(tag.end).replaceAllMapped(
      RegExp(r'(<c\b[^>]*?\br="[A-Z]+)(\d+)(")'),
      (m) => '${m.group(1)}$targetNumber${m.group(3)}',
    );
    buffer.write('<row$attrs>$rest');
  }
  final patched = xml.replaceRange(
    dataMatch.start,
    dataMatch.end,
    '${dataMatch.group(1)}${buffer.toString()}${dataMatch.group(3)}',
  );
  return {
    'ok': true,
    'removed': removed,
    'bytes': _zipReplace(sheet.archive, {sheet.target: patched}),
  };
}

/// شکستن متن یک ستون به چند ستون بر اساس جداکننده (Text to Columns در اکسل).
///
/// تکهٔ اول در همان ستون می‌ماند و تکه‌های بعدی در ستون‌های بعدی نوشته می‌شوند؛
/// فقط ردیف‌هایی که متن‌شان جداکننده دارند عوض می‌شوند.
Map<String, dynamic> splitXlsxColumnText(Map<String, dynamic> args) {
  var bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final column = (args['column'] as int?) ?? 0;
  final delimiter = (args['delimiter'] as String?) ?? ',';
  final hasHeader = args['hasHeader'] != false;
  if (delimiter.isEmpty) {
    return {'ok': false, 'reason': 'delimiter', 'bytes': bytes};
  }
  final sheet = _openSheetFile(bytes, sheetIndex);
  if (sheet == null) return {'ok': false, 'reason': 'sheet', 'bytes': bytes};
  final shared = _sharedStringsOf(sheet.archive);
  final dataMatch = RegExp(
    r'<sheetData\b[^>]*>([\s\S]*?)</sheetData>',
  ).firstMatch(sheet.xml);
  if (dataMatch == null) return {'ok': true, 'split': 0, 'bytes': bytes};
  final rows = <({int number, List<String> cells})>[];
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)');
  for (final row in rowPattern.allMatches(dataMatch.group(1)!)) {
    final attrs = row.group(1) ?? '';
    final number = int.tryParse(
      RegExp(r'\br="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    if (number == null) continue;
    rows.add((
      number: number,
      cells: _rowCellValues(row.group(2) ?? '', shared),
    ));
  }
  rows.sort((a, b) => a.number.compareTo(b.number));
  var split = 0;
  for (var i = 0; i < rows.length; i++) {
    if (hasHeader && i == 0) continue;
    final row = rows[i];
    final value = column < row.cells.length ? row.cells[column] : '';
    if (!value.contains(delimiter)) continue;
    final parts = value.split(delimiter).map((p) => p.trim()).toList();
    for (var p = 0; p < parts.length; p++) {
      bytes = patchXlsxCell({
        'bytes': bytes,
        'sheet': sheetIndex,
        'row': row.number - 1,
        'column': column + p,
        'value': parts[p],
      });
    }
    split++;
  }
  return {'ok': true, 'split': split, 'bytes': bytes};
}
