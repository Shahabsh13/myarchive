import 'dart:convert';

import 'package:archive/archive.dart';

/// خواندن و ویرایش سادهٔ فایل Word (DOCX) بدون پکیج سنگین.
///
/// DOCX یک زیپ است و متن سند در `word/document.xml`. این فایل بندها را با
/// تیتر، گلوله و جدول برمی‌گرداند و امکان عوض کردن متن هر بند را بدون از بین
/// بردن بقیهٔ ساختار سند می‌دهد.

/// ساختن یک فایل Word خالی و معتبر (برای دکمهٔ «فایل تازه»).
///
/// یک بند خالی آمادهٔ تایپ دارد تا در ویرایشگر باز شود و کاربر متن بنویسد.
List<int> createBlankDocx([DateTime? now]) {
  const head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();
  final entries = <String, String>{
    '[Content_Types].xml': '$head<Types '
        'xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" '
        'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '<Override PartName="/docProps/core.xml" '
        'ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '</Types>',
    '_rels/.rels': '$head<Relationships '
        'xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
        'Target="word/document.xml"/>'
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
    'word/_rels/document.xml.rels': '$head<Relationships '
        'xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" '
        'Target="styles.xml"/>'
        '</Relationships>',
    'word/document.xml': '$head<w:document '
        'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<w:body>'
        '<w:p><w:r><w:t xml:space="preserve"></w:t></w:r></w:p>'
        '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" '
        'w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>'
        '</w:body></w:document>',
    'word/styles.xml': _blankDocxStyles,
  };
  final archive = Archive();
  entries.forEach((name, text) {
    final data = utf8.encode(text);
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  return ZipEncoder().encode(archive);
}

const String _blankDocxStyles = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
    '<w:docDefaults><w:rPrDefault><w:rPr>'
    '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Tahoma"/>'
    '<w:sz w:val="24"/><w:szCs w:val="24"/></w:rPr></w:rPrDefault></w:docDefaults>'
    '<w:style w:type="paragraph" w:default="1" w:styleId="Normal">'
    '<w:name w:val="Normal"/></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading1">'
    '<w:name w:val="heading 1"/><w:basedOn w:val="Normal"/>'
    '<w:pPr><w:outlineLvl w:val="0"/></w:pPr>'
    '<w:rPr><w:b/><w:sz w:val="36"/><w:szCs w:val="36"/>'
    '<w:color w:val="1F4D3B"/></w:rPr></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading2">'
    '<w:name w:val="heading 2"/><w:basedOn w:val="Normal"/>'
    '<w:pPr><w:outlineLvl w:val="1"/></w:pPr>'
    '<w:rPr><w:b/><w:sz w:val="30"/><w:szCs w:val="30"/></w:rPr></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading3">'
    '<w:name w:val="heading 3"/><w:basedOn w:val="Normal"/>'
    '<w:pPr><w:outlineLvl w:val="2"/></w:pPr>'
    '<w:rPr><w:b/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr></w:style>'
    '</w:styles>';

/// بندها و جدول‌های سند، به ترتیب سند.
///
/// هر بند: `{type: 'p', index, text, level, bullet, align}`
/// هر جدول: `{type: 'table', rows: [[سلول‌ها]]}`
///
/// برای `compute` نوشته شده است: ورودی و خروجی فقط Map و List است.
List<Map<String, dynamic>> parseDocxBlocks(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final xml = _documentXml(bytes);
  if (xml == null) return const [];
  return _blocksFromXml(xml);
}

String? _documentXml(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  for (final file in archive.files) {
    if (file.isFile && file.name == 'word/document.xml') {
      return utf8.decode(file.content, allowMalformed: true);
    }
  }
  return null;
}

List<Map<String, dynamic>> _blocksFromXml(String xml) {
  final tables = _tableRanges(xml);
  final paragraphs = RegExp(
    r'<w:p\b[^>]*>[\s\S]*?</w:p>',
  ).allMatches(xml).toList();

  final items = <({int start, Map<String, dynamic> block})>[];
  for (var i = 0; i < paragraphs.length; i++) {
    final match = paragraphs[i];
    final inTable = tables.any(
      (range) => match.start >= range.$1 && match.end <= range.$2,
    );
    if (inTable) continue;
    final block = _paragraphBlock(match.group(0)!, i);
    if (block == null) continue;
    items.add((start: match.start, block: block));
  }

  final indexByStart = <int, int>{
    for (var i = 0; i < paragraphs.length; i++) paragraphs[i].start: i,
  };
  for (final range in tables) {
    final table = _tableBlock(
      xml.substring(range.$1, range.$2),
      indexByStart,
      range.$1,
    );
    if (table == null) continue;
    items.add((
      start: range.$1,
      block: table,
    ));
  }

  items.sort((a, b) => a.start.compareTo(b.start));
  return items.map((item) => item.block).toList();
}

/// بازه‌های جدول‌های سطح بالا (با احتساب جدول‌های تو در تو).
List<(int, int)> _tableRanges(String xml) {
  final ranges = <(int, int)>[];
  final tags = RegExp(r'<w:tbl\b[^>]*>|</w:tbl>').allMatches(xml);
  var depth = 0;
  int? start;
  for (final tag in tags) {
    final text = tag.group(0)!;
    if (text.startsWith('</')) {
      if (depth > 0) depth--;
      if (depth == 0 && start != null) {
        ranges.add((start, tag.end));
        start = null;
      }
    } else {
      if (depth == 0) start = tag.start;
      depth++;
    }
  }
  return ranges;
}

Map<String, dynamic>? _paragraphBlock(String xml, int index) {
  final pPr = RegExp(
        r'<w:pPr\b[^>]*>([\s\S]*?)</w:pPr>',
      ).firstMatch(xml)?.group(1) ??
      '';
  final styleMatch =
      RegExp(r'<w:pStyle\b[^>]*\bw:val="([^"]*)"').firstMatch(pPr);
  final style = (styleMatch?.group(1) ?? '').toLowerCase();

  var level = 0;
  if (style.contains('title')) {
    level = 1;
  }
  final heading = RegExp(
    r'heading\s*(\d)',
  ).firstMatch(style)?.group(1);
  if (heading != null) level = int.tryParse(heading) ?? level;

  final bullet = RegExp(r'<w:numPr\b').hasMatch(pPr) || style.contains('list');

  final alignMatch = RegExp(
    r'<w:jc\b[^>]*\bw:val="([^"]*)"',
  ).firstMatch(pPr)?.group(1);
  final align = switch (alignMatch) {
    'center' => 'center',
    'right' => 'right',
    'left' => 'left',
    'both' => 'both',
    _ => 'start',
  };

  final text = _paragraphText(xml).trim();
  // بند خالی که هیچ بخش متنی (`<w:r>`) ندارد نشان داده نمی‌شود؛ ولی بند
  // خالیِ آماده برای تایپ (مثل سند تازه) باید در ویرایشگر بیاید.
  if (text.isEmpty && !RegExp(r'<w:r\b').hasMatch(xml)) return null;

  // قالب‌بندی متن از اولین `<w:rPr>` همان بند خوانده می‌شود.
  final rPr = RegExp(
    r'<w:rPr\b[^>]*>([\s\S]*?)</w:rPr>',
  ).firstMatch(xml)?.group(1) ??
      '';
  bool flag(String tag) {
    final match = RegExp('<w:$tag\\b([^>]*)/?>').firstMatch(rPr);
    if (match == null) return false;
    return !RegExp(r'w:val="(0|false)"').hasMatch(match.group(1) ?? '');
  }

  final underline = RegExp(
    r'<w:u\b[^>]*\bw:val="([^"]*)"',
  ).firstMatch(rPr)?.group(1);
  final colorMatch =
      RegExp(r'<w:color\b[^>]*\bw:val="([0-9A-Fa-f]{6})"').firstMatch(rPr);
  final sizeMatch = RegExp(r'<w:sz\b[^>]*\bw:val="(\d+)"').firstMatch(rPr);
  final halfPoints = int.tryParse(sizeMatch?.group(1) ?? '');

  return {
    'type': 'p',
    'index': index,
    'text': text,
    'level': level.clamp(0, 4),
    'bullet': bullet,
    'align': align,
    'bold': flag('b'),
    'italic': flag('i'),
    'underline': underline != null && underline != 'none',
    'color': colorMatch?.group(1)?.toUpperCase(),
    'size': halfPoints == null ? null : halfPoints / 2,
  };
}

/// متن یک بند: همهٔ `<w:t>`ها به‌اضافهٔ تب و شکست خط.
String _paragraphText(String xml) {
  final buffer = StringBuffer();
  final tokens = RegExp(
    r'<w:t\b[^>]*>([\s\S]*?)</w:t>|<w:tab\b[^>]*/>|<w:br\b[^>]*/>|<w:cr\b[^>]*/>',
  ).allMatches(xml);
  for (final token in tokens) {
    final inner = token.group(1);
    if (inner != null) {
      buffer.write(_unescapeXml(inner));
    } else {
      final tag = token.group(0)!;
      if (tag.startsWith('<w:tab')) {
        buffer.write('\t');
      } else {
        buffer.write('\n');
      }
    }
  }
  return buffer.toString();
}

Map<String, dynamic>? _tableBlock(
  String xml,
  Map<int, int> indexByStart,
  int offset,
) {
  final rows = <List<String>>[];
  final indexes = <List<List<int>>>[];
  final rowMatches = RegExp(
    r'<w:tr\b[^>]*>[\s\S]*?</w:tr>',
  ).allMatches(xml);
  final percentPattern = RegExp(r'<w:p\b[^>]*>[\s\S]*?</w:p>');
  for (final row in rowMatches) {
    final cells = <String>[];
    final cellIndexes = <List<int>>[];
    final rowXml = row.group(0)!;
    final cellMatches = RegExp(
      r'<w:tc\b[^>]*>[\s\S]*?</w:tc>',
    ).allMatches(rowXml);
    for (final cell in cellMatches) {
      final parts = <String>[];
      final indices = <int>[];
      for (final p in percentPattern.allMatches(cell.group(0)!)) {
        final text = _paragraphText(p.group(0)!).trim();
        if (text.isNotEmpty) parts.add(text);
        final index = indexByStart[offset + row.start + cell.start + p.start];
        if (index != null) indices.add(index);
      }
      cells.add(parts.join(' '));
      cellIndexes.add(indices);
    }
    if (cells.isNotEmpty) {
      rows.add(cells);
      indexes.add(cellIndexes);
    }
  }
  if (rows.isEmpty) return null;
  return {'type': 'table', 'rows': rows, 'indexes': indexes};
}

/// متن بندهای سند را با متن تازه عوض می‌کند.
///
/// `edits`: شمارهٔ بند ← متن تازه. بقیهٔ ساختار (استایل، جدول‌ها، تصاویر و
/// بقیهٔ بندها) دست‌نخورده می‌ماند. برای `compute` نوشته شده است.
List<int> patchDocxParagraphs(Map<String, dynamic> args) {
  return patchDocx(<String, dynamic>{
    'bytes': args['bytes'],
    'edits': args['edits'],
  });
}

/// ویرایش کامل‌تر DOCX بدون پکیج سنگین.
///
/// ورودی‌ها (همه اختیاری):
/// - `edits`: شمارهٔ بند ← متن تازه (بندهای جدول هم شماره دارند)
/// - `styles`: شمارهٔ بند ← `{level, bullet, align}`
/// - `deletes`: شمارهٔ بندهایی که از سند حذف می‌شوند (فقط بند سطح بالا)
/// - `inserts`: شمارهٔ بند ← فهرست متن بندهای تازه‌ای که بعدش می‌آیند
/// - `append`: فهرست متن بندهای تازه در پایان سند
///
/// برای `compute` نوشته شده است.
List<int> patchDocx(Map<String, dynamic> args) {
  final bytes = (args['bytes'] as List).cast<int>();
  final rawEdits = (args['edits'] as Map?) ?? const {};
  final edits = <int, String>{
    for (final entry in rawEdits.entries)
      if (entry.key is int && entry.value is String)
        entry.key as int: entry.value as String,
  };
  final rawStyles = (args['styles'] as Map?) ?? const {};
  final styles = <int, Map<String, dynamic>>{
    for (final entry in rawStyles.entries)
      if (entry.key is int && entry.value is Map)
        entry.key as int: (entry.value as Map).cast<String, dynamic>(),
  };
  final deletes = <int>{
    for (final value in ((args['deletes'] as List?) ?? const []))
      if (value is int) value,
  };
  final rawInserts = (args['inserts'] as Map?) ?? const {};
  final inserts = <int, List<dynamic>>{
    for (final entry in rawInserts.entries)
      if (entry.key is int && entry.value is List)
        entry.key as int: (entry.value as List)
            .where((item) => !_blankInsert(item))
            .toList(),
  }..removeWhere((_, items) => items.isEmpty);
  final append = ((args['append'] as List?) ?? const [])
      .where((item) => !_blankInsert(item))
      .toList();
  final page = ((args['page'] as Map?) ?? const {}).cast<String, dynamic>();
  if (edits.isEmpty &&
      styles.isEmpty &&
      deletes.isEmpty &&
      inserts.isEmpty &&
      append.isEmpty &&
      page.isEmpty) {
    return bytes;
  }

  final archive = ZipDecoder().decodeBytes(bytes);
  final docEntry = archive.files.firstWhere(
    (file) => file.isFile && file.name == 'word/document.xml',
  );
  final xml = utf8.decode(docEntry.content, allowMalformed: true);
  final matches =
      RegExp(r'<w:p\b[^>]*>[\s\S]*?</w:p>').allMatches(xml).toList();
  final tables = _tableRanges(xml);
  bool inTable(RegExpMatch match) =>
      tables.any((range) => match.start >= range.$1 && match.end <= range.$2);

  final buffer = StringBuffer();
  var cursor = 0;
  for (var i = 0; i < matches.length; i++) {
    final match = matches[i];
    buffer.write(xml.substring(cursor, match.start));
    final topLevel = !inTable(match);
    if (topLevel && deletes.contains(i)) {
      cursor = match.end;
      continue;
    }
    var paragraph = match.group(0)!;
    final replacement = edits[i];
    if (replacement != null) {
      paragraph = _patchedParagraph(paragraph, replacement);
    }
    if (topLevel && styles.containsKey(i)) {
      paragraph = _styledParagraph(paragraph, styles[i]!);
    }
    buffer.write(paragraph);
    if (topLevel) {
      for (final item in inserts[i] ?? const <dynamic>[]) {
        buffer.write(_insertXml(item));
      }
    }
    cursor = match.end;
  }
  buffer.write(xml.substring(cursor));
  var patched = buffer.toString();

  if (append.isNotEmpty) {
    final added = append.map(_insertXml).join();
    final bodyEnd = patched.lastIndexOf('</w:body>');
    if (bodyEnd != -1) {
      final lastBlock = [
        patched.lastIndexOf('</w:p>'),
        patched.lastIndexOf('</w:tbl>'),
      ].reduce((a, b) => a > b ? a : b);
      final sect = patched.indexOf('<w:sectPr', lastBlock + 1);
      final at = sect != -1 && sect < bodyEnd ? sect : bodyEnd;
      patched = patched.replaceRange(at, at, added);
    }
  }
  if (page.isNotEmpty) {
    patched = _applyPageSetup(patched, page);
  }

  final out = Archive();
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final content =
        file.name == 'word/document.xml' ? utf8.encode(patched) : file.content;
    out.addFile(ArchiveFile(file.name, content.length, content));
  }
  return ZipEncoder().encode(out);
}

/// بند تازهٔ ساده با متن داده‌شده.
String _newParagraph(String text) {
  return '<w:p><w:r>'
      '${_textNode('<w:t xml:space="preserve">', text)}'
      '</w:r></w:p>';
}

bool _blankInsert(dynamic item) {
  if (item is String) return item.trim().isEmpty;
  if (item is Map) {
    final type = item['type'] as String? ?? 'p';
    if (type == 'table' || type == 'break') return false;
    return ((item['text'] as String?) ?? '').trim().isEmpty;
  }
  return true;
}

/// آیتم درجی: متن ساده، بند تازه، شکست صفحه یا جدول.
String _insertXml(dynamic item) {
  if (item is String) return _newParagraph(item);
  if (item is Map) {
    final type = item['type'] as String? ?? 'p';
    if (type == 'break') {
      return '<w:p><w:r><w:br w:type="page"/></w:r></w:p>';
    }
    if (type == 'table') {
      final rows = ((item['rows'] as int?) ?? 2).clamp(1, 50);
      final columns = ((item['columns'] as int?) ?? 2).clamp(1, 20);
      return _newTable(rows, columns);
    }
    return _newParagraph((item['text'] as String?) ?? '');
  }
  return '';
}

/// جدول خالی تازه با خطوط ساده.
String _newTable(int rows, int columns) {
  final buffer = StringBuffer();
  for (var r = 0; r < rows; r++) {
    buffer.write('<w:tr>');
    for (var c = 0; c < columns; c++) {
      buffer.write(
        '<w:tc><w:tcPr><w:tcW w:w="0" w:type="auto"/></w:tcPr>'
        '<w:p><w:r><w:t xml:space="preserve"></w:t></w:r></w:p></w:tc>',
      );
    }
    buffer.write('</w:tr>');
  }
  const border =
      'w:val="single" w:sz="4" w:space="0" w:color="auto"';
  return '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/><w:tblBorders>'
      '<w:top $border/><w:left $border/><w:bottom $border/>'
      '<w:right $border/><w:insideH $border/><w:insideV $border/>'
      '</w:tblBorders></w:tblPr>$buffer</w:tbl>';
}

/// تنظیم جهت و اندازهٔ کاغذ روی `sectPr` انتهای سند.
String _applyPageSetup(String xml, Map<String, dynamic> page) {
  const sizes = <String, (int, int)>{
    'A4': (11906, 16838),
    'A5': (8391, 11906),
    'Letter': (12240, 15840),
  };
  final sizeName = page['size'] as String? ?? 'A4';
  final (width0, height0) = sizes[sizeName] ?? sizes['A4']!;
  final landscape = (page['orient'] as String?) == 'landscape';
  final width = landscape ? height0 : width0;
  final height = landscape ? width0 : height0;
  final orient = landscape ? ' w:orient="landscape"' : '';
  final pgSz = '<w:pgSz w:w="$width" w:h="$height"$orient/>';

  final bodyEnd = xml.lastIndexOf('</w:body>');
  if (bodyEnd == -1) return xml;
  final lastBlock = [
    xml.lastIndexOf('</w:p>'),
    xml.lastIndexOf('</w:tbl>'),
  ].reduce((a, b) => a > b ? a : b);
  final sectStart = xml.indexOf('<w:sectPr', lastBlock + 1);
  if (sectStart != -1 && sectStart < bodyEnd) {
    final sectEnd = xml.indexOf('</w:sectPr>', sectStart);
    if (sectEnd != -1) {
      final sect = xml.substring(sectStart, sectEnd);
      final updated = RegExp(r'<w:pgSz\b[^>]*/>').hasMatch(sect)
          ? sect.replaceFirst(RegExp(r'<w:pgSz\b[^>]*/>'), pgSz)
          : sect.replaceFirstMapped(
              RegExp(r'<w:sectPr\b[^>]*>'),
              (match) => '${match.group(0)}$pgSz',
            );
      return xml.replaceRange(sectStart, sectEnd, updated);
    }
  }
  return xml.replaceRange(bodyEnd, bodyEnd, '<w:sectPr>$pgSz</w:sectPr>');
}

const Set<String> _runKeys = <String>{
  'bold',
  'italic',
  'underline',
  'color',
  'size',
};

/// تغییر تیتر، گلوله، تراز و قالب‌بندی متن یک بند.
///
/// فقط کلیدهایی که در `style` آمده‌اند عوض می‌شوند؛ بقیهٔ ویژگی‌ها (حتی
/// قالب‌بندی بخش‌های مختلف یک بند) دست‌نخورده می‌ماند.
String _styledParagraph(String xml, Map<String, dynamic> style) {
  final openMatch = RegExp(r'^<w:p\b[^>]*>').firstMatch(xml);
  if (openMatch == null) return xml;
  var result = xml;
  final wantsPPr = style.containsKey('level') ||
      style.containsKey('bullet') ||
      style.containsKey('align');
  if (wantsPPr) {
    final openTag = openMatch.group(0)!;
    final rest = xml.substring(openMatch.end);
    final pPrMatch = RegExp(
      r'<w:pPr\b[^>]*>([\s\S]*?)</w:pPr>|<w:pPr\b[^>]*/>',
    ).firstMatch(rest);
    var inner = pPrMatch?.group(1) ?? '';
    final before = pPrMatch == null ? '' : rest.substring(0, pPrMatch.start);
    final after = pPrMatch == null ? rest : rest.substring(pPrMatch.end);
    var pStyle = '';
    if (style.containsKey('level')) {
      inner = inner.replaceAll(RegExp(r'<w:pStyle\b[^>]*/>'), '');
      final level = ((style['level'] as int?) ?? 0).clamp(0, 4);
      pStyle = level >= 1 ? '<w:pStyle w:val="Heading$level"/>' : '';
    }
    var numPr = '';
    if (style.containsKey('bullet')) {
      inner = inner.replaceAll(
        RegExp(r'<w:numPr\b[^>]*>[\s\S]*?</w:numPr>|<w:numPr\b[^>]*/>'),
        '',
      );
      if (style['bullet'] == true) {
        numPr =
            '<w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr>';
      }
    }
    var jc = '';
    if (style.containsKey('align')) {
      inner = inner.replaceAll(RegExp(r'<w:jc\b[^>]*/>'), '');
      final align = (style['align'] as String?) ?? 'start';
      jc = switch (align) {
        'center' || 'right' || 'left' || 'both' => '<w:jc w:val="$align"/>',
        _ => '',
      };
    }
    result = '$openTag$before<w:pPr>$pStyle$numPr$inner$jc</w:pPr>$after';
  }
  if (style.keys.any(_runKeys.contains)) {
    result = _applyRunFormatting(result, style);
  }
  return result;
}

/// بولد، ایتالیک، زیرخط، رنگ و اندازه را روی همهٔ بخش‌های متنی بند می‌گذارد.
String _applyRunFormatting(String xml, Map<String, dynamic> style) {
  final runPattern = RegExp(r'<w:r\b[^>]*>[\s\S]*?</w:r>');
  return xml.replaceAllMapped(runPattern, (run) {
    final runXml = run.group(0)!;
    final open = RegExp(r'^<w:r\b[^>]*>').firstMatch(runXml)!.group(0)!;
    final body = runXml.substring(open.length, runXml.length - 6);
    final rPrMatch = RegExp(
      r'<w:rPr\b[^>]*>([\s\S]*?)</w:rPr>|<w:rPr\b[^>]*/>',
    ).firstMatch(body);
    var inner = rPrMatch?.group(1) ?? '';
    final before = rPrMatch == null ? '' : body.substring(0, rPrMatch.start);
    final after = rPrMatch == null ? body : body.substring(rPrMatch.end);
    inner = inner.replaceAll(
      RegExp(r'<w:(?:b|bCs|i|iCs|u|color|sz|szCs)\b[^>]*/>'),
      '',
    );
    final props = StringBuffer();
    if (style['bold'] == true) props.write('<w:b/>');
    if (style['italic'] == true) props.write('<w:i/>');
    final color = style['color'];
    if (color is String && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color)) {
      props.write('<w:color w:val="${color.toUpperCase()}"/>');
    }
    final size = style['size'];
    if (size is num && size > 0) {
      final half = (size * 2).round();
      props.write('<w:sz w:val="$half"/><w:szCs w:val="$half"/>');
    }
    if (style['underline'] == true) props.write('<w:u w:val="single"/>');
    return '$open$before<w:rPr>$props$inner</w:rPr>$after';
  });
}

