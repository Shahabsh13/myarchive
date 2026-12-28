import 'dart:typed_data';

import 'sheet_features.dart';
import 'xml_util.dart';

/// EMU per pixel at 96 dpi.
const int kEmuPerPx = 9525;

const String _xdrNs = 'http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing';
const String _aNs = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const String _cNs = 'http://schemas.openxmlformats.org/drawingml/2006/chart';
const String relChart = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart';
const String relImage = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image';

/// Parsed drawing part of a sheet.
class ParsedDrawing {
  ParsedDrawing(this.rootAttrs, this.objects);
  final String rootAttrs;
  final List<SheetObject> objects;
}

int _int(String? s) => int.tryParse(s?.trim() ?? '') ?? 0;

(int, int, int, int) _marker(String xml) {
  int tag(String name) => _int(RegExp('<xdr:$name>([^<]*)</xdr:$name>').firstMatch(xml)?.group(1));
  return (tag('col'), tag('colOff'), tag('row'), tag('rowOff'));
}

/// Reads the anchors of a drawing part. [rels] are the drawing's
/// relationships (id → type, resolved part path); [readPart] returns a
/// part's text or bytes.
ParsedDrawing parseDrawing(
  String xml,
  Map<String, (String, String)> rels,
  String? Function(String path) readText,
  Uint8List? Function(String path) readBytes,
) {
  final root = RegExp(r'<xdr:wsDr\b([^>]*)>').firstMatch(xml)?.group(1) ?? '';
  final objects = <SheetObject>[];
  final anchorRe = RegExp(r'<xdr:(twoCellAnchor|oneCellAnchor|absoluteAnchor)\b([^>]*)>([\s\S]*?)</xdr:\1>');
  for (final m in anchorRe.allMatches(xml)) {
    final kind = m.group(1)!;
    final body = m.group(3)!;
    Anchor anchor;
    String inner;
    if (kind == 'twoCellAnchor') {
      final from = _marker(RegExp(r'<xdr:from>([\s\S]*?)</xdr:from>').firstMatch(body)?.group(1) ?? '');
      final to = _marker(RegExp(r'<xdr:to>([\s\S]*?)</xdr:to>').firstMatch(body)?.group(1) ?? '');
      anchor = Anchor(from.$1, from.$3, to.$1, to.$3,
          fromColOff: from.$2, fromRowOff: from.$4, toColOff: to.$2, toRowOff: to.$4);
      final toEnd = body.indexOf('</xdr:to>');
      final clientStart = body.lastIndexOf('<xdr:clientData');
      inner = body.substring(toEnd < 0 ? 0 : toEnd + 9, clientStart < 0 ? body.length : clientStart);
    } else {
      // One-cell and absolute anchors: approximate a two-cell anchor from
      // the extent (default cells 64 x 20 px) so the object can be shown.
      final from = _marker(RegExp(r'<xdr:from>([\s\S]*?)</xdr:from>').firstMatch(body)?.group(1) ?? '');
      final ext = RegExp(r'<xdr:ext\b([^>]*)/>').firstMatch(body)?.group(1) ?? '';
      final cx = _int(xmlAttr(ext, 'cx')) ~/ kEmuPerPx;
      final cy = _int(xmlAttr(ext, 'cy')) ~/ kEmuPerPx;
      anchor = Anchor(from.$1, from.$3, from.$1 + (cx / 64).ceil(), from.$3 + (cy / 20).ceil());
      final extEnd = RegExp(r'<xdr:ext\b[^>]*/>').firstMatch(body)?.end ?? 0;
      final fromEnd = body.indexOf('</xdr:from>');
      final start = kind == 'oneCellAnchor' ? (extEnd > 0 ? extEnd : (fromEnd < 0 ? 0 : fromEnd + 11)) : extEnd;
      final clientStart = body.lastIndexOf('<xdr:clientData');
      inner = body.substring(start, clientStart < 0 ? body.length : clientStart);
    }
    final usedRels = <String, (String, String)>{};
    for (final r in RegExp(r'r:(?:id|embed|link)="([^"]+)"').allMatches(inner)) {
      final rel = rels[r.group(1)!];
      if (rel != null) usedRels[r.group(1)!] = rel;
    }
    final name = xmlUnescape(RegExp(r'<xdr:cNvPr\b[^>]*\bname="([^"]*)"').firstMatch(inner)?.group(1) ?? '');
    final object = SheetObject(kind: 'raw', anchor: anchor, rawXml: inner, rawRels: usedRels, name: name);
    if (kind != 'twoCellAnchor') {
      object.name = '\u0000$kind|${m.group(2)}|${body.substring(0, body.indexOf(inner))}';
    }
    if (inner.contains('<xdr:graphicFrame') && inner.contains(_cNs)) {
      final id = RegExp(r'<c:chart\b[^>]*r:id="([^"]+)"').firstMatch(inner)?.group(1);
      final target = id == null ? null : rels[id]?.$2;
      final chartXml = target == null ? null : readText(target);
      if (chartXml != null) {
        object.kind = 'chart';
        object.foreignChart = true;
        _readChart(chartXml, object);
      }
    } else if (inner.contains('<xdr:pic')) {
      final id = RegExp(r'r:embed="([^"]+)"').firstMatch(inner)?.group(1);
      final target = id == null ? null : rels[id]?.$2;
      final bytes = target == null ? null : readBytes(target);
      if (bytes != null) {
        object.kind = 'picture';
        object.image = bytes;
        object.imageExt = target!.split('.').last.toLowerCase();
      }
    } else if (inner.contains('<xdr:sp') && inner.contains('<xdr:txBody')) {
      object.kind = 'textbox';
      final paragraphs = RegExp(r'<a:p\b[^>]*>([\s\S]*?)</a:p>|<a:p\s*/>').allMatches(inner).map((p) => xmlTextRuns(p.group(1) ?? '')).toList();
      object.text = paragraphs.join('\n');
    }
    objects.add(object);
  }
  return ParsedDrawing(root, objects);
}

