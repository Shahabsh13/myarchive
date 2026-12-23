import 'package:flutter_test/flutter_test.dart';
import 'package:myarchive/core/dates.dart';
import 'package:myarchive/core/occasions.dart';
import 'package:myarchive/core/repeat.dart';

void main() {
  test('نوروز مناسبت و تعطیل است', () {
    final nowruz = DualDate.jalaliToDate(1405, 1, 1);
    expect(Occasions.nameOn(nowruz), 'نوروز');
    expect(Occasions.isHoliday(nowruz), isTrue);
  });

  test('جمعه تعطیل است', () {
    final friday = DateTime(2026, 12, 11);
    expect(friday.weekday, DateTime.friday);
    expect(Occasions.isWeekend(friday), isTrue);
    expect(Occasions.isHoliday(friday), isTrue);
  });

  test('روز عادی مناسبت ندارد', () {
    final day = DualDate.jalaliToDate(1405, 6, 10);
    expect(Occasions.nameOn(day), isNull);
    expect(Occasions.inMonth(6), isEmpty);
  });

  test('مناسبت قمری و میلادی پیدا می‌شود', () {
    final h = Occasions.toHijri(DateTime(2026, 3, 21));
    expect(h.$1, 1447);
    final eid = Occasions.hijri['10-1'];
    expect(eid, isNotNull);
    final greg = Occasions.allOn(DateTime(2026, 12, 25))
        .where((o) => o.kind == OccasionKind.gregorian)
        .map((o) => o.name);
    expect(greg, contains('کریسمس'));
  });

  test('تاریخ میلادی کوتاه با رقم فارسی نوشته می‌شود', () {
    expect(
      DualDate.gregorianShort(DateTime(2026, 12, 9)),
      '۹ دسامبر ۲۰۲۶',
    );
  });

  test('سررسید بعدی هر روز و هر هفته ساعت را نگه می‌دارد', () {
    final due = DualDate.jalaliToDate(1405, 2, 5).add(
      const Duration(hours: 9, minutes: 30),
    );
    final tomorrow = RepeatRule.next(due, RepeatRule.daily);
    expect(tomorrow.day, due.day + 1);
    expect(tomorrow.hour, 9);
    expect(tomorrow.minute, 30);
    expect(RepeatRule.next(due, RepeatRule.weekly).difference(due).inDays, 7);
    expect(RepeatRule.next(due, RepeatRule.none), due);
  });

  test('ماه شمسی کوتاه روز را به آخر ماه می‌برد', () {
    final due = DualDate.jalaliToDate(1405, 6, 31);
    final next = RepeatRule.next(due, RepeatRule.monthly);
    final jalali = DualDate.jalali(next);
    expect(jalali.month, 7);
    expect(jalali.day, 30);
  });
}
