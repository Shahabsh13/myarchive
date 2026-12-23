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
    (sheetContext) => _SheetSurface(
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _SheetHandle(),
                if (title != null && title.trim().isNotEmpty)
                  _SheetHeader(title: title.trim(), subtitle: subtitle?.trim()),
                for (var i = 0; i < actions.length; i++) ...[
                  if (actions[i].destructive &&
                      i > 0 &&
                      !actions[i - 1].destructive)
                    const _SheetSectionDivider(),
                  _SheetOption(
                    icon: actions[i].icon,
                    label: actions[i].label,
                    subtitle: actions[i].subtitle,
                    destructive: actions[i].destructive,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      Future<void>.microtask(actions[i].onTap);
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
    rounded: false,
  );
}

const Color _sheetBg = Color(0xFFFBFAF7);
const Color _danger = Color(0xFFC0392B);
const Color _dangerSoft = Color(0xFFF9E4E1);

/// بدنهٔ مشترک کادرهای پایین صفحه: گوشه‌های نرم، سایهٔ ملایم و زمینهٔ روشن.
class _SheetSurface extends StatelessWidget {
  const _SheetSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        color: _sheetBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Color(0x290E2418),
            blurRadius: 32,
            offset: Offset(0, -10),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// دستگیرهٔ کوچک بالای کادر.
class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 42,
        height: 4.5,
        margin: const EdgeInsets.only(top: 10, bottom: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFD8D2C6),
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
  }
}

/// عنوان و زیرعنوان کادر.
class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontSize: 15.5,
              height: 1.35,
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
            ),
          ],
        ],
      ),
    );
  }
}

/// خط جداکنندهٔ نرم بین گروه گزینه‌ها و گزینهٔ حذف.
class _SheetSectionDivider extends StatelessWidget {
  const _SheetSectionDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      child: Container(height: 1, color: const Color(0xFFEFE7D8)),
    );
  }
}

/// یک ردیف گزینه با آیکون در قاب رنگی، نوشته و زیرعنوان اختیاری.
class _SheetOption extends StatelessWidget {
  const _SheetOption({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.destructive = false,
    this.iconColor,
    this.iconBackground,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;
  final bool destructive;
  final Color? iconColor;
  final Color? iconBackground;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = destructive ? _danger : AppTheme.ink;
    final accent = destructive ? _danger : AppTheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1.5),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          splashColor: accent.withValues(alpha: 0.08),
          highlightColor: accent.withValues(alpha: 0.04),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: destructive
                        ? _dangerSoft
                        : (iconBackground ?? AppTheme.primarySoft),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    icon,
                    size: 20,
                    color: destructive ? _danger : (iconColor ?? accent),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 14.3,
                          fontWeight: FontWeight.w600,
                          color: fg,
                          height: 1.35,
                        ),
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                        const SizedBox(height: 1),
                        Text(
                          subtitle!.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              theme.textTheme.bodySmall?.copyWith(height: 1.4),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 8),
                  trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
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
          onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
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

  final noneSelected = currentId == null || currentId.isEmpty;
  const check = Icon(
    Icons.check_circle_rounded,
    size: 20,
    color: AppTheme.primary,
  );

  return showSoftSheet<String>(
    context,
    (sheetContext) => _SheetSurface(
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _SheetHandle(),
                if (title != null && title.trim().isNotEmpty)
                  _SheetHeader(title: title.trim()),
                if (allowNone)
                  _SheetOption(
                    icon: Icons.folder_off_outlined,
                    label: noneLabel,
                    iconColor: AppTheme.subtle,
                    iconBackground: const Color(0xFFF0EBE0),
                    trailing: noneSelected ? check : null,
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
                  Padding(
                    padding:
                        EdgeInsetsDirectional.only(start: entry.depth * 16.0),
                    child: _SheetOption(
                      icon: entry.depth == 0
                          ? Icons.folder_rounded
                          : Icons.subdirectory_arrow_left,
                      label: entry.project.name,
                      iconColor: Color(entry.project.color),
                      iconBackground:
                          Color(entry.project.color).withValues(alpha: 0.16),
                      trailing: currentId == entry.project.id ? check : null,
                      onTap: () =>
                          Navigator.pop(sheetContext, entry.project.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
    rounded: false,
  );
}