void _readChart(String xml, SheetObject o) {
  final plot = RegExp(r'<c:plotArea>([\s\S]*?)</c:plotArea>').firstMatch(xml)?.group(1) ?? xml;
  final typeMatch = RegExp(r'<c:(bar|bar3D|line|line3D|pie|pie3D|doughnut|area|area3D|scatter|radar)Chart>').firstMatch(plot);
  final t = typeMatch?.group(1) ?? 'bar';
  if (t.startsWith('bar')) {
    o.chartType = RegExp(r'<c:barDir val="bar"').hasMatch(plot) ? 'bar' : 'column';
  } else if (t.startsWith('line') || t == 'radar') {
    o.chartType = 'line';
  } else if (t == 'doughnut') {
    o.chartType = 'doughnut';
  } else if (t.startsWith('pie')) {
    o.chartType = 'pie';
  } else if (t.startsWith('area')) {
    o.chartType = 'area';
  } else {
    o.chartType = 'scatter';
  }
  // The chart title is the <c:title> outside the plot area (axes have their own).
  final outside = xml.replaceFirst(RegExp(r'<c:plotArea>[\s\S]*?</c:plotArea>'), '');
  final title = RegExp(r'<c:title>([\s\S]*?)</c:title>').firstMatch(outside)?.group(1);
  o.title = title == null ? '' : xmlTextRuns(title);
  final grouping = RegExp(r'<c:grouping val="(\w+)"').firstMatch(plot)?.group(1) ?? 'standard';
  o.grouping = grouping == 'stacked' || grouping == 'percentStacked' ? grouping : 'standard';
  if (o.chartType == 'line') {
    o.markers = RegExp(r'<c:marker>\s*<c:symbol val="(?!none)').hasMatch(plot) ||
        (RegExp(r'<c:marker val="1"/>').hasMatch(plot) && !RegExp(r'<c:symbol val="none"').hasMatch(plot));
  }
  o.legendPos = RegExp(r'<c:legend>').hasMatch(xml) ? (RegExp(r'<c:legendPos val="(\w+)"').firstMatch(xml)?.group(1) ?? 'r') : 'none';
  o.dataLabels = RegExp(r'<c:dLbls>[\s\S]*?<c:showVal val="1"').hasMatch(plot);
  String axisTitle(String tag) {
    final ax = RegExp('<c:$tag>([\\s\\S]*?)</c:$tag>').allMatches(plot).map((m) => m.group(1)!).toList();
    for (final body in ax) {
      final t = RegExp(r'<c:title>([\s\S]*?)</c:title>').firstMatch(body)?.group(1);
      if (t != null) return xmlTextRuns(t);
    }
    return '';
  }
  if (o.chartType == 'scatter') {
    final vals = RegExp(r'<c:valAx>([\s\S]*?)</c:valAx>').allMatches(plot).map((m) => m.group(1)!).toList();
    String t(int i) => i < vals.length ? xmlTextRuns(RegExp(r'<c:title>([\s\S]*?)</c:title>').firstMatch(vals[i])?.group(1) ?? '') : '';
    o.xTitle = t(0);
    o.yTitle = t(1);
  } else {
    o.xTitle = axisTitle('catAx');
    o.yTitle = axisTitle('valAx');
  }
  o.seriesRefs = [];
  for (final s in RegExp(r'<c:ser>([\s\S]*?)</c:ser>').allMatches(plot)) {
    final body = s.group(1)!;
    String ref(String tag) {
      final part = RegExp('<c:$tag>([\\s\\S]*?)</c:$tag>').firstMatch(body)?.group(1) ?? '';
      return xmlUnescape(RegExp(r'<c:f>([\s\S]*?)</c:f>').firstMatch(part)?.group(1) ?? '');
    }

    final name = ref('tx');
    final cat = ref('cat').isNotEmpty ? ref('cat') : ref('xVal');
    final val = ref('val').isNotEmpty ? ref('val') : ref('yVal');
    if (val.isEmpty) continue;
    o.seriesRefs.add([name, cat, val]);
  }
}

