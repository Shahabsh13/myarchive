import 'package:flutter_test/flutter_test.dart';
import 'package:myarchive/services/formula_engine.dart';

class Ctx extends FormulaContext {
  final Map<String, Map<String, String>> sheets = {
    '': {'A1':'1','A2':'2','A3':'3','B1':'x','B2':'y','B3':'z','C1':'10','C2':'','C3':'apple','D1':'TRUE'},
    'Data': {'A1':'k1','B1':'100','A2':'k2','B2':'200'},
  };
  @override
  Object? cellValue(String? sheet, int row, int column) {
    final s = sheets[sheet ?? ''];
    if (s == null) return FormulaError.ref;
    return parseCellValue(s[cellName(row, column)]);
  }
  @override
  int usedRowCount(String? sheet) => 3;
}


void main() {
  final c = Ctx();
  final cases = {
    '=SUM(A1:A3)': '6', '=A1+A2*A3': '7', '=-2^2': '4', '=2^3^2':'64', '=10/4':'2.5', '=1/0':'#DIV/0!',
    '=AVERAGE(A1:A3)':'2', '=COUNT(A1:C3)':'4', '=COUNTA(A1:C3)':'8', '=MIN(A1:A3,0.5)':'0.5', '=MAX(A:A)':'3',
    '=IF(A1>0,"pos","neg")':'pos', '=IFERROR(1/0,"e")':'e', '=AND(A1=1,A2=2)':'TRUE', '=OR(FALSE,0)':'FALSE', '=NOT(D1)':'FALSE',
    '=VLOOKUP(2,A1:B3,2,FALSE)':'y', '=VLOOKUP("k2",Data!A1:B2,2,FALSE)':'200', "=Data!B1+'Data'!B2":'300',
    '=HLOOKUP(2,A1:C2,2,0)':'#N/A', '=INDEX(A1:B3,3,2)':'z', '=MATCH("y",B1:B3,0)':'2', '=XLOOKUP("z",B1:B3,A1:A3)':'3', '=XLOOKUP("q",B1:B3,A1:A3,"none")':'none',
    '=LEFT("hello",2)&RIGHT("hello",2)&MID("hello",2,3)':'heloell', '=TEXT(1234.5,"#,##0.00")':'1,234.50', '=TEXT(0.256,"0.0%")':'25.6%',
    '=ROUND(2.675,2)':'2.68', '=ROUNDUP(2.121,1)':'2.2', '=ROUNDDOWN(-2.19,1)':'-2.1', '=COUNTIF(A1:A3,">1")':'2', '=SUMIF(A1:A3,">1",C1:C3)':'0',
    '=SUMIFS(A1:A3,A1:A3,">=2",B1:B3,"<>z")':'2', '=COUNTIFS(A1:A3,">0",B1:B3,"?")':'3', '=AVERAGEIF(A1:A3,"<3")':'1.5', '=IFS(A1>5,"a",A1>0,"b")':'b',
    '=SUMPRODUCT(A1:A3,A1:A3)':'14', '=SUMPRODUCT((A1:A3>1)*A1:A3)':'5', '=CONCATENATE(B1,"-",B2)':'x-y', '=LEN(C3)':'5', '=UPPER(C3)':'APPLE',
    '=MOD(-3,2)':'1', '=SQRT(-1)':'#NUM!', '=FOO(1)':'unsupported', '=SUM(':'#NAME?', '=B1+1':'#VALUE!', '=C2+1':'1', '=C2':'0', '=0.1+0.2':'0.3',
    '=1/3':'0.333333333333333', '=A1&""':'1', '=DATE(2024,1,1)':'45292', '=YEAR(45292)':'2024', '=_xlfn.XLOOKUP(1,A1:A3,B1:B3)':'x', '=MEDIAN(A1:A3,10)':'2.5',
    '=A1=1':'TRUE', '="a"<"B"':'TRUE', '=50%':'0.5', '=PRODUCT(A1:A3)':'6', '=TRIM("  a   b ")':'a b', '=SUBSTITUTE("aaa","a","b",2)':'aba',
  };

  test('formula engine evaluates Excel formulas', () {
    cases.forEach((f, expected) {
      String got;
      try {
        got = formatFormulaValue(evaluateFormula(f, c));
      } on UnsupportedFormulaException {
        got = 'unsupported';
      }
      expect(got, expected, reason: f);
    });
  });

  test('shiftFormula moves relative references only', () {
    expect(shiftFormula('=SUM(A1:\$B\$2)+Data!C3+A:A', 1, 1),
        '=SUM(B2:\$B\$2)+Data!D4+B:B');
    expect(shiftFormula('=A1', -1, 0), '=#REF!');
  });

  test('dependencies and autocomplete', () {
    final deps = formulaDependencies('=SUM(A1:B2)+Data!C3');
    expect(deps.ranges.length, 2);
    expect(deps.ranges[1].sheet, 'Data');
    expect(functionPrefixAt('=SUM(A1)+vlo'), 'VLO');
    expect(functionPrefixAt('=A1'), isNull);
    expect(suggestFunctions('VLO'), contains('VLOOKUP'));
  });
}
