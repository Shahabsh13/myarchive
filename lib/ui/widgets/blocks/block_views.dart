import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/dates.dart';
import '../../../core/services.dart';
import '../../../core/theme.dart';
import '../../../core/utils.dart';
import '../../../data/models/block.dart';
import '../../../data/models/file_record.dart';
import '../../screens/file_preview_sheet.dart';
import 'sheet_editor.dart';
import 'sketch_canvas.dart';

/// باز کردن مدیا در یک لایهٔ بزرگ با انیمیشن نرم.
/// لمس بیرون لایه، آن را می‌بندد.
Future<void> showMediaZoom(BuildContext context, Widget child) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'بستن',
    barrierColor: Colors.black.withValues(alpha: 0.45),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (dialogContext, _, __) => Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Material(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: child,
          ),
        ),
      ),
    ),
    transitionBuilder: (_, animation, __, widget) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
          child: widget,
        ),
      );
    },
  );
}

/// نشان رنگی کوچک داخل چیپ مدیا ([X] سبز، [W] آبی، PDF قرمز و…).
class _MediaBadge extends StatelessWidget {
  const _MediaBadge({
    required this.color,
    this.letter,
    this.icon,
    this.child,
    this.size = 17,
  });

  final Color color;
  final String? letter;
  final IconData? icon;
  final Widget? child;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(size * 0.32),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.16),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: child ??
          (letter != null
              ? Text(
                  letter!,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: letter!.length > 1 ? size * 0.33 : size * 0.57,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                  ),
                )
              : Icon(icon, size: size * 0.62, color: Colors.white)),
    );
  }
}

/// چیپ رنگی و گرد یک مدیا؛ درون متن می‌نشیند و با اندازهٔ فونت متن هم‌اندازه
/// می‌شود.
class _MediaChip extends StatelessWidget {
  const _MediaChip({
    required this.accent,
    required this.badge,
    required this.label,
    required this.fontSize,
    this.onTap,
    this.onLongPress,
    this.trailing,
  });

  final Color accent;
  final Widget badge;
  final String label;
  final double fontSize;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final labelSize = fontSize * 0.82;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.fromLTRB(3, 2, 7, 2),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.20)),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.07),
                blurRadius: 5,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              badge,
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 124),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: labelSize,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.ink,
                    height: 1.3,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 3),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// رنگ و نشان هر نوع فایل بر اساس پسوند.
({Color color, Widget badge}) _fileStyle({
  required String ext,
  File? thumb,
  double size = 17,
}) {
  final e = ext.toLowerCase();
  switch (e) {
    case 'xls':
    case 'xlsx':
    case 'xlsm':
    case 'csv':
      const c = Color(0xFF5E8C76);
      return (
        color: c,
        badge: _MediaBadge(color: c, letter: 'X', size: size),
      );
    case 'doc':
    case 'docx':
    case 'rtf':
      const c = Color(0xFF5C7196);
      return (
        color: c,
        badge: _MediaBadge(color: c, letter: 'W', size: size),
      );
    case 'pdf':
      const c = Color(0xFFA96A64);
      return (
        color: c,
        badge: _MediaBadge(color: c, letter: 'PDF', size: size),
      );
    case 'ppt':
    case 'pptx':
      const c = Color(0xFFB58A6A);
      return (
        color: c,
        badge: _MediaBadge(color: c, letter: 'P', size: size),
      );
    case 'jpg':
    case 'jpeg':
    case 'png':
    case 'webp':
    case 'gif':
    case 'heic':
      const c = Color(0xFFB58A6A);
      return (
        color: c,
        badge: _MediaBadge(
          color: c,
          size: size,
          child: thumb == null
              ? Icon(
                  Icons.image_outlined,
                  size: size * 0.62,
                  color: Colors.white,
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(size * 0.32),
                  child: Image.file(
                    thumb,
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    cacheHeight: 96,
                  ),
                ),
        ),
      );
    default:
      const c = Color(0xFF7D8883);
      return (
        color: c,
        badge: _MediaBadge(
          color: c,
          icon: Icons.insert_drive_file_outlined,
          size: size,
        ),
      );
  }
}

