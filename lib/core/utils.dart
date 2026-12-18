import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// شناسهٔ یکتای متنی برای همهٔ رکوردها.
String newId() => _uuid.v4();

/// پسوند فایل بدون نقطه و با حروف کوچک.
String extOf(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0 || dot == fileName.length - 1) return '';
  return fileName.substring(dot + 1).toLowerCase();
}

/// گروه‌بندی فرمت برای فیلترهای کتابخانه.
String extGroupOf(String ext) {
  switch (ext) {
    case 'pdf':
      return 'pdf';
    case 'xls':
    case 'xlsx':
    case 'xlsm':
    case 'csv':
      return 'excel';
    case 'doc':
    case 'docx':
      return 'word';
    case 'jpg':
    case 'jpeg':
    case 'png':
    case 'webp':
    case 'gif':
    case 'heic':
      return 'image';
    case 'mp3':
    case 'm4a':
    case 'aac':
    case 'opus':
    case 'ogg':
    case 'wav':
      return 'audio';
    case 'mp4':
    case 'mov':
    case 'mkv':
      return 'video';
    default:
      return 'other';
  }
}

/// آدرس لینک را برای نمایش خوانا برمی‌گرداند؛ حرف‌های فارسیِ کدگذاری‌شده
/// (مثل %D8%A2) به خود حرف برمی‌گردند. آدرس اصلی برای باز کردن دست‌نخورده است.
String readableUrl(String url) {
  try {
    return Uri.decodeFull(url);
  } catch (_) {
    return url;
  }
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes بایت';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} کیلوبایت';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} مگابایت';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} گیگابایت';
}

String formatDurationMs(int ms) {
  final total = (ms / 1000).round();
  final m = total ~/ 60;
  final s = total % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// نام کوتاه و امن برای فایل‌های ذخیره‌شده در حافظهٔ اپ.
String safeFileName(String name) {
  final cleaned = name
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return 'file';
  return cleaned.length > 80 ? cleaned.substring(0, 80) : cleaned;
}
