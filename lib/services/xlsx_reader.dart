import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';

import 'formula_engine.dart' show shiftFormula;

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
  final styleBytes = entries['xl/styles.xml'];
  final styleList = styleBytes == null
      ? null
      : _parseCellStyles(utf8.decode(styleBytes, allowMalformed: true));

  final result = <Map<String, dynamic>>[];
  for (var i = 0; i < paths.length; i++) {
    final xml = utf8.decode(entries[paths[i]]!, allowMalformed: true);
    final parsed = _sheetRows(xml, shared, styleList, maxRows, maxColumns);
    final relsPath = 'xl/worksheets/_rels/${paths[i].split('/').last}.rels';
    final relsBytes = entries[relsPath];
    result.add({
      'name': i < names.length ? names[i] : 'Sheet${i + 1}',
      'rows': parsed.rows,
      'total': parsed.total,
      'styles': parsed.styles,
      'formulas': parsed.formulas,
      'colWidths': parsed.colWidths,
      'rowHeights': parsed.rowHeights,
      'defaultColWidth': parsed.defaultColWidth,
      'defaultRowHeight': parsed.defaultRowHeight,
      'merges': parsed.merges,
      'shared': parsed.shared,
      'links': _sheetLinks(
        xml,
        relsBytes == null
            ? null
            : utf8.decode(relsBytes, allowMalformed: true),
      ),
    });
  }
  return result;
}

/// پیوندهای خانه‌های یک برگه: `A1` → آدرس اینترنتی.
Map<String, String> _sheetLinks(String sheetXml, String? relsXml) {
  if (relsXml == null) return const {};
  final targets = <String, String>{};
  for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(relsXml)) {
    final tag = m.group(0)!;
    final id = RegExp(r'\bId="([^"]*)"').firstMatch(tag)?.group(1);
    final target = RegExp(r'\bTarget="([^"]*)"').firstMatch(tag)?.group(1);
    if (id != null && target != null) targets[id] = _unescapeXml(target);
  }
  final links = <String, String>{};
  for (final m in RegExp(r'<hyperlink\b[^>]*/>').allMatches(sheetXml)) {
    final tag = m.group(0)!;
    final ref = RegExp(r'\bref="([^"]*)"').firstMatch(tag)?.group(1);
    final id = RegExp(r'\br:id="([^"]*)"').firstMatch(tag)?.group(1);
    if (ref != null && id != null && targets[id] != null) {
      links[ref] = targets[id]!;
    }
  }
  return links;
}

class _ParsedSheet {
  const _ParsedSheet(
    this.rows,
    this.total,
    this.styles,
    this.formulas, {
    this.colWidths = const {},
    this.rowHeights = const {},
    this.defaultColWidth,
    this.defaultRowHeight,
    this.merges = const [],
    this.shared = const {},
  });

  /// Column widths in Excel character units, by 0-based column (0 = hidden).
  final Map<int, double> colWidths;

  /// Row heights in points, by 0-based row (0 = hidden).
  final Map<int, double> rowHeights;

  /// `<sheetFormatPr>` defaults (character units / points), when given.
  final double? defaultColWidth;
  final double? defaultRowHeight;

  /// Merged ranges such as `A1:C2`.
  final List<String> merges;

  /// Cells whose formula is part of a shared formula: `B3` → `si`; the
  /// master cell of each group is listed too. Keep their `<f>` tags intact.
  final Map<String, int> shared;

  final List<List<String>> rows;
  final int total;

  /// قالب خانه‌ها به‌صورت پراکنده: `A1` → `{bold: true, fill: ...}`.
  final Map<String, Map<String, dynamic>> styles;

  /// فرمول خانه‌ها به‌صورت پراکنده: `A1` → `=SUM(B1:B5)`.
  final Map<String, String> formulas;
}