/// پنجرهٔ «نام دلخواه» برای عکس یا فایل؛ نام اصلی فایل جدا می‌ماند.
/// رشتهٔ خالی یعنی نام دلخواه پاک شود. با انصراف null برمی‌گردد.
Future<String?> showFileLabelDialog(
  BuildContext context, {
  required String current,
  required String originalName,
}) {
  final controller = TextEditingController(text: current);
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('نام دلخواه'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'نام دلخواه',
              hintText: 'مثلاً عکس قرارداد',
            ),
            onSubmitted: (_) =>
                Navigator.pop(dialogContext, controller.text.trim()),
          ),
          if (originalName.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'نام اصلی فایل',
                    style: TextStyle(fontSize: 11, color: AppTheme.subtle),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    originalName,
                    softWrap: true,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: AppTheme.ink,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('ذخیره'),
        ),
      ],
    ),
  );
}

/// چیپ فایل: عکس با لمس تمام‌صفحه باز می‌شود؛ فایل‌های دیگر کارت اطلاعات.
class _FileChip extends StatefulWidget {
  const _FileChip({
    required this.block,
    required this.fontSize,
    required this.onLongPress,
    this.onChanged,
  });

  final Block block;
  final double fontSize;
  final VoidCallback? onLongPress;
  final ValueChanged<Map<String, dynamic>>? onChanged;

  @override
  State<_FileChip> createState() => _FileChipState();
}

