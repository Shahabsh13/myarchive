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

/// نوار ابزار Office: سربرگ‌های انگلیسی در بالا و گروه‌های فرمان در پایین.
class OfficeRibbon extends StatefulWidget {
  const OfficeRibbon({
    super.key,
    required this.accent,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.groups,
  });

  final Color accent;
  final List<String> tabs;
  final int selected;
  final ValueChanged<int> onSelect;
  final List<OfficeGroup> groups;

  @override
  State<OfficeRibbon> createState() => _OfficeRibbonState();
}

class _OfficeRibbonState extends State<OfficeRibbon> {
  /// با کشیدن به بالا نوار پنهان می‌شود و با کشیدن به پایین دوباره می‌آید.
  bool _collapsed = false;

  void _onDragEnd(DragEndDetails details) {
    final speed = details.primaryVelocity ?? 0;
    if (speed < -150 && !_collapsed) {
      setState(() => _collapsed = true);
    } else if (speed > 150 && _collapsed) {
      setState(() => _collapsed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Office چپ‌به‌راست است، حتی وقتی زبان برنامه فارسی باشد.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: _onDragEnd,
        child: _collapsed ? _handleBar() : _fullRibbon(),
      ),
    );
  }

  /// نوار باریک وقتی نوار ابزار پنهان است؛ با لمس یا کشیدن به پایین باز می‌شود.
  Widget _handleBar() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _collapsed = false),
      child: Container(
        height: 26,
        decoration: const BoxDecoration(
          color: OfficeStyle.paper,
          border: Border(bottom: BorderSide(color: OfficeStyle.line)),
        ),
        alignment: Alignment.center,
        child: const Icon(
          Icons.keyboard_arrow_down,
          size: 20,
          color: OfficeStyle.soft,
        ),
      ),
    );
  }

  Widget _fullRibbon() {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: OfficeStyle.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 38,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: Row(
                children: [
                  for (var i = 0; i < widget.tabs.length; i++)
                    _OfficeTab(
                      label: widget.tabs[i],
                      accent: widget.accent,
                      selected: widget.selected == i,
                      onTap: () => widget.onSelect(i),
                    ),
                ],
              ),
            ),
          ),
          Container(
            height: 92,
            color: OfficeStyle.paper,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(width: 4),
                  for (var i = 0; i < widget.groups.length; i++) ...[
                    widget.groups[i],
                    if (i != widget.groups.length - 1)
                      Container(
                        width: 1,
                        margin: const EdgeInsets.symmetric(vertical: 8),
                        color: const Color(0xFFD2D0CE),
                      ),
                  ],
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OfficeTab extends StatelessWidget {
  const _OfficeTab({
    required this.label,
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? accent : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            letterSpacing: 0.3,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? accent : OfficeStyle.ink,
          ),
        ),
      ),
    );
  }
}

/// یک گروه از فرمان‌ها با عنوان کوچک در پایین (مثل Font یا Cells).
class OfficeGroup extends StatelessWidget {
  const OfficeGroup({super.key, required this.caption, required this.children});

  final String caption;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: children,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(
              caption,
              style: const TextStyle(
                fontSize: 10,
                height: 1.1,
                color: OfficeStyle.soft,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ظاهر یک دکمهٔ بزرگ Office: آیکن بالا، نوشتهٔ کوچک پایین.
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
      width: 62,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            height: 26,
            child: Center(
              child: leading ??
                  Icon(icon, size: 22, color: contentColor),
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
                    fontSize: 10,
                    height: 1.1,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: contentColor,
                  ),
                ),
              ),
              if (hasMenu)
                const Icon(
                  Icons.arrow_drop_down,
                  size: 13,
                  color: OfficeStyle.soft,
                ),
            ],
          ),
          if (active)
            Container(
              margin: const EdgeInsets.only(top: 2),
              width: 18,
              height: 2,
              color: tint,
            ),
        ],
      ),
    );
  }
}

/// دکمهٔ بزرگ Office که با لمس اجرا می‌شود.
class OfficeBigButton extends StatelessWidget {
  const OfficeBigButton({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    required this.onPressed,
    this.active = false,
    this.accent,
    this.hasMenu = false,
    this.tooltip,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final VoidCallback? onPressed;
  final bool active;
  final Color? accent;
  final bool hasMenu;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final tint = accent ?? OfficeStyle.ink;
    return Tooltip(
      message: tooltip ?? label,
      waitDuration: const Duration(milliseconds: 400),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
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
              hasMenu: hasMenu,
              enabled: onPressed != null,
              accent: accent,
            ),
          ),
        ),
      ),
    );
  }
}

/// دکمهٔ Office با منوی بازشو (مثل Text Color یا Orientation).
class OfficeMenuButton<T> extends StatelessWidget {
  const OfficeMenuButton({
    super.key,
    required this.face,
    required this.onSelected,
    required this.itemBuilder,
    this.tooltip,
    this.enabled = true,
  });

  final OfficeButtonFace face;
  final ValueChanged<T> onSelected;
  final PopupMenuItemBuilder<T> itemBuilder;
  final String? tooltip;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      tooltip: tooltip ?? face.label,
      enabled: enabled,
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      onSelected: onSelected,
      itemBuilder: itemBuilder,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
        child: face,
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
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
        child: Material(
          color: active ? tint.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onPressed,
            child: Container(
              width: 34,
              height: 64,
              alignment: Alignment.center,
              child: Text(
                letter,
                style: TextStyle(
                  fontSize: 17,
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