/// Serializes one anchor. [inner] is the object XML.
String anchorXml(Anchor a, String inner, {String editAs = 'oneCell'}) {
  String marker(String tag, int col, int colOff, int row, int rowOff) =>
      '<xdr:$tag><xdr:col>$col</xdr:col><xdr:colOff>$colOff</xdr:colOff>'
      '<xdr:row>$row</xdr:row><xdr:rowOff>$rowOff</xdr:rowOff></xdr:$tag>';
  return '<xdr:twoCellAnchor editAs="$editAs">'
      '${marker('from', a.fromCol, a.fromColOff, a.fromRow, a.fromRowOff)}'
      '${marker('to', a.toCol, a.toColOff, a.toRow, a.toRowOff)}'
      '$inner<xdr:clientData/></xdr:twoCellAnchor>';
}

String chartFrameXml(int id, String name, String relId) =>
    '<xdr:graphicFrame macro=""><xdr:nvGraphicFramePr><xdr:cNvPr id="$id" name="${xmlEscape(name)}"/>'
    '<xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></xdr:xfrm>'
    '<a:graphic><a:graphicData uri="$_cNs"><c:chart xmlns:c="$_cNs" xmlns:r="$kRelNs" r:id="$relId"/>'
    '</a:graphicData></a:graphic></xdr:graphicFrame>';

String textBoxXml(int id, String name, String text) {
  final paragraphs = text.split('\n').map((line) => line.isEmpty
      ? '<a:p><a:endParaRPr lang="en-US" sz="1100"/></a:p>'
      : '<a:p><a:r><a:rPr lang="en-US" sz="1100"/><a:t>${xmlEscapeText(line)}</a:t></a:r></a:p>');
  return '<xdr:sp macro="" textlink=""><xdr:nvSpPr><xdr:cNvPr id="$id" name="${xmlEscape(name)}"/>'
      '<xdr:cNvSpPr txBox="1"/></xdr:nvSpPr><xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></a:xfrm>'
      '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill>'
      '<a:ln w="9525" cmpd="sng"><a:solidFill><a:srgbClr val="BFBFBF"/></a:solidFill></a:ln></xdr:spPr>'
      '<xdr:txBody><a:bodyPr vertOverflow="clip" horzOverflow="clip" wrap="square" rtlCol="0" anchor="t"/>'
      '<a:lstStyle/>${paragraphs.join()}</xdr:txBody></xdr:sp>';
}

String pictureXml(int id, String name, String relId) =>
    '<xdr:pic><xdr:nvPicPr><xdr:cNvPr id="$id" name="${xmlEscape(name)}"/><xdr:cNvPicPr>'
    '<a:picLocks noChangeAspect="1"/></xdr:cNvPicPr></xdr:nvPicPr><xdr:blipFill>'
    '<a:blip xmlns:r="$kRelNs" r:embed="$relId"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>'
    '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/>'
    '</a:prstGeom></xdr:spPr></xdr:pic>';

