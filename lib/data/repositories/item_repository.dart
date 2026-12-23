import 'package:sqflite_ffi/sqflite_ffi.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/text_normalizer.dart';
import '../../core/utils.dart';
import '../../services/file_store_service.dart';
import '../db/app_database.dart';
import '../models/block.dart';
import '../models/item.dart';
import '../models/task.dart';

/// وضعیت تیک تسک‌های یک سند، بر اساس شناسهٔ بلوک.
Future<Map<String, bool>> _taskDoneByBlock(
  DatabaseExecutor db,
  String itemId,
) async {
  final rows = await db.query(
    'tasks',
    columns: ['block_id', 'done'],
    where: 'item_id = ? AND block_id IS NOT NULL',
    whereArgs: [itemId],
  );
  return <String, bool>{
    for (final row in rows)
      row['block_id'] as String: (row['done'] as int? ?? 0) == 1,
  };
}

/// پیش‌نمایش سند (متن کارت بیرونی) را از روی بلوک‌ها و وضعیت تیک تسک‌ها
/// دوباره می‌سازد.
Future<void> refreshItemPreview(DatabaseExecutor db, String itemId) async {
  final rows = await db.query(
    'blocks',
    where: 'item_id = ?',
    whereArgs: [itemId],
    orderBy: 'position ASC',
  );
  if (rows.isEmpty) return;
  final blocks = rows.map(Block.fromMap).toList();
  final doneByBlock = await _taskDoneByBlock(db, itemId);
  final preview = ItemRepository()._buildPreview(blocks, doneByBlock);
  await db.update(
    'items',
    {'preview': preview},
    where: 'id = ?',
    whereArgs: [itemId],
  );
}

