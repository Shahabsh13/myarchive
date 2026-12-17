import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:pdfrx/pdfrx.dart' as prx;
import 'package:pdfx/pdfx.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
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

/// صفحهٔ تمام‌صفحهٔ PDF، فقط‌خواندنی.
///
/// با pdfrx نمایش داده می‌شود تا زوم دو انگشتی، دو-ضربه برای زوم و متن
/// انتخاب‌شدنی داشته باشد. اگر عبارت جستجو داده شود، جای کلمه‌ها روی
/// صفحه‌ها هایلایت می‌شود و در متن استخراج‌شده هم مشخص است.
class PdfPreviewPage extends StatefulWidget {
  const PdfPreviewPage({super.key, required this.record, this.highlight});

  final FileRecord record;

  /// عبارتی که از صفحهٔ جستجو آمده و باید هایلایت شود.
  final String? highlight;

  @override
  State<PdfPreviewPage> createState() => _PdfPreviewPageState();
}

class _PdfPreviewPageState extends State<PdfPreviewPage> {
  late FileRecord _record = widget.record;
  final prx.PdfViewerController _controller = prx.PdfViewerController();
  String? _path;
  String? _error;
  int _page = 1;
  int _pageCount = 0;

  /// مستطیل‌های کلمه‌های پیدا‌شده در هر صفحه (مختصات خود PDF).
  final Map<int, List<prx.PdfRect>> _matches = {};
  bool _loadingMatches = false;
  late final List<prx.PdfViewerPagePaintCallback> _painters = [
    _paintHighlights,
  ];

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      await prx.pdfrxFlutterInitialize();
      final file = await Services.store.absolute(_record.storedPath);
      if (!await file.exists()) throw StateError('missing file');
      if (!mounted) return;
      setState(() {
        _path = file.path;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'نمایش این PDF در برنامه ممکن نشد');
    }
  }

  void _onReady(prx.PdfDocument document, prx.PdfViewerController controller) {
    _pageCount = document.pages.length;
    controller.addListener(_onControllerChanged);
    if (mounted) setState(() {});
    _loadMatches(document);
  }

  void _onControllerChanged() {
    final page = _controller.pageNumber ?? 1;
    if (page != _page && mounted) setState(() => _page = page);
  }

  Future<void> _loadMatches(prx.PdfDocument document) async {
    final query = widget.highlight?.trim() ?? '';
    if (query.isEmpty || _loadingMatches) return;
    _loadingMatches = true;
    final limit =
        document.pages.length > 80 ? 80 : document.pages.length;
    for (var i = 0; i < limit; i++) {
      if (!mounted) break;
      try {
        final text = await document.pages[i].loadText();
        if (text == null) continue;
        final ranges = findQueryRanges(text.fullText, query);
        if (ranges.isEmpty) continue;
        final rects = <prx.PdfRect>[];
        for (final range in ranges) {
          for (var c = range.start;
              c < range.end && c < text.charRects.length;
              c++) {
            rects.add(text.charRects[c]);
          }
        }
        if (rects.isNotEmpty) {
          _matches[document.pages[i].pageNumber] = rects;
        }
      } catch (_) {
        // صفحهٔ بدون متن یا خراب؛ بقیه ادامه پیدا می‌کند.
      }
    }
    _loadingMatches = false;
    if (mounted) setState(() {});
  }

  void _paintHighlights(
    Canvas canvas,
    Rect pageRect,
    prx.PdfPage page,
  ) {
    final rects = _matches[page.pageNumber];
    if (rects == null || rects.isEmpty) return;
    final paint = Paint()
      ..color = const Color(0x99FFE066)
      ..style = PaintingStyle.fill;
    for (final rect in rects) {
      canvas.drawRect(
        rect.toRectInDocument(page: page, pageRect: pageRect),
        paint,
      );
    }
  }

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
    setState(() {
      _record = updated;
      _path = null;
      _matches.clear();
      _page = 1;
      _pageCount = 0;
    });
    await _prepare();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
    );
  }

  void _showExtractedText() {
    final text = _record.extractedText.trim();
    final query = widget.highlight?.trim() ?? '';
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
                    child: Text.rich(
                      highlightedTextSpan(
                        text: text,
                        query: query,
                        style: const TextStyle(fontSize: 13, height: 1.9),
                      ),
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
    final query = widget.highlight?.trim() ?? '';
    final Widget viewer;
    if (_error != null) {
      viewer = Center(
        child: Text(
          _error!,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    } else if (_path == null) {
      viewer = const Center(child: CircularProgressIndicator());
    } else {
      viewer = ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: prx.PdfViewer.file(
          _path!,
          key: ValueKey(_path),
          controller: _controller,
          params: prx.PdfViewerParams(
            backgroundColor: const Color(0xFFEFEDE8),
            onViewerReady: _onReady,
            pagePaintCallbacks: _painters,
          ),
        ),
      );
    }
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
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: Column(
            children: [
              if (query.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x33FFE066),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE6C84F)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.manage_search,
                          size: 16,
                          color: Color(0xFF6B5B13),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'عبارت «$query» در PDF هایلایت شد',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFF4A3F08),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(child: viewer),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    'صفحهٔ ${DualDate.persianDigits('$_page')} از '
                    '${DualDate.persianDigits('$_pageCount')}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const Spacer(),
                  Text(
                    'برای زوم دو انگشت را باز کن',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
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
