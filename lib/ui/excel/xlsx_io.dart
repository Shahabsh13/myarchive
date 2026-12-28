import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../services/formula_engine.dart';
import 'drawing_xml.dart';
import 'selection.dart';
import 'styles_book.dart';
import 'workbook_model.dart';
import 'xml_util.dart';

const String _relBase = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const String relWorksheet = '$_relBase/worksheet';
const String relStyles = '$_relBase/styles';
const String relTheme = '$_relBase/theme';
const String relSharedStrings = '$_relBase/sharedStrings';
const String relHyperlink = '$_relBase/hyperlink';
const String relComments = '$_relBase/comments';
const String relVml = '$_relBase/vmlDrawing';
const String relDrawing = '$_relBase/drawing';
const String relCalcChain = '$_relBase/calcChain';

const String ctWorksheet = 'application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml';
const String ctComments = 'application/vnd.openxmlformats-officedocument.spreadsheetml.comments+xml';
const String ctVml = 'application/vnd.openxmlformats-officedocument.vmlDrawing';
const String ctDrawing = 'application/vnd.openxmlformats-officedocument.drawing+xml';
const String ctChart = 'application/vnd.openxmlformats-officedocument.drawingml.chart+xml';
const String ctStyles = 'application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml';
const String ctTable = 'application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml';
const String relTable = '$_relBase/table';

String _typeEnd(String type) => type.split('/').last;

/// Unzips a package into path → bytes, keeping the order.
Map<String, Uint8List> unzipParts(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final out = <String, Uint8List>{};
  for (final f in archive.files) {
    if (!f.isFile) continue;
    final content = f.content;
    out[f.name] = content;
  }
  return out;
}

