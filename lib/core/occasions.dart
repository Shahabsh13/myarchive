import 'dates.dart';

/// نوع مناسبت: شمسی، میلادی یا قمری.
enum OccasionKind { solar, gregorian, hijri }

/// یک مناسبت در یک روز.
class OccasionItem {
  const OccasionItem(this.name, this.kind);

  final String name;
  final OccasionKind kind;
}

/// مناسبت‌های ثابت تقویم شمسی، میلادی و قمری.
///
/// این داده داخل برنامه است، نه در اینترنت. مناسبت‌های شمسی و میلادی تاریخ
/// ثابت دارند. مناسبت‌های قمری هر سال جابه‌جا می‌شوند و با تبدیل تاریخ به
/// هجری قمری پیدا می‌شوند؛ ممکن است یک روز با تقویم رسمی اختلاف داشته باشند.
class Occasions {
  Occasions._();

  static const Map<String, String> solar = <String, String>{
    '1-1': 'نوروز',
    '1-2': 'نوروز',
    '1-3': 'نوروز',
    '1-4': 'نوروز',
    '1-12': 'روز جمهوری اسلامی',
    '1-13': 'روز طبیعت',
    '2-25': 'روز بزرگداشت فردوسی',
    '3-14': 'رحلت امام خمینی',
    '3-15': 'قیام ۱۵ خرداد',
    '4-13': 'روز صنعت و معدن',
    '5-14': 'روز بزرگداشت خیام',
    '7-30': 'روز بزرگداشت مولوی',
    '8-8': 'روز بزرگداشت ابوعلی سینا',
    '9-30': 'روز بزرگداشت خوارزمی',
    '10-22': 'روز بزرگداشت ابوریحان بیرونی',
    '11-22': 'پیروزی انقلاب اسلامی',
    '12-29': 'روز ملی شدن صنعت نفت',
  };

  static const Map<String, String> gregorian = <String, String>{
    '1-1': 'آغاز سال میلادی',
    '2-14': 'روز عشق و دوستی',
    '3-8': 'روز جهانی زنان',
    '4-22': 'روز زمین',
    '5-1': 'روز جهانی کارگر',
    '6-1': 'روز جهانی کودک',
    '9-21': 'روز جهانی صلح',
    '10-1': 'روز جهانی سالمندان',
    '12-25': 'کریسمس',
    '12-31': 'آخرین روز سال میلادی',
  };

  static const Map<String, String> hijri = <String, String>{
    '1-9': 'تاسوعای حسینی',
    '1-10': 'عاشورای حسینی',
    '2-20': 'اربعین حسینی',
    '2-28': 'رحلت پیامبر اسلام',
    '2-30': 'شهادت امام رضا',
    '3-8': 'شهادت امام حسن عسکری',
    '3-17': 'میلاد پیامبر اسلام',
    '6-3': 'شهادت حضرت فاطمه',
    '7-13': 'ولادت امام علی',
    '7-27': 'مبعث پیامبر اسلام',
    '8-15': 'ولادت امام زمان',
    '9-1': 'آغاز ماه رمضان',
    '9-21': 'شهادت امام علی',
    '10-1': 'عید فطر',
    '10-2': 'عید فطر',
    '12-10': 'عید قربان',
    '12-18': 'عید غدیر',
  };

  /// تبدیل تاریخ میلادی به هجری قمری (تقویم جدولی).
  ///
  /// خروجی: (سال، ماه، روز) قمری.
  static (int, int, int) toHijri(DateTime date) {
    final jd = _toJdn(date.year, date.month, date.day);
    final l = jd - 1948440 + 10632;
    final n = (l - 1) ~/ 10631;
    final l2 = l - 10631 * n + 354;
    final j = ((10985 - l2) ~/ 5316) * ((50 * l2) ~/ 17719) +
        (l2 ~/ 5670) * ((43 * l2) ~/ 15238);
    final l3 = l2 -
        ((30 - j) ~/ 15) * ((17719 * j) ~/ 50) -
        (j ~/ 16) * ((15238 * j) ~/ 43) +
        29;
    final m = (24 * l3) ~/ 709;
    final d = l3 - (709 * m) ~/ 24;
    final y = 30 * n + j - 30;
    return (y, m, d);
  }

