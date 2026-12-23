import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/dates.dart';
import '../../core/theme.dart';
import '../../data/models/task.dart';

/// هشدار کار تکراری: زیر فیلد عنوان نشان می‌دهد که همین کار قبلاً ثبت شده.
class DuplicateTaskNotice extends StatelessWidget {
  const DuplicateTaskNotice({super.key, required this.tasks});

  final List<Task> tasks;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      decoration: BoxDecoration(
        color: AppTheme.primarySoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFD9E6DE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tasks.length == 1
                ? 'این کار قبلاً ثبت شده:'
                : 'این کار ${DualDate.persianDigits('${tasks.length}')} بار قبلاً ثبت شده:',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppTheme.primary,
            ),
          ),
          const SizedBox(height: 4),
          for (final task in tasks)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Icon(
                    task.done
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    size: 18,
                    color: task.done ? AppTheme.subtle : AppTheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      task.title,
                      style: TextStyle(
                        fontSize: 13,
                        decoration: task.done
                            ? TextDecoration.lineThrough
                            : TextDecoration.none,
                        color: task.done ? AppTheme.subtle : AppTheme.ink,
                      ),
                    ),
                  ),
                  if (task.done) ...[
                    const SizedBox(width: 8),
                    const Text(
                      'انجام‌شده',
                      style: TextStyle(fontSize: 11, color: AppTheme.subtle),
                    ),
                  ],
                  if (task.dueAt != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      DualDate.dueLabel(task.dueAt),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.subtle,
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class TaskTile extends StatelessWidget {
  const TaskTile({
    super.key,
    required this.task,
    required this.onToggle,
    this.onTap,
    this.onLongPress,
    this.showDate = true,
  });

  final Task task;
  final VoidCallback onToggle;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final overdue = task.isOverdue;

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Checkbox(
              value: task.done,
              onChanged: (_) {
                HapticFeedback.selectionClick();
                onToggle();
              },
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.title,
                    style: TextStyle(
                      fontSize: 14,
                      decoration: task.done
                          ? TextDecoration.lineThrough
                          : TextDecoration.none,
                      color: task.done ? AppTheme.subtle : AppTheme.ink,
                    ),
                  ),
                  if (showDate && task.dueAt != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          Icon(
                            Icons.alarm,
                            size: 12,
                            color: overdue ? scheme.error : AppTheme.subtle,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            DualDate.dueLabel(task.dueAt),
                            style: TextStyle(
                              fontSize: 11,
                              color: overdue ? scheme.error : AppTheme.subtle,
                            ),
                          ),
                          if (task.repeats) ...[
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.repeat,
                              size: 12,
                              color: AppTheme.subtle,
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
