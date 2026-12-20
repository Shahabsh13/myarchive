import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_ffi/sqflite_ffi.dart';

/// پایگاه دادهٔ محلی برنامه.
///
/// SQLite خام + FTS5، بدون codegen. نسخه‌گذاری از روز اول وجود دارد چون
/// مهاجرت نکردنِ اسکیما در یک اپ Local-First یعنی از دست رفتن دادهٔ کاربر.
class AppDatabase {
  AppDatabase._();

  static final AppDatabase instance = AppDatabase._();

  static const String dbName = 'mizkar.db';
  static const int dbVersion = 7;

  Database? _db;

  Future<Database> get database async => _db ??= await _open();

  Future<String> get databasePath async =>
      p.join(await getDatabasesPath(), dbName);

  Future<Database> _open() async {
    final path = await databasePath;
    return openDatabase(
      path,
      version: dbVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    final batch = db.batch();

    batch.execute('''
      CREATE TABLE projects (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        color INTEGER NOT NULL DEFAULT 4284374527,
        icon TEXT NOT NULL DEFAULT 'folder',
        parent_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    batch.execute('''
      CREATE TABLE items (
        id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
        is_pinned INTEGER NOT NULL DEFAULT 0,
        preview TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER
      )
    ''');

    batch.execute(
      'CREATE INDEX idx_projects_parent ON projects(parent_id)',
    );
    batch.execute('CREATE INDEX idx_items_project ON items(project_id)');
    batch.execute('CREATE INDEX idx_items_updated ON items(updated_at DESC)');
    batch.execute('CREATE INDEX idx_items_deleted ON items(deleted_at)');

    batch.execute('''
      CREATE TABLE blocks (
        id TEXT PRIMARY KEY,
        item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        text TEXT NOT NULL DEFAULT '',
        data TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    batch.execute('CREATE INDEX idx_blocks_item ON blocks(item_id, position)');

    batch.execute('''
      CREATE TABLE tasks (
        id TEXT PRIMARY KEY,
        item_id TEXT REFERENCES items(id) ON DELETE CASCADE,
        block_id TEXT,
        title TEXT NOT NULL,
        done INTEGER NOT NULL DEFAULT 0,
        due_at INTEGER,
        remind_at INTEGER,
        priority INTEGER NOT NULL DEFAULT 0,
        repeat_rule TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        completed_at INTEGER
      )
    ''');

    batch.execute('CREATE INDEX idx_tasks_remind ON tasks(remind_at)');
    batch.execute(
      'CREATE INDEX idx_items_project_updated ON items(project_id, updated_at DESC)',
    );
    batch.execute('CREATE INDEX idx_tasks_due ON tasks(done, due_at)');
    batch.execute('CREATE INDEX idx_tasks_item ON tasks(item_id)');
    batch.execute('CREATE INDEX idx_tasks_block ON tasks(block_id)');

    batch.execute('''
      CREATE TABLE files (
        id TEXT PRIMARY KEY,
        item_id TEXT REFERENCES items(id) ON DELETE CASCADE,
        project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
        original_name TEXT NOT NULL,
        label TEXT NOT NULL DEFAULT '',
        stored_path TEXT NOT NULL,
        mime TEXT NOT NULL DEFAULT '',
        ext TEXT NOT NULL DEFAULT '',
        size INTEGER NOT NULL DEFAULT 0,
        extracted_text TEXT NOT NULL DEFAULT '',
        content_hash TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      )
    ''');

    batch.execute('CREATE INDEX idx_files_item ON files(item_id)');
    batch.execute('CREATE INDEX idx_files_project ON files(project_id)');
    batch.execute('CREATE INDEX idx_files_hash ON files(content_hash)');
    batch.execute('CREATE INDEX idx_files_created ON files(created_at DESC)');

    batch.execute('''
      CREATE TABLE settings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    // ایندکس جستجوی تمام‌متن. حذف اعراب در سطح توکنایزر هم انجام می‌شود،
    // ولی ورودی همیشه از normalizeFa رد می‌شود تا «كاری» و «کاری» یکی شوند.
    batch.execute('''
      CREATE VIRTUAL TABLE search_index USING fts5(
        doc_id UNINDEXED,
        kind UNINDEXED,
        title,
        body,
        tokenize = "unicode61 remove_diacritics 2"
      )
    ''');

    await batch.commit(noResult: true);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    // نسخه‌های بعدی اینجا مهاجرت می‌شوند. هرگز جدول را drop نکنید؛
    // دادهٔ کاربر محلی است و جای دیگری ندارد.
    if (oldVersion < 2) {
      // اثر انگشت فایل برای تشخیص تکراری‌ها. فایل‌های قدیمی خالی می‌مانند.
      await db.execute(
        "ALTER TABLE files ADD COLUMN content_hash TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_files_hash ON files(content_hash)',
      );
    }
    if (oldVersion < 3) {
      // قاعدهٔ تکرار تسک. تسک‌های قدیمی بدون تکرار می‌مانند.
      await db.execute(
        "ALTER TABLE tasks ADD COLUMN repeat_rule TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 5) {
      // ایندکس فهرست‌های پرکاربرد: کتابخانه، کارهای امروز و بلوک‌های سند.
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_files_created ON files(created_at DESC)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tasks_done_due ON tasks(done, due_at)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tasks_remind ON tasks(remind_at)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_items_project_updated ON items(project_id, updated_at DESC)',
      );
    }
    if (oldVersion < 6) {
      // نام دلخواه فایل؛ جدا از نام اصلی فایل.
      await db.execute(
        "ALTER TABLE files ADD COLUMN label TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 7) {
      // دسته‌بندی فایل‌های کتابخانه با همان پروژه‌ها؛ فایل‌های قبلی بی‌دسته
      // می‌مانند و فایل‌های داخل سند همچنان پروژهٔ سند را دارند.
      await db.execute(
        'ALTER TABLE files ADD COLUMN project_id TEXT REFERENCES projects(id) ON DELETE SET NULL',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_files_project ON files(project_id)',
      );
    }
    if (oldVersion < 4) {
      // پوشه‌بندی پروژه‌ها: هر پروژه می‌تواند زیرمجموعهٔ پروژهٔ دیگر باشد.
      await db.execute('ALTER TABLE projects ADD COLUMN parent_id TEXT');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_projects_parent ON projects(parent_id)',
      );
    }
  }

  /// قبل از کپی‌برداری برای بکاپ، WAL را روی دیسک خالی می‌کند.
  Future<void> checkpoint() async {
    final db = await database;
    try {
      await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
    } catch (_) {
      // در حالت غیر-WAL نیازی نیست.
    }
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }

  /// جایگزینی کامل فایل دیتابیس با یک نسخهٔ بکاپ.
  ///
  /// قبل از صدا زدن این متد باید دیتابیس بسته شده باشد.
  Future<void> replaceDatabaseFile(String backupFilePath) async {
    await close();
    final target = await databasePath;
    for (final suffix in ['', '-wal', '-shm']) {
      final side = File('$target$suffix');
      if (await side.exists()) {
        await side.delete();
      }
    }
    await File(backupFilePath).copy(target);
    _db = null;
  }

  Future<Map<String, String>> settings() async {
    final db = await database;
    final rows = await db.query('settings');
    return {
      for (final row in rows)
        row['key'] as String: (row['value'] as String?) ?? '',
    };
  }

  Future<void> setSetting(String key, String value) async {
    final db = await database;
    await db.insert('settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}
