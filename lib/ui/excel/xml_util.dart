/// Small XML helpers shared by the workbook reader and writer.
library;

String xmlAttr(String attrs, String name) =>
    RegExp('(?:^|\\s)${RegExp.escape(name)}="([^"]*)"').firstMatch(attrs)?.group(1) ?? '';

/// Like [xmlAttr] but null when the attribute is missing.
String? xmlAttrOrNull(String attrs, String name) =>
    RegExp('(?:^|\\s)${RegExp.escape(name)}="([^"]*)"').firstMatch(attrs)?.group(1);

String xmlSetAttr(String attrs, String name, String? value) {
  final pattern = RegExp('\\s*(?<![\\w:])${RegExp.escape(name)}="[^"]*"');
  final cleaned = attrs.replaceAll(pattern, '');
  if (value == null) return cleaned;
  return '$cleaned $name="$value"';
}

String xmlEscape(String input) => input
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Escapes text content and Excel's control characters (`_x000D_` style).
String xmlEscapeText(String input) {
  final escaped = input.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  final b = StringBuffer();
  for (final unit in escaped.codeUnits) {
    if (unit < 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D) {
      b.write('_x${unit.toRadixString(16).toUpperCase().padLeft(4, '0')}_');
    } else {
      b.writeCharCode(unit);
    }
  }
  return b.toString();
}

String xmlUnescape(String input) {
  var out = input.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) => _char(m.group(1)!, 16));
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) => _char(m.group(1)!, 10));
  out = out.replaceAllMapped(RegExp(r'_x([0-9A-Fa-f]{4})_'), (m) => _char(m.group(1)!, 16));
  return out
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}

String _char(String code, int radix) {
  final v = int.tryParse(code, radix: radix);
  if (v == null || v <= 0 || v > 0x10FFFF) return '';
  return String.fromCharCode(v);
}

/// All `<t>` runs of a string item joined (shared strings, inline strings,
/// comment text), skipping phonetic runs.
String xmlTextRuns(String xml) {
  final cleaned = xml.replaceAll(RegExp(r'<rPh\b[\s\S]*?</rPh>'), '');
  final b = StringBuffer();
  for (final m in RegExp(r'<(?:\w+:)?t(?:\s[^>]*)?>([\s\S]*?)</(?:\w+:)?t>|<(?:\w+:)?t\s*/>').allMatches(cleaned)) {
    b.write(xmlUnescape(m.group(1) ?? ''));
  }
  return b.toString();
}

/// One top-level child element: tag (with prefix), start and end offsets.
class XmlChild {
  XmlChild(this.tag, this.start, this.end);
  final String tag;
  final int start;
  final int end;
}

final RegExp _tagRe = RegExp(r'''<(/?)([A-Za-z_][\w:.\-]*)((?:[^>"']|"[^"]*"|'[^']*')*?)(/?)>''');

/// The direct children of the element whose content spans [from]..[to].
/// `<sheetData>` content is skipped quickly.
List<XmlChild> xmlChildren(String xml, int from, int to) {
  final out = <XmlChild>[];
  var depth = 0;
  var i = from;
  String? openTag;
  var openStart = 0;
  while (i < to) {
    final lt = xml.indexOf('<', i);
    if (lt < 0 || lt >= to) break;
    if (xml.startsWith('<!--', lt)) {
      final end = xml.indexOf('-->', lt);
      i = end < 0 ? to : end + 3;
      continue;
    }
    if (xml.startsWith('<?', lt)) {
      final end = xml.indexOf('?>', lt);
      i = end < 0 ? to : end + 2;
      continue;
    }
    if (xml.startsWith('<![CDATA[', lt)) {
      final end = xml.indexOf(']]>', lt);
      i = end < 0 ? to : end + 3;
      continue;
    }
    final m = _tagRe.matchAsPrefix(xml, lt);
    if (m == null) {
      i = lt + 1;
      continue;
    }
    final closing = m.group(1) == '/';
    final selfClosing = m.group(4) == '/';
    final tag = m.group(2)!;
    if (closing) {
      depth--;
      if (depth == 0 && openTag != null) {
        out.add(XmlChild(openTag, openStart, m.end));
        openTag = null;
      }
      i = m.end;
      continue;
    }
    if (depth == 0) {
      if (selfClosing) {
        out.add(XmlChild(tag, lt, m.end));
        i = m.end;
        continue;
      }
      openTag = tag;
      openStart = lt;
      depth = 1;
      if (tag == 'sheetData') {
        final close = xml.indexOf('</sheetData>', m.end);
        if (close >= 0) {
          out.add(XmlChild(tag, lt, close + '</sheetData>'.length));
          openTag = null;
          depth = 0;
          i = close + '</sheetData>'.length;
          continue;
        }
      }
      i = m.end;
      continue;
    }
    if (!selfClosing) depth++;
    i = m.end;
  }
  return out;
}

/// Relationship entries of a `.rels` part: id → (type suffix, target, mode).
Map<String, (String, String, String)> parseRels(String? xml) {
  final out = <String, (String, String, String)>{};
  if (xml == null) return out;
  for (final m in RegExp(r'<Relationship\b([^>]*?)/?>').allMatches(xml)) {
    final a = m.group(1) ?? '';
    final id = xmlAttr(a, 'Id');
    if (id.isEmpty) continue;
    out[id] = (xmlAttr(a, 'Type'), xmlUnescape(xmlAttr(a, 'Target')), xmlAttr(a, 'TargetMode'));
  }
  return out;
}

/// Resolves a relationship target against the folder of [sourcePart].
String resolvePartPath(String sourcePart, String target) {
  if (target.startsWith('/')) return target.substring(1);
  final slash = sourcePart.lastIndexOf('/');
  final base = slash < 0 ? <String>[] : sourcePart.substring(0, slash).split('/');
  for (final piece in target.split('/')) {
    if (piece == '..') {
      if (base.isNotEmpty) base.removeLast();
    } else if (piece != '.' && piece.isNotEmpty) {
      base.add(piece);
    }
  }
  return base.join('/');
}

/// A relative target from [sourcePart]'s folder to [part].
String relativeTarget(String sourcePart, String part) {
  final from = sourcePart.split('/')..removeLast();
  final to = part.split('/');
  var common = 0;
  while (common < from.length && common < to.length - 1 && from[common] == to[common]) {
    common++;
  }
  final ups = List.filled(from.length - common, '..');
  return [...ups, ...to.sublist(common)].join('/');
}

/// The `.rels` part path of a part.
String relsPathOf(String part) {
  final slash = part.lastIndexOf('/');
  return slash < 0 ? '_rels/$part.rels' : '${part.substring(0, slash)}/_rels/${part.substring(slash + 1)}.rels';
}

const String kRelNs = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const String kMainNs = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const String kXmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';

/// Builds a `.rels` part from id → (type, target, mode).
String buildRels(Map<String, (String, String, String)> rels) {
  final b = StringBuffer('$kXmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">');
  rels.forEach((id, r) {
    b.write('<Relationship Id="${xmlEscape(id)}" Type="${xmlEscape(r.$1)}" Target="${xmlEscape(r.$2)}"');
    if (r.$3.isNotEmpty) b.write(' TargetMode="${r.$3}"');
    b.write('/>');
  });
  b.write('</Relationships>');
  return b.toString();
}

/// A relationship id not used in [rels].
String freeRelId(Map<String, Object?> rels) {
  var n = rels.length + 1;
  while (rels.containsKey('rId$n')) {
    n++;
  }
  return 'rId$n';
}
