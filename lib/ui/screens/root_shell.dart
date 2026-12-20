import 'package:flutter/material.dart';

import '../../core/services.dart';
import '../../core/theme.dart';
import '../widgets/assistant_sheet.dart';
import 'home_screen.dart';
import 'item_editor_screen.dart';
import 'library_screen.dart';
import 'projects_screen.dart';
import 'settings_screen.dart';

/// پوستهٔ اصلی: سه تب، دکمهٔ `+` در مرکز نوار پایین و دستیار شناور.
class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _index = 0;

  /// یادداشت سریع فقط یک بار در هر بار باز شدن برنامه اجرا می‌شود؛ نه بعد
  /// از هر بار بازگشت از پس‌زمینه یا قفل.
  static bool _quickNoteHandled = false;

  static const _labels = ['خانه', 'پروژه‌ها', 'کتابخانه', 'بیشتر'];
  static const _outlinedIcons = [
    Icons.home_outlined,
    Icons.folder_open_outlined,
    Icons.library_books_outlined,
    Icons.more_horiz,
  ];
  static const _solidIcons = [
    Icons.home,
    Icons.folder,
    Icons.library_books,
    Icons.more_horiz,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenQuickNote());
  }

  /// اگر کاربر «یادداشت سریع» را به‌عنوان صفحهٔ شروع انتخاب کرده باشد،
  /// مستقیم ویرایشگر یک سند خام تازه باز می‌شود.
  Future<void> _maybeOpenQuickNote() async {
    if (_quickNoteHandled) return;
    _quickNoteHandled = true;
    final settings = await Services.db.settings();
    if (settings['start_screen'] != 'quick_note') return;
    if (!mounted) return;
    await _capture();
  }

  Future<void> _capture() async {
    final item = await Services.items.create();
    if (!mounted) return;
    await openItemEditor(context, item);
  }

  @override
  Widget build(BuildContext context) {
    // در تب‌های دیگر، دکمهٔ بک گوشی اول به تب خانه برمی‌گردد و از برنامه خارج نمی‌شود.
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) setState(() => _index = 0);
      },
      child: Scaffold(
        body: Stack(
          children: [
            IndexedStack(
              index: _index,
              children: const [
                HomeScreen(),
                ProjectsScreen(),
                LibraryScreen(),
                SettingsScreen(),
              ],
            ),
            Positioned(
              right: 18,
              bottom: 14,
              child: FloatingActionButton.small(
                heroTag: 'assistant',
                backgroundColor: AppTheme.gold,
                foregroundColor: Colors.white,
                onPressed: () => AssistantSheet.show(context),
                child: const Icon(Icons.auto_awesome, size: 18),
              ),
            ),
          ],
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
        floatingActionButton: FloatingActionButton(
          heroTag: 'capture',
          onPressed: _capture,
          shape: const CircleBorder(),
          child: const Icon(Icons.add, size: 28),
        ),
        bottomNavigationBar: BottomAppBar(
          color: AppTheme.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 8,
          shape: const CircularNotchedRectangle(),
          notchMargin: 8,
          height: 68,
          padding: EdgeInsets.zero,
          child: Row(
            children: [
              Expanded(child: _navItem(0)),
              Expanded(child: _navItem(1)),
              const SizedBox(width: 76),
              Expanded(child: _navItem(2)),
              Expanded(child: _navItem(3)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navItem(int index) {
    final selected = _index == index;
    final color = selected ? AppTheme.primary : AppTheme.subtle;
    return InkWell(
      onTap: () => setState(() => _index = index),
      splashColor: AppTheme.primary.withOpacity(0.08),
      highlightColor: AppTheme.primary.withOpacity(0.04),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            width: 46,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? AppTheme.primarySoft : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              selected ? _solidIcons[index] : _outlinedIcons[index],
              size: 21,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            _labels[index],
            style: TextStyle(
              fontSize: 10.5,
              color: color,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}
