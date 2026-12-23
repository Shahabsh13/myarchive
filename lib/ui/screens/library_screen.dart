import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/models/block.dart';
import '../../data/models/file_record.dart';
import '../../data/models/project.dart';
import '../widgets/action_sheet.dart';
import '../widgets/blocks/block_views.dart';
import '../widgets/common.dart';
import '../widgets/file_actions.dart';
import '../widgets/file_tile.dart';
import 'file_preview_sheet.dart';

/// تب کتابخانه: نمایهٔ خودکار همهٔ فایل‌ها با فیلتر فرمت و فیلتر دسته
/// (همان پروژه‌ها).
///
/// فهرست صفحه‌به‌صفحه خوانده می‌شود (۴۰ فایل هر بار) تا با هزار فایل هم
/// باز شدن صفحه کند نشود. فیلترها در SQL انجام می‌شوند.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  static const int _pageSize = 40;
  static const String _noProjectKey = '__none__';
  static const _filters = <String, String>{
    'همه': 'all',
    'PDF': 'pdf',
    'اکسل': 'excel',
    'ورد': 'word',
    'عکس': 'image',
    'لینک': 'links',
    'سایر': 'other',
  };

  final ScrollController _scroll = ScrollController();

  String _filter = 'همه';

  /// `null` یعنی همهٔ دسته‌ها؛ [_noProjectKey] یعنی بدون دسته؛ وگرنه شناسهٔ
  /// پروژه.
  String? _projectKey;
  List<Project> _projects = const [];

  List<FileRecord> _files = const [];
  List<({Block block, String itemTitle})> _links = const [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;

  /// حالت انتخاب چندتایی برای انتقال یا حذف گروهی.
  bool _selecting = false;
  final Set<String> _selected = {};

  String get _group => _filters[_filter]!;

  /// مقداری که به لایهٔ داده داده می‌شود: `null` همه، `''` بدون دسته.
  String? get _projectParam {
    if (_projectKey == null) return null;
    if (_projectKey == _noProjectKey) return '';
    return _projectKey;
  }

  String get _projectLabel {
    if (_projectKey == null) return 'همه دسته‌ها';
    if (_projectKey == _noProjectKey) return 'بدون دسته';
    for (final project in _projects) {
      if (project.id == _projectKey) return project.name;
    }
    return 'همه دسته‌ها';
  }

  @override
  void initState() {
    super.initState();
    AppEvents.revision.addListener(_onRevision);
    _scroll.addListener(_onScroll);
    _loadProjects();
    _load(reset: true);
  }

  @override
  void dispose() {
    AppEvents.revision.removeListener(_onRevision);
    _scroll.dispose();
    super.dispose();
  }

  void _onRevision() {
    if (!mounted) return;
    _loadProjects();
    _load(reset: true);
  }

  Future<void> _loadProjects() async {
    final projects = await Services.projects.all();
    if (!mounted) return;
    setState(() => _projects = projects);
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 300) {
      _load();
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      if (!_loading) setState(() => _loading = true);
      setState(() {
        _files = const [];
        _links = const [];
        _hasMore = true;
      });
    } else {
      if (_loadingMore || !_hasMore) return;
      setState(() => _loadingMore = true);
    }

    // تب «لینک» از فایل‌ها نیست؛ لینک‌های داخل سندها را نشان می‌دهد.
    if (_group == 'links') {
      final links = await Services.items.allLinks();
      if (!mounted) return;
      setState(() {
        _links = links;
        _hasMore = false;
        _loading = false;
        _loadingMore = false;
      });
      return;
    }

    final page = await Services.files.page(
      limit: _pageSize,
      offset: reset ? 0 : _files.length,
      group: _group,
      projectId: _projectParam,
    );
    if (!mounted) return;

    setState(() {
      final base = reset ? page : [..._files, ...page];
      _files = base;
      _hasMore = page.length == _pageSize;
      _loading = false;
      _loadingMore = false;
      if (reset) {
        final existing = base.map((f) => f.id).toSet();
        _selected.removeWhere((id) => !existing.contains(id));
      }
    });
  }

  void _selectFilter(String key) {
    if (_filter == key) return;
    _exitSelection(rebuild: false);
    setState(() => _filter = key);
    _load(reset: true);
  }

  void _selectProject(String? key) {
    if (_projectKey == key) return;
    _exitSelection(rebuild: false);
    setState(() => _projectKey = key);
    _load(reset: true);
  }

  /// جابه‌جایی فیلتر فرمت با کشیدن به چپ و راست.
  void _swipeFilter(int delta) {
    if (_selecting) return;
    final keys = _filters.keys.toList();
    final next = keys.indexOf(_filter) + delta;
    if (next < 0 || next >= keys.length) return;
    _selectFilter(keys[next]);
  }

  // ---------------------------------------------------------------------------
  // انتخاب چندتایی

  void _enterSelection(FileRecord record) {
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(record.id);
    });
  }

  void _toggleSelected(FileRecord record) {
    setState(() {
      if (!_selected.remove(record.id)) _selected.add(record.id);
    });
  }

  void _exitSelection({bool rebuild = true}) {
    if (!_selecting && _selected.isEmpty) return;
    if (rebuild) {
      setState(() {
        _selecting = false;
        _selected.clear();
      });
    } else {
      _selecting = false;
      _selected.clear();
    }
  }

  Future<void> _bulkAssign() async {
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    final selected = await pickProject(
      context,
      title: 'قرار دادن ${DualDate.persianDigits('${ids.length}')} فایل در',
      allowNone: true,
      noneLabel: 'برداشتن از دسته',
    );
    if (selected == null) return;
    final projectId = selected.isEmpty ? null : selected;
    final skipped = await Services.files.setProjectMany(ids, projectId);
    if (!mounted) return;
    _exitSelection();
    String? name;
    if (projectId != null) {
      name = (await Services.projects.byId(projectId))?.name;
    }
    if (!mounted) return;
    final done = ids.length - skipped;
    final message = StringBuffer();
    if (name == null) {
      message.write(
        '${DualDate.persianDigits('$done')} فایل از دسته برداشته شد',
      );
    } else {
      message.write(
        '${DualDate.persianDigits('$done')} فایل در دستهٔ «$name» گذاشته شد',
      );
    }
    if (skipped > 0) {
      message.write(
        '؛ ${DualDate.persianDigits('$skipped')} فایل داخل سند است و دسته‌اش را از سند می‌گیرد',
      );
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message.toString())),
    );
  }

  Future<void> _bulkDelete() async {
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    final count = DualDate.persianDigits('${ids.length}');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('حذف $count فایل؟'),
        content: const Text(
          'فایل‌ها از حافظهٔ برنامه حذف می‌شوند. این کار قابل بازگشت نیست.',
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
    for (final id in ids) {
      await Services.files.delete(id);
    }
    if (!mounted) return;
    _exitSelection();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$count فایل حذف شد')),
    );
  }

  Future<void> _pickLibraryProject() async {
    final flat = flattenProjects(_projects);
    final selected = await showSoftSheet<String>(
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
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  margin: const EdgeInsets.only(top: 10, bottom: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCD8CE),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'فیلتر دسته',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.folder_copy_outlined, size: 20),
                title: const Text('همه دسته‌ها'),
                trailing: _projectKey == null
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, '__all__'),
              ),
              ListTile(
                leading: const Icon(
                  Icons.folder_off_outlined,
                  size: 20,
                  color: AppTheme.subtle,
                ),
                title: const Text('بدون دسته'),
                trailing: _projectKey == _noProjectKey
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, _noProjectKey),
              ),
              if (flat.isNotEmpty) const Divider(height: 12),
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
                  trailing: _projectKey == entry.project.id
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
    if (selected == null) return;
    _selectProject(selected == '__all__' ? null : selected);
  }

  @override
  Widget build(BuildContext context) {
    // در حالت انتخاب چندتایی، دکمهٔ بک گوشی اول انتخاب را لغو می‌کند و از برنامه خارج نمی‌شود.
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting) _exitSelection();
      },
      child: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragEnd: (details) {
            final velocity = details.primaryVelocity ?? 0;
            // کشیدن به چپ: فیلتر بعدی؛ کشیدن به راست: فیلتر قبلی.
            if (velocity < -120) {
              _swipeFilter(1);
            } else if (velocity > 120) {
              _swipeFilter(-1);
            }
          },
          child: RefreshIndicator(
            onRefresh: () => _load(reset: true),
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
                    child: Row(
                      children: [
                        Text(
                          'کتابخانه',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const Spacer(),
                        _projectFilterButton(context),
                        IconButton(
                          tooltip: 'افزودن فایل',
                          onPressed: _importFile,
                          icon: const Icon(Icons.upload_file_outlined),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_selecting)
                  SliverToBoxAdapter(child: _selectionBar(context))
                else
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 46,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          for (final entry in _filters.entries)
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              child: ChoiceChip(
                                label: Text(entry.key),
                                selected: _filter == entry.key,
                                onSelected: (_) => _selectFilter(entry.key),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (_loading)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(28),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  )
                else if (_group == 'links' && _links.isEmpty)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(top: 28),
                      child: EmptyHint(
                        icon: Icons.link_off,
                        text:
                            'لینکی در یادداشت‌ها نیست. با دکمهٔ «لینک» داخل هر سند، لینک اضافه کنید.',
                      ),
                    ),
                  )
                else if (_group == 'links')
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _linkTile(context, _links[index]),
                      childCount: _links.length,
                    ),
                  )
                else if (_files.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 28),
                      child: EmptyHint(
                        icon: Icons.folder_copy_outlined,
                        text: _projectKey == null
                            ? 'فایلی در این نوع نیست. با آیکن بالا فایل اضافه کنید یا از Share Sheet گوشی استفاده کنید.'
                            : 'در دستهٔ «$_projectLabel» فایلی از این نوع نیست. با لمس طولانی روی فایل‌ها، آن‌ها را به این دسته منتقل کنید.',
                      ),
                    ),
                  )
                else
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _fileTile(context, _files[index]),
                      childCount: _files.length,
                    ),
                  ),
                if (_loadingMore)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    ),
                  ),
                if (!_loading &&
                    !_hasMore &&
                    (_group == 'links' ? _links.isNotEmpty : _files.isNotEmpty))
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Center(
                        child: Text(
                          'پایان فهرست',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 100)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// دکمهٔ کوچک فیلتر دسته در هدر؛ ردیف جدیدی به کتابخانه اضافه نمی‌کند.
  Widget _projectFilterButton(BuildContext context) {
    final active = _projectKey != null;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 150),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _selecting ? null : _pickLibraryProject,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: active ? AppTheme.primarySoft : AppTheme.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? AppTheme.primary : const Color(0xFFEDEBE5),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                active ? Icons.folder_rounded : Icons.folder_outlined,
                size: 17,
                color: active ? AppTheme.primary : AppTheme.ink,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  _projectLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: active ? AppTheme.primary : AppTheme.ink,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.arrow_drop_down,
                size: 19,
                color: active ? AppTheme.primary : AppTheme.subtle,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selectionBar(BuildContext context) {
    final count = DualDate.persianDigits('${_selected.length}');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 2, 12, 6),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.check_circle, size: 18, color: AppTheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$count فایل انتخاب شد',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              IconButton(
                tooltip: 'انصراف',
                iconSize: 20,
                onPressed: _exitSelection,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _selected.isEmpty ? null : _bulkAssign,
                  icon: const Icon(Icons.drive_file_move_outline, size: 18),
                  label: const Text('انتقال به دسته'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _selected.isEmpty ? null : _bulkDelete,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFC0392B),
                  ),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('حذف'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _fileTile(BuildContext context, FileRecord record) {
    final selected = _selected.contains(record.id);
    return FileTileCard(
      record: record,
      selecting: _selecting,
      selected: selected,
      showProjectTag: _projectKey == null,
      onTap: () {
        if (_selecting) {
          _toggleSelected(record);
        } else {
          FilePreviewSheet.show(context, record);
        }
      },
      onLongPress: () {
        if (_selecting) {
          _toggleSelected(record);
          return;
        }
        HapticFeedback.mediumImpact();
        showFileActions(
          context,
          record,
          onSelect: () => _enterSelection(record),
        );
      },
    );
  }

  /// ردیف لینک در تب «لینک»؛ لمس، پیش‌نمایش لینک را باز می‌کند.
  Widget _linkTile(
    BuildContext context,
    ({Block block, String itemTitle}) entry,
  ) {
    final block = entry.block;
    final url = ((block.data['url'] as String?) ?? block.text).trim();
    final title = ((block.data['title'] as String?) ?? '').trim();
    final parsedHost = Uri.tryParse(url)?.host ?? '';
    final host = readableUrl(parsedHost.isEmpty ? url : parsedHost);
    const accent = Color(0xFF2F8FD0);
    final owner = entry.itemTitle.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => showLinkPreview(context, url: url, title: title),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: AppTheme.card(radius: 20),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(Icons.link, size: 19, color: accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.isEmpty ? (host.isEmpty ? url : host) : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (host.isNotEmpty) host,
                        if (owner.isNotEmpty) 'در: $owner',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_left,
                size: 20,
                color: Color(0xFFB4B0A6),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _importFile() async {
    final result = await FilePicker.pickFiles();
    if (result.isEmpty) return;
    final file = result.first;
    if (file.path == null) return;

    // اگر دستهٔ مشخصی انتخاب شده، فایل تازه همان‌جا می‌رود.
    final projectId = _projectParam;
    final added = await Services.files.addFile(
      sourcePath: file.path!,
      originalName: file.name,
      projectId: (projectId == null || projectId.isEmpty) ? null : projectId,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added.duplicate
              ? '«${file.name}» از قبل در کتابخانه بود؛ بدون کپی دوباره ثبت شد'
              : '«${file.name}» به کتابخانه اضافه شد',
        ),
      ),
    );
  }
}