/// The `<xdr:wsDr>` part wrapping [anchors].
String drawingXml(String rootAttrs, List<String> anchors) {
  var attrs = rootAttrs.trim().isEmpty ? 'xmlns:xdr="$_xdrNs" xmlns:a="$_aNs"' : rootAttrs.trim();
  if (!attrs.contains('xmlns:xdr=')) attrs = '$attrs xmlns:xdr="$_xdrNs"';
  if (!attrs.contains('xmlns:a=')) attrs = '$attrs xmlns:a="$_aNs"';
  if (!attrs.contains('xmlns:r=')) attrs = '$attrs xmlns:r="$kRelNs"';
  if (!attrs.contains('xmlns:c=')) attrs = '$attrs xmlns:c="$_cNs"';
  return '$kXmlHead<xdr:wsDr $attrs>${anchors.join()}</xdr:wsDr>';
}

/// Data the chart writer needs: per series its name, categories and values
/// (cached), with the references.
class ChartSeriesData {
  ChartSeriesData(this.nameRef, this.name, this.catRef, this.categories, this.valRef, this.values);
  final String nameRef;
  final String name;
  final String catRef;
  final List<String> categories;
  final String valRef;
  final List<double?> values;
}

/// Chart color styles (Excel's Change Colors): Colorful, then monochromatic
/// palettes.
const List<(String, List<String>)> kChartPalettes = [
  ('Colorful', ['4472C4', 'ED7D31', 'A5A5A5', 'FFC000', '5B9BD5', '70AD47', '264478', '9E480E']),
  ('Colorful 2', ['ED7D31', 'FFC000', '70AD47', '5B9BD5', '4472C4', 'A5A5A5', '9E480E', '636363']),
  ('Monochromatic Blue', ['2F5597', '4472C4', '8FAADC', 'B4C7E7', '1F3864', '6A8ED2', 'D6E0F2', '264478']),
  ('Monochromatic Orange', ['C55A11', 'ED7D31', 'F4B183', 'F8CBAD', '843C0C', 'F09A5F', 'FBE5D6', '9E480E']),
  ('Monochromatic Green', ['548235', '70AD47', 'A9D18E', 'C5E0B4', '375623', '8BC26A', 'E2F0D9', '43682B']),
  ('Monochromatic Gray', ['404040', '7F7F7F', 'A6A6A6', 'BFBFBF', '262626', '595959', 'D9D9D9', '0D0D0D']),
];

String _richTitle(String text) => '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>${xmlEscapeText(text)}</a:t></a:r></a:p>'
    '</c:rich></c:tx><c:overlay val="0"/></c:title>';

