import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/file_record.dart';
import '../../services/docx_reader.dart';
import '../../services/xlsx_writer.dart';
import '../widgets/assistant_sheet.dart';
import '../widgets/create_sheet.dart';
import 'file_preview_sheet.dart';
import 'home_screen.dart';
import 'item_editor_screen.dart';
import 'library_screen.dart';
import 'projects_screen.dart';
import 'settings_screen.dart';

/// پوستهٔ اصلی: چهار تب، نوار پایین شیشه‌ای شناور با دکمهٔ `+` در مرکز و
/// دستیار شناور.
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
    await _createNote();
  }

  /// دکمهٔ `+`: پنجرهٔ «فایل تازه» را باز می‌کند.
  Future<void> _capture() async {
    final kind = await showCreateSheet(context);
    if (kind == null || !mounted) return;
    try {
      if (kind == CreateKind.note) {
        await _createNote();
        return;
      }
      final record = await _createBlankOffice(word: kind == CreateKind.word);
      if (!mounted) return;
      // A new blank Excel sheet closed while still empty is not kept.
      await FilePreviewSheet.show(
        context,
        record,
        startEditing: true,
        discardIfEmpty: kind == CreateKind.excel,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ساختن فایل ممکن نشد')));
    }
  }

  Future<void> _createNote() async {
    final item = await Services.items.create();
    if (!mounted) return;
    await openItemEditor(context, item);
  }

  /// یک فایل خالی Word یا Excel می‌سازد و در کتابخانه ثبت می‌کند.
  Future<FileRecord> _createBlankOffice({required bool word}) async {
    final now = DateTime.now();
    final bytes = word ? createBlankDocx(now) : createBlankXlsx(now);
    final ext = word ? 'docx' : 'xlsx';
    final name = word
        ? 'سند Word ${DualDate.jalaliShort(now)}.docx'
        : 'برگه ${DualDate.jalaliShort(now)}.xlsx';
    final temp = File(
      '${Directory.systemTemp.path}/myarchive_new_'
      '${now.microsecondsSinceEpoch}.$ext',
    );
    await temp.writeAsBytes(bytes, flush: true);
    try {
      final added = await Services.files.addFile(
        sourcePath: temp.path,
        originalName: name,
      );
      return added.file;
    } finally {
      try {
        await temp.delete();
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    // در تب‌های دیگر، دکمهٔ بک گوشی اول به تب خانه برمی‌گردد و از برنامه خارج نمی‌شود.
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) setState(() => _index = 0);
      },
      child: Scaffold(
        extendBody: true,
        body: Stack(
          children: [
            _FadeIndexedStack(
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
              bottom: 104 + bottomInset,
              child: FloatingActionButton.small(
                heroTag: 'assistant',
                backgroundColor: AppTheme.gold,
                foregroundColor: Colors.white,
                onPressed: () => AssistantSheet.show(context),
                child: const Icon(Icons.auto_awesome, size: 18),
              ),
            ),
            Positioned(
              left: 14,
              right: 14,
              bottom: 10 + bottomInset,
              child: SizedBox(
                height: 86,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.bottomCenter,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _GlassBar(
                        child: Row(
                          children: [
                            Expanded(child: _navItem(0)),
                            Expanded(child: _navItem(1)),
                            const SizedBox(width: 68),
                            Expanded(child: _navItem(2)),
                            Expanded(child: _navItem(3)),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      bottom: 22,
                      child: Center(child: _addButton()),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// دکمهٔ `+` وسط نوار؛ کمی بالاتر از نوار می‌ایستد.
  Widget _addButton() => _AddButton(onTap: _capture);

  Widget _navItem(int index) {
    final selected = _index == index;
    final color = selected ? AppTheme.primary : AppTheme.subtle;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _index = index),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            width: 48,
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
          const SizedBox(height: 3),
          AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 220),
            style: TextStyle(
              fontSize: 11,
              color: color,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
            child: Text(_labels[index]),
          ),
        ],
      ),
    );
  }
}

/// دکمهٔ گرد `+`؛ با لمس کمی کوچک می‌شود و لرزش کوتاه دارد.
class _AddButton extends StatefulWidget {
  const _AddButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_AddButton> createState() => _AddButtonState();
}

class _AddButtonState extends State<_AddButton> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onTap();
        },
        child: AnimatedScale(
          scale: _pressed ? 0.92 : 1,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
          child: Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF2A624D), AppTheme.primary],
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x401F4D3B),
                  blurRadius: 16,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: const Icon(Icons.add, size: 28, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// نوار پایین شیشه‌ای: محتوای پشت آن محو دیده می‌شود.
class _GlassBar extends StatelessWidget {
  const _GlassBar({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(32),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: AppTheme.surface.withOpacity(0.86),
            borderRadius: BorderRadius.circular(32),
            border: Border.all(color: Colors.white.withOpacity(0.7), width: 1),
            boxShadow: const [
              BoxShadow(
                color: Color(0x1F0E2418),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// جابه‌جایی تب‌ها با محو نرم؛ وضعیت هر تب حفظ می‌شود.
class _FadeIndexedStack extends StatefulWidget {
  const _FadeIndexedStack({required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  State<_FadeIndexedStack> createState() => _FadeIndexedStackState();
}

class _FadeIndexedStackState extends State<_FadeIndexedStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    value: 1,
  );

  @override
  void didUpdateWidget(covariant _FadeIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) _controller.forward(from: 0);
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
          begin: const Offset(0, 0.012),
          end: Offset.zero,
        ).animate(curved),
        child: IndexedStack(index: widget.index, children: widget.children),
      ),
    );
  }
}