/// هستهٔ منطق آیتم‌ها: ساخت، ذخیره، سنجاق، سطل بازیافت و همگام‌سازی ایندکس.
class ItemRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  Future<Item> create({
    ItemType type = ItemType.note,
    String title = '',
    String? projectId,
  }) async {
    final db = await _db;
    final now = DateTime.now();
    final item = Item(
      id: newId(),
      type: type,
      title: title,
      preview: '',
      projectId: projectId,
      createdAt: now,
      updatedAt: now,
    );

    await db.transaction((txn) async {
      await txn.insert('items', item.toMap());
      final firstBlock = Block(
        id: newId(),
        itemId: item.id,
        kind: BlockKind.text,
        position: 0,
        createdAt: now,
        updatedAt: now,
      );
      await txn.insert('blocks', firstBlock.toMap());
    });

    AppEvents.bump();
    return item;
  }

  Future<Item?> byId(String id) async {
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Item.fromMap(rows.first);
  }

  Future<List<Block>> blocksOf(String itemId) async {
    final db = await _db;
    final rows = await db.query(
      'blocks',
      where: 'item_id = ?',
      whereArgs: [itemId],
      orderBy: 'position ASC',
    );
    return rows.map(Block.fromMap).toList();
  }

  /// همهٔ لینک‌های درون سندهای حذف‌نشده به‌ترتیب تازه‌ترین؛ برای تب «لینک»
  /// کتابخانه.
  Future<List<({Block block, String itemTitle})>> allLinks() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT b.*, i.title AS owner_title
      FROM blocks b
      JOIN items i ON i.id = b.item_id
      WHERE b.kind = 'link' AND i.deleted_at IS NULL
      ORDER BY b.created_at DESC
    ''');
    return [
      for (final row in rows)
        (
          block: Block.fromMap(row),
          itemTitle: (row['owner_title'] as String?) ?? '',
        ),
    ];
  }

  /// ذخیرهٔ اتمیک سند: بلوک‌ها، تسک‌های درون‌متنی و ایندکس جستجو.
  ///
  /// هر بلوک تسک که تازه ساخته شده باشد، یک رکورد در `tasks` می‌سازد و
  /// شناسهٔ آن را در `data` بلوک برمی‌گرداند. بلوک‌های حذف‌شده، تسک‌هایشان را
  /// هم پاک می‌کنند تا هیچ تسک یتیمی در داشبورد نماند.
  Future<Item> save({required Item item, required List<Block> blocks}) async {
    final db = await AppDatabase.instance.database;
    final now = DateTime.now();

    final incoming = <Block>[];
    for (var i = 0; i < blocks.length; i++) {
      incoming.add(blocks[i].copyWith(position: i, updatedAt: now));
    }
    var saved = item.copyWith(updatedAt: now);

    await db.transaction((txn) async {
      await _syncBlocks(txn, item.id, incoming);
      // تیک خط‌های تسک در جدول tasks است، نه در بلوک؛ پس پیش‌نمایش از روی
      // تسک‌ها ساخته می‌شود تا تیک در کارت بیرونی هم دیده شود.
      final doneByBlock = await _taskDoneByBlock(txn, item.id);
      saved = saved.copyWith(preview: _buildPreview(incoming, doneByBlock));
      await txn.update(
        'items',
        saved.toMap(),
        where: 'id = ?',
        whereArgs: [item.id],
      );
      await _reindex(txn, item.id);
    });

    AppEvents.bump();
    return saved;
  }

  Future<void> _syncBlocks(
    Transaction txn,
    String itemId,
    List<Block> blocks,
  ) async {
    final existingRows = await txn.query(
      'blocks',
      columns: ['id'],
      where: 'item_id = ?',
      whereArgs: [itemId],
    );
    final existing = existingRows.map((r) => r['id'] as String).toSet();
    final incomingIds = blocks.map((b) => b.id).toSet();

    for (final removed in existing.difference(incomingIds)) {
      await txn.delete('tasks', where: 'block_id = ?', whereArgs: [removed]);
      await txn.delete('blocks', where: 'id = ?', whereArgs: [removed]);
    }

    for (final block in blocks) {
      var value = block;
      if (value.kind == BlockKind.task) {
        value = await _syncTask(txn, value);
      }
      await txn.insert(
        'blocks',
        value.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // تسک‌های همین سند که بلوکشان دیگر وجود ندارد.
    final taskBlockIds = blocks
        .where((b) => b.kind == BlockKind.task)
        .map((b) => b.id)
        .toList();
    if (taskBlockIds.isEmpty) {
      await txn.delete(
        'tasks',
        where: 'item_id = ? AND block_id IS NOT NULL',
        whereArgs: [itemId],
      );
    } else {
      final placeholders = List.filled(taskBlockIds.length, '?').join(',');
      await txn.delete(
        'tasks',
        where: 'item_id = ? AND block_id IS NOT NULL AND block_id NOT IN ($placeholders)',
        whereArgs: [itemId, ...taskBlockIds],
      );
    }
  }

  Future<Block> _syncTask(Transaction txn, Block block) async {
    final title = block.text.trim();
    if (title.isEmpty) {
      // بلوک تسک خالی تبدیل به تسک نمی‌شود.
      return block;
    }

    final now = DateTime.now();
    final data = Map<String, dynamic>.from(block.data);
    final dueAt = DualDate.fromMs(data['dueAt'] as int?);
    final remindAt = DualDate.fromMs(data['remindAt'] as int?);
    final priority = (data['priority'] as int?) ?? 0;
    final repeatRule = (data['repeat'] as String?) ?? '';
    final taskId = data['taskId'] as String?;

    if (taskId == null) {
      final task = Task(
        id: newId(),
        title: title,
        itemId: block.itemId,
        blockId: block.id,
        dueAt: dueAt,
        remindAt: remindAt,
        priority: priority,
        repeatRule: repeatRule,
        createdAt: now,
        updatedAt: now,
      );
      await txn.insert('tasks', task.toMap());
      data['taskId'] = task.id;
      return block.copyWith(data: data);
    }

    await txn.update(
      'tasks',
      <String, Object?>{
        'title': title,
        'item_id': block.itemId,
        'block_id': block.id,
        'due_at': dueAt == null ? null : DualDate.toMs(dueAt),
        'remind_at': remindAt == null ? null : DualDate.toMs(remindAt),
        'priority': priority,
        'repeat_rule': repeatRule,
        'updated_at': DualDate.toMs(now),
      },
      where: 'id = ?',
      whereArgs: [taskId],
    );
    return block;
  }

  String _buildPreview(
    List<Block> blocks,
    Map<String, bool> doneByBlock,
  ) {
    final buffer = StringBuffer();
    for (final block in blocks) {
      String piece = '';
      switch (block.kind) {
        case BlockKind.text:
          piece = block.text;
          break;
        case BlockKind.task:
          final done = doneByBlock[block.id] ?? (block.data['done'] == true);
          piece = '${done ? '✓' : '◦'} ${block.text}';
          break;
        case BlockKind.file:
          final label = ((block.data['label'] as String?) ?? '').trim();
          final name = ((block.data['name'] as String?) ?? '').trim();
          piece = '📎 ${label.isNotEmpty ? label : (name.isNotEmpty ? name : 'پیوست')}';
          break;
        case BlockKind.voice:
          piece = '🎙 یادداشت صوتی';
          break;
        case BlockKind.sheet:
          piece = '▦ جدول';
          break;
        case BlockKind.sketch:
          piece = '✏️ طرح';
          break;
        case BlockKind.link:
          piece =
              '🔗 ${readableUrl((block.data['url'] as String?) ?? block.text)}';
          break;
      }
      if (piece.trim().isEmpty) continue;
      buffer.write('$piece ');
      if (buffer.length > 160) break;
    }
    final text = buffer.toString().trim();
    return text.length > 160 ? '${text.substring(0, 160)}…' : text;
  }

  Future<void> _reindex(DatabaseExecutor txn, String itemId) async {
    await txn.delete('search_index', where: 'doc_id = ?', whereArgs: [itemId]);

    final itemRows = await txn.query(
      'items',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [itemId],
      limit: 1,
    );
    if (itemRows.isEmpty) return;
    final item = Item.fromMap(itemRows.first);

    final buffer = StringBuffer();
    final blocks = await txn.query(
      'blocks',
      where: 'item_id = ?',
      whereArgs: [itemId],
    );
    for (final row in blocks) {
      final block = Block.fromMap(row);
      buffer.writeln(block.text);
      final name = block.data['name'];
      if (name is String) buffer.writeln(name);
      final label = block.data['label'];
      if (label is String) buffer.writeln(label);
      if (block.kind == BlockKind.sheet) {
        final rows = block.data['rows'];
        if (rows is List) {
          for (final r in rows) {
            if (r is List) {
              for (final cell in r) {
                buffer.writeln('${cell ?? ''}');
              }
            }
          }
        }
      }
    }

    final tasks = await txn.query(
      'tasks',
      where: 'item_id = ?',
      whereArgs: [itemId],
    );
    for (final row in tasks) {
      buffer.writeln((row['title'] as String?) ?? '');
    }

    // متن فایل‌های پیوست در ایندکس خود فایل می‌ماند؛ اگر این‌جا هم اضافه شود،
    // هر کلمه‌ای که در فایل باشد یادداشتِ صاحب فایل را هم پیدا می‌کند.
    await txn.insert('search_index', {
      'doc_id': itemId,
      'kind': 'item',
      'title': indexableText(item.title),
      'body': indexableText(buffer.toString()),
    });
  }

  Future<void> setPinned(String id, bool pinned) async {
    final db = await _db;
    await db.update(
      'items',
      {'is_pinned': pinned ? 1 : 0, 'updated_at': DualDate.toMs(DateTime.now())},
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  Future<void> rename(String id, String title) async {
    final db = await _db;
    await db.transaction((txn) async {
      await txn.update(
        'items',
        {'title': title, 'updated_at': DualDate.toMs(DateTime.now())},
        where: 'id = ?',
        whereArgs: [id],
      );
      await _reindex(txn, id);
    });
    AppEvents.bump();
  }

  Future<void> moveToProject(String id, String? projectId) async {
    final db = await _db;
    await db.update(
      'items',
      {
        'project_id': projectId,
        'updated_at': DualDate.toMs(DateTime.now()),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  /// سطل بازیافت: فقط علامت‌گذاری، نه حذف فایل‌ها.
  Future<void> softDelete(String id) async {
    final db = await _db;
    await db.update(
      'items',
      {'deleted_at': DualDate.toMs(DateTime.now())},
      where: 'id = ?',
      whereArgs: [id],
    );
    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [id]);
    AppEvents.bump();
  }

  Future<void> restore(String id) async {
    final db = await _db;
    await db.update(
      'items',
      {'deleted_at': null},
      where: 'id = ?',
      whereArgs: [id],
    );
    AppEvents.bump();
  }

  Future<List<Item>> pinned() async {
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'is_pinned = 1 AND deleted_at IS NULL',
      orderBy: 'updated_at DESC',
    );
    return rows.map(Item.fromMap).toList();
  }

  Future<List<Item>> recent({int limit = 12}) async {
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'deleted_at IS NULL',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(Item.fromMap).toList();
  }

  Future<List<Item>> withoutProject() async {
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'project_id IS NULL AND deleted_at IS NULL',
      orderBy: 'is_pinned DESC, updated_at DESC',
      limit: 30,
    );
    return rows.map(Item.fromMap).toList();
  }

  /// حذف دائمی یک آیتم از سطل بازیافت، همراه با فایل‌هایش.
  Future<void> deleteForever(String id) async {
    final db = await _db;
    final files = await db.query('files', where: 'item_id = ?', whereArgs: [id]);
    for (final file in files) {
      await db.delete('search_index', where: 'doc_id = ?', whereArgs: [file['id']]);
      await FileStoreService().delete((file['stored_path'] as String?) ?? '');
    }
    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [id]);
    await db.delete('items', where: 'id = ?', whereArgs: [id]);
    AppEvents.bump();
  }

  Future<List<Item>> byProject(String projectId) async {
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'project_id = ? AND deleted_at IS NULL',
      whereArgs: [projectId],
      orderBy: 'is_pinned DESC, updated_at DESC',
    );
    return rows.map(Item.fromMap).toList();
  }

  Future<List<Item>> searchByTitle(String query, {int limit = 10}) async {
    final needle = normalizeFa(query);
    if (needle.isEmpty) return const [];
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'deleted_at IS NULL AND title LIKE ?',
      whereArgs: ['%${query.trim()}%'],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(Item.fromMap).toList();
  }

  Future<List<Item>> trash() async {
    final db = await _db;
    final rows = await db.query(
      'items',
      where: 'deleted_at IS NOT NULL',
      orderBy: 'deleted_at DESC',
    );
    return rows.map(Item.fromMap).toList();
  }

  /// پاک‌سازی دائمی آیتم‌های قدیمی‌تر از ۳۰ روز. فایل‌های فیزیکی هم پاک می‌شوند.
  Future<int> purgeExpiredTrash({
    Duration retention = const Duration(days: 30),
  }) async {
    final db = await _db;
    final cutoff = DualDate.toMs(DateTime.now().subtract(retention));
    final rows = await db.query(
      'items',
      where: 'deleted_at IS NOT NULL AND deleted_at < ?',
      whereArgs: [cutoff],
    );

    for (final row in rows) {
      final id = row['id'] as String;
      final files = await db.query('files', where: 'item_id = ?', whereArgs: [id]);
      for (final file in files) {
        await db.delete('search_index', where: 'doc_id = ?', whereArgs: [file['id']]);
      }
      await db.delete('search_index', where: 'doc_id = ?', whereArgs: [id]);
      await db.delete('items', where: 'id = ?', whereArgs: [id]);
    }

    if (rows.isNotEmpty) AppEvents.bump();
    return rows.length;
  }
}
