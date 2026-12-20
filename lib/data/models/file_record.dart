import '../../core/dates.dart';

/// فایل کپی‌شده به حافظهٔ ایزولهٔ اپ.
///
/// فایل اصلی هرگز تغییر نمی‌کند؛ ما فقط یک کپی دست‌نخورده نگه می‌داریم تا
/// ماکرو و فرمول اسناد آفیس سالم بماند. متن استخراج‌شده جدا ذخیره می‌شود تا
/// ایندکس جستجو قابل بازسازی باشد.
class FileRecord {
  const FileRecord({
    required this.id,
    required this.originalName,
    required this.storedPath,
    required this.ext,
    required this.size,
    required this.createdAt,
    this.itemId,
    this.mime = '',
    this.extractedText = '',
    this.contentHash = '',
    this.ownerTitle,
    this.label = '',
    this.duplicateCount = 0,
    this.projectId,
    this.projectName,
    this.projectColor,
  });

  final String id;
  final String? itemId;

  /// پروژهٔ مؤثر فایل: پروژهٔ سندِ میزبان، وگرنه دستهٔ مستقیم خود فایل.
  final String? projectId;

  /// نام و رنگ پروژهٔ مؤثر؛ فقط در فهرست‌ها پر می‌شود.
  final String? projectName;
  final int? projectColor;
  final String originalName;

  /// نام دلخواهی که کاربر برای نمایش گذاشته؛ نام اصلی فایل دست‌نخورده است.
  final String label;

  /// نامی که در فهرست‌ها و چیپ‌ها دیده می‌شود: نام دلخواه، وگرنه نام فایل.
  String get displayName =>
      label.trim().isNotEmpty ? label.trim() : originalName;

  /// مسیر نسبی داخل پوشهٔ فایل‌های اپ.
  final String storedPath;
  final String mime;
  final String ext;
  final int size;
  final String extractedText;

  /// اثر انگشت SHA-256 محتوای فایل؛ برای تشخیص فایل تکراری.
  final String contentHash;
  final DateTime createdAt;

  /// فقط در لیست کتابخانه پر می‌شود.
  final String? ownerTitle;

  /// تعداد رکوردهای دیگری که همان محتوای این فایل را دارند (فقط در کتابخانه).
  final int duplicateCount;

  bool get isDuplicate => duplicateCount > 0;

  String get extGroupLabel => ext.toUpperCase().isEmpty ? 'فایل' : ext.toUpperCase();
  bool get hasText => extractedText.trim().isNotEmpty;

  FileRecord copyWith({
    String? itemId,
    String? extractedText,
    String? ownerTitle,
    String? label,
    String? projectId,
    String? projectName,
    int? projectColor,
  }) {
    return FileRecord(
      id: id,
      itemId: itemId ?? this.itemId,
      originalName: originalName,
      storedPath: storedPath,
      mime: mime,
      ext: ext,
      size: size,
      extractedText: extractedText ?? this.extractedText,
      contentHash: contentHash,
      createdAt: createdAt,
      ownerTitle: ownerTitle ?? this.ownerTitle,
      label: label ?? this.label,
      duplicateCount: duplicateCount,
      projectId: projectId ?? this.projectId,
      projectName: projectName ?? this.projectName,
      projectColor: projectColor ?? this.projectColor,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
    'id': id,
    'item_id': itemId,
    'project_id': projectId,
    'original_name': originalName,
    'label': label,
    'stored_path': storedPath,
    'mime': mime,
    'ext': ext,
    'size': size,
    'extracted_text': extractedText,
    'content_hash': contentHash,
    'created_at': DualDate.toMs(createdAt),
  };

  factory FileRecord.fromMap(Map<String, Object?> map) {
    return FileRecord(
      id: map['id'] as String,
      itemId: map['item_id'] as String?,
      originalName: (map['original_name'] as String?) ?? '',
      label: (map['label'] as String?) ?? '',
      storedPath: (map['stored_path'] as String?) ?? '',
      mime: (map['mime'] as String?) ?? '',
      ext: (map['ext'] as String?) ?? '',
      size: (map['size'] as int?) ?? 0,
      extractedText: (map['extracted_text'] as String?) ?? '',
      contentHash: (map['content_hash'] as String?) ?? '',
      createdAt: DualDate.fromMs(map['created_at'] as int?) ?? DateTime.now(),
      ownerTitle: map['owner_title'] as String?,
      duplicateCount: (map['dup_count'] as int?) ?? 0,
      projectId:
          (map['effective_project_id'] ?? map['project_id']) as String?,
      projectName: map['project_name'] as String?,
      projectColor: map['project_color'] as int?,
    );
  }
}
