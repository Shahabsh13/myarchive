import 'package:flutter/material.dart';

import '../../core/app_events.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/item.dart';
import '../../data/models/task.dart';
import '../widgets/calendar_sheet.dart';
import '../widgets/common.dart';
import '../widgets/dual_date_header.dart';
import '../widgets/task_tile.dart';
import 'item_editor_screen.dart';
import 'search_screen.dart';

/// تب خانه: تاریخ دوگانه، جستجو، سنجاق‌شده‌ها، کارهای امروز و دسترسی اخیر.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ValueListenableBuilder<int>(
        valueListenable: AppEvents.revision,
        builder: (context, _, __) {
          return RefreshIndicator(
            onRefresh: () async => AppEvents.bump(),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(child: _header(context)),
                SliverToBoxAdapter(child: _PinnedSection()),
                SliverToBoxAdapter(child: _OverdueSection()),
                SliverToBoxAdapter(child: _TodaySection()),
                SliverToBoxAdapter(child: _RecentSection()),
                const SliverToBoxAdapter(child: SizedBox(height: 90)),
              ],
            ),
          );
        },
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
  const _PinnedSection();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Item>>(
      future: Services.items.pinned(),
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

class _OverdueSection extends StatelessWidget {
  const _OverdueSection();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Task>>(
      future: Services.tasks.overdue(),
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
                      onSnooze: () => _snooze(task),
                      onTap: task.itemId == null
                          ? null
                          : () async {
                              final item = await Services.items.byId(
                                task.itemId!,
                              );
                              if (item != null && context.mounted) {
                                await openItemEditor(
                                  context,
                                  item,
                                  focusBlockId: task.blockId,
                                );
                              }
                            },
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
  const _TodaySection();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Task>>(
      future: Services.tasks.today(),
      builder: (context, snapshot) {
        final tasks = snapshot.data ?? const <Task>[];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'تمرکز امروز',
              icon: Icons.task_alt,
              trailing: Text(
                '${tasks.where((t) => !t.done).length} کار',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (tasks.isEmpty)
              const EmptyHint(
                icon: Icons.task_alt,
                text: 'کاری برای امروز نیست. از دکمهٔ + یک تسک با ساعت بسازید.',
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
                        onSnooze: () => _snooze(task),
                        onTap: task.itemId == null
                            ? null
                            : () async {
                                final item = await Services.items.byId(
                                  task.itemId!,
                                );
                                if (item != null && context.mounted) {
                                  await openItemEditor(
                                    context,
                                    item,
                                    focusBlockId: task.blockId,
                                  );
                                }
                              },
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
  const _RecentSection();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Item>>(
      future: Services.items.recent(limit: 12),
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
                      onLongPress: () => _showActions(context, item),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _showActions(BuildContext context, Item item) async {
    await showSoftSheet<void>(
      context,
      (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(item.isPinned ? Icons.push_pin : Icons.push_pin_outlined),
              title: Text(item.isPinned ? 'برداشتن سنجاق' : 'سنجاق کردن'),
              onTap: () {
                Navigator.pop(sheetContext);
                Services.items.setPinned(item.id, !item.isPinned);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('انتقال به سطل بازیافت'),
              onTap: () {
                Navigator.pop(sheetContext);
                Services.items.softDelete(item.id);
                showUndoSnackBar(
                  context,
                  'به سطل بازیافت منتقل شد',
                  onUndo: () => Services.items.restore(item.id),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
