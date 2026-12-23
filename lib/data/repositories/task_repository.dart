import 'package:sqflite_ffi/sqflite_ffi.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/text_normalizer.dart';
import '../../core/repeat.dart';
import '../../core/utils.dart';
import '../db/app_database.dart';
import '../models/task.dart';
import 'item_repository.dart';

/// تنها نقطهٔ نوشتن روی تسک‌ها.
class TaskRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  /// کارهای امروز: کارهای باز که سررسیدشان تا پایان امروز است، به‌همراه
  /// کارهای عقب‌افتاده و کارهای بدون سررسید (مثل خط تسک در سند).
  Future<List<Task>> today() async {
    final db = await _db;
    final end = DualDate.toMs(DualDate.endOfDay(DateTime.now()));
    final rows = await db.query(
      'tasks',
      where: 'done = 0 AND (due_at IS NULL OR due_at <= ?)',
      whereArgs: [end],
      orderBy: 'due_at IS NULL, due_at ASC',
    );
    return rows.map(Task.fromMap).toList();
  }

  Future<List<Task>> onDay(DateTime day) async {
    final db = await _db;
    final rows = await db.query(
      'tasks',
      where: 'due_at >= ? AND due_at <= ?',
      whereArgs: [
        DualDate.toMs(DualDate.startOfDay(day)),
        DualDate.toMs(DualDate.endOfDay(day)),
      ],
      orderBy: 'done ASC, due_at ASC',
    );
    return rows.map(Task.fromMap).toList();
  }

  Future<List<Task>> openTasks({int limit = 100}) async {
    final db = await _db;
    final rows = await db.query(
      'tasks',
      where: 'done = 0',
      orderBy: 'due_at IS NULL, due_at ASC',
      limit: limit,
    );
    return rows.map(Task.fromMap).toList();
  }

  Future<List<Task>> byItem(String itemId) async {
    final db = await _db;
    final rows = await db.query(
      'tasks',
      where: 'item_id = ?',
      whereArgs: [itemId],
    );
    return rows.map(Task.fromMap).toList();
  }

  /// کارهای انجام‌شده، تازه‌ترین اول.
  Future<List<Task>> done({int limit = 50}) async {
    final db = await _db;
    final rows = await db.query(
      'tasks',
      where: 'done = 1',
      orderBy: 'COALESCE(completed_at, updated_at) DESC',
      limit: limit,
    );
    return rows.map(Task.fromMap).toList();
  }

  /// کارهایی که عنوانشان دقیقاً (کلمه به کلمه) با [title] یکی است.
  ///
  /// برای تشخیص کار تکراری هنگام نوشتن عنوان استفاده می‌شود.
  Future<List<Task>> byExactTitle(String title, {String? excludeId}) async {
    final key = normalizeFa(title);
    if (key.isEmpty) return const <Task>[];
    final db = await _db;
    final rows = await db.query('tasks', orderBy: 'done ASC, updated_at DESC');
    return rows
        .map(Task.fromMap)
        .where((t) => t.id != excludeId && normalizeFa(t.title) == key)
        .toList();
  }

  Future<Task?> byId(String id) async {
    final db = await _db;
    final rows = await db.query('tasks', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return Task.fromMap(rows.first);
  }

  Future<Task> create({
    required String title,
    String? itemId,
    String? blockId,
    DateTime? dueAt,
    DateTime? remindAt,
    int priority = 0,
    String repeatRule = '',
  }) async {
    final db = await _db;
    final now = DateTime.now();
    final task = Task(
      id: newId(),
      title: title.trim(),
      itemId: itemId,
      blockId: blockId,
      dueAt: dueAt,
      remindAt: remindAt,
      priority: priority,
      repeatRule: repeatRule,
      createdAt: now,
      updatedAt: now,
    );
    await db.insert('tasks', task.toMap());
    AppEvents.bump();
    return task;
  }

  /// تیک زدن یا برداشتن تیک.
  ///
  /// اگر کار تکرارشونده باشد، به‌جای «انجام‌شده» به سررسید بعدی منتقل می‌شود
  /// و باز می‌ماند. در آن حالت رکورد تازه برگردانده می‌شود تا آلارم دوباره
  /// زمان‌بندی شود؛ در بقیهٔ حالت‌ها `null` برمی‌گردد.
  Future<Task?> toggle(String id) async {
    final db = await _db;
    final task = await byId(id);
    if (task == null) return null;
    final now = DateTime.now();

    if (!task.done && task.repeats && task.dueAt != null) {
      final next = RepeatRule.next(task.dueAt!, task.repeatRule);
      final shift = next.difference(task.dueAt!);
      final remindAt = task.remindAt?.add(shift);
      await db.update(
        'tasks',
        <String, Object?>{
          'due_at': DualDate.toMs(next),
          'remind_at': remindAt == null ? null : DualDate.toMs(remindAt),
          'completed_at': DualDate.toMs(now),
          'updated_at': DualDate.toMs(now),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      AppEvents.bump();
      return byId(id);
    }

    final done = !task.done;
    await db.update(
      'tasks',
      {
        'done': done ? 1 : 0,
        'completed_at': done ? DualDate.toMs(now) : null,
        'updated_at': DualDate.toMs(now),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    // تیک در پیش‌نمایش کارت سند هم باید دیده شود.
    if (task.itemId != null) {
      await refreshItemPreview(db, task.itemId!);
    }
    AppEvents.bump();
    return null;
  }

  /// تعیین قاعدهٔ تکرار برای یک کار.
  Future<void> setRepeat(String id, String rule) async {
    final db = await _db;
    await db.update(
      'tasks',
      {
        'repeat_rule': rule,
        'updated_at': DualDate.toMs(DateTime.now()),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  Future<void> rename(String id, String title) async {
    final db = await _db;
    await db.update(
      'tasks',
      {'title': title.trim(), 'updated_at': DualDate.toMs(DateTime.now())},
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  Future<void> reschedule(String id, DateTime? dueAt, {DateTime? remindAt}) async {
    final db = await _db;
    await db.update(
      'tasks',
      {
        'due_at': dueAt == null ? null : DualDate.toMs(dueAt),
        'remind_at': remindAt == null ? null : DualDate.toMs(remindAt),
        'updated_at': DualDate.toMs(DateTime.now()),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  Future<void> delete(String id) async {
    final db = await _db;
    await db.delete('tasks', where: 'id = ?', whereArgs: [id]);
    AppEvents.bump();
  }

  /// تکمیل تسک‌هایی که عنوانشان با عبارت داده‌شده هم‌خوانی دارد (دستیار).
  Future<List<Task>> findOpenByTitle(String query) async {
    final db = await _db;
    final rows = await db.query(
      'tasks',
      where: 'done = 0 AND title LIKE ?',
      whereArgs: ['%${query.trim()}%'],
      orderBy: 'due_at IS NULL, due_at ASC',
      limit: 20,
    );
    return rows.map(Task.fromMap).toList();
  }

  /// کارهای عقب‌افتاده: سررسیدشان پیش از شروع امروز است و انجام نشده‌اند.
  /// کارهای امروز در [today] می‌آیند و اینجا تکرار نمی‌شوند.
  Future<List<Task>> overdue() async {
    final db = await _db;
    final start = DualDate.toMs(DualDate.startOfDay(DateTime.now()));
    final rows = await db.query(
      'tasks',
      where: 'done = 0 AND due_at IS NOT NULL AND due_at < ?',
      whereArgs: [start],
      orderBy: 'due_at ASC',
      limit: 50,
    );
    return rows.map(Task.fromMap).toList();
  }

  /// عقب انداختن کار به [by] بعد از همین لحظه و برگرداندن رکورد تازه.
  Future<Task?> snooze(String id, {Duration by = const Duration(hours: 1)}) async {
    final db = await _db;
    final when = DateTime.now().add(by);
    final ms = DualDate.toMs(when);
    await db.update(
      'tasks',
      {'due_at': ms, 'remind_at': ms, 'updated_at': ms},
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
    return byId(id);
  }

  Future<int> overdueCount() async {
    final db = await _db;
    final now = DualDate.toMs(DateTime.now());
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM tasks WHERE done = 0 AND due_at IS NOT NULL AND due_at < ?',
      [now],
    );
    return (rows.first['c'] as int?) ?? 0;
  }
}
