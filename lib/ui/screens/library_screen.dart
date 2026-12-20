import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/utils.dart';
import '../../data/models/block.dart';
import '../../data/models/file_record.dart';
import '../widgets/blocks/block_views.dart';
import '../widgets/common.dart';
import 'file_preview_sheet.dart';

/// تب کتابخانه: نمایهٔ خودکار همهٔ فایل‌ها با فیلتر فرمت.
///
/// فهرست صفحه‌به‌صفحه خوانده می‌شود (۴۰ فایل هر بار) تا با هزار فایل هم
/// باز شدن صفحه کند نشود. فیلتر هم در SQL انجام می‌شود.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  static const int _pageSize = 40;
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
  List<FileRecord> _files = const [];
  List<({Block block, String itemTitle})> _links = const [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;

  String get _group => _filters[_filter]!;

  @override
  void initState() {
    super.initState();
    AppEvents.revision.addListener(_onRevision);
    _scroll.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    AppEvents.revision.removeListener(_onRevision);
    _scroll.dispose();
    super.dispose();
  }

  void _onRevision() {
    if (mounted) _load(reset: true);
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
    );
    if (!mounted) return;

    setState(() {
      _files = reset ? page : [..._files, ...page];
      _hasMore = page.length == _pageSize;
      _loading = false;
      _loadingMore = false;
    });
  }

  void _selectFilter(String key) {
    if (_filter == key) return;
    setState(() => _filter = key);
    _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: RefreshIndicator(
        onRefresh: () async => _load(reset: true),
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                child: Row(
                  children: [
                    Text(
                      'کتابخانه',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'افزودن فایل',
                      onPressed: _importFile,
                      icon: const Icon(Icons.upload_file_outlined),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final entry in _filters.entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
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
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: 28),
                  child: EmptyHint(
                    icon: Icons.folder_copy_outlined,
                    text:
                        'فایلی در این دسته نیست. با آیکن بالا فایل اضافه کنید یا از Share Sheet گوشی استفاده کنید.',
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
                (_group == 'links'
                    ? _links.isNotEmpty
                    : _files.isNotEmpty))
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
    );
  }

  Widget _fileTile(BuildContext context, FileRecord record) {
    final group = extGroupOf(record.ext);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => FilePreviewSheet.show(context, record),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFEDEBE5)),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _colorFor(group).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(_iconFor(group), size: 19, color: _colorFor(group)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            record.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (record.isDuplicate) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF2994A).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'تکراری',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: Color(0xFFB26A2B),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        formatBytes(record.size),
                        DualDate.persianDigits(
                          '${record.createdAt.year}-${record.createdAt.month}',
                        ),
                        if (record.ownerTitle != null &&
                            record.ownerTitle!.isNotEmpty)
                          'در: ${record.ownerTitle}',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'نام دلخواه',
                iconSize: 18,
                onPressed: () => _renameFile(context, record),
                icon: const Icon(Icons.edit_outlined),
              ),
              IconButton(
                iconSize: 18,
                onPressed: () => _confirmDelete(context, record),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
        ),
      ),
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
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFEDEBE5)),
          ),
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
                      title.isEmpty
                          ? (host.isEmpty ? url : host)
                          : title,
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

  Future<void> _renameFile(BuildContext context, FileRecord record) async {
    final result = await showFileLabelDialog(
      context,
      current: record.label,
      originalName: record.originalName,
    );
    if (result == null) return;
    await Services.files.rename(record.id, result);
  }

  Future<void> _confirmDelete(BuildContext context, FileRecord record) async {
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

  Future<void> _importFile() async {
    final result = await FilePicker.pickFiles();
    if (result.isEmpty) return;
    final file = result.first;
    if (file.path == null) return;

    final added = await Services.files.addFile(
      sourcePath: file.path!,
      originalName: file.name,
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

  IconData _iconFor(String group) {
    switch (group) {
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'excel':
        return Icons.table_chart_outlined;
      case 'word':
        return Icons.article_outlined;
      case 'image':
        return Icons.image_outlined;
      case 'audio':
        return Icons.audiotrack_outlined;
      case 'video':
        return Icons.videocam_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  Color _colorFor(String group) {
    switch (group) {
      case 'pdf':
        return const Color(0xFFEB5757);
      case 'excel':
        return const Color(0xFF00A884);
      case 'word':
        return const Color(0xFF2D9CDB);
      case 'image':
        return const Color(0xFF9B51E0);
      case 'audio':
        return const Color(0xFFF2994A);
      default:
        return const Color(0xFF8A8F9C);
    }
  }
}
