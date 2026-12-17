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

/// باز کردن عکس در حالت تمام‌صفحه با امکان بزرگ‌نمایی.
Future<void> showImageFullScreen(
  BuildContext context,
  String path, {
  String title = '',
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'بستن',
    barrierColor: Colors.black,
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (dialogContext, _, __) => Material(
      color: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(
                child: Image.file(
                  File(path),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Text(
                    'عکس باز نشد',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Row(
              children: [
                IconButton(
                  tooltip: 'بستن',
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  icon: const Icon(Icons.close, color: Colors.white),
                ),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
    transitionBuilder: (_, animation, __, child) => FadeTransition(
      opacity: animation,
      child: child,
    ),
  );
}

/// نشان رنگی کوچک داخل چیپ مدیا (X سبز، W آبی، PDF قرمز و…).
class _MediaBadge extends StatelessWidget {
  const _MediaBadge({
    required this.color,
    this.letter,
    this.icon,
    this.child,
    this.size = 22,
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
            color: color.withValues(alpha: 0.35),
            blurRadius: 4,
            offset: const Offset(0, 1.5),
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
                    fontSize: letter!.length > 1 ? 7.2 : 12.5,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                )
              : Icon(icon, size: size * 0.62, color: Colors.white)),
    );
  }
}

/// چیپ رنگی و گرد یک مدیا؛ درون متن می‌نشیند.
class _MediaChip extends StatelessWidget {
  const _MediaChip({
    required this.accent,
    required this.badge,
    required this.label,
    this.onTap,
    this.onLongPress,
    this.trailing,
  });

  final Color accent;
  final Widget badge;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.fromLTRB(5, 4, 9, 4),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.11),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.26)),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.20),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              badge,
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 100),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.ink,
                    height: 1.4,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 4),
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
}) {
  final e = ext.toLowerCase();
  switch (e) {
    case 'xls':
    case 'xlsx':
    case 'xlsm':
    case 'csv':
      return (
        color: const Color(0xFF1F7A4D),
        badge: const _MediaBadge(color: Color(0xFF1F7A4D), letter: 'X'),
      );
    case 'doc':
    case 'docx':
    case 'rtf':
      return (
        color: const Color(0xFF2B579A),
        badge: const _MediaBadge(color: Color(0xFF2B579A), letter: 'W'),
      );
    case 'pdf':
      return (
        color: const Color(0xFFC0392B),
        badge: const _MediaBadge(color: Color(0xFFC0392B), letter: 'PDF'),
      );
    case 'ppt':
    case 'pptx':
      return (
        color: const Color(0xFFD9772E),
        badge: const _MediaBadge(color: Color(0xFFD9772E), letter: 'P'),
      );
    case 'jpg':
    case 'jpeg':
    case 'png':
    case 'webp':
    case 'gif':
    case 'heic':
      return (
        color: const Color(0xFFD9772E),
        badge: _MediaBadge(
          color: const Color(0xFFD9772E),
          size: 24,
          child: thumb == null
              ? const Icon(Icons.image_outlined, size: 15, color: Colors.white)
              : ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Image.file(
                    thumb,
                    width: 24,
                    height: 24,
                    fit: BoxFit.cover,
                    cacheHeight: 96,
                  ),
                ),
        ),
      );
    default:
      return (
        color: const Color(0xFF5D6B63),
        badge: const _MediaBadge(
          color: Color(0xFF5D6B63),
          icon: Icons.insert_drive_file_outlined,
        ),
      );
  }
}

/// چیپ فایل: عکس با لمس تمام‌صفحه باز می‌شود؛ فایل‌های دیگر کارت اطلاعات.
class _FileChip extends StatefulWidget {
  const _FileChip({required this.block, required this.onLongPress});

  final Block block;
  final VoidCallback? onLongPress;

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

  String get _name =>
      (widget.block.data['name'] as String?) ??
      _record?.originalName ??
      'پیوست';

  String get _ext =>
      (widget.block.data['ext'] as String?) ??
      _record?.ext ??
      extOf(_name);

  String get _shortName {
    final dot = _name.lastIndexOf('.');
    return dot > 0 ? _name.substring(0, dot) : _name;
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
            alignment: WrapAlignment.end,
            children: [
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
        await showImageFullScreen(context, file.path, title: _name);
        return;
      }
    }
    _showZoom();
  }

  @override
  Widget build(BuildContext context) {
    final style = _fileStyle(ext: _ext, thumb: _thumb);
    return _MediaChip(
      accent: style.color,
      badge: style.badge,
      label: _shortName,
      onTap: _onTap,
      onLongPress: widget.onLongPress,
    );
  }
}

/// چیپ لینک: متن دلخواه را نشان می‌دهد و نشانی را باز می‌کند.
class _LinkChip extends StatelessWidget {
  const _LinkChip({required this.block, this.onLongPress});

  final Block block;
  final VoidCallback? onLongPress;

  Future<void> _open(BuildContext context) async {
    final raw = (block.data['url'] as String?) ?? block.text;
    if (raw.isEmpty) return;
    final uri = Uri.tryParse(raw);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('برنامه‌ای برای باز کردن این لینک پیدا نشد')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = (block.data['url'] as String?) ?? block.text;
    final title = ((block.data['title'] as String?) ?? '').trim();
    final host = Uri.tryParse(url)?.host ?? url;
    const accent = Color(0xFF2F8FD0);

    return _MediaChip(
      accent: accent,
      badge: const _MediaBadge(color: accent, icon: Icons.link, size: 21),
      label: title.isEmpty ? host : title,
      onTap: () => _open(context),
      onLongPress: onLongPress,
      trailing: const Icon(
        Icons.open_in_new,
        size: 12,
        color: Color(0xFF7A8B99),
      ),
    );
  }
}