/// A DrawingML chart part (`xl/charts/chartN.xml`) for a chart object:
/// type and subtype, title, axis titles, legend, data labels and colors.
String chartXml(SheetObject o, List<ChartSeriesData> series) {
  final type = o.chartType;
  final title = o.title;
  final palette = o.colorStyle > 0 && o.colorStyle < kChartPalettes.length ? kChartPalettes[o.colorStyle].$2 : null;
  final pie = type == 'pie' || type == 'doughnut';
  final b = StringBuffer('$kXmlHead<c:chartSpace xmlns:c="$_cNs" xmlns:a="$_aNs" xmlns:r="$kRelNs">'
      '<c:roundedCorners val="0"/><c:chart>');
  if (title.isNotEmpty) {
    b.write('${_richTitle(title)}<c:autoTitleDeleted val="0"/>');
  } else {
    b.write('<c:autoTitleDeleted val="${series.length == 1 ? 0 : 1}"/>');
  }
  b.write('<c:plotArea><c:layout/>');
  const catAxId = 50010001, valAxId = 50010002;
  String strRef(String ref, List<String> values) {
    final pts = StringBuffer();
    for (var i = 0; i < values.length; i++) {
      pts.write('<c:pt idx="$i"><c:v>${xmlEscapeText(values[i])}</c:v></c:pt>');
    }
    return '<c:strRef><c:f>${xmlEscapeText(ref)}</c:f><c:strCache><c:ptCount val="${values.length}"/>$pts</c:strCache></c:strRef>';
  }

  String numRef(String ref, List<double?> values) {
    final pts = StringBuffer();
    for (var i = 0; i < values.length; i++) {
      final v = values[i];
      if (v == null) continue;
      pts.write('<c:pt idx="$i"><c:v>${_numText(v)}</c:v></c:pt>');
    }
    return '<c:numRef><c:f>${xmlEscapeText(ref)}</c:f><c:numCache><c:formatCode>General</c:formatCode>'
        '<c:ptCount val="${values.length}"/>$pts</c:numCache></c:numRef>';
  }

  String fill(String hex) => '<c:spPr><a:solidFill><a:srgbClr val="$hex"/></a:solidFill></c:spPr>';
  String lineFill(String hex) => '<c:spPr><a:ln w="28575" cap="rnd"><a:solidFill><a:srgbClr val="$hex"/></a:solidFill><a:round/></a:ln></c:spPr>';
  const labels = '<c:dLbls><c:showLegendKey val="0"/><c:showVal val="1"/><c:showCatName val="0"/><c:showSerName val="0"/>'
      '<c:showPercent val="0"/><c:showBubbleSize val="0"/></c:dLbls>';

  String ser(int i, ChartSeriesData s, {bool scatter = false, bool line = false}) {
    final out = StringBuffer('<c:ser><c:idx val="$i"/><c:order val="$i"/>');
    if (s.nameRef.isNotEmpty) {
      out.write('<c:tx>${strRef(s.nameRef, [s.name])}</c:tx>');
    } else if (s.name.isNotEmpty) {
      out.write('<c:tx><c:v>${xmlEscapeText(s.name)}</c:v></c:tx>');
    }
    if (palette != null && !pie) {
      final color = palette[i % palette.length];
      out.write(line || scatter ? lineFill(color) : fill(color));
    }
    if (type == 'column' || type == 'bar') out.write('<c:invertIfNegative val="0"/>');
    if (line) {
      out.write(o.markers ? '<c:marker><c:symbol val="circle"/><c:size val="5"/></c:marker>' : '<c:marker><c:symbol val="none"/></c:marker>');
    }
    if (scatter) out.write('<c:marker><c:symbol val="circle"/><c:size val="5"/></c:marker>');
    if (pie && palette != null) {
      for (var p = 0; p < s.values.length; p++) {
        out.write('<c:dPt><c:idx val="$p"/><c:bubble3D val="0"/>${fill(palette[p % palette.length])}</c:dPt>');
      }
    }
    if (scatter) {
      if (s.catRef.isNotEmpty) {
        final xs = s.categories.map((c) => double.tryParse(c)).toList();
        out.write(xs.every((x) => x != null) ? '<c:xVal>${numRef(s.catRef, xs)}</c:xVal>' : '<c:xVal>${strRef(s.catRef, s.categories)}</c:xVal>');
      }
      out.write('<c:yVal>${numRef(s.valRef, s.values)}</c:yVal><c:smooth val="0"/>');
    } else {
      if (s.catRef.isNotEmpty) out.write('<c:cat>${strRef(s.catRef, s.categories)}</c:cat>');
      out.write('<c:val>${numRef(s.valRef, s.values)}</c:val>');
      if (line) out.write('<c:smooth val="0"/>');
    }
    out.write('</c:ser>');
    return out.toString();
  }

  final grouping = switch (o.grouping) {
    'stacked' => 'stacked',
    'percentStacked' => 'percentStacked',
    _ => 'standard',
  };
  final dl = o.dataLabels ? labels : '';
  final axes = StringBuffer();
  switch (type) {
    case 'pie':
      b.write('<c:pieChart><c:varyColors val="1"/>');
      if (series.isNotEmpty) b.write(ser(0, series[0]));
      b.write('$dl<c:firstSliceAng val="0"/></c:pieChart>');
    case 'doughnut':
      b.write('<c:doughnutChart><c:varyColors val="1"/>');
      for (var i = 0; i < series.length; i++) {
        b.write(ser(i, series[i]));
      }
      b.write('$dl<c:firstSliceAng val="0"/><c:holeSize val="50"/></c:doughnutChart>');
    case 'line':
      b.write('<c:lineChart><c:grouping val="$grouping"/><c:varyColors val="0"/>');
      for (var i = 0; i < series.length; i++) {
        b.write(ser(i, series[i], line: true));
      }
      b.write('$dl<c:marker val="1"/><c:axId val="$catAxId"/><c:axId val="$valAxId"/></c:lineChart>');
    case 'area':
      b.write('<c:areaChart><c:grouping val="$grouping"/><c:varyColors val="0"/>');
      for (var i = 0; i < series.length; i++) {
        b.write(ser(i, series[i]));
      }
      b.write('$dl<c:axId val="$catAxId"/><c:axId val="$valAxId"/></c:areaChart>');
    case 'scatter':
      b.write('<c:scatterChart><c:scatterStyle val="lineMarker"/><c:varyColors val="0"/>');
      for (var i = 0; i < series.length; i++) {
        b.write(ser(i, series[i], scatter: true));
      }
      b.write('$dl<c:axId val="$catAxId"/><c:axId val="$valAxId"/></c:scatterChart>');
    default:
      final dir = type == 'bar' ? 'bar' : 'col';
      b.write('<c:barChart><c:barDir val="$dir"/><c:grouping val="${grouping == 'standard' ? 'clustered' : grouping}"/><c:varyColors val="0"/>');
      for (var i = 0; i < series.length; i++) {
        b.write(ser(i, series[i]));
      }
      b.write('$dl<c:gapWidth val="${grouping == 'standard' ? 219 : 150}"/>');
      if (grouping != 'standard') b.write('<c:overlap val="100"/>');
      b.write('<c:axId val="$catAxId"/><c:axId val="$valAxId"/></c:barChart>');
  }
  if (!pie) {
    final horizontal = type == 'bar';
    final xTitle = o.xTitle.isEmpty ? '' : _richTitle(o.xTitle);
    final yTitle = o.yTitle.isEmpty ? '' : _richTitle(o.yTitle);
    if (type == 'scatter') {
      axes.write('<c:valAx><c:axId val="$catAxId"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
          '<c:delete val="0"/><c:axPos val="b"/>$xTitle<c:numFmt formatCode="General" sourceLinked="1"/>'
          '<c:majorTickMark val="out"/><c:minorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
          '<c:crossAx val="$valAxId"/><c:crosses val="autoZero"/><c:crossBetween val="midCat"/></c:valAx>');
    } else {
      axes.write('<c:catAx><c:axId val="$catAxId"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
          '<c:delete val="0"/><c:axPos val="${horizontal ? 'l' : 'b'}"/>$xTitle<c:numFmt formatCode="General" sourceLinked="1"/>'
          '<c:majorTickMark val="out"/><c:minorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
          '<c:crossAx val="$valAxId"/><c:crosses val="autoZero"/><c:auto val="1"/><c:lblAlgn val="ctr"/>'
          '<c:lblOffset val="100"/><c:noMultiLvlLbl val="0"/></c:catAx>');
    }
    final percent = grouping == 'percentStacked';
    axes.write('<c:valAx><c:axId val="$valAxId"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
        '<c:delete val="0"/><c:axPos val="${horizontal ? 'b' : 'l'}"/><c:majorGridlines/>$yTitle'
        '<c:numFmt formatCode="${percent ? '0%' : 'General'}" sourceLinked="${percent ? 0 : 1}"/><c:majorTickMark val="out"/><c:minorTickMark val="none"/>'
        '<c:tickLblPos val="nextTo"/><c:crossAx val="$catAxId"/><c:crosses val="autoZero"/>'
        '<c:crossBetween val="${type == 'scatter' ? 'midCat' : 'between'}"/></c:valAx>');
  }
  b.write(axes);
  b.write('</c:plotArea>');
  final legend = chartLegendPos(o, series.length);
  if (legend != 'none') b.write('<c:legend><c:legendPos val="$legend"/><c:overlay val="0"/></c:legend>');
  b.write('<c:plotVisOnly val="1"/><c:dispBlanksAs val="gap"/></c:chart></c:chartSpace>');
  return b.toString();
}

