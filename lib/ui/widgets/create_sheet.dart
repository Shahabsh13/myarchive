import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';

/// نوع چیزی که کاربر می‌خواهد بسازد.
enum CreateKind { excel, word, note }

/// پنجرهٔ «فایل تازه»: سه برگهٔ اکسل، ورد و سند.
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
      padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + bottomInset),
      decoration: const BoxDecoration(
        color: Color(0xFFFDFDFB),
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        boxShadow: [
          BoxShadow(
            color: Color(0x26000000),
            blurRadius: 24,
            offset: Offset(0, -6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 5,
            decoration: BoxDecoration(
              color: const Color(0xFFE3E0D8),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'چه چیزی بسازیم؟',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.ink,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: const BoxDecoration(
                    color: Color(0xFFF1F0EB),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.close,
                    size: 16,
                    color: Color(0xFF6B776F),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const Row(
            children: [
              Expanded(
                child: _CreateTab(
                  kind: CreateKind.excel,
                  label: 'اکسل',
                  hint: 'برگهٔ Excel',
                  icon: Icons.table_chart_outlined,
                  color: Color(0xFF217346),
                  tint: Color(0xFFE6F2EC),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: _CreateTab(
                  kind: CreateKind.word,
                  label: 'ورد',
                  hint: 'سند Word',
                  icon: Icons.article_outlined,
                  color: Color(0xFF2B579A),
                  tint: Color(0xFFE8F0FB),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: _CreateTab(
                  kind: CreateKind.note,
                  label: 'سند',
                  hint: 'یادداشت متنی',
                  icon: Icons.edit_note_rounded,
                  color: Color(0xFFB8892B),
                  tint: Color(0xFFFBF2DE),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'روی هر برگ بزن؛ فایل همان‌جا ساخته و باز می‌شود.',
            style: TextStyle(fontSize: 11, color: Color(0xFF8A938D)),
          ),
        ],
      ),
    );
  }
}

/// یک برگ از پنجره؛ خودش دکمه است و با لمس ساخته می‌شود.
class _CreateTab extends StatelessWidget {
  const _CreateTab({
    required this.kind,
    required this.label,
    required this.hint,
    required this.icon,
    required this.color,
    required this.tint,
  });

  final CreateKind kind;
  final String label;
  final String hint;
  final IconData icon;
  final Color color;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.pop(context, kind);
        },
        child: Ink(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withValues(alpha: 0.22)),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [tint, Colors.white],
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x12000000),
                blurRadius: 10,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.13),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 22, color: color),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                hint,
                style: const TextStyle(
                  fontSize: 10,
                  color: Color(0xFF7B867F),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
