import 'package:flutter/material.dart';

import '../../core/dates.dart';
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

/// کارت یک فایل در کتابخانه و صفحهٔ پروژه.
///
/// آیکون قلم و سطل روی کارت نیست؛ کارها با لمس طولانی باز می‌شوند. در حالت
/// انتخاب چندتایی، به‌جای لمس طولانی با لمس ساده انتخاب/لغو می‌شود.
class FileTileCard extends StatelessWidget {
  const FileTileCard({
    super.key,
    required this.record,
    required this.onTap,
    this.onLongPress,
    this.showProjectTag = true,
    this.selecting = false,
    this.selected = false,
  });

  final FileRecord record;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// برچسب کوچک نام پروژه (دسته) در حالت عادی کتابخانه.
  final bool showProjectTag;

  final bool selecting;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final group = extGroupOf(record.ext);
    final color = fileGroupColor(group);
    final projectName = (record.projectName ?? '').trim();
    final projectColor = Color(record.projectColor ?? AppTheme.primary.toARGB32());
    final tagColor = projectColor;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: Material(
        color: selected
            ? AppTheme.primarySoft.withValues(alpha: 0.55)
            : Colors.white,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? AppTheme.primary : const Color(0xFFEDEBE5),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(fileGroupIcon(group), size: 19, color: color),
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
                          if (showProjectTag && projectName.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: tagColor.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  projectName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: tagColor,
                                  ),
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
                if (selecting) ...[
                  const SizedBox(width: 8),
                  Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 22,
                    color: selected ? AppTheme.primary : AppTheme.subtle,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