/// The legend position a chart uses: its own, else Excel's default (right
/// for pies and several series, none for a single series).
String chartLegendPos(SheetObject o, int seriesCount) {
  if (o.legendPos.isNotEmpty) return o.legendPos;
  return seriesCount > 1 || o.chartType == 'pie' || o.chartType == 'doughnut' ? 'r' : 'none';
}

String _numText(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  return v.toString();
}

/// Legacy comments part.
String commentsXml(Map<String, NoteModel> notes) {
  final authors = <String>[];
  for (final n in notes.values) {
    if (!authors.contains(n.author)) authors.add(n.author);
  }
  if (authors.isEmpty) authors.add('');
  final b = StringBuffer('$kXmlHead<comments xmlns="$kMainNs"><authors>');
  for (final a in authors) {
    b.write('<author>${xmlEscapeText(a)}</author>');
  }
  b.write('</authors><commentList>');
  notes.forEach((ref, n) {
    b.write('<comment ref="$ref" authorId="${authors.indexOf(n.author)}"><text>');
    if (n.author.isNotEmpty) {
      b.write('<r><rPr><b/><sz val="9"/><color indexed="81"/><rFont val="Tahoma"/><family val="2"/></rPr>'
          '<t>${xmlEscapeText(n.author)}:</t></r>');
    }
    b.write('<r><rPr><sz val="9"/><color indexed="81"/><rFont val="Tahoma"/><family val="2"/></rPr>'
        '<t xml:space="preserve">${n.author.isNotEmpty ? '\n' : ''}${xmlEscapeText(n.text)}</t></r>');
    b.write('</text></comment>');
  });
  b.write('</commentList></comments>');
  return b.toString();
}

