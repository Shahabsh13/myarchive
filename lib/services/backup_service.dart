import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/utils.dart';
import '../data/db/app_database.dart';
import '../data/repositories/search_repository.dart';
import 'file_store_service.dart';

/// نتیجهٔ بازیابی: چه چیزی برگشت و آیا محتوا با اثر انگشت ثبت‌شده می‌خواند.
class RestoreReport {
  const RestoreReport({
    required this.items,
    required this.blocks,
    required this.tasks,
    required this.files,
    required this.hashVerified,
    this.createdAt,
    this.filesRestored = 0,
    this.skippedFiles = const <String>[],
  });

  final int items;
  final int blocks;
  final int tasks;
  final int files;
  final bool hashVerified;
  final DateTime? createdAt;

  /// چند فایل از زیپ بازیابی شد.
  final int filesRestored;

  /// فایل‌هایی که اثر انگشت‌شان با Manifest نخواند یا در زیپ نبودند.
  final List<String> skippedFiles;

  /// خلاصهٔ فارسی برای نمایش به کاربر.
  String get summary =>
      '$items سند، $blocks بلوک، $tasks کار، $files فایل';
}

/// پشتیبان‌گیری یک‌کلیکی.
///
/// ساختار زیپ: `mizkar.db` در ریشه، همهٔ فایل‌ها زیر `files/` و
/// `backup.json` به‌عنوان Manifest (تاریخ ساخت، شمارش‌ها و اثر انگشت
/// SHA-256 دیتابیس). چون داده محلی است و جای دیگری ندارد، این قابلیت بخشی
/// از پایهٔ معماری است، نه یک امکان تجملی آخر کار.
class BackupService {
  static const String manifestName = 'backup.json';

  /// نسخهٔ ساختار پشتیبان؛ اگر فردا ساختار عوض شود از همین برای مهاجرت
  /// استفاده می‌شود.
  static const int formatVersion = 1;

  /// چند نسخهٔ آخر نگه داده شود.
  static const int keepCount = 3;

  /// پسوند فایل رمزگذاری‌شده.
  static const String encryptedExt = 'mzk';

  static const List<int> _magic = <int>[0x4D, 0x5A, 0x4B, 0x31]; // MZK1

  /// تعداد دورهای هش برای ساخت کلید از رمز عبور.
  static const int _keyRounds = 10000;

  /// [password] اختیاری است. اگر داده شود، زیپ با AES-CBC رمز می‌شود و
  /// فایل با پسوند `mzk` ذخیره می‌گردد؛ محتوا بدون رمز قابل باز شدن نیست.
  Future<File> createBackup({String? password}) async {
    await AppDatabase.instance.checkpoint();

    final dbPath = await AppDatabase.instance.databasePath;
    final dbBytes = await File(dbPath).readAsBytes();

    final archive = Archive();
    archive.addFile(ArchiveFile('mizkar.db', dbBytes.length, dbBytes));

    final fileHashes = <String, String>{};
    final root = await FileStoreService().rootPath();
    final filesDir = Directory(root);
    if (await filesDir.exists()) {
      await for (final entity in filesDir.list(recursive: true)) {
        if (entity is! File) continue;
        final relative = p.relative(entity.path, from: root);
        final bytes = await entity.readAsBytes();
        fileHashes['files/$relative'] = sha256.convert(bytes).toString();
        archive.addFile(
          ArchiveFile('files/$relative', bytes.length, bytes),
        );
      }
    }

    final manifest = <String, Object?>{
      'format': formatVersion,
      'app': 'mizkar',
      'created_at': DateTime.now().toIso8601String(),
      'db_sha256': sha256.convert(dbBytes).toString(),
      'counts': await _counts(),
      'files': fileHashes,
    };
    final manifestBytes = utf8.encode(jsonEncode(manifest));
    archive.addFile(
      ArchiveFile(manifestName, manifestBytes.length, manifestBytes),
    );

    final encoded = ZipEncoder().encode(archive);

    final dir = await _backupDir();
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final locked = password != null && password.isNotEmpty;
    final file = File(
      p.join(
        dir.path,
        'mizkar-backup-$stamp.${locked ? encryptedExt : 'zip'}',
      ),
    );
    final payload = locked
        ? _encrypt(Uint8List.fromList(encoded), password)
        : encoded;
    await file.writeAsBytes(payload, flush: true);

    // فضای گوشی را با نسخه‌های بی‌پایان پر نکن: فقط سه نسخهٔ آخر می‌مانند.
    await _pruneOld();
    return file;
  }

