import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/services.dart';
import '../../data/models/file_record.dart';
import 'action_sheet.dart';
import 'blocks/block_views.dart' show showFileLabelDialog;

/// کادر گزینه‌های یک فایل (لمس طولانی روی کارت فایل).
///
/// [onSelect] اگر داده شود، گزینهٔ «انتخاب» برای ورود به حالت انتخاب چندتایی
/// نشان داده می‌شود.
Future<void> showFileActions(
  BuildContext context,
  FileRecord record, {
  VoidCallback? onSelect,
}) {
  final subtitle = [
    if ((record.projectName ?? '').trim().isNotEmpty)
      'دسته: ${record.projectName!.trim()}',
    if ((record.ownerTitle ?? '').trim().isNotEmpty)
      'در: ${record.ownerTitle!.trim()}',
  ].join(' · ');

  return showActionSheet(
    context,
    title: record.displayName,
    subtitle: subtitle,
    actions: [
      if (onSelect != null)
        SheetAction(
          icon: Icons.check_circle_outline,
          label: 'انتخاب',
          subtitle: 'برای انتقال یا حذف گروهی',
          onTap: onSelect,
        ),
      SheetAction(
        icon: Icons.edit_outlined,
        label: 'تغییر نام برچسب',
        onTap: () async {
          final result = await showFileLabelDialog(
            context,
            current: record.label,
            originalName: record.originalName,
          );
          if (result == null) return;
          await Services.files.rename(record.id, result);
        },
      ),
      SheetAction(
        icon: Icons.drive_file_move_outline,
        label: 'قرار دادن در پروژه…',
        onTap: () => assignProjectToFile(context, record),
      ),
      SheetAction(
        icon: Icons.sync,
        label: 'جایگزینی با نسخهٔ جدید',
        onTap: () => _replaceVersion(context, record),
      ),
      SheetAction(
        icon: Icons.ios_share,
        label: 'اشتراک‌گذاری',
        onTap: () => _share(context, record),
      ),
      SheetAction(
        icon: Icons.delete_outline,
        label: 'حذف',
        destructive: true,
        onTap: () => confirmDeleteFile(context, record),
      ),
    ],
  );
}

/// قرار دادن یک فایل در یک دسته (پروژه).
///
/// فایلی که داخل سندِ پروژه‌دار است دسته‌اش را از سند می‌گیرد و پیام می‌دهد.
Future<void> assignProjectToFile(
  BuildContext context,
  FileRecord record,
) async {
  if (record.itemId != null) {
    final owner = await Services.items.byId(record.itemId!);
    if (owner?.projectId != null) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'این فایل داخل سند «${owner!.displayTitle}» است و دسته‌اش را از سند می‌گیرد.',
          ),
        ),
      );
      return;
    }
  }
  if (!context.mounted) return;
  final selected = await pickProject(
    context,
    title: 'قرار دادن «${record.displayName}» در',
    currentId: record.projectId,
  );
  if (selected == null) return;
  final projectId = selected.isEmpty ? null : selected;
  await Services.files.setProject(record.id, projectId);
  if (!context.mounted) return;
  String? name;
  if (projectId != null) {
    name = (await Services.projects.byId(projectId))?.name;
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        name == null
            ? 'از دسته برداشته شد'
            : 'در دستهٔ «$name» گذاشته شد',
      ),
    ),
  );
}

/// تأیید و حذف یک فایل از حافظهٔ برنامه.
Future<void> confirmDeleteFile(
  BuildContext context,
  FileRecord record,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('حذف فایل؟'),
      content: Text(
        '«${record.displayName}» از حافظهٔ برنامه حذف می‌شود. این کار '
        'قابل بازگشت نیست.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('حذف'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  await Services.files.delete(record.id);
}

Future<void> _replaceVersion(BuildContext context, FileRecord record) async {
  final picked = await FilePicker.pickFiles();
  if (picked.isEmpty) return;
  final file = picked.first;
  if (file.path == null) return;
  await Services.files.replaceContent(
    fileId: record.id,
    sourcePath: file.path!,
    originalName: file.name,
  );
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
  );
}

Future<void> _share(BuildContext context, FileRecord record) async {
  final file = await Services.store.absolute(record.storedPath);
  if (!await file.exists()) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('فایل روی گوشی پیدا نشد.')),
    );
    return;
  }
  if (!context.mounted) return;
  final box = context.findRenderObject() as RenderBox?;
  await Share.shareXFiles(
    [XFile(file.path)],
    subject: record.displayName,
    sharePositionOrigin: box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size,
  );
}
