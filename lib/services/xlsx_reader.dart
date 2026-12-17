import 'dart:convert';

import 'package:archive/archive.dart';

/// خواندن جدول‌های یک فایل XLSX بدون پکیج `excel`.
///
/// XLSX یک زیپ از چند فایل XML است. متن سلول‌ها یا در `xl/sharedStrings.xml`
/// است یا مستقیم در شیت (`inlineStr`)، و عددها در `<v>` می‌آیند. این خواندن
/// مستقیم به نسخهٔ پکیج‌ها وابسته نیست و عدد را هم درست برمی‌گرداند.
///
/// این تابع برای `compute` نوشته شده است: ورودی و خروجی فقط Map و List است.
List<Map<String, dynamic>> parseXlsxTables(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final maxRows = (args['maxRows'] as int?) ?? 200;
  final maxColumns = (args['maxColumns'] as int?) ?? 25;

  final entries = <String, List<int>>{};
  final archive = ZipDecoder().decodeBytes(bytes);
  for (final file in archive.files) {
    if (!file.isFile) continue;
    entries[file.name] = file.content;
  }

  final sharedBytes = entries['xl/sharedStrings.xml'];
  final shared = sharedBytes == null
      ? const <String>[]
      : _sharedStrings(utf8.decode(sharedBytes, allowMalformed: true));

  final names = _sheetNames(entries['xl/workbook.xml']);
  final paths = entries.keys
      .where((name) => name.startsWith('xl/worksheets/sheet'))
      .toList()
    ..sort(_bySheetNumber);

  final result = <Map<String, dynamic>>[];
  for (var i = 0; i < paths.length; i++) {
    final xml = utf8.decode(entries[paths[i]]!, allowMalformed: true);
    final parsed = _sheetRows(xml, shared, maxRows, maxColumns);
    result.add({
      'name': i < names.length ? names[i] : 'شیت ${i + 1}',
      'rows': parsed.rows,
      'total': parsed.total,
    });
  }
  return result;
}

class _ParsedSheet {
  const _ParsedSheet(this.rows, this.total);

  final List<List<String>> rows;
  final int total;
}

_ParsedSheet _sheetRows(
  String xml,
  List<String> shared,
  int maxRows,
  int maxColumns,
) {
  final rows = <List<String>>[];
  var total = 0;

  for (final rowMatch
      in RegExp(r'<row\b[^>]*>(.*?)</row>', dotAll: true).allMatches(xml)) {
    total++;
    if (rows.length >= maxRows) continue;

    final cells = <String>[];
    for (final cell in RegExp(r'<c\b([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true)
        .allMatches(rowMatch.group(1) ?? '')) {
      final attrs = cell.group(1) ?? '';
      final inner = cell.group(2) ?? '';

      final reference = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs);
      var column = reference == null ? cells.length : _columnIndex(reference.group(1)!);
      if (column < 0) column = cells.length;
      if (column >= maxColumns) continue;
      while (cells.length < column) {
        cells.add('');
      }

      cells.add(_cellText(attrs, inner, shared));
    }

    while (cells.isNotEmpty && cells.last.trim().isEmpty) {
      cells.removeLast();
    }
    rows.add(cells);
  }

  return _ParsedSheet(rows, total);
}

String _cellText(String attrs, String inner, List<String> shared) {
  final type = RegExp(r'\bt="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';

  switch (type) {
    case 's':
      final index = int.tryParse(_valueTag(inner));
      if (index == null || index < 0 || index >= shared.length) return '';
      return shared[index];
    case 'inlineStr':
      return _textRuns(inner);
    case 'b':
      return _valueTag(inner) == '1' ? 'TRUE' : 'FALSE';
    case 'e':
      return '';
    default:
      return _valueTag(inner);
  }
}

List<String> _sharedStrings(String xml) {
  return RegExp(r'<si>(.*?)</si>', dotAll: true)
      .allMatches(xml)
      .map((match) => _textRuns(match.group(1) ?? ''))
      .toList();
}

/// همهٔ `<t>`های یک قطعه را کنار هم می‌گذارد (متن مشترک و متن درون‌خطی).
String _textRuns(String xml) {
  final buffer = StringBuffer();
  for (final match
      in RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).allMatches(xml)) {
    buffer.write(_unescapeXml(match.group(1) ?? ''));
  }
  return buffer.toString();
}

String _valueTag(String inner) {
  final match = RegExp(r'<v>(.*?)</v>', dotAll: true).firstMatch(inner);
  return match == null ? '' : _unescapeXml(match.group(1) ?? '');
}

int _columnIndex(String letters) {
  var index = 0;
  for (final code in letters.codeUnits) {
    final upper = code >= 97 ? code - 32 : code;
    if (upper < 65 || upper > 90) break;
    index = index * 26 + (upper - 64);
  }
  return index - 1;
}

List<String> _sheetNames(List<int>? bytes) {
  if (bytes == null) return const [];
  final xml = utf8.decode(bytes, allowMalformed: true);
  return RegExp(r'<sheet\b[^>]*\bname="([^"]*)"')
      .allMatches(xml)
      .map((match) => _unescapeXml(match.group(1) ?? ''))
      .toList();
}

int _bySheetNumber(String a, String b) {
  int number(String path) {
    final match = RegExp(r'sheet(\d+)').firstMatch(path);
    return int.tryParse(match?.group(1) ?? '') ?? 0;
  }

  return number(a).compareTo(number(b));
}

String _unescapeXml(String input) {
  // بعضی فایل‌های اکسل حرف‌های فارسی را به‌جای خود حرف، به‌صورت کد عددی
  // HTML می‌نویسند (مثل `&#1740;`). این کدها باید به حرف واقعی برگردند.
  var out = input.replaceAllMapped(
    RegExp(r'&#x([0-9a-fA-F]+);'),
    (match) => _charFromCode(match.group(1)!, 16),
  );
  out = out.replaceAllMapped(
    RegExp(r'&#(\d+);'),
    (match) => _charFromCode(match.group(1)!, 10),
  );
  // کدهای داخلی اکسل برای کاراکترهای کنترلی مثل `_x000D_`.
  out = out.replaceAllMapped(
    RegExp(r'_x([0-9A-Fa-f]{4})_'),
    (match) => _charFromCode(match.group(1)!, 16),
  );
  return out
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}

String _charFromCode(String code, int radix) {
  final value = int.tryParse(code, radix: radix);
  if (value == null || value <= 0 || value > 0x10FFFF) return '';
  if (value == 0x0D || value == 0x0A) return ' ';
  return String.fromCharCode(value);
}
