import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/dates.dart';
import '../../../core/repeat.dart';
import '../../../core/services.dart';
import '../../../core/theme.dart';
import '../../../data/models/block.dart';
import '../../../data/models/file_record.dart';
import '../../../data/models/task.dart';
import '../../screens/file_preview_sheet.dart';
import 'sheet_editor.dart';
import 'sketch_canvas.dart';

/// یک بلوک در ویرایشگر، با ابزار ویرایش متناسب با نوعش.
class BlockEditorTile extends StatelessWidget {
  const BlockEditorTile({
    super.key,
    required this.block,
    required this.controller,
    required this.task,
    required this.onTextChanged,
    required this.onToggleTask,
    required this.onDataChanged,
    required this.onDelete,
    this.onPickDue,
    this.readOnly = false,
    this.handle,
    this.highlighted = false,
    this.selected = false,
    this.onSelect,
    this.focusNode,
  });

  final Block block;
  final TextEditingController? controller;
  final Task? task;
  final ValueChanged<String> onTextChanged;
  final VoidCallback onToggleTask;
  final ValueChanged<Map<String, dynamic>> onDataChanged;
  final VoidCallback onDelete;

  /// انتخاب تاریخ/ساعت یادآور برای بلوک تسک.
  final VoidCallback? onPickDue;
  final bool readOnly;

  /// دستهٔ کشیدن برای جابه‌جایی بلوک؛ اگر ویرایشگر بدهد.
  final Widget? handle;

  /// بلوک تازه از یک تسک باز شده و چند لحظه برجسته می‌ماند.
  final bool highlighted;

  /// بلوک انتخاب شده است؛ ابزار (کشیدن و حذف) فقط در این حالت دیده می‌شود.
  final bool selected;
  final VoidCallback? onSelect;

  /// گرهٔ تمرکز متن؛ ویرایشگر با آن می‌داند مدیا را کنار کدام متن بگذارد.
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final Widget tools = selected && !readOnly
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (handle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: handle,
                ),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: onDelete,
                child: const Padding(
                  padding: EdgeInsets.all(6),
                  child: Icon(
                    Icons.close,
                    size: 15,
                    color: Color(0xFFB4B0A6),
                  ),
                ),
              ),
            ],
          )
        : const SizedBox.shrink();

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: onSelect,
      onLongPress: onSelect,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: selected && block.kind != BlockKind.text
              ? AppTheme.primary.withValues(alpha: 0.04)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: highlighted
              ? Border.all(color: AppTheme.gold, width: 1.4)
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _content(context)),
            const SizedBox(width: 4),
            tools,
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    switch (block.kind) {
      case BlockKind.text:
        return TextField(
          controller: controller,
          focusNode: focusNode,
          readOnly: readOnly,
          maxLines: null,
          onChanged: onTextChanged,
          style: const TextStyle(fontSize: 15.5, height: 1.9),
          decoration: const InputDecoration(
            hintText: 'بنویسید…',
            hintStyle: TextStyle(fontSize: 15.5, color: Color(0xFFB4B0A6)),
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isDense: true,
            contentPadding: EdgeInsets.fromLTRB(12, 8, 12, 8),
          ),
        );

      case BlockKind.task:
        final done = task?.done ?? false;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Checkbox(
                value: done,
                onChanged: (_) => onToggleTask(),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: controller,
                    focusNode: focusNode,
                    readOnly: readOnly,
                    maxLines: null,
                    onChanged: onTextChanged,
                    style: TextStyle(
                      fontSize: 15,
                      decoration: done
                          ? TextDecoration.lineThrough
                          : TextDecoration.none,
                    ),
                    decoration: const InputDecoration(
                      hintText: 'کار جدید…',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                  if (task != null && done)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 2),
                      child: Text(
                        '✓ در خانه ثبت شد',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: AppTheme.primary,
                        ),
                      ),
                    ),
                  if (onPickDue != null)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: onPickDue,
                        icon: const Icon(Icons.alarm_add, size: 15),
                        label: Text(
                          task?.dueAt == null
                              ? 'زمان یادآور'
                              : '${DualDate.dueLabel(task!.dueAt)}'
                                    '${task?.repeats ?? false ? ' · ${RepeatRule.label(task!.repeatRule)}' : ''}',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );

      case BlockKind.file:
        return _FileBlockView(block: block);

      case BlockKind.voice:
        return _VoiceChip(block: block);

      case BlockKind.link:
        return _LinkBlockView(block: block);

      case BlockKind.sheet:
        return SheetEditor(
          data: block.data,
          onChanged: onDataChanged,
          readOnly: readOnly,
        );

      case BlockKind.sketch:
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: _SketchChip(
              block: block,
              onChanged: readOnly ? null : onDataChanged,
            ),
          ),
        );
    }
  }
}

