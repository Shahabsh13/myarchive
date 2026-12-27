import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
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

String _sheetXml(List<int> bytes) => utf8.decode(
      ZipDecoder()
          .decodeBytes(bytes)
          .files
          .firstWhere((f) => f.name == 'xl/worksheets/sheet1.xml')
          .content,
    );

List<int> _sample() => _zip({
      'xl/workbook.xml':
          '<workbook><sheets><sheet name="S" sheetId="1"/></sheets></workbook>',
      'xl/styles.xml': '<styleSheet><numFmts count="1"><numFmt numFmtId="164" '
          'formatCode="yyyy/mm/dd"/></numFmts><fonts><font><sz val="11"/></font>'
          '</fonts><fills><fill><patternFill patternType="none"/></fill></fills>'
          '<borders><border/></borders><cellXfs><xf numFmtId="0" fontId="0" '
          'fillId="0" borderId="0"/><xf numFmtId="164" fontId="0" fillId="0" '
          'borderId="0"><alignment vertical="center"/></xf></cellXfs></styleSheet>',
      'xl/worksheets/sheet1.xml': '<worksheet><sheetFormatPr defaultRowHeight="15"/>'
          '<cols><col min="1" max="2" width="20" customWidth="1"/>'
          '<col min="4" max="4" hidden="1" width="5"/></cols><sheetData>'
          '<row r="1" ht="30" customHeight="1"><c r="A1"><v>1</v></c>'
          '<c r="B1" s="1"><f t="shared" ref="B1:B3" si="0">A1*2</f><v>2</v></c></row>'
          '<row r="2" spans="1:2"/>'
          '<row r="3"><c r="A3"><v>3</v></c><c r="B3"><f t="shared" si="0"/>'
          '<v>6</v></c><c r="C3" t="e"><v>#DIV/0!</v></c></row>'
          '</sheetData><mergeCells count="1"><mergeCell ref="A5:C6"/></mergeCells>'
          '</worksheet>',
    });

void main() {
  test('reader returns widths, heights, merges and shared formulas', () {
    final sheet = parseXlsxTables({
      'bytes': _sample(),
      'maxRows': 100,
      'maxColumns': 30,
    }).first;
    expect(sheet['rows'], [
      ['1', '2'],
      <String>[],
      ['3', '6', '#DIV/0!'],
    ]);
    expect(sheet['colWidths'], {0: 20.0, 1: 20.0, 3: 0.0});
    expect(sheet['rowHeights'], {0: 30.0});
    expect(sheet['merges'], ['A5:C6']);
    expect(sheet['defaultRowHeight'], 15.0);
    expect((sheet['formulas'] as Map)['B3'], '=A3*2');
    expect((sheet['shared'] as Map)['B1'], 0);
    final style = (sheet['styles'] as Map)['B1'] as Map;
    expect(style['valign'], 'center');
    expect(style['formatCode'], 'yyyy/mm/dd');
  });

  test('patchXlsxCells applies values, cached results and styles at once', () {
    final patched = patchXlsxCells({
      'bytes': _sample(),
      'sheet': 0,
      'cells': [
        {'row': 0, 'column': 0, 'mode': 'value', 'value': '5'},
        {'row': 0, 'column': 1, 'mode': 'cached', 'cached': '10'},
        {'row': 3, 'column': 0, 'mode': 'value', 'value': '=A1+1', 'cached': '6'},
        {'row': 0, 'column': 0, 'mode': 'style', 'style': {'bold': true}},
      ],
    });
    final xml = _sheetXml(patched);
    expect(xml, contains('<v>5</v>'));
    expect(xml, contains('<f t="shared" ref="B1:B3" si="0">A1*2</f><v>10</v>'));
    expect(xml, contains('<c r="A4"><f>A1+1</f><v>6</v></c>'));
    expect(xml, contains('s="2" r="A1"'));
  });
}