/// Zips path → bytes back into a package.
Uint8List zipParts(Map<String, Uint8List> parts) {
  final archive = Archive();
  // [Content_Types].xml first, like Office.
  final names = parts.keys.toList()..sort((a, b) => a == '[Content_Types].xml' ? -1 : (b == '[Content_Types].xml' ? 1 : 0));
  for (final name in names) {
    final data = parts[name]!;
    archive.addFile(ArchiveFile(name, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String? _text(Map<String, Uint8List> parts, String path) {
  final b = parts[path];
  return b == null ? null : utf8.decode(b, allowMalformed: true);
}

/// Reads a whole XLSX package into a [WorkbookModel].
WorkbookModel decodeXlsx(List<int> bytes) => decodeXlsxParts(unzipParts(bytes));

WorkbookModel decodeXlsxParts(Map<String, Uint8List> parts) {
  final rootRels = parseRels(_text(parts, '_rels/.rels'));
  var workbookPath = 'xl/workbook.xml';
  for (final r in rootRels.values) {
    if (_typeEnd(r.$1) == 'officeDocument') workbookPath = resolvePartPath('', r.$2);
  }
  final workbookXml = _text(parts, workbookPath) ?? '';
  final wbRels = parseRels(_text(parts, relsPathOf(workbookPath)));
  String? partOf(String typeEnd) {
    for (final r in wbRels.values) {
      if (_typeEnd(r.$1) == typeEnd) return resolvePartPath(workbookPath, r.$2);
    }
    return null;
  }

  final themePath = partOf('theme');
  final stylesPath = partOf('styles');
  final styles = StylesBook.parse(
    stylesPath == null ? null : _text(parts, stylesPath),
    themeColors: parseThemeColors(themePath == null ? null : _text(parts, themePath)),
  );
  final sstPath = partOf('sharedStrings');
  final shared = <String>[];
  final sstXml = sstPath == null ? null : _text(parts, sstPath);
  if (sstXml != null) {
    for (final m in RegExp(r'<si>([\s\S]*?)</si>|<si/>').allMatches(sstXml)) {
      shared.add(xmlTextRuns(m.group(1) ?? ''));
    }
  }

  final sheets = <SheetModel>[];
  for (final m in RegExp(r'<sheet\b([^>]*?)/?>').allMatches(workbookXml)) {
    final a = m.group(1)!;
    final name = xmlUnescape(xmlAttr(a, 'name'));
    final rid = RegExp(r'\b[\w]+:id="([^"]*)"').firstMatch(a)?.group(1) ?? '';
    final rel = wbRels[rid];
    final sheet = SheetModel.empty(name.isEmpty ? 'Sheet${sheets.length + 1}' : name)
      ..relId = rid
      ..sheetId = int.tryParse(xmlAttr(a, 'sheetId')) ?? sheets.length + 1
      ..state = xmlAttr(a, 'state').isEmpty ? 'visible' : xmlAttr(a, 'state');
    if (rel != null && _typeEnd(rel.$1) == 'worksheet') {
      sheet.path = resolvePartPath(workbookPath, rel.$2);
      final xml = _text(parts, sheet.path);
      if (xml != null) _readSheet(sheet, xml, parts, shared, styles);
    } else {
      // Chart sheets and dialog sheets are kept but not edited.
      sheet.path = rel == null ? '' : resolvePartPath(workbookPath, rel.$2);
      sheet.raw['__foreign'] = '1';
    }
    sheets.add(sheet);
  }
  final book = WorkbookModel(sheets, styles: styles)
    ..parts = parts
    ..workbookXml = workbookXml;
  for (final m in RegExp(r'<definedName\b([^>]*)>([\s\S]*?)</definedName>').allMatches(workbookXml)) {
    final a = m.group(1)!;
    book.definedNames.add(DefinedNameModel(
      xmlUnescape(xmlAttr(a, 'name')),
      xmlUnescape(m.group(2)!),
      localSheet: int.tryParse(xmlAttr(a, 'localSheetId')),
      hidden: xmlAttr(a, 'hidden') == '1' || xmlAttr(a, 'hidden') == 'true',
      comment: xmlUnescape(xmlAttr(a, 'comment')),
    ));
  }
  final protection = RegExp(r'<workbookProtection\b([^>]*?)/?>').firstMatch(workbookXml)?.group(1);
  if (protection != null) {
    book.lockStructure = RegExp(r'\blockStructure="(1|true)"').hasMatch(protection);
    book.workbookPasswordHash = xmlAttr(protection, 'workbookPassword');
  }
  book.manualCalc = RegExp(r'<calcPr\b[^>]*\bcalcMode="manual"').hasMatch(workbookXml);
  book.activeTab = int.tryParse(RegExp(r'<workbookView\b[^>]*\bactiveTab="(\d+)"').firstMatch(workbookXml)?.group(1) ?? '') ?? 0;
  return book;
}

int _colIndex(String letters) {
  var index = 0;
  for (final code in letters.codeUnits) {
    final upper = code >= 97 ? code - 32 : code;
    if (upper < 65 || upper > 90) break;
    index = index * 26 + (upper - 64);
  }
  return index - 1;
}

List<CellRange> parseSqref(String sqref) => [
      for (final part in sqref.trim().split(RegExp(r'\s+')))
        if (CellRange.tryParse(part) != null) CellRange.tryParse(part)!,
    ];

String sqrefOf(List<CellRange> ranges) => ranges.map((r) => r.name).join(' ');

void _readSheet(
  SheetModel sheet,
  String xml,
  Map<String, Uint8List> parts,
  List<String> shared,
  StylesBook styles,
) {
  final rootMatch = RegExp(r'<worksheet\b([^>]*)>').firstMatch(xml);
  if (rootMatch == null) return;
  sheet.rootAttrs = rootMatch.group(1)!;
  final closeIndex = xml.lastIndexOf('</worksheet>');
  final children = xmlChildren(xml, rootMatch.end, closeIndex < 0 ? xml.length : closeIndex);
  final rels = parseRels(_text(parts, relsPathOf(sheet.path)));
  sheet.relsXml = _text(parts, relsPathOf(sheet.path)) ?? '';
  for (final child in children) {
    final text = xml.substring(child.start, child.end);
    switch (child.tag) {
      case 'sheetPr':
        final tab = RegExp(r'<tabColor\b([^>]*)/>').firstMatch(text);
        if (tab != null) sheet.tabColor = styles.resolveColor('<color ${tab.group(1)}/>');
        sheet.raw['sheetPr'] = text.replaceAll(RegExp(r'<tabColor\b[^>]*/>'), '');
      case 'dimension':
        break;
      case 'sheetViews':
        _readViews(sheet, text);
      case 'sheetFormatPr':
        sheet.raw['sheetFormatPr'] = text;
        final w = double.tryParse(xmlAttr(text, 'defaultColWidth'));
        final base = double.tryParse(xmlAttr(text, 'baseColWidth'));
        sheet.defaultColWidth = w ?? (base == null ? null : base + 0.71);
        sheet.defaultRowHeight = double.tryParse(xmlAttr(text, 'defaultRowHeight'));
      case 'cols':
        _readCols(sheet, text);
      case 'sheetData':
        _readSheetData(sheet, text, shared, styles);
      case 'sheetProtection':
        final a = RegExp(r'<sheetProtection\b([^>]*?)/?>').firstMatch(text)?.group(1) ?? '';
        final p = SheetProtectionModel(on: xmlAttr(a, 'sheet') == '1' || xmlAttr(a, 'sheet') == 'true');
        p.hash = xmlAttr(a, 'password');
        for (final m in RegExp(r'([\w:]+)="([^"]*)"').allMatches(a)) {
          if (m.group(1) == 'sheet' || m.group(1) == 'password') continue;
          p.options[m.group(1)!] = m.group(2)!;
        }
        sheet.protection = p;
      case 'autoFilter':
        sheet.autoFilter = _readAutoFilter(text);
      case 'sortState':
        break;
      case 'mergeCells':
        sheet.merges = [
          for (final m in RegExp(r'<mergeCell\b[^>]*\bref="([^"]+)"').allMatches(text))
            if (CellRange.tryParse(m.group(1)!) != null) CellRange.tryParse(m.group(1)!)!,
        ];
        sheet.reindexMerges();
      case 'conditionalFormatting':
        _readCf(sheet, text);
      case 'dataValidations':
        _readDv(sheet, text);
      case 'hyperlinks':
        for (final m in RegExp(r'<hyperlink\b([^>]*?)/?>').allMatches(text)) {
          final a = m.group(1)!;
          final ref = xmlAttr(a, 'ref');
          final id = RegExp(r'\b[\w]+:id="([^"]*)"').firstMatch(a)?.group(1);
          final location = xmlUnescape(xmlAttr(a, 'location'));
          String? target;
          if (id != null && rels[id] != null) {
            target = rels[id]!.$2 + (location.isEmpty ? '' : '#$location');
          } else if (location.isNotEmpty) {
            target = '#$location';
          }
          if (target == null || ref.isEmpty) continue;
          final range = CellRange.tryParse(ref);
          if (range == null) continue;
          sheet.links[cellName(range.top, range.left)] = target;
        }
      case 'drawing':
        final id = RegExp(r'\b[\w]+:id="([^"]*)"').firstMatch(text)?.group(1);
        final rel = id == null ? null : rels[id];
        if (rel != null) {
          sheet.drawingPath = resolvePartPath(sheet.path, rel.$2);
          final dxml = _text(parts, sheet.drawingPath);
          if (dxml != null) {
            final drels = <String, (String, String)>{
              for (final e in parseRels(_text(parts, relsPathOf(sheet.drawingPath))).entries)
                e.key: (e.value.$1, e.value.$3 == 'External' ? e.value.$2 : resolvePartPath(sheet.drawingPath, e.value.$2)),
            };
            final parsed = parseDrawing(dxml, drels, (p) => _text(parts, p), (p) => parts[p]);
            sheet.raw['__drawingRoot'] = parsed.rootAttrs;
            sheet.objects = parsed.objects;
          }
        }
      case 'tableParts':
        for (final m in RegExp(r'<tablePart\b[^>]*?\b[\w]+:id="([^"]*)"').allMatches(text)) {
          final rel = rels[m.group(1)!];
          if (rel == null) continue;
          final path = resolvePartPath(sheet.path, rel.$2);
          final txml = _text(parts, path);
          final table = txml == null ? null : parseTableXml(txml, path);
          if (table != null) sheet.tables.add(table);
        }
      case 'legacyDrawing':
        final id = RegExp(r'\b[\w]+:id="([^"]*)"').firstMatch(text)?.group(1);
        final rel = id == null ? null : rels[id];
        if (rel != null) sheet.vmlPath = resolvePartPath(sheet.path, rel.$2);
      default:
        sheet.raw[child.tag] = (sheet.raw[child.tag] ?? '') + text;
    }
  }
  for (final rel in rels.values) {
    if (_typeEnd(rel.$1) == 'comments') {
      sheet.commentsPath = resolvePartPath(sheet.path, rel.$2);
      final cxml = _text(parts, sheet.commentsPath);
      if (cxml != null) sheet.notes = parseComments(cxml);
    }
  }
}

void _readViews(SheetModel sheet, String text) {
  final view = RegExp(r'<sheetView\b([^>]*?)(?:/>|>([\s\S]*?)</sheetView>)').firstMatch(text);
  if (view == null) return;
  final a = view.group(1)!;
  sheet.rtl = xmlAttr(a, 'rightToLeft') == '1' || xmlAttr(a, 'rightToLeft') == 'true';
  sheet.showGridLines = !(xmlAttr(a, 'showGridLines') == '0' || xmlAttr(a, 'showGridLines') == 'false');
  sheet.showHeadings = !(xmlAttr(a, 'showRowColHeaders') == '0' || xmlAttr(a, 'showRowColHeaders') == 'false');
  sheet.zoomScale = int.tryParse(xmlAttr(a, 'zoomScale')) ?? 100;
  final pane = RegExp(r'<pane\b([^>]*?)/?>').firstMatch(view.group(2) ?? '')?.group(1) ?? '';
  final state = xmlAttr(pane, 'state');
  if (state == 'frozen' || state == 'frozenSplit') {
    sheet.freezeRows = double.tryParse(xmlAttr(pane, 'ySplit'))?.round() ?? 0;
    sheet.freezeColumns = double.tryParse(xmlAttr(pane, 'xSplit'))?.round() ?? 0;
  }
}

void _readCols(SheetModel sheet, String text) {
  for (final m in RegExp(r'<col\b([^>]*?)/?>').allMatches(text)) {
    final a = m.group(1)!;
    final min = int.tryParse(xmlAttr(a, 'min'));
    final max = int.tryParse(xmlAttr(a, 'max')) ?? min;
    if (min == null || max == null) continue;
    if (max - min > 512) {
      sheet.wideCols.add(a.trim());
      continue;
    }
    final width = double.tryParse(xmlAttr(a, 'width'));
    final hidden = xmlAttr(a, 'hidden') == '1' || xmlAttr(a, 'hidden') == 'true';
    final custom = xmlAttr(a, 'customWidth') == '1' || xmlAttr(a, 'customWidth') == 'true';
    final style = int.tryParse(xmlAttr(a, 'style'));
    for (var c = min - 1; c < max; c++) {
      if (width != null && (custom || hidden || (width - (sheet.defaultColWidth ?? 8.43)).abs() > 0.01)) {
        sheet.colWidths[c] = width;
      }
      if (hidden) sheet.hiddenCols.add(c);
      if (style != null && style != 0) sheet.colStyles[c] = style;
    }
  }
}

void _readSheetData(SheetModel sheet, String xml, List<String> shared, StylesBook styles) {
  final sharedMasters = <int, (String, int, int)>{};
  var total = 0;
  final rows = sheet.rows;
  for (final rowMatch in RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row>)').allMatches(xml)) {
    total++;
    final attrs = rowMatch.group(1) ?? '';
    final rowNumber = int.tryParse(xmlAttr(attrs, 'r')) ?? rows.length + 1;
    final r = rowNumber - 1;
    if (r < 0 || r > 1048575) continue;
    final hidden = xmlAttr(attrs, 'hidden') == '1' || xmlAttr(attrs, 'hidden') == 'true';
    if (hidden) sheet.hiddenRows.add(r);
    final ht = double.tryParse(xmlAttr(attrs, 'ht'));
    final customHeight = xmlAttr(attrs, 'customHeight') == '1' || xmlAttr(attrs, 'customHeight') == 'true';
    if (ht != null && (customHeight || ht > 15.75)) sheet.rowHeights[r] = ht;
    var extra = attrs;
    for (final name in const ['r', 'ht', 'customHeight', 'hidden', 'spans']) {
      extra = xmlSetAttr(extra, name, null);
    }
    extra = extra.replaceFirst(RegExp(r'/\s*$'), '').trim();
    if (extra.isNotEmpty) sheet.rowAttrs[r] = extra;
    final inner = rowMatch.group(2);
    if (inner == null || inner.isEmpty) continue;
    var nextColumn = 0;
    for (final cell in RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c>)').allMatches(inner)) {
      final a = cell.group(1) ?? '';
      final body = cell.group(2) ?? '';
      final ref = RegExp(r'\br="([A-Za-z]+)\d+"').firstMatch(a)?.group(1);
      final c = ref == null ? nextColumn : _colIndex(ref);
      nextColumn = c + 1;
      if (c < 0 || c > 16383) continue;
      final key = cellName(r, c);
      final s = int.tryParse(xmlAttr(a, 's'));
      if (s != null && s != 0) {
        sheet.styleIds[key] = s;
        final map = styles.render(s);
        if (map.isNotEmpty) sheet.styles[key] = map;
      }
      final fTag = RegExp(r'<f\b([^>]*?)(?:/>|>([\s\S]*?)</f>)').firstMatch(body);
      if (fTag != null) {
        final fa = fTag.group(1) ?? '';
        final ft = fTag.group(2);
        final t = xmlAttr(fa, 't');
        final si = int.tryParse(xmlAttr(fa, 'si'));
        if (ft != null && ft.trim().isNotEmpty) {
          final text = xmlUnescape(ft.trim());
          sheet.formulas[key] = '=$text';
          if (t == 'shared' && si != null) sharedMasters[si] = (text, r, c);
          if (t == 'array') sheet.fAttrs[key] = 't="array" ref="${xmlAttr(fa, 'ref')}"';
        } else if (t == 'shared' && si != null) {
          final master = sharedMasters[si];
          if (master != null) sheet.formulas[key] = shiftFormula('=${master.$1}', r - master.$2, c - master.$3);
        } else if (t == 'dataTable') {
          sheet.fAttrs[key] = fa.trim();
        }
      }
      final type = xmlAttr(a, 't');
      final v = RegExp(r'<v>([\s\S]*?)</v>').firstMatch(body)?.group(1);
      String value;
      switch (type) {
        case 's':
          final index = int.tryParse(v ?? '');
          value = index == null || index < 0 || index >= shared.length ? '' : shared[index];
          if (index != null && !sheet.formulas.containsKey(key)) sheet.sst[key] = index;
          if (WorkbookModel.numberLike(value)) sheet.textCells.add(key);
        case 'inlineStr':
          value = xmlTextRuns(RegExp(r'<is>([\s\S]*?)</is>').firstMatch(body)?.group(1) ?? '');
          if (WorkbookModel.numberLike(value)) sheet.textCells.add(key);
        case 'str':
          value = xmlUnescape(v ?? '');
          if (WorkbookModel.numberLike(value)) sheet.textCells.add(key);
        case 'b':
          value = (v ?? '').trim() == '1' ? 'TRUE' : 'FALSE';
        case 'e':
          value = xmlUnescape(v ?? '');
        case 'd':
          final date = DateTime.tryParse(v ?? '');
          value = date == null ? (v ?? '') : formatNumber(dateToSerial(DateTime.utc(date.year, date.month, date.day, date.hour, date.minute, date.second)));
        default:
          value = xmlUnescape(v ?? '');
      }
      if (value.isNotEmpty) sheet.setValue(r, c, value);
    }
  }
  sheet.total = total;
  sheet.touch();
}

AutoFilterModel? _readAutoFilter(String text) {
  final ref = xmlAttr(RegExp(r'<autoFilter\b([^>]*?)/?>').firstMatch(text)?.group(1) ?? '', 'ref');
  final range = CellRange.tryParse(ref);
  if (range == null) return null;
  final model = AutoFilterModel(range);
  for (final m in RegExp(r'<filterColumn\b([^>]*?)(?:/>|>([\s\S]*?)</filterColumn>)').allMatches(text)) {
    final colId = int.tryParse(xmlAttr(m.group(1)!, 'colId'));
    final body = m.group(2) ?? '';
    if (colId == null) continue;
    final spec = FilterSpec();
    final filters = RegExp(r'<filters\b([^>]*?)(?:/>|>([\s\S]*?)</filters>)').firstMatch(body);
    if (filters != null) {
      spec.blanks = xmlAttr(filters.group(1)!, 'blank') == '1';
      spec.values = [
        for (final f in RegExp(r'<filter\b([^>]*?)/?>').allMatches(filters.group(2) ?? '')) xmlUnescape(xmlAttr(f.group(1)!, 'val')),
      ];
    }
    final custom = RegExp(r'<customFilters\b([^>]*?)(?:/>|>([\s\S]*?)</customFilters>)').firstMatch(body);
    if (custom != null) {
      spec.and = xmlAttr(custom.group(1)!, 'and') == '1';
      for (final f in RegExp(r'<customFilter\b([^>]*?)/?>').allMatches(custom.group(2) ?? '')) {
        final op = xmlAttr(f.group(1)!, 'operator');
        spec.custom.add((op.isEmpty ? 'equal' : op, xmlUnescape(xmlAttr(f.group(1)!, 'val'))));
      }
    }
    final top = RegExp(r'<top10\b([^>]*?)/?>').firstMatch(body);
    if (top != null) {
      final a = top.group(1)!;
      spec.top = (xmlAttr(a, 'top') != '0', xmlAttr(a, 'percent') == '1', double.tryParse(xmlAttr(a, 'val')) ?? 10);
    }
    model.columns[colId] = spec;
  }
  return model;
}

void _readCf(SheetModel sheet, String text) {
  final sqref = xmlAttr(RegExp(r'<conditionalFormatting\b([^>]*)>').firstMatch(text)?.group(1) ?? '', 'sqref');
  final ranges = parseSqref(sqref);
  if (ranges.isEmpty) return;
  for (final m in RegExp(r'<cfRule\b([^>]*?)(?:/>|>([\s\S]*?)</cfRule>)').allMatches(text)) {
    final a = m.group(1)!;
    final body = m.group(2) ?? '';
    final type = xmlAttr(a, 'type');
    final rule = CfRule(
      ranges: List.of(ranges),
      type: type,
      operator: xmlAttrOrNull(a, 'operator'),
      formulas: [for (final f in RegExp(r'<formula>([\s\S]*?)</formula>').allMatches(body)) xmlUnescape(f.group(1)!)],
      dxfId: int.tryParse(xmlAttr(a, 'dxfId')),
      priority: int.tryParse(xmlAttr(a, 'priority')) ?? 1,
      text: xmlAttrOrNull(a, 'text') == null ? null : xmlUnescape(xmlAttr(a, 'text')),
      rank: int.tryParse(xmlAttr(a, 'rank')),
      percent: xmlAttr(a, 'percent') == '1',
      bottom: xmlAttr(a, 'bottom') == '1',
      aboveAverage: xmlAttrOrNull(a, 'aboveAverage') == null ? null : xmlAttr(a, 'aboveAverage') != '0',
      stopIfTrue: xmlAttr(a, 'stopIfTrue') == '1',
    );
    const modeled = {
      'cellIs', 'containsText', 'notContainsText', 'beginsWith', 'endsWith', 'duplicateValues', //
      'uniqueValues', 'top10', 'aboveAverage', 'expression', 'colorScale', 'dataBar', 'containsBlanks',
      'notContainsBlanks', 'containsErrors', 'notContainsErrors',
    };
    if (!modeled.contains(type) || body.contains('<extLst')) rule.raw = m.group(0);
    for (final v in RegExp(r'<cfvo\b([^>]*?)/?>').allMatches(body)) {
      rule.cfvos.add((xmlAttr(v.group(1)!, 'type'), xmlAttrOrNull(v.group(1)!, 'val')));
    }
    for (final c in RegExp(r'<color\b[^>]*/>').allMatches(body)) {
      final hex = StylesBook.parse(null).resolveColor(c.group(0));
      rule.colors.add(hex ?? '000000');
    }
    sheet.cfRules.add(rule);
  }
}

void _readDv(SheetModel sheet, String text) {
  for (final m in RegExp(r'<dataValidation\b([^>]*?)(?:/>|>([\s\S]*?)</dataValidation>)').allMatches(text)) {
    final a = m.group(1)!;
    final body = m.group(2) ?? '';
    String formula(String tag) => xmlUnescape(RegExp('<$tag>([\\s\\S]*?)</$tag>').firstMatch(body)?.group(1) ?? '');
    bool flag(String name) => xmlAttr(a, name) == '1' || xmlAttr(a, name) == 'true';
    final ranges = parseSqref(xmlAttr(a, 'sqref'));
    if (ranges.isEmpty) continue;
    sheet.validations.add(DvRule(
      ranges: ranges,
      type: xmlAttr(a, 'type').isEmpty ? 'any' : xmlAttr(a, 'type'),
      operator: xmlAttrOrNull(a, 'operator'),
      formula1: formula('formula1'),
      formula2: formula('formula2'),
      allowBlank: flag('allowBlank'),
      inCellDropdown: !flag('showDropDown'),
      showInput: flag('showInputMessage'),
      showError: flag('showErrorMessage'),
      errorStyle: xmlAttr(a, 'errorStyle').isEmpty ? 'stop' : xmlAttr(a, 'errorStyle'),
      errorTitle: xmlUnescape(xmlAttr(a, 'errorTitle')),
      error: xmlUnescape(xmlAttr(a, 'error')),
      promptTitle: xmlUnescape(xmlAttr(a, 'promptTitle')),
      prompt: xmlUnescape(xmlAttr(a, 'prompt')),
    ));
  }
}

// ===========================================================================
// Writing
// ===========================================================================

class _ContentTypes {
  _ContentTypes(String? xml) {
    if (xml == null) return;
    for (final m in RegExp(r'<Default\b([^>]*?)/?>').allMatches(xml)) {
      defaults[xmlAttr(m.group(1)!, 'Extension').toLowerCase()] = xmlAttr(m.group(1)!, 'ContentType');
    }
    for (final m in RegExp(r'<Override\b([^>]*?)/?>').allMatches(xml)) {
      overrides[xmlAttr(m.group(1)!, 'PartName')] = xmlAttr(m.group(1)!, 'ContentType');
    }
  }

  final Map<String, String> defaults = {};
  final Map<String, String> overrides = {};

  void set(String part, String type) => overrides['/$part'] = type;

  void remove(String part) => overrides.remove('/$part');

  String toXml() {
    defaults.putIfAbsent('rels', () => 'application/vnd.openxmlformats-package.relationships+xml');
    defaults.putIfAbsent('xml', () => 'application/xml');
    final b = StringBuffer('$kXmlHead<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">');
    defaults.forEach((ext, type) => b.write('<Default Extension="$ext" ContentType="$type"/>'));
    overrides.forEach((part, type) => b.write('<Override PartName="${xmlEscape(part)}" ContentType="$type"/>'));
    b.write('</Types>');
    return b.toString();
  }
}

/// The package being written: parts, content types and helpers.
class _Package {
  _Package(Map<String, Uint8List> original)
      : parts = Map.of(original),
        types = _ContentTypes(original['[Content_Types].xml'] == null ? null : utf8.decode(original['[Content_Types].xml']!));

  final Map<String, Uint8List> parts;
  final _ContentTypes types;

  /// Table parts written in this save (paths must be unique).
  final Set<String> writtenTables = {};

  void putText(String path, String text) => parts[path] = Uint8List.fromList(utf8.encode(text));

  String? text(String path) => _text(parts, path);

  /// A free part path like `xl/charts/chart3.xml`.
  String freePath(String folder, String stem, String ext, [Set<String> taken = const {}]) {
    var n = 1;
    while (parts.containsKey('$folder/$stem$n.$ext') || taken.contains('$folder/$stem$n.$ext')) {
      n++;
    }
    return '$folder/$stem$n.$ext';
  }

  /// Removes a part, its relationships part and its content type.
  void removePart(String path, {bool deep = false}) {
    if (path.isEmpty) return;
    final relsPath = relsPathOf(path);
    if (deep) {
      for (final r in parseRels(text(relsPath)).values) {
        if (r.$3 == 'External') continue;
        final target = resolvePartPath(path, r.$2);
        // Only parts owned by this one (chart styles/colors, images).
        if (target.contains('/charts/') || target.contains('/media/') || target.contains('/drawings/')) {
          removePart(target, deep: true);
        }
      }
    }
    parts.remove(path);
    parts.remove(relsPath);
    types.remove(path);
  }
}

/// Writes the workbook back into a complete XLSX package.
Uint8List encodeXlsx(WorkbookModel book) => zipParts(encodeXlsxParts(book));

/// Like [encodeXlsx] but returns the parts (zip them with [zipParts]).
Map<String, Uint8List> encodeXlsxParts(WorkbookModel book) {
  final pkg = _Package(book.parts.isEmpty ? unzipParts(_blankPackage()) : book.parts);
  final rootRels = parseRels(pkg.text('_rels/.rels'));
  var workbookPath = 'xl/workbook.xml';
  for (final r in rootRels.values) {
    if (_typeEnd(r.$1) == 'officeDocument') workbookPath = resolvePartPath('', r.$2);
  }
  final wbRelsPath = relsPathOf(workbookPath);
  final wbRels = parseRels(pkg.text(wbRelsPath));

  // Styles.
  var stylesPath = '';
  for (final r in wbRels.values) {
    if (_typeEnd(r.$1) == 'styles') stylesPath = resolvePartPath(workbookPath, r.$2);
  }
  if (stylesPath.isEmpty) {
    stylesPath = 'xl/styles.xml';
    wbRels[freeRelId(wbRels)] = (relStyles, relativeTarget(workbookPath, stylesPath), '');
    pkg.types.set(stylesPath, ctStyles);
  }
  pkg.putText(stylesPath, book.styles.toXml());

  // calcChain goes stale after any edit; Excel rebuilds it.
  for (final e in wbRels.entries.toList()) {
    if (_typeEnd(e.value.$1) == 'calcChain') {
      pkg.removePart(resolvePartPath(workbookPath, e.value.$2));
      wbRels.remove(e.key);
    }
  }

  // Sheets removed in the app.
  final keptIds = {for (final s in book.sheets) s.relId};
  for (final e in wbRels.entries.toList()) {
    final t = _typeEnd(e.value.$1);
    if ((t == 'worksheet' || t == 'chartsheet' || t == 'dialogsheet') && !keptIds.contains(e.key)) {
      final path = resolvePartPath(workbookPath, e.value.$2);
      for (final r in parseRels(pkg.text(relsPathOf(path))).values) {
        final rt = _typeEnd(r.$1);
        if (r.$3 != 'External' && (rt == 'drawing' || rt == 'comments' || rt == 'vmlDrawing')) {
          pkg.removePart(resolvePartPath(path, r.$2), deep: true);
        }
      }
      pkg.removePart(path);
      wbRels.remove(e.key);
    }
  }

  // Table ids and names are unique in the workbook.
  final tableIds = <int>{};
  for (final sheet in book.sheets) {
    for (final t in sheet.tables) {
      if (t.id <= 0 || tableIds.contains(t.id)) {
        var n = 1;
        while (tableIds.contains(n) || book.sheets.any((s) => s.tables.any((o) => o != t && o.id == n))) {
          n++;
        }
        t.id = n;
      }
      tableIds.add(t.id);
    }
  }

  final takenPaths = <String>{};
  var vmlIdmap = 1;
  for (var i = 0; i < book.sheets.length; i++) {
    final sheet = book.sheets[i];
    if (sheet.raw['__foreign'] == '1') continue;
    if (sheet.path.isEmpty) {
      sheet.path = pkg.freePath('xl/worksheets', 'sheet', 'xml', takenPaths);
      takenPaths.add(sheet.path);
    }
    if (sheet.relId.isEmpty || !wbRels.containsKey(sheet.relId)) {
      sheet.relId = freeRelId(wbRels);
      wbRels[sheet.relId] = (relWorksheet, relativeTarget(workbookPath, sheet.path), '');
    }
    pkg.types.set(sheet.path, ctWorksheet);
    _writeSheet(book, i, sheet, pkg, vmlIdmap++);
  }

  // Table parts no longer used (table converted to a range, sheet deleted).
  for (final path in pkg.parts.keys.toList()) {
    if (path.startsWith('xl/tables/') && path.endsWith('.xml') && !path.contains('/_rels/') && !pkg.writtenTables.contains(path)) {
      final type = pkg.types.overrides['/$path'];
      if (type == null || type == ctTable) pkg.removePart(path);
    }
  }

  // Unique sheet ids.
  final usedIds = <int>{};
  for (final s in book.sheets) {
    if (s.sheetId <= 0 || usedIds.contains(s.sheetId)) {
      var n = 1;
      while (usedIds.contains(n) || book.sheets.any((o) => o != s && o.sheetId == n)) {
        n++;
      }
      s.sheetId = n;
    }
    usedIds.add(s.sheetId);
  }

  pkg.putText(wbRelsPath, buildRels(wbRels));
  pkg.putText(workbookPath, _workbookXml(book));
  if (pkg.types.overrides['/$workbookPath'] == null) {
    pkg.types.set(workbookPath, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml');
  }
  pkg.putText('[Content_Types].xml', pkg.types.toXml());
  return pkg.parts;
}

String _quoteSheet(String name) {
  if (RegExp(r'^[A-Za-z_][A-Za-z0-9_.]*$').hasMatch(name) && parseCellName(name) == null) return name;
  return "'${name.replaceAll("'", "''")}'";
}

/// `'My Sheet'!$A$1:$B$3` for a range on a sheet.
String sheetRangeRef(String sheet, CellRange range, {bool absolute = true}) {
  String cell(int r, int c) => absolute ? '\$${columnName(c)}\$${r + 1}' : cellName(r, c);
  final body = range.isSingle ? cell(range.top, range.left) : '${cell(range.top, range.left)}:${cell(range.bottom, range.right)}';
  return '${_quoteSheet(sheet)}!$body';
}

String _workbookXml(WorkbookModel book) {
  var xml = book.workbookXml;
  if (xml.isEmpty) {
    xml = '$kXmlHead<workbook xmlns="$kMainNs" xmlns:r="$kRelNs"><bookViews><workbookView/></bookViews><sheets/></workbook>';
  }
  String replace(String tag, String fragment, List<String> after) {
    final re = RegExp('<$tag\\b[^>]*/>|<$tag\\b[^>]*>[\\s\\S]*?</$tag>');
    final m = re.firstMatch(xml);
    if (m != null) return xml.replaceRange(m.start, m.end, fragment);
    if (fragment.isEmpty) return xml;
    // Insert before the first element that must come after it.
    for (final next in after) {
      final n = RegExp('<$next\\b').firstMatch(xml);
      if (n != null) return xml.replaceRange(n.start, n.start, fragment);
    }
    final end = xml.lastIndexOf('</workbook>');
    return xml.replaceRange(end, end, fragment);
  }

  const order = [
    'fileVersion', 'fileSharing', 'workbookPr', 'workbookProtection', 'bookViews', 'sheets', //
    'functionGroups', 'externalReferences', 'definedNames', 'calcPr', 'oleSize', 'customWorkbookViews',
    'pivotCaches', 'smartTagPr', 'smartTagTypes', 'webPublishing', 'fileRecoveryPr', 'webPublishObjects', 'extLst',
  ];
  List<String> after(String tag) => order.sublist(order.indexOf(tag) + 1);

  final sheets = StringBuffer('<sheets>');
  for (final s in book.sheets) {
    sheets.write('<sheet name="${xmlEscape(s.name)}" sheetId="${s.sheetId}"');
    if (s.state != 'visible') sheets.write(' state="${s.state}"');
    sheets.write(' r:id="${s.relId}"/>');
  }
  sheets.write('</sheets>');
  xml = replace('sheets', sheets.toString(), after('sheets'));
  if (!RegExp(r'<workbook\b[^>]*xmlns:r=').hasMatch(xml)) {
    xml = xml.replaceFirst(RegExp(r'<workbook\b'), '<workbook xmlns:r="$kRelNs"');
  }

  final names = StringBuffer();
  final sortedNames = List.of(book.definedNames)
    ..removeWhere((d) => d.localSheet != null && (d.localSheet! < 0 || d.localSheet! >= book.sheets.length))
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  if (sortedNames.isNotEmpty) {
    names.write('<definedNames>');
    for (final d in sortedNames) {
      names.write('<definedName name="${xmlEscape(d.name)}"');
      if (d.comment.isNotEmpty) names.write(' comment="${xmlEscape(d.comment)}"');
      if (d.localSheet != null) names.write(' localSheetId="${d.localSheet}"');
      if (d.hidden) names.write(' hidden="1"');
      names.write('>${xmlEscapeText(d.value)}</definedName>');
    }
    names.write('</definedNames>');
  }
  xml = replace('definedNames', names.toString(), after('definedNames'));

  final protection = book.lockStructure
      ? '<workbookProtection${book.workbookPasswordHash.isEmpty ? '' : ' workbookPassword="${book.workbookPasswordHash}"'} lockStructure="1"/>'
      : '';
  xml = replace('workbookProtection', protection, after('workbookProtection'));

  final calcAttrs = RegExp(r'<calcPr\b([^>]*?)/?>').firstMatch(xml)?.group(1) ?? ' calcId="191029"';
  var attrs = xmlSetAttr(calcAttrs, 'calcMode', book.manualCalc ? 'manual' : null);
  attrs = xmlSetAttr(attrs, 'fullCalcOnLoad', book.manualCalc ? null : '1');
  xml = replace('calcPr', '<calcPr${attrs.startsWith(' ') ? attrs : ' $attrs'}/>', after('calcPr'));

  // Active tab must point at a visible sheet.
  var active = book.activeTab.clamp(0, math.max(0, book.sheets.length - 1)).toInt();
  if (book.sheets.isNotEmpty && book.sheets[active].state != 'visible') {
    active = book.sheets.indexWhere((s) => s.state == 'visible');
    if (active < 0) active = 0;
  }
  final view = RegExp(r'<workbookView\b([^>]*?)(/?)>').firstMatch(xml);
  if (view != null) {
    var a = xmlSetAttr(view.group(1)!, 'activeTab', active == 0 ? null : '$active');
    a = xmlSetAttr(a, 'firstSheet', null);
    xml = xml.replaceRange(view.start, view.end, '<workbookView$a${view.group(2)}>');
  }
  return xml;
}

const List<String> _sheetOrder = [
  'sheetPr', 'dimension', 'sheetViews', 'sheetFormatPr', 'cols', 'sheetData', 'sheetCalcPr', //
  'sheetProtection', 'protectedRanges', 'scenarios', 'autoFilter', 'sortState', 'dataConsolidate',
  'customSheetViews', 'mergeCells', 'phoneticPr', 'conditionalFormatting', 'dataValidations', 'hyperlinks',
  'printOptions', 'pageMargins', 'pageSetup', 'headerFooter', 'rowBreaks', 'colBreaks', 'customProperties',
  'cellWatches', 'ignoredErrors', 'smartTags', 'drawing', 'legacyDrawing', 'legacyDrawingHF', 'drawingHF',
  'picture', 'oleObjects', 'mc:AlternateContent', 'controls', 'webPublishItems', 'tableParts', 'extLst',
];

String _num(double v) => v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toString();

void _writeSheet(WorkbookModel book, int index, SheetModel sheet, _Package pkg, int idmap) {
  final rels = parseRels(sheet.relsXml);
  // Relationships still used by kept elements (header/footer pictures, ...).
  final rawIds = <String>{
    for (final e in sheet.raw.entries)
      if (!e.key.startsWith('__'))
        for (final m in RegExp(r'\br:id="([^"]+)"').allMatches(e.value)) m.group(1)!,
  };
  // Relationships the app rewrites.
  for (final e in rels.entries.toList()) {
    final t = _typeEnd(e.value.$1);
    if (rawIds.contains(e.key)) continue;
    if (t == 'hyperlink' || t == 'comments' || t == 'vmlDrawing' || t == 'drawing' || t == 'table') rels.remove(e.key);
  }
  final elements = <String, String>{};
  sheet.raw.forEach((tag, xml) {
    if (!tag.startsWith('__')) elements[tag] = xml;
  });

  // sheetPr with tab color (first child).
  var sheetPr = elements['sheetPr'] ?? '';
  if (sheet.tabColor != null) {
    final tab = '<tabColor rgb="FF${sheet.tabColor}"/>';
    if (sheetPr.isEmpty) {
      sheetPr = '<sheetPr>$tab</sheetPr>';
    } else if (sheetPr.endsWith('/>')) {
      sheetPr = '${sheetPr.substring(0, sheetPr.length - 2)}>$tab</sheetPr>';
    } else {
      final open = RegExp(r'<sheetPr\b[^>]*>').firstMatch(sheetPr)!;
      sheetPr = sheetPr.replaceRange(open.end, open.end, tab);
    }
  }
  if (sheet.autoFilter != null && !sheetPr.contains('filterMode') && sheet.autoFilter!.hasConditions) {
    sheetPr = sheetPr.isEmpty ? '<sheetPr filterMode="1"/>' : sheetPr.replaceFirst('<sheetPr', '<sheetPr filterMode="1"');
  } else if ((sheet.autoFilter == null || !sheet.autoFilter!.hasConditions) && sheetPr.contains('filterMode')) {
    sheetPr = sheetPr.replaceAll(RegExp(r'\s*filterMode="[^"]*"'), '');
  }
  if (sheetPr == '<sheetPr></sheetPr>' || sheetPr == '<sheetPr/>') sheetPr = '';
  elements['sheetPr'] = sheetPr;

  // Dimension.
  final usedRows = sheet.usedRows;
  final usedCols = sheet.usedColumns;
  elements['dimension'] = usedRows == 0 || usedCols == 0
      ? '<dimension ref="A1"/>'
      : '<dimension ref="A1:${cellName(usedRows - 1, usedCols - 1)}"/>';

  // Sheet view.
  final view = StringBuffer('<sheetViews><sheetView');
  if (index == book.activeTab) view.write(' tabSelected="1"');
  if (!sheet.showGridLines) view.write(' showGridLines="0"');
  if (!sheet.showHeadings) view.write(' showRowColHeaders="0"');
  if (sheet.rtl) view.write(' rightToLeft="1"');
  if (sheet.zoomScale != 100) view.write(' zoomScale="${sheet.zoomScale}" zoomScaleNormal="${sheet.zoomScale}"');
  view.write(' workbookViewId="0">');
  if (sheet.freezeRows > 0 || sheet.freezeColumns > 0) {
    final pane = sheet.freezeRows > 0 && sheet.freezeColumns > 0
        ? 'bottomRight'
        : (sheet.freezeRows > 0 ? 'bottomLeft' : 'topRight');
    view.write('<pane');
    if (sheet.freezeColumns > 0) view.write(' xSplit="${sheet.freezeColumns}"');
    if (sheet.freezeRows > 0) view.write(' ySplit="${sheet.freezeRows}"');
    view.write(' topLeftCell="${cellName(sheet.freezeRows, sheet.freezeColumns)}" activePane="$pane" state="frozen"/>');
    view.write('<selection pane="$pane"/>');
  }
  view.write('</sheetView></sheetViews>');
  elements['sheetViews'] = view.toString();

  elements['sheetFormatPr'] = elements['sheetFormatPr'] ??
      '<sheetFormatPr defaultRowHeight="${_num(sheet.defaultRowHeight ?? 15)}"/>';

  // Columns.
  final colEntries = <(int, String)>[];
  final explicit = <int>{...sheet.colWidths.keys, ...sheet.hiddenCols, ...sheet.colStyles.keys};
  final sortedCols = explicit.toList()..sort();
  String colAttrs(int c) {
    final w = sheet.colWidths[c];
    final b = StringBuffer(' width="${_num(w ?? sheet.defaultColWidth ?? 8.43)}"');
    if (sheet.colStyles[c] != null) b.write(' style="${sheet.colStyles[c]}"');
    if (sheet.hiddenCols.contains(c)) b.write(' hidden="1"');
    if (w != null) b.write(' customWidth="1"');
    return b.toString();
  }

  var ci = 0;
  while (ci < sortedCols.length) {
    final start = sortedCols[ci];
    final attrs = colAttrs(start);
    var end = start;
    while (ci + 1 < sortedCols.length && sortedCols[ci + 1] == end + 1 && colAttrs(sortedCols[ci + 1]) == attrs) {
      ci++;
      end++;
    }
    colEntries.add((start + 1, '<col min="${start + 1}" max="${end + 1}"$attrs/>'));
    ci++;
  }
  for (final wide in sheet.wideCols) {
    final min = int.tryParse(xmlAttr(wide, 'min')) ?? 1;
    final max = int.tryParse(xmlAttr(wide, 'max')) ?? min;
    var segStart = min;
    for (var c = min; c <= max + 1; c++) {
      final blocked = c > max || explicit.contains(c - 1);
      if (blocked) {
        if (c - 1 >= segStart) {
          var a = xmlSetAttr(wide, 'min', '$segStart');
          a = xmlSetAttr(a, 'max', '${c - 1}');
          colEntries.add((segStart, '<col ${a.trim()}/>'));
        }
        segStart = c + 1;
      }
      if (c > max) break;
      // Explicit columns inside a huge range are rare; stop scanning far out.
      if (c - min > 2000 && !explicit.any((e) => e >= c)) {
        if (segStart <= max) {
          var a = xmlSetAttr(wide, 'min', '$segStart');
          a = xmlSetAttr(a, 'max', '$max');
          colEntries.add((segStart, '<col ${a.trim()}/>'));
        }
        break;
      }
    }
  }
  colEntries.sort((a, b) => a.$1.compareTo(b.$1));
  elements['cols'] = colEntries.isEmpty ? '' : '<cols>${colEntries.map((e) => e.$2).join()}</cols>';

  elements['sheetData'] = _sheetDataXml(sheet);

  // Protection.
  if (sheet.protection.on) {
    final p = StringBuffer('<sheetProtection');
    if (sheet.protection.hash.isNotEmpty) p.write(' password="${sheet.protection.hash}"');
    p.write(' sheet="1"');
    final opts = Map.of(sheet.protection.options)
      ..putIfAbsent('objects', () => '1')
      ..putIfAbsent('scenarios', () => '1');
    opts.forEach((k, v) => p.write(' $k="$v"'));
    p.write('/>');
    elements['sheetProtection'] = p.toString();
  } else {
    elements.remove('sheetProtection');
  }

  // AutoFilter.
  final filter = sheet.autoFilter;
  if (filter != null) {
    final f = StringBuffer('<autoFilter ref="${filter.range.name}"');
    final active = filter.columns.entries.where((e) => e.value.isActive).toList()..sort((a, b) => a.key.compareTo(b.key));
    if (active.isEmpty) {
      f.write('/>');
    } else {
      f.write('>');
      for (final e in active) {
        final spec = e.value;
        f.write('<filterColumn colId="${e.key}">');
        if (spec.top != null) {
          final (top, percent, val) = spec.top!;
          f.write('<top10${top ? '' : ' top="0"'}${percent ? ' percent="1"' : ''} val="${_num(val)}"/>');
        } else if (spec.custom.isNotEmpty) {
          f.write('<customFilters${spec.and ? ' and="1"' : ''}>');
          for (final (op, val) in spec.custom.take(2)) {
            f.write('<customFilter${op == 'equal' ? '' : ' operator="$op"'} val="${xmlEscape(val)}"/>');
          }
          f.write('</customFilters>');
        } else if (spec.values != null) {
          f.write('<filters${spec.blanks ? ' blank="1"' : ''}>');
          for (final v in spec.values!) {
            f.write('<filter val="${xmlEscape(v)}"/>');
          }
          f.write('</filters>');
        }
        f.write('</filterColumn>');
      }
      f.write('</autoFilter>');
    }
    elements['autoFilter'] = f.toString();
    _ensureFilterName(book, index, sheet);
  } else {
    elements.remove('autoFilter');
    book.definedNames.removeWhere((d) => d.name == '_xlnm._FilterDatabase' && d.localSheet == index);
  }

  elements['mergeCells'] = sheet.merges.isEmpty
      ? ''
      : '<mergeCells count="${sheet.merges.length}">${sheet.merges.map((m) => '<mergeCell ref="${m.name}"/>').join()}</mergeCells>';

  elements['conditionalFormatting'] = _cfXml(sheet);
  elements['dataValidations'] = _dvXml(sheet);

  // Hyperlinks.
  if (sheet.links.isNotEmpty) {
    final h = StringBuffer('<hyperlinks>');
    sheet.links.forEach((ref, target) {
      if (target.startsWith('#')) {
        h.write('<hyperlink ref="$ref" location="${xmlEscape(target.substring(1))}" display="${xmlEscape(target.substring(1))}"/>');
      } else {
        final id = freeRelId(rels);
        rels[id] = (relHyperlink, target, 'External');
        h.write('<hyperlink ref="$ref" r:id="$id"/>');
      }
    });
    h.write('</hyperlinks>');
    elements['hyperlinks'] = h.toString();
  } else {
    elements.remove('hyperlinks');
  }

  elements['pageMargins'] = elements['pageMargins'] ??
      '<pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>';

  // Drawing objects.
  _writeDrawing(book, sheet, pkg, rels, elements);

  // Notes.
  if (sheet.notes.isNotEmpty) {
    if (sheet.commentsPath.isEmpty) sheet.commentsPath = pkg.freePath('xl', 'comments', 'xml');
    if (sheet.vmlPath.isEmpty) sheet.vmlPath = pkg.freePath('xl/drawings', 'vmlDrawing', 'vml');
    pkg.putText(sheet.commentsPath, commentsXml(sheet.notes));
    pkg.types.set(sheet.commentsPath, ctComments);
    pkg.putText(sheet.vmlPath, notesVml(sheet.notes, idmap, parseCellName));
    pkg.types.defaults['vml'] = ctVml;
    pkg.types.remove(sheet.vmlPath);
    final vmlId = freeRelId(rels);
    rels[vmlId] = (relVml, relativeTarget(sheet.path, sheet.vmlPath), '');
    rels[freeRelId(rels)] = (relComments, relativeTarget(sheet.path, sheet.commentsPath), '');
    elements['legacyDrawing'] = '<legacyDrawing r:id="$vmlId"/>';
  } else {
    if (sheet.commentsPath.isNotEmpty) pkg.removePart(sheet.commentsPath);
    if (sheet.vmlPath.isNotEmpty) pkg.removePart(sheet.vmlPath);
    sheet.commentsPath = '';
    sheet.vmlPath = '';
    elements.remove('legacyDrawing');
  }

  // Excel tables.
  if (sheet.tables.isNotEmpty) {
    final t = StringBuffer('<tableParts count="${sheet.tables.length}">');
    for (final table in sheet.tables) {
      syncTableHeaders(sheet, table);
      final taken = pkg.writtenTables;
      if (table.path.isEmpty || taken.contains(table.path)) {
        table.path = pkg.freePath('xl/tables', 'table', 'xml', taken);
      }
      taken.add(table.path);
      pkg.putText(table.path, tableXml(table));
      pkg.types.set(table.path, ctTable);
      final id = freeRelId(rels);
      rels[id] = (relTable, relativeTarget(sheet.path, table.path), '');
      t.write('<tablePart r:id="$id"/>');
    }
    t.write('</tableParts>');
    elements['tableParts'] = t.toString();
  } else {
    elements.remove('tableParts');
  }

  var root = sheet.rootAttrs.trim();
  if (root.isEmpty) root = 'xmlns="$kMainNs"';
  if (!root.contains('xmlns:r=')) root = '$root xmlns:r="$kRelNs"';
  final b = StringBuffer('$kXmlHead<worksheet $root>');
  final written = <String>{};
  for (final tag in _sheetOrder) {
    final e = elements[tag];
    written.add(tag);
    if (e != null && e.isNotEmpty) b.write(e);
  }
  elements.forEach((tag, e) {
    if (!written.contains(tag) && e.isNotEmpty) {
      // Unknown element: keep it before extLst-like tails.
      b.write(e);
    }
  });
  b.write('</worksheet>');
  pkg.putText(sheet.path, b.toString());
  final relsPath = relsPathOf(sheet.path);
  if (rels.isEmpty) {
    pkg.parts.remove(relsPath);
  } else {
    pkg.putText(relsPath, buildRels(rels));
  }
  sheet.relsXml = rels.isEmpty ? '' : buildRels(rels);
}

void _ensureFilterName(WorkbookModel book, int index, SheetModel sheet) {
  final value = sheetRangeRef(sheet.name, sheet.autoFilter!.range);
  for (final d in book.definedNames) {
    if (d.name == '_xlnm._FilterDatabase' && d.localSheet == index) {
      d.value = value;
      d.hidden = true;
      return;
    }
  }
  book.definedNames.add(DefinedNameModel('_xlnm._FilterDatabase', value, localSheet: index, hidden: true));
}

final RegExp _plainNumber = RegExp(r'^-?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$');

String _sheetDataXml(SheetModel sheet) {
  final b = StringBuffer('<sheetData>');
  // Every row that has something to write.
  final rowSet = <int>{
    for (var r = 0; r < sheet.rows.length; r++)
      if (sheet.rows[r].any((v) => v.isNotEmpty)) r,
    ...sheet.rowHeights.keys,
    ...sheet.hiddenRows,
    ...sheet.rowAttrs.keys,
  };
  final cellsByRow = <int, Set<int>>{};
  void addKey(String key) {
    final p = parseCellName(key);
    if (p == null) return;
    cellsByRow.putIfAbsent(p.$1, () => <int>{}).add(p.$2);
    rowSet.add(p.$1);
  }

  sheet.formulas.keys.forEach(addKey);
  sheet.styleIds.keys.forEach(addKey);
  sheet.fAttrs.keys.forEach(addKey);
  final rowsSorted = rowSet.toList()..sort();
  for (final r in rowsSorted) {
    b.write('<row r="${r + 1}"');
    final ht = sheet.rowHeights[r];
    if (ht != null) b.write(' ht="${_num(ht)}" customHeight="1"');
    if (sheet.hiddenRows.contains(r)) b.write(' hidden="1"');
    final extra = sheet.rowAttrs[r];
    if (extra != null && extra.isNotEmpty) b.write(' $extra');
    final columns = <int>{...?cellsByRow[r]};
    if (r < sheet.rows.length) {
      final row = sheet.rows[r];
      for (var c = 0; c < row.length; c++) {
        if (row[c].isNotEmpty) columns.add(c);
      }
    }
    if (columns.isEmpty) {
      b.write('/>');
      continue;
    }
    b.write('>');
    final sorted = columns.toList()..sort();
    for (final c in sorted) {
      final key = cellName(r, c);
      final s = sheet.styleIds[key];
      final sAttr = s == null ? '' : ' s="$s"';
      final value = sheet.value(r, c);
      final formula = sheet.formulas[key];
      final fAttr = sheet.fAttrs[key];
      if (formula != null || fAttr != null) {
        final f = formula == null
            ? '<f ${fAttr!}/>'
            : '<f${fAttr == null ? '' : ' $fAttr'}>${xmlEscapeText(formula.substring(1))}</f>';
        String type = '';
        String v = value;
        if (value.isEmpty) {
          b.write('<c r="$key"$sAttr>$f</c>');
          continue;
        }
        if (_plainNumber.hasMatch(value) && !sheet.textCells.contains(key)) {
          type = '';
        } else if (value == 'TRUE' || value == 'FALSE') {
          type = ' t="b"';
          v = value == 'TRUE' ? '1' : '0';
        } else if (FormulaError.tryParse(value) != null) {
          type = ' t="e"';
        } else {
          type = ' t="str"';
        }
        b.write('<c r="$key"$sAttr$type>$f<v>${xmlEscapeText(v)}</v></c>');
        continue;
      }
      if (value.isEmpty) {
        b.write('<c r="$key"$sAttr/>');
        continue;
      }
      final sst = sheet.sst[key];
      if (sst != null) {
        b.write('<c r="$key"$sAttr t="s"><v>$sst</v></c>');
      } else if (!sheet.textCells.contains(key) && _plainNumber.hasMatch(value)) {
        b.write('<c r="$key"$sAttr><v>$value</v></c>');
      } else if (!sheet.textCells.contains(key) && (value == 'TRUE' || value == 'FALSE')) {
        b.write('<c r="$key"$sAttr t="b"><v>${value == 'TRUE' ? 1 : 0}</v></c>');
      } else if (!sheet.textCells.contains(key) && FormulaError.tryParse(value) != null) {
        b.write('<c r="$key"$sAttr t="e"><v>${xmlEscapeText(value)}</v></c>');
      } else {
        b.write('<c r="$key"$sAttr t="inlineStr"><is><t xml:space="preserve">${xmlEscapeText(value)}</t></is></c>');
      }
    }
    b.write('</row>');
  }
  b.write('</sheetData>');
  return b.toString();
}

String _cfXml(SheetModel sheet) {
  if (sheet.cfRules.isEmpty) return '';
  final b = StringBuffer();
  var priority = 1;
  // Written in priority order (the Rules Manager's order).
  final ordered = [for (var i = 0; i < sheet.cfRules.length; i++) (i, sheet.cfRules[i])]
    ..sort((a, b) => a.$2.priority != b.$2.priority ? a.$2.priority.compareTo(b.$2.priority) : a.$1.compareTo(b.$1));
  for (final (_, rule) in ordered) {
    if (rule.ranges.isEmpty) continue;
    b.write('<conditionalFormatting sqref="${sqrefOf(rule.ranges)}">');
    if (rule.raw != null) {
      b.write(rule.raw!.replaceFirst(RegExp(r'\bpriority="\d+"'), 'priority="$priority"'));
    } else {
      b.write('<cfRule type="${rule.type}"');
      if (rule.dxfId != null) b.write(' dxfId="${rule.dxfId}"');
      b.write(' priority="$priority"');
      if (rule.stopIfTrue) b.write(' stopIfTrue="1"');
      if (rule.aboveAverage == false) b.write(' aboveAverage="0"');
      if (rule.type == 'top10') {
        if (rule.percent) b.write(' percent="1"');
        if (rule.bottom) b.write(' bottom="1"');
        b.write(' rank="${rule.rank ?? 10}"');
      }
      if (rule.operator != null) b.write(' operator="${rule.operator}"');
      if (rule.text != null) b.write(' text="${xmlEscape(rule.text!)}"');
      b.write('>');
      if (rule.type == 'colorScale') {
        b.write('<colorScale>');
        for (final (t, v) in rule.cfvos) {
          b.write('<cfvo type="$t"${v == null ? '' : ' val="${xmlEscape(v)}"'}/>');
        }
        for (final c in rule.colors) {
          b.write('<color rgb="FF$c"/>');
        }
        b.write('</colorScale>');
      } else if (rule.type == 'dataBar') {
        b.write('<dataBar>');
        final cfvos = rule.cfvos.isEmpty ? [('min', null), ('max', null)] : rule.cfvos;
        for (final (t, v) in cfvos) {
          b.write('<cfvo type="$t"${v == null ? '' : ' val="${xmlEscape(v)}"'}/>');
        }
        b.write('<color rgb="FF${rule.colors.isEmpty ? '638EC6' : rule.colors.first}"/></dataBar>');
      } else {
        for (final f in rule.formulas) {
          b.write('<formula>${xmlEscapeText(f)}</formula>');
        }
      }
      b.write('</cfRule>');
    }
    b.write('</conditionalFormatting>');
    priority++;
  }
  return b.toString();
}

String _dvXml(SheetModel sheet) {
  final rules = sheet.validations.where((r) => r.ranges.isNotEmpty).toList();
  if (rules.isEmpty) return '';
  final b = StringBuffer('<dataValidations count="${rules.length}">');
  for (final r in rules) {
    b.write('<dataValidation');
    if (r.type != 'any') b.write(' type="${r.type}"');
    if (r.errorStyle != 'stop') b.write(' errorStyle="${r.errorStyle}"');
    if (r.operator != null && r.operator != 'between') b.write(' operator="${r.operator}"');
    if (r.allowBlank) b.write(' allowBlank="1"');
    if (!r.inCellDropdown) b.write(' showDropDown="1"');
    if (r.showInput) b.write(' showInputMessage="1"');
    if (r.showError) b.write(' showErrorMessage="1"');
    if (r.errorTitle.isNotEmpty) b.write(' errorTitle="${xmlEscape(r.errorTitle)}"');
    if (r.error.isNotEmpty) b.write(' error="${xmlEscape(r.error)}"');
    if (r.promptTitle.isNotEmpty) b.write(' promptTitle="${xmlEscape(r.promptTitle)}"');
    if (r.prompt.isNotEmpty) b.write(' prompt="${xmlEscape(r.prompt)}"');
    b.write(' sqref="${sqrefOf(r.ranges)}">');
    if (r.formula1.isNotEmpty) b.write('<formula1>${xmlEscapeText(r.formula1)}</formula1>');
    if (r.formula2.isNotEmpty) b.write('<formula2>${xmlEscapeText(r.formula2)}</formula2>');
    b.write('</dataValidation>');
  }
  b.write('</dataValidations>');
  return b.toString();
}

/// Values of a reference like `Sheet1!$B$2:$B$5` (text).
List<String> resolveRefValues(WorkbookModel book, String ref, int defaultSheet) {
  var text = ref.trim();
  if (text.startsWith('=')) text = text.substring(1);
  var sheetIndex = defaultSheet;
  final bang = text.lastIndexOf('!');
  if (bang > 0) {
    var name = text.substring(0, bang);
    if (name.startsWith("'")) name = name.substring(1, name.length - 1).replaceAll("''", "'");
    sheetIndex = book.sheetIndex(name);
    text = text.substring(bang + 1);
  }
  final range = CellRange.tryParse(text);
  if (range == null || sheetIndex < 0 || sheetIndex >= book.sheets.length) return const [];
  final sheet = book.sheets[sheetIndex];
  return [
    for (var r = range.top; r <= range.bottom && r <= range.top + 1000; r++)
      for (var c = range.left; c <= range.right && c <= range.left + 200; c++) sheet.value(r, c),
  ];
}

void _writeDrawing(WorkbookModel book, SheetModel sheet, _Package pkg, Map<String, (String, String, String)> rels,
    Map<String, String> elements) {
  final oldDrawing = sheet.drawingPath;
  final oldRels = oldDrawing.isEmpty
      ? <String, (String, String, String)>{}
      : parseRels(pkg.text(relsPathOf(oldDrawing)));
  if (sheet.objects.isEmpty) {
    if (oldDrawing.isNotEmpty) pkg.removePart(oldDrawing, deep: true);
    sheet.drawingPath = '';
    elements.remove('drawing');
    return;
  }
  final drawingPath = oldDrawing.isEmpty ? pkg.freePath('xl/drawings', 'drawing', 'xml') : oldDrawing;
  final drels = <String, (String, String, String)>{};
  final anchors = <String>[];
  final keptTargets = <String>{};
  var shapeId = 2;
  var n = 1;
  final takenCharts = <String>{};
  for (final o in sheet.objects) {
    if (o.rawXml != null) {
      // Kept as read: re-map its relationship ids.
      var inner = o.rawXml!;
      final idMap = <String, String>{};
      o.rawRels.forEach((oldId, rel) {
        final newId = 'rId${drels.length + 1}';
        idMap[oldId] = newId;
        final external = rel.$2.startsWith('http') || rel.$2.startsWith('file:');
        drels[newId] = (rel.$1, external ? rel.$2 : relativeTarget(drawingPath, rel.$2), external ? 'External' : '');
        if (!external) keptTargets.add(rel.$2);
      });
      inner = inner.replaceAllMapped(RegExp(r'(r:(?:id|embed|link)=")([^"]+)(")'),
          (m) => '${m.group(1)}${idMap[m.group(2)] ?? m.group(2)}${m.group(3)}');
      if (o.name.startsWith('\u0000')) {
        // One-cell / absolute anchor written back as it was.
        final parts = o.name.substring(1).split('|');
        final tag = parts[0];
        final head = parts.length > 2 ? parts.sublist(2).join('|') : '';
        anchors.add('<xdr:$tag${parts.length > 1 ? parts[1] : ''}>$head$inner<xdr:clientData/></xdr:$tag>');
      } else {
        anchors.add(anchorXml(o.anchor, inner));
      }
      continue;
    }
    final relId = 'rId${drels.length + 1}';
    final name = o.name.isNotEmpty ? o.name : '${o.kind == 'chart' ? 'Chart' : (o.kind == 'picture' ? 'Picture' : 'TextBox')} $n';
    switch (o.kind) {
      case 'chart':
        final chartPath = pkg.freePath('xl/charts', 'chart', 'xml', takenCharts);
        takenCharts.add(chartPath);
        pkg.putText(chartPath, chartXml(o, _seriesData(book, o)));
        pkg.types.set(chartPath, ctChart);
        drels[relId] = (relChart, relativeTarget(drawingPath, chartPath), '');
        keptTargets.add(chartPath);
        anchors.add(anchorXml(o.anchor, chartFrameXml(shapeId, name, relId)));
      case 'picture':
        final bytes = o.image;
        if (bytes == null) continue;
        final ext = o.imageExt == 'jpg' ? 'jpeg' : o.imageExt;
        final mediaPath = pkg.freePath('xl/media', 'image', ext);
        pkg.parts[mediaPath] = bytes;
        pkg.types.defaults[ext] = 'image/$ext';
        drels[relId] = (relImage, relativeTarget(drawingPath, mediaPath), '');
        keptTargets.add(mediaPath);
        anchors.add(anchorXml(o.anchor, pictureXml(shapeId, name, relId)));
      default:
        anchors.add(anchorXml(o.anchor, textBoxXml(shapeId, name, o.text), editAs: 'absolute'));
    }
    shapeId++;
    n++;
  }
  // Parts the drawing no longer uses.
  for (final r in oldRels.values) {
    if (r.$3 == 'External') continue;
    final target = resolvePartPath(oldDrawing, r.$2);
    if (!keptTargets.contains(target)) pkg.removePart(target, deep: true);
  }
  pkg.putText(drawingPath, drawingXml(sheet.raw['__drawingRoot'] ?? '', anchors));
  pkg.types.set(drawingPath, ctDrawing);
  if (drels.isEmpty) {
    pkg.parts.remove(relsPathOf(drawingPath));
  } else {
    pkg.putText(relsPathOf(drawingPath), buildRels(drels));
  }
  sheet.drawingPath = drawingPath;
  final id = freeRelId(rels);
  rels[id] = (relDrawing, relativeTarget(sheet.path, drawingPath), '');
  elements['drawing'] = '<drawing r:id="$id"/>';
}

/// Series names, categories and values of a chart from the workbook.
List<ChartSeriesData> _seriesData(WorkbookModel book, SheetObject o) {
  final home = math.max(0, book.sheetIndex(o.dataSheet));
  return [
    for (final s in o.seriesRefs)
      ChartSeriesData(
        isLiteralSeriesName(s[0]) ? '' : s[0],
        s[0].isEmpty ? '' : (isLiteralSeriesName(s[0]) ? literalSeriesName(s[0]) : (resolveRefValues(book, s[0], home).firstOrNull ?? '')),
        s[1],
        s[1].isEmpty ? const [] : resolveRefValues(book, s[1], home),
        s[2],
        [for (final v in resolveRefValues(book, s[2], home)) parseNumber(v)],
      ),
  ];
}

/// A minimal valid workbook with one empty sheet.
List<int> _blankPackage() {
  final parts = <String, String>{
    '[Content_Types].xml': '$kXmlHead<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="$ctStyles"/>'
        '</Types>',
    '_rels/.rels': '$kXmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>',
    'xl/workbook.xml': '$kXmlHead<workbook xmlns="$kMainNs" xmlns:r="$kRelNs"><bookViews><workbookView/></bookViews><sheets/></workbook>',
    'xl/_rels/workbook.xml.rels': '$kXmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="$relStyles" Target="styles.xml"/></Relationships>',
  };
  final archive = Archive();
  parts.forEach((name, text) {
    final data = utf8.encode(text);
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  return ZipEncoder().encode(archive);
}


// ===========================================================================
// Excel tables
// ===========================================================================

String _decodeTableName(String s) => xmlUnescape(s).replaceAllMapped(RegExp(r'_x([0-9A-Fa-f]{4})_'), (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)));

String _encodeTableName(String s) => xmlEscape(s.replaceAll('\n', '_x000a_').replaceAll('\r', '_x000d_'));

/// Reads `xl/tables/tableN.xml`.
TableModel? parseTableXml(String xml, String path) {
  final root = RegExp(r'<table\b([^>]*)>').firstMatch(xml);
  if (root == null) return null;
  final a = root.group(1)!;
  final ref = CellRange.tryParse(xmlAttr(a, 'ref'));
  if (ref == null) return null;
  final columns = <TableColumnModel>[];
  for (final m in RegExp(r'<tableColumn\b([^>]*?)(?:/>|>([\s\S]*?)</tableColumn>)').allMatches(xml)) {
    final ca = m.group(1)!;
    var extra = ca;
    for (final n in const ['id', 'name', 'totalsRowFunction', 'totalsRowLabel']) {
      extra = xmlSetAttr(extra, n, null);
    }
    columns.add(TableColumnModel(
      _decodeTableName(xmlAttr(ca, 'name')),
      totalsRowFunction: xmlAttrOrNull(ca, 'totalsRowFunction'),
      totalsRowLabel: xmlAttrOrNull(ca, 'totalsRowLabel') == null ? null : xmlUnescape(xmlAttr(ca, 'totalsRowLabel')),
      extraAttrs: extra.trim().isEmpty ? '' : ' ${extra.trim()}',
      inner: m.group(2) ?? '',
    ));
  }
  final style = RegExp(r'<tableStyleInfo\b([^>]*?)/?>').firstMatch(xml)?.group(1);
  bool flag(String name, bool fallback) {
    if (style == null) return fallback;
    final v = xmlAttrOrNull(style, name);
    return v == null ? false : (v == '1' || v == 'true');
  }

  var extra = a;
  // Namespace declarations stay so prefixed attributes (xr:uid) stay valid.
  for (final n in const ['xmlns', 'id', 'name', 'displayName', 'ref', 'headerRowCount', 'totalsRowCount', 'totalsRowShown']) {
    extra = xmlSetAttr(extra, n, null);
  }
  final autoFilter = RegExp(r'<autoFilter\b[^>]*/>|<autoFilter\b[^>]*>[\s\S]*?</autoFilter>').firstMatch(xml)?.group(0) ?? '';
  final sortState = RegExp(r'<sortState\b[^>]*/>|<sortState\b[^>]*>[\s\S]*?</sortState>').firstMatch(xml)?.group(0) ?? '';
  final tail = RegExp(r'<extLst\b[\s\S]*?</extLst>').firstMatch(xml)?.group(0) ?? '';
  final header = int.tryParse(xmlAttr(a, 'headerRowCount')) ?? 1;
  return TableModel(
    id: int.tryParse(xmlAttr(a, 'id')) ?? 0,
    name: xmlUnescape(xmlAttr(a, 'name').isEmpty ? xmlAttr(a, 'displayName') : xmlAttr(a, 'name')),
    displayName: xmlUnescape(xmlAttr(a, 'displayName').isEmpty ? xmlAttr(a, 'name') : xmlAttr(a, 'displayName')),
    ref: ref,
    columns: columns,
    headerRowCount: header,
    totalsRowCount: int.tryParse(xmlAttr(a, 'totalsRowCount')) ?? 0,
    styleName: style == null ? '' : xmlUnescape(xmlAttr(style, 'name')),
    showFirstColumn: flag('showFirstColumn', false),
    showLastColumn: flag('showLastColumn', false),
    showRowStripes: flag('showRowStripes', true),
    showColumnStripes: flag('showColumnStripes', false),
    path: path,
    extraAttrs: extra.trim().isEmpty ? '' : ' ${extra.trim()}',
    rawAutoFilter: autoFilter,
    rawSortState: sortState,
    rawTail: tail,
  );
}

/// Column names follow the header cells (Excel requires it); empty or
/// repeated names get Excel's ColumnN / Name2 form, written back to the
/// header cells.
void syncTableHeaders(SheetModel sheet, TableModel table) {
  final count = table.ref.columnCount;
  while (table.columns.length < count) {
    table.columns.add(TableColumnModel(''));
  }
  if (table.columns.length > count) table.columns.removeRange(count, table.columns.length);
  final used = <String>{};
  for (var i = 0; i < count; i++) {
    final col = table.columns[i];
    var name = table.hasHeader ? cellDisplayTextPlain(sheet, table.ref.top, table.ref.left + i) : col.name;
    if (name.trim().isEmpty) name = 'Column${i + 1}';
    var unique = name;
    var n = 2;
    while (used.contains(unique.toLowerCase())) {
      unique = '$name$n';
      n++;
    }
    used.add(unique.toLowerCase());
    col.name = unique;
    if (table.hasHeader && sheet.value(table.ref.top, table.ref.left + i) != unique) {
      sheet.setValue(table.ref.top, table.ref.left + i, unique);
      sheet.formulas.remove(cellName(table.ref.top, table.ref.left + i));
      sheet.textCells.add(cellName(table.ref.top, table.ref.left + i));
    }
  }
}

/// The text of a cell for a table header: its value as shown.
String cellDisplayTextPlain(SheetModel sheet, int row, int column) {
  final v = sheet.value(row, column);
  if (v.isEmpty || sheet.textCells.contains(cellName(row, column))) return v;
  final n = parseNumber(v);
  if (n == null) return v;
  final code = sheet.styles[cellName(row, column)]?['formatCode'] as String?;
  if (code != null && code != '@' && code.toLowerCase() != 'general') {
    try {
      return formatWithPattern(n, code);
    } catch (_) {}
  }
  return formatNumber(n);
}

/// Writes `xl/tables/tableN.xml` as Excel does.
String tableXml(TableModel t) {
  final b = StringBuffer('$kXmlHead<table xmlns="$kMainNs" id="${t.id}" name="${xmlEscape(t.name)}" displayName="${xmlEscape(t.displayName)}" ref="${t.ref.name}"');
  if (t.headerRowCount != 1) b.write(' headerRowCount="${t.headerRowCount}"');
  if (t.totalsRowCount > 0) {
    b.write(' totalsRowCount="${t.totalsRowCount}"');
  } else {
    b.write(' totalsRowShown="0"');
  }
  b.write(t.extraAttrs);
  b.write('>');
  if (t.hasHeader) {
    final ref = t.filterRange.name;
    final raw = t.rawAutoFilter;
    if (raw.isNotEmpty && xmlAttr(RegExp(r'<autoFilter\b([^>]*)').firstMatch(raw)?.group(1) ?? '', 'ref') == ref) {
      b.write(raw);
    } else {
      b.write('<autoFilter ref="$ref"/>');
    }
    if (t.rawSortState.isNotEmpty) {
      final sortRef = CellRange.tryParse(xmlAttr(RegExp(r'<sortState\b([^>]*)').firstMatch(t.rawSortState)?.group(1) ?? '', 'ref'));
      if (sortRef != null && t.ref.contains(sortRef.top, sortRef.left) && t.ref.contains(sortRef.bottom, sortRef.right)) b.write(t.rawSortState);
    }
  }
  b.write('<tableColumns count="${t.columns.length}">');
  for (var i = 0; i < t.columns.length; i++) {
    final c = t.columns[i];
    b.write('<tableColumn id="${i + 1}" name="${_encodeTableName(c.name)}"');
    if (c.totalsRowLabel != null && t.hasTotals) b.write(' totalsRowLabel="${xmlEscape(c.totalsRowLabel!)}"');
    if (c.totalsRowFunction != null && t.hasTotals) b.write(' totalsRowFunction="${c.totalsRowFunction}"');
    b.write(c.extraAttrs);
    if (c.inner.isEmpty) {
      b.write('/>');
    } else {
      b.write('>${c.inner}</tableColumn>');
    }
  }
  b.write('</tableColumns>');
  if (t.styleName.isNotEmpty) {
    b.write('<tableStyleInfo name="${xmlEscape(t.styleName)}" showFirstColumn="${t.showFirstColumn ? 1 : 0}" showLastColumn="${t.showLastColumn ? 1 : 0}" showRowStripes="${t.showRowStripes ? 1 : 0}" showColumnStripes="${t.showColumnStripes ? 1 : 0}"/>');
  } else {
    b.write('<tableStyleInfo showFirstColumn="${t.showFirstColumn ? 1 : 0}" showLastColumn="${t.showLastColumn ? 1 : 0}" showRowStripes="${t.showRowStripes ? 1 : 0}" showColumnStripes="${t.showColumnStripes ? 1 : 0}"/>');
  }
  b.write(t.rawTail);
  b.write('</table>');
  return b.toString();
}


/// A series name typed in Select Data is kept in double quotes.
bool isLiteralSeriesName(String ref) => ref.length >= 2 && ref.startsWith('"') && ref.endsWith('"');

String literalSeriesName(String ref) => ref.substring(1, ref.length - 1).replaceAll('""', '"');