class _FileChipState extends State<_FileChip> {
  FileRecord? _record;
  File? _thumb;
  File? _absolute;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final fileId = widget.block.fileId;
    if (fileId == null) return;
    final record = await Services.files.byId(fileId);
    if (record == null) return;
    final absolute = await Services.store.absolute(record.storedPath);
    File? thumb;
    if (Services.store.isImagePath(record.storedPath)) {
      thumb = await Services.store.thumbnailOf(record.storedPath);
    }
    if (!mounted) return;
    setState(() {
      _record = record;
      _absolute = absolute;
      _thumb = thumb;
    });
  }

  String get _customLabel =>
      ((widget.block.data['label'] as String?) ?? '').trim();

  /// نام اصلی خود فایل (نه نام دلخواه).
  String get _originalName {
    final fromBlock = ((widget.block.data['name'] as String?) ?? '').trim();
    if (fromBlock.isNotEmpty) return fromBlock;
    return (_record?.originalName ?? '').trim();
  }

  /// نامی که نشان داده می‌شود: نام دلخواه، وگرنه نام خود فایل.
  String get _name {
    if (_customLabel.isNotEmpty) return _customLabel;
    final recordLabel = (_record?.label ?? '').trim();
    if (recordLabel.isNotEmpty) return recordLabel;
    final original = _originalName;
    return original.isNotEmpty ? original : 'پیوست';
  }

  String get _ext =>
      (widget.block.data['ext'] as String?) ??
      _record?.ext ??
      extOf(_originalName);

  /// تعیین نام دلخواه؛ در بلوک سند و رکورد فایل هر دو ذخیره می‌شود.
  Future<String?> _rename() async {
    final result = await showFileLabelDialog(
      context,
      current: _customLabel,
      originalName: _originalName,
    );
    if (result == null || !mounted) return null;
    final data = Map<String, dynamic>.from(widget.block.data);
    if (result.isEmpty) {
      data.remove('label');
    } else {
      data['label'] = result;
    }
    widget.onChanged?.call(data);
    final fileId = widget.block.fileId;
    if (fileId != null) {
      await Services.files.rename(fileId, result);
    }
    if (mounted) _load();
    if (result.isNotEmpty) return result;
    final original = _originalName;
    return original.isNotEmpty ? original : 'پیوست';
  }


  /// نام کوتاه که پسوند همیشه آخرش دیده شود.
  String get _labelName {
    final dot = _name.lastIndexOf('.');
    final ext = dot > 0 ? _name.substring(dot) : '';
    final base = dot > 0 ? _name.substring(0, dot) : _name;
    if (_name.length <= 20) return _name;
    final keep = 20 - ext.length - 1;
    if (keep < 4) return '…$ext';
    return '${base.substring(0, keep)}…$ext';
  }

  Future<void> _openInApp() async {
    final record = _record;
    final file = _absolute;
    if (record == null || file == null) return;
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  bool get _isImage {
    final group = extGroupOf(_ext);
    return group == 'image';
  }

  void _showZoom() {
    final record = _record;
    final thumb = _thumb;
    showMediaZoom(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (thumb != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Image.file(
                thumb,
                height: 240,
                fit: BoxFit.cover,
                cacheHeight: 480,
              ),
            ),
          const SizedBox(height: 12),
          Text(
            _name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          if (_customLabel.isNotEmpty &&
              _originalName.isNotEmpty &&
              _customLabel != _originalName)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'نام فایل: $_originalName',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (record?.size != null) ...[
            const SizedBox(height: 2),
            Text(
              formatBytes(record!.size),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              if (widget.onChanged != null)
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    _rename();
                  },
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('نام دلخواه'),
                ),
              if (record != null && !_isImage)
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    FilePreviewSheet.show(context, record);
                  },
                  icon: const Icon(Icons.visibility_outlined, size: 16),
                  label: const Text('نمایش'),
                ),
              FilledButton.tonalIcon(
                onPressed: _openInApp,
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('باز کردن'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _onTap() async {
    final file = _absolute;
    if (_isImage) {
      if (file != null && await file.exists()) {
        if (!mounted) return;
        await showImageFullScreen(
          context,
          file.path,
          title: _name,
          onRename: widget.onChanged == null ? null : _rename,
        );
        return;
      }
    }
    _showZoom();
  }

  @override
  Widget build(BuildContext context) {
    final badgeSize = widget.fontSize * 1.08;
    final style = _fileStyle(ext: _ext, thumb: _thumb, size: badgeSize);
    return _MediaChip(
      accent: style.color,
      badge: style.badge,
      label: _labelName,
      fontSize: widget.fontSize,
      onTap: _onTap,
      onLongPress: widget.onLongPress,
    );
  }
}

/// پیش‌نمایش لینک: اول عنوان و نشانی را نشان می‌دهد؛ باز کردن در مرورگر
/// فقط با زدن دکمهٔ همان پنجره انجام می‌شود.
Future<void> showLinkPreview(
  BuildContext context, {
  required String url,
  String title = '',
}) async {
  final raw = url.trim();
  if (raw.isEmpty) return;
  final uri = Uri.tryParse(raw);
  if (uri == null) return;
  final cleanTitle = title.trim();
  // آدرس برای نمایش خوانا می‌شود؛ خود uri برای باز کردن دست‌نخورده می‌ماند.
  final shownUrl = readableUrl(raw);
  final host = readableUrl(uri.host.isNotEmpty ? uri.host : raw);
  const accent = Color(0xFF6A8EAE);

  final open = await showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.35),
    builder: (dialogContext) => Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const _MediaBadge(color: accent, icon: Icons.link, size: 34),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cleanTitle.isEmpty ? host : cleanTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          host,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF6A8EAE),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFF4F1EA),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFEDE7DA)),
              ),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  shownUrl,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: Color(0xFF3A4A57),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('بستن'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.pop(dialogContext, true),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('باز کردن در مرورگر'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  if (open != true) return;

  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('برنامه‌ای برای باز کردن این لینک پیدا نشد')),
    );
  }
}

