import 'dart:typed_data';

import 'selection.dart';

/// Excel's legacy 16-bit password hash (sheet and workbook protection),
/// as upper-case hex like `CC1A`.
String legacyPasswordHash(String password) {
  if (password.isEmpty) return '';
  var hash = 0;
  final chars = password.codeUnits;
  for (var i = chars.length - 1; i >= 0; i--) {
    hash ^= chars[i];
    hash = ((hash >> 14) & 0x01) | ((hash << 1) & 0x7fff);
  }
  hash ^= chars.length;
  hash ^= 0xCE4B;
  return hash.toRadixString(16).toUpperCase().padLeft(4, '0');
}

/// One AutoFilter column condition.
class FilterSpec {
  FilterSpec({this.values, this.blanks = false, List<(String, String)>? custom, this.and = false, this.top}) : custom = custom ?? [];

  /// Shown values (a checklist); null = no value filter.
  List<String>? values;

  /// Blank cells are shown (with [values]).
  bool blanks;

  /// Custom conditions: (operator, value); operators like Excel's XML:
  /// equal, notEqual, greaterThan, greaterThanOrEqual, lessThan,
  /// lessThanOrEqual. Text wildcards (*abc*) express contains / begins.
  List<(String, String)> custom;

  /// Both custom conditions must hold (else either).
  bool and;

  /// Top/bottom N: (top, percent, value).
  (bool, bool, double)? top;

  bool get isActive => values != null || custom.isNotEmpty || top != null;

  FilterSpec clone() => FilterSpec(
        values: values == null ? null : List.of(values!),
        blanks: blanks,
        custom: List.of(custom),
        and: and,
        top: top,
      );
}

/// The sheet's AutoFilter: its range (header row first) and conditions by
/// column offset inside the range.
class AutoFilterModel {
  AutoFilterModel(this.range, [Map<int, FilterSpec>? columns]) : columns = columns ?? {};

  CellRange range;
  final Map<int, FilterSpec> columns;

  bool get hasConditions => columns.values.any((c) => c.isActive);

  AutoFilterModel clone() => AutoFilterModel(range, {for (final e in columns.entries) e.key: e.value.clone()});
}

/// A conditional formatting rule.
class CfRule {
  CfRule({
    required this.ranges,
    required this.type,
    this.operator,
    List<String>? formulas,
    this.dxfId,
    this.priority = 1,
    this.text,
    this.rank,
    this.percent = false,
    this.bottom = false,
    this.aboveAverage,
    List<String>? colors,
    List<(String, String?)>? cfvos,
    this.stopIfTrue = false,
    this.raw,
  })  : formulas = formulas ?? [],
        colors = colors ?? [],
        cfvos = cfvos ?? [];

  List<CellRange> ranges;

  /// cellIs, containsText, notContainsText, beginsWith, endsWith,
  /// duplicateValues, uniqueValues, top10, aboveAverage, expression,
  /// colorScale, dataBar, containsBlanks, ... (others kept as [raw]).
  String type;
  String? operator;
  List<String> formulas;
  int? dxfId;
  int priority;
  String? text;
  int? rank;
  bool percent;
  bool bottom;
  bool? aboveAverage;

  /// Color scale stops or the data bar color (hex).
  List<String> colors;
  List<(String, String?)> cfvos;
  bool stopIfTrue;

  /// The original `<cfRule>` XML for rule types the app does not model
  /// (icon sets, time periods); written back unchanged.
  String? raw;

  CfRule clone() => CfRule(
        ranges: List.of(ranges),
        type: type,
        operator: operator,
        formulas: List.of(formulas),
        dxfId: dxfId,
        priority: priority,
        text: text,
        rank: rank,
        percent: percent,
        bottom: bottom,
        aboveAverage: aboveAverage,
        colors: List.of(colors),
        cfvos: List.of(cfvos),
        stopIfTrue: stopIfTrue,
        raw: raw,
      );
}

/// A data validation rule.
class DvRule {
  DvRule({
    required this.ranges,
    this.type = 'list',
    this.operator,
    this.formula1 = '',
    this.formula2 = '',
    this.allowBlank = true,
    this.inCellDropdown = true,
    this.showInput = true,
    this.showError = true,
    this.errorStyle = 'stop',
    this.errorTitle = '',
    this.error = '',
    this.promptTitle = '',
    this.prompt = '',
  });

  List<CellRange> ranges;

  /// any, whole, decimal, list, date, time, textLength, custom.
  String type;