_ParsedSheet _sheetRows(
  String xml,
  List<String> shared,
  List<Map<String, dynamic>>? styleList,
  int maxRows,
  int maxColumns,
) {
  final rows = <List<String>>[];
  final styles = <String, Map<String, dynamic>>{};
  final formulas = <String, String>{};
  final rowHeights = <int, double>{};
  final sharedFormulas = <String, int>{};
  // Shared formula masters: si → (formula without '=', row, column).
  final sharedMasters = <int, (String, int, int)>{};
  var total = 0;

  for (final rowMatch in RegExp(
    r'<row\b([^>]*?)(?:/>|>(.*?)</row>)',
    dotAll: true,
  ).allMatches(xml)) {
    total++;
    final rowAttrs = rowMatch.group(1) ?? '';
    final rowNumber = int.tryParse(
          RegExp(r'\br="(\d+)"').firstMatch(rowAttrs)?.group(1) ?? '',
        ) ??
        rows.length + 1;
    if (rowNumber <= maxRows) {
      final hidden = RegExp(r'\bhidden="(1|true)"').hasMatch(rowAttrs);
      final ht = double.tryParse(
        RegExp(r'\bht="([^"]*)"').firstMatch(rowAttrs)?.group(1) ?? '',
      );
      if (hidden) {
        rowHeights[rowNumber - 1] = 0;
      } else if (ht != null &&
          RegExp(r'\bcustomHeight="(1|true)"').hasMatch(rowAttrs)) {
        rowHeights[rowNumber - 1] = ht;
      } else if (ht != null && ht > 15.75) {
        // Excel also grows rows for big fonts or wrapped text without
        // marking them custom; honor clearly taller rows.
        rowHeights[rowNumber - 1] = ht;
      }
    }
    if (rowNumber > maxRows || rowNumber < rows.length + 1) continue;
    // Rows that are missing from the XML are empty rows; keep every row at
    // its real index so a cell typed in row 5 is not shown in row 1.
    while (rows.length < rowNumber - 1) {
      rows.add(<String>[]);
    }

    final cells = <String>[];
    for (final cell in RegExp(r'<c\b([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true)
        .allMatches(rowMatch.group(2) ?? '')) {
      final attrs = cell.group(1) ?? '';
      final inner = cell.group(2) ?? '';

      final reference = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs);
      var column = reference == null ? cells.length : _columnIndex(reference.group(1)!);
      if (column < 0) column = cells.length;
      if (column >= maxColumns) continue;
      if (column < cells.length) continue;
      while (cells.length < column) {
        cells.add('');
      }

      final sIndex = int.tryParse(
        RegExp(r'\bs="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
      );
      final key =
          '${reference?.group(1) ?? _columnLetters(column)}$rowNumber';
      if (sIndex != null &&
          styleList != null &&
          sIndex >= 0 &&
          sIndex < styleList.length &&
          styleList[sIndex].isNotEmpty) {
        styles[key] = styleList[sIndex];
      }
      final fTag = RegExp(
        r'<f\b([^>]*?)(?:/>|>([\s\S]*?)</f>)',
      ).firstMatch(inner);
      final formula = fTag?.group(2);
      final fAttrs = fTag?.group(1) ?? '';
      final si = int.tryParse(
        RegExp(r'\bsi="(\d+)"').firstMatch(fAttrs)?.group(1) ?? '',
      );
      final isShared = fAttrs.contains('t="shared"') && si != null;
      if (formula != null && formula.trim().isNotEmpty) {
        final text = _unescapeXml(formula.trim());
        formulas[key] = '=$text';
        if (isShared) {
          sharedFormulas[key] = si;
          sharedMasters[si] = (text, rowNumber - 1, column);
        }
      } else if (isShared) {
        // A shared-formula child: rebuild its formula from the master by
        // moving relative references, like Excel does.
        final master = sharedMasters[si];
        sharedFormulas[key] = si;
        if (master != null) {
          formulas[key] = shiftFormula(
            '=${master.$1}',
            rowNumber - 1 - master.$2,
            column - master.$3,
          );
        }
      }
      cells.add(_cellText(attrs, inner, shared));
    }

    while (cells.isNotEmpty && cells.last.trim().isEmpty) {
      cells.removeLast();
    }
    rows.add(cells);
  }

  final colWidths = <int, double>{};
  final colsInner = RegExp(
    r'<cols\b[^>]*>([\s\S]*?)</cols>',
  ).firstMatch(xml)?.group(1);
  if (colsInner != null) {
    for (final m in RegExp(r'<col\b([^>]*?)/?>').allMatches(colsInner)) {
      final attrs = m.group(1) ?? '';
      final min = int.tryParse(
        RegExp(r'\bmin="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
      );
      final max = int.tryParse(
            RegExp(r'\bmax="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
          ) ??
          min;
      final width = double.tryParse(
        RegExp(r'\bwidth="([^"]*)"').firstMatch(attrs)?.group(1) ?? '',
      );
      final hidden = RegExp(r'\bhidden="(1|true)"').hasMatch(attrs);
      if (min == null || max == null || (width == null && !hidden)) continue;
      // Ranges like min=1 max=16384 style a whole sheet; cap the loop.
      final last = math.min(max, math.max(min, maxColumns));
      for (var c = min; c <= last; c++) {
        colWidths[c - 1] = hidden ? 0 : width!;
      }
    }
  }
  final format = RegExp(r'<sheetFormatPr\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '';
  final defaultColWidth = double.tryParse(
        RegExp(r'\bdefaultColWidth="([^"]*)"').firstMatch(format)?.group(1) ?? '',
      ) ??
      (() {
        final base = double.tryParse(
          RegExp(r'\bbaseColWidth="([^"]*)"').firstMatch(format)?.group(1) ?? '',
        );
        // Excel adds about 0.71 characters of padding to baseColWidth.
        return base == null ? null : base + 0.71;
      })();
  final defaultRowHeight = double.tryParse(
    RegExp(r'\bdefaultRowHeight="([^"]*)"').firstMatch(format)?.group(1) ?? '',
  );
  final merges = <String>[
    for (final m in RegExp(r'<mergeCell\b[^>]*\bref="([^"]+)"').allMatches(xml))
      m.group(1)!,
  ];
  return _ParsedSheet(
    rows,
    total,
    styles,
    formulas,
    colWidths: colWidths,
    rowHeights: rowHeights,
    defaultColWidth: defaultColWidth,
    defaultRowHeight: defaultRowHeight,
    merges: merges,
    shared: sharedFormulas,
  );
}

String _columnLetters(int index) {
  var name = '';
  var value = index;
  do {
    name = String.fromCharCode(65 + (value % 26)) + name;
    value = value ~/ 26 - 1;
  } while (value >= 0);
  return name;
}

/// خواندن `xl/styles.xml`: قالب هر خانه (فونت، رنگ، زمینه، تراز، قالب عدد).
List<Map<String, dynamic>>? _parseCellStyles(String xml) {
  final fontsInner = RegExp(
    r'<fonts\b[^>]*>([\s\S]*?)</fonts>',
  ).firstMatch(xml)?.group(1);
  final fonts = <Map<String, dynamic>>[];
  if (fontsInner != null) {
    for (final font
        in RegExp(r'<font\b[^>]*>[\s\S]*?</font>|<font\b[^>]*/>')
            .allMatches(fontsInner)) {
      final text = font.group(0)!;
      bool flag(String tag) {
        final match = RegExp('<$tag\\b([^>]*)/?>').firstMatch(text);
        if (match == null) return false;
        return !RegExp(r'val="(0|false|none)"').hasMatch(match.group(1) ?? '');
      }

      final map = <String, dynamic>{};
      if (flag('b')) map['bold'] = true;
      if (flag('i')) map['italic'] = true;
      if (flag('u')) map['underline'] = true;
      final color = RegExp(
        r'<color\b[^>]*\brgb="([0-9A-Fa-f]{8})"',
      ).firstMatch(text)?.group(1);
      if (color != null) map['color'] = color.substring(2).toUpperCase();
      final size = double.tryParse(
        RegExp(r'<sz\b[^>]*\bval="([^"]*)"').firstMatch(text)?.group(1) ?? '',
      );
      if (size != null && size != 11) map['fontSize'] = size;
      final name = RegExp(
        r'<name\b[^>]*\bval="([^"]*)"',
      ).firstMatch(text)?.group(1);
      if (name != null && name.isNotEmpty && name != 'Calibri') {
        map['fontFamily'] = name;
      }
      fonts.add(map);
    }
  }
  final fillsInner = RegExp(
    r'<fills\b[^>]*>([\s\S]*?)</fills>',
  ).firstMatch(xml)?.group(1);
  final fills = <String?>[];
  if (fillsInner != null) {
    for (final fill
        in RegExp(r'<fill\b[^>]*>[\s\S]*?</fill>|<fill\b[^>]*/>')
            .allMatches(fillsInner)) {
      final text = fill.group(0)!;
      if (!text.contains('patternType="solid"')) {
        fills.add(null);
        continue;
      }
      final color = RegExp(
        r'<fgColor\b[^>]*\brgb="([0-9A-Fa-f]{8})"',
      ).firstMatch(text)?.group(1);
      fills.add(color == null ? null : color.substring(2).toUpperCase());
    }
  }
  final bordersInner = RegExp(
    r'<borders\b[^>]*>([\s\S]*?)</borders>',
  ).firstMatch(xml)?.group(1);
  final borders = <bool>[];
  if (bordersInner != null) {
    for (final border
        in RegExp(r'<border\b[^>]*>[\s\S]*?</border>|<border\b[^>]*/>')
            .allMatches(bordersInner)) {
      borders.add(
        RegExp(
          r'<(left|right|top|bottom)\b[^>]*\bstyle="(?!none)',
        ).hasMatch(border.group(0)!),
      );
    }
  }
  final numFmtCodes = <int, String>{};
  for (final m in RegExp(r'<numFmt\b([^>]*?)/?>').allMatches(xml)) {
    final attrs = m.group(1) ?? '';
    final id = int.tryParse(
      RegExp(r'\bnumFmtId="(\d+)"').firstMatch(attrs)?.group(1) ?? '',
    );
    final code = RegExp(r'\bformatCode="([^"]*)"').firstMatch(attrs)?.group(1);
    if (id != null && code != null) numFmtCodes[id] = _unescapeXml(code);
  }
  final xfsInner = RegExp(
    r'<cellXfs\b[^>]*>([\s\S]*?)</cellXfs>',
  ).firstMatch(xml)?.group(1);
  if (xfsInner == null) return null;
  final result = <Map<String, dynamic>>[];
  for (final xf
      in RegExp(r'<xf\b[^>]*?(?:/>|>[\s\S]*?</xf>)').allMatches(xfsInner)) {
    final text = xf.group(0)!;
    final attrs = RegExp(r'^<xf\b([^>]*?)/?>').firstMatch(text)?.group(1) ?? '';
    String attr(String name) =>
        RegExp('\\b$name="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';
    final map = <String, dynamic>{};
    final fontId = int.tryParse(attr('fontId'));
    if (fontId != null && fontId >= 0 && fontId < fonts.length) {
      map.addAll(fonts[fontId]);
    }
    final fillId = int.tryParse(attr('fillId'));
    if (fillId != null &&
        fillId >= 0 &&
        fillId < fills.length &&
        fills[fillId] != null) {
      map['fill'] = fills[fillId];
    }
    final borderId = int.tryParse(attr('borderId'));
    if (borderId != null &&
        borderId >= 0 &&
        borderId < borders.length &&
        borders[borderId]) {
      map['border'] = true;
    }
    final numFmt = int.tryParse(attr('numFmtId')) ?? 0;
    if (numFmt == 9 || numFmt == 10) {
      map['numberFormat'] = 'percent';
    } else if (numFmt == 3 || numFmt == 4) {
      map['numberFormat'] = 'thousands';
    } else if (numFmt == 2) {
      map['numberFormat'] = 'decimal';
    } else if (numFmt == 7) {
      map['numberFormat'] = 'currency';
    } else if (numFmt == 14) {
      map['numberFormat'] = 'date';
    }
    final align = RegExp(
      r'<alignment\b[^>]*\bhorizontal="([^"]*)"',
    ).firstMatch(text)?.group(1);
    if (align == 'center' || align == 'left' || align == 'right') {
      map['align'] = align;
    }
    final vertical = RegExp(
      r'<alignment\b[^>]*\bvertical="([^"]*)"',
    ).firstMatch(text)?.group(1);
    if (vertical == 'center' || vertical == 'top') map['valign'] = vertical;
    final code = numFmtCodes[numFmt] ?? _builtinFormatCodes[numFmt];
    if (code != null) map['formatCode'] = code;
    if (RegExp(
      r'<alignment\b[^>]*\bwrapText="(1|true)"',
    ).hasMatch(text)) {
      map['wrap'] = true;
    }
    result.add(map);
  }
  return result;
}

/// Built-in Excel number formats that have a fixed format code.
const Map<int, String> _builtinFormatCodes = {
  1: '0',
  2: '0.00',
  3: '#,##0',
  4: '#,##0.00',
  9: '0%',
  10: '0.00%',
  11: '0.00E+00',
  14: 'yyyy-mm-dd',
  15: 'd-mmm-yy',
  16: 'd-mmm',
  17: 'mmm-yy',
  18: 'h:mm AM/PM',
  20: 'h:mm',
  21: 'h:mm:ss',
  22: 'yyyy-mm-dd h:mm',
  37: '#,##0 ;(#,##0)',
  38: '#,##0 ;[Red](#,##0)',
  39: '#,##0.00;(#,##0.00)',
  40: '#,##0.00;[Red](#,##0.00)',
  45: 'mm:ss',
  46: '[h]:mm:ss',
  47: 'mm:ss.0',
  48: '##0.0E+0',
  49: '@',
};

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
      return _valueTag(inner);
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

/// قفل‌بودن برگه و ساختار فایل کاری را از روی فایل می‌خواند.
Map<String, dynamic> readXlsxProtection(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final entries = <String, List<int>>{};
  final archive = ZipDecoder().decodeBytes(bytes);
  for (final file in archive.files) {
    if (!file.isFile) continue;
    entries[file.name] = file.content;
  }
  final paths = entries.keys
      .where((name) => name.startsWith('xl/worksheets/sheet'))
      .toList()
    ..sort(_bySheetNumber);
  var sheetProtected = false;
  if (sheetIndex >= 0 && sheetIndex < paths.length) {
    final xml = utf8.decode(entries[paths[sheetIndex]]!, allowMalformed: true);
    final m = RegExp(r'<sheetProtection\b([^>]*)/?>').firstMatch(xml);
    if (m != null) {
      final attrs = m.group(1) ?? '';
      sheetProtected = !RegExp(r'\bsheet="0"').hasMatch(attrs);
    }
  }
  var workbookProtected = false;
  final wb = entries['xl/workbook.xml'];
  if (wb != null) {
    final xml = utf8.decode(wb, allowMalformed: true);
    final m = RegExp(r'<workbookProtection\b([^>]*)/?>').firstMatch(xml);
    if (m != null) {
      final attrs = m.group(1) ?? '';
      workbookProtected = RegExp(
        r'\blockStructure="(1|true)"',
      ).hasMatch(attrs);
    }
  }
  return {'sheet': sheetProtected, 'workbook': workbookProtected};
}

/// حالت نمایش برگه (ثابت‌کردن ردیف/ستون و راست‌چین) را از روی فایل می‌خواند.
Map<String, dynamic> readXlsxSheetView(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final entries = <String, List<int>>{};
  final archive = ZipDecoder().decodeBytes(bytes);
  for (final file in archive.files) {
    if (!file.isFile) continue;
    entries[file.name] = file.content;
  }
  final paths = entries.keys
      .where((name) => name.startsWith('xl/worksheets/sheet'))
      .toList()
    ..sort(_bySheetNumber);
  var freezeRows = 0;
  var freezeColumns = 0;
  var rtl = false;
  if (sheetIndex >= 0 && sheetIndex < paths.length) {
    final xml = utf8.decode(entries[paths[sheetIndex]]!, allowMalformed: true);
    final views = RegExp(
      r'<sheetViews\b[^>]*>([\s\S]*?)</sheetViews>',
    ).firstMatch(xml);
    final view = RegExp(
      r'<sheetView\b([^>]*?)(?:/>|>([\s\S]*?)</sheetView>)',
    ).firstMatch(views?.group(1) ?? '');
    if (view != null) {
      rtl = RegExp(
        r'\brightToLeft="(1|true)"',
      ).hasMatch(view.group(1) ?? '');
      final pane =
          RegExp(r'<pane\b[^>]*/>').firstMatch(view.group(2) ?? '')?.group(0) ??
              '';
      if (pane.contains('state="frozen"') ||
          pane.contains('state="frozenSplit"')) {
        freezeRows =
            int.tryParse(
              RegExp(r'\bySplit="(\d+)"').firstMatch(pane)?.group(1) ?? '',
            ) ??
            0;
        freezeColumns =
            int.tryParse(
              RegExp(r'\bxSplit="(\d+)"').firstMatch(pane)?.group(1) ?? '',
            ) ??
            0;
      }
    }
  }
  return {
    'freezeTop': freezeRows > 0,
    'freezeColumn': freezeColumns > 0,
    'freezeRows': freezeRows,
    'freezeColumns': freezeColumns,
    'rtl': rtl,
  };
}

/// آمار کوتاه فایل کاری: برگه‌ها، ردیف‌های دارای داده، خانه‌های پر و فرمول‌ها.
Map<String, dynamic> xlsxWorkbookStats(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final entries = <String, List<int>>{};
  final archive = ZipDecoder().decodeBytes(bytes);
  for (final file in archive.files) {
    if (!file.isFile) continue;
    entries[file.name] = file.content;
  }
  final paths = entries.keys
      .where((name) => name.startsWith('xl/worksheets/sheet'))
      .toList()
    ..sort(_bySheetNumber);
  var rowsWithData = 0;
  var filledCells = 0;
  var formulas = 0;
  for (final path in paths) {
    final xml = utf8.decode(entries[path]!, allowMalformed: true);
    formulas += RegExp(r'<f\b').allMatches(xml).length;
    for (final row in RegExp(
      r'<row\b[^>]*>([\s\S]*?)</row>',
    ).allMatches(xml)) {
      var rowHasData = false;
      for (final cell in RegExp(
        r'<c\b[^>]*?(?:/>|>([\s\S]*?)</c>)',
      ).allMatches(row.group(1) ?? '')) {
        final inner = cell.group(1) ?? '';
        final value = RegExp(
          r'<(?:v|t)\b[^>]*>([\s\S]*?)</(?:v|t)>',
        ).firstMatch(inner)?.group(1) ?? '';
        if (value.trim().isNotEmpty) {
          filledCells++;
          rowHasData = true;
        }
      }
      if (rowHasData) rowsWithData++;
    }
  }
  return {
    'ok': true,
    'sheets': paths.length,
    'rows': rowsWithData,
    'cells': filledCells,
    'formulas': formulas,
  };
}

String _charFromCode(String code, int radix) {
  final value = int.tryParse(code, radix: radix);
  if (value == null || value <= 0 || value > 0x10FFFF) return '';
  if (value == 0x0D || value == 0x0A) return ' ';
  return String.fromCharCode(value);
}
