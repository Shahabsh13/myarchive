import 'package:flutter/material.dart';

import '../../core/repeat.dart';
import 'common.dart';

/// مقدار یادآور: زمان دقیق و قاعدهٔ تکرار.
class ReminderValue {
  const ReminderValue({required this.at, required this.repeat});

  final DateTime at;
  final String repeat;
}

/// پنجرهٔ مشترک یادآور: تاریخ، ساعت و تکرار.
///
/// برای یادآور تسک و یادآور روی متن انتخاب‌شده یکسان استفاده می‌شود.
/// `null` یعنی کاربر رد کرد.
Future<ReminderValue?> pickReminder(
  BuildContext context, {
  DateTime? current,
  String repeat = RepeatRule.none,
}) async {
  final now = DateTime.now();
  final base = current ?? now.add(const Duration(hours: 1));

  final date = await showDatePicker(
    context: context,
    initialDate: base,
    firstDate: DateTime(now.year - 1),
    lastDate: DateTime(now.year + 5),
    helpText: 'تاریخ یادآور',
  );
  if (date == null || !context.mounted) return null;

  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(base),
    helpText: 'ساعت یادآور',
  );
  if (time == null || !context.mounted) return null;

  final rule = await _pickRepeat(context, repeat);
  if (rule == null || !context.mounted) return null;

  return ReminderValue(
    at: DateTime(date.year, date.month, date.day, time.hour, time.minute),
    repeat: rule,
  );
}

/// انتخاب قاعدهٔ تکرار در یک شیت کوچک. `null` یعنی کاربر رد کرد.
Future<String?> _pickRepeat(BuildContext context, String current) {
  return showSoftSheet<String>(
    context,
    (sheetContext) => Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFBFAF7),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  'تکرار یادآور',
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
            ),
            for (final rule in RepeatRule.all)
              ListTile(
                leading: Icon(
                  rule == RepeatRule.none ? Icons.block : Icons.repeat,
                  size: 20,
                ),
                title: Text(RepeatRule.label(rule)),
                trailing: current == rule
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, rule),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
    rounded: false,
  );
}
