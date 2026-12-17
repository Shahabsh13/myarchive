import 'package:sqflite_ffi/sqflite_ffi.dart';

import '../../core/text_normalizer.dart';
import '../db/app_database.dart';

/// یک نتیجهٔ جستجو. `kind` برابر `item` یا `file` است.
class SearchHit {
  const SearchHit({
    required this.docId,
    required this.kind,
    required this.title,
    required this.snippet,
  });

  final String docId;
  final String kind;
  final String title;
  final String snippet;

  bool get isFile => kind == 'file';
}

class SearchRepository {
  Future<Database> get _db => AppDatabase.instance.database;

  /// جستجوی پیشوندی روی عنوان و بدنهٔ همهٔ آیتم‌ها و فایل‌ها.
  ///
  /// رتبه‌بندی با bm25 انجام می‌شود (عدد کوچک‌تر = نتیجهٔ مرتبط‌تر).
  /// اگر [kind] برابر `item` یا `file` باشد، فیلتر در خود SQL انجام می‌شود؛
  /// فیلتر کردن بعد از `LIMIT` نتیجه‌های درست را از دست می‌داد.
  Future<List<SearchHit>> search(
    String query, {
    int limit = 40,
    String? kind,
  }) async {
    final match = buildFtsQuery(query);
    if (match.isEmpty) return const [];

    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT doc_id, kind, title,
             snippet(search_index, 3, '⟪', '⟫', '…', 12) AS snip
      FROM search_index
      WHERE search_index MATCH ?${kind == null ? '' : ' AND kind = ?'}
      ORDER BY bm25(search_index)
      LIMIT ?
      ''',
      [match, if (kind != null) kind, limit],
    );

    return rows.map((row) {
      return SearchHit(
        docId: row['doc_id'] as String,
        kind: (row['kind'] as String?) ?? 'item',
        title: (row['title'] as String?) ?? '',
        snippet: ((row['snip'] as String?) ?? '').trim(),
      );
    }).toList();
  }

  /// بازسازی کامل ایندکس؛ بعد از بازیابی بکاپ صدا زده می‌شود.
  Future<void> rebuildAll() async {
    final db = await _db;
    await db.delete('search_index');

    final items = await db.query('items', where: 'deleted_at IS NULL');
    for (final row in items) {
      await _indexItem(db, row['id'] as String);
    }

    final files = await db.query('files');
    for (final row in files) {
      await _indexFile(db, row);
    }

    await optimize();
  }

  /// فشرده‌سازی ایندکس FTS5؛ بعد از بازسازی یا ورود انبوه فایل صدا زده می‌شود.
  Future<void> optimize() async {
    final db = await _db;
    await db.execute("INSERT INTO search_index(search_index) VALUES('optimize')");
  }

  Future<void> _indexItem(DatabaseExecutor db, String itemId) async {
    final itemRows = await db.query(
      'items',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [itemId],
      limit: 1,
    );
    if (itemRows.isEmpty) return;
    final item = itemRows.first;

    final buffer = StringBuffer();

    final blocks = await db.query(
      'blocks',
      where: 'item_id = ?',
      whereArgs: [itemId],
    );
    for (final row in blocks) {
      final text = (row['text'] as String?) ?? '';
      if (text.trim().isNotEmpty) buffer.writeln(text);
      final data = (row['data'] as String?) ?? '';
      if (data.contains('"name"')) {
        final name = RegExp(r'"name"\s*:\s*"([^"]*)"').firstMatch(data);
        if (name != null) buffer.writeln(name.group(1));
      }
    }

    final tasks = await db.query(
      'tasks',
      where: 'item_id = ?',
      whereArgs: [itemId],
    );
    for (final row in tasks) {
      buffer.writeln(row['title'] as String? ?? '');
    }

    // متن فایل‌های پیوست فقط در ایندکس خود فایل می‌آید، نه یادداشت.
    await db.insert('search_index', {
      'doc_id': itemId,
      'kind': 'item',
      'title': indexableText((item['title'] as String?) ?? ''),
      'body': indexableText(buffer.toString()),
    });
  }

  Future<void> _indexFile(DatabaseExecutor db, Map<String, Object?> row) {
    return db.insert('search_index', {
      'doc_id': row['id'] as String,
      'kind': 'file',
      'title': indexableText(
        (row['original_name'] as String?) ?? '',
      ),
      'body': indexableText((row['extracted_text'] as String?) ?? ''),
    });
  }

  /// همگام‌سازی ایندکس یک فایل (بعد از استخراج متن).
  Future<void> indexFile(String fileId) async {
    final db = await _db;
    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [fileId]);
    final rows = await db.query('files', where: 'id = ?', whereArgs: [fileId], limit: 1);
    if (rows.isEmpty) return;
    await _indexFile(db, rows.first);
  }

  Future<void> indexItem(String itemId) async {
    final db = await _db;
    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [itemId]);
    await _indexItem(db, itemId);
  }
}
