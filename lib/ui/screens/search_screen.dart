import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/file_record.dart';
import '../../data/models/item.dart';
import '../../data/repositories/search_repository.dart';
import 'file_preview_sheet.dart';
import 'item_editor_screen.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  Timer? _debounce;

  List<SearchHit> _hits = const [];
  bool _loading = false;
  bool _searched = false;

  /// شمارهٔ آخرین درخواست؛ نتیجهٔ درخواست‌های قدیمی نادیده گرفته می‌شود.
  int _seq = 0;

  /// فیلتر نوع نتیجه: همه، یادداشت‌ها، فایل‌ها.
  String _filter = 'all';

  /// جستجوی صوتی: میکروفون متن را پر می‌کند و همان جستجوی متنی اجرا می‌شود.
  bool _listening = false;

  @override
  void dispose() {
    Services.speech.cancel();
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _toggleMic() async {
    if (_listening) {
      await Services.speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }
    final started = await Services.speech.start(
      onText: (text, isFinal) {
        if (!mounted) return;
        _controller.text = text;
        _controller.selection = TextSelection.collapsed(
          offset: text.length,
        );
        setState(() => _listening = !isFinal && _listening);
        _debounce?.cancel();
        _run(text);
      },
    );
    if (!mounted) return;
    setState(() => _listening = started);
    if (!started) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'جستجوی صوتی روی این گوشی آماده نیست. عبارت را بنویسید.',
          ),
        ),
      );
    }
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _run(value));
  }

  Future<void> _run(String value) async {
    if (value.trim().length < 2) {
      setState(() {
        _hits = const [];
        _searched = false;
        _loading = false;
      });
      return;
    }
    final seq = ++_seq;
    setState(() => _loading = true);
    final hits = await Services.search.search(
      value,
      kind: _filter == 'all' ? null : _filter,
    );
    if (!mounted || seq != _seq) return;
    setState(() {
      _hits = hits;
      _loading = false;
      _searched = true;
    });
  }

  Future<void> _openHit(SearchHit hit) async {
    final query = _controller.text.trim();
    if (hit.isFile) {
      final record = await Services.files.byId(hit.docId);
      if (record != null && mounted) {
        await FilePreviewSheet.show(context, record, highlight: query);
      }
      return;
    }
    final item = await Services.items.byId(hit.docId);
    if (item != null && mounted) {
      await openItemEditor(context, item, highlight: query);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('جستجو')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: TextField(
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: _onChanged,
              onSubmitted: _run,
              decoration: InputDecoration(
                hintText: 'نام، متن یادداشت، سلول اکسل یا متن فایل…',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: IconButton(
                  tooltip: _listening ? 'توقف شنیدن' : 'جستجوی صوتی',
                  onPressed: _toggleMic,
                  icon: Icon(
                    _listening ? Icons.mic : Icons.mic_none,
                    size: 20,
                    color: _listening ? const Color(0xFFC0392B) : null,
                  ),
                ),
              ),
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_searched && _hits.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final entry in const {
                    'all': 'همه',
                    'item': 'یادداشت‌ها',
                    'file': 'فایل‌ها',
                  }.entries)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: ChoiceChip(
                        label: Text(entry.value),
                        selected: _filter == entry.key,
                        onSelected: (_) {
                          if (_filter == entry.key) return;
                          _filter = entry.key;
                          setState(() {});
                          _run(_controller.text);
                        },
                      ),
                    ),
                ],
              ),
            ),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (!_searched) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.manage_search, size: 40, color: Color(0xFFB4B0A6)),
              const SizedBox(height: 12),
              Text(
                'حداقل دو حرف بنویسید. جستجو روی عنوان، یادداشت‌ها، '
                'کارها، نام فایل و متن استخراج‌شده انجام می‌شود.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }

    final visible = _hits;

    if (visible.isEmpty) {
      return Center(
        child: Text(
          'نتیجه‌ای پیدا نشد.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: visible.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final hit = visible[index];
        return ListTile(
          tileColor: AppTheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          leading: Icon(
            hit.isFile ? Icons.attach_file : Icons.description_outlined,
            size: 19,
          ),
          title: Text(
            hit.title.isEmpty ? 'بدون عنوان' : hit.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: hit.snippet.isEmpty
              ? null
              : Text(
                  hit.snippet,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
          onTap: () => _openHit(hit),
        );
      },
    );
  }
}

/// باز کردن آیتم تازه‌ساخته‌شده از جای دیگر (مثلاً نتیجهٔ دستیار).
Future<void> openItemById(BuildContext context, String id) async {
  final item = await Services.items.byId(id);
  if (item == null) return;
  if (!context.mounted) return;
  await openItemEditor(context, item);
}

/// باز کردن فایل از هر جای برنامه.
Future<void> previewFile(BuildContext context, String fileId) async {
  final FileRecord? record = await Services.files.byId(fileId);
  if (record == null) return;
  if (!context.mounted) return;
  await FilePreviewSheet.show(context, record);
}

/// نوع آیتم برای برچسب کارت‌ها.
String itemTypeLabel(Item item) {
  switch (item.type) {
    case ItemType.note:
      return 'یادداشت';
    case ItemType.link:
      return 'لینک';
    case ItemType.file:
      return 'فایل';
  }
}