String _patchedParagraph(String xml, String text) {
  final pPrEnd = xml.indexOf('</w:pPr>');
  final contentStart = pPrEnd == -1 ? 0 : pPrEnd + '</w:pPr>'.length;
  final head = xml.substring(0, contentStart);
  final body = xml.substring(contentStart);

  final textTags =
      RegExp(r'<w:t\b[^>]*>[\s\S]*?</w:t>').allMatches(body).toList();
  if (textTags.isEmpty) {
    if (text.trim().isEmpty) return xml;
    final close = xml.lastIndexOf('</w:p>');
    if (close == -1) return xml;
    final run =
        '<w:r><w:t xml:space="preserve">${_escapeXml(text)}</w:t></w:r>';
    return xml.replaceRange(close, close, run);
  }

  final newBody = StringBuffer();
  var cursor = 0;
  for (var i = 0; i < textTags.length; i++) {
    final tag = textTags[i];
    newBody.write(body.substring(cursor, tag.start));
    if (i == 0) {
      final openTag =
          RegExp(r'^<w:t\b[^>]*>').firstMatch(tag.group(0)!)!.group(0)!;
      newBody.write(_textNode(openTag, text));
    } else {
      newBody.write('<w:t xml:space="preserve"></w:t>');
    }
    cursor = tag.end;
  }
  newBody.write(body.substring(cursor));
  return '$head$newBody';
}

/// متن با شکست خط به‌صورت `<w:t>` و `<w:br/>` نوشته می‌شود.
String _textNode(String openTag, String text) {
  final open = openTag.contains('xml:space')
      ? openTag
      : openTag.replaceFirst('<w:t', '<w:t xml:space="preserve"');
  final lines = text.split('\n');
  final buffer = StringBuffer(open);
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) buffer.write('</w:t><w:br/>$open');
    buffer.write(_escapeXml(lines[i]));
  }
  buffer.write('</w:t>');
  return buffer.toString();
}

String _escapeXml(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

String _unescapeXml(String input) {
  return input
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
