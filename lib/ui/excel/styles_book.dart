import 'dart:convert';
import 'dart:math' as math;

/// Excel's built-in number formats that have a fixed code.
const Map<int, String> kBuiltinNumFmts = {
  0: 'General',
  1: '0',
  2: '0.00',
  3: '#,##0',
  4: '#,##0.00',
  9: '0%',
  10: '0.00%',
  11: '0.00E+00',
  12: '# ?/?',
  13: '# ??/??',
  14: 'm/d/yyyy',
  15: 'd-mmm-yy',
  16: 'd-mmm',
  17: 'mmm-yy',
  18: 'h:mm AM/PM',
  19: 'h:mm:ss AM/PM',
  20: 'h:mm',
  21: 'h:mm:ss',
  22: 'm/d/yyyy h:mm',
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

/// The default 64-color indexed palette of Excel.
const List<String> kIndexedColors = [
  '000000', 'FFFFFF', 'FF0000', '00FF00', '0000FF', 'FFFF00', 'FF00FF', '00FFFF', //
  '000000', 'FFFFFF', 'FF0000', '00FF00', '0000FF', 'FFFF00', 'FF00FF', '00FFFF',
  '800000', '008000', '000080', '808000', '800080', '008080', 'C0C0C0', '808080',
  '9999FF', '993366', 'FFFFCC', 'CCFFFF', '660066', 'FF8080', '0066CC', 'CCCCFF',
  '000080', 'FF00FF', 'FFFF00', '00FFFF', '800080', '800000', '008080', '0000FF',
  '00CCFF', 'CCFFFF', 'CCFFCC', 'FFFF99', '99CCFF', 'FF99CC', 'CC99FF', 'FFCC99',
  '3366FF', '33CCCC', '99CC00', 'FFCC00', 'FF9900', 'FF6600', '666699', '969696',
  '003366', '339966', '003300', '333300', '993300', '993366', '333399', '333333',
];

/// Office default theme colors (lt1, dk1, lt2, dk2, accent1..6, hlink, folHlink)
/// in the order Excel's `theme="n"` index uses.
const List<String> kDefaultThemeColors = [
  'FFFFFF', '000000', 'E7E6E6', '44546A', '4472C4', 'ED7D31', //
  'A5A5A5', 'FFC000', '5B9BD5', '70AD47', '0563C1', '954F72',
];

/// Border line styles Excel supports.
const List<String> kBorderStyles = [
  'thin', 'medium', 'thick', 'double', 'dashed', 'dotted', 'hair', //
  'mediumDashed', 'dashDot', 'mediumDashDot', 'dashDotDot', 'mediumDashDotDot', 'slantDashDot',
];

/// Reads theme colors from `xl/theme/theme1.xml` in `theme="n"` order.
List<String> parseThemeColors(String? themeXml) {
  if (themeXml == null) return kDefaultThemeColors;
  final scheme = RegExp(r'<a:clrScheme\b[^>]*>([\s\S]*?)</a:clrScheme>').firstMatch(themeXml)?.group(1);
  if (scheme == null) return kDefaultThemeColors;
  String? colorOf(String tag) {
    final m = RegExp('<a:$tag>([\\s\\S]*?)</a:$tag>').firstMatch(scheme);
    if (m == null) return null;
    final inner = m.group(1)!;
    return RegExp(r'<a:srgbClr\b[^>]*\bval="([0-9A-Fa-f]{6})"').firstMatch(inner)?.group(1)?.toUpperCase() ??
        RegExp(r'<a:sysClr\b[^>]*\blastClr="([0-9A-Fa-f]{6})"').firstMatch(inner)?.group(1)?.toUpperCase();
  }

  const order = ['lt1', 'dk1', 'lt2', 'dk2', 'accent1', 'accent2', 'accent3', 'accent4', 'accent5', 'accent6', 'hlink', 'folHlink'];
  return [
    for (var i = 0; i < order.length; i++) colorOf(order[i]) ?? kDefaultThemeColors[i],
  ];
}

/// Applies an Excel tint (-1..1) to an RGB hex color, through HSL like Excel.
String applyTint(String hex, double tint) {
  if (tint == 0) return hex;
  final v = int.parse(hex, radix: 16);
  var r = ((v >> 16) & 255) / 255, g = ((v >> 8) & 255) / 255, b = (v & 255) / 255;
  final maxC = math.max(r, math.max(g, b)), minC = math.min(r, math.min(g, b));
  var h = 0.0, s = 0.0;
  var l = (maxC + minC) / 2;
  final d = maxC - minC;
  if (d != 0) {
    s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC);
    if (maxC == r) {
      h = (g - b) / d + (g < b ? 6 : 0);
    } else if (maxC == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    h /= 6;
  }
  l = tint < 0 ? l * (1 + tint) : l * (1 - tint) + tint;
  double hue(double p, double q, double t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1 / 6) return p + (q - p) * 6 * t;
    if (t < 1 / 2) return q;
    if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
    return p;
  }

  if (s == 0) {
    r = g = b = l;
  } else {
    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;
    r = hue(p, q, h + 1 / 3);
    g = hue(p, q, h);
    b = hue(p, q, h - 1 / 3);
  }
  String two(double x) => (x * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  return '${two(r)}${two(g)}${two(b)}'.toUpperCase();
}

String _attr(String attrs, String name) =>
    RegExp('(?:^|\\s)$name="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String _escapeAttr(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// One font of `styles.xml`, with its children in schema order.
class FontSpec {
  FontSpec();

  factory FontSpec.parse(String xml) {
    final f = FontSpec();
    bool flag(String tag) {
      final m = RegExp('<$tag\\b([^>]*)/?>').firstMatch(xml);
      if (m == null) return false;
      return !RegExp(r'val="(0|false|none)"').hasMatch(m.group(1) ?? '');
    }

    f.bold = flag('b');
    f.italic = flag('i');
    f.strike = flag('strike');
    final u = RegExp(r'<u\b([^>]*)/?>').firstMatch(xml);
    if (u != null) {
      final val = _attr(u.group(1) ?? '', 'val');
      f.underline = val.isEmpty ? 'single' : (val == 'none' ? null : val);
    }
    f.vertAlign = _attr(RegExp(r'<vertAlign\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '', 'val');
    f.size = double.tryParse(_attr(RegExp(r'<sz\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '', 'val'));
    f.colorXml = RegExp(r'<color\b[^>]*/>').firstMatch(xml)?.group(0);
    final name = _attr(RegExp(r'<(?:name|rFont)\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '', 'val');
    f.name = name.isEmpty ? null : _unescape(name);
    f.family = _attr(RegExp(r'<family\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '', 'val');
    f.charset = _attr(RegExp(r'<charset\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '', 'val');
    f.scheme = _attr(RegExp(r'<scheme\b([^>]*)/?>').firstMatch(xml)?.group(1) ?? '', 'val');
    return f;
  }

  bool bold = false;
  bool italic = false;
  bool strike = false;
  String? underline;
  String vertAlign = '';
  double? size;
  String? colorXml;
  String? name;
  String family = '';
  String charset = '';
  String scheme = '';

  String toXml() {
    final b = StringBuffer('<font>');
    if (bold) b.write('<b/>');
    if (italic) b.write('<i/>');
    if (strike) b.write('<strike/>');
    if (underline != null) b.write(underline == 'single' ? '<u/>' : '<u val="$underline"/>');
    if (vertAlign.isNotEmpty) b.write('<vertAlign val="$vertAlign"/>');
    if (size != null) b.write('<sz val="${_num(size!)}"/>');
    if (colorXml != null) b.write(colorXml);
    if (name != null) b.write('<name val="${_escapeAttr(name!)}"/>');
    if (family.isNotEmpty) b.write('<family val="$family"/>');
    if (charset.isNotEmpty) b.write('<charset val="$charset"/>');
    if (scheme.isNotEmpty) b.write('<scheme val="$scheme"/>');
    b.write('</font>');
    return b.toString();
  }
}

String _num(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

/// One border side: line style and color (hex or null for automatic).
class CellBorderSide {
  const CellBorderSide(this.style, [this.color]);

  final String style;
  final String? color;

  Map<String, dynamic> toMap() => {'style': style, if (color != null) 'color': color};

  static CellBorderSide? fromMap(Object? m) {
    if (m is! Map) return null;
    final style = m['style'] as String?;
    if (style == null || style == 'none' || style.isEmpty) return null;
    return CellBorderSide(style, m['color'] as String?);
  }
}

/// Excel's `styles.xml` kept in memory: cell formats can be read for the
/// grid and derived (bold, fill, borders, ...) into new `xf` entries.
class StylesBook {
  StylesBook._(this._xml, this.themeColors);

  factory StylesBook.parse(String? xml, {List<String>? themeColors}) {
    final book = StylesBook._(xml ?? _blankStyles, themeColors ?? kDefaultThemeColors);
    book._load();
    return book;
  }

  static const String _blankStyles = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<fonts count="1"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font></fonts>'
      '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>'
      '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>'
      '</styleSheet>';

  String _xml;
  final List<String> themeColors;
  final Map<int, String> numFmts = {};
  final List<String> fonts = [];
  final List<String> fills = [];
  final List<String> borders = [];
  final List<String> xfs = [];
  final List<String> dxfs = [];
  bool _dirty = false;

  final Map<int, Map<String, dynamic>> _renderCache = {};
  final Map<String, int> _deriveCache = {};

  StylesBook clone() {
    final copy = StylesBook._(toXml(), themeColors);
    copy._load();
    return copy;
  }

  static List<String> _items(String? inner, String tag) {
    if (inner == null) return [];
    return RegExp('<$tag\\b[^>]*/>|<$tag\\b[^>]*>[\\s\\S]*?</$tag>')
        .allMatches(inner)
        .map((m) => m.group(0)!)
        .toList();
  }

  String? _section(String tag) =>
      RegExp('<$tag\\b[^>]*>([\\s\\S]*?)</$tag>').firstMatch(_xml)?.group(1);

  void _load() {
    for (final m in RegExp(r'<numFmt\b([^>]*?)/?>').allMatches(_section('numFmts') ?? '')) {
      final a = m.group(1) ?? '';
      final id = int.tryParse(_attr(a, 'numFmtId'));
      if (id != null) numFmts[id] = _unescape(_attr(a, 'formatCode'));
    }
    fonts.addAll(_items(_section('fonts'), 'font'));
    if (fonts.isEmpty) fonts.add('<font><sz val="11"/><name val="Calibri"/><family val="2"/></font>');
    fills.addAll(_items(_section('fills'), 'fill'));
    if (fills.isEmpty) {
      fills.addAll(['<fill><patternFill patternType="none"/></fill>', '<fill><patternFill patternType="gray125"/></fill>']);
    }
    borders.addAll(_items(_section('borders'), 'border'));
    if (borders.isEmpty) borders.add('<border><left/><right/><top/><bottom/><diagonal/></border>');
    xfs.addAll(_items(_section('cellXfs'), 'xf'));
    if (xfs.isEmpty) xfs.add('<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>');
    dxfs.addAll(_items(_section('dxfs'), 'dxf'));
  }

  /// Resolves a `<color .../>` element to RGB hex, or null (automatic).
  String? resolveColor(String? colorXml) {
    if (colorXml == null) return null;
    final attrs = RegExp(r'<\w*:?(?:color|fgColor|bgColor)\b([^>]*)').firstMatch(colorXml)?.group(1) ?? colorXml;
    if (_attr(attrs, 'auto') == '1') return null;
    String? hex;
    final rgb = _attr(attrs, 'rgb');
    if (rgb.length == 8) {
      hex = rgb.substring(2).toUpperCase();
    } else if (rgb.length == 6) {
      hex = rgb.toUpperCase();
    }
    final theme = int.tryParse(_attr(attrs, 'theme'));
    if (hex == null && theme != null && theme >= 0 && theme < themeColors.length) hex = themeColors[theme];
    final indexed = int.tryParse(_attr(attrs, 'indexed'));
    if (hex == null && indexed != null) {
      if (indexed == 64 || indexed == 65) return null; // system foreground/background
      if (indexed >= 0 && indexed < kIndexedColors.length) hex = kIndexedColors[indexed];
    }
    if (hex == null) return null;
    final tint = double.tryParse(_attr(attrs, 'tint')) ?? 0;
    return tint == 0 ? hex : applyTint(hex, tint);
  }

  int get xfCount => xfs.length;

  String _xfAttrs(int index) {
    final xf = index >= 0 && index < xfs.length ? xfs[index] : xfs.first;
    return RegExp(r'^<xf\b([^>]*?)/?>').firstMatch(xf)?.group(1) ?? '';
  }

  String _xfInner(int index) {
    final xf = index >= 0 && index < xfs.length ? xfs[index] : xfs.first;
    return RegExp(r'^<xf\b[^>]*>([\s\S]*)</xf>$').firstMatch(xf)?.group(1) ?? '';
  }

  /// Format code of an xf (General when none).
  String formatCodeOf(int xf) {
    final id = int.tryParse(_attr(_xfAttrs(xf), 'numFmtId')) ?? 0;
    return numFmts[id] ?? kBuiltinNumFmts[id] ?? 'General';
  }

  /// Whether a cell with this xf is locked under sheet protection.
  bool isLocked(int? xf) {
    if (xf == null) return true;
    final p = RegExp(r'<protection\b([^>]*)/?>').firstMatch(_xfInner(xf));
    if (p == null) return true;
    return _attr(p.group(1) ?? '', 'locked') != '0';
  }

  /// The render map the grid painter reads for an xf.
  Map<String, dynamic> render(int? xf) {
    if (xf == null) return const {};
    final cached = _renderCache[xf];
    if (cached != null) return cached;
    final attrs = _xfAttrs(xf);
    final inner = _xfInner(xf);
    final map = <String, dynamic>{};
    final fontId = int.tryParse(_attr(attrs, 'fontId')) ?? 0;
    if (fontId >= 0 && fontId < fonts.length) {
      final f = FontSpec.parse(fonts[fontId]);
      if (f.bold) map['bold'] = true;
      if (f.italic) map['italic'] = true;
      if (f.underline != null) map['underline'] = true;
      if (f.strike) map['strike'] = true;
      if (f.size != null && f.size != 11) map['fontSize'] = f.size;
      if (f.name != null && f.name != 'Calibri') map['fontFamily'] = f.name;
      final color = resolveColor(f.colorXml);
      if (color != null && color != '000000') map['color'] = color;
    }
    final fillId = int.tryParse(_attr(attrs, 'fillId')) ?? 0;
    if (fillId >= 0 && fillId < fills.length) {
      final fill = fills[fillId];
      if (RegExp(r'patternType="(?!none|gray125)').hasMatch(fill)) {
        final fg = resolveColor(RegExp(r'<fgColor\b[^>]*/>').firstMatch(fill)?.group(0));
        if (fg != null) map['fill'] = fg;
      }
    }
    final borderId = int.tryParse(_attr(attrs, 'borderId')) ?? 0;
    if (borderId > 0 && borderId < borders.length) {
      final sides = parseBorder(borderId);
      if (sides.isNotEmpty) {
        map['borders'] = {for (final e in sides.entries) e.key: e.value.toMap()};
        map['border'] = true;
      }
    }
    final code = formatCodeOf(xf);
    if (code != 'General') map['formatCode'] = code;
    final align = RegExp(r'<alignment\b([^>]*)/?>').firstMatch(inner)?.group(1);
    if (align != null) {
      final h = _attr(align, 'horizontal');
      if (h.isNotEmpty && h != 'general') map['align'] = h == 'centerContinuous' ? 'center' : h;
      final v = _attr(align, 'vertical');
      if (v.isNotEmpty && v != 'bottom') map['valign'] = v;
      if (_attr(align, 'wrapText') == '1' || _attr(align, 'wrapText') == 'true') map['wrap'] = true;
      final indent = int.tryParse(_attr(align, 'indent'));
      if (indent != null && indent > 0) map['indent'] = indent;
      final rot = int.tryParse(_attr(align, 'textRotation'));
      if (rot != null && rot != 0) map['rotation'] = rot;
    }
    final protection = RegExp(r'<protection\b([^>]*)/?>').firstMatch(inner)?.group(1);
    if (protection != null) {
      if (_attr(protection, 'locked') == '0') map['locked'] = false;
      if (_attr(protection, 'hidden') == '1') map['hidden'] = true;
    }
    final result = Map<String, dynamic>.unmodifiable(map);
    _renderCache[xf] = result;
    return result;
  }

  /// Border sides of a border entry: left/right/top/bottom → side.
  Map<String, CellBorderSide> parseBorder(int borderId) {
    final out = <String, CellBorderSide>{};
    if (borderId < 0 || borderId >= borders.length) return out;
    final xml = borders[borderId];
    for (final side in const ['left', 'right', 'top', 'bottom', 'start', 'end']) {
      final m = RegExp('<$side\\b([^>]*?)(?:/>|>([\\s\\S]*?)</$side>)').firstMatch(xml);
      if (m == null) continue;
      final style = _attr(m.group(1) ?? '', 'style');
      if (style.isEmpty || style == 'none') continue;
      final color = resolveColor(RegExp(r'<color\b[^>]*/>').firstMatch(m.group(2) ?? '')?.group(0));
      final key = side == 'start' ? 'left' : (side == 'end' ? 'right' : side);
      out[key] = CellBorderSide(style, color);
    }
    return out;
  }

  /// Number format id for a code, adding a custom `numFmt` when needed.
  int numFmtId(String code) {
    if (code.isEmpty || code == 'General') return 0;
    for (final e in kBuiltinNumFmts.entries) {
      if (e.value == code) return e.key;
    }
    for (final e in numFmts.entries) {
      if (e.value == code) return e.key;
    }
    var id = 164;
    while (numFmts.containsKey(id)) {
      id++;
    }
    numFmts[id] = code;
    _dirty = true;
    return id;
  }

  int _addUnique(List<String> list, String xml) {
    final i = list.indexOf(xml);
    if (i >= 0) return i;
    list.add(xml);
    _dirty = true;
    return list.length - 1;
  }

  static String _setAttr(String attrs, String name, String value) {
    final pattern = RegExp('\\s*\\b$name="[^"]*"');
    if (pattern.hasMatch(attrs)) return attrs.replaceFirst(pattern, ' $name="$value"');
    return '$attrs $name="$value"';
  }

  static String _colorXml(String hex) => '<color rgb="FF${hex.toUpperCase()}"/>';

  /// A new (or reused) xf: [base] with the changes in [patch].
  ///
  /// Patch keys: bold, italic, strike (bool), underline (bool), fontSize,
  /// fontName, color (hex, '' = automatic), fill (hex, '' = none),
  /// borders (map side → {style, color} or null to clear that side;
  /// sides not in the map are kept), formatCode, align, valign, wrap,
  /// indent, rotation, locked, hidden.
  int derive(int? base, Map<String, dynamic> patch) {
    final baseIndex = (base == null || base < 0 || base >= xfs.length) ? 0 : base;
    if (patch.isEmpty) return baseIndex;
    final key = '$baseIndex|${jsonEncode(patch)}';
    final hit = _deriveCache[key];
    if (hit != null) return hit;
    var attrs = _xfAttrs(baseIndex);
    var inner = _xfInner(baseIndex);
    const fontKeys = {'bold', 'italic', 'strike', 'underline', 'fontSize', 'fontName', 'color'};
    if (patch.keys.any(fontKeys.contains)) {
      final fontId = int.tryParse(_attr(attrs, 'fontId')) ?? 0;
      final f = FontSpec.parse(fonts[fontId.clamp(0, fonts.length - 1)]);
      if (patch.containsKey('bold')) f.bold = patch['bold'] == true;
      if (patch.containsKey('italic')) f.italic = patch['italic'] == true;
      if (patch.containsKey('strike')) f.strike = patch['strike'] == true;
      if (patch.containsKey('underline')) {
        final u = patch['underline'];
        f.underline = u == true ? 'single' : (u is String && u.isNotEmpty ? u : null);
      }
      final size = patch['fontSize'];
      if (size is num && size >= 1 && size <= 409) f.size = size.toDouble();
      final name = patch['fontName'];
      if (name is String && name.trim().isNotEmpty) {
        f.name = name.trim();
        if (f.name != 'Calibri') f.scheme = '';
      }
      if (patch.containsKey('color')) {
        final c = patch['color'];
        f.colorXml = c is String && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(c) ? _colorXml(c) : null;
      }
      attrs = _setAttr(attrs, 'fontId', '${_addUnique(fonts, f.toXml())}');
      attrs = _setAttr(attrs, 'applyFont', '1');
    }
    if (patch.containsKey('fill')) {
      final hex = patch['fill'];
      final fill = hex is String && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(hex)
          ? '<fill><patternFill patternType="solid"><fgColor rgb="FF${hex.toUpperCase()}"/><bgColor indexed="64"/></patternFill></fill>'
          : '<fill><patternFill patternType="none"/></fill>';
      final id = fill.contains('"none"') ? 0 : _addUnique(fills, fill);
      attrs = _setAttr(attrs, 'fillId', '$id');
      attrs = _setAttr(attrs, 'applyFill', '1');
    }
    if (patch.containsKey('borders')) {
      final borderId = int.tryParse(_attr(attrs, 'borderId')) ?? 0;
      final sides = parseBorder(borderId);
      final changes = (patch['borders'] as Map?) ?? const {};
      if (changes.containsKey('all')) {
        sides.clear();
      }
      changes.forEach((k, v) {
        if (k == 'all') return;
        final side = CellBorderSide.fromMap(v);
        if (side == null) {
          sides.remove(k);
        } else {
          sides[k as String] = side;
        }
      });
      final b = StringBuffer('<border>');
      for (final side in const ['left', 'right', 'top', 'bottom']) {
        final s = sides[side];
        if (s == null) {
          b.write('<$side/>');
        } else {
          b.write('<$side style="${s.style}">${s.color == null ? '<color indexed="64"/>' : _colorXml(s.color!)}</$side>');
        }
      }
      b.write('<diagonal/></border>');
      final id = sides.isEmpty ? 0 : _addUnique(borders, b.toString());
      attrs = _setAttr(attrs, 'borderId', '$id');
      attrs = _setAttr(attrs, 'applyBorder', '1');
    }
    if (patch.containsKey('formatCode')) {
      attrs = _setAttr(attrs, 'numFmtId', '${numFmtId(patch['formatCode'] as String? ?? 'General')}');
      attrs = _setAttr(attrs, 'applyNumberFormat', '1');
    }
    const alignKeys = {'align', 'valign', 'wrap', 'indent', 'rotation'};
    if (patch.keys.any(alignKeys.contains)) {
      final old = RegExp(r'<alignment\b([^>]*)/?>').firstMatch(inner)?.group(1) ?? '';
      var a = old.replaceFirst(RegExp(r'/\s*$'), '');
      void set(String name, String? value) {
        a = a.replaceAll(RegExp('\\s*\\b$name="[^"]*"'), '');
        if (value != null && value.isNotEmpty) a = '$a $name="$value"';
      }

      if (patch.containsKey('align')) {
        final h = patch['align'] as String?;
        set('horizontal', h == null || h == 'general' ? null : h);
      }
      if (patch.containsKey('valign')) {
        final v = patch['valign'] as String?;
        set('vertical', v == null || v == 'bottom' ? null : v);
      }
      if (patch.containsKey('wrap')) set('wrapText', patch['wrap'] == true ? '1' : null);
      if (patch.containsKey('indent')) {
        final n = (patch['indent'] as num?)?.toInt() ?? 0;
        set('indent', n > 0 ? '$n' : null);
      }
      if (patch.containsKey('rotation')) {
        final n = (patch['rotation'] as num?)?.toInt() ?? 0;
        set('textRotation', n != 0 ? '$n' : null);
      }
      inner = inner.replaceAll(RegExp(r'<alignment\b[^>]*/>|<alignment\b[^>]*>[\s\S]*?</alignment>'), '');
      if (a.trim().isNotEmpty) inner = '<alignment${a.startsWith(' ') ? a : ' $a'}/>$inner';
      attrs = _setAttr(attrs, 'applyAlignment', '1');
    }
    if (patch.containsKey('locked') || patch.containsKey('hidden')) {
      final old = RegExp(r'<protection\b([^>]*)/?>').firstMatch(inner)?.group(1) ?? '';
      var locked = _attr(old, 'locked') != '0';
      var hidden = _attr(old, 'hidden') == '1';
      if (patch.containsKey('locked')) locked = patch['locked'] != false;
      if (patch.containsKey('hidden')) hidden = patch['hidden'] == true;
      inner = inner.replaceAll(RegExp(r'<protection\b[^>]*/>'), '');
      if (!locked || hidden) {
        inner = '$inner<protection${locked ? '' : ' locked="0"'}${hidden ? ' hidden="1"' : ''}/>';
      }
      attrs = _setAttr(attrs, 'applyProtection', '1');
    }
    if (!RegExp(r'\bxfId="').hasMatch(attrs)) attrs = '$attrs xfId="0"';
    final xml = inner.isEmpty ? '<xf$attrs/>' : '<xf$attrs>$inner</xf>';
    final index = _addUnique(xfs, xml);
    _deriveCache[key] = index;
    return index;
  }

  /// Adds a differential format for conditional formatting. Returns its id.
  int addDxf({String? fontColor, String? fill, bool bold = false, String? borderColor}) {
    final b = StringBuffer('<dxf>');
    if (fontColor != null || bold) {
      b.write('<font>');
      if (bold) b.write('<b/>');
      if (fontColor != null) b.write(_colorXml(fontColor));
      b.write('</font>');
    }
    if (fill != null) {
      b.write('<fill><patternFill><bgColor rgb="FF${fill.toUpperCase()}"/></patternFill></fill>');
    }
    if (borderColor != null) {
      final c = _colorXml(borderColor);
      b.write('<border><left style="thin">$c</left><right style="thin">$c</right>'
          '<top style="thin">$c</top><bottom style="thin">$c</bottom></border>');
    }
    b.write('</dxf>');
    return _addUnique(dxfs, b.toString());
  }

  /// What a differential format changes: fill, color, bold, italic, border.
  Map<String, dynamic> renderDxf(int? id) {
    if (id == null || id < 0 || id >= dxfs.length) return const {};
    final xml = dxfs[id];
    final map = <String, dynamic>{};
    final font = RegExp(r'<font\b[^>]*>([\s\S]*?)</font>').firstMatch(xml)?.group(1);
    if (font != null) {
      final color = resolveColor(RegExp(r'<color\b[^>]*/>').firstMatch(font)?.group(0));
      if (color != null) map['color'] = color;
      if (RegExp(r'<b\b(?![^>]*val="0")').hasMatch(font)) map['bold'] = true;
      if (RegExp(r'<i\b(?![^>]*val="0")').hasMatch(font)) map['italic'] = true;
      if (RegExp(r'<strike\b(?![^>]*val="0")').hasMatch(font)) map['strike'] = true;
    }
    final fill = RegExp(r'<fill\b[^>]*>([\s\S]*?)</fill>').firstMatch(xml)?.group(1);
    if (fill != null) {
      final c = resolveColor(RegExp(r'<bgColor\b[^>]*/>').firstMatch(fill)?.group(0)) ??
          resolveColor(RegExp(r'<fgColor\b[^>]*/>').firstMatch(fill)?.group(0));
      if (c != null) map['fill'] = c;
    }
    final border = RegExp(r'<border\b[^>]*>([\s\S]*?)</border>').firstMatch(xml)?.group(1);
    if (border != null && border.contains('style=')) {
      map['borderColor'] = resolveColor(RegExp(r'<color\b[^>]*/>').firstMatch(border)?.group(0)) ?? '000000';
    }
    return map;
  }

  /// The styles part as XML, with changed sections rewritten in place.
  String toXml() {
    if (!_dirty) return _xml;
    var xml = _xml;
    String section(String tag, List<String> items) => items.isEmpty
        ? ''
        : '<$tag count="${items.length}">${items.join()}</$tag>';
    final numFmtItems = [
      for (final e in numFmts.entries) '<numFmt numFmtId="${e.key}" formatCode="${_escapeAttr(e.value)}"/>',
    ];
    xml = _replaceOrInsert(xml, 'numFmts', section('numFmts', numFmtItems));
    xml = _replaceOrInsert(xml, 'fonts', section('fonts', fonts));
    xml = _replaceOrInsert(xml, 'fills', section('fills', fills));
    xml = _replaceOrInsert(xml, 'borders', section('borders', borders));
    xml = _replaceOrInsert(xml, 'cellXfs', section('cellXfs', xfs));
    xml = _replaceOrInsert(xml, 'dxfs', dxfs.isEmpty ? '<dxfs count="0"/>' : section('dxfs', dxfs));
    _xml = xml;
    _dirty = false;
    return xml;
  }

  static const List<String> _order = [
    'numFmts', 'fonts', 'fills', 'borders', 'cellStyleXfs', 'cellXfs', //
    'cellStyles', 'dxfs', 'tableStyles', 'colors', 'extLst',
  ];

  static String _replaceOrInsert(String xml, String tag, String fragment) {
    final existing = RegExp('<$tag\\b[^>]*/>|<$tag\\b[^>]*>[\\s\\S]*?</$tag>').firstMatch(xml);
    if (existing != null) return xml.replaceRange(existing.start, existing.end, fragment);
    if (fragment.isEmpty) return xml;
    final index = _order.indexOf(tag);
    for (var i = index + 1; i < _order.length; i++) {
      final next = RegExp('<${_order[i]}\\b').firstMatch(xml);
      if (next != null) return xml.replaceRange(next.start, next.start, fragment);
    }
    final end = xml.lastIndexOf('</styleSheet>');
    return end < 0 ? xml : xml.replaceRange(end, end, fragment);
  }
}
