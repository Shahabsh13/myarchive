import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:pdfx/pdfx.dart';

import '../../core/dates.dart';
import '../../core/services.dart';
import '../../data/models/file_record.dart';

/// پیش‌نمایش PDF داخل برنامه.
///
/// صفحه‌ها با رندر بومی (PdfRenderer اندروید / PDFKit iOS) به تصویر تبدیل
/// می‌شوند. رندر تنبل و با کش محدود است تا فایل‌های چندصدصفحه‌ای حافظه را
/// نخورند. اگر رندر شکست بخورد، پیام جایگزین نشان داده می‌شود و کاربر از
/// دکمهٔ «باز کردن در برنامهٔ اصلی» استفاده می‌کند.
class PdfPreview extends StatefulWidget {
  const PdfPreview({
    super.key,
    required this.record,
    this.height = 380,
    this.maxPages = 300,
  });

  final FileRecord record;

  /// اگر null باشد، تمام ارتفاع موجود را پر می‌کند (صفحهٔ تمام‌صفحه).
  final double? height;
  final int maxPages;

  @override
  State<PdfPreview> createState() => _PdfPreviewState();
}

class _PdfPreviewState extends State<PdfPreview> {
  PdfDocument? _document;
  int _pageCount = 0;
  int _current = 0;
  String? _error;

  final Map<int, Uint8List> _cache = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cache.clear();
    _document?.close();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final file = await Services.store.absolute(widget.record.storedPath);
      if (!await file.exists()) {
        throw StateError('missing file');
      }
      final document = await PdfDocument.openFile(file.path);
      if (!mounted) {
        await document.close();
        return;
      }
      setState(() {
        _document = document;
        _pageCount = document.pagesCount > widget.maxPages
            ? widget.maxPages
            : document.pagesCount;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'نمایش این PDF در برنامه ممکن نشد');
    }
  }

  Future<Uint8List?> _renderPage(int index) async {
    final cached = _cache[index];
    if (cached != null) return cached;

    final document = _document;
    if (document == null) return null;

    try {
      final page = await document.getPage(index + 1);
      final image = await page.render(
        width: page.width * 1.8,
        height: page.height * 1.8,
        format: PdfPageImageFormat.jpeg,
      );
      await page.close();
      final bytes = image?.bytes;
      if (bytes == null) return null;

      // کش کوچک نگه داشته می‌شود تا حافظه با ورق زدن رشد نکند.
      if (_cache.length > 5) _cache.clear();
      _cache[index] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return _fallback(context, _error!);
    }
    if (_document == null) {
      return const SizedBox(
        height: 140,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final viewer = Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF1EFE9),
        borderRadius: BorderRadius.circular(widget.height == null ? 14 : 16),
        border: Border.all(color: const Color(0xFFEDEBE5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: PageView.builder(
        itemCount: _pageCount,
        onPageChanged: (index) => setState(() => _current = index),
        itemBuilder: (context, index) {
          return FutureBuilder<Uint8List?>(
            future: _renderPage(index),
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                );
              }
              final bytes = snapshot.data;
              if (bytes == null) {
                return Center(
                  child: Text(
                    'نمایش صفحه ناموفق بود',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                );
              }
              return Padding(
                padding: const EdgeInsets.all(8),
                child: Image.memory(bytes, fit: BoxFit.contain),
              );
            },
          );
        },
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.height != null)
          SizedBox(height: widget.height, child: viewer)
        else
          Expanded(child: viewer),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              'صفحهٔ ${DualDate.persianDigits('${_current + 1}')} از '
              '${DualDate.persianDigits('$_pageCount')}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Spacer(),
            Text(
              'برای جابه‌جایی بکشید',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ],
    );
  }

  Widget _fallback(BuildContext context, String message) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDEBE5)),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.picture_as_pdf_outlined,
            size: 32,
            color: Color(0xFFB4B0A6),
          ),
          const SizedBox(height: 8),
          Text(message, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// صفحهٔ تمام‌صفحهٔ PDF، فقط‌خواندنی. صفحه‌ها مثل خود PDF دیده می‌شوند و
/// متن استخراج‌شده پشت یک دکمه است.
class PdfPreviewPage extends StatefulWidget {
  const PdfPreviewPage({super.key, required this.record});

  final FileRecord record;

  @override
  State<PdfPreviewPage> createState() => _PdfPreviewPageState();
}

class _PdfPreviewPageState extends State<PdfPreviewPage> {
  late FileRecord _record = widget.record;

  Future<void> _openExternal() async {
    final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  Future<void> _replaceVersion() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final pickedFile = picked.first;
    if (pickedFile.path == null) return;
    final updated = await Services.files.replaceContent(
      fileId: _record.id,
      sourcePath: pickedFile.path!,
      originalName: pickedFile.name,
    );
    if (!mounted) return;
    setState(() => _record = updated);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
    );
  }

  void _showExtractedText() {
    final text = _record.extractedText.trim();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFFFBFAF7),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCD8CE),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const Text(
                'متن استخراج‌شده (قابل جستجو)',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF8A8F9C)),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: Container(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(sheetContext).size.height * 0.6,
                  ),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFEDEBE5)),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      text,
                      style: const TextStyle(fontSize: 13, height: 1.9),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasText = _record.extractedText.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _record.originalName,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'جایگزینی با نسخهٔ جدید',
            onPressed: _replaceVersion,
            icon: const Icon(Icons.sync, size: 20),
          ),
          IconButton(
            tooltip: 'باز کردن در برنامهٔ اصلی',
            onPressed: _openExternal,
            icon: const Icon(Icons.open_in_new, size: 20),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
          child: Column(
            children: [
              Expanded(
                child: PdfPreview(
                  key: ValueKey(
                    '${_record.id}-${_record.storedPath}-${_record.size}',
                  ),
                  record: _record,
                  height: null,
                  maxPages: 1000,
                ),
              ),
              if (hasText) ...[
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: _showExtractedText,
                  icon: const Icon(Icons.text_snippet_outlined, size: 17),
                  label: const Text('متن استخراج‌شده'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
