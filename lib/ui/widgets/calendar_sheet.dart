import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/occasions.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/task.dart';
import '../screens/item_editor_screen.dart';
import 'common.dart';
import 'task_tile.dart';

/// تقویم شمسی با کارهای هر روز.
///
/// تاریخ‌ها شمسی هستند و تاریخ میلادی هر روز انتخاب‌شده زیر آن نوشته می‌شود.
/// مناسبت‌های ثابت و جمعه‌ها با رنگ قرمز نشان داده می‌شوند.
class CalendarSheet extends StatefulWidget {
  const CalendarSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showSoftSheet<void>(
      context,
      (_) => const CalendarSheet(),
      rounded: false,
    );
  }

  @override
  State<CalendarSheet> createState() => _CalendarSheetState();
}

class _CalendarSheetState extends State<CalendarSheet> {
  late int _year;
  late int _month;
  late DateTime _selected;

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    final jalali = DualDate.jalali(today);
    _year = jalali.year;
    _month = jalali.month;
    _selected = DateTime(today.year, today.month, today.day);
  }

  void _goToday() {
    final today = DateTime.now();
    final jalali = DualDate.jalali(today);
    setState(() {
      _year = jalali.year;
      _month = jalali.month;
      _selected = DualDate.startOfDay(today);
    });
  }

  void _shift(int delta) {
    setState(() {
      _month += delta;
      if (_month > 12) {
        _month = 1;
        _year += 1;
      } else if (_month < 1) {
        _month = 12;
        _year -= 1;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final monthLength = DualDate.jalaliMonthLength(_year, _month);
    final first = DualDate.firstDayOfJalaliMonth(_year, _month);
    final leading = DualDate.weekdayColumn(first);
    final today = DateTime.now();

    return DraggableScrollableSheet(
      initialChildSize: 0.78,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, controller) {
        return Container(
          decoration: const BoxDecoration(
            color: Color(0xFFFBFAF7),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0;
              // کشیدن به چپ: ماه بعد؛ کشیدن به راست: ماه قبل.
              if (velocity < -120) {
                _shift(1);
              } else if (velocity > 120) {
                _shift(-1);
              }
            },
            child: ListView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDCD8CE),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    IconButton(
                      onPressed: () => _shift(-1),
                      icon: const Icon(Icons.chevron_right),
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          '${DualDate.jalaliMonths[_month - 1]} ${DualDate.persianDigits('$_year')}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => _shift(1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                  ],
                ),
                Center(
                  child: TextButton.icon(
                    onPressed: _goToday,
                    icon: const Icon(Icons.today, size: 16),
                    label: const Text('امروز'),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (var i = 0;
                        i < DualDate.persianWeekdayShort.length;
                        i++)
                      Expanded(
                        child: Center(
                          child: Text(
                            DualDate.persianWeekdayShort[i],
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color:
                                      i == 6 ? const Color(0xFFC0392B) : null,
                                ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                _buildGrid(monthLength, leading, today),
                const Divider(height: 28),
                Padding(
                  padding: const EdgeInsets.only(right: 4, bottom: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'کارهای ${DualDate.jalaliShort(_selected)}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (Occasions.isHoliday(_selected))
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Text(
                            '(تعطیل)',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFFC0392B),
                            ),
                          ),
                        ),
                      const SizedBox(height: 2),
                      Text(
                        DualDate.gregorianShort(_selected),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      for (final occasion in Occasions.allOn(_selected)) ...[
                        const SizedBox(height: 6),
                        _occasionChip(occasion),
                      ],
                    ],
                  ),
                ),
                _DayTasks(day: _selected),
              ],
            ),
          ),
        );
      },
    );
  }

  /// برچسب کوچک مناسبت، با رنگ جدا برای شمسی، میلادی و قمری.
  Widget _occasionChip(OccasionItem occasion) {
    final (bg, fg) = switch (occasion.kind) {
      OccasionKind.solar => (const Color(0xFFFBEAE7), const Color(0xFFC0392B)),
      OccasionKind.gregorian => (
          const Color(0xFFEAF1F7),
          const Color(0xFF2F6C9E)
        ),
      OccasionKind.hijri => (const Color(0xFFE7F1EB), const Color(0xFF215B41)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        occasion.name,
        style: TextStyle(
          fontSize: 12,
          color: fg,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// رنگ نقطهٔ زیر روز تقویم بر اساس نوع مناسبت آن روز.
  Color? _dotColor(DateTime date) {
    final all = Occasions.allOn(date);
    if (all.isEmpty) return null;
    if (all.any((o) => o.kind == OccasionKind.solar)) {
      return const Color(0xFFC0392B);
    }
    if (all.any((o) => o.kind == OccasionKind.hijri)) {
      return AppTheme.primary;
    }
    return const Color(0xFF2F6C9E);
  }

  Widget _buildGrid(int monthLength, int leading, DateTime today) {
    final cells = <Widget>[];

    for (var i = 0; i < leading; i++) {
      cells.add(const SizedBox.shrink());
    }

    for (var day = 1; day <= monthLength; day++) {
      final date = DualDate.jalaliToDate(_year, _month, day);
      final isToday = DualDate.sameDay(date, today);
      final isSelected = DualDate.sameDay(date, _selected);
      final holiday = Occasions.isHoliday(date);

      cells.add(
        GestureDetector(
          onTap: () => setState(() => _selected = date),
          child: Container(
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: isSelected
                  ? Theme.of(context).colorScheme.primaryContainer
                  : isToday
                      ? const Color(0xFFEDEBE5)
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            height: 48,
            alignment: Alignment.center,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  DualDate.persianDigits('$day'),
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.1,
                    color: holiday ? const Color(0xFFC0392B) : null,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                  ),
                ),
                Text(
                  DualDate.persianDigits('${date.day}'),
                  style: const TextStyle(
                    fontSize: 9,
                    height: 1.2,
                    color: Color(0xFFA9A498),
                  ),
                ),
                const SizedBox(height: 2),
                if (holiday)
                  const Text(
                    '(تعطیل)',
                    style: TextStyle(
                      fontSize: 7.5,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFC0392B),
                    ),
                  )
                else
                  Container(
                    width: 4,
                    height: 4,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _dotColor(date) ?? Colors.transparent,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    // چیدن در شبکهٔ هفت‌ستونه با Wrap به‌جای GridView (ارتفاع خودکار).
    final rows = <Widget>[];
    for (var i = 0; i < cells.length; i += 7) {
      final end = (i + 7 > cells.length) ? cells.length : i + 7;
      final slice = cells.sublist(i, end);
      rows.add(
        Row(
          children: [
            ...slice.map((cell) => Expanded(child: cell)).toList(),
            for (var pad = slice.length; pad < 7; pad++)
              const Expanded(child: SizedBox.shrink()),
          ],
        ),
      );
    }
    return Column(children: rows);
  }
}

class _DayTasks extends StatelessWidget {
  const _DayTasks({required this.day});

  final DateTime day;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Task>>(
      future: Services.tasks.onDay(day),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final tasks = snapshot.data!;
        if (tasks.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Text(
              'کاری برای این روز ثبت نشده است.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          );
        }
        return Column(
          children: [
            for (final task in tasks)
              TaskTile(
                task: task,
                onToggle: () async {
                  final rolled = await Services.tasks.toggle(task.id);
                  if (rolled != null) {
                    await Services.notifications.scheduleTask(rolled);
                  }
                },
                onTap: task.itemId == null
                    ? null
                    : () async {
                        final item = await Services.items.byId(task.itemId!);
                        if (item == null || !context.mounted) return;
                        final navigator = Navigator.of(context);
                        navigator.pop();
                        await openItemEditor(
                          navigator.context,
                          item,
                          focusBlockId: task.blockId,
                        );
                      },
              ),
          ],
        );
      },
    );
  }
}
