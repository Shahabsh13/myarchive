import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/project_templates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/models/file_record.dart';
import '../../data/models/item.dart';
import '../../data/models/project.dart';
import '../widgets/action_sheet.dart';
import '../widgets/common.dart';
import '../widgets/file_actions.dart';
import '../widgets/file_tile.dart';
import '../widgets/item_actions.dart';
import 'file_preview_sheet.dart';
import 'item_editor_screen.dart';

/// تب پروژه‌ها: فضاهای موضوعی و آیتم‌های بی‌پروژه.
class ProjectsScreen extends StatelessWidget {
  const ProjectsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ValueListenableBuilder<int>(
        valueListenable: AppEvents.revision,
        builder: (context, revision, __) {
          return RefreshIndicator(
            onRefresh: () async => AppEvents.bump(),
            child: ListView(
              padding: const EdgeInsets.only(bottom: 100),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                  child: Row(
                    children: [
                      Text(
                        'پروژه‌ها و فضاها',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'پروژهٔ جدید',
                        onPressed: () => _createProject(context),
                        icon: const Icon(Icons.create_new_folder_outlined),
                      ),
                    ],
                  ),
                ),
                _ProjectList(key: ValueKey(revision)),
                const SectionHeader(
                  title: 'بدون پروژه',
                  icon: Icons.inbox_outlined,
                ),
                _LooseItems(key: ValueKey(revision)),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _createProject(BuildContext context) async {
    final template = await _pickTemplate(context);
    if (template == null || !context.mounted) return;
    await askProjectName(context, template: template);
  }

  /// انتخاب قالب پروژهٔ تازه.
  Future<ProjectTemplate?> _pickTemplate(BuildContext context) {
    return showSoftSheet<ProjectTemplate>(
      context,
      (sheetContext) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFFFBFAF7),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const SheetGrabber(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'قالب پروژه',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
              ),
              for (final template in projectTemplates)
                ListTile(
                  leading: Icon(_templateIcon(template.icon), size: 20),
                  title: Text(template.name),
                  subtitle: Text(
                    template.description,
                    style: Theme.of(sheetContext).textTheme.bodySmall,
                  ),
                  onTap: () => Navigator.pop(sheetContext, template),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _templateIcon(String key) {
  switch (key) {
    case 'work':
      return Icons.work_outline;
    case 'meeting':
      return Icons.groups_outlined;
    case 'journal':
      return Icons.menu_book_outlined;
    default:
      return Icons.folder_outlined;
  }
}

/// پرسیدن نام پروژه یا پوشه و ساخت آن.
Future<void> askProjectName(
  BuildContext context, {
  String? parentId,
  ProjectTemplate? template,
}) async {
  final controller = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(parentId == null ? 'پروژهٔ جدید' : 'پوشهٔ جدید'),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'نام'),
        onSubmitted: (value) => Navigator.pop(dialogContext, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text),
          child: const Text('ساخت'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (name == null || name.trim().isEmpty) return;
  final project = await Services.projects.create(name, parentId: parentId);
  if (template != null && template.items.isNotEmpty) {
    await Services.projectTemplates.apply(template, project.id);
  }
}

/// کادر گزینه‌های یک پروژه/پوشه (لمس طولانی).
Future<void> showProjectActions(
  BuildContext context,
  Project project, {
  bool popIfNested = false,
}) {
  return showActionSheet(
    context,
    title: project.name,
    subtitle: project.parentId == null ? 'پروژه' : 'پوشه',
    actions: [
      SheetAction(
        icon: Icons.edit_outlined,
        label: 'تغییر نام',
        onTap: () async {
          final name = await showNameDialog(
            context,
            title:
                project.parentId == null ? 'تغییر نام پروژه' : 'تغییر نام پوشه',
            initial: project.name,
            hint: 'نام',
          );
          if (name == null || name.isEmpty) return;
          await Services.projects.rename(project.id, name);
        },
      ),
      if (project.folderCount == 0)
        SheetAction(
          icon: Icons.drive_file_move_outline,
          label: 'انتقال به پوشه…',
          onTap: () => moveProjectToFolder(
            context,
            project,
            popIfNested: popIfNested,
          ),
        ),
      SheetAction(
        icon: Icons.delete_outline,
        label: 'حذف',
        destructive: true,
        onTap: () => confirmDeleteProject(context, project),
      ),
    ],
  );
}

/// تأیید و حذف پروژه؛ سندها و فایل‌ها پاک نمی‌شوند و بی‌پروژه می‌شوند.
Future<void> confirmDeleteProject(BuildContext context, Project project) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('حذف «${project.name}»؟'),
      content: const Text(
        'آیتم‌ها و فایل‌های داخل پروژه حذف نمی‌شوند و به «بدون پروژه» می‌روند.',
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
  await Services.projects.delete(project.id);
}

/// انتخاب پوشهٔ والد برای یک پروژه (یا بازگشت به سطح اول).
Future<void> moveProjectToFolder(
  BuildContext context,
  Project project, {
  bool popIfNested = false,
}) async {
  // پروژه‌ای که پوشه دارد نمی‌تواند داخل پروژهٔ دیگری برود (پوشه فقط یک سطح).
  if (project.folderCount > 0) return;
  final roots = await Services.projects.roots();
  if (!context.mounted) return;
  final navigator = Navigator.of(context);

  final target = await showSoftSheet<String?>(
    context,
    (sheetContext) => Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFBFAF7),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const SheetGrabber(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  'انتقال «${project.name}» به',
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined, size: 20),
              title: const Text('سطح اول'),
              onTap: () => Navigator.pop(sheetContext, ''),
            ),
            for (final root in roots)
              if (root.id != project.id && root.id != project.parentId)
                ListTile(
                  leading: const Icon(Icons.folder, size: 20),
                  title: Text(root.name),
                  onTap: () => Navigator.pop(sheetContext, root.id),
                ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );

  if (target == null) return;
  final parentId = target.isEmpty ? null : target;
  final moved = await Services.projects.moveTo(project.id, parentId);
  if (!context.mounted) return;
  if (!moved) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('انتقال انجام نشد.')),
    );
    return;
  }
  // پروژه دیگر در این فهرست نیست؛ از صفحهٔ جزئیات به فهرست برگرد.
  if (popIfNested && parentId != null) navigator.pop();
}

class _ProjectList extends StatelessWidget {
  const _ProjectList({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Project>>(
      future: Services.projects.roots(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final projects = snapshot.data!;
        if (projects.isEmpty) {
          return const EmptyHint(
            icon: Icons.folder_open_outlined,
            text: 'هنوز پروژه‌ای نساخته‌اید. با آیکن پوشه در بالا شروع کنید.',
          );
        }
        return Column(
          children: [
            for (final project in projects)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ProjectDetailScreen(project: project),
                    ),
                  ),
                  onLongPress: () {
                    HapticFeedback.mediumImpact();
                    showProjectActions(context, project);
                  },
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: AppTheme.cardShadow,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: Color(project.color).withOpacity(0.14),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            Icons.folder_rounded,
                            color: Color(project.color),
                            size: 21,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                project.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14.5,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  '${DualDate.persianDigits('${project.itemCount}')} مورد',
                                  if (project.fileCount > 0)
                                    '${DualDate.persianDigits('${project.fileCount}')} فایل',
                                  if (project.folderCount > 0)
                                    '${DualDate.persianDigits('${project.folderCount}')} پوشه',
                                ].join(' · '),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// ردیف یک پوشه در صفحهٔ پروژه.
class _FolderRow extends StatelessWidget {
  const _FolderRow({
    required this.project,
    required this.onTap,
    this.onLongPress,
  });

  final Project project;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(
              Icons.folder_rounded,
              size: 20,
              color: Color(project.color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                project.name,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              DualDate.persianDigits('${project.itemCount}'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.chevron_left,
              size: 18,
              color: Color(0xFFB4B0A6),
            ),
          ],
        ),
      ),
    );
  }
}

class _LooseItems extends StatelessWidget {
  const _LooseItems({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Item>>(
      future: Services.items.withoutProject(),
      builder: (context, snapshot) {
        final items = snapshot.data ?? const <Item>[];
        if (items.isEmpty) {
          return const EmptyHint(
            icon: Icons.inbox_outlined,
            text: 'همهٔ اسناد در پروژه‌ها دسته‌بندی شده‌اند.',
          );
        }
        return Column(
          children: [
            for (final item in items)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 3),
                child: ItemCard(
                  item: item,
                  onTap: () => openItemEditor(context, item),
                  onLongPress: () {
                    HapticFeedback.mediumImpact();
                    showItemActions(context, item);
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

class ProjectDetailScreen extends StatelessWidget {
  const ProjectDetailScreen({super.key, required this.project});

  final Project project;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(project.name),
        actions: [
          // پوشه فقط یک سطح است: داخل پوشه دکمهٔ «پوشهٔ جدید» نیست.
          if (project.parentId == null)
            IconButton(
              tooltip: 'پوشهٔ جدید',
              onPressed: () => askProjectName(context, parentId: project.id),
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
          IconButton(
            tooltip: 'افزودن فایل به پروژه',
            onPressed: () => _importFile(context),
            icon: const Icon(Icons.upload_file_outlined),
          ),
          if (project.folderCount == 0)
            PopupMenuButton<String>(
              tooltip: 'بیشتر',
              onSelected: (value) {
                if (value == 'move') {
                  moveProjectToFolder(context, project, popIfNested: true);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'move',
                  child: Text('انتقال به پوشه…'),
                ),
              ],
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          final item = await Services.items.create(projectId: project.id);
          if (!context.mounted) return;
          await openItemEditor(context, item);
        },
        child: const Icon(Icons.add),
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: AppEvents.revision,
        builder: (context, _, __) {
          return FutureBuilder<List<Object>>(
            future: Future.wait<Object>([
              Services.projects.childrenOf(project.id),
              Services.items.byProject(project.id),
              Services.files.byProject(project.id),
            ]),
            builder: (context, snapshot) {
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final folders = snapshot.data![0] as List<Project>;
              final items = snapshot.data![1] as List<Item>;
              final files = snapshot.data![2] as List<FileRecord>;

              if (folders.isEmpty && items.isEmpty && files.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      project.parentId == null
                          ? 'این پروژه هنوز پوشه، سند یا فایلی ندارد. با آیکون بارگذاری بالا فایل اضافه کنید.'
                          : 'این پوشه هنوز سند یا فایلی ندارد. با آیکون بارگذاری بالا فایل اضافه کنید.',
                    ),
                  ),
                );
              }

              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
                children: [
                  if (folders.isNotEmpty) ...[
                    Text(
                      'پوشه‌ها',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    for (final folder in folders)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _FolderRow(
                          project: folder,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  ProjectDetailScreen(project: folder),
                            ),
                          ),
                          onLongPress: () {
                            HapticFeedback.mediumImpact();
                            showProjectActions(
                              context,
                              folder,
                              popIfNested: true,
                            );
                          },
                        ),
                      ),
                    if (items.isNotEmpty || files.isNotEmpty)
                      const SizedBox(height: 10),
                  ],
                  if (files.isNotEmpty) ...[
                    _ProjectFilesSection(files: files),
                    if (items.isNotEmpty) const SizedBox(height: 10),
                  ],
                  if (items.isNotEmpty) ...[
                    Text(
                      'اسناد',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    for (final item in items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ItemCard(
                          item: item,
                          onTap: () => openItemEditor(context, item),
                          onLongPress: () {
                            HapticFeedback.mediumImpact();
                            showItemActions(context, item);
                          },
                        ),
                      ),
                  ],
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// افزودن فایل مستقیم به همین پروژه، بدون نیاز به ساخت سند.
  Future<void> _importFile(BuildContext context) async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final file = picked.first;
    if (file.path == null) return;
    final added = await Services.files.addFile(
      sourcePath: file.path!,
      originalName: file.name,
      projectId: project.id,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added.duplicate
              ? '«${file.name}» از قبل در کتابخانه بود؛ در همین پروژه ثبت شد'
              : '«${file.name}» به پروژه اضافه شد',
        ),
      ),
    );
  }
}

/// بخش فایل‌های صفحهٔ پروژه: همراه با مرتب‌سازی و فیلتر نوع فایل.
class _ProjectFilesSection extends StatefulWidget {
  const _ProjectFilesSection({required this.files});

  final List<FileRecord> files;

  @override
  State<_ProjectFilesSection> createState() => _ProjectFilesSectionState();
}

class _ProjectFilesSectionState extends State<_ProjectFilesSection> {
  String _sort = 'new';
  String _group = 'all';

  static const Map<String, String> _sortLabels = {
    'new': 'جدیدترین',
    'name': 'نام',
    'size': 'حجم',
  };

  static const Map<String, String> _groupLabels = {
    'all': 'همه نوع‌ها',
    'image': 'عکس‌ها',
    'pdf': 'PDF',
    'excel': 'اکسل',
    'word': 'ورد',
    'other': 'سایر',
  };

  List<FileRecord> get _visible {
    final list = widget.files
        .where((f) => _group == 'all' || extGroupOf(f.ext) == _group)
        .toList();
    switch (_sort) {
      case 'name':
        list.sort(
          (a, b) => a.displayName.toLowerCase().compareTo(
                b.displayName.toLowerCase(),
              ),
        );
      case 'size':
        list.sort((a, b) => b.size.compareTo(a.size));
      default:
        list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    return list;
  }

  /// دکمهٔ کوچک منوی مرتب‌سازی یا فیلتر، هم‌سبک با دکمهٔ دستهٔ کتابخانه.
  Widget _menuButton({
    required IconData icon,
    required String label,
    required List<PopupMenuEntry<String>> Function() itemBuilder,
    required ValueChanged<String> onSelected,
  }) {
    return PopupMenuButton<String>(
      tooltip: '',
      position: PopupMenuPosition.under,
      color: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: onSelected,
      itemBuilder: (_) => itemBuilder(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: AppTheme.primary),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.ink,
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 17, color: AppTheme.subtle),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final files = _visible;
    final groupActive = _group != 'all';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              'فایل‌ها',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const Spacer(),
            _menuButton(
              icon: Icons.swap_vert,
              label: _sortLabels[_sort]!,
              itemBuilder: () => [
                for (final entry in _sortLabels.entries)
                  PopupMenuItem(
                    value: entry.key,
                    child: Row(
                      children: [
                        Icon(
                          _sort == entry.key
                              ? Icons.check_circle_rounded
                              : Icons.circle_outlined,
                          size: 18,
                          color: _sort == entry.key
                              ? AppTheme.primary
                              : AppTheme.subtle,
                        ),
                        const SizedBox(width: 8),
                        Text(entry.value),
                      ],
                    ),
                  ),
              ],
              onSelected: (value) => setState(() => _sort = value),
            ),
            const SizedBox(width: 6),
            _menuButton(
              icon: groupActive ? Icons.filter_alt : Icons.filter_alt_outlined,
              label: _groupLabels[_group]!,
              itemBuilder: () => [
                for (final entry in _groupLabels.entries)
                  PopupMenuItem(
                    value: entry.key,
                    child: Row(
                      children: [
                        Icon(
                          _group == entry.key
                              ? Icons.check_circle_rounded
                              : Icons.circle_outlined,
                          size: 18,
                          color: _group == entry.key
                              ? AppTheme.primary
                              : AppTheme.subtle,
                        ),
                        const SizedBox(width: 8),
                        Text(entry.value),
                      ],
                    ),
                  ),
              ],
              onSelected: (value) => setState(() => _group = value),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (files.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              'فایلی در این نوع نیست.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          for (final file in files)
            FileTileCard(
              record: file,
              embedded: true,
              showProjectTag: false,
              onTap: () => FilePreviewSheet.show(context, file),
              onLongPress: () {
                HapticFeedback.mediumImpact();
                showFileActions(context, file);
              },
            ),
      ],
    );
  }
}
