import 'package:flutter/material.dart';

import 'text_normalizer.dart';

/// نگاشت یک‌به‌یک حرف‌ها برای مقایسهٔ فارسی بدون تغییر طول متن.
///
/// برخلاف [normalizeFa]، طول رشته عوض نمی‌شود تا جای دقیق کلمه‌ها در متن
/// اصلی برای هایلایت کردن گم نشود.
String foldFaSameLength(String input) {
  final sb = StringBuffer();
  for (final rune in input.runes) {
    var c = rune;
    if (c >= 0x06F0 && c <= 0x06F9) {
      c = 0x30 + (c - 0x06F0);
    } else if (c >= 0x0660 && c <= 0x0669) {
      c = 0x30 + (c - 0x0660);
    } else {
      switch (c) {
        case 0x064A: // ي
        case 0x0649: // ى
        case 0x0626: // ئ
          c = 0x06CC; // ی
          break;
        case 0x0643: // ك
          c = 0x06A9; // ک
          break;
        case 0x0629: // ة
          c = 0x0647; // ه
          break;
        case 0x0622: // آ
        case 0x0623: // أ
        case 0x0625: // إ
          c = 0x0627; // ا
          break;
        case 0x0624: // ؤ
          c = 0x0648; // و
          break;
        case 0x200C: // نیم‌فاصله
        case 0x200D:
        case 0x200E:
        case 0x200F:
          c = 0x20;
          break;
        default:
          if (c >= 0x41 && c <= 0x5A) c += 32;
          break;
      }
    }
    sb.writeCharCode(c);
  }
  return sb.toString();
}

/// جستجوی عبارت در متن؛ بازه‌ها بر اساس ایندکس متن اصلی برمی‌گردند.
List<({int start, int end})> findQueryRanges(String text, String? query) {
  final raw = (query ?? '').trim();
  if (raw.isEmpty || text.isEmpty) return const [];
  final foldedQuery = foldFaSameLength(raw);
  final foldedText = foldFaSameLength(text);
  if (foldedQuery.isEmpty) return const [];
  final result = <({int start, int end})>[];
  var from = 0;
  while (from <= foldedText.length - foldedQuery.length) {
    final index = foldedText.indexOf(foldedQuery, from);
    if (index < 0) break;
    result.add((start: index, end: index + foldedQuery.length));
    from = index + foldedQuery.length;
    if (result.length > 400) break;
  }
  return result;
}

bool textMatchesQuery(String text, String? query) {
  final raw = (query ?? '').trim();
  if (raw.isEmpty) return false;
  return foldFaSameLength(text).contains(foldFaSameLength(raw));
}

/// هایلایت کردن عبارت جستجوشده در یک متن ساده.
TextSpan highlightedTextSpan({
  required String text,
  String? query,
  TextStyle? style,
  TextStyle? highlightStyle,
}) {
  final ranges = findQueryRanges(text, query);
  if (ranges.isEmpty) return TextSpan(text: text, style: style);
  final mark = highlightStyle ??
      const TextStyle(
        backgroundColor: Color(0xFFFFE58A),
        fontWeight: FontWeight.w700,
        color: Color(0xFF1B1D24),
      );
  final children = <InlineSpan>[];
  var cursor = 0;
  for (final range in ranges) {
    if (range.start > cursor) {
      children.add(TextSpan(text: text.substring(cursor, range.start)));
    }
    children.add(
      TextSpan(text: text.substring(range.start, range.end), style: mark),
    );
    cursor = range.end;
  }
  if (cursor < text.length) {
    children.add(TextSpan(text: text.substring(cursor)));
  }
  return TextSpan(style: style, children: children);
}