/// Reads a legacy comments part into notes.
Map<String, NoteModel> parseComments(String xml) {
  final authors = [
    for (final m in RegExp(r'<author>([\s\S]*?)</author>|<author/>').allMatches(xml)) xmlUnescape(m.group(1) ?? ''),
  ];
  final out = <String, NoteModel>{};
  for (final m in RegExp(r'<comment\b([^>]*)>([\s\S]*?)</comment>').allMatches(xml)) {
    final ref = xmlAttr(m.group(1)!, 'ref');
    final id = int.tryParse(xmlAttr(m.group(1)!, 'authorId')) ?? 0;
    final author = id >= 0 && id < authors.length ? authors[id] : '';
    var text = xmlTextRuns(m.group(2)!);
    if (author.isNotEmpty && text.startsWith('$author:')) {
      text = text.substring(author.length + 1);
      if (text.startsWith('\n')) text = text.substring(1);
    }
    if (ref.isNotEmpty) out[ref.replaceAll(r'$', '')] = NoteModel(author, text);
  }
  return out;
}

/// The VML part that positions legacy notes.
String notesVml(Map<String, NoteModel> notes, int idmap, (int, int)? Function(String ref) position) {
  final b = StringBuffer('<xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" '
      'xmlns:x="urn:schemas-microsoft-com:office:excel">'
      '<o:shapelayout v:ext="edit"><o:idmap v:ext="edit" data="$idmap"/></o:shapelayout>'
      '<v:shapetype id="_x0000_t202" coordsize="21600,21600" o:spt="202" path="m,l,21600r21600,l21600,xe">'
      '<v:stroke joinstyle="miter"/><v:path gradientshapeok="t" o:connecttype="rect"/></v:shapetype>');
  var n = 1;
  for (final ref in notes.keys) {
    final pos = position(ref);
    if (pos == null) continue;
    final (row, col) = pos;
    b.write('<v:shape id="_x0000_s${idmap * 1024 + n}" type="#_x0000_t202" '
        'style="position:absolute;margin-left:59.25pt;margin-top:1.5pt;width:108pt;height:59.25pt;z-index:$n;visibility:hidden" '
        'fillcolor="#ffffe1" o:insetmode="auto"><v:fill color2="#ffffe1"/><v:shadow on="t" color="black" obscured="t"/>'
        '<v:path o:connecttype="none"/><v:textbox style="mso-direction-alt:auto"><div style="text-align:left"></div></v:textbox>'
        '<x:ClientData ObjectType="Note"><x:MoveWithCells/><x:SizeWithCells/>'
        '<x:Anchor>${col + 1}, 15, ${row == 0 ? 0 : row - 1}, 10, ${col + 3}, 15, ${row + 3}, 4</x:Anchor>'
        '<x:AutoFill>False</x:AutoFill><x:Row>$row</x:Row><x:Column>$col</x:Column></x:ClientData></v:shape>');
    n++;
  }
  b.write('</xml>');
  return b.toString();
}
