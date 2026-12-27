import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myarchive/services/docx_reader.dart';
import 'package:myarchive/services/xlsx_reader.dart';
import 'package:myarchive/services/xlsx_writer.dart';

List<int> _zip(Map<String, String> files) {
  final archive = Archive();
  files.forEach((name, text) {
    final data = utf8.encode(text);
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  return ZipEncoder().encode(archive);
}

List<int> _sampleXlsx() => _zip({
      'xl/workbook.xml': '<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
          '<sheets><sheet name="فروش" sheetId="1" r:id="rId1"/></sheets></workbook>',
      'xl/_rels/workbook.xml.rels':
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>',
      '[Content_Types].xml': '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="xml" ContentType="application/xml"/></Types>',
      'xl/styles.xml': '<styleSheet>'
          '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
          '<fills count="2"><fill><patternFill patternType="none"/></fill>'
          '<fill><patternFill patternType="gray125"/></fill></fills>'
          '<borders count="1"><border/></borders>'
          '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>'
          '</styleSheet>',
      'xl/sharedStrings.xml':
          '<sst><si><t>فاکتور</t></si><si><t>جمع کل</t></si></sst>',
      'xl/worksheets/sheet1.xml': '<worksheet><sheetData>'
          '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1"><v>1404</v></c></row>'
          '<row r="2"><c r="A2" t="s"><v>1</v></c>'
          '<c r="B2" s="3"><v>250000.5</v></c></row>'
          '</sheetData></worksheet>',
    });

List<List<String>> _rowsOf(List<int> bytes) {
  return (parseXlsxTables({
    'bytes': bytes,
    'maxRows': 50,
    'maxColumns': 10,
  }).first['rows'] as List)
      .cast<List<String>>();
}

List<int> _sampleDocx() => _zip({
      'word/document.xml': '<w:document><w:body>'
          '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr>'
          '<w:r><w:t>عنوان سند</w:t></w:r></w:p>'
          '<w:p><w:r><w:t>قسمت اول </w:t></w:r>'
          '<w:r><w:rPr><w:b/></w:rPr><w:t>قسمت دوم</w:t></w:r></w:p>'
          '<w:tbl><w:tr><w:tc><w:p><w:r><w:t>خانه ۱</w:t></w:r></w:p></w:tc>'
          '<w:tc><w:p><w:r><w:t>خانه ۲</w:t></w:r></w:p></w:tc></w:tr></w:tbl>'
          '<w:p><w:numPr/></w:p>'
          '<w:p><w:r><w:t>بند آخر</w:t></w:r></w:p>'
          '</w:body></w:document>',
    });

void main() {
  test('ویرایش خانهٔ XLSX متن و عدد را ذخیره می‌کند', () {
    final edited = patchXlsxCell({
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'row': 1,
      'column': 1,
      'value': 'حذف شد',
    });
    var rows = (parseXlsxTables({
      'bytes': edited,
      'maxRows': 50,
      'maxColumns': 10,
    }).first['rows'] as List)
        .cast<List<String>>();
    expect(rows[1], ['جمع کل', 'حذف شد']);

    final numeric = patchXlsxCell({
      'bytes': edited,
      'sheet': 0,
      'row': 1,
      'column': 1,
      'value': '۱۲۳۴',
    });
    rows = (parseXlsxTables({
      'bytes': numeric,
      'maxRows': 50,
      'maxColumns': 10,
    }).first['rows'] as List)
        .cast<List<String>>();
    expect(rows[1], ['جمع کل', '1234']);
  });

  test('ویرایش خانهٔ جدید XLSX ردیف و ستون تازه را اضافه می‌کند', () {
    final edited = patchXlsxCell({
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'row': 3,
      'column': 2,
      'value': 'تازه',
    });
    final rows = (parseXlsxTables({
      'bytes': edited,
      'maxRows': 50,
      'maxColumns': 10,
    }).first['rows'] as List)
        .cast<List<String>>();
    expect(rows.last, ['', '', 'تازه']);
  });

  test('خواندن DOCX تیتر، بند، جدول و گلوله را جدا می‌کند', () {
    final blocks = parseDocxBlocks({'bytes': _sampleDocx()});
    expect(blocks.length, 4);
    expect(blocks[0]['text'], 'عنوان سند');
    expect(blocks[0]['level'], 1);
    expect(blocks[1]['text'], 'قسمت اول قسمت دوم');
    expect(blocks[2]['type'], 'table');
    expect((blocks[2]['rows'] as List).first, ['خانه ۱', 'خانه ۲']);
    expect(blocks[3]['text'], 'بند آخر');
  });

  test('ویرایش متن بند DOCX ساختار سند را نگه می‌دارد', () {
    final edited = patchDocxParagraphs({
      'bytes': _sampleDocx(),
      'edits': {0: 'عنوان تازه', 5: 'سطر اول\nسطر دوم'},
    });
    final blocks = parseDocxBlocks({'bytes': edited});
    expect(blocks[0]['text'], 'عنوان تازه');
    expect(blocks[0]['level'], 1);
    expect(blocks[1]['text'], 'قسمت اول قسمت دوم');
    expect((blocks[2]['rows'] as List).first, ['خانه ۱', 'خانه ۲']);
    expect(blocks[3]['text'], 'سطر اول\nسطر دوم');
  });

  test('جدول DOCX شمارهٔ بند خانه‌ها را برمی‌گرداند و ویرایش خانه کار می‌کند', () {
    final blocks = parseDocxBlocks({'bytes': _sampleDocx()});
    final table = blocks[2];
    final indexes = table['indexes'] as List;
    expect(indexes.first, [
      [2],
      [3],
    ]);
    final edited = patchDocx(<String, dynamic>{
      'bytes': _sampleDocx(),
      'edits': {2: 'خانهٔ تازه'},
    });
    final after = parseDocxBlocks({'bytes': edited});
    expect((after[2]['rows'] as List).first, ['خانهٔ تازه', 'خانه ۲']);
  });

  test('تغییر تیتر، گلوله و تراز DOCX ذخیره می‌شود', () {
    final edited = patchDocx(<String, dynamic>{
      'bytes': _sampleDocx(),
      'styles': {
        0: {'level': 0, 'bullet': false, 'align': 'start'},
        1: {'level': 2, 'bullet': true, 'align': 'center'},
      },
    });
    final blocks = parseDocxBlocks({'bytes': edited});
    expect(blocks[0]['level'], 0);
    expect(blocks[1]['level'], 2);
    expect(blocks[1]['bullet'], true);
    expect(blocks[1]['align'], 'center');
    expect(blocks[1]['text'], 'قسمت اول قسمت دوم');
  });

  test('حذف، افزودن و بند پایان DOCX درست اعمال می‌شود', () {
    final edited = patchDocx(<String, dynamic>{
      'bytes': _sampleDocx(),
      'deletes': [1],
      'inserts': {
        0: ['بند تازهٔ اول', 'بند تازهٔ دوم'],
      },
      'append': ['بند پایان'],
    });
    final blocks = parseDocxBlocks({'bytes': edited});
    final texts = blocks
        .map((b) => b['type'] == 'table' ? '[table]' : b['text'])
        .toList();
    expect(texts, [
      'عنوان سند',
      'بند تازهٔ اول',
      'بند تازهٔ دوم',
      '[table]',
      'بند آخر',
      'بند پایان',
    ]);
  });

  test('حذف ردیف XLSX ردیف‌های پایین را بالا می‌آورد', () {
    final result = deleteXlsxRow(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'row': 0,
    });
    expect(result['ok'], true);
    final rows = (parseXlsxTables({
      'bytes': result['bytes'],
      'maxRows': 50,
      'maxColumns': 10,
    }).first['rows'] as List)
        .cast<List<String>>();
    expect(rows, [
      ['جمع کل', '250000.5'],
    ]);
  });

  test('حذف ردیف در برگهٔ دارای فرمول انجام نمی‌شود', () {
    final formula = _zip({
      'xl/worksheets/sheet1.xml': '<worksheet><sheetData>'
          '<row r="1"><c r="A1"><f>1+1</f><v>2</v></c></row>'
          '</sheetData></worksheet>',
    });
    final result = deleteXlsxRow(<String, dynamic>{
      'bytes': formula,
      'sheet': 0,
      'row': 0,
    });
    expect(result['ok'], false);
  });

  test('بولد، رنگ و اندازهٔ متن DOCX ذخیره می‌شود', () {
    final edited = patchDocx(<String, dynamic>{
      'bytes': _sampleDocx(),
      'styles': {
        1: {'bold': true, 'color': 'c0392b', 'size': 16},
      },
    });
    final blocks = parseDocxBlocks({'bytes': edited});
    expect(blocks[1]['bold'], true);
    expect(blocks[1]['color'], 'C0392B');
    expect(blocks[1]['size'], 16);
    expect(blocks[1]['text'], 'قسمت اول قسمت دوم');
    expect(blocks[0]['bold'], false);
  });

  test('درج جدول و شکست صفحه در DOCX کار می‌کند', () {
    final edited = patchDocx(<String, dynamic>{
      'bytes': _sampleDocx(),
      'inserts': {
        1: [
          {'type': 'table', 'rows': 2, 'columns': 2},
          {'type': 'break'},
        ],
      },
    });
    final blocks = parseDocxBlocks({'bytes': edited});
    final tables = blocks.where((b) => b['type'] == 'table').toList();
    expect(tables.length, 2);
    expect((tables.first['rows'] as List).length, 2);
    expect((tables.first['rows'] as List).first, ['', '']);
  });

  test('جهت و اندازهٔ کاغذ DOCX تنظیم می‌شود', () {
    final edited = patchDocx(<String, dynamic>{
      'bytes': _sampleDocx(),
      'page': {'orient': 'landscape', 'size': 'A4'},
    });
    final archive = ZipDecoder().decodeBytes(edited);
    final xml = utf8.decode(
      archive.files.firstWhere((f) => f.name == 'word/document.xml').content,
    );
    expect(xml, contains('w:orient="landscape"'));
    expect(xml, contains('w:w="16838"'));
  });

  test('قالب خانهٔ XLSX ذخیره و خوانده می‌شود', () {
    final styled = patchXlsxCell(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'row': 1,
      'column': 1,
      'styleOnly': true,
      'style': {
        'bold': true,
        'color': 'C0392B',
        'fill': 'FFF2CC',
        'align': 'center',
        'percent': true,
      },
    });
    final style = readXlsxCellStyle({
      'bytes': styled,
      'sheet': 0,
      'row': 1,
      'column': 1,
    });
    expect(style['bold'], true);
    expect(style['color'], 'C0392B');
    expect(style['fill'], 'FFF2CC');
    expect(style['align'], 'center');
    expect(style['percent'], true);
    expect(_rowsOf(styled)[1], ['جمع کل', '250000.5']);
  });

  test('فرمول جمع در XLSX نوشته و حساب می‌شود', () {
    final edited = patchXlsxCell(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'row': 3,
      'column': 0,
      'value': '=SUM(B1:B2)',
    });
    final rows = _rowsOf(edited);
    expect(rows.last[0], '${1404 + 250000.5}');
    final archive = ZipDecoder().decodeBytes(edited);
    final xml = utf8.decode(
      archive.files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );
    expect(xml, contains('<f>SUM(B1:B2)</f>'));
  });

  test('درج ردیف، درج و حذف ستون در XLSX کار می‌کند', () {
    final inserted = insertXlsxRow(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'row': 0,
    });
    expect(inserted['ok'], true);
    expect(_rowsOf(inserted['bytes'] as List<int>), [
      <String>[],
      ['فاکتور', '1404'],
      ['جمع کل', '250000.5'],
    ]);

    final colIn = insertXlsxColumn(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'column': 1,
    });
    expect(colIn['ok'], true);
    expect(_rowsOf(colIn['bytes'] as List<int>)[0], ['فاکتور', '', '1404']);

    final colOut = deleteXlsxColumn(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'column': 0,
    });
    expect(colOut['ok'], true);
    expect(_rowsOf(colOut['bytes'] as List<int>)[0], ['1404']);
  });

  test('برگهٔ تازه، ادغام خانه و ثابت کردن سرستون XLSX کار می‌کند', () {
    final added = addXlsxSheet(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'name': 'خرید',
    });
    expect(added['ok'], true);
    final sheets = parseXlsxTables({
      'bytes': added['bytes'],
      'maxRows': 50,
      'maxColumns': 10,
    });
    expect(sheets.length, 2);
    expect(sheets[1]['name'], 'خرید');

    final merged = mergeXlsxCells(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'range': 'A1:B1',
    });
    expect(merged['ok'], true);
    final overlap = mergeXlsxCells(<String, dynamic>{
      'bytes': merged['bytes'],
      'sheet': 0,
      'range': 'B1:B2',
    });
    expect(overlap['ok'], false);

    final view = setXlsxSheetView(<String, dynamic>{
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'freezeTop': true,
      'rtl': true,
    });
    expect(view['ok'], true);
    final archive = ZipDecoder().decodeBytes(view['bytes'] as List<int>);
    final xml = utf8.decode(
      archive.files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );
    expect(xml, contains('state="frozen"'));
    expect(xml, contains('rightToLeft="1"'));
  });

  test('فایل Word خالی ساخته می‌شود و بند خالی‌اش قابل ویرایش است', () {
    final blank = createBlankDocx(DateTime.utc(2026, 1, 1));
    final blocks = parseDocxBlocks({'bytes': blank});
    expect(blocks.length, 1);
    expect(blocks.first['type'], 'p');
    expect(blocks.first['text'], '');
    final edited = patchDocx(<String, dynamic>{
      'bytes': blank,
      'edits': {0: 'متن تازه'},
    });
    final after = parseDocxBlocks({'bytes': edited});
    expect(after.first['text'], 'متن تازه');
  });

  test('فایل Excel خالی ساخته می‌شود و ویرایش در آن کار می‌کند', () {
    final blank = createBlankXlsx(DateTime.utc(2026, 1, 1));
    final sheets = parseXlsxTables({
      'bytes': blank,
      'maxRows': 20,
      'maxColumns': 10,
    });
    expect(sheets.length, 1);
    expect(sheets.first['rows'], isEmpty);
    final edited = patchXlsxCell(<String, dynamic>{
      'bytes': blank,
      'sheet': 0,
      'row': 0,
      'column': 0,
      'value': 'سلام',
    });
    expect(_rowsOf(edited).first.first, 'سلام');
    final added = addXlsxSheet(<String, dynamic>{
      'bytes': blank,
      'name': 'دوم',
    });
    expect(added['ok'], true);
    final after = parseXlsxTables({
      'bytes': added['bytes'],
      'maxRows': 20,
      'maxColumns': 10,
    });
    expect(after.length, 2);
  });

  test('قفل برگه و فایل کاری نوشته و خوانده می‌شود', () {
    final locked = setXlsxSheetProtection({
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'protect': true,
    });
    expect(locked['ok'], true);
    var state = readXlsxProtection({'bytes': locked['bytes'], 'sheet': 0});
    expect(state['sheet'], true);
    expect(state['workbook'], false);

    final wbLocked = setXlsxWorkbookProtection({
      'bytes': locked['bytes'],
      'protect': true,
    });
    expect(wbLocked['ok'], true);
    final archive = ZipDecoder().decodeBytes(wbLocked['bytes'] as List<int>);
    final wbXml = utf8.decode(
      archive.files
          .firstWhere((f) => f.name == 'xl/workbook.xml')
          .content,
    );
    expect(wbXml.indexOf('<workbookProtection'), lessThan(wbXml.indexOf('<sheets>')));
    state = readXlsxProtection({'bytes': wbLocked['bytes'], 'sheet': 0});
    expect(state['sheet'], true);
    expect(state['workbook'], true);

    final sheetOpen = setXlsxSheetProtection({
      'bytes': wbLocked['bytes'],
      'sheet': 0,
      'protect': false,
    });
    final wbOpen = setXlsxWorkbookProtection({
      'bytes': sheetOpen['bytes'],
      'protect': false,
    });
    state = readXlsxProtection({'bytes': wbOpen['bytes'], 'sheet': 0});
    expect(state['sheet'], false);
    expect(state['workbook'], false);
  });

  test('ثابت‌کردن ردیف و ستون در برگه ذخیره و خوانده می‌شود', () {
    final colOnly = setXlsxSheetView({
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'freezeColumn': true,
      'freezeTop': false,
      'rtl': false,
    });
    var view = readXlsxSheetView({'bytes': colOnly['bytes'], 'sheet': 0});
    expect(view['freezeColumn'], true);
    expect(view['freezeTop'], false);

    final both = setXlsxSheetView({
      'bytes': colOnly['bytes'],
      'sheet': 0,
      'freezeColumn': true,
      'freezeTop': true,
    });
    view = readXlsxSheetView({'bytes': both['bytes'], 'sheet': 0});
    expect(view['freezeColumn'], true);
    expect(view['freezeTop'], true);
    final archive = ZipDecoder().decodeBytes(both['bytes'] as List<int>);
    final xml = utf8.decode(
      archive.files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );
    expect(xml, contains('topLeftCell="B2"'));

    final none = setXlsxSheetView({
      'bytes': both['bytes'],
      'sheet': 0,
      'freezeColumn': false,
      'freezeTop': false,
    });
    view = readXlsxSheetView({'bytes': none['bytes'], 'sheet': 0});
    expect(view['freezeColumn'], false);
    expect(view['freezeTop'], false);
  });

  test('ثابت‌کردن چند ردیف و ستون در برگه ذخیره و خوانده می‌شود', () {
    final frozen = setXlsxSheetView({
      'bytes': _sampleXlsx(),
      'sheet': 0,
      'freezeRows': 2,
      'freezeColumns': 3,
    });
    expect(frozen['ok'], true);
    var view = readXlsxSheetView({'bytes': frozen['bytes'], 'sheet': 0});
    expect(view['freezeRows'], 2);
    expect(view['freezeColumns'], 3);
    expect(view['freezeTop'], true);
    expect(view['freezeColumn'], true);
    final archive = ZipDecoder().decodeBytes(frozen['bytes'] as List<int>);
    final xml = utf8.decode(
      archive.files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );
    expect(xml, contains('xSplit="3"'));
    expect(xml, contains('ySplit="2"'));
    expect(xml, contains('topLeftCell="D3"'));
    expect(xml, contains('activePane="bottomRight"'));

    final rowsOnly = setXlsxSheetView({
      'bytes': frozen['bytes'],
      'sheet': 0,
      'freezeRows': 2,
      'freezeColumns': 0,
    });
    view = readXlsxSheetView({'bytes': rowsOnly['bytes'], 'sheet': 0});
    expect(view['freezeRows'], 2);
    expect(view['freezeColumns'], 0);
    expect(view['freezeColumn'], false);
    final rowsXml = utf8.decode(
      ZipDecoder()
          .decodeBytes(rowsOnly['bytes'] as List<int>)
          .files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );
    expect(rowsXml, contains('ySplit="2"'));
    expect(rowsXml, isNot(contains('xSplit=')));
    expect(rowsXml, contains('topLeftCell="A3"'));

    final colsOnly = setXlsxSheetView({
      'bytes': rowsOnly['bytes'],
      'sheet': 0,
      'freezeRows': 0,
      'freezeColumns': 2,
    });
    view = readXlsxSheetView({'bytes': colsOnly['bytes'], 'sheet': 0});
    expect(view['freezeRows'], 0);
    expect(view['freezeColumns'], 2);
    final colsXml = utf8.decode(
      ZipDecoder()
          .decodeBytes(colsOnly['bytes'] as List<int>)
          .files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );
    expect(colsXml, contains('xSplit="2"'));
    expect(colsXml, contains('topLeftCell="C1"'));
    expect(colsXml, contains('activePane="topRight"'));

    // عوض کردن فقط راست‌چین، ردیف/ستون‌های ثابت‌شده را دست نمی‌زند.
    final rtlOnly = setXlsxSheetView({
      'bytes': colsOnly['bytes'],
      'sheet': 0,
      'rtl': true,
    });
    view = readXlsxSheetView({'bytes': rtlOnly['bytes'], 'sheet': 0});
    expect(view['freezeRows'], 0);
    expect(view['freezeColumns'], 2);
    expect(view['rtl'], true);
  });

  test('آمار فایل کاری شمارش می‌شود', () {
    final stats = xlsxWorkbookStats({'bytes': _sampleXlsx()});
    expect(stats['ok'], true);
    expect(stats['sheets'], 1);
    expect(stats['rows'], 2);
    expect(stats['cells'], 4);
    expect(stats['formulas'], 0);
  });

  test('ردیف‌های تکراری XLSX پاک می‌شوند و ردیف اول هر مقدار می‌ماند', () {
    var bytes = _sampleXlsx();
    List<int> put(int row, int column, String value) => patchXlsxCell({
          'bytes': bytes,
          'sheet': 0,
          'row': row,
          'column': column,
          'value': value,
        });
    bytes = put(2, 0, 'جمع کل');
    bytes = put(2, 1, '250000.5');
    bytes = put(3, 0, 'سیب');
    bytes = put(3, 1, '10');
    bytes = put(4, 0, 'جمع کل');
    bytes = put(4, 1, '250000.5');

    final result = removeXlsxDuplicateRows({
      'bytes': bytes,
      'sheet': 0,
      'hasHeader': true,
    });
    expect(result['ok'], true);
    expect(result['removed'], 2);
    final rows = _rowsOf((result['bytes'] as List).cast<int>());
    expect(rows.length, 3);
    expect(rows[0][0], 'فاکتور');
    expect(rows[1], ['جمع کل', '250000.5']);
    expect(rows[2][0], 'سیب');

    final withoutHeader = removeXlsxDuplicateRows({
      'bytes': bytes,
      'sheet': 0,
      'hasHeader': false,
    });
    expect(withoutHeader['removed'], 2);
  });

  test('متن یک ستون XLSX با جداکننده به چند ستون باز می‌شود', () {
    var bytes = _sampleXlsx();
    bytes = patchXlsxCell({
      'bytes': bytes,
      'sheet': 0,
      'row': 2,
      'column': 0,
      'value': 'تهران,شمال,5',
    });
    final result = splitXlsxColumnText({
      'bytes': bytes,
      'sheet': 0,
      'column': 0,
      'delimiter': ',',
      'hasHeader': true,
    });
    expect(result['ok'], true);
    expect(result['split'], 1);
    final rows = _rowsOf((result['bytes'] as List).cast<int>());
    expect(rows[0][0], 'فاکتور');
    expect(rows[2], ['تهران', 'شمال', '5']);
  });

  test('a value typed in B5 of an empty sheet stays in B5', () {
    final blank = createBlankXlsx();
    final patched = patchXlsxCell(<String, dynamic>{
      'bytes': blank,
      'sheet': 0,
      'row': 4,
      'column': 1,
      'value': 'hello',
    });
    final sheets = parseXlsxTables(<String, dynamic>{'bytes': patched});
    expect(sheets.first['name'], 'Sheet1');
    final rows = (sheets.first['rows'] as List).cast<List<String>>();
    expect(rows.length, 5);
    expect(rows[0], isEmpty);
    expect(rows[4][1], 'hello');
    expect(rows[4][0], '');
  });
}
