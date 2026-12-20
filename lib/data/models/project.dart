import '../../core/dates.dart';

class Project {
  const Project({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.color = 0xFF5B7FFF,
    this.icon = 'folder',
    this.sortOrder = 0,
    this.itemCount = 0,
    this.parentId,
    this.folderCount = 0,
    this.fileCount = 0,
  });

  final String id;
  final String name;
  final int color;
  final String icon;
  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// پروژهٔ والد؛ `null` یعنی پروژهٔ اصلی.
  final String? parentId;

  /// فقط برای نمایش در لیست پروژه‌ها پر می‌شود.
  final int itemCount;

  /// تعداد زیرپوشه‌ها؛ فقط برای نمایش.
  final int folderCount;

  /// تعداد فایل‌های این پروژه (مستقیم یا داخل سندها)؛ فقط برای نمایش.
  final int fileCount;

  Project copyWith({
    String? name,
    int? color,
    String? icon,
    int? sortOrder,
    int? itemCount,
    String? parentId,
    bool clearParent = false,
    int? folderCount,
    int? fileCount,
  }) {
    return Project(
      id: id,
      name: name ?? this.name,
      color: color ?? this.color,
      icon: icon ?? this.icon,
      parentId: clearParent ? null : (parentId ?? this.parentId),
      sortOrder: sortOrder ?? this.sortOrder,
      createdAt: createdAt,
      updatedAt: DateTime.now(),
      itemCount: itemCount ?? this.itemCount,
      folderCount: folderCount ?? this.folderCount,
      fileCount: fileCount ?? this.fileCount,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
    'id': id,
    'name': name,
    'color': color,
    'icon': icon,
    'parent_id': parentId,
    'sort_order': sortOrder,
    'created_at': DualDate.toMs(createdAt),
    'updated_at': DualDate.toMs(updatedAt),
  };

  factory Project.fromMap(Map<String, Object?> map) {
    return Project(
      id: map['id'] as String,
      name: (map['name'] as String?) ?? '',
      color: (map['color'] as int?) ?? 0xFF5B7FFF,
      icon: (map['icon'] as String?) ?? 'folder',
      parentId: map['parent_id'] as String?,
      sortOrder: (map['sort_order'] as int?) ?? 0,
      createdAt: DualDate.fromMs(map['created_at'] as int?) ?? DateTime.now(),
      updatedAt: DualDate.fromMs(map['updated_at'] as int?) ?? DateTime.now(),
      itemCount: (map['item_count'] as int?) ?? 0,
      folderCount: (map['folder_count'] as int?) ?? 0,
      fileCount: (map['file_count'] as int?) ?? 0,
    );
  }
}
