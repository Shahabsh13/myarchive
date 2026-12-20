import 'package:sqflite_ffi/sqflite_ffi.dart';

import '../../core/app_events.dart';
import '../../core/text_normalizer.dart';
import '../../core/utils.dart';
import '../../services/file_store_service.dart';
import '../../services/text_extraction_service.dart';
import '../db/app_database.dart';
import '../models/file_record.dart';

/// نتیجهٔ افزودن فایل: رکورد ذخیره‌شده و اینکه نسخهٔ تکراری بوده یا نه.
class FileAddResult {
  const FileAddResult({required this.file, required this.duplicate});

  final FileRecord file;
  final bool duplicate;
}

/// کتابخانهٔ فایل‌ها: کپی امن، استخراج متن و فهرست‌کردن.
class FileRepository {
  final FileStoreService _store = FileStoreService();
  final TextExtractionService _extraction = TextExtractionService();

  Future<Database> get _db => AppDatabase.instance.database;

  Future<List<FileRecord>> all() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT f.*, i.title AS owner_title,
        COALESCE(i.project_id, f.project_id) AS effective_project_id,
        p.name AS project_name, p.color AS project_color,
        (SELECT COUNT(*) FROM files f2
          WHERE f2.content_hash = f.content_hash
            AND f2.content_hash <> ''
            AND f2.id <> f.id) AS dup_count
      FROM files f
      LEFT JOIN items i ON i.id = f.item_id
      LEFT JOIN projects p ON p.id = COALESCE(i.project_id, f.project_id)
      ORDER BY f.created_at DESC
    ''');
    return rows.map(FileRecord.fromMap).toList();
  }

  /// پسوندهای هر گروه برای فیلتر در خود SQL.
  static const _groupExts = <String, List<String>>{
    'pdf': ['pdf'],
    'excel': ['xls', 'xlsx', 'xlsm', 'csv'],
    'word': ['doc', 'docx'],
    'image': ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic'],
  };

  static List<String> get _knownExts =>
      _groupExts.values.expand((exts) => exts).toList();

  /// یک صفحه از فایل‌ها برای بارگذاری تدریجی کتابخانه.
  ///
  /// فیلتر گروه در SQL اعمال می‌شود؛ اگر در Dart بعد از صفحه‌بندی فیلتر
  /// می‌شد، نتیجه‌های صفحه‌های بعد از دست می‌رفتند.
  Future<List<FileRecord>> page({
    int limit = 40,
    int offset = 0,
    String group = 'all',
    String? projectId,
  }) async {
    final db = await _db;

    final conditions = <String>[];
    final args = <Object>[];

    final exts = _groupExts[group];
    if (exts != null) {
      conditions.add(
        'LOWER(f.ext) IN (${List.filled(exts.length, '?').join(',')})',
      );
      args.addAll(exts);
    } else if (group == 'other') {
      final known = _knownExts;
      conditions.add(
        'LOWER(f.ext) NOT IN (${List.filled(known.length, '?').join(',')})',
      );
      args.addAll(known);
    }

    // `projectId == null` یعنی همه؛ رشتهٔ خالی یعنی فایل‌های بدون دسته.
    if (projectId != null) {
      if (projectId.isEmpty) {
        conditions.add('COALESCE(i.project_id, f.project_id) IS NULL');
      } else {
        conditions.add('COALESCE(i.project_id, f.project_id) = ?');
        args.add(projectId);
      }
    }

    final condition = conditions.isEmpty
        ? ''
        : 'WHERE ${conditions.join(' AND ')}';

    final rows = await db.rawQuery('''
      SELECT f.*, i.title AS owner_title,
        COALESCE(i.project_id, f.project_id) AS effective_project_id,
        p.name AS project_name, p.color AS project_color,
        (SELECT COUNT(*) FROM files f2
          WHERE f2.content_hash = f.content_hash
            AND f2.content_hash <> ''
            AND f2.id <> f.id) AS dup_count
      FROM files f
      LEFT JOIN items i ON i.id = f.item_id
      LEFT JOIN projects p ON p.id = COALESCE(i.project_id, f.project_id)
      $condition
      ORDER BY f.created_at DESC
      LIMIT ? OFFSET ?
    ''', [...args, limit, offset]);
    return rows.map(FileRecord.fromMap).toList();
  }

  /// فایل‌های یک پروژه (دسته): فایل‌های مستقیم آن پروژه و فایل‌های داخل
  /// سندهای همان پروژه.
  Future<List<FileRecord>> byProject(String projectId, {int limit = 100}) async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT f.*, i.title AS owner_title,
        COALESCE(i.project_id, f.project_id) AS effective_project_id,
        p.name AS project_name, p.color AS project_color,
        (SELECT COUNT(*) FROM files f2
          WHERE f2.content_hash = f.content_hash
            AND f2.content_hash <> ''
            AND f2.id <> f.id) AS dup_count
      FROM files f
      LEFT JOIN items i ON i.id = f.item_id
      LEFT JOIN projects p ON p.id = COALESCE(i.project_id, f.project_id)
      WHERE COALESCE(i.project_id, f.project_id) = ?
      ORDER BY f.created_at DESC
      LIMIT ?
    ''', [projectId, limit]);
    return rows.map(FileRecord.fromMap).toList();
  }

  /// قرار دادن یک فایل در یک دسته (پروژه). `null` یعنی برداشتن دسته.
  ///
  /// فایلی که داخل سندِ پروژه‌دار است دسته‌اش را از سند می‌گیرد و اینجا
  /// تغییری نمی‌کند؛ برای همین تعداد فایل‌های ردشده برمی‌گردد.
  Future<int> setProjectMany(Iterable<String> ids, String? projectId) async {
    final db = await _db;
    var skipped = 0;
    var changed = false;
    for (final id in ids) {
      final owner = await db.rawQuery('''
        SELECT i.project_id AS project_id
        FROM files f
        LEFT JOIN items i ON i.id = f.item_id
        WHERE f.id = ?
        LIMIT 1
      ''', [id]);
      if (owner.isEmpty) continue;
      final ownerProject = owner.first['project_id'] as String?;
      if (ownerProject != null) {
        skipped++;
        continue;
      }
      await db.update(
        'files',
        {'project_id': projectId},
        where: 'id = ?',
        whereArgs: [id],
      );
      changed = true;
    }
    if (changed) AppEvents.bump();
    return skipped;
  }

  Future<int> setProject(String id, String? projectId) =>
      setProjectMany([id], projectId);

  Future<FileRecord?> byId(String id) async {
    final db = await _db;
    final rows = await db.query('files', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return FileRecord.fromMap(rows.first);
  }

  Future<List<FileRecord>> forItem(String itemId) async {
    final db = await _db;
    final rows = await db.query(
      'files',
      where: 'item_id = ?',
      whereArgs: [itemId],
      orderBy: 'created_at DESC',
    );
    return rows.map(FileRecord.fromMap).toList();
  }

  /// فایل را به حافظهٔ اپ کپی می‌کند، متنش را استخراج می‌کند و ایندکس می‌گذارد.
  ///
  /// اگر فایلی با همان اثر انگشت SHA-256 قبلاً وارد شده باشد، نسخهٔ جدید کپی
  /// نمی‌شود و همان فایل فیزیکی دوباره استفاده می‌شود.
  Future<FileAddResult> addFile({
    required String sourcePath,
    required String originalName,
    String? itemId,
    String? projectId,
  }) async {
    final db = await _db;
    final sourceExt = extOf(originalName);
    final hash = await _store.hashOf(sourcePath);

    final matches = hash.isEmpty
        ? const <Map<String, Object?>>[]
        : await db.query(
            'files',
            where: 'content_hash = ?',
            whereArgs: [hash],
            orderBy: 'created_at ASC',
            limit: 1,
          );
    final duplicate = matches.isNotEmpty;

    String storedPath;
    int size;
    String text;
    var displayName = originalName;

    if (duplicate) {
      // همان نسخهٔ قبلی دوباره استفاده می‌شود؛ کپی دوم لازم نیست.
      final existing = FileRecord.fromMap(matches.first);
      storedPath = existing.storedPath;
      size = existing.size;
      text = existing.extractedText;
      displayName = existing.originalName;
    } else {
      // تصویرها در صورت امکان به WebP تبدیل می‌شوند تا فضا کم شود.
      final converted = await _store.importAsWebp(
        sourcePath: sourcePath,
        originalName: originalName,
      );
      if (converted != null) {
        storedPath = converted.storedPath;
        size = converted.size;
        displayName = converted.name;
        text = '';
      } else {
        storedPath = await _store.importFile(sourcePath);
        final absolute = await _store.absolute(storedPath);
        size = await absolute.length();
        text = await _extraction.extract(absolute.path, sourceExt);
      }
    }

    final record = FileRecord(
      id: newId(),
      itemId: itemId,
      projectId: projectId,
      originalName: displayName,
      storedPath: storedPath,
      ext: extOf(displayName),
      size: size,
      extractedText: text,
      contentHash: hash,
      createdAt: DateTime.now(),
    );

    await db.insert('files', record.toMap());
    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [record.id]);
    await db.insert('search_index', {
      'doc_id': record.id,
      'kind': 'file',
      'title': indexableText(displayName),
      'body': indexableText(text),
    });

    AppEvents.bump();
    return FileAddResult(file: record, duplicate: duplicate);
  }

  /// جایگزینی محتوای یک فایل با نسخهٔ جدیدش (مثلاً بعد از ویرایش در Word).
  ///
  /// رکورد و شناسهٔ فایل همان می‌ماند تا بلوک‌های سند به نسخهٔ تازه اشاره کنند.
  Future<FileRecord> replaceContent({
    required String fileId,
    required String sourcePath,
    String? originalName,
  }) async {
    final db = await _db;
    final current = await byId(fileId);
    if (current == null) throw StateError('فایل پیدا نشد');

    final name = originalName ?? current.originalName;
    final sourceExt = extOf(name);
    final hash = await _store.hashOf(sourcePath);

    final matches = hash.isEmpty
        ? const <Map<String, Object?>>[]
        : await db.query(
            'files',
            where: 'content_hash = ? AND id <> ?',
            whereArgs: [hash, fileId],
            orderBy: 'created_at ASC',
            limit: 1,
          );

    String storedPath;
    int size;
    String text;
    var displayName = name;

    if (matches.isNotEmpty) {
      final existing = FileRecord.fromMap(matches.first);
      storedPath = existing.storedPath;
      size = existing.size;
      text = existing.extractedText;
      displayName = existing.originalName;
    } else {
      final converted = await _store.importAsWebp(
        sourcePath: sourcePath,
        originalName: name,
      );
      if (converted != null) {
        storedPath = converted.storedPath;
        size = converted.size;
        displayName = converted.name;
        text = '';
      } else {
        storedPath = await _store.importFile(sourcePath);
        final absolute = await _store.absolute(storedPath);
        size = await absolute.length();
        text = await _extraction.extract(absolute.path, sourceExt);
      }
    }

    await db.update(
      'files',
      <String, Object?>{
        'original_name': displayName,
        'stored_path': storedPath,
        'ext': extOf(displayName),
        'size': size,
        'extracted_text': text,
        'content_hash': hash,
      },
      where: 'id = ?',
      whereArgs: [fileId],
    );

    // نسخهٔ فیزیکی قبلی، اگر جای دیگری استفاده نمی‌شود، پاک شود.
    if (current.storedPath != storedPath) {
      final shared = await db.query(
        'files',
        columns: ['id'],
        where: 'stored_path = ?',
        whereArgs: [current.storedPath],
        limit: 1,
      );
      if (shared.isEmpty) await _store.delete(current.storedPath);
    }

    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [fileId]);
    await db.insert('search_index', {
      'doc_id': fileId,
      'kind': 'file',
      'title': indexableText(displayName),
      'body': indexableText(text),
    });

    AppEvents.bump();
    return (await byId(fileId)) ?? current;
  }

  /// نام دلخواه فایل را عوض می‌کند؛ نام اصلی فایل دست‌نخورده می‌ماند.
  /// رشتهٔ خالی یعنی همان نام اصلی دوباره نشان داده شود.
  Future<void> rename(String id, String label) async {
    final db = await _db;
    await db.update(
      'files',
      {'label': label.trim()},
      where: 'id = ?',
      whereArgs: [id],
    );
    final record = await byId(id);
    if (record != null) {
      await db.delete('search_index', where: 'doc_id = ?', whereArgs: [id]);
      await db.insert('search_index', {
        'doc_id': id,
        'kind': 'file',
        'title': indexableText(record.displayName),
        'body': indexableText(record.extractedText),
      });
    }
    AppEvents.bump();
  }

  /// اتصال یک فایل موجود به آیتم دیگر (بدون کپی مجدد).
  Future<void> attachToItem(String fileId, String? itemId) async {
    final db = await _db;
    await db.update(
      'files',
      {'item_id': itemId},
      where: 'id = ?',
      whereArgs: [fileId],
    );
    AppEvents.bump();
  }

  Future<void> delete(String id, {bool deleteFile = true}) async {
    final db = await _db;
    final record = await byId(id);
    await db.delete('files', where: 'id = ?', whereArgs: [id]);
    await db.delete('search_index', where: 'doc_id = ?', whereArgs: [id]);
    if (deleteFile && record != null) {
      // اگر نسخهٔ دیگری از همین محتوا (فایل تکراری) باقی است، فایل فیزیکی بماند.
      final shared = await db.query(
        'files',
        columns: ['id'],
        where: 'stored_path = ? AND id <> ?',
        whereArgs: [record.storedPath, id],
        limit: 1,
      );
      if (shared.isEmpty) {
        await _store.delete(record.storedPath);
      }
    }
    AppEvents.bump();
  }

  /// سندهایی که بلوکی از آن‌ها به این فایل اشاره می‌کند.
  Future<List<String>> usedInTitles(String fileId) async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT DISTINCT i.title AS title
      FROM blocks b
      JOIN items i ON i.id = b.item_id
      WHERE b.kind = 'file'
        AND b.data LIKE ?
        AND i.deleted_at IS NULL
    ''', ['%"$fileId"%']);
    return rows
        .map((row) => (row['title'] as String?) ?? '')
        .where((title) => title.trim().isNotEmpty)
        .toList();
  }

  /// حذف فایل‌هایی که هیچ آیتمی مالکشان نیست (وقتی بلوک پیوست پاک می‌شود).
  Future<void> deleteOrphans(Set<String> keepIds) async {
    final db = await _db;
    final rows = await db.query('files', where: 'item_id IS NULL');
    for (final row in rows) {
      final id = row['id'] as String;
      if (keepIds.contains(id)) continue;
      final storedPath = (row['stored_path'] as String?) ?? '';
      await db.delete('files', where: 'id = ?', whereArgs: [id]);
      await db.delete('search_index', where: 'doc_id = ?', whereArgs: [id]);
      // فایل فیزیکی فقط وقتی پاک می‌شود که نسخهٔ تکراری دیگری به آن اشاره نکند.
      final shared = await db.query(
        'files',
        columns: ['id'],
        where: 'stored_path = ?',
        whereArgs: [storedPath],
        limit: 1,
      );
      if (shared.isEmpty) await _store.delete(storedPath);
    }
  }

  /// مصرف فضا به تفکیک گروه (: تعداد و بایت).
  Future<Map<String, ({int count, int bytes})>> usageByGroup() async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT ext, COUNT(*) AS c, COALESCE(SUM(size), 0) AS s FROM files GROUP BY ext',
    );
    final result = <String, ({int count, int bytes})>{};
    for (final row in rows) {
      final group = extGroupOf(((row['ext'] as String?) ?? '').toLowerCase());
      final count = (row['c'] as int?) ?? 0;
      final bytes = (row['s'] as int?) ?? 0;
      final current = result[group] ?? (count: 0, bytes: 0);
      result[group] = (
        count: current.count + count,
        bytes: current.bytes + bytes,
      );
    }
    return result;
  }

  Future<int> totalBytes() => _store.totalBytes();

  Future<int> thumbnailBytes() => _store.thumbnailBytes();

  Future<int> clearThumbnails() => _store.clearThumbnails();
}
