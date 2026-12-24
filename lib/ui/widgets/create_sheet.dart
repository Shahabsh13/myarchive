import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'office_ribbon.dart';

/// نوع چیزی که کاربر می‌خواهد بسازد.
enum CreateKind { excel, word, note }

/// پنجرهٔ «فایل تازه» به سبک صفحهٔ New در Office: اکسل، ورد و یادداشت.
///
/// با لمس هر برگ، همان نوع ساخته می‌شود (بدون دکمهٔ اضافه).
Future<CreateKind?> showCreateSheet(BuildContext context) {
  return showModalBottomSheet<CreateKind>(
    context: context,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (_) => const _CreateSheet(),
  );
}

class _CreateSheet extends StatelessWidget {
  const _CreateSheet();

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(14, 8, 14, 14 + bottomInset),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        boxShadow: [
          BoxShadow(
            color: Color(0x26000000),
            blurRadius: 20,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFC8C6C4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'New',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: OfficeStyle.ink,
                    ),
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => Navigator.pop(context),
                  child: const Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(Icons.close, size: 20, color: OfficeStyle.ink),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _CreateTile(
                    kind: CreateKind.excel,
                    leading: Text(
                      'X',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        height: 1,
                      ),
                    ),
                    color: OfficeStyle.excel,
                    title: 'Excel Workbook',
                    subtitle: 'Blank workbook',
                  ),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: _CreateTile(
                    kind: CreateKind.word,
                    leading: Text(
                      'W',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        height: 1,
                      ),
                    ),
                    color: OfficeStyle.word,
                    title: 'Word Document',
                    subtitle: 'Blank document',
                  ),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: _CreateTile(
                    kind: CreateKind.note,
                    leading: Icon(
                      Icons.edit_note_rounded,
                      size: 28,
                      color: Colors.white,
                    ),
                    color: Color(0xFFB8892B),
                    title: 'یادداشت',
                    subtitle: 'سند متنی',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'روی هر برگ بزن؛ فایل همان‌جا ساخته و باز می‌شود.',
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: OfficeStyle.soft),
            ),
          ],
        ),
      ),
    );
  }
}

/// یک برگ از پنجره؛ خودش دکمه است و با لمس ساخته می‌شود.
class _CreateTile extends StatelessWidget {
  const _CreateTile({
    required this.kind,
    required this.leading,
    required this.color,
    required this.title,
    required this.subtitle,
  });

  final CreateKind kind;
  final Widget leading;
  final Color color;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.pop(context, kind);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: OfficeStyle.line),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: leading,
              ),
              const SizedBox(height: 8),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: OfficeStyle.ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                textDirection: TextDirection.rtl,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: OfficeStyle.soft),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
