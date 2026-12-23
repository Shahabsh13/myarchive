import 'package:sqflite_ffi/sqflite_ffi.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/utils.dart';
import '../db/app_database.dart';
import '../models/project.dart';

class ProjectRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  static const _colors = <int>[
    0xFF5B7FFF,
    0xFF00A884,
    0xFFF2994A,
    0xFFEB5757,
    0xFF9B51E0,
    0xFF2D9CDB,
  ];

  static const _icons = <String>[
    'folder',
    'wallet',
    'briefcase',
    'home',
    'lightbulb',
    'book',
  ];

  /// همهٔ پروژه‌ها به همراه تعداد آیتم و زیرپوشه‌هایشان.
  Future<List<Project>> all() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT p.*,
        (SELECT COUNT(*) FROM items i
          WHERE i.project_id = p.id AND i.deleted_at IS NULL) AS item_count,
        (SELECT COUNT(*) FROM projects c
          WHERE c.parent_id = p.id) AS folder_count,
        (SELECT COUNT(*) FROM files f
          WHERE COALESCE((SELECT i.project_id FROM items i
            WHERE i.id = f.item_id), f.project_id) = p.id) AS file_count
      FROM projects p
      ORDER BY p.sort_order ASC, p.updated_at DESC
    ''');
    return rows.map(Project.fromMap).toList();
  }

  /// پروژه‌های اصلی (بدون والد).
  Future<List<Project>> roots() async {
    final all = await this.all();
    return all.where((project) => project.parentId == null).toList();
  }

  /// زیرپوشه‌های یک پروژه.
  Future<List<Project>> childrenOf(String parentId) async {
    final all = await this.all();
    return all.where((project) => project.parentId == parentId).toList();
  }

  Future<Project?> byId(String id) async {
    final db = await _db;
    final rows = await db.query('projects', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return Project.fromMap(rows.first);
  }

  Future<Project> create(String name, {String? parentId}) async {
    final db = await _db;
    // پوشه فقط یک سطح است: داخل پوشه نمی‌شود پوشهٔ جدید ساخت.
    if (parentId != null) {
      final parent = await byId(parentId);
      if (parent == null || parent.parentId != null) parentId = null;
    }
    final now = DateTime.now();
    final countRows = await db.rawQuery('SELECT COUNT(*) AS c FROM projects');
    final count = (countRows.first['c'] as int?) ?? 0;
    final project = Project(
      id: newId(),
      name: name.trim().isEmpty ? 'پروژهٔ بدون نام' : name.trim(),
      color: _colors[count % _colors.length],
      icon: _icons[count % _icons.length],
      parentId: parentId,
      sortOrder: count,
      createdAt: now,
      updatedAt: now,
    );
    await db.insert('projects', project.toMap());
    AppEvents.bump();
    return project;
  }

  Future<void> rename(String id, String name) async {
    final db = await _db;
    await db.update(
      'projects',
      {'name': name.trim(), 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  Future<void> updateColor(String id, int color) async {
    final db = await _db;
    await db.update('projects', {'color': color}, where: 'id = ?', whereArgs: [id]);
    AppEvents.bump();
  }

  /// جابه‌جایی پروژه به زیر یک والد دیگر، یا به سطح اول با `null`.
  ///
  /// پوشه‌بندی فقط یک سطح است: والد باید پروژهٔ اصلی باشد و پروژه‌ای که
  /// پوشه دارد نباید داخل پروژهٔ دیگری برود.
  Future<bool> moveTo(String id, String? parentId) async {
    if (parentId != null) {
      if (parentId == id) return false;
      final parent = await byId(parentId);
      if (parent == null || parent.parentId != null) return false;
      final children = await childrenOf(id);
      if (children.isNotEmpty) return false;
    }
    final db = await _db;
    await db.update(
      'projects',
      {'parent_id': parentId, 'updated_at': DualDate.toMs(DateTime.now())},
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
    return true;
  }

  /// حذف پروژه. آیتم‌ها حذف نمی‌شوند، فقط بی‌پروژه می‌شوند
  /// (به لطف `ON DELETE SET NULL`). زیرپوشه‌ها به سطح اول می‌آیند.
  Future<void> delete(String id) async {
    final db = await _db;
    // زیرپوشه‌ها به سطح اول می‌آیند تا از دید کاربر ناپدید نشوند.
    await db.update(
      'projects',
      {'parent_id': null},
      where: 'parent_id = ?',
      whereArgs: [id],
    );
    await db.delete('projects', where: 'id = ?', whereArgs: [id]);
    AppEvents.bump();
  }
}
