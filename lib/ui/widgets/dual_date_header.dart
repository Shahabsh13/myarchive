import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/occasions.dart';
import '../../core/theme.dart';

/// هدر تاریخ دوگانه؛ لمس آن تقویم را باز می‌کند.
class DualDateHeader extends StatelessWidget {
  const DualDateHeader({super.key, required this.onTap, this.date});

  final VoidCallback onTap;
  final DateTime? date;

  @override
  Widget build(BuildContext context) {
    final value = date ?? DateTime.now();
    final occasions = Occasions.allOn(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'آرشیو من',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: AppTheme.primary,
            letterSpacing: 1.2,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 5),
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // خط عمودی کوتاه طلایی، سمت راست تاریخ.
                Container(
                  width: 3,
                  margin: const EdgeInsets.only(top: 2, bottom: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.gold,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              DualDate.weekdayName(value),
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.gold,
                                height: 1.3,
                                letterSpacing: 0.4,
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 6),
                              child: Text(
                                '•',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: AppTheme.subtle,
                                  height: 1.3,
                                ),
                              ),
                            ),
                            Flexible(
                              child: Text(
                                DualDate.gregorianShort(value),
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.subtle,
                                  height: 1.3,
                                  letterSpacing: 0.1,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 1),
                        Row(
                          children: [
                            Text(
                              DualDate.jalaliShort(value),
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: AppTheme.ink,
                                height: 1.3,
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(width: 2),
                            if (Occasions.isOccasionHoliday(value))
                              const Padding(
                                padding: EdgeInsets.only(left: 4, top: 3),
                                child: Text(
                                  '(تعطیل)',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFC0392B),
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            const Icon(
                              Icons.expand_more,
                              size: 18,
                              color: AppTheme.gold,
                            ),
                          ],
                        ),
                        if (occasions.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final o in occasions) _occasionChip(o),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// برچسب کوچک مناسبت، هم‌رنگ با تقویم.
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        occasion.name,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: fg,
          height: 1.4,
        ),
      ),
    );
  }
}