/// چیپ لینک: متن دلخواه را نشان می‌دهد؛ لمس، اول پیش‌نمایش لینک را باز
/// می‌کند و باز کردن در مرورگر فقط با تأیید همان پنجره است.
class _LinkChip extends StatelessWidget {
  const _LinkChip({
    required this.block,
    required this.fontSize,
    this.onLongPress,
  });

  final Block block;
  final double fontSize;
  final VoidCallback? onLongPress;

  static const Color _accent = Color(0xFF6A8EAE);

  Future<void> _open(BuildContext context) async {
    final raw = (block.data['url'] as String?) ?? block.text;
    final title = ((block.data['title'] as String?) ?? '').trim();
    await showLinkPreview(context, url: raw, title: title);
  }

  @override
  Widget build(BuildContext context) {
    final url = (block.data['url'] as String?) ?? block.text;
    final title = ((block.data['title'] as String?) ?? '').trim();
    final parsedHost = Uri.tryParse(url)?.host ?? '';
    final host = readableUrl(parsedHost.isEmpty ? url : parsedHost);
    final size = fontSize * 1.08;

    return _MediaChip(
      accent: _accent,
      badge: _MediaBadge(color: _accent, icon: Icons.link, size: size),
      label: title.isEmpty ? host : title,
      fontSize: fontSize,
      onTap: () => _open(context),
      onLongPress: onLongPress,
      trailing: Icon(
        Icons.visibility_outlined,
        size: fontSize * 0.72,
        color: const Color(0xFF7A8B99),
      ),
    );
  }
}

/// چیپ ویس: فیروزه‌ای با آیکون میکروفون و مدت صدا.
class _VoiceChip extends StatelessWidget {
  const _VoiceChip({
    required this.block,
    required this.fontSize,
    this.onLongPress,
  });

  final Block block;
  final double fontSize;
  final VoidCallback? onLongPress;

  String get _label {
    final durationMs = (block.data['durationMs'] as num?)?.toInt() ?? 0;
    if (durationMs <= 0) return 'صدا';
    return DualDate.persianDigits(formatDurationMs(durationMs));
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF4F9189);
    final size = fontSize * 1.08;
    return _MediaChip(
      accent: accent,
      badge: _MediaBadge(color: accent, icon: Icons.mic_none, size: size),
      label: _label,
      fontSize: fontSize,
      onTap: () => showMediaZoom(context, _VoicePlayerCard(block: block)),
      onLongPress: onLongPress,
      trailing: Icon(
        Icons.play_circle_fill,
        size: fontSize * 0.85,
        color: accent,
      ),
    );
  }
}

/// کارت پخش صدای رنگی با موج واقعی، خط پیشرفت و زمان‌ها.
class _VoicePlayerCard extends StatefulWidget {
  const _VoicePlayerCard({required this.block});

  final Block block;

  @override
  State<_VoicePlayerCard> createState() => _VoicePlayerCardState();
}

class _VoicePlayerCardState extends State<_VoicePlayerCard> {
  static const Color _accent = Color(0xFF4F9189);
  static const Color _accentDeep = Color(0xFF3A6B65);

