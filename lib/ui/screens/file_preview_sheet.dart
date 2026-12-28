import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/services.dart';
import '../../core/utils.dart';
import '../../data/models/file_record.dart';
import '../widgets/common.dart';
import '../widgets/office_viewer.dart';
import '../widgets/pdf_viewer.dart';

/// باز کردن عکس در حالت تمام‌صفحه با امکان بزرگ‌نمایی.
///
/// اگر [onRename] داده شود، دکمهٔ «نام دلخواه» کنار عنوان عکس می‌آید و
/// عنوان بعد از تغییر نام تازه می‌شود.
Future<void> showImageFullScreen(
  BuildContext context,
  String path, {
  String title = '',
  Future<String?> Function()? onRename,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'بستن',
    barrierColor: Colors.black,
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (dialogContext, _, __) => _ImageFullScreen(
      path: path,
      title: title,
      onRename: onRename,
    ),
    transitionBuilder: (_, animation, __, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _ImageFullScreen extends StatefulWidget {
  const _ImageFullScreen({
    required this.path,
    required this.title,
    this.onRename,
  });

  final String path;
  final String title;
  final Future<String?> Function()? onRename;

  @override
  State<_ImageFullScreen> createState() => _ImageFullScreenState();
}

class _ImageFullScreenState extends State<_ImageFullScreen> {
  late String _title = widget.title;

  Future<void> _rename() async {
    final rename = widget.onRename;
    if (rename == null) return;
    final next = await rename();
    if (!mounted || next == null) return;
    setState(() => _title = next);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(
                child: Image.file(
                  File(widget.path),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Text(
                    'عکس باز نشد',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Row(
              children: [
                IconButton(
                  tooltip: 'بستن',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, color: Colors.white),
                ),
                Expanded(
                  child: Text(
                    _title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
                if (widget.onRename != null)
                  IconButton(
                    tooltip: 'نام دلخواه',
                    onPressed: _rename,
                    icon: const Icon(Icons.edit_outlined, color: Colors.white),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// پیش‌نمایش سریع فایل داخل برنامه.
///
/// تصویر و صوت کاملاً درون‌برنامه‌ای نمایش داده می‌شوند. برای PDF و اسناد
/// آفیس، دکمهٔ «باز کردن در برنامهٔ اصلی» مسیر اصلی است؛ رندر کامل آفیس بدون
/// کتابخانهٔ سنگین و ناسازگار ممکن نیست.
class FilePreviewSheet extends StatefulWidget {
  const FilePreviewSheet({super.key, required this.record});

  final FileRecord record;

  static Future<void> show(
    BuildContext context,
    FileRecord record, {
    String? highlight,
    bool startEditing = false,
    bool discardIfEmpty = false,
  }) {
    // اکسل، Word و PDF تمام‌صفحه باز می‌شوند.
    final group = extGroupOf(record.ext);
    Widget? page;
    if (group == 'excel') {
      page = XlsxPreviewPage(
        record: record,
        highlight: highlight,
        startEditing: startEditing,
        discardIfEmpty: discardIfEmpty,
      );
    } else if (group == 'word') {
      page = WordPreviewPage(
        record: record,
        highlight: highlight,
        startEditing: startEditing,
      );
    } else if (group == 'pdf') {
      page = PdfPreviewPage(record: record, highlight: highlight);
    }
    if (page != null) {
      return Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => page!,
        ),
      );
    }
    if (group == 'image') {
      return Services.store.absolute(record.storedPath).then((file) async {
        if (!context.mounted) return;
        await showImageFullScreen(
          context,
          file.path,
          title: record.displayName,
        );
      });
    }
    return showSoftSheet<void>(
      context,
      (_) => FilePreviewSheet(record: record),
      rounded: false,
    );
  }

  @override
  State<FilePreviewSheet> createState() => _FilePreviewSheetState();
}

class _FilePreviewSheetState extends State<FilePreviewSheet> {
  final AudioPlayer _player = AudioPlayer();
  String? _absolutePath;
  bool _playing = false;

  /// نسخهٔ فعلی رکورد؛ با «جایگزینی نسخه» عوض می‌شود.
  late FileRecord _record = widget.record;

  @override
  void initState() {
    super.initState();
    _resolve();
    _player.playerStateStream.listen((state) {
      if (mounted) setState(() => _playing = state.playing);
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _resolve() async {
    final file = await Services.store.absolute(_record.storedPath);
    if (mounted) setState(() => _absolutePath = file.path);
  }

  Future<void> _openExternal() async {
    if (_absolutePath == null) return;
    await OpenFilex.open(_absolutePath!);
  }

  /// جایگزینی محتوای فایل با نسخهٔ ویرایش‌شده، بدون تغییر شناسه و بلوک‌ها.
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
    await _resolve();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
    );
  }

  Future<void> _toggleAudio() async {
    if (_absolutePath == null) return;
    if (_playing) {
      await _player.pause();
    } else {
      await _player.setFilePath(_absolutePath!);
      _player.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = _record.ext;
    final group = extGroupOf(ext);

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.35,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, controller) {
        return Container(
          decoration: const BoxDecoration(
            color: Color(0xFFFBFAF7),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCD8CE),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Text(
                _record.displayName,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                '${ext.isEmpty ? 'فایل' : ext.toUpperCase()} · '
                '${formatBytes(_record.size)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              _preview(group),
              const SizedBox(height: 16),
              if (_record.extractedText.trim().isNotEmpty &&
                  group != 'word' &&
                  group != 'excel') ...[
                Text(
                  'متن استخراج‌شده (قابل جستجو)',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 6),
                Container(
                  constraints: const BoxConstraints(maxHeight: 160),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFEDEBE5)),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      _record.extractedText,
                      style: const TextStyle(fontSize: 12, height: 1.8),
                    ),
                  ),
                ),
              ],
              _UsedIn(fileId: _record.id),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _openExternal,
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('باز کردن در برنامهٔ اصلی'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _replaceVersion,
                icon: const Icon(Icons.sync, size: 18),
                label: const Text('جایگزینی با نسخهٔ جدید'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _preview(String group) {
    if (_absolutePath == null) {
      return const SizedBox(
        height: 120,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final file = File(_absolutePath!);
    if (group == 'image') {
      return ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Image.file(file, fit: BoxFit.contain),
      );
    }

    if (group == 'audio' || group == 'video') {
      return Center(
        child: IconButton.filled(
          iconSize: 34,
          padding: const EdgeInsets.all(20),
          onPressed: _toggleAudio,
          icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
        ),
      );
    }

    if (group == 'pdf') {
      return PdfPreview(record: _record);
    }

    if (group == 'excel') {
      return XlsxViewer(record: _record);
    }

    if (group == 'word') {
      return WordTextView(record: _record);
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 26),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDEBE5)),
      ),
      child: Column(
        children: [
          Icon(
            group == 'pdf'
                ? Icons.picture_as_pdf_outlined
                : Icons.description_outlined,
            size: 34,
            color: const Color(0xFFB4B0A6),
          ),
          const SizedBox(height: 10),
          Text(
            group == 'pdf'
                ? 'پیش‌نمایش کامل PDF در برنامهٔ اصلی'
                : 'پیش‌نمایش کامل آفیس در برنامهٔ اصلی',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// «این فایل کجاها استفاده شده» — سندهایی که بلوکی به این فایل اشاره دارد.
class _UsedIn extends StatelessWidget {
  const _UsedIn({required this.fileId});

  final String fileId;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<String>>(
      future: Services.files.usedInTitles(fileId),
      builder: (context, snapshot) {
        final titles = snapshot.data ?? const <String>[];
        if (titles.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'استفاده‌شده در ${titles.length} سند',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFEDEBE5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final title in titles)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.description_outlined,
                            size: 15,
                            color: Color(0xFF8A8F9C),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
        );
      },
    );
  }
}