  Future<List<File>> backups() async {
    final dir = await _backupDir();
    final files = <File>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.path.toLowerCase();
      if (name.endsWith('.zip') || name.endsWith('.$encryptedExt')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// بازیابی از زیپ. دیتابیس بسته و جایگزین می‌شود، پوشهٔ فایل‌ها بازنویسی
  /// و ایندکس جستجو از نو ساخته می‌شود.
  /// آیا این نسخهٔ پشتیبان رمز دارد؟
  bool isEncrypted(File file) =>
      file.path.toLowerCase().endsWith('.$encryptedExt');

  Future<RestoreReport> restoreFrom(File backupFile, {String? password}) async {
    final raw = await backupFile.readAsBytes();
    final bytes = isEncrypted(backupFile)
        ? _decrypt(
            raw,
            password ?? (throw StateError('این پشتیبان رمز دارد؛ رمز عبور لازم است')),
          )
        : raw;
    final archive = ZipDecoder().decodeBytes(bytes);

    final dbEntry = archive.files.firstWhere(
      (f) => f.name == 'mizkar.db',
      orElse: () => throw StateError('فایل پشتیبان معتبر نیست'),
    );
    final dbBytes = dbEntry.content as List<int>;

    var hashVerified = false;
    DateTime? createdAt;
    var expectedFiles = <String, String>{};

    final manifests = archive.files
        .where((f) => f.name == manifestName)
        .toList();
    if (manifests.isNotEmpty) {
      final raw = utf8.decode(manifests.first.content as List<int>);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final expected = decoded['db_sha256'] as String?;
        if (expected != null && expected.isNotEmpty) {
          hashVerified = sha256.convert(dbBytes).toString() == expected;
          if (!hashVerified) {
            // پشتیبان ناقص یا دست‌کاری‌شده است؛ بازیابی نیمه‌کاره خطرناک‌تر
            // از بازیابی‌نکردن است.
            throw StateError(
              'محتوای پشتیبان با اثر انگشت ثبت‌شده نمی‌خواند؛ بازیابی انجام نشد',
            );
          }
        }
        final created = decoded['created_at'] as String?;
        createdAt = created == null ? null : DateTime.tryParse(created);
        final filesMap = decoded['files'];
        if (filesMap is Map) {
          expectedFiles = <String, String>{
            for (final entry in filesMap.entries)
              '${entry.key}': '${entry.value ?? ''}',
          };
        }
      }
    }

    final temp = await getTemporaryDirectory();
    final tempDb = File(p.join(temp.path, 'restore-${newId()}.db'));
    await tempDb.writeAsBytes(dbBytes, flush: true);

    await AppDatabase.instance.close();
    await AppDatabase.instance.replaceDatabaseFile(tempDb.path);

    final support = await getApplicationSupportDirectory();
    final filesDir = Directory(p.join(support.path, 'files'));
    if (await filesDir.exists()) {
      await filesDir.delete(recursive: true);
    }
    await filesDir.create(recursive: true);

    // هر فایل با اثر انگشت ثبت‌شده در Manifest مقایسه می‌شود؛ فایل خراب
    // بازیابی نمی‌شود و در گزارش می‌آید.
    var filesRestored = 0;
    final skippedFiles = <String>[];
    final presentNames = <String>{};
    for (final entry in archive.files) {
      if (!entry.name.startsWith('files/') || entry.isFile == false) {
        continue;
      }
      presentNames.add(entry.name);
      final content = entry.content as List<int>;
      final expected = expectedFiles[entry.name];
      if (expected != null &&
          expected.isNotEmpty &&
          sha256.convert(content).toString() != expected) {
        skippedFiles.add(entry.name.substring('files/'.length));
        continue;
      }
      final target = File(
        p.join(filesDir.path, entry.name.substring('files/'.length)),
      );
      await target.parent.create(recursive: true);
      await target.writeAsBytes(content, flush: true);
      filesRestored++;
    }
    for (final name in expectedFiles.keys) {
      if (!presentNames.contains(name)) {
        skippedFiles.add(name.replaceFirst('files/', ''));
      }
    }

    // دیتابیس تازه باز می‌شود (و در صورت قدیمی بودن، مهاجرت‌ها اجرا
    // می‌شوند) و ایندکس FTS از محتوای واقعی بازسازی می‌گردد.
    await AppDatabase.instance.database;
    await SearchRepository().rebuildAll();
    if (await tempDb.exists()) await tempDb.delete();

    final counts = await _counts();
    return RestoreReport(
      items: counts['items'] ?? 0,
      blocks: counts['blocks'] ?? 0,
      tasks: counts['tasks'] ?? 0,
      files: counts['files'] ?? 0,
      hashVerified: hashVerified,
      createdAt: createdAt,
      filesRestored: filesRestored,
      skippedFiles: skippedFiles,
    );
  }

  Future<void> deleteBackup(File file) async {
    if (await file.exists()) await file.delete();
  }

  /// بکاپ خودکار: اگر از آخرین نسخهٔ خودکار بیش از [minInterval] گذشته باشد
  /// یک نسخهٔ تازه می‌سازد. با تنظیم `auto_backup = 0` خاموش می‌شود.
  Future<File?> autoBackup({
    Duration minInterval = const Duration(days: 1),
  }) async {
    final settings = await AppDatabase.instance.settings();
    if ((settings['auto_backup'] ?? '1') != '1') return null;

    final last = DateTime.tryParse(settings['last_auto_backup'] ?? '');
    final now = DateTime.now();
    if (last != null && now.difference(last) < minInterval) return null;

    final file = await createBackup();
    await AppDatabase.instance.setSetting(
      'last_auto_backup',
      now.toIso8601String(),
    );
    return file;
  }

  Uint8List _encrypt(Uint8List data, String password) {
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final iv = List<int>.generate(16, (_) => random.nextInt(256));
    final key = Uint8List.fromList(_deriveKey(password, salt));
    final ivBytes = Uint8List.fromList(iv);
    final encrypter = Encrypter(AES(Key(key), mode: AESMode.cbc));
    final body = encrypter.encryptBytes(data, iv: IV(ivBytes)).bytes;
    return Uint8List.fromList([..._magic, ...salt, ...iv, ...body]);
  }

  Uint8List _decrypt(Uint8List raw, String password) {
    if (raw.length < 36 ||
        !List<int>.generate(4, (i) => raw[i]).every(
          (value) => _magic.contains(value),
        )) {
      throw StateError('فایل پشتیبان معتبر نیست');
    }
    final salt = raw.sublist(4, 20);
    final iv = raw.sublist(20, 36);
    final body = raw.sublist(36);
    final key = Uint8List.fromList(_deriveKey(password, salt));
    final ivBytes = Uint8List.fromList(iv);
    final encrypter = Encrypter(AES(Key(key), mode: AESMode.cbc));
    try {
      return Uint8List.fromList(
        encrypter.decryptBytes(
          Encrypted(Uint8List.fromList(body)),
          iv: IV(ivBytes),
        ),
      );
    } catch (_) {
      // کلید غلط باعث خطای padding می‌شود؛ پیام باید قابل فهم باشد.
      throw StateError('رمز عبور نادرست است یا فایل خراب است');
    }
  }

  /// کلید از رمز عبور با هش‌کردن تکراری (salt + رمز) ساخته می‌شود.
  List<int> _deriveKey(String password, List<int> salt) {
    var digest = sha256.convert([...utf8.encode(password), ...salt]);
    for (var i = 0; i < _keyRounds; i++) {
      digest = sha256.convert([...digest.bytes, ...salt]);
    }
    return digest.bytes;
  }

  Future<void> _pruneOld() async {
    final all = await backups();
    for (var i = keepCount; i < all.length; i++) {
      await deleteBackup(all[i]);
    }
  }

  Future<Map<String, int>> _counts() async {
    final db = await AppDatabase.instance.database;
    Future<int> count(String sql) async {
      final rows = await db.rawQuery(sql);
      return (rows.first.values.first as int?) ?? 0;
    }

    return {
      'items': await count(
        'SELECT COUNT(*) AS c FROM items WHERE deleted_at IS NULL',
      ),
      'blocks': await count('SELECT COUNT(*) AS c FROM blocks'),
      'tasks': await count('SELECT COUNT(*) AS c FROM tasks'),
      'files': await count('SELECT COUNT(*) AS c FROM files'),
    };
  }

  Future<Directory> _backupDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'backups'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }
}
