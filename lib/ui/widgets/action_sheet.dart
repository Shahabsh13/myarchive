import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/project.dart';
import 'common.dart';

/// یک ردیف در کادر گزینه‌ها (منوی لمس طولانی).
class SheetAction {
  const SheetAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final String? subtitle;

  /// گزینهٔ حذف‌گونه با رنگ قرمز.
  final bool destructive;

  /// بعد از بسته شدن کادر اجرا می‌شود.
  final FutureOr<void> Function() onTap;
}

/// کادر گرد و زیبا از پایین صفحه با چند گزینه.
///
/// به‌جای آیکون‌های کوچک قلم و سطل روی کارت‌ها، گزینه‌ها اینجا با آیکون و
/// نوشته نشان داده می‌شوند. بعد از انتخاب، کادر بسته و کنش اجرا می‌شود.
Future<void> showActionSheet(
  BuildContext context, {
  String? title,
  String? subtitle,
  required List<SheetAction> actions,
}) {
  return showSoftSheet<void>(
    context,
    (sheetContext) => Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFBFAF7),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCD8CE),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              if (title != null && title.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(sheetContext).textTheme.titleMedium,
                        ),
                        if (subtitle != null && subtitle.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(sheetContext).textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              for (final action in actions)
                ListTile(
                  leading: Icon(
                    action.icon,
                    size: 21,
                    color: action.destructive
                        ? const Color(0xFFC0392B)
                        : AppTheme.ink,
                  ),
                  title: Text(
                    action.label,
                    style: TextStyle(
                      color: action.destructive
                          ? const Color(0xFFC0392B)
                          : AppTheme.ink,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  subtitle: action.subtitle == null
                      ? null
                      : Text(
                          action.subtitle!,
                          style: Theme.of(sheetContext).textTheme.bodySmall,
                        ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    Future<void>.microtask(action.onTap);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    ),
    rounded: false,
  );
}

/// پنجرهٔ سادهٔ گرفتن یک نام. `null` یعنی کاربر انصراف داد.
Future<String?> showNameDialog(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = 'نام',
  String confirmLabel = 'ذخیره',
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(dialogContext, controller.text.trim()),
          child: Text(confirmLabel),
        ),
      ],
    ),
  ).whenComplete(controller.dispose);
}

/// پروژه‌ها را به‌ترتیب پوشه‌بندی (والد قبل از فرزند) صاف می‌کند.
List<({Project project, int depth})> flattenProjects(List<Project> all) {
  final byParent = <String?, List<Project>>{};
  for (final project in all) {
    byParent.putIfAbsent(project.parentId, () => []).add(project);
  }
  final result = <({Project project, int depth})>[];
  final visited = <String>{};
  void visit(String? parentId, int depth) {
    for (final project in byParent[parentId] ?? const <Project>[]) {
      if (!visited.add(project.id)) continue;
      result.add((project: project, depth: depth));
      visit(project.id, depth + 1);
    }
  }

  visit(null, 0);
  // اگر پروژه‌ای به والد ناموجود وصل بود، از قلم نیفتد.
  for (final project in all) {
    if (visited.add(project.id)) {
      result.add((project: project, depth: 0));
    }
  }
  return result;
}

/// انتخاب پروژه (دسته) از یک کادر پایین.
///
/// `null` یعنی کادر بسته شد؛ رشتهٔ خالی یعنی «بدون دسته»؛ وگرنه شناسهٔ پروژه.
Future<String?> pickProject(
  BuildContext context, {
  String? title,
  String? currentId,
  bool allowNone = true,
  String noneLabel = 'بدون دسته',
}) async {
  final all = await Services.projects.all();
  if (!context.mounted) return null;
  final flat = flattenProjects(all);

  return showSoftSheet<String>(
    context,
    (sheetContext) => Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFBFAF7),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            Container(
              width: 44,
              height: 4,
              margin: const EdgeInsets.fromLTRB(0, 10, 0, 8),
              alignment: Alignment.center,
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFDCD8CE),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            if (title != null && title.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    title.trim(),
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
              ),
            if (allowNone)
              ListTile(
                leading: const Icon(
                  Icons.folder_off_outlined,
                  size: 20,
                  color: AppTheme.subtle,
                ),
                title: Text(noneLabel),
                trailing: (currentId == null || currentId.isEmpty)
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, ''),
              ),
            if (flat.isEmpty && !allowNone)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'هنوز پروژه‌ای نساخته‌اید. از تب پروژه‌ها بسازید.',
                  style: Theme.of(sheetContext).textTheme.bodySmall,
                ),
              ),
            for (final entry in flat)
              ListTile(
                contentPadding: EdgeInsetsDirectional.only(
                  start: 20 + entry.depth * 18.0,
                  end: 20,
                ),
                leading: Icon(
                  entry.depth == 0
                      ? Icons.folder_rounded
                      : Icons.subdirectory_arrow_left,
                  size: 20,
                  color: Color(entry.project.color),
                ),
                title: Text(entry.project.name),
                trailing: currentId == entry.project.id
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, entry.project.id),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
    rounded: false,
  );
}
