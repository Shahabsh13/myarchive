import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myarchive/core/text_normalizer.dart';
import 'package:myarchive/services/text_extraction_service.dart';
import 'package:myarchive/services/xlsx_reader.dart';

/// یک XLSX کوچک اما واقعی: متن مشترک، متن درون‌خطی و عدد.
List<int> _sampleXlsx() {
  const shared = '<sst><si><t>فاکتور خرید</t></si><si><t>جمع کل</t></si></sst>';
  const sheet = '<worksheet><sheetData>'
      '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1"><v>1404</v></c></row>'
      '<row r="2"><c r="A2" t="s"><v>1</v></c>'
      '<c r="B2"><v>250000.5</v></c></row>'
      '<row r="3"><c r="A3" t="inlineStr"><is><t>ردیف دستی</t></is></c></row>'
      '</sheetData></worksheet>';
  const workbook = '<workbook><sheets><sheet name="فروش"/></sheets></workbook>';

  final archive = Archive();
  void add(String name, String xml) {
    final data = utf8.encode(xml);
    archive.addFile(ArchiveFile(name, data.length, data));
  }

  add('xl/workbook.xml', workbook);
  add('xl/sharedStrings.xml', shared);
  add('xl/worksheets/sheet1.xml', sheet);

  return ZipEncoder().encode(archive);
}

void main() {
  final service = TextExtractionService();
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mizkar_extract_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('خوانندهٔ XLSX متن و عدد را در ستون درست می‌گذارد', () {
    final tables = parseXlsxTables({
      'bytes': _sampleXlsx(),
      'maxRows': 50,
      'maxColumns': 10,
    });

    expect(tables.length, 1);
    final rows = (tables.first['rows'] as List).cast<List<String>>();
    expect(tables.first['name'], 'فروش');
    expect(rows[0], ['فاکتور خرید', '1404']);
    expect(rows[1], ['جمع کل', '250000.5']);
    expect(rows[2], ['ردیف دستی']);
  });

  test('کدهای عددی HTML در سلول‌های اکسل به حرف فارسی تبدیل می‌شوند', () {
    const shared = '<sst><si><t>&#1580;&#1605;&#1593; &#1740;&#1575; &#1575;&#1587;&#1578;</t></si></sst>';
    const sheet = '<worksheet><sheetData>'
        '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1"><v>10</v></c>'
        '<c r="C1" t="inlineStr"><is><t>&#1587;&#1575;&#1610;&#1585;</t></is></c></row>'
        '</sheetData></worksheet>';
    const workbook = '<workbook><sheets><sheet name="فروش"/></sheets></workbook>';
    final archive = Archive();
    void add(String name, String xml) {
      final data = utf8.encode(xml);
      archive.addFile(ArchiveFile(name, data.length, data));
    }

    add('xl/workbook.xml', workbook);
    add('xl/sharedStrings.xml', shared);
    add('xl/worksheets/sheet1.xml', sheet);

    final tables = parseXlsxTables({
      'bytes': ZipEncoder().encode(archive),
      'maxRows': 50,
      'maxColumns': 10,
    });
    final rows = (tables.first['rows'] as List).cast<List<String>>();
    expect(rows.first, ['جمع یا است', '10', 'ساير']);
  });

  test('متن و عدد Excel استخراج می‌شود', () async {
    final file = File('${tempDir.path}/sample.xlsx')
      ..writeAsBytesSync(_sampleXlsx());

    final text = await service.extract(file.path, 'xlsx');

    expect(text, contains('فاکتور خرید'));
    expect(text, contains('جمع کل'));
    expect(text, contains('1404'));
    expect(text, contains('250000'));
  });

  test('متن Word از document.xml بیرون کشیده می‌شود', () async {
    const xml = '<w:document><w:body><w:p><w:r>'
        '<w:t>قرارداد سال ۱۴۰۴</w:t></w:r></w:p></w:body></w:document>';
    final data = utf8.encode(xml);

    final archive = Archive()
      ..addFile(ArchiveFile('word/document.xml', data.length, data));
    final zipped = ZipEncoder().encode(archive);
    expect(zipped, isNotNull);

    final file = File('${tempDir.path}/sample.docx')
      ..writeAsBytesSync(zipped);
    final text = await service.extract(file.path, 'docx');

    expect(text, contains('قرارداد'));
    expect(text, contains('۱۴۰۴'));
  });

  test('جستجوی عبارت فارسی با ك و رقم عربی یکی می‌شود', () {
    expect(normalizeFa('كتاب'), 'کتاب');
    expect(buildFtsQuery('كتاب ۱۴۰۴'), '"کتاب"* AND "1404"*');
  });
}