  final AudioPlayer _player = AudioPlayer();
  bool _playing = false;
  bool _ready = false;
  bool _missing = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    final fallbackMs =
        (widget.block.data['durationMs'] as num?)?.toInt() ?? 0;
    _duration = Duration(milliseconds: fallbackMs);
    _prepare();
    _player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(() => _playing = state.playing);
      if (state.processingState == ProcessingState.completed) {
        _player.pause();
        _player.seek(Duration.zero);
      }
    });
    _player.positionStream.listen((position) {
      if (!mounted) return;
      setState(() => _position = position);
    });
    _player.durationStream.listen((duration) {
      if (!mounted || duration == null) return;
      setState(() => _duration = duration);
    });
  }

  Future<void> _prepare() async {
    final path = widget.block.audioPath;
    if (path == null) {
      if (mounted) setState(() => _missing = true);
      return;
    }
    try {
      final file = File(path);
      if (!await file.exists()) {
        if (mounted) setState(() => _missing = true);
        return;
      }
      final duration = await _player.setFilePath(path);
      if (!mounted) return;
      setState(() {
        _ready = true;
        if (duration != null && duration > Duration.zero) {
          _duration = duration;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _missing = true);
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (!_ready) return;
    if (_playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
  }

  String _fmt(Duration duration) {
    final total = duration.inSeconds.clamp(0, 24 * 3600);
    final m = (total ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return DualDate.persianDigits('$m:$s');
  }

  List<double> _bars(int count) {
    final raw = widget.block.data['levels'];
    final levels = raw is List
        ? raw.whereType<num>().map((v) => v.toDouble()).toList()
        : const <double>[];
    final bars = <double>[];
    if (levels.isEmpty) {
      for (var i = 0; i < count; i++) {
        bars.add(0.25 + ((i * 37) % 11) / 18);
      }
      return bars;
    }
    final step = (levels.length / count).ceil().clamp(1, 1000);
    for (var i = 0; i < count; i++) {
      final start = i * step;
      if (start >= levels.length) break;
      final end = (start + step).clamp(start + 1, levels.length);
      var peak = 0.0;
      for (final value in levels.sublist(start, end)) {
        if (value > peak) peak = value;
      }
      bars.add(peak.clamp(0.12, 1.0));
    }
    return bars;
  }

  @override
  Widget build(BuildContext context) {
    final totalMs = _duration.inMilliseconds <= 0 ? 1 : _duration.inMilliseconds;
    final progress = (_position.inMilliseconds / totalMs).clamp(0.0, 1.0);
    final remaining = _duration - _position;
    final rawLevels = widget.block.data['levels'];
    final hasRealLevels = rawLevels is List && rawLevels.isNotEmpty;

    return Container(
      width: 280,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFEEF4F2), Color(0xFFE4EEEA), Color(0xFFF7FAF9)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: _accent.withValues(alpha: 0.14),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const _MediaBadge(
                color: _accent,
                icon: Icons.graphic_eq,
                size: 24,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'یادداشت صوتی',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: _accentDeep,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(context).pop(),
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(Icons.close, size: 17, color: _accentDeep),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // موج صدا.
          SizedBox(
            height: 34,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final count = (constraints.maxWidth / 6).floor().clamp(12, 44);
                final bars = _bars(count);
                final activeCount = (progress * bars.length).floor();
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (var i = 0; i < bars.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 3,
                        height: 5 + bars[i] * 27,
                        decoration: BoxDecoration(
                          color: i <= activeCount
                              ? _accent
                              : _accent.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          if (!hasRealLevels)
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Text(
                'موج تقریبی (این ویس قدیمی نمونهٔ صدا ندارد)',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 9, color: Color(0xFF5D857E)),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              GestureDetector(
                onTap: _toggle,
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: _missing ? const Color(0xFFC9D6D2) : _accent,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _accent.withValues(alpha: 0.25),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Icon(
                    _missing
                        ? Icons.error_outline
                        : (_playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded),
                    color: Colors.white,
                    size: 24,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 4,
                        backgroundColor: Colors.white.withValues(alpha: 0.9),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          _accent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _fmt(_position),
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: _accentDeep,
                          ),
                        ),
                        Text(
                          _missing
                              ? 'فایل صوتی پیدا نشد'
                              : (_ready
                                    ? 'باقی‌مانده ${_fmt(remaining.isNegative ? Duration.zero : remaining)}'
                                    : 'آماده‌سازی…'),
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: Color(0xFF4D7A73),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// چیپ طرح: طرح کوچک را نشان می‌دهد؛ لمس، حالت طراحی تمام‌صفحه را باز می‌کند.
class _SketchChip extends StatelessWidget {
  const _SketchChip({
    required this.block,
    required this.fontSize,
    this.onChanged,
    this.onLongPress,
  });

  final Block block;
  final double fontSize;
  final ValueChanged<Map<String, dynamic>>? onChanged;
  final VoidCallback? onLongPress;

  List<SketchStroke> get _strokes {
    final raw = block.data['strokes'];
    return raw is List
        ? raw.map(SketchStroke.fromDynamic).toList()
        : <SketchStroke>[];
  }

  Future<void> _open(BuildContext context) async {
    final change = onChanged;
    if (change == null) return;
    final result = await showSketchEditor(context, _strokes);
    if (result == null) return;
    change({
      ...block.data,
      'strokes': result.map((stroke) => stroke.toJson()).toList(),
    });
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF8B75B0);
    final size = fontSize * 1.08;
    return _MediaChip(
      accent: accent,
      badge: _MediaBadge(
        color: accent,
        size: size,
        child: Padding(
          padding: EdgeInsets.all(size * 0.14),
          child: SketchThumbnail(
            strokes: _strokes,
            width: size * 0.72,
            height: size * 0.72,
          ),
        ),
      ),
      label: 'طرح',
      fontSize: fontSize,
      onTap: onChanged == null ? null : () => _open(context),
      onLongPress: onLongPress,
    );
  }
}

/// چیپ جدول: سبز؛ لمس، ویرایشگر تمام‌صفحهٔ شبیه اکسل را باز می‌کند.
class _SheetChip extends StatelessWidget {
  const _SheetChip({
    required this.block,
    required this.fontSize,
    this.onChanged,
    this.onLongPress,
  });

  final Block block;
  final double fontSize;
  final ValueChanged<Map<String, dynamic>>? onChanged;
  final VoidCallback? onLongPress;

  String get _label {
    final raw = block.data['rows'];
    if (raw is List && raw.isNotEmpty && raw.first is List) {
      final rows = raw.length;
      final cols = (raw.first as List).length;
      return 'جدول ${DualDate.persianDigits('$rows×$cols')}';
    }
    return 'جدول';
  }

  Future<void> _open(BuildContext context) async {
    final change = onChanged;
    if (change == null) return;
    final result = await showSheetEditor(context, block.data);
    if (result != null) change(result);
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF5E8C76);
    return _MediaChip(
      accent: accent,
      badge: _MediaBadge(
        color: accent,
        icon: Icons.grid_on,
        size: fontSize * 1.08,
      ),
      label: _label,
      fontSize: fontSize,
      onTap: onChanged == null ? null : () => _open(context),
      onLongPress: onLongPress,
    );
  }
}

/// چیپ کوچک هر نوع مدیا برای نشستن کنار متن.
class InlineMediaChip extends StatelessWidget {
  const InlineMediaChip({
    super.key,
    required this.block,
    this.fontSize = 15.5,
    this.onChanged,
    this.onLongPress,
  });

  final Block block;
  final double fontSize;
  final ValueChanged<Map<String, dynamic>>? onChanged;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    switch (block.kind) {
      case BlockKind.voice:
        return _VoiceChip(
          block: block,
          fontSize: fontSize,
          onLongPress: onLongPress,
        );
      case BlockKind.file:
        return _FileChip(
          block: block,
          fontSize: fontSize,
          onChanged: onChanged,
          onLongPress: onLongPress,
        );
      case BlockKind.link:
        return _LinkChip(
          block: block,
          fontSize: fontSize,
          onLongPress: onLongPress,
        );
      case BlockKind.sheet:
        return _SheetChip(
          block: block,
          fontSize: fontSize,
          onChanged: onChanged,
          onLongPress: onLongPress,
        );
      case BlockKind.sketch:
        return _SketchChip(
          block: block,
          fontSize: fontSize,
          onChanged: onChanged,
          onLongPress: onLongPress,
        );
      default:
        return const SizedBox.shrink();
    }
  }
}
