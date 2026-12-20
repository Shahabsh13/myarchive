import 'package:flutter/material.dart';

import '../../core/services.dart';
import '../../data/models/item.dart';
import '../screens/item_editor_screen.dart';
import 'action_sheet.dart';
import 'common.dart';

/// کادر گزینه‌های یک سند (لمس طولانی روی کارت سند): باز کردن، تغییر نام،
/// سنجاق، انتقال به پروژه و انتقال به سطل بازیافت.
Future<void> showItemActions(BuildContext context, Item item) {
  return showActionSheet(
    context,
    title: item.displayTitle,
    subtitle: item.projectId == null ? 'بدون پروژه' : 'در پروژه',
    actions: [
      SheetAction(
        icon: Icons.open_in_new,
        label: 'باز کردن',
        onTap: () => openItemEditor(context, item),
      ),
      SheetAction(
        icon: Icons.edit_outlined,
        label: 'تغییر نام',
        onTap: () async {
          final name = await showNameDialog(
            context,
            title: 'تغییر نام سند',
            initial: item.title,
            hint: 'نام سند',
          );
          if (name == null || name.isEmpty) return;
          await Services.items.rename(item.id, name);
        },
      ),
      SheetAction(
        icon: item.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
        label: item.isPinned ? 'برداشتن سنجاق' : 'سنجاق کردن',
        onTap: () => Services.items.setPinned(item.id, !item.isPinned),
      ),
      SheetAction(
        icon: Icons.drive_file_move_outline,
        label: 'انتقال به پروژه…',
        onTap: () async {
          final selected = await pickProject(
            context,
            title: 'انتقال «${item.displayTitle}» به',
            currentId: item.projectId,
          );
          if (selected == null) return;
          await Services.items.moveToProject(
            item.id,
            selected.isEmpty ? null : selected,
          );
        },
      ),
      SheetAction(
        icon: Icons.delete_outline,
        label: 'انتقال به سطل بازیافت',
        destructive: true,
        onTap: () {
          Services.items.softDelete(item.id);
          showUndoSnackBar(
            context,
            'به سطل بازیافت منتقل شد',
            onUndo: () => Services.items.restore(item.id),
          );
        },
      ),
    ],
  );
}