/// چیپ ویس: فیروزه‌ای با آیکون میکروفون و مدت صدا.
class _VoiceChip extends StatelessWidget {
  const _VoiceChip({required this.block, this.onLongPress});

  final Block block;
  final VoidCallback? onLongPress;

  String get _label {
    final durationMs = (block.data['durationMs'] as num?)?.toInt() ?? 0;
    if (durationMs <= 0) return 'صدا';
    return DualDate.persianDigits(formatDurationMs(durationMs));
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF128C7E);
    return _MediaChip(
      accent: accent,
      badge: const _MediaBadge(
        color: accent,
        icon: Icons.mic_none,
        size: 21,
      ),
      label: _label,
      onTap: () => showMediaZoom(context, _VoicePlayerCard(block: block)),
      onLongPress: onLongPress,
      trailing: const Icon(
        Icons.play_circle_fill,
        size: 16,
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
  static const Color _accent = Color(0xFF128C7E);
  static const Color _accentDeep = Color(0xFF0B5F55);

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
      width: 300,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFE3F6F2), Color(0xFFD3EFE9), Color(0xFFF4FBF9)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: _accent.withValues(alpha: 0.28),
            blurRadius: 22,
            offset: const Offset(0, 8),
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
                color: _accentDeep,
                icon: Icons.graphic_eq,
                size: 30,
              ),
              const SizedBox(width: 9),
              const Expanded(
                child: Text(
                  'یادداشت صوتی',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: _accentDeep,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(context).pop(),
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.close,
                    size: 18,
                    color: _accentDeep,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // موج صدا.
          SizedBox(
            height: 52,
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
                        height: 8 + bars[i] * 42,
                        decoration: BoxDecoration(
                          gradient: i <= activeCount
                              ? const LinearGradient(
                                  colors: [_accent, _accentDeep],
                                  begin: Alignment.bottomCenter,
                                  end: Alignment.topCenter,
                                )
                              : null,
                          color: i <= activeCount
                              ? null
                              : _accent.withValues(alpha: 0.28),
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
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'موج تقریبی (این ویس قدیمی نمونهٔ صدا ندارد)',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 9.5, color: Color(0xFF5D857E)),
              ),
            ),
          const SizedBox(height: 12),
          // خط پیشرفت.
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: Colors.white.withValues(alpha: 0.85),
              valueColor: const AlwaysStoppedAnimation<Color>(_accent),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _fmt(_position),
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: _accentDeep,
                ),
              ),
              Text(
                'باقی‌مانده ${_fmt(remaining.isNegative ? Duration.zero : remaining)}',
                style: const TextStyle(
                  fontSize: 11,
                  color: Color(0xFF4D7A73),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              GestureDetector(
                onTap: _toggle,
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: _missing ? const Color(0xFFC9D6D2) : _accent,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _accent.withValues(alpha: 0.4),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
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
                    size: 28,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _missing
                      ? 'فایل صوتی پیدا نشد'
                      : (_ready
                            ? (_playing ? 'در حال پخش…' : 'برای پخش بزن')
                            : 'آماده‌سازی…'),
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF3D6B64),
                  ),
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
  const _SketchChip({required this.block, this.onChanged, this.onLongPress});

  final Block block;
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
    const accent = Color(0xFF7C4DBE);
    return _MediaChip(
      accent: accent,
      badge: _MediaBadge(
        color: accent,
        size: 23,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: SketchThumbnail(strokes: _strokes, width: 17, height: 17),
        ),
      ),
      label: 'طرح',
      onTap: onChanged == null ? null : () => _open(context),
      onLongPress: onLongPress,
    );
  }
}

/// چیپ جدول: سبز؛ لمس، ویرایشگر تمام‌صفحهٔ شبیه اکسل را باز می‌کند.
class _SheetChip extends StatelessWidget {
  const _SheetChip({required this.block, this.onChanged, this.onLongPress});

  final Block block;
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
    const accent = Color(0xFF1F7A4D);
    return _MediaChip(
      accent: accent,
      badge: const _MediaBadge(
        color: accent,
        icon: Icons.grid_on,
        size: 21,
      ),
      label: _label,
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
    this.onChanged,
    this.onLongPress,
  });

  final Block block;
  final ValueChanged<Map<String, dynamic>>? onChanged;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    switch (block.kind) {
      case BlockKind.voice:
        return _VoiceChip(block: block, onLongPress: onLongPress);
      case BlockKind.file:
        return _FileChip(block: block, onLongPress: onLongPress);
      case BlockKind.link:
        return _LinkChip(block: block, onLongPress: onLongPress);
      case BlockKind.sheet:
        return _SheetChip(
          block: block,
          onChanged: onChanged,
          onLongPress: onLongPress,
        );
      case BlockKind.sketch:
        return _SketchChip(
          block: block,
          onChanged: onChanged,
          onLongPress: onLongPress,
        );
      default:
        return const SizedBox.shrink();
    }
  }
}
