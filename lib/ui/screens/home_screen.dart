import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/item.dart';
import '../../data/models/task.dart';
import '../widgets/action_sheet.dart';
import '../widgets/calendar_sheet.dart';
import '../widgets/common.dart';
import '../widgets/dual_date_header.dart';
import '../widgets/item_actions.dart';
import '../widgets/task_editor_sheet.dart';
import '../widgets/task_tile.dart';
import 'item_editor_screen.dart';
import 'search_screen.dart';

/// تب خانه: تاریخ دوگانه، جستجو، سنجاق‌شده‌ها، کارهای امروز و دسترسی اخیر.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late Future<List<Item>> _pinned;
  late Future<List<Task>> _overdue;
  late Future<List<Task>> _today;
  late Future<List<Task>> _done;
  late Future<List<Item>> _recent;

  @override
  void initState() {
    super.initState();
    _load();
    AppEvents.revision.addListener(_onRevision);
  }

  @override
  void dispose() {
    AppEvents.revision.removeListener(_onRevision);
    super.dispose();
  }

  /// فقط وقتی داده واقعاً عوض شد دوباره از دیتابیس می‌خوانیم؛ نه با هر
  /// بازسازی صفحه.
  void _load() {
    _pinned = Services.items.pinned();
    _overdue = Services.tasks.overdue();
    _today = Services.tasks.today();
    _done = Services.tasks.done();
    _recent = Services.items.recent(limit: 12);
  }

  void _onRevision() {
    if (!mounted) return;
    setState(_load);
  }

  Future<void> _refresh() async {
    setState(_load);
    await Future.wait([_pinned, _overdue, _today, _done, _recent]);
  }

  /// ساخت یک کار مستقل (خارج از سند) از کارت کارهای خانه.
  Future<void> _addTask() => showTaskEditor(context);

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(child: Reveal(child: _header(context))),
            SliverToBoxAdapter(
              child: Reveal(
                delay: const Duration(milliseconds: 50),
                child: _PinnedSection(future: _pinned),
              ),
            ),
            SliverToBoxAdapter(
              child: Reveal(
                delay: const Duration(milliseconds: 100),
                child: _OverdueSection(future: _overdue),
              ),
            ),
            SliverToBoxAdapter(
              child: Reveal(
                delay: const Duration(milliseconds: 150),
                child: _TodaySection(future: _today, onAdd: _addTask),
              ),
            ),
            SliverToBoxAdapter(
              child: Reveal(
                delay: const Duration(milliseconds: 200),
                child: _DoneSection(future: _done),
              ),
            ),
            SliverToBoxAdapter(
              child: Reveal(
                delay: const Duration(milliseconds: 250),
                child: _RecentSection(future: _recent),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 110)),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DualDateHeader(onTap: () => CalendarSheet.show(context)),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SearchScreen()),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              decoration: AppTheme.card(radius: 16),
              child: Row(
                children: const [
                  Icon(Icons.search, size: 19, color: AppTheme.primary),
                  SizedBox(width: 10),
                  Text(
                    'جستجو در نام، متادیتا و متن فایل‌ها',
                    style: TextStyle(fontSize: 13, color: AppTheme.subtle),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PinnedSection extends StatelessWidget {
  const _PinnedSection({required this.future});

  final Future<List<Item>> future;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Item>>(
      future: future,
      builder: (context, snapshot) {
        final items = snapshot.data ?? const <Item>[];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'سنجاق‌شده‌ها',
              icon: Icons.push_pin_outlined,
              trailing: items.isEmpty
                  ? null
                  : Text(
                      '${items.length} مورد',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
            ),
            if (items.isEmpty)
              const EmptyHint(
                icon: Icons.push_pin_outlined,
                text: 'هنوز چیزی سنجاق نکرده‌اید. در ویرایشگر یادداشت، آیکن سنجاق را بزنید.',
              )
            else
              SizedBox(
                height: 116,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return ItemCard(
                      item: item,
                      width: 210,
                      onTap: () => openItemEditor(context, item),
                      onLongPress: () {
                        HapticFeedback.mediumImpact();
                        showItemActions(context, item);
                      },
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

/// تیک زدن کار. کار تکرارشونده به سررسید بعدی می‌رود و آلارم تازه می‌گیرد.
Future<void> _toggleTask(Task task) async {
  final rolled = await Services.tasks.toggle(task.id);
  if (rolled != null) await Services.notifications.scheduleTask(rolled);
}

/// عقب انداختن کار یک ساعت و زمان‌بندی دوبارهٔ آلارمش.
Future<void> _snooze(Task task) async {
  final updated = await Services.tasks.snooze(task.id);
  if (updated != null) await Services.notifications.scheduleTask(updated);
}

/// باز کردن سندی که کار از آن آمده و رفتن به بلوک همان کار.
Future<void> _openTaskItem(BuildContext context, Task task) async {
  final itemId = task.itemId;
  if (itemId == null) return;
  final item = await Services.items.byId(itemId);
  if (item != null && context.mounted) {
    await openItemEditor(context, item, focusBlockId: task.blockId);
  }
}

/// لمس طولانی روی کار: ویرایش/حذف برای کار مستقل، باز کردن سند برای کار
/// داخل سند، و تعویق برای هر دو.
Future<void> _showTaskActions(BuildContext context, Task task) async {
  HapticFeedback.mediumImpact();
  final standalone = task.itemId == null;
  await showActionSheet(
    context,
    title: task.title,
    subtitle: standalone ? 'کار مستقل' : 'از سند',
    actions: [
      if (standalone)
        SheetAction(
          icon: Icons.edit_outlined,
          label: 'ویرایش',
          onTap: () => showTaskEditor(context, task: task),
        )
      else
        SheetAction(
          icon: Icons.open_in_new,
          label: 'باز کردن سند',
          onTap: () => _openTaskItem(context, task),
        ),
      if (!task.done)
        SheetAction(
          icon: Icons.snooze,
          label: 'تعویق یک ساعت',
          onTap: () => _snooze(task),
        ),
      if (standalone)
        SheetAction(
          icon: Icons.delete_outline,
          label: 'حذف',
          destructive: true,
          onTap: () async {
            await Services.notifications.cancelForTask(task.id);
            await Services.tasks.delete(task.id);
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('کار حذف شد')),
            );
          },
        ),
    ],
  );
}

/// لمس یک کار: ویرایش کار مستقل، یا باز کردن سند برای کار داخل سند.
Future<void> _tapTask(BuildContext context, Task task) async {
  if (task.itemId == null) {
    await showTaskEditor(context, task: task);
  } else {
    await _openTaskItem(context, task);
  }
}

class _OverdueSection extends StatelessWidget {
  const _OverdueSection({required this.future});

  final Future<List<Task>> future;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Task>>(
      future: future,
      builder: (context, snapshot) {
        final tasks = snapshot.data ?? const <Task>[];
        if (tasks.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'عقب‌افتاده',
              icon: Icons.warning_amber_rounded,
              trailing: Text(
                '${tasks.length} کار',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: AppTheme.card(border: const Color(0xFFEBCFC2)),
              child: Column(
                children: [
                  for (final task in tasks)
                    TaskTile(
                      task: task,
                      onToggle: () => _toggleTask(task),
                      onTap: () => _tapTask(context, task),
                      onLongPress: () => _showTaskActions(context, task),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _TodaySection extends StatelessWidget {
  const _TodaySection({required this.future, required this.onAdd});

  final Future<List<Task>> future;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Task>>(
      future: future,
      builder: (context, snapshot) {
        final tasks = snapshot.data ?? const <Task>[];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'تمرکز امروز',
              icon: Icons.task_alt,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${DualDate.persianDigits('${tasks.where((t) => !t.done).length}')} کار',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'افزودن کار',
                    onPressed: onAdd,
                    visualDensity: VisualDensity.compact,
                    iconSize: 22,
                    color: AppTheme.primary,
                    icon: const Icon(Icons.add_circle_outline),
                  ),
                ],
              ),
            ),
            if (tasks.isEmpty)
              const EmptyHint(
                icon: Icons.task_alt,
                text:
                    'کاری برای امروز نیست. از دکمهٔ + کنار همین عنوان، کار تازه بسازید.',
              )
            else
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 20),
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: AppTheme.card(),
                child: Column(
                  children: [
                    for (final task in tasks)
                      TaskTile(
                        task: task,
                        onToggle: () => _toggleTask(task),
                        onTap: () => _tapTask(context, task),
                        onLongPress: () => _showTaskActions(context, task),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// کارهای تیک‌خورده؛ بسته است و با زدن عنوانش باز می‌شود. تیک هر کار را
/// می‌شود از همین‌جا برداشت تا به لیست بازها برگردد.
class _DoneSection extends StatefulWidget {
  const _DoneSection({required this.future});

  final Future<List<Task>> future;

  @override
  State<_DoneSection> createState() => _DoneSectionState();
}

class _DoneSectionState extends State<_DoneSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Task>>(
      future: widget.future,
      builder: (context, snapshot) {
        final tasks = snapshot.data ?? const <Task>[];
        if (tasks.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: AppTheme.primarySoft,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.done_all,
                        size: 13,
                        color: AppTheme.primary,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      'انجام‌شده‌ها',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.ink.withValues(alpha: 0.72),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${DualDate.persianDigits('${tasks.length}')} کار',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 19,
                      color: AppTheme.subtle,
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 20),
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: AppTheme.card(),
                child: Column(
                  children: [
                    for (final task in tasks)
                      TaskTile(
                        task: task,
                        onToggle: () => _toggleTask(task),
                        onTap: () => _tapTask(context, task),
                        onLongPress: () => _showTaskActions(context, task),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _RecentSection extends StatelessWidget {
  const _RecentSection({required this.future});

  final Future<List<Item>> future;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Item>>(
      future: future,
      builder: (context, snapshot) {
        final items = snapshot.data ?? const <Item>[];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(title: 'دسترسی اخیر', icon: Icons.history),
            if (items.isEmpty)
              const EmptyHint(
                icon: Icons.description_outlined,
                text: 'هنوز سندی نساخته‌اید. با دکمهٔ + شروع کنید.',
              )
            else
              SizedBox(
                height: 130,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return ItemCard(
                      item: item,
                      width: 200,
                      onTap: () => openItemEditor(context, item),
                      onLongPress: () {
                        HapticFeedback.mediumImpact();
                        showItemActions(context, item);
                      },
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

}