  /// شمارهٔ روز ژولینی از تاریخ میلادی.
  static int _toJdn(int year, int month, int day) {
    final a = (14 - month) ~/ 12;
    final y = year + 4800 - a;
    final m = month + 12 * a - 3;
    return day +
        (153 * m + 2) ~/ 5 +
        365 * y +
        y ~/ 4 -
        y ~/ 100 +
        y ~/ 400 -
        32045;
  }

  /// همهٔ مناسبت‌های این روز: شمسی، میلادی و قمری.
  static List<OccasionItem> allOn(DateTime date) {
    final result = <OccasionItem>[];
    final j = DualDate.jalali(date);
    final solarName = solar['${j.month}-${j.day}'];
    if (solarName != null)
      result.add(OccasionItem(solarName, OccasionKind.solar));
    final gregName = gregorian['${date.month}-${date.day}'];
    if (gregName != null) {
      result.add(OccasionItem(gregName, OccasionKind.gregorian));
    }
    final h = toHijri(date);
    final hijriName = hijri['${h.$2}-${h.$3}'];
    if (hijriName != null)
      result.add(OccasionItem(hijriName, OccasionKind.hijri));
    return result;
  }

  /// نام مناسبت این روز، یا `null`.
  static String? nameOn(DateTime date) {
    final all = allOn(date);
    return all.isEmpty ? null : all.first.name;
  }

  /// جمعه در ایران تعطیل است.
  static bool isWeekend(DateTime date) => date.weekday == DateTime.friday;

  /// روزهای تعطیل رسمی شمسی (غیر از جمعه‌ها).
  static const Set<String> _solarHolidays = {
    '1-1',
    '1-2',
    '1-3',
    '1-4',
    '1-12',
    '1-13',
    '3-14',
    '3-15',
    '11-22',
    '12-29',
  };

  /// روزهای تعطیل رسمی قمری (غیر از جمعه‌ها).
  static const Set<String> _hijriHolidays = {
    '1-9',
    '1-10',
    '2-20',
    '2-28',
    '2-30',
    '3-8',
    '3-17',
    '6-3',
    '7-13',
    '7-27',
    '8-15',
    '9-21',
    '10-1',
    '10-2',
    '12-10',
    '12-18',
  };

  /// تعطیل رسمی ایران: جمعه‌ها و تعطیل‌های شمسی و قمری.
  static bool isHoliday(DateTime date) {
    if (isWeekend(date)) return true;
    return isOccasionHoliday(date);
  }

  /// تعطیل رسمی که به یک مناسبت (شمسی یا قمری) گره خورده است؛ جمعه‌ها را
  /// شامل نمی‌شود. برای نوشتن «(تعطیل)» کنار مناسبت به کار می‌رود.
  static bool isOccasionHoliday(DateTime date) {
    if (_solarHolidays.contains(_solarKey(date))) return true;
    final h = toHijri(date);
    return _hijriHolidays.contains('${h.$2}-${h.$3}');
  }

  static String _solarKey(DateTime date) {
    final j = DualDate.jalali(date);
    return '${j.month}-${j.day}';
  }

  /// مناسبت‌های یک ماه شمسی به شکل «روز ← نام».
  static Map<int, String> inMonth(int month) {
    final result = <int, String>{};
    solar.forEach((key, name) {
      final parts = key.split('-');
      if (int.tryParse(parts[0]) == month) {
        final day = int.tryParse(parts[1]);
        if (day != null) result[day] = name;
      }
    });
    return result;
  }
}
