import 'dart:convert';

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
  final patchedXml = styleOnly
      ? _patchCellStyleOnly(xml, rowIndex + 1, columnIndex, forcedStyle)
      : _patchSheetXml(xml, rowIndex + 1, columnIndex, value, forced);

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
    );
    final replacement = '<row$attrs>$nextInner</row>';
    return xml.replaceRange(row.start, row.end, replacement);
  }

  // ردیف وجود ندارد؛ یک ردیف تازه در جای درست (به ترتیب شماره) می‌سازیم.
  final newRow =
      '<row r="$rowNumber">${_cellXml(ref, forcedStyle, value, xml)}</row>';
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
  String sheetXml,
) {
  final cellPattern = RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)');
  for (final cell in cellPattern.allMatches(inner)) {
    final attrs = cell.group(1) ?? '';
    final refMatch = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs);
    if (refMatch == null || refMatch.group(1) != _columnName(column)) continue;
    final style = forcedStyle ?? _styleAttr(attrs);
    return inner.replaceRange(
      cell.start,
      cell.end,
      _cellXml(ref, style, value, sheetXml),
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
    _cellXml(ref, forcedStyle, value, sheetXml),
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
]) {
  final stylePart = style == null ? '' : ' $style';
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '<c r="$ref"$stylePart/>';
  if (trimmed.startsWith('=')) {
    final formula = trimmed.substring(1).trim();
    if (formula.isEmpty) return '<c r="$ref"$stylePart/>';
    final cached = sheetXml == null ? null : _evaluateFormula(formula, sheetXml);
    final f = '<f>${_escapeXml(formula)}</f>';
    if (cached != null) return '<c r="$ref"$stylePart>$f<v>$cached</v></c>';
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
/// اگر فرمول پشتیبانی نشود `null` برمی‌گردد تا فقط `<f>` نوشته شود.
String? _evaluateFormula(String formula, String sheetXml) {
  final match = RegExp(
    r'^(SUM|AVERAGE|AVG|COUNT|MIN|MAX)\s*\(([^)]*)\)$',
    caseSensitive: false,
  ).firstMatch(formula.trim());
  if (match == null) return null;
  final fn = match.group(1)!.toUpperCase();
  final numeric = _numericCells(sheetXml);
  final values = <double>[];
  for (final part in match.group(2)!.split(',')) {
    final ref = part.trim().toUpperCase();
    if (ref.isEmpty) continue;
    final range = RegExp(r'^([A-Z]+)(\d+):([A-Z]+)(\d+)$').firstMatch(ref);
    if (range != null) {
      final c1 = _columnIndex(range.group(1)!);
      final r1 = int.parse(range.group(2)!);
      final c2 = _columnIndex(range.group(3)!);
      final r2 = int.parse(range.group(4)!);
      final left = c1 <= c2 ? c1 : c2;
      final right = c1 <= c2 ? c2 : c1;
      final top = r1 <= r2 ? r1 : r2;
      final bottom = r1 <= r2 ? r2 : r1;
      for (var r = top; r <= bottom; r++) {
        for (var c = left; c <= right; c++) {
          final raw = numeric['${_columnName(c)}$r'];
          final n = raw == null ? null : double.tryParse(raw);
          if (n != null) values.add(n);
        }
      }
      continue;
    }
    final raw = numeric[ref];
    final n = raw == null ? null : double.tryParse(raw);
    if (n != null) values.add(n);
  }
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
    default:
      result = values.reduce((a, b) => a > b ? a : b);
  }
  return _formatNumber(result);
}

Map<String, String> _numericCells(String xml) {
  final map = <String, String>{};
  for (final cell
      in RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)').allMatches(xml)) {
    final attrs = cell.group(1) ?? '';
    final ref = RegExp(r'\br="([A-Z]+\d+)"').firstMatch(attrs)?.group(1);
    if (ref == null) continue;
    final type = RegExp(r'\bt="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';
    if (type == 's' || type == 'inlineStr' || type == 'b' || type == 'e') {
      continue;
    }
    final value = RegExp(
      r'<v>([^<]*)</v>',
    ).firstMatch(cell.group(2) ?? '')?.group(1);
    if (value != null && double.tryParse(value) != null) map[ref] = value;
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
        RegExp(r'<b\b[^>]*/>|<i\b[^>]*/>|<color\b[^>]*/>'),
        '',
      );
      final props = StringBuffer();
      if (style['bold'] == true) props.write('<b/>');
      if (style['italic'] == true) props.write('<i/>');
      final color = style['color'];
      if (color is String && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color)) {
        props.write('<color rgb="FF${color.toUpperCase()}"/>');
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
  if (style.containsKey('bold') ||
      style.containsKey('italic') ||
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
  if (style.containsKey('percent')) {
    attrs = _setAttr(attrs, 'numFmtId', style['percent'] == true ? '10' : '0');
    attrs = _setAttr(attrs, 'applyNumberFormat', '1');
  }
  if (style.containsKey('align')) {
    final align = style['align'] as String? ?? '';
    inner = inner.replaceAll(RegExp(r'<alignment\b[^>]*/>'), '');
    if (align.isNotEmpty) {
      inner = '<alignment horizontal="$align"/>$inner';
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

/// خواندن قالب فعلی یک خانه: بولد، ایتالیک، رنگ، زمینه، تراز و درصد.
Map<String, dynamic> readXlsxCellStyle(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final result = <String, dynamic>{
    'bold': false,
    'italic': false,
    'color': null,
    'fill': null,
    'align': null,
    'percent': false,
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
  final align = RegExp(
    r'<alignment\b[^>]*\bhorizontal="([^"]*)"',
  ).firstMatch(xf)?.group(1);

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
    final color = RegExp(
      r'<color\b[^>]*\brgb="([0-9A-Fa-f]{8})"',
    ).firstMatch(font)?.group(1);
    if (color != null) result['color'] = color.substring(2).toUpperCase();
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

/// ثابت کردن سرستون (`freezeTop`) و راست‌چین کردن برگه (`rtl`).
Map<String, dynamic> setXlsxSheetView(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final sheetIndex = (args['sheet'] as int?) ?? 0;
  final freeze = args['freezeTop'] as bool?;
  final rtl = args['rtl'] as bool?;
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
      if (freeze != null) {
        svInner = svInner.replaceAll(RegExp(r'<pane\b[^>]*/>'), '');
        if (freeze) {
          svInner = '<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" '
              'state="frozen"/>$svInner';
        }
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
    final newViews = '<sheetViews>${_newSheetView(rtl, freeze)}</sheetViews>';
    xml = xml.replaceRange(viewsMatch.start, viewsMatch.end, newViews);
  } else {
    final newViews = '<sheetViews>${_newSheetView(rtl, freeze)}</sheetViews>';
    final at = xml.indexOf(RegExp(r'<sheetData\b'));
    if (at == -1) return {'ok': false, 'reason': 'format', 'bytes': bytes};
    xml = xml.replaceRange(at, at, newViews);
  }
  return {
    'ok': true,
    'bytes': _zipReplace(sheet.archive, {sheet.target: xml}),
  };
}

String _newSheetView(bool? rtl, bool? freeze) {
  final attrs = rtl == true ? ' rightToLeft="1"' : '';
  final pane = freeze == true
      ? '<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>'
      : '';
  return '<sheetView workbookViewId="0"$attrs>$pane</sheetView>';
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

String _unescapeXml(String input) {
  return input
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
