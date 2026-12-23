import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/theme.dart';
import '../../data/models/item.dart';

/// باز کردن یک بخش از پایین با انیمیشن نرم.
///
/// هنگام باز شدن، بخش آرام بالا می‌آید و محو می‌شود؛ هنگام بستن هم به همان
/// نرمی پایین می‌رود. اگر خود بخش قاب گرد خودش را دارد، [rounded] را false بدهید.
Future<T?> showSoftSheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool rounded = true,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: const Color(0x7A1E2B24),
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 360),
      reverseDuration: Duration(milliseconds: 240),
    ),
    builder: (sheetContext) {
      Widget child = builder(sheetContext);
      if (rounded) {
        child = Container(
          decoration: const BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(top: false, child: child),
        );
      }
      return _SoftSheetTransition(child: child);
    },
  );
}

/// محو شدن و کمی بالا آمدن محتوای بخش، همراه با انیمیشن خود مسیر.
class _SoftSheetTransition extends StatelessWidget {
  const _SoftSheetTransition({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null) return child;
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, inner) {
        final t =
            Curves.easeOutCubic.transform(animation.value.clamp(0.0, 1.0));
        return Opacity(
          opacity: (t * 1.15).clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 34),
            child: Transform.scale(
              scale: 0.965 + 0.035 * t,
              alignment: Alignment.bottomCenter,
              child: inner,
            ),
          ),
        );
      },
    );
  }
}

/// ورود نرم یک بخش: محو شدن همراه با کمی بالا آمدن، بعد از [delay].
class Reveal extends StatefulWidget {
  const Reveal({super.key, required this.child, this.delay = Duration.zero});

  final Widget child;
  final Duration delay;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      Future<void>.delayed(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(curved),
        child: widget.child,
      ),
    );
  }
}

/// دستگیرهٔ کوچک وسط بالای پنجره‌های پایین.
class SheetGrabber extends StatelessWidget {
  const SheetGrabber({super.key, this.top = 10, this.bottom = 8});

  final double top;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 42,
        height: 4.5,
        margin: EdgeInsets.only(top: top, bottom: bottom),
        decoration: BoxDecoration(
          color: const Color(0xFFD8D2C6),
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.trailing,
    this.icon,
  });

  final String title;
  final Widget? trailing;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 10),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                color: AppTheme.primarySoft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 16, color: AppTheme.primary),
            ),
            const SizedBox(width: 8),
          ],
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class EmptyHint extends StatelessWidget {
  const EmptyHint({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 16),
      decoration: AppTheme.card(radius: 18),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppTheme.goldSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 19, color: AppTheme.gold),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

/// کارت یک آیتم در لیست‌ها و نوارهای افقی.
class ItemCard extends StatefulWidget {
  const ItemCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.width,
  });

  final Item item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final double? width;

  @override
  State<ItemCard> createState() => _ItemCardState();
}

class _ItemCardState extends State<ItemCard> {
  bool _pressed = false;

  IconData get _icon {
    switch (widget.item.type) {
      case ItemType.note:
        return Icons.description_outlined;
      case ItemType.link:
        return Icons.link;
      case ItemType.file:
        return Icons.attach_file;
    }
  }

  /// رنگ نوار کنار کارت: نوع و سنجاق‌شدن را نشان می‌دهد.
  Color get _accent {
    if (widget.item.isPinned) return AppTheme.gold;
    switch (widget.item.type) {
      case ItemType.note:
        return AppTheme.primary;
      case ItemType.link:
        return AppTheme.sky;
      case ItemType.file:
        return AppTheme.spice;
    }
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(20);
    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: Container(
          width: widget.width,
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: AppTheme.cardShadow,
          ),
          child: Material(
            color: AppTheme.surface,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onTap,
              onLongPress: widget.onLongPress,
              splashColor: AppTheme.primary.withOpacity(0.08),
              highlightColor: AppTheme.primary.withOpacity(0.04),
              child: Stack(
                children: [
                  Padding(
                    padding:
                        const EdgeInsetsDirectional.fromSTEB(18, 14, 14, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Icon(_icon, size: 16, color: _accent),
                            const SizedBox(width: 6),
                            if (widget.item.isPinned)
                              const Icon(
                                Icons.push_pin,
                                size: 13,
                                color: AppTheme.gold,
                              ),
                            const Spacer(),
                            Text(
                              DualDate.relative(widget.item.updatedAt),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.item.displayTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.ink,
                          ),
                        ),
                        if (widget.item.preview.trim().isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            widget.item.preview,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                  PositionedDirectional(
                    start: 0,
                    top: 14,
                    bottom: 14,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        color: _accent,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// نوار پیام سریع با قابلیت بازگردانی (Undo).
void showUndoSnackBar(
  BuildContext context,
  String message, {
  required VoidCallback onUndo,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      action: SnackBarAction(label: 'بازگردانی', onPressed: onUndo),
      duration: const Duration(seconds: 5),
    ),
  );
}