  /// between, notBetween, equal, notEqual, greaterThan, lessThan,
  /// greaterThanOrEqual, lessThanOrEqual (null = between).
  String? operator;
  String formula1;
  String formula2;
  bool allowBlank;
  bool inCellDropdown;
  bool showInput;
  bool showError;

  /// stop, warning, information.
  String errorStyle;
  String errorTitle;
  String error;
  String promptTitle;
  String prompt;

  bool covers(int row, int column) => ranges.any((r) => r.contains(row, column));

  DvRule clone() => DvRule(
        ranges: List.of(ranges),
        type: type,
        operator: operator,
        formula1: formula1,
        formula2: formula2,
        allowBlank: allowBlank,
        inCellDropdown: inCellDropdown,
        showInput: showInput,
        showError: showError,
        errorStyle: errorStyle,
        errorTitle: errorTitle,
        error: error,
        promptTitle: promptTitle,
        prompt: prompt,
      );
}

/// A cell note (legacy comment).
class NoteModel {
  NoteModel(this.author, this.text);

  String author;
  String text;

  NoteModel clone() => NoteModel(author, text);
}

/// Where a drawing object sits: two cells and offsets in EMU.
class Anchor {
  Anchor(this.fromCol, this.fromRow, this.toCol, this.toRow,
      {this.fromColOff = 0, this.fromRowOff = 0, this.toColOff = 0, this.toRowOff = 0});

  int fromCol;
  int fromRow;
  int toCol;
  int toRow;
  int fromColOff;
  int fromRowOff;
  int toColOff;
  int toRowOff;

  Anchor clone() => Anchor(fromCol, fromRow, toCol, toRow,
      fromColOff: fromColOff, fromRowOff: fromRowOff, toColOff: toColOff, toRowOff: toRowOff);
}

/// A floating object on a sheet: chart, text box, picture, or an object
/// the app keeps as it found it ([kind] `raw`).
class SheetObject {
  SheetObject({
    required this.kind,
    required this.anchor,
    this.chartType = 'column',
    this.title = '',
    this.dataRange = '',
    this.dataSheet = '',
    this.seriesInRows = false,
    this.text = '',
    this.image,
    this.imageExt = 'png',
    this.rawXml,
    Map<String, (String, String)>? rawRels,
    this.name = '',
    this.foreignChart = false,
    List<List<String>>? seriesRefs,
    this.grouping = 'standard',
    this.markers = false,
    this.legendPos = '',
    this.dataLabels = false,
    this.xTitle = '',
    this.yTitle = '',
    this.colorStyle = 0,
  })  : rawRels = rawRels ?? {},
        seriesRefs = seriesRefs ?? [];

  /// Chart subtype: standard (clustered), stacked or percentStacked.
  String grouping;

  /// Line chart markers.
  bool markers;

  /// Legend position: r, b, t, l, none; empty = Excel's default.
  String legendPos;

  /// Data labels with values.
  bool dataLabels;

  /// Category (horizontal) and value (vertical) axis titles.
  String xTitle;
  String yTitle;

  /// Chart color style: index into the chart palettes (0 = Office colors).
  int colorStyle;

  /// Chart series as [name ref, category ref, value ref] (sheet-qualified
  /// A1 references, any may be empty). A name in double quotes is a typed
  /// name instead of a reference.
  List<List<String>> seriesRefs;

  /// chart, textbox, picture, raw.
  String kind;
  Anchor anchor;

  /// column, bar, line, pie, doughnut, area, scatter.
  String chartType;
  String title;

  /// A1-style range of the chart data (first row/column = labels).
  String dataRange;

  /// Sheet the data range is on.
  String dataSheet;
  bool seriesInRows;

  /// Text box text.
  String text;

  /// Picture bytes and extension.
  Uint8List? image;
  String imageExt;

  /// Inner XML of a kept object (between the anchor's `<xdr:to>` and
  /// `<xdr:clientData/>`), and its relationships: rId → (type, target).
  String? rawXml;
  final Map<String, (String, String)> rawRels;
  String name;

  /// A chart read from the file: drawn from its data, written back as it was.
  bool foreignChart;

  SheetObject clone() => SheetObject(
        kind: kind,
        anchor: anchor.clone(),
        chartType: chartType,
        title: title,
        dataRange: dataRange,
        dataSheet: dataSheet,
        seriesInRows: seriesInRows,
        text: text,
        image: image,
        imageExt: imageExt,
        rawXml: rawXml,
        rawRels: Map.of(rawRels),
        name: name,
        foreignChart: foreignChart,
        seriesRefs: [for (final s in seriesRefs) List.of(s)],
        grouping: grouping,
        markers: markers,
        legendPos: legendPos,
        dataLabels: dataLabels,
        xTitle: xTitle,
        yTitle: yTitle,
        colorStyle: colorStyle,
      );
}

