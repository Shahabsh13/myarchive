import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/models/file_record.dart';

/// آیکون هر گروه فایل بر اساس پسوند.
IconData fileGroupIcon(String group) {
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

/// رنگ هر گروه فایل بر اساس پسوند.
Color fileGroupColor(String group) {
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

/// نام فایل را از وسط کوتاه می‌کند تا ابتدای نام و پسوندش بماند.
String shortenFileName(String name, {int max = 34}) {
  if (name.length <= max) return name;
  final dot = name.lastIndexOf('.');
  final ext = (dot > 0 && name.length - dot <= 8) ? name.substring(dot) : '';
  final base = ext.isEmpty ? name : name.substring(0, dot);
  final keep = max - ext.length - 1;
  if (keep < 6) return name;
  final head = (keep * 0.45).floor();
  final tail = keep - head;
  return '${base.substring(0, head)}…'
      '${base.substring(base.length - tail)}$ext';
}

/// کارت یک فایل در کتابخانه و صفحهٔ پروژه.
///
/// آیکون قلم و سطل روی کارت نیست؛ کارها با لمس طولانی باز می‌شوند. در حالت
/// انتخاب چندتایی، به‌جای لمس طولانی با لمس ساده انتخاب/لغو می‌شود.
class FileTileCard extends StatefulWidget {
  const FileTileCard({
    super.key,
    required this.record,
    required this.onTap,
    this.onLongPress,
    this.showProjectTag = true,
    this.selecting = false,
    this.selected = false,
    this.embedded = false,
  });

  final FileRecord record;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// برچسب کوچک نام پروژه (دسته) در حالت عادی کتابخانه.
  final bool showProjectTag;

  final bool selecting;
  final bool selected;

  /// وقتی فهرست خودش حاشیهٔ افقی دارد (مثل صفحهٔ پروژه)، حاشیهٔ کارت حذف می‌شود.
  final bool embedded;

  @override
  State<FileTileCard> createState() => _FileTileCardState();
}

class _FileTileCardState extends State<FileTileCard> {
  File? _thumb;

  @override
  void initState() {
    super.initState();
    _loadThumb();
  }

  @override
  void didUpdateWidget(covariant FileTileCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.storedPath != widget.record.storedPath) {
      _loadThumb();
    }
  }

  /// تصویر کوچک کش‌شده برای عکس‌ها؛ برای بقیه فایل‌ها null می‌ماند.
  Future<void> _loadThumb() async {
    final record = widget.record;
    final isImage = extGroupOf(record.ext) == 'image';
    if (!isImage) {
      if (_thumb != null) setState(() => _thumb = null);
      return;
    }
    final thumb =
        await Services.store.thumbnailOf(record.storedPath, width: 200);
    if (!mounted) return;
    if (widget.record.storedPath != record.storedPath) return;
    if (thumb?.path != _thumb?.path) setState(() => _thumb = thumb);
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    final group = extGroupOf(record.ext);
    final color = fileGroupColor(group);
    final projectName = (record.projectName ?? '').trim();
    final projectColor =
        Color(record.projectColor ?? AppTheme.primary.toARGB32());
    final customLabel = record.label.trim();
    final name = customLabel.isNotEmpty
        ? customLabel
        : shortenFileName(record.originalName);
    final meta = [
      formatBytes(record.size),
      DualDate.persianDigits(
        '${record.createdAt.year}-${record.createdAt.month}',
      ),
      if (record.ownerTitle != null && record.ownerTitle!.isNotEmpty)
        'در: ${record.ownerTitle}',
    ].join(' · ');

    final iconBox = Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(fileGroupIcon(group), size: 20, color: color),
    );

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: widget.embedded ? 0 : 20,
        vertical: 3,
      ),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          boxShadow: widget.embedded ? null : AppTheme.cardShadow,
        ),
        child: Material(
          color: widget.selected
              ? AppTheme.primarySoft.withValues(alpha: 0.55)
              : AppTheme.surface,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: widget.selected
                    ? Border.all(color: AppTheme.primary)
                    : null,
              ),
            child: Row(
              children: [
                if (_thumb != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.file(
                      _thumb!,
                      width: 44,
                      height: 44,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => iconBox,
                    ),
                  )
                else
                  iconBox,
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.2,
                                fontWeight: FontWeight.w600,
                                height: 1.4,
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
                                color: const Color(
                                  0xFFF2994A,
                                ).withValues(alpha: 0.16),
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
                          if (widget.showProjectTag &&
                              projectName.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: projectColor.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  projectName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: projectColor,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 1),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontSize: 11.4,
                              height: 1.45,
                            ),
                      ),
                    ],
                  ),
                ),
                if (widget.selecting) ...[
                  const SizedBox(width: 8),
                  Icon(
                    widget.selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 22,
                    color: widget.selected ? AppTheme.primary : AppTheme.subtle,
                  ),
                ],
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }
}
