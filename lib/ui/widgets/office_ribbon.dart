import 'package:flutter/material.dart';

/// رنگ‌ها و اندازه‌های نوار ابزار، هم‌راستا با ظاهر Microsoft Office.
abstract final class OfficeStyle {
  /// آبی Word.
  static const Color word = Color(0xFF185ABD);

  /// سبز Excel.
  static const Color excel = Color(0xFF107C41);

  /// زمینهٔ نوار ابزار.
  static const Color paper = Color(0xFFF3F2F1);

  /// خط جداکننده.
  static const Color line = Color(0xFFE1DFDD);

  /// متن اصلی.
  static const Color ink = Color(0xFF323130);

  /// متن کم‌رنگ.
  static const Color soft = Color(0xFF605E5C);

  /// فرمان غیرفعال.
  static const Color disabled = Color(0xFFA19F9D);
}

/// نوار ابزار موبایلی Office: یک ردیف افقی و اسکرولی از دکمه‌های کوچک
/// (آیکن بالا، نوشتهٔ ریز پایین) مثل اپ OfficeSuite.
class OfficeRibbon extends StatelessWidget {
  const OfficeRibbon({
    super.key,
    required this.accent,
    required this.groups,
  });

  final Color accent;
  final List<OfficeGroup> groups;

  @override
  Widget build(BuildContext context) {
    // Office چپ‌به‌راست است، حتی وقتی زبان برنامه فارسی باشد.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        height: 62,
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: OfficeStyle.line)),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < groups.length; i++) ...[
                groups[i],
                if (i != groups.length - 1)
                  Container(
                    width: 1,
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    color: const Color(0xFFE1DFDD),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// برچسب سفید «Home ▾» در نوار رنگی بالا؛ با لمس، لیست سربرگ‌ها باز می‌شود.
class OfficeTabMenu extends StatelessWidget {
  const OfficeTabMenu({
    super.key,
    required this.accent,
    required this.tabs,
    required this.selected,
    required this.onSelect,
  });

  final Color accent;
  final List<String> tabs;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: PopupMenuButton<int>(
        tooltip: 'Tabs',
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        onSelected: onSelect,
        itemBuilder: (menuContext) => [
          for (var i = 0; i < tabs.length; i++)
            PopupMenuItem<int>(
              value: i,
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    child: i == selected
                        ? Icon(Icons.check, size: 16, color: accent)
                        : null,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    tabs[i],
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: i == selected ? FontWeight.w700 : FontWeight.w500,
                      color: i == selected ? accent : OfficeStyle.ink,
                    ),
                  ),
                ],
              ),
            ),
        ],
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                tabs[selected],
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.keyboard_arrow_down, size: 18, color: accent),
            ],
          ),
        ),
      ),
    );
  }
}

/// یک گروه از فرمان‌ها؛ در نمای موبایل بدون عنوان و به‌صورت یک ردیف دیده می‌شود.
class OfficeGroup extends StatelessWidget {
  const OfficeGroup({super.key, required this.caption, required this.children});

  final String caption;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: children,
    );
  }
}

/// ظاهر یک دکمهٔ کوچک Office: آیکن بالا، نوشتهٔ ریز پایین.
class OfficeButtonFace extends StatelessWidget {
  const OfficeButtonFace({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    this.active = false,
    this.hasMenu = false,
    this.enabled = true,
    this.accent,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final bool active;
  final bool hasMenu;
  final bool enabled;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final color = accent ?? OfficeStyle.ink;
    final tint = accent ?? OfficeStyle.ink;
    final contentColor = !enabled
        ? OfficeStyle.disabled
        : active
            ? color
            : OfficeStyle.ink;
    return Container(
      width: 54,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            height: 22,
            child: Center(
              child: leading ??
                  Icon(icon, size: 20, color: contentColor),
            ),
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 9.5,
                    height: 1.05,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: contentColor,
                  ),
                ),
              ),
              if (hasMenu)
                const Icon(
                  Icons.arrow_drop_down,
                  size: 12,
                  color: OfficeStyle.soft,
                ),
            ],
          ),
          if (active)
            Container(
              margin: const EdgeInsets.only(top: 2),
              width: 16,
              height: 2,
              color: tint,
            ),
        ],
      ),
    );
  }
}

/// دکمهٔ کوچک Office که با لمس اجرا می‌شود.
class OfficeBigButton extends StatelessWidget {
  const OfficeBigButton({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    required this.onPressed,
    this.active = false,
    this.accent,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final VoidCallback? onPressed;
  final bool active;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final tint = accent ?? OfficeStyle.ink;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 5),
      child: Material(
        color: active ? tint.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onPressed,
          child: OfficeButtonFace(
            label: label,
            icon: icon,
            leading: leading,
            active: active,
            enabled: onPressed != null,
            accent: accent,
          ),
        ),
      ),
    );
  }
}

/// دکمهٔ Office با منوی بازشو (مثل Text Color یا Alignment).
class OfficeMenuButton<T> extends StatelessWidget {
  const OfficeMenuButton({
    super.key,
    required this.face,
    required this.onSelected,
    required this.itemBuilder,
    this.tooltip,
  });

  final OfficeButtonFace face;
  final ValueChanged<T> onSelected;
  final PopupMenuItemBuilder<T> itemBuilder;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final tint = face.accent ?? OfficeStyle.ink;
    return PopupMenuButton<T>(
      tooltip: tooltip ?? '',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      onSelected: onSelected,
      itemBuilder: itemBuilder,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 5),
        child: Material(
          color: face.active ? tint.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          child: face,
        ),
      ),
    );
  }
}

/// دکمهٔ حرفی کوچک برای قالب‌بندی متن: B، I، U.
class OfficeLetterButton extends StatelessWidget {
  const OfficeLetterButton({
    super.key,
    required this.letter,
    required this.tooltip,
    required this.active,
    required this.onPressed,
    this.accent,
    this.italic = false,
    this.underline = false,
    this.bold = true,
  });

  final String letter;
  final String tooltip;
  final bool active;
  final VoidCallback? onPressed;
  final Color? accent;
  final bool italic;
  final bool underline;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final tint = accent ?? OfficeStyle.ink;
    final color = onPressed == null
        ? OfficeStyle.disabled
        : active
            ? tint
            : OfficeStyle.ink;
    return Tooltip(
      message: tooltip,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 5),
        child: Material(
          color: active ? tint.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onPressed,
            child: Container(
              width: 30,
              height: 46,
              alignment: Alignment.center,
              child: Text(
                letter,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                  fontStyle: italic ? FontStyle.italic : FontStyle.normal,
                  decoration:
                      underline ? TextDecoration.underline : TextDecoration.none,
                  decorationColor: color,
                  color: color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