/// چیپ کوچک طرح؛ مثل ویس کنار متن می‌نشیند و لمسش ویرایشگر را باز می‌کند.
class _SketchChip extends StatelessWidget {
  const _SketchChip({required this.block, this.onChanged});

  final Block block;
  final ValueChanged<Map<String, dynamic>>? onChanged;

  List<SketchStroke> get _strokes {
    final raw = block.data['strokes'];
    return raw is List
        ? raw.map(SketchStroke.fromDynamic).toList()
        : <SketchStroke>[];
  }

  Future<void> _open(BuildContext context) async {
    final change = onChanged;
    if (change == null) return;
    final result = await Navigator.of(context).push<List<SketchStroke>>(
      MaterialPageRoute<List<SketchStroke>>(
        builder: (_) => _SketchFullScreen(strokes: _strokes),
      ),
    );
    if (result == null) return;
    change({
      ...block.data,
      'strokes': result.map((stroke) => stroke.toJson()).toList(),
    });
  }

  @override
  Widget build(BuildContext context) {
    return _Chip(
      inline: true,
      icon: SketchThumbnail(strokes: _strokes, width: 26, height: 16),
      label: 'طرح',
      onTap: onChanged == null ? null : () => _open(context),
    );
  }
}

/// ویرایشگر تمام‌صفحهٔ طرح؛ با «تمام» طرح کوچک می‌شود و کنار متن می‌نشیند.
class _SketchFullScreen extends StatefulWidget {
  const _SketchFullScreen({required this.strokes});

  final List<SketchStroke> strokes;

  @override
  State<_SketchFullScreen> createState() => _SketchFullScreenState();
}

class _SketchFullScreenState extends State<_SketchFullScreen> {
  late List<SketchStroke> _strokes = List<SketchStroke>.from(widget.strokes);

  @override
  Widget build(BuildContext context) {
    return PopScope<List<SketchStroke>>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_strokes);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            'طرح',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(_strokes),
              child: const Text('تمام'),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, constraints) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SketchCanvas(
              strokes: _strokes,
              height: (constraints.maxHeight - 70).clamp(120.0, 2000.0),
              onChanged: (value) =>
                  _strokes = List<SketchStroke>.from(value),
            ),
          ),
        ),
      ),
    );
  }
}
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

/// نشانهٔ کوچک مدیا؛ به متن چسبیده و بدون خط تازه.
class _Chip extends StatelessWidget {
  const _Chip({
    required this.icon,
    required this.label,
    this.onTap,
    this.trailing,
    this.inline = false,
  });

  final Widget icon;
  final String label;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// درون‌خطی: بدون حاشیهٔ بیرونی تا داخل متن جا شود.
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final chip = Material(
      color: AppTheme.primary.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: inline
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 3)
              : const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              icon,
              SizedBox(width: inline ? 5 : 6),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: inline ? 120 : 180),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: inline ? 11.5 : 12,
                    color: AppTheme.ink,
                  ),
                ),
              ),
              if (trailing != null) ...[
                SizedBox(width: inline ? 5 : 6),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
    if (inline) return chip;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 3, 16, 3),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: chip,
      ),
    );
  }
}

class _FileBlockView extends StatefulWidget {
  const _FileBlockView({required this.block, this.inline = false});

  final Block block;
  final bool inline;

  @override
  State<_FileBlockView> createState() => _FileBlockViewState();
}