/// Sheet protection: on/off, password hash and the allowed actions as the
/// original attributes (formatCells="0", ...).
class SheetProtectionModel {
  SheetProtectionModel({this.on = false, this.hash = '', Map<String, String>? options}) : options = options ?? {};

  bool on;
  String hash;
  final Map<String, String> options;

  SheetProtectionModel clone() => SheetProtectionModel(on: on, hash: hash, options: Map.of(options));
}

/// A defined name of the workbook.
class DefinedNameModel {
  DefinedNameModel(this.name, this.value, {this.localSheet, this.hidden = false, this.comment = ''});

  String name;

  /// The formula text without `=`, e.g. `Sheet1!$A$1:$B$5`.
  String value;

  /// Index of the sheet the name is local to, or null for the workbook.
  int? localSheet;
  bool hidden;
  String comment;

  DefinedNameModel clone() => DefinedNameModel(name, value, localSheet: localSheet, hidden: hidden, comment: comment);
}

/// One column of an Excel table.
class TableColumnModel {
  TableColumnModel(this.name, {this.totalsRowFunction, this.totalsRowLabel, this.extraAttrs = '', this.inner = ''});

  String name;

  /// sum, average, count, countNums, max, min, stdDev, var, custom, or null.
  String? totalsRowFunction;
  String? totalsRowLabel;

  /// Attributes the app does not model (dataDxfId, ...), kept as read.
  String extraAttrs;

  /// Child elements kept as read (calculatedColumnFormula, ...).
  String inner;

  TableColumnModel clone() => TableColumnModel(name,
      totalsRowFunction: totalsRowFunction, totalsRowLabel: totalsRowLabel, extraAttrs: extraAttrs, inner: inner);
}

/// An Excel table (ListObject): `xl/tables/tableN.xml`.
class TableModel {
  TableModel({
    required this.name,
    required this.ref,
    required this.columns,
    this.id = 0,
    String? displayName,
    this.headerRowCount = 1,
    this.totalsRowCount = 0,
    this.styleName = 'TableStyleMedium2',
    this.showFirstColumn = false,
    this.showLastColumn = false,
    this.showRowStripes = true,
    this.showColumnStripes = false,
    this.path = '',
    this.extraAttrs = '',
    this.rawAutoFilter = '',
    this.rawSortState = '',
    this.rawTail = '',
  }) : displayName = displayName ?? name;

  int id;
  String name;
  String displayName;
  CellRange ref;
  List<TableColumnModel> columns;
  int headerRowCount;
  int totalsRowCount;

  /// TableStyleMedium2 etc.; empty = no style.
  String styleName;
  bool showFirstColumn;
  bool showLastColumn;
  bool showRowStripes;
  bool showColumnStripes;

  /// Part path when read from the file.
  String path;

  /// Root attributes not modeled (tableType, dxf ids, ...).
  String extraAttrs;

  /// The original `<autoFilter>` (kept while its range is unchanged), the
  /// original `<sortState>` and elements after `<tableStyleInfo>`.
  String rawAutoFilter;
  String rawSortState;
  String rawTail;

  bool get hasHeader => headerRowCount > 0;
  bool get hasTotals => totalsRowCount > 0;

  /// Rows holding data (without header and totals).
  CellRange get dataRange => CellRange(ref.top + headerRowCount, ref.left, ref.bottom - totalsRowCount, ref.right);

  /// The AutoFilter range: header and data, without the totals row.
  CellRange get filterRange => CellRange(ref.top, ref.left, ref.bottom - totalsRowCount, ref.right);

  TableModel clone() => TableModel(
        name: name,
        ref: ref,
        columns: [for (final c in columns) c.clone()],
        id: id,
        displayName: displayName,
        headerRowCount: headerRowCount,
        totalsRowCount: totalsRowCount,
        styleName: styleName,
        showFirstColumn: showFirstColumn,
        showLastColumn: showLastColumn,
        showRowStripes: showRowStripes,
        showColumnStripes: showColumnStripes,
        path: path,
        extraAttrs: extraAttrs,
        rawAutoFilter: rawAutoFilter,
        rawSortState: rawSortState,
        rawTail: rawTail,
      );
}