class _FileBlockViewState extends State<_FileBlockView> {
  FileRecord? _record;
  File? _thumb;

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
    File? thumb;
    if (Services.store.isImagePath(record.storedPath)) {
      thumb = await Services.store.thumbnailOf(record.storedPath);
    }
    if (!mounted) return;
    setState(() {
      _record = record;
      _thumb = thumb;
    });
  }

  String get _name =>
      (widget.block.data['name'] as String?) ??
      _record?.originalName ??
      'پیوست';

  Future<void> _openInApp() async {
    final record = _record;
    if (record == null) return;
    final file = await Services.store.absolute(record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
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
                height: 260,
                fit: BoxFit.cover,
                cacheHeight: 520,
              ),
            ),
          const SizedBox(height: 12),
          Text(
            _name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          if (_record?.size != null) ...[
            const SizedBox(height: 2),
            Text(
              '${((_record!.size) / 1024).toStringAsFixed(0)} کیلوبایت',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.end,
            children: [
              if (record != null)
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

  @override
  Widget build(BuildContext context) {
    final thumb = _thumb;
    final side = widget.inline ? 16.0 : 24.0;
    final Widget icon = thumb != null
        ? ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Image.file(
              thumb,
              width: side,
              height: side,
              fit: BoxFit.cover,
              cacheHeight: (side * 3).round(),
            ),
          )
        : Icon(
            Icons.insert_drive_file_outlined,
            size: widget.inline ? 14 : 15,
            color: AppTheme.primary,
          );

    return _Chip(
      inline: widget.inline,
      icon: icon,
      label: _name,
      onTap: _showZoom,
    );
  }
}

class _LinkBlockView extends StatelessWidget {
  const _LinkBlockView({required this.block, this.inline = false});

  final Block block;
  final bool inline;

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

    return _Chip(
      inline: inline,
      icon: const Icon(Icons.link, size: 15, color: AppTheme.sky),
      label: title.isEmpty ? host : title,
      onTap: () => _open(context),
      trailing: const Icon(
        Icons.open_in_new,
        size: 12,
        color: Color(0xFFB4B0A6),
      ),
    );
  }
}

class _VoiceBlockView extends StatefulWidget {
  const _VoiceBlockView({required this.block});

  final Block block;

  @override
  State<_VoiceBlockView> createState() => _VoiceBlockViewState();
}

class _VoiceBlockViewState extends State<_VoiceBlockView> {
  final AudioPlayer _player = AudioPlayer();
  bool _playing = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(() => _playing = state.playing);
    });
    _player.positionStream.listen((position) {
      final total = _player.duration;
      if (!mounted) return;
      setState(() {
        _progress = total == null || total.inMilliseconds == 0
            ? 0
            : (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
      });
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    final path = widget.block.audioPath;
    if (path == null) return;
    final file = File(path);
    if (!await file.exists()) return;
    if (_playing) {
      await _player.pause();
    } else {
      await _player.setFilePath(path);
      _player.play();
    }
  }

  String get _label {
    final durationMs = (widget.block.data['durationMs'] as num?)?.toInt() ?? 0;
    if (durationMs <= 0) return 'صدا';
    return DualDate.persianDigits(
      '${(durationMs / 60000).floor()}:${((durationMs ~/ 1000) % 60).toString().padLeft(2, '0')}',
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 280,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.graphic_eq, size: 16, color: AppTheme.primary),
              const SizedBox(width: 6),
              const Text(
                'صدا',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              Text(_label, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              IconButton.filledTonal(
                onPressed: _toggle,
                icon: Icon(_playing ? Icons.pause : Icons.play_arrow, size: 20),
              ),
              const SizedBox(width: 8),
              Expanded(child: _waveform(context)),
            ],
          ),
        ],
      ),
    );
  }

  /// موج صدای ذخیره‌شده در زمان ضبط. بخش پخش‌شده پررنگ‌تر است.
  ///
  /// اگر بلوک قدیمی نمونه‌ای نداشته باشد، یک الگوی ثابت کشیده می‌شود تا
  /// ارتفاع ردیف ثابت بماند.
  Widget _waveform(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final raw = widget.block.data['levels'];
    final levels = raw is List
        ? raw.whereType<num>().map((value) => value.toDouble()).toList()
        : const <double>[];

    return SizedBox(
      height: 24,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final count = (constraints.maxWidth / 5).floor().clamp(6, 60);
          final bars = <double>[];
          if (levels.isEmpty) {
            for (var i = 0; i < count; i++) {
              bars.add(0.3 + ((i * 7) % 15) / 25);
            }
          } else {
            final step = (levels.length / count).ceil().clamp(1, 1000);
            for (var i = 0; i < count; i++) {
              final start = i * step;
              if (start >= levels.length) break;
              final end = (start + step).clamp(start + 1, levels.length);
              var peak = 0.0;
              for (final value in levels.sublist(start, end)) {
                if (value > peak) peak = value;
              }
              bars.add(peak);
            }
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = 0; i < bars.length; i++)
                Container(
                  width: 3,
                  height: 4 + bars[i].clamp(0.0, 1.0) * 18,
                  margin: const EdgeInsets.symmetric(horizontal: 1.1),
                  decoration: BoxDecoration(
                    color: color.withValues(
                      alpha: i / bars.length <= _progress ? 0.9 : 0.35,
                    ),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// نشانهٔ صدا که چسبیده به متن می‌نشیند؛ لمس، صفحهٔ پخش را باز می‌کند.
class _VoiceChip extends StatelessWidget {
  const _VoiceChip({required this.block, this.inline = false});

  final Block block;
  final bool inline;

  String get _label {
    final durationMs = (block.data['durationMs'] as num?)?.toInt() ?? 0;
    if (durationMs <= 0) return 'صدا';
    return DualDate.persianDigits(
      '${(durationMs / 60000).floor()}:'
      '${((durationMs ~/ 1000) % 60).toString().padLeft(2, '0')}',
    );
  }

  @override
  Widget build(BuildContext context) {
    return _Chip(
      inline: inline,
      icon: const Icon(Icons.mic_none, size: 15, color: AppTheme.primary),
      label: _label,
      onTap: () => showMediaZoom(context, _VoiceBlockView(block: block)),
      trailing: const Icon(
        Icons.play_arrow,
        size: 13,
        color: Color(0xFFB4B0A6),
      ),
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
    final Widget child;
    switch (block.kind) {
      case BlockKind.voice:
        child = _VoiceChip(block: block, inline: true);
        break;
      case BlockKind.file:
        child = _FileBlockView(block: block, inline: true);
        break;
      case BlockKind.link:
        child = _LinkBlockView(block: block, inline: true);
        break;
      case BlockKind.sheet:
        child = _SheetChip(block: block, onChanged: onChanged);
        break;
      case BlockKind.sketch:
        child = _SketchChip(block: block, onChanged: onChanged);
        break;
      default:
        child = const SizedBox.shrink();
    }
    return GestureDetector(onLongPress: onLongPress, child: child);
  }
}

/// چیپ جدول؛ لمس، ویرایشگر تمام‌صفحهٔ شیت را باز می‌کند.
class _SheetChip extends StatelessWidget {
  const _SheetChip({required this.block, this.onChanged});

  final Block block;
  final ValueChanged<Map<String, dynamic>>? onChanged;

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
    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute<Map<String, dynamic>>(
        builder: (_) => _SheetFullScreen(data: block.data),
      ),
    );
    if (result != null) change(result);
  }

  @override
  Widget build(BuildContext context) {
    return _Chip(
      inline: true,
      icon: const Icon(Icons.grid_on, size: 13, color: AppTheme.primary),
      label: _label,
      onTap: onChanged == null ? null : () => _open(context),
    );
  }
}

class _SheetFullScreen extends StatefulWidget {
  const _SheetFullScreen({required this.data});

  final Map<String, dynamic> data;

  @override
  State<_SheetFullScreen> createState() => _SheetFullScreenState();
}

class _SheetFullScreenState extends State<_SheetFullScreen> {
  late Map<String, dynamic> _data = Map<String, dynamic>.from(widget.data);

  @override
  Widget build(BuildContext context) {
    return PopScope<Map<String, dynamic>>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_data);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            'جدول',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(_data),
              child: const Text('تمام'),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SheetEditor(
            data: _data,
            onChanged: (value) => _data = value,
          ),
        ),
      ),
    );
  }
}
